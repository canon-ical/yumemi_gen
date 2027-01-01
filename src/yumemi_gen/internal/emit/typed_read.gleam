//// Generated row-mapping reads (`server.reads` `Read`). When `returns` is an Entity
//// (`List(e.E)`, `Option(e.E)`, or `e.E`), rows are decoded with the codec's Entity
//// decoder (through `storage` column mappings): a row `'<service>/<query>':{key,args,allow:[],out,columns}`
//// is added to the runtime read table, and the Gleam wrapper is placed in
//// `gen/reads/<service>.gleam` alongside `ManualRead`. SQL lives in the app's
//// `db/queries/<service>/<query>.sql` (`$n` follows `args` order).
////
//// `args` type strings use the same mapping table as manual verbs (`manual_verb.slot_of`).
//// `List(...)` becomes a jsonb parameter whose value-type elements pass through `encode_<name>`.
//// `yumemi.At` and `yumemi.NewKey` are not allowed in read arguments.
//// `e.E` requires exactly one row (404 `not_found` when empty); `Option(e.E)` takes the first row.
//// At runtime, the first row is checked to contain all columns required by the decoder (catching `SELECT *`).
////
//// When `returns` is an app record (a single-variant non-Entity record under `src/`),
//// columns are matched by field name and decoded via the value mapping table (value types,
//// `Option`, `List`, `Key(<Entity>)`). Scalar value types (`Option(T)`, `List(T)`, bare types)
//// map from a single column. Types are resolved through `imports`, the record module's imports,
//// and type aliases (`pub type X = ...`). Runtime `out` emits `['row', r => ...]`, and
//// `gen/runtime.mjs` imports the record module.
////
//// Tuples `#(...)` (inline or via `pub type X = #(...)`) map by column position; `width` is
//// the tuple arity. Non-optional fields, bare value types, and tuple elements reject NULL via
//// `nonnull` (column name or position) with 503 rather than silently coercing. Element NULLs in
//// `List` fields also fail loudly. Entity `Read` declarations similarly record non-optional
//// property columns in `nonnull` (while `List` properties map NULL to `[]`, matching codec).
////
//// Validation rules (exit 4, or exit 3 when the SQL file is missing): unknown `service`,
//// duplicate `query` name within a service (including collisions with Service queries and
//// `ManualRead`), invalid `query` or `args` identifiers, unknown `args` type strings,
//// `returns` module missing from `imports`, missing Entity decoder or DO-backed Entity,
//// SQL pointing to generated or root SQL, more `$n` placeholders than `args`, SELECT columns
//// mismatching Entity/record fields, or unnamed expressions without `AS` (`SELECT *` / `t.*`
//// are checked at runtime). Additional checks reject unresolvable/unsupported return types
//// (sums, opaque/generic types, Entity aliases, nested `Option`/`List`), unsupported field
//// types (nested records/sums/tuples/Entities, double wrappers), multi-column scalar reads,
//// tuple arity mismatches, duplicate tuple column names, and numeric-only column names
//// (which JS objects reorder as array indices).
//// Apps without `Read` declarations emit nothing extra.

import glance
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import yumemi_gen/internal/emit/codec
import yumemi_gen/internal/emit/manual_verb
import yumemi_gen/internal/glance_util
import yumemi_gen/internal/layout
import yumemi_gen/internal/model.{type App, type Entity}
import yumemi_gen/internal/source.{type Unit}
import yumemi_gen/internal/stop.{type Note, Note}
import yumemi_gen/internal/storage

/// Cardinality wrapper for `returns`: `List(e.E)`, `Option(e.E)`, or `e.E`.
pub type Shape {
  Many
  Maybe
  One
}

/// Parsed `returns` target: `Rows` for an Entity, `Unimported` when its module is missing
/// from `imports`, or `Typed` for app records, value types, and tuples (`inner` is unwrapped).
pub type Returns {
  Rows(entity: Entity, shape: Shape)
  Unimported(entity: Entity, written: String)
  Typed(shape: Shape, inner: String)
}

pub fn returns_of(app: App, read: model.Read) -> Returns {
  let text = string.trim(read.returns)
  let #(inner, shape) = case wrapped(text, "List(") {
    Ok(inner) -> #(inner, Many)
    Error(_) ->
      case wrapped(text, "Option(") {
        Ok(inner) -> #(inner, Maybe)
        Error(_) -> #(text, One)
      }
  }
  let inner = string.trim(inner)
  let #(alias, name) = case string.split_once(inner, ".") {
    Ok(#(alias, name)) -> #(Some(alias), name)
    Error(_) -> #(None, inner)
  }
  // Resolve type names via `imports` so an app type sharing an Entity's name (e.g. `digest.Note`) is not treated as an Entity.
  let found = case string.contains(text, "#(") {
    True -> Error(Nil)
    False -> lookup(Scope(None, read_imports(app, read)), alias, name)
  }
  let entity =
    list.find(app.entities, fn(entity) {
      case found {
        Ok(#(path, real)) ->
          path == "entity/" <> entity.module && real == entity.type_name
        Error(_) ->
          entity.type_name == name
          && option.unwrap(alias, entity.module) == entity.module
      }
    })
  case string.contains(text, "#("), found, entity {
    False, Ok(_), Ok(entity) -> Rows(entity: entity, shape: shape)
    False, Error(_), Ok(entity) -> Unimported(entity: entity, written: inner)
    _, _, _ -> Typed(shape: shape, inner: inner)
  }
}

/// Parse declared `imports` lines with glance, rewriting relocated Service/Entity paths
/// to internal keys (same rule `gen/layout` applies to handwritten imports).
fn read_imports(app: App, read: model.Read) -> List(glance.Import) {
  case
    glance.module(string.join(
      list.map(read.imports, fn(line) { "import " <> line }),
      "\n",
    ))
  {
    Ok(module) ->
      list.map(module.imports, fn(item) {
        layout.key_import(item.definition, app.moved)
      })
    Error(_) -> []
  }
}

fn wrapped(text: String, head: String) -> Result(String, Nil) {
  case string.starts_with(text, head) && string.ends_with(text, ")") {
    True -> Ok(string.drop_end(string.drop_start(text, string.length(head)), 1))
    False -> Error(Nil)
  }
}

/// `Read` entries for a Service that get generated wrappers (Entity, app record, value type, or tuple),
/// paired with whether `Option` must be imported. Entities missing from `imports` are skipped (reported during validation).
pub fn mouth_reads(app: App, service: String) -> List(#(model.Read, Bool)) {
  app.server.generated_reads
  |> list.filter(fn(read) { read.service == service })
  |> list.filter_map(fn(read) {
    case returns_of(app, read) {
      Rows(..) | Typed(..) -> Ok(#(read, needs_option(app, read)))
      Unimported(..) -> Error(Nil)
    }
  })
}

/// Whether the wrapper's return signature requires an unqualified `Option` import
/// (top-level `Option(...)` or `Option(...)` inside a tuple field).
fn needs_option(app: App, read: model.Read) -> Bool {
  case returns_of(app, read) {
    Rows(_, Maybe) | Typed(Maybe, _) -> True
    Typed(..) -> string.contains(read.returns, "#(") && option_written(read)
    _ -> False
  }
}

/// Return true if `text` contains an unqualified `Option(` (`option.Option(` comes from declared imports).
fn option_written(read: model.Read) -> Bool {
  let parts = string.split(read.returns, "Option(")
  list.take(parts, list.length(parts) - 1)
  |> list.any(fn(before) { !string.ends_with(before, ".") })
}

/// `Read` lines included in the wrapper module's input hash.
pub fn hash_rows(reads: List(model.Read)) -> String {
  reads
  |> list.map(fn(read) {
    string.join(
      [
        read.service,
        read.query,
        string.join(list.map(read.args, fn(arg) { arg.0 <> ":" <> arg.1 }), ","),
        read.returns,
        string.join(read.imports, ","),
      ],
      "|",
    )
  })
  |> string.join("\n")
}

/// Rows appended to the `reads` table in `emit/runtime`.
/// Parameters map in `args` order to `['enc', valueType]` (`['enc']` for `Key`/primitives) or `['json', valueType]` for `List(...)`.
/// Entities use `['list'|'option'|'single', ['entity', '<module>']]` with `columns` (omitted when overridden by `decode_<module>`).
/// Records/value types/tuples use `['row', r => ...]` with `columns` (record) or `width` (1 for scalar, arity for tuple).
/// `nonnull` lists columns that must not be NULL (names for Entity/record, positions for scalar/tuple).
pub fn runtime_rows(app: App, units: List(Unit)) -> List(String) {
  app.server.generated_reads
  |> list.filter_map(fn(read) {
    case returns_of(app, read) {
      Rows(entity, shape) -> Ok(row(app, read, entity, shape))
      Typed(shape, inner) ->
        case target(app, units, read, inner) {
          Ok(found) ->
            case written(found) {
              True -> Ok(typed_row(app, read, shape, found))
              False -> Error(Nil)
            }
          Error(_) -> Error(Nil)
        }
      _ -> Error(Nil)
    }
  })
}

fn holes(app: App, read: model.Read) -> String {
  list.map(read.args, fn(arg) {
    case manual_verb.slot_of(app, arg.0, arg.1) {
      Ok(manual_verb.Arg(json: True, scalar: Some(name), ..)) ->
        "['json','" <> name <> "']"
      Ok(manual_verb.Arg(json: True, ..)) -> "['json']"
      Ok(manual_verb.Arg(scalar: Some(name), ..)) -> "['enc','" <> name <> "']"
      _ -> "['enc']"
    }
  })
  |> string.join(",")
}

fn row(app: App, read: model.Read, entity: Entity, shape: Shape) -> String {
  let key = read.service <> "/" <> read.query
  let head = case shape {
    Many -> "list"
    Maybe -> "option"
    One -> "single"
  }
  let columns = case codec.read_columns(app, entity) {
    Some(pairs) -> {
      let names =
        list.map(pairs, fn(pair) { "'" <> pair.1 <> "'" })
        |> list.unique
      ",columns:[" <> string.join(names, ",") <> "]"
    }
    None -> ""
  }
  " '"
  <> key
  <> "':{key:'"
  <> key
  <> "',args:["
  <> holes(app, read)
  <> "],allow:[],out:['"
  <> head
  <> "',['entity','"
  <> entity.module
  <> "']]"
  <> columns
  <> nonnull(list.map(entity_nonnull(app, entity), quote))
  <> "},\n"
}

/// Non-optional Entity property columns checked for NULL at runtime.
/// Excludes `Split`, payload, `Link`, and `List` properties (codec decodes NULL `List` JSONB as `[]`).
/// Payload sums check `<prop>_kind`. Returns empty for entities with a `decode_<module>` hook.
fn entity_nonnull(app: App, entity: Entity) -> List(String) {
  case codec.read_columns(app, entity) {
    None -> []
    Some(pairs) ->
      list.filter_map(pairs, fn(pair) {
        case list.find(entity.props, fn(prop) { prop.name == pair.0 }) {
          Ok(
            model.Prop(optional: False, repeated: False, kind: kind, ..) as prop,
          ) ->
            case storage.split_columns(app, entity, prop.name), kind {
              [_, ..], _ -> Error(Nil)
              _, model.RelProp(kind: model.Link, ..) -> Error(Nil)
              _, model.SumProp(payloads: [_, ..], ..) ->
                case pair.1 == prop.name <> "_kind" {
                  True -> Ok(pair.1)
                  False -> Error(Nil)
                }
              _, _ -> Ok(pair.1)
            }
          _ -> Error(Nil)
        }
      })
      |> list.unique
  }
}

fn quote(text: String) -> String {
  "'" <> text <> "'"
}

fn nonnull(items: List(String)) -> String {
  case items {
    [] -> ""
    _ -> ",nonnull:[" <> string.join(items, ",") <> "]"
  }
}

/// Whether the mapping contains a non-optional list whose element NULLs are reported via runtime `n`.
fn guarded(copy: Copy) -> Bool {
  case copy {
    Listed(Optional(_)) -> False
    Listed(_) -> True
    Optional(inner) -> guarded(inner)
    _ -> False
  }
}

fn lambda(copies: List(Copy)) -> String {
  case list.any(copies, guarded) {
    True -> "(r,n)=>"
    False -> "r=>"
  }
}

fn optional(copy: Copy) -> Bool {
  case copy {
    Optional(_) -> True
    _ -> False
  }
}

/// Build the runtime table row for record, value-type, and tuple reads.
/// Records emit `<module>.<Type>$<Variant>(...)`, scalars read the sole column, and tuples emit a JS array by position.
/// For `Option(<scalar>)`, a NULL value in the first row yields `None`.
fn typed_row(
  app: App,
  read: model.Read,
  shape: Shape,
  found: Target,
) -> String {
  let key = read.service <> "/" <> read.query
  let many = case shape {
    Many -> "list"
    Maybe -> "option"
    One -> "single"
  }
  let #(head, item, tail) = case found, shape {
    RecordOf(path, name, fields), _ -> {
      let copies = list.filter_map(fields, fn(field) { field.1 })
      #(
        many,
        lambda(copies)
          <> record_alias(path)
          <> "."
          <> name
          <> "$"
          <> name
          <> "("
          <> string.join(
          list.map(fields, fn(field) {
            case field.1 {
              Ok(copy) -> js(copy, "r." <> field.0, 0, field.0)
              Error(_) -> "undefined"
            }
          }),
          ",",
        )
          <> ")",
        ",columns:["
          <> string.join(list.map(fields, fn(field) { quote(field.0) }), ",")
          <> "]"
          <> nonnull(
          list.filter_map(fields, fn(field) {
            case field.1 {
              Ok(copy) ->
                case optional(copy) {
                  True -> Error(Nil)
                  False -> Ok(quote(field.0))
                }
              Error(_) -> Error(Nil)
            }
          }),
        ),
      )
    }
    TupleOf(elements), _ -> {
      let copies = list.filter_map(elements, fn(element) { element })
      let indexed = list.index_map(copies, fn(copy, index) { #(index, copy) })
      #(
        many,
        lambda(copies)
          <> "(p=>["
          <> string.join(
          list.map(indexed, fn(pair) {
            let at = int.to_string(pair.0)
            js(pair.1, "p[" <> at <> "]", 0, "#" <> int.to_string(pair.0 + 1))
          }),
          ",",
        )
          <> "])(Object.values(r))",
        ",width:"
          <> int.to_string(list.length(copies))
          <> nonnull(
          list.filter_map(indexed, fn(pair) {
            case optional(pair.1) {
              True -> Error(Nil)
              False -> Ok(int.to_string(pair.0))
            }
          }),
        ),
      )
    }
    Single(copy), Many -> #(
      "list",
      "r=>" <> js(copy, "Object.values(r)[0]", 0, "#1"),
      ",width:1,nonnull:[0]",
    )
    Single(copy), Maybe -> #(
      "one",
      "r=>" <> js(Optional(copy), "Object.values(r)[0]", 0, "#1"),
      ",width:1",
    )
    Single(copy), One -> #(
      "single",
      "r=>" <> js(copy, "Object.values(r)[0]", 0, "#1"),
      ",width:1,nonnull:[0]",
    )
  }
  " '"
  <> key
  <> "':{key:'"
  <> key
  <> "',args:["
  <> holes(app, read)
  <> "],allow:[],out:['"
  <> head
  <> "',['row',"
  <> item
  <> "]]"
  <> tail
  <> "},\n"
}

/// Record module imports prepended to `gen/runtime.mjs` (empty when no `Read` returns a record).
pub fn runtime_imports(app: App, units: List(Unit)) -> String {
  app.server.generated_reads
  |> list.filter_map(fn(read) {
    case returns_of(app, read) {
      Typed(_, inner) ->
        case target(app, units, read, inner) {
          Ok(RecordOf(path, _, _) as found) ->
            case written(found) {
              True -> Ok(path)
              False -> Error(Nil)
            }
          _ -> Error(Nil)
        }
      _ -> Error(Nil)
    }
  })
  |> list.unique
  |> list.sort(string.compare)
  |> list.map(fn(path) {
    "import * as " <> record_alias(path) <> " from '../" <> path <> ".mjs';\n"
  })
  |> string.concat
}

fn record_alias(path: String) -> String {
  "rec_" <> string.replace(path, "/", "$")
}

// ── Typed value mapping ─────────────────────────────────────────────────────

/// Mapping descriptor for a single value (`Leaf`, `ValueOf`, `Optional`, `Listed`).
pub type Copy {
  Leaf(String)
  ValueOf(name: String, int: Bool)
  Optional(Copy)
  Listed(Copy)
}

/// Resolved `returns` target: `RecordOf`, `Single` scalar/value type, or `TupleOf` (fields in positional order).
pub type Target {
  RecordOf(
    path: String,
    name: String,
    fields: List(#(String, Result(Copy, String))),
  )
  Single(Copy)
  TupleOf(elements: List(Result(Copy, #(String, String))))
}

/// Type resolution failure; `Unwritable` carries the reason the type cannot be mapped.
pub type Problem {
  Unwritable(String)
}

/// Type lookup scope (`path` is `None` when using only the declaration's `imports`).
type Scope {
  Scope(path: Option(String), imports: List(glance.Import))
}

type Resolved {
  Value(Copy)
  RecordType(
    path: String,
    name: String,
    fields: List(#(String, glance.Type)),
    scope: Scope,
  )
  Elements(types: List(glance.Type), scope: Scope)
}

/// Return true if all fields are mappable.
fn written(found: Target) -> Bool {
  case found {
    RecordOf(_, _, fields) ->
      list.all(fields, fn(field) { result.is_ok(field.1) })
    TupleOf(elements) -> list.all(elements, result.is_ok)
    Single(_) -> True
  }
}

/// Resolve the unwrapped `returns` type through declared imports, module imports, and type aliases.
pub fn target(
  app: App,
  units: List(Unit),
  read: model.Read,
  inner: String,
) -> Result(Target, Problem) {
  case parse_type(inner) {
    Error(_) -> Error(Unwritable("cannot parse the type text"))
    Ok(parsed) ->
      case
        resolve(app, units, Scope(None, read_imports(app, read)), parsed, 0)
      {
        Error(problem) -> Error(problem)
        Ok(Value(copy)) ->
          case copy {
            Leaf(_) | ValueOf(..) -> Ok(Single(copy))
            _ ->
              Error(Unwritable(
                "only one outer List(…) or Option(…) wrapper (an inner Option or List is not mapped)",
              ))
          }
        Ok(RecordType(path, name, fields, scope)) ->
          Ok(RecordOf(
            path: path,
            name: name,
            fields: list.map(fields, fn(field) {
              #(
                field.0,
                slot(app, units, scope, field.1)
                  |> result.map_error(fn(_) { type_text(field.1) }),
              )
            }),
          ))
        Ok(Elements(types, scope)) ->
          Ok(
            TupleOf(
              list.map(types, fn(type_) {
                slot(app, units, scope, type_)
                |> result.map_error(fn(reason) { #(type_text(type_), reason) })
              }),
            ),
          )
      }
  }
}

/// Resolve one record or tuple field mapping, returning an error reason if unsupported.
fn slot(
  app: App,
  units: List(Unit),
  scope: Scope,
  type_: glance.Type,
) -> Result(Copy, String) {
  case resolve(app, units, scope, type_, 0) {
    Ok(Value(copy)) ->
      case allowed(copy) {
        True -> Ok(copy)
        False ->
          Error("wrappers go up to Option(…), List(…) and Option(List(…))")
      }
    Ok(RecordType(..)) -> Error("a nested record")
    Ok(Elements(..)) -> Error("a nested tuple")
    Error(Unwritable(reason)) -> Error(reason)
  }
}

/// Field wrapper shapes: bare value, `Option(T)`, `List(T)`, or `Option(List(T))`.
fn allowed(copy: Copy) -> Bool {
  case copy {
    Leaf(_) | ValueOf(..) -> True
    Optional(Leaf(_)) | Optional(ValueOf(..)) -> True
    Listed(Leaf(_)) | Listed(ValueOf(..)) -> True
    Optional(Listed(Leaf(_))) | Optional(Listed(ValueOf(..))) -> True
    _ -> False
  }
}

fn parse_type(text: String) -> Result(glance.Type, Nil) {
  case glance.module("type T = " <> text) {
    Ok(glance.Module(type_aliases: [alias], ..)) -> Ok(alias.definition.aliased)
    _ -> Error(Nil)
  }
}

fn resolve(
  app: App,
  units: List(Unit),
  scope: Scope,
  type_: glance.Type,
  depth: Int,
) -> Result(Resolved, Problem) {
  case type_, depth > 16 {
    _, True -> Error(Unwritable("the type alias is too deep"))
    glance.TupleType(elements: elements, ..), _ -> Ok(Elements(elements, scope))
    glance.NamedType(name: name, module: None, parameters: parameters, ..), _
      if name == "String" || name == "Int" || name == "Float" || name == "Bool"
    ->
      case parameters {
        [] -> Ok(Value(Leaf(name)))
        _ -> Error(Unwritable(name <> " with type arguments"))
      }
    glance.NamedType(name: "List", module: None, parameters: [inner], ..), _ ->
      wrap_value(app, units, scope, inner, depth, Listed)
    glance.NamedType(name: name, module: module, parameters: parameters, ..), _
    ->
      case lookup(scope, module, name) {
        Error(_) ->
          Error(Unwritable(
            "the module of type " <> type_text(type_) <> " is not in imports",
          ))
        Ok(#(path, real)) ->
          named(app, units, scope, path, real, parameters, type_, depth)
      }
    _, _ ->
      Error(Unwritable("type " <> type_text(type_) <> " cannot be mapped"))
  }
}

fn wrap_value(
  app: App,
  units: List(Unit),
  scope: Scope,
  inner: glance.Type,
  depth: Int,
  wrap: fn(Copy) -> Copy,
) -> Result(Resolved, Problem) {
  case resolve(app, units, scope, inner, depth + 1) {
    Ok(Value(copy)) -> Ok(Value(wrap(copy)))
    Ok(RecordType(..)) ->
      Error(Unwritable(
        "record " <> type_text(inner) <> " inside a wrapper cannot be mapped",
      ))
    Ok(Elements(..)) ->
      Error(Unwritable(
        "tuple "
        <> type_text(inner)
        <> " inside a wrapper cannot be mapped (a tuple goes only inside an outer List(…) or Option(…))",
      ))
    Error(problem) -> Error(problem)
  }
}

fn named(
  app: App,
  units: List(Unit),
  scope: Scope,
  path: String,
  name: String,
  parameters: List(glance.Type),
  written: glance.Type,
  depth: Int,
) -> Result(Resolved, Problem) {
  case path, name, parameters {
    "gleam/option", "Option", [inner] ->
      wrap_value(app, units, scope, inner, depth, Optional)
    "yumemi/time", "Datetime", [] | "yumemi/time", "Date", [] ->
      Ok(Value(Leaf(name)))
    "yumemi/party", "PartyId", [] -> Ok(Value(Leaf(name)))
    "yumemi/er", "Key", [glance.NamedType(name: target, module: module, ..)] ->
      case lookup(scope, module, target) {
        Ok(#("entity/" <> _, real)) ->
          case list.any(app.entities, fn(entity) { entity.type_name == real }) {
            True -> Ok(Value(Leaf("Key")))
            False -> Error(Unwritable(real <> " inside Key is not an Entity"))
          }
        _ ->
          Error(Unwritable(
            type_text(written) <> " inside Key is not a type of entity/",
          ))
      }
    "gen/types/" <> _, _, [] ->
      case model.value_type_by_name(app.value_types, name) {
        Some(value) ->
          Ok(Value(ValueOf(value.name, value.backing == model.IntValue)))
        None ->
          Error(Unwritable("value type " <> name <> " is not in types.gleam"))
      }
    "entity/" <> module, _, _ if module != "" ->
      case
        list.any(app.entities, fn(entity) {
          entity.module == module && entity.type_name == name
        })
      {
        True ->
          Error(Unwritable(
            "an alias or field that wraps Entity "
            <> name
            <> " cannot be mapped (write an Entity as e.E in returns)",
          ))
        // Non-Entity types placed under `entity/` resolve like regular app types.
        False -> local_type(app, units, path, name, parameters, written, depth)
      }
    _, _, _ -> local_type(app, units, path, name, parameters, written, depth)
  }
}

/// Look up a type in a module under `src/`: follow aliases and extract fields for records.
fn local_type(
  app: App,
  units: List(Unit),
  path: String,
  name: String,
  parameters: List(glance.Type),
  written: glance.Type,
  depth: Int,
) -> Result(Resolved, Problem) {
  case list.find(units, fn(unit) { unit.path == path }) {
    Error(_) ->
      Error(Unwritable("type " <> type_text(written) <> " is not in src/"))
    Ok(unit) -> {
      let local =
        Scope(
          Some(path),
          list.map(unit.module.imports, fn(item) { item.definition }),
        )
      case
        glance_util.find_type_alias(unit.module, name),
        glance_util.find_custom_type(unit.module, name)
      {
        Some(alias), _ ->
          case alias.parameters, parameters {
            [], [] -> resolve(app, units, local, alias.aliased, depth + 1)
            _, _ ->
              Error(Unwritable(
                "alias " <> name <> " with type parameters cannot be mapped",
              ))
          }
        None, Some(custom) -> record_type(path, custom, local)
        None, None ->
          Error(Unwritable("type " <> name <> " is not in " <> path))
      }
    }
  }
}

/// Public single-variant record with all fields labeled and no type parameters.
fn record_type(
  path: String,
  custom: glance.CustomType,
  scope: Scope,
) -> Result(Resolved, Problem) {
  case custom {
    glance.CustomType(publicity: glance.Private, ..) ->
      Error(Unwritable(custom.name <> " is not pub"))
    glance.CustomType(opaque_: True, ..) ->
      Error(Unwritable(custom.name <> " is opaque"))
    glance.CustomType(parameters: [_, ..], ..) ->
      Error(Unwritable(custom.name <> " has type parameters"))
    glance.CustomType(variants: [variant], ..) -> {
      let fields =
        list.filter_map(variant.fields, fn(field) {
          case field {
            glance.LabelledVariantField(item: item, label: label) ->
              Ok(#(label, item))
            glance.UnlabelledVariantField(..) -> Error(Nil)
          }
        })
      case list.length(fields) == list.length(variant.fields) {
        True ->
          case variant.name == custom.name {
            True -> Ok(RecordType(path, variant.name, fields, scope))
            False ->
              Error(Unwritable(
                "the constructor name "
                <> variant.name
                <> " of "
                <> custom.name
                <> " differs from the type name",
              ))
          }
        False -> Error(Unwritable(custom.name <> " has unlabelled fields"))
      }
    }
    _ ->
      Error(Unwritable(custom.name <> " is a sum with 2 or more constructors"))
  }
}

/// Resolve a type's module from its qualifier, unqualified imports, or the enclosing record module.
fn lookup(
  scope: Scope,
  module: Option(String),
  name: String,
) -> Result(#(String, String), Nil) {
  case module {
    Some(qualifier) ->
      list.find_map(scope.imports, fn(item) {
        case import_alias(item) == qualifier {
          True -> Ok(#(item.module, name))
          False -> Error(Nil)
        }
      })
    None ->
      case
        list.find_map(scope.imports, fn(item) {
          list.find_map(item.unqualified_types, fn(type_) {
            case option.unwrap(type_.alias, type_.name) == name {
              True -> Ok(#(item.module, type_.name))
              False -> Error(Nil)
            }
          })
        })
      {
        Ok(found) -> Ok(found)
        Error(_) ->
          case name, scope.path {
            "Option", _ -> Ok(#("gleam/option", "Option"))
            _, Some(path) -> Ok(#(path, name))
            _, None -> Error(Nil)
          }
      }
  }
}

fn import_alias(item: glance.Import) -> String {
  case item.alias {
    Some(glance.Named(alias)) -> alias
    Some(glance.Discarded(alias)) -> "_" <> alias
    None ->
      case list.last(string.split(item.module, "/")) {
        Ok(last) -> last
        Error(_) -> item.module
      }
  }
}

/// Format a type reference for diagnostic messages.
fn type_text(type_: glance.Type) -> String {
  case type_ {
    glance.NamedType(name: name, module: module, parameters: parameters, ..) ->
      option.unwrap(option.map(module, fn(module) { module <> "." }), "")
      <> name
      <> case parameters {
        [] -> ""
        _ -> "(" <> string.join(list.map(parameters, type_text), ", ") <> ")"
      }
    glance.TupleType(elements: elements, ..) ->
      "#(" <> string.join(list.map(elements, type_text), ", ") <> ")"
    glance.FunctionType(parameters: parameters, return: return, ..) ->
      "fn("
      <> string.join(list.map(parameters, type_text), ", ")
      <> ") -> "
      <> type_text(return)
    glance.VariableType(name: name, ..) -> name
    glance.HoleType(name: name, ..) -> name
  }
}

/// JS expression converting column value `value` into a Gleam value (matching codec decoders).
/// `where` labels the field name or tuple slot (`#1`) for non-null list element errors.
fn js(copy: Copy, value: String, depth: Int, where: String) -> String {
  let next = "v" <> int.to_string(depth)
  case copy {
    Leaf("Int") | Leaf("Float") -> "Number(" <> value <> ")"
    Leaf("Bool") -> "Boolean(" <> value <> ")"
    Leaf("String") -> "String(" <> value <> ")"
    Leaf("Datetime") ->
      "c.checked(c.time.datetime(String(c.timeText(" <> value <> "))))"
    Leaf("Date") ->
      "c.checked(c.time.date(c.dateText(" <> value <> ").slice(0,10)))"
    Leaf("PartyId") -> "c.checked(c.party.parse(String(" <> value <> ")))"
    Leaf(_) -> "c.er.key(String(" <> value <> "))"
    ValueOf(name, True) -> "c.parse('" <> name <> "',Number(" <> value <> "))"
    ValueOf(name, False) -> "c.parse('" <> name <> "',String(" <> value <> "))"
    Optional(inner) ->
      "c.option("
      <> value
      <> ","
      <> next
      <> "=>"
      <> js(inner, next, depth + 1, where)
      <> ")"
    Listed(inner) -> {
      let element = case inner {
        Optional(_) -> next
        _ -> "n(" <> next <> ",'" <> where <> "[]')"
      }
      "c.toList((Array.isArray("
      <> value
      <> ")?"
      <> value
      <> ":typeof "
      <> value
      <> "==='string'?JSON.parse("
      <> value
      <> "):[]).map("
      <> next
      <> "=>"
      <> js(inner, element, depth + 1, where)
      <> "))"
    }
  }
}

// ── SELECT column names ────────────────────────────────────────────────────

/// One SELECT item: `Named` (unquoted names lowercased), `Star` (`*` / `t.*`), or `Unnamed` expression.
pub type Column {
  Named(String)
  Star
  Unnamed(String)
}

/// Column items from the first depth-0 SELECT list (returns `Error` if no top-level SELECT exists).
pub fn select_columns(sql: String) -> Result(List(Column), Nil) {
  let #(code, quoted) = lex(string.to_graphemes(sql), [], [])
  let items = depths(code, 0, [])
  case after_word(items, "select", " ") {
    Error(_) -> Error(Nil)
    Ok(rest) -> {
      let listed = until_end(rest, [], "")
      let listed = drop_quantifier(listed)
      Ok(
        split_commas(listed, [], [])
        |> list.map(fn(part) {
          string.trim(string.concat(list.map(part, fn(item) { item.0 })))
        })
        |> list.filter(fn(text) { text != "" })
        |> list.map(column_of(_, quoted)),
      )
    }
  }
}

/// Replace comments with spaces, strings with empty `''`, and quoted identifiers with `"<index>"`
/// (saving originals in `quoted`) so delimiters inside them do not split columns.
/// Unterminated comments, strings, or quotes run to EOF.
fn lex(
  chars: List(String),
  kept: List(String),
  quoted: List(String),
) -> #(List(String), List(String)) {
  case chars {
    [] -> #(list.reverse(kept), list.reverse(quoted))
    ["-", "-", ..rest] ->
      lex(
        list.drop_while(rest, fn(char) { char != "\n" && char != "\r\n" }),
        [" ", ..kept],
        quoted,
      )
    ["/", "*", ..rest] -> lex(block_comment(rest, 1), [" ", ..kept], quoted)
    // PostgreSQL `E'...'` strings escape quotes with backslashes.
    [e, "'", ..rest] if e == "E" || e == "e" ->
      case kept {
        [before, ..] ->
          case word_char(before) || before == "." {
            True -> lex(literal(rest), ["'", "'", e, ..kept], quoted)
            False -> lex(escaped(rest), ["'", "'", ..kept], quoted)
          }
        [] -> lex(escaped(rest), ["'", "'", ..kept], quoted)
      }
    // Keep an empty literal `''` so column counts stay accurate (e.g. `SELECT 'a', 1` remains 2 columns).
    ["'", ..rest] -> lex(literal(rest), ["'", "'", ..kept], quoted)
    ["$", ..rest] ->
      case dollar_tag(rest, []) {
        Ok(#(tag, after)) ->
          case string.split_once(string.concat(after), "$" <> tag <> "$") {
            Ok(#(_, tail)) ->
              lex(string.to_graphemes(tail), ["'", "'", ..kept], quoted)
            Error(_) -> #(list.reverse([" ", ..kept]), list.reverse(quoted))
          }
        Error(_) -> lex(rest, ["$", ..kept], quoted)
      }
    ["\"", ..rest] -> {
      let #(name, after) = quoted_name(rest, [])
      let mark = "\"" <> int.to_string(list.length(quoted)) <> "\""
      lex(after, list.append(list.reverse(string.to_graphemes(mark)), kept), [
        name,
        ..quoted
      ])
    }
    [char, ..rest] -> lex(rest, [char, ..kept], quoted)
  }
}

/// Advance past a `/* ... */` block comment (supporting PostgreSQL nesting).
fn block_comment(chars: List(String), depth: Int) -> List(String) {
  case chars {
    [] -> []
    ["*", "/", ..rest] if depth == 1 -> rest
    ["*", "/", ..rest] -> block_comment(rest, depth - 1)
    ["/", "*", ..rest] -> block_comment(rest, depth + 1)
    [_, ..rest] -> block_comment(rest, depth)
  }
}

/// Advance past a `'...'` string literal (`''` escapes a single quote).
fn literal(chars: List(String)) -> List(String) {
  case chars {
    [] -> []
    ["'", "'", ..rest] -> literal(rest)
    ["'", ..rest] -> rest
    [_, ..rest] -> literal(rest)
  }
}

/// Advance past an `E'...'` escape string literal (`\x` and `''` are escaped).
fn escaped(chars: List(String)) -> List(String) {
  case chars {
    [] -> []
    ["\\", _, ..rest] -> escaped(rest)
    ["'", "'", ..rest] -> escaped(rest)
    ["'", ..rest] -> rest
    [_, ..rest] -> escaped(rest)
  }
}

/// Parse a PostgreSQL dollar-quote tag (`$tag$`) starting after `$`; returns `Error` for `$1`.
fn dollar_tag(
  chars: List(String),
  tag: List(String),
) -> Result(#(String, List(String)), Nil) {
  case chars {
    ["$", ..rest] -> Ok(#(string.concat(list.reverse(tag)), rest))
    [char, ..rest] ->
      case
        string.contains(
          "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_",
          char,
        )
        || { tag != [] && string.contains("0123456789", char) }
      {
        True -> dollar_tag(rest, [char, ..tag])
        False -> Error(Nil)
      }
    [] -> Error(Nil)
  }
}

/// Read the body of a `"..."` quoted identifier (`""` escapes a double quote).
fn quoted_name(
  chars: List(String),
  kept: List(String),
) -> #(String, List(String)) {
  case chars {
    [] -> #(string.concat(list.reverse(kept)), [])
    ["\"", "\"", ..rest] -> quoted_name(rest, ["\"", ..kept])
    ["\"", ..rest] -> #(string.concat(list.reverse(kept)), rest)
    [char, ..rest] -> quoted_name(rest, [char, ..kept])
  }
}

/// Annotate each character with its parenthesis nesting depth (`(` and `)` use the outer depth).
fn depths(
  chars: List(String),
  depth: Int,
  kept: List(#(String, Int)),
) -> List(#(String, Int)) {
  case chars {
    [] -> list.reverse(kept)
    ["(", ..rest] -> depths(rest, depth + 1, [#("(", depth), ..kept])
    [")", ..rest] -> {
      let outer = int.max(depth - 1, 0)
      depths(rest, outer, [#(")", outer), ..kept])
    }
    [char, ..rest] -> depths(rest, depth, [#(char, depth), ..kept])
  }
}

fn word_char(char: String) -> Bool {
  string.contains(
    "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_$\"",
    char,
  )
}

/// Read a depth-0 word token (ASCII letters, digits, `_`, `$`, or `"`).
fn word_at(
  items: List(#(String, Int)),
  previous: String,
) -> Result(#(String, List(#(String, Int))), Nil) {
  case items {
    [#(char, 0), ..] ->
      case word_char(char) && !word_char(previous) && previous != "." {
        True -> {
          let run =
            list.take_while(items, fn(item) { word_char(item.0) && item.1 == 0 })
          Ok(#(
            string.lowercase(string.concat(list.map(run, fn(item) { item.0 }))),
            list.drop(items, list.length(run)),
          ))
        }
        False -> Error(Nil)
      }
    _ -> Error(Nil)
  }
}

/// Advance past a depth-0 keyword `word`.
fn after_word(
  items: List(#(String, Int)),
  word: String,
  previous: String,
) -> Result(List(#(String, Int)), Nil) {
  case word_at(items, previous) {
    Ok(#(found, rest)) if found == word -> Ok(rest)
    Ok(#(found, rest)) ->
      after_word(rest, word, string.slice(found, string.length(found) - 1, 1))
    Error(_) ->
      case items {
        [] -> Error(Nil)
        [item, ..rest] -> after_word(rest, word, item.0)
      }
  }
}

/// Slice until the end of the SELECT list (depth-0 FROM/clause keyword or `;`).
/// Tracks `last` so `IS [NOT] DISTINCT FROM` does not terminate the list early.
fn until_end(
  items: List(#(String, Int)),
  kept: List(#(String, Int)),
  last: String,
) -> List(#(String, Int)) {
  let previous = case kept {
    [item, ..] -> item.0
    [] -> " "
  }
  case items {
    [] -> list.reverse(kept)
    [#(";", 0), ..] -> list.reverse(kept)
    [item, ..rest] ->
      case word_at(items, previous) {
        Ok(#(found, _)) ->
          case
            list.contains(ends, found)
            && !{ found == "from" && last == "distinct" }
          {
            True -> list.reverse(kept)
            False -> until_end(rest, [item, ..kept], found)
          }
        Error(_) -> {
          let last = case
            item.1 == 0 && !is_space(item.0) && !word_char(item.0)
          {
            True -> item.0
            False -> last
          }
          until_end(rest, [item, ..kept], last)
        }
      }
  }
}

const ends = [
  "from", "into", "where", "group", "having", "window", "union", "intersect",
  "except", "order", "limit", "offset", "fetch", "for",
]

/// Strip a leading `DISTINCT [ON (...)]` or `ALL`.
fn drop_quantifier(items: List(#(String, Int))) -> List(#(String, Int)) {
  let trimmed = list.drop_while(items, fn(item) { is_space(item.0) })
  case word_at(trimmed, " ") {
    Ok(#("all", rest)) -> rest
    Ok(#("distinct", rest)) -> {
      let rest = list.drop_while(rest, fn(item) { is_space(item.0) })
      case word_at(rest, " ") {
        Ok(#("on", after)) -> {
          let after = list.drop_while(after, fn(item) { is_space(item.0) })
          case after {
            [#("(", 0), ..inner] ->
              list.drop_while(inner, fn(item) { item.1 > 0 }) |> list.drop(1)
            _ -> after
          }
        }
        _ -> rest
      }
    }
    _ -> trimmed
  }
}

fn is_space(char: String) -> Bool {
  string.trim(char) == ""
}

fn split_commas(
  items: List(#(String, Int)),
  current: List(#(String, Int)),
  parts: List(List(#(String, Int))),
) -> List(List(#(String, Int))) {
  case items {
    [] -> list.reverse([list.reverse(current), ..parts])
    [#(",", 0), ..rest] ->
      split_commas(rest, [], [list.reverse(current), ..parts])
    [item, ..rest] -> split_commas(rest, [item, ..current], parts)
  }
}

/// Derive a column's output name from `... AS name`, `[t.]col`, `[t.]col::type`
/// (including multi-word types), `CAST([t.]col AS type)`, or bare trailing alias `expr name`.
fn column_of(text: String, quoted: List(String)) -> Column {
  let tokens = joined_types(top_tokens(text), [])
  let count = list.length(tokens)
  case
    text == "*"
    || string.ends_with(text, ".*")
    && reference(string.drop_end(text, 2))
  {
    True -> Star
    False ->
      case tokens, list.drop(tokens, int.max(count - 2, 0)) {
        [single], _ ->
          case expression_name(single, quoted) {
            Some(name) -> Named(name)
            None -> Unnamed(text)
          }
        [_, _, ..], [before, name] ->
          // `'lit' AS alias` becomes two tokens `[AS, alias]` because `lex` drops the literal.
          case string.lowercase(before) == "as" {
            True ->
              case identifier(name) {
                True -> Named(unquote(name, quoted))
                False -> Unnamed(text)
              }
            False ->
              case
                identifier(name)
                && !list.contains(not_labels, string.lowercase(name))
                && !operator(before)
              {
                True -> Named(unquote(name, quoted))
                False -> Unnamed(text)
              }
          }
        _, _ -> Unnamed(text)
      }
  }
}

/// Named expression: `[t.]col`, `expr::type` (inherits name from `expr`), or `CAST(expr AS type)`.
fn expression_name(token: String, quoted: List(String)) -> Option(String) {
  case reference(token) {
    True -> Some(last_part(token, quoted))
    False ->
      case string.lowercase(token), string.ends_with(token, ")") {
        "cast(" <> _, True -> {
          let inner = string.drop_end(string.drop_start(token, 5), 1)
          case
            list.split_while(top_tokens(inner), fn(part) {
              string.lowercase(part) != "as"
            })
          {
            // First token after `split_while` is `AS`.
            #([single], [_, _, ..]) -> expression_name(single, quoted)
            _ -> None
          }
        }
        _, _ ->
          case top_split(token, "::") {
            Ok(left) -> expression_name(left, quoted)
            Error(_) -> None
          }
      }
  }
}

/// Tokens before the first depth-0 occurrence of `sep`.
fn top_split(text: String, sep: String) -> Result(String, Nil) {
  let items = depths(string.to_graphemes(text), 0, [])
  find_top(items, sep, [])
}

fn find_top(
  items: List(#(String, Int)),
  sep: String,
  kept: List(String),
) -> Result(String, Nil) {
  case items {
    [] -> Error(Nil)
    [#(char, 0), ..rest] -> {
      let ahead =
        string.concat(
          list.map(list.take(items, string.length(sep)), fn(item) { item.0 }),
        )
      case ahead == sep && kept != [] {
        True -> Ok(string.concat(list.reverse(kept)))
        False -> find_top(rest, sep, [char, ..kept])
      }
    }
    [#(char, _), ..rest] -> find_top(rest, sep, [char, ..kept])
  }
}

/// Collapse multi-word SQL type names after `::` (e.g. `double precision`, `timestamp with time zone`,
/// `character varying`, `interval day to second`) into a single token.
fn joined_types(tokens: List(String), kept: List(String)) -> List(String) {
  case tokens {
    [] -> list.reverse(kept)
    [token, ..rest] ->
      case string.contains(token, "::") {
        False -> joined_types(rest, [token, ..kept])
        True -> {
          let type_ = case
            list.last(string.split(string.lowercase(token), "::"))
          {
            Ok(last) -> last
            Error(_) -> ""
          }
          let base = case string.split_once(type_, "(") {
            Ok(#(head, _)) -> head
            Error(_) -> type_
          }
          let words = list.map(rest, string.lowercase)
          let take = case base, words {
            "double", ["precision" <> _, ..] -> 1
            "timestamp", ["with", "time", "zone" <> _, ..]
            | "timestamp", ["without", "time", "zone" <> _, ..]
            | "time", ["with", "time", "zone" <> _, ..]
            | "time", ["without", "time", "zone" <> _, ..]
            -> 3
            "national", [_, "varying" <> _, ..] -> 2
            "character", ["varying" <> _, ..]
            | "char", ["varying" <> _, ..]
            | "bit", ["varying" <> _, ..]
            | "national", [_, ..]
            -> 1
            "interval", [field, "to", last, ..] ->
              case interval_field(field) && interval_field(last) {
                True -> 3
                False -> 0
              }
            "interval", [field, ..] ->
              case interval_field(field) {
                True -> 1
                False -> 0
              }
            _, _ -> 0
          }
          joined_types(list.drop(rest, take), [
            string.concat([token, ..list.take(rest, take)]),
            ..kept
          ])
        }
      }
  }
}

/// Valid field keyword after `interval` (including precision like `second(3)`).
fn interval_field(word: String) -> Bool {
  let base = case string.split_once(word, "(") {
    Ok(#(head, _)) -> head
    Error(_) -> word
  }
  list.contains(["year", "month", "day", "hour", "minute", "second"], base)
}

/// Return true if the token before an implicit alias looks like an incomplete expression operator/keyword.
fn operator(token: String) -> Bool {
  list.contains(operator_words, string.lowercase(token))
  || case string.last(token) {
    Ok(char) -> string.contains("+-*/<>=~!@#%^&|`?", char)
    Error(_) -> False
  }
}

const operator_words = [
  "and", "or", "not", "is", "isnull", "notnull", "like", "ilike", "in",
  "between", "similar", "to", "escape", "distinct", "from", "any", "all", "some",
  "as", "when", "then", "else", "case", "collate", "at", "time", "zone", "with",
  "without", "over", "filter", "within", "by", "partition", "order", "asc",
  "desc", "nulls", "symmetric", "overlaps", "exists", "array", "interval",
  "date", "timestamp", "row", "operator", "unique", "select",
]

/// Keywords that cannot serve as implicit (non-`AS`) column aliases.
const not_labels = [
  "null", "true", "false", "end", "and", "or", "not", "is", "as", "in", "like",
  "ilike", "between", "current_date", "current_time", "current_timestamp",
  "localtime", "localtimestamp", "current_user", "session_user", "user",
  "default", "unknown", "zone", "time", "asc", "desc", "from", "isnull",
  "notnull",
]

/// Split on depth-0 whitespace (keeping parenthesized groups intact).
fn top_tokens(text: String) -> List(String) {
  depths(string.to_graphemes(text), 0, [])
  |> list.fold([[]], fn(tokens, item) {
    case is_space(item.0) && item.1 == 0, tokens {
      True, [[], ..] -> tokens
      True, _ -> [[], ..tokens]
      False, [current, ..rest] -> [[item.0, ..current], ..rest]
      False, [] -> [[item.0]]
    }
  })
  |> list.filter(fn(token) { token != [] })
  |> list.map(fn(token) { string.concat(list.reverse(token)) })
  |> list.reverse
}

/// Simple `col` or qualified `t.col` identifier.
fn reference(text: String) -> Bool {
  case string.split(text, ".") {
    [] -> False
    parts -> list.all(parts, identifier)
  }
}

fn identifier(text: String) -> Bool {
  case string.to_graphemes(text) {
    ["\"", ..rest] ->
      list.length(rest) >= 2
      && string.ends_with(text, "\"")
      && !string.contains(string.drop_end(string.drop_start(text, 1), 1), "\"")
    [first, ..rest] ->
      string.contains(
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_",
        first,
      )
      && list.all(rest, fn(char) {
        string.contains(
          "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_$",
          char,
        )
      })
    [] -> False
  }
}

/// Extract identifier text (preserved for quoted names, lowercased for unquoted names).
fn unquote(name: String, quoted: List(String)) -> String {
  case string.starts_with(name, "\"") {
    True -> {
      let inner = string.drop_end(string.drop_start(name, 1), 1)
      case int.parse(inner) {
        Ok(index) ->
          case list.drop(quoted, index) {
            [found, ..] -> found
            [] -> inner
          }
        Error(_) -> inner
      }
    }
    False -> string.lowercase(name)
  }
}

fn last_part(text: String, quoted: List(String)) -> String {
  case list.last(string.split(text, ".")) {
    Ok(name) -> unquote(name, quoted)
    Error(_) -> unquote(text, quoted)
  }
}

// ── Validation ─────────────────────────────────────────────────────────────

/// Identifiers reserved inside generated wrappers and Gleam keywords.
const reserved = [
  "ctx", "query", "step", "then", "as", "assert", "auto", "case", "const",
  "delegate", "derive", "echo", "else", "fn", "if", "implement", "import", "let",
  "macro", "opaque", "panic", "pub", "test", "todo", "type", "use",
]

/// Validate `Read` declarations. `app_queries` lists `db/queries/**` paths (without `.sql`);
/// `keyed` lists Entity type names with generated keys.
pub fn notes(
  app: App,
  units: List(Unit),
  app_queries: List(#(String, String)),
  keyed: List(String),
) -> List(Note) {
  let services = list.map(app.services, fn(service) { service.module })
  list.flat_map(app.server.generated_reads, fn(read) {
    let label =
      "reads Read(service: \""
      <> read.service
      <> "\", query: \""
      <> read.query
      <> "\")"
    let place = "db/queries/" <> read.service <> "/" <> read.query <> ".sql"
    let known = list.contains(services, read.service)
    let names = list.map(read.args, fn(arg) { arg.0 })
    let twice =
      list.count(app.server.generated_reads, fn(other) {
        other.service == read.service && other.query == read.query
      })
      + list.count(app.server.reads, fn(other) {
        other.service == read.service && other.query == read.query
      })
      > 1
    let sql = list.key_find(app_queries, read.service <> "/" <> read.query)
    let declared =
      list.flatten([
        case known {
          True -> []
          False -> [
            conflict(
              label
              <> " names a Service that is not declared — write service as the name of a module in src/service/",
            ),
          ]
        },
        case
          list.find(app.services, fn(service) { service.module == read.service })
        {
          Ok(service) ->
            case
              list.any(service.queries, fn(query) { query.name == read.query })
            {
              True -> [
                conflict(
                  label
                  <> " has the same name as a query of the Service — a read name is unique within its Service",
                ),
              ]
              False -> []
            }
          Error(_) -> []
        },
        case twice {
          True -> [
            conflict(
              label
              <> " appears twice in the Service's reads (including ManualRead) — a read name is unique within its Service",
            ),
          ]
          False -> []
        },
        case usable(read.query) {
          True -> []
          False -> [
            conflict(
              label
              <> ": the query cannot be a read name — use a Gleam name of lower-case letters, digits and _ that is not a Gleam keyword, ctx, query, step or then",
            ),
          ]
        },
        list.filter_map(read.args, fn(arg) {
          case manual_verb.slot_of(app, arg.0, arg.1) {
            Ok(manual_verb.Arg(..)) ->
              case manual_verb.keys_declared(arg.1, keyed) {
                True -> Error(Nil)
                False -> Ok(type_note(app, label, arg, keyed))
              }
            _ -> Ok(type_note(app, label, arg, keyed))
          }
        }),
        list.filter_map(read.args, fn(arg) {
          case
            usable(arg.0) && list.count(names, fn(name) { name == arg.0 }) == 1
          {
            True -> Error(Nil)
            False ->
              Ok(conflict(
                label
                <> ": the args name "
                <> arg.0
                <> " cannot be used — use a Gleam name of lower-case letters, digits and _, once per read, that is not a Gleam keyword, ctx, query, step or then",
              ))
          }
        })
          |> list.unique,
        case known, sql {
          True, Error(_) -> [
            Note(
              class: stop.Missing,
              text: located(
                label
                <> " has no SQL: "
                <> place
                <> " — write a statement with holes from $1 in the order of args that SELECTs "
                <> case returns_of(app, read) {
                  Rows(..) | Unimported(..) ->
                    "the columns of the Entity's fields"
                  _ -> "the columns of returns"
                },
              ),
            ),
          ]
          True, Ok(text) ->
            list.append(
              foreign(label, read, text),
              case manual_verb.placeholders(text) > list.length(read.args) {
                True -> [
                  conflict(
                    label
                    <> ": "
                    <> place
                    <> " uses $"
                    <> int.to_string(manual_verb.placeholders(text))
                    <> " — the holes of a read follow the order of args ("
                    <> int.to_string(list.length(read.args))
                    <> " of them)",
                  ),
                ]
                False -> []
              },
            )
          False, _ -> []
        },
      ])
    let typed = case returns_of(app, read) {
      Typed(_, inner) ->
        case target(app, units, read, inner) {
          Error(Unwritable(reason)) -> [
            conflict(
              label
              <> ": returns \""
              <> read.returns
              <> "\" cannot be mapped from its type: "
              <> reason
              <> " — "
              <> back(app, read),
            ),
          ]
          Ok(RecordOf(path, name, fields)) -> {
            let owner = "record " <> path <> "." <> name
            let unwritten =
              list.filter_map(fields, fn(field) {
                case field.1 {
                  Ok(_) -> Error(Nil)
                  Error(text) ->
                    Ok(conflict(
                      label
                      <> ": in returns, the type "
                      <> text
                      <> " of field "
                      <> field.0
                      <> " of "
                      <> owner
                      <> " cannot be mapped (mapped are value types, yumemi time and party, Key(<Entity>), and their Option(…), List(…) and Option(List(…)); nested records, sums, tuples and Entities are not) — "
                      <> back(app, read),
                    ))
                }
              })
            case unwritten, sql {
              [], Ok(text) ->
                compare(
                  label,
                  place,
                  owner,
                  "the record's field name",
                  back(app, read),
                  text,
                  list.map(fields, fn(field) { #(field.0, field.0) }),
                )
              _, _ -> unwritten
            }
          }
          Ok(TupleOf(elements)) -> {
            let unwritten =
              list.index_map(elements, fn(element, index) { #(index, element) })
              |> list.filter_map(fn(pair) {
                case pair.1 {
                  Ok(_) -> Error(Nil)
                  Error(#(text, reason)) ->
                    Ok(conflict(
                      label
                      <> ": in returns, the type "
                      <> text
                      <> " of tuple field "
                      <> int.to_string(pair.0 + 1)
                      <> " cannot be mapped: "
                      <> reason
                      <> " (mapped are value types, yumemi time and party, Key(<Entity>), and their Option(…), List(…) and Option(List(…)); nested tuples, records, sums and Entities are not) — "
                      <> back(app, read),
                    ))
                }
              })
            case unwritten, sql {
              [], Ok(text) ->
                positions(label, place, read, list.length(elements), text, app)
              _, _ -> unwritten
            }
          }
          Ok(Single(_)) ->
            case sql {
              Ok(text) ->
                case select_columns(text) {
                  Ok([_, _, ..] as columns) ->
                    case list.contains(columns, Star) {
                      True -> []
                      False -> [
                        conflict(
                          label
                          <> ": "
                          <> place
                          <> " SELECTs "
                          <> int.to_string(list.length(columns))
                          <> " columns — value type returns \""
                          <> read.returns
                          <> "\" is mapped from one column; use one column, or "
                          <> back(app, read),
                        ),
                      ]
                    }
                  _ -> []
                }
              Error(_) -> []
            }
        }
      Unimported(entity, written) -> [
        conflict(
          label
          <> ": the module of "
          <> written
          <> " in returns is not in imports — write \""
          <> layout.real_of(app.moved, "entity/" <> entity.module)
          <> "\" in imports",
        ),
      ]
      Rows(entity, _) ->
        list.flatten([
          case codec.decodable(app, units, entity) {
            True -> []
            False -> [
              conflict(
                label
                <> ": the decoder of Entity "
                <> entity.type_name
                <> " cannot be derived from the declarations (named at the top of codec.mjs) — declare decode_"
                <> entity.module
                <> " in hooks, or "
                <> back(app, read),
              ),
            ]
          },
          case sql, codec.read_columns(app, entity) {
            Ok(text), Some(expected) ->
              compare(
                label,
                place,
                "Entity " <> entity.type_name,
                "the Entity's field column",
                back(app, read),
                text,
                expected,
              )
            _, _ -> []
          },
        ])
    }
    list.append(declared, typed)
  })
}

fn type_note(
  app: App,
  label: String,
  arg: #(String, String),
  keyed: List(String),
) -> Note {
  conflict(
    label
    <> ": the type \""
    <> arg.1
    <> "\" of args "
    <> arg.0
    <> " is not in the type table — types you can write: "
    <> manual_verb.type_names(app, keyed)
    <> " (yumemi.At and yumemi.NewKey cannot be written in a read)",
  )
}

/// Validate SELECT columns for tuple reads: compare arity when statically known,
/// reject duplicate column names (which collapse in JS row objects), and reject
/// all-digit column names like `AS "2"` (which JS objects reorder numerically).
/// Queries with `*` are checked for width at runtime.
fn positions(
  label: String,
  place: String,
  read: model.Read,
  size: Int,
  sql: String,
  app: App,
) -> List(Note) {
  case select_columns(sql) {
    Error(_) -> []
    Ok(columns) ->
      case list.filter_map(columns, digit_name) {
        [_, ..] as digits -> [
          conflict(
            label
            <> ": column names "
            <> string.join(digits, ", ")
            <> " in the SELECT of "
            <> place
            <> " are only digits — a row object reorders digit keys by number, so mapping by column position shifts the fields; add `AS <a name starting with a letter>`, or "
            <> back(app, read),
          ),
        ]
        [] -> sized(label, place, read, size, columns, app)
      }
  }
}

fn digit_name(column: Column) -> Result(String, Nil) {
  case column {
    Named(name) ->
      case
        name != ""
        && list.all(string.to_graphemes(name), fn(char) {
          string.contains("0123456789", char)
        })
      {
        True -> Ok(name)
        False -> Error(Nil)
      }
    _ -> Error(Nil)
  }
}

fn sized(
  label: String,
  place: String,
  read: model.Read,
  size: Int,
  columns: List(Column),
  app: App,
) -> List(Note) {
  case list.contains(columns, Star), list.length(columns) == size {
    True, _ -> []
    False, False -> [
      conflict(
        label
        <> ": "
        <> place
        <> " SELECTs "
        <> int.to_string(list.length(columns))
        <> " columns — tuple returns \""
        <> read.returns
        <> "\" maps "
        <> int.to_string(size)
        <> " fields by column position; match the number of columns, or "
        <> back(app, read),
      ),
    ]
    False, True -> {
      let names = list.filter_map(columns, row_name)
      case
        list.filter(list.unique(names), fn(name) {
          list.count(names, fn(other) { other == name }) > 1
        })
      {
        [] -> []
        twice -> [
          conflict(
            label
            <> ": column names "
            <> string.join(twice, ", ")
            <> " in the SELECT of "
            <> place
            <> " overlap — rows are looked up by column name, so columns with the same name collapse into one; add `AS <another name>`, or "
            <> back(app, read),
          ),
        ]
      }
    }
  }
}

/// Approximate PostgreSQL default output column names: explicit aliases, function names
/// (followed only by `FILTER`, `OVER`, or `WITHIN GROUP`), `case`, `array`, typed literals,
/// or `?column?` for literals/numbers/binary ops. Returns `Error` when statically ambiguous
/// (casts, subqueries, `EXISTS`, `COLLATE`, `AT TIME ZONE`, indexing, etc.); runtime `width` catches misses.
fn row_name(column: Column) -> Result(String, Nil) {
  case column {
    Named(name) -> Ok(name)
    Star -> Error(Nil)
    Unnamed(text) ->
      case top_split(text, "::"), top_tokens(text) {
        Ok(_), _ -> Error(Nil)
        _, [first, "''"] if first != "''" -> Ok(string.lowercase(first))
        _, [first, ..rest] -> {
          let lower = string.lowercase(first)
          let words = list.map(rest, string.lowercase)
          case string.split_once(lower, "(") {
            Ok(#("", _)) | Ok(#("cast", _)) -> Error(Nil)
            Ok(#(head, _)) ->
              case
                reference(head)
                && {
                  string.ends_with(lower, ")") || string.ends_with(lower, "]")
                }
                && call_tail(words)
              {
                True -> Ok(last_part(head, []))
                False -> Error(Nil)
              }
            Error(_) ->
              case lower, words {
                "case", _ ->
                  case list.last(words) {
                    Ok("end") -> Ok("case")
                    _ -> Error(Nil)
                  }
                "array", ["(" <> _] | "array", ["[" <> _] -> Ok("array")
                "array[" <> _, [] -> Ok("array")
                _, [] ->
                  case string.first(lower) {
                    Ok(char) ->
                      case string.contains("0123456789'.-+$~!@", char) {
                        True -> Ok("?column?")
                        False -> Error(Nil)
                      }
                    Error(_) -> Error(Nil)
                  }
                _, ["(" <> _, ..] -> Error(Nil)
                _, _ ->
                  case
                    list.contains(words, "collate")
                    || list.contains(words, "at")
                    || typed_literal([lower, ..words])
                  {
                    True -> Error(Nil)
                    False -> Ok("?column?")
                  }
              }
          }
        }
        _, [] -> Error(Nil)
      }
  }
}

/// Allowed trailing clauses after a function call whose column name remains the function name.
fn call_tail(words: List(String)) -> Bool {
  case words {
    [] -> True
    ["filter", "(" <> _, ..rest] | ["over", "(" <> _, ..rest] -> call_tail(rest)
    ["within", "group", "(" <> _, ..rest] -> call_tail(rest)
    ["over", name, ..rest] ->
      identifier(name) && !operator(name) && call_tail(rest)
    _ -> False
  }
}

/// Keyword followed by a string literal (e.g. `interval '1' day`, `LIKE '...'`), where the
/// default column name cannot be distinguished from operator keywords lexically.
fn typed_literal(words: List(String)) -> Bool {
  case words {
    [word, "''", ..rest] -> identifier(word) || typed_literal(["''", ..rest])
    [_, ..rest] -> typed_literal(rest)
    [] -> False
  }
}

/// Match SELECT columns against the columns expected by the decoder (Entity columns or record fields).
/// Queries containing `*` are deferred to runtime validation.
fn compare(
  label: String,
  place: String,
  owner: String,
  hint: String,
  back: String,
  sql: String,
  expected: List(#(String, String)),
) -> List(Note) {
  case select_columns(sql) {
    Error(_) -> []
    Ok(columns) ->
      case list.contains(columns, Star) {
        True -> []
        False -> {
          let unnamed =
            list.filter_map(columns, fn(column) {
              case column {
                Unnamed(text) -> Ok(text)
                _ -> Error(Nil)
              }
            })
          let named =
            list.filter_map(columns, fn(column) {
              case column {
                Named(name) -> Ok(name)
                _ -> Error(Nil)
              }
            })
          case unnamed {
            [_, ..] -> [
              conflict(
                label
                <> ": the names of columns "
                <> string.join(
                  list.map(unnamed, fn(text) { "`" <> text <> "`" }),
                  ", ",
                )
                <> " in the SELECT of "
                <> place
                <> " cannot be told from the text — add `AS <"
                <> hint
                <> ">`",
              ),
            ]
            [] -> {
              let missing =
                list.filter(expected, fn(pair) { !list.contains(named, pair.1) })
              let wanted = list.map(expected, fn(pair) { pair.1 })
              let extra =
                list.filter(named, fn(name) { !list.contains(wanted, name) })
                |> list.unique
              list.flatten([
                case missing {
                  [] -> []
                  _ -> [
                    conflict(
                      label
                      <> ": the SELECT of "
                      <> place
                      <> " lacks columns for the fields of "
                      <> owner
                      <> ": "
                      <> string.join(
                        list.map(missing, fn(pair) {
                          case pair.0 == pair.1 {
                            True -> pair.1
                            False -> pair.1 <> " (field " <> pair.0 <> ")"
                          }
                        }),
                        ", ",
                      )
                      <> " — add the columns, or "
                      <> back,
                    ),
                  ]
                },
                case extra {
                  [] -> []
                  _ -> [
                    conflict(
                      label
                      <> ": the SELECT of "
                      <> place
                      <> " has columns that are not fields of "
                      <> owner
                      <> ": "
                      <> string.join(extra, ", ")
                      <> " — remove the columns, or "
                      <> back,
                    ),
                  ]
                },
              ])
            }
          }
        }
      }
  }
}

/// Format a suggested `ManualRead` fallback declaration: converts `args` types to Gleam spelling
/// and merges any generated imports (including `Option` for `Option(e.E)`) per module.
fn back(app: App, read: model.Read) -> String {
  let hook = "read_" <> read.service <> "_" <> read.query
  let slots =
    list.map(read.args, fn(arg) {
      case manual_verb.slot_of(app, arg.0, arg.1) {
        Ok(manual_verb.Arg(gleam: gleam, imports: imports, ..)) -> #(
          #(arg.0, gleam),
          imports,
        )
        _ -> #(arg, [])
      }
    })
  let option = case needs_option(app, read) {
    True -> [#("gleam/option", "Option")]
    False -> []
  }
  let imports =
    list.append(
      read.imports,
      list.map(
        list.append(option, list.flat_map(slots, fn(slot) { slot.1 })),
        fn(pair) { pair.0 <> ".{type " <> pair.1 <> "}" },
      ),
    )
    |> merge_imports
  "move the mapping to ★ with a one-line rewrite: server.ManualRead(service: \""
  <> read.service
  <> "\", query: \""
  <> read.query
  <> "\", args: ["
  <> string.join(
    list.map(slots, fn(slot) {
      "#(\"" <> slot.0.0 <> "\", \"" <> slot.0.1 <> "\")"
    }),
    ", ",
  )
  <> "], returns: \""
  <> read.returns
  <> "\", imports: ["
  <> string.join(list.map(imports, fn(line) { "\"" <> line <> "\"" }), ", ")
  <> "], hook: \""
  <> hook
  <> "\") (add Hook(name: \""
  <> hook
  <> "\", …) to hooks and write it in ★)"
}

/// Merge import entries (`<module>[.{...}][ as <alias>]`) grouped by `(module, local_name)`
/// preserving order and combining unqualified imports. Distinct aliases remain separate lines.
/// Also preserves inline `as` inside `{...}` (e.g. `type Note as N`). Shared with `emit/reads`.
pub fn merge_imports(lines: List(String)) -> List(String) {
  let parsed =
    list.map(lines, fn(line) {
      let #(head, names) = case string.split_once(string.trim(line), ".{") {
        Ok(#(module, after)) ->
          case string.split_once(after, "}") {
            Ok(#(inside, rest)) -> #(module <> rest, string.split(inside, ","))
            Error(_) -> #(module, [after])
          }
        Error(_) -> #(string.trim(line), [])
      }
      let #(module, alias) = case string.split_once(head, " as ") {
        Ok(#(module, alias)) -> #(string.trim(module), [string.trim(alias)])
        Error(_) -> #(string.trim(head), [])
      }
      #(
        module,
        list.map(names, string.trim) |> list.filter(fn(name) { name != "" }),
        alias,
      )
    })
  let bound = fn(item: #(String, List(String), List(String))) {
    case item.2, list.last(string.split(item.0, "/")) {
      [alias, ..], _ -> #(item.0, alias)
      [], Ok(last) -> #(item.0, last)
      [], Error(_) -> #(item.0, item.0)
    }
  }
  parsed
  |> list.map(bound)
  |> list.unique
  |> list.map(fn(key) {
    let module = key.0
    let same = list.filter(parsed, fn(item) { bound(item) == key })
    let names = list.flat_map(same, fn(item) { item.1 }) |> list.unique
    let alias = list.flat_map(same, fn(item) { item.2 })
    module
    <> case names {
      [] -> ""
      _ -> ".{" <> string.join(names, ", ") <> "}"
    }
    <> case alias {
      [first, ..] -> " as " <> first
      [] -> ""
    }
  })
}

/// Return true if the SQL is a generated file (`-- GENERATED` first line) or `root.sql`.
fn foreign(label: String, read: model.Read, text: String) -> List(Note) {
  case
    read.query == "root",
    string.starts_with(string.trim_start(text), "-- GENERATED")
  {
    True, _ -> [
      conflict(
        label
        <> ": the query points at the root statement (db/queries/"
        <> read.service
        <> "/root.sql) — write the read's statement in another file",
      ),
    ]
    False, True -> [
      conflict(
        label
        <> ": the query points at generated SQL (the first line of db/queries/"
        <> read.service
        <> "/"
        <> read.query
        <> ".sql is -- GENERATED) — the generator rewrites generated SQL; write it in a ★ file",
      ),
    ]
    False, False -> []
  }
}

fn usable(text: String) -> Bool {
  case string.to_graphemes(text) {
    [first, ..rest] ->
      string.contains("abcdefghijklmnopqrstuvwxyz", first)
      && list.all(rest, fn(char) {
        string.contains("abcdefghijklmnopqrstuvwxyz0123456789_", char)
      })
      && !list.contains(reserved, text)
    [] -> False
  }
}

fn conflict(text: String) -> Note {
  Note(class: stop.Conflict, text: located(text))
}

/// Format a validation error message placing the rule reference before the ` — ` fix hint.
fn located(text: String) -> String {
  "server.gleam: "
  <> case string.split_once(text, " — ") {
    Ok(#(why, fix)) -> why <> " (article 68) — " <> fix
    Error(_) -> text <> " (article 68)"
  }
}
