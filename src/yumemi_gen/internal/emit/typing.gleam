//// Statically infers return types and parameter types from query values.

import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import yumemi_gen/internal/model.{type App, type NamedQuery, type Select}
import yumemi_gen/internal/naming
import yumemi_gen/internal/relation

/// Type AST. `module` is the import path; `render` decides whether to qualify it.
pub type Ty {
  TyRef(module: Option(String), name: String)
  TyApp(head: Ty, args: List(Ty))
  TyTuple(List(Ty))
}

pub fn option(inner: Ty) -> Ty {
  TyApp(TyRef(Some("gleam/option"), "Option"), [inner])
}

pub fn list_of(inner: Ty) -> Ty {
  TyApp(TyRef(None, "List"), [inner])
}

pub fn page(inner: Ty) -> Ty {
  TyApp(TyRef(Some("yumemi/page"), "Page"), [inner])
}

pub fn key_of(inner: Ty) -> Ty {
  TyApp(TyRef(Some("yumemi/er"), "Key"), [inner])
}

pub const int_ty = TyRef(None, "Int")

pub const float_ty = TyRef(None, "Float")

/// Converts a model `TypeRef` back into an output type tree, preserving type arguments.
pub fn type_ref(reference: model.TypeRef) -> Ty {
  let head = TyRef(reference.module, reference.name)
  apply(head, list.map(reference.parameters, type_shape))
}

fn type_shape(shape: model.TypeShape) -> Ty {
  case shape {
    model.NamedShape(module: module, name: name, parameters: parameters) ->
      apply(TyRef(module, name), list.map(parameters, type_shape))
    model.TupleShape(items) -> TyTuple(list.map(items, type_shape))
  }
}

fn apply(head: Ty, args: List(Ty)) -> Ty {
  case args {
    [] -> head
    _ -> TyApp(head, args)
  }
}

pub fn datetime() -> Ty {
  TyRef(Some("yumemi/time"), "Datetime")
}

pub fn date() -> Ty {
  TyRef(Some("yumemi/time"), "Date")
}

pub fn cursor() -> Ty {
  TyRef(Some("yumemi/page"), "Cursor")
}

/// Collects all module paths appearing in the type tree.
pub fn modules(ty: Ty) -> List(String) {
  case ty {
    TyRef(module: Some(path), ..) -> [path]
    TyRef(module: None, ..) -> []
    TyApp(head: head, args: args) ->
      list.append(modules(head), list.flat_map(args, modules))
    TyTuple(items) -> list.flat_map(items, modules)
  }
}

/// Collects only `entity/*` paths (used to decide qualification).
pub fn entity_modules(ty: Ty) -> List(String) {
  modules(ty) |> list.filter(string.starts_with(_, "entity/"))
}

// ── Field -> type ───────────────────────────────────────────────────────────

/// Base type of a field with `Option` stripped.
pub fn field_base(app: App, field_name: String) -> Ty {
  case model.field_by_name(app.entities, field_name) {
    None -> TyRef(None, "String")
    Some(field) ->
      case field.value {
        model.RelValue(target_module: target_module, target_type: target_type) ->
          key_of(TyRef(Some("entity/" <> target_module), target_type))
        model.TypeValue(reference) -> type_ref(reference)
        model.PhaseValue(module) -> TyRef(Some("entity/" <> module), "Phase")
        model.DatetimeValue -> datetime()
      }
  }
}

pub fn field_optional(app: App, field_name: String) -> Bool {
  case model.field_by_name(app.entities, field_name) {
    Some(field) -> field.optional
    None -> False
  }
}

// ── Row types ───────────────────────────────────────────────────────────────

fn entity_ty(app: App, entity_name: String) -> Option(Ty) {
  case model.entity_by_name(app.entities, entity_name) {
    Some(entity) ->
      Some(TyRef(Some("entity/" <> entity.module), entity.type_name))
    None -> None
  }
}

fn entity_row(app: App, entity_name: String) -> List(Ty) {
  case model.entity_by_name(app.entities, entity_name) {
    None -> []
    Some(entity) -> {
      let base = TyRef(Some("entity/" <> entity.module), entity.type_name)
      case model.has_lifecycle(entity) {
        True -> [base, TyRef(Some("entity/" <> entity.module), "Phase")]
        False -> [base]
      }
    }
  }
}

/// Type of a single row: `from` entity (plus its `Phase` if it has a lifecycle) + joined entities
/// + folded `with` child lists + `along` values, matching the SQL SELECT order.
/// For `q.Pick` reads, returns the generated record type (`picked_name`).
/// `join` / `with` entries are resolved via `relation` (same as the SQL layer); unresolved entries
/// are omitted here and reported with exit 4/1 by the SQL layer.
pub fn row(app: App, query: NamedQuery) -> Ty {
  case query.select.columns {
    Some(_) -> TyRef(None, picked_name(query.name))
    None -> whole_row(app, query.select)
  }
}

fn whole_row(app: App, select: Select) -> Ty {
  let base = entity_row(app, select.from)
  let joined =
    list.flat_map(select.join, fn(arrow_name) {
      case relation.join_arrow(app, arrow_name) {
        Ok(arrow) -> entity_row(app, arrow.target_entity)
        Error(_) -> []
      }
    })
  let children = with_types(app, select)
  let added = along_types(app, select)
  case
    list.flatten([base, joined, list.map(children, fn(pair) { pair.1 }), added])
  {
    [single] -> single
    items -> TyTuple(items)
  }
}

/// Folded `with` children: SQL `AS` alias paired with `List(child)`.
pub fn with_types(app: App, select: Select) -> List(#(String, Ty)) {
  case model.entity_by_name(app.entities, select.from) {
    None -> []
    Some(from) ->
      list.filter_map(select.with, fn(name) {
        case relation.with_arrow(app.entities, app.arrows, from, name) {
          Ok(arrow) ->
            case entity_ty(app, arrow.target_entity) {
              Some(child) ->
                Ok(#(relation.with_output(from, name), list_of(child)))
              None -> Error(Nil)
            }
          Error(_) -> Error(Nil)
        }
      })
  }
}

fn along_types(app: App, select: Select) -> List(Ty) {
  list.map(select.along, fn(along) {
    case along {
      model.LDistance -> float_ty
      model.LRank -> int_ty
      model.LRunning(value) -> agg_base(app, value)
    }
  })
}

// ── Picked columns (`q.Pick`) ───────────────────────────────────────────────

/// Record type name for a read with picked columns (e.g. `listed` -> `ListedRow`), placed in the reads module.
pub fn picked_name(query_name: String) -> String {
  naming.pascal(query_name) <> "Row"
}

/// Field label for a picked column: property name for `from` columns (`RosterName` -> `name`),
/// entity-prefixed for joined columns (`StoreName` -> `store_name`).
/// Matches the SQL `AS` alias and JSON row key.
pub fn picked_label(app: App, select: Select, field_name: String) -> String {
  case model.field_by_name(app.entities, field_name) {
    Some(field) ->
      case field.entity_name == select.from {
        True -> own_label(field)
        False -> naming.snake(field.name)
      }
    None -> naming.snake(field_name)
  }
}

/// Strips the entity name prefix to obtain the property label (`RosterPhotoUrl` -> `url`).
/// Used for `from` columns and `with` child columns.
fn own_label(field: model.FieldDef) -> String {
  naming.snake(string.drop_start(field.name, string.length(field.entity_name)))
}

/// A resolved `with` child: relation name, SQL `AS` alias, and child entity name.
/// Unresolved items are skipped here and rejected by the SQL layer via `relation`.
pub type Child {
  Child(name: String, output: String, entity: String)
}

pub fn children(app: App, select: Select) -> List(Child) {
  case model.entity_by_name(app.entities, select.from) {
    None -> []
    Some(from) ->
      list.filter_map(select.with, fn(name) {
        case relation.with_arrow(app.entities, app.arrows, from, name) {
          Ok(arrow) ->
            Ok(Child(
              name: name,
              output: relation.with_output(from, name),
              entity: arrow.target_entity,
            ))
          Error(_) -> Error(Nil)
        }
      })
  }
}

/// Ownership of a picked column: a `from`/`join` row column, a `with` child column,
/// or ambiguous when the same entity appears in both the row and a child (or multiple children).
pub type Owner {
  RowColumn
  ChildColumn(Child)
  Ambiguous
}

pub fn owner(app: App, select: Select, field_name: String) -> Owner {
  case model.field_by_name(app.entities, field_name) {
    None -> RowColumn
    Some(field) -> {
      let in_row =
        field.entity_name == select.from
        || list.any(select.join, fn(arrow_name) {
          case relation.join_arrow(app, arrow_name) {
            Ok(arrow) -> arrow.target_entity == field.entity_name
            Error(_) -> False
          }
        })
      let owners =
        list.filter(children(app, select), fn(child) {
          child.entity == field.entity_name
        })
      case in_row, owners {
        _, [] -> RowColumn
        False, [child] -> ChildColumn(child)
        _, _ -> Ambiguous
      }
    }
  }
}

/// Picked columns belonging to the outer row (`from` / `join`), excluding `with` child columns.
pub fn row_columns(app: App, select: Select) -> List(String) {
  option.unwrap(select.columns, [])
  |> list.filter(fn(field_name) {
    case owner(app, select, field_name) {
      ChildColumn(_) -> False
      _ -> True
    }
  })
}

/// Picked columns belonging to a `with` child. When empty, the child returns all columns via `to_jsonb`.
pub fn child_columns(app: App, select: Select, child: Child) -> List(String) {
  option.unwrap(select.columns, [])
  |> list.filter(fn(field_name) {
    owner(app, select, field_name) == ChildColumn(child)
  })
}

/// Field label for a child column (matches the SQL `jsonb_build_object` key).
pub fn child_label(app: App, field_name: String) -> String {
  case model.field_by_name(app.entities, field_name) {
    Some(field) -> own_label(field)
    None -> naming.snake(field_name)
  }
}

/// Record type name for a `with` child with picked columns (e.g. `listed` + `photos` -> `ListedPhotosRow`).
pub fn child_picked_name(query_name: String, output: String) -> String {
  naming.pascal(query_name) <> naming.pascal(output) <> "Row"
}

/// Records (name and fields) for `with` children with picked columns, placed in the reads module.
pub fn child_records(
  app: App,
  query: NamedQuery,
) -> List(#(String, List(#(String, Ty)))) {
  case query.select.columns {
    None -> []
    Some(_) ->
      list.filter_map(children(app, query.select), fn(child) {
        case child_columns(app, query.select, child) {
          [] -> Error(Nil)
          columns ->
            Ok(#(
              child_picked_name(query.name, child.output),
              list.map(columns, fn(field_name) {
                #(child_label(app, field_name), column_ty(app, field_name))
              }),
            ))
        }
      })
  }
}

/// Full column type preserving `Option` and `List` wrappers.
pub fn column_ty(app: App, field_name: String) -> Ty {
  let base = field_base(app, field_name)
  case model.field_by_name(app.entities, field_name) {
    Some(field) -> {
      let repeated = case field.repeated {
        True -> list_of(base)
        False -> base
      }
      case field.optional {
        True -> option(repeated)
        False -> repeated
      }
    }
    None -> base
  }
}

/// Record fields (name and type) in SELECT order: picked row columns, `with` children, then `along` values.
/// Children with picked columns use `List(<child record>)`; others use `List(<child entity>)`.
pub fn picked_fields(app: App, query: NamedQuery) -> List(#(String, Ty)) {
  let select = query.select
  let columns =
    row_columns(app, select)
    |> list.map(fn(field_name) {
      #(picked_label(app, select, field_name), column_ty(app, field_name))
    })
  let attached =
    list.map(children(app, select), fn(child) {
      case child_columns(app, select, child) {
        [] -> #(child.output, list_of(child_entity_ty(app, child)))
        _ -> #(
          child.output,
          list_of(TyRef(None, child_picked_name(query.name, child.output))),
        )
      }
    })
  let alongs =
    list.map(select.along, fn(along) {
      case along {
        model.LDistance -> #("distance", float_ty)
        model.LRank -> #("rank", int_ty)
        model.LRunning(value) -> #("running", agg_base(app, value))
      }
    })
  list.flatten([columns, attached, alongs])
}

fn child_entity_ty(app: App, child: Child) -> Ty {
  option.unwrap(entity_ty(app, child.entity), TyRef(None, child.entity))
}

/// Record field labels only (used by the SQL layer for collision checks), in `picked_fields` order.
pub fn picked_labels(app: App, select: Select) -> List(String) {
  list.flatten([
    list.map(row_columns(app, select), picked_label(app, select, _)),
    list.map(children(app, select), fn(child) { child.output }),
    list.map(select.along, fn(along) {
      case along {
        model.LDistance -> "distance"
        model.LRank -> "rank"
        model.LRunning(_) -> "running"
      }
    }),
  ])
}

fn agg_base(app: App, value: model.Agg) -> Ty {
  case value {
    model.ACount -> int_ty
    model.ASum(field) -> field_base(app, field)
    model.AMin(field) -> field_base(app, field)
    model.AMax(field) -> field_base(app, field)
    model.AAvg(_) -> float_ty
  }
}

/// Aggregate result type. `Count` returns 0 on empty sets so it is not wrapped in `Option`.
pub fn agg_ty(app: App, value: model.Agg) -> Ty {
  case value {
    model.ACount -> int_ty
    _ -> option(agg_base(app, value))
  }
}

fn group_ty(app: App, value: model.Group) -> Ty {
  case value {
    model.GByField(field) ->
      case field_optional(app, field) {
        True -> option(field_base(app, field))
        False -> field_base(app, field)
      }
    model.GBucket(..) -> date()
    model.GVia(arrow_name) ->
      case model.arrow_by_name(app.arrows, arrow_name) {
        Some(arrow) ->
          option.unwrap(
            entity_ty(app, arrow.target_entity),
            TyRef(None, "String"),
          )
        None -> TyRef(None, "String")
      }
  }
}

/// Infers the read function's return type statically from the query shape.
pub fn out(app: App, query: NamedQuery) -> Ty {
  let select = query.select
  case select.group, select.agg {
    [], [] -> {
      let single = row(app, query)
      case select.limit {
        model.LPaged(..) -> page(single)
        model.LFirst(1) -> option(single)
        model.LFirst(_) -> list_of(single)
        model.LNoLimit -> list_of(single)
        model.LFirstPerGroup(_, by) ->
          list_of(TyTuple([group_ty(app, by), list_of(single)]))
      }
    }
    [], aggs ->
      case aggs {
        [single] -> agg_ty(app, single)
        many -> TyTuple(list.map(many, agg_ty(app, _)))
      }
    groups, aggs ->
      list_of(
        TyTuple(list.append(
          list.map(groups, group_ty(app, _)),
          list.map(aggs, agg_ty(app, _)),
        )),
      )
  }
}

// ── Parameter types ─────────────────────────────────────────────────────────

pub type Param {
  Param(label: String, ty: Ty)
}

/// Parameters are ordered by first appearance in the query value.
pub fn params(app: App, select: Select) -> List(Param) {
  let found =
    list.flatten([
      list.flat_map(select.where, cond_params(app, _)),
      list.flat_map(select.having, fn(entry) {
        let #(_, value, operand) = entry
        case operand {
          model.OpParam(name) -> [Param(naming.snake(name), agg_ty(app, value))]
          _ -> []
        }
      }),
      list.flat_map(select.order, fn(order) {
        case order {
          model.ONearest(field, model.OpParam(name)) -> [
            Param(naming.snake(name), field_base(app, field)),
          ]
          _ -> []
        }
      }),
      limit_params(app, select.limit),
    ])
  dedupe(found, [])
}

fn limit_params(app: App, limit: model.Limit) -> List(Param) {
  case limit {
    model.LPaged(size: size, after: after) ->
      list.flatten([
        case size {
          model.OpParam(name) -> [Param(naming.snake(name), int_ty)]
          _ -> []
        },
        case after {
          model.OpParam(name) -> [Param(naming.snake(name), option(cursor()))]
          _ -> []
        },
      ])
    _ -> {
      let _ = app
      []
    }
  }
}

fn cond_params(app: App, cond: model.Cond) -> List(Param) {
  case cond {
    model.CEq(field, operand)
    | model.CNe(field, operand)
    | model.CLt(field, operand)
    | model.CLe(field, operand)
    | model.CGt(field, operand)
    | model.CGe(field, operand)
    | model.CIn(field, operand)
    | model.CContains(field, operand) ->
      case operand {
        model.OpParam(name) -> [
          Param(naming.snake(name), field_base(app, field)),
        ]
        _ -> []
      }
    model.CEqOrNull(field, operand) ->
      case operand {
        model.OpParam(name) -> [
          Param(naming.snake(name), option(field_base(app, field))),
        ]
        _ -> []
      }
    model.CHas(_, inner) | model.CHasNone(_, inner) ->
      list.flat_map(inner, cond_params(app, _))
    _ -> []
  }
}

fn dedupe(remaining: List(Param), seen: List(String)) -> List(Param) {
  case remaining {
    [] -> []
    [first, ..rest] ->
      case list.contains(seen, first.label) {
        True -> dedupe(rest, seen)
        False -> [first, ..dedupe(rest, [first.label, ..seen])]
      }
  }
}
