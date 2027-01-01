//// Mapping for `server.storage`: Postgres schema placement for entity tables and column storage
//// overrides. The placeholder contract (one placeholder per property, encoded via codec) stays
//// unchanged; splitting and mapping happen on the SQL side.

import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import yumemi_gen/internal/model
import yumemi_gen/internal/naming

/// Applies column name overrides (`Column`), split columns (`Split`), and schema overrides (`InSchema`)
/// to entities and their `FieldDef`s. Split columns are stored as a single `a,b` string: INSERT/RETURNING
/// emit them in order, while UPDATE uses tuple assignment.
pub fn apply(
  entities: List(model.Entity),
  rows: List(model.Storage),
) -> List(model.Entity) {
  list.map(entities, fn(entity) {
    let fields =
      list.map(entity.fields, fn(field) {
        case column_of(rows, entity, field) {
          Some(column) -> model.FieldDef(..field, column: column)
          None -> field
        }
      })
    let schema =
      list.find_map(rows, fn(row) {
        case row {
          model.InSchema(entity: module, schema: schema)
            if module == entity.module
          -> Ok(schema)
          _ -> Error(Nil)
        }
      })
      |> result.unwrap(entity.schema)
    model.Entity(..entity, fields: fields, schema: schema)
  })
}

/// Schema-qualified table name (e.g. `app.article`, or `public.course` when overridden with `InSchema`).
pub fn table(entity: model.Entity) -> String {
  entity.schema <> "." <> entity.table
}

/// Schema-qualified relation for generated reads: `<schema>.<relation>` when `ReadFrom` is set
/// (e.g. `app.store_view`), otherwise `table`. Verbs always write to the table, so only reads use this.
pub fn read_table(app: model.App, entity: model.Entity) -> String {
  case read_from(app, entity) {
    Some(relation) -> entity.schema <> "." <> relation
    None -> table(entity)
  }
}

/// Relation name from `ReadFrom` (without schema), or `None`.
pub fn read_from(app: model.App, entity: model.Entity) -> Option(String) {
  list.find_map(app.server.storage, fn(row) {
    case row {
      model.ReadFrom(entity: module, relation: relation)
        if module == entity.module
      -> Ok(relation)
      _ -> Error(Nil)
    }
  })
  |> option.from_result
}

/// Names of `Derived` properties that generated reads cannot fetch — i.e., `Derived` properties on
/// entities read from their base table. Entities with `ReadFrom` expose them as view columns, so this is empty.
pub fn unread(app: model.App, entity: model.Entity) -> List(String) {
  case read_from(app, entity) {
    Some(_) -> []
    None -> derived(app, entity)
  }
}

/// Whether a single field belongs to a `Derived` property that generated reads cannot fetch (`unread` per field).
pub fn unread_field(app: model.App, field: model.FieldDef) -> Bool {
  case model.entity_by_name(app.entities, field.entity_name) {
    None -> False
    Some(entity) ->
      list.any(unread(app, entity), fn(property) {
        owns(entity, property, field)
      })
  }
}

/// Names of `Derived` properties (not stored as table columns), or empty list.
pub fn derived(app: model.App, entity: model.Entity) -> List(String) {
  list.filter_map(app.server.storage, fn(row) {
    case row {
      model.DerivedProp(entity: module, property: property)
        if module == entity.module
      -> Ok(property)
      _ -> Error(Nil)
    }
  })
}

/// Whether a single field belongs to a `Derived` property.
pub fn derived_field(app: model.App, field: model.FieldDef) -> Bool {
  case model.entity_by_name(app.entities, field.entity_name) {
    None -> False
    Some(entity) ->
      list.any(derived(app, entity), fn(property) {
        owns(entity, property, field)
      })
  }
}

/// Returns an `App` containing only stored table columns by stripping `Derived` properties and fields.
/// Used for verbs, `Draft`, and `Created` so derived properties are excluded from INSERT/UPDATE/RETURNING
/// and those types. Returns `app` unchanged when no `Derived` declarations exist.
pub fn tabled(app: model.App) -> model.App {
  let derived_rows =
    list.filter(app.server.storage, fn(row) {
      case row {
        model.DerivedProp(..) -> True
        _ -> False
      }
    })
  case derived_rows {
    [] -> app
    _ ->
      model.App(
        ..app,
        entities: list.map(app.entities, fn(entity) {
          case derived(app, entity) {
            [] -> entity
            names ->
              model.Entity(
                ..entity,
                props: list.filter(entity.props, fn(prop) {
                  !list.contains(names, prop.name)
                }),
                fields: list.filter(entity.fields, fn(field) {
                  !list.any(names, fn(name) { owns(entity, name, field) })
                }),
              )
          }
        }),
      )
  }
}

fn column_of(
  rows: List(model.Storage),
  entity: model.Entity,
  field: model.FieldDef,
) -> Option(String) {
  list.find_map(rows, fn(row) {
    case row {
      model.ColumnName(entity: module, property: property, column: column) ->
        case module == entity.module && owns(entity, property, field) {
          True -> Ok(column)
          False -> Error(Nil)
        }
      model.SplitColumns(entity: module, property: property, columns: columns) ->
        case module == entity.module && owns(entity, property, field) {
          True -> Ok(string.join(list.map(columns, fn(pair) { pair.1 }), ","))
          False -> Error(Nil)
        }
      _ -> Error(Nil)
    }
  })
  |> option.from_result
}

fn owns(entity: model.Entity, property: String, field: model.FieldDef) -> Bool {
  field.name == entity.name <> naming.pascal(property)
}

fn row_for(
  app: model.App,
  field: model.FieldDef,
) -> Option(#(model.Entity, model.Storage)) {
  case model.entity_by_name(app.entities, field.entity_name) {
    None -> None
    Some(entity) ->
      list.find(app.server.storage, fn(row) {
        case row {
          model.TextSum(entity: module, property: property, ..)
          | model.SplitColumns(entity: module, property: property, ..)
          | model.ArrayColumn(entity: module, property: property, ..) ->
            module == entity.module && owns(entity, property, field)
          _ -> False
        }
      })
      |> option.from_result
      |> option.map(fn(row) { #(entity, row) })
  }
}

/// SQL type override for a column (`Text` -> `text`, `Array` -> `<element>[]`).
pub fn sql_type(app: model.App, field: model.FieldDef) -> Option(String) {
  case row_for(app, field) {
    Some(#(_, model.TextSum(..))) -> Some("text")
    Some(#(_, model.ArrayColumn(element: element, ..))) -> Some(element <> "[]")
    _ -> None
  }
}

/// Expands one placeholder into column value expressions (`Split` produces one per column;
/// `Text` maps snake_case constructor names to column values via `CASE`).
pub fn values(
  app: model.App,
  field: model.FieldDef,
  placeholder: String,
) -> Option(List(String)) {
  case row_for(app, field) {
    Some(#(_, model.SplitColumns(columns: columns, ..))) ->
      Some(
        list.map(columns, fn(pair) {
          "(" <> placeholder <> "::jsonb->>'" <> pair.0 <> "')"
        }),
      )
    Some(#(_, model.TextSum(values: pairs, ..))) ->
      Some([
        "(CASE "
        <> placeholder
        <> "::text "
        <> string.join(
          list.map(pairs, fn(pair) {
            "WHEN '" <> naming.snake(pair.0) <> "' THEN '" <> pair.1 <> "'"
          }),
          " ",
        )
        <> " ELSE "
        <> placeholder
        <> "::text END)",
      ])
    _ -> None
  }
}

/// `(constructor, column_value)` pairs declared by `Text`, or empty list.
pub fn text_values(
  app: model.App,
  entity: model.Entity,
  property: String,
) -> List(#(String, String)) {
  list.find_map(app.server.storage, fn(row) {
    case row {
      model.TextSum(entity: module, property: name, values: values)
        if module == entity.module && name == property
      -> Ok(values)
      _ -> Error(Nil)
    }
  })
  |> option.from_result
  |> option.unwrap([])
}

/// `(record_field, column_name)` pairs declared by `Split`, or empty list.
pub fn split_columns(
  app: model.App,
  entity: model.Entity,
  property: String,
) -> List(#(String, String)) {
  list.find_map(app.server.storage, fn(row) {
    case row {
      model.SplitColumns(entity: module, property: name, columns: columns)
        if module == entity.module && name == property
      -> Ok(columns)
      _ -> Error(Nil)
    }
  })
  |> option.from_result
  |> option.unwrap([])
}
