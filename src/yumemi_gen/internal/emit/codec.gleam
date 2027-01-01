//// Backend codec module (`src/gen/codec.mjs`). Maps between Postgres JSON rows
//// and Gleam values from Entity and value-type declarations. Shared helpers
//// (`checked`, `parse`, `option`, `encode`, `phase`, etc.) live in
//// `yumemi/server/codec.mjs`; the generated file only contains the scalar/integer
//// tables and per-Entity decoders.
////
//// Derivation rules (by Property type):
////
//// | Type | Mapping |
//// |---|---|
//// | Value type (`gen/types/*`) | `parse('<name>', v)` (`Number(v)` for ints, `String(v)` for strings) |
//// | `PartyId` / `Blob` / `Color` / `Secret` | `checked(party.parse(v))` / `checked(blob.parse(String(v)))` / `checked(color.parse(String(v)))` / `secret.hmac(String(v))` |
//// | `Datetime` / `Date` / `Time` | `cDatetime(v)` / `cDate(v)` / `cTime(v)` |
//// | `Int` / `Float` / `Bool` / `String` | `Number(v)` / `Number(v)` / `Boolean(v)` / `String(v)` |
//// | `Held(E)` / `Has(E)` / `Link(E)` | `er.held_from_row({key:r.<prop>_id})` / `er.from_row(..)` / `option(r.<prop>_id, v=>er.key(String(v)))` |
//// | Fieldless sum | `phase(<module>, v)` |
//// | Sum with payloads | `<Type>.decode<Type>(r)` (`src/gen/<Type>.mjs`) |
//// | Single-variant record | `<module>.<Type>$<Variant>(...)` (jsonb object) |
//// | `Option(T)` / `List(T)` | `option(v, ..)` / `list(v, ..)` |
////
//// For decoders that cannot be derived from declarations (custom column shapes,
//// aggregates outside ER, etc.), declare a `decode_<name>` hook in `server.hooks`;
//// the generated module re-exports the user-written hook (taking precedence over
//// any derived decoder). Entities with underivable properties are skipped and
//// listed in a header comment.

import glance
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import yumemi_gen/internal/emit/seals
import yumemi_gen/internal/gear
import yumemi_gen/internal/glance_util as g
import yumemi_gen/internal/model.{type App, type Entity, type Prop}
import yumemi_gen/internal/naming
import yumemi_gen/internal/source.{type Unit}
import yumemi_gen/internal/storage

const framework = "../../yumemi/yumemi/"

pub fn text(app: App, units: List(Unit), input: String) -> String {
  let hooks = codec_hooks(app)
  let hooked = fn(name) { list.any(hooks, fn(hook) { hook.name == name }) }
  let decoders =
    app.entities
    |> list.filter(fn(entity) { !hooked("decode_" <> entity.module) })
    |> list.map(fn(entity) { #(entity, decoder(app, units, entity)) })
  let derived =
    list.filter_map(decoders, fn(item) {
      case item.1 {
        Ok(body) -> Ok(body)
        Error(_) -> Error(Nil)
      }
    })
  let skipped =
    list.filter_map(decoders, fn(item) {
      case item.1 {
        Ok(_) -> Error(Nil)
        Error(reason) -> Ok({ item.0 }.module <> "(" <> reason <> ")")
      }
    })
  let entity_imports =
    list.map(app.entities, fn(entity) {
      "import * as "
      <> alias(app, entity.module)
      <> " from '../"
      <> "entity/"
      <> entity.module
      <> ".mjs';\n"
    })
  let collection_imports =
    list.map(app.collections, fn(collection) {
      "import * as "
      <> alias(app, collection.module)
      <> " from '../"
      <> collection.module
      <> ".mjs';\n"
    })
  let type_imports =
    list.map(app.value_types, fn(value) {
      "import * as t_"
      <> value.name
      <> " from './types/"
      <> value.name
      <> ".mjs';\n"
    })
  let sum_imports =
    sum_types(app)
    |> list.map(fn(name) {
      "import * as "
      <> sum_alias(name)
      <> " from './"
      <> naming.snake(name)
      <> ".mjs';\n"
    })
  let hook_exports =
    list.map(hooks, fn(hook) {
      "export { "
      <> camel(hook.name)
      <> " } from '../"
      <> gear.import_path(hook.module)
      <> ".mjs';\n"
    })
  let names =
    list.append(
      list.map(app.entities, fn(entity) { alias(app, entity.module) }),
      list.map(app.collections, fn(collection) { alias(app, collection.module) }),
    )
  "//// GENERATED from entity / types declarations [sha256:"
  <> input
  <> "] — do not edit\n"
  <> case skipped {
    [] -> ""
    _ ->
      "// Decoders the declarations do not give (and no hook): "
      <> string.join(skipped, ", ")
      <> "\n"
  }
  <> "import * as party from '"
  <> framework
  <> "party.mjs';\n"
  <> "import * as time from '"
  <> framework
  <> "time.mjs';\n"
  <> "import * as blob from '"
  <> framework
  <> "blob.mjs';\n"
  <> "import * as color from '"
  <> framework
  <> "front/color.mjs';\n"
  <> "import * as er from '"
  <> framework
  <> "er.mjs';\n"
  <> "import * as page from '"
  <> framework
  <> "page.mjs';\n"
  <> "import * as secret from '"
  <> framework
  <> "secret_ffi.mjs';\n"
  <> "import { codec } from '"
  <> framework
  <> "server/codec.mjs';\n"
  <> case seals.used(app) {
    True ->
      "import { sealedOwner } from '" <> framework <> "server/seal.mjs';\n"
    False -> ""
  }
  <> string.concat(entity_imports)
  <> string.concat(collection_imports)
  <> string.concat(type_imports)
  <> string.concat(sum_imports)
  <> string.concat(hook_exports)
  <> "export { "
  <> string.join(
    list.append(names, ["party", "time", "page", "er", "blob"]),
    ", ",
  )
  <> " };\n"
  <> "export const scalar = {"
  <> string.join(
    list.map(app.value_types, fn(value) { value.name <> ":t_" <> value.name }),
    ",",
  )
  <> "};\n"
  <> "const integerKeys=new Set(["
  <> string.join(
    app.value_types
      |> list.filter(fn(value) { value.backing == model.IntValue })
      |> list.map(fn(value) { "'" <> value.name <> "'" }),
    ",",
  )
  <> "]);\n"
  <> "const base=codec({scalar,integerKeys,time});\n"
  <> "export const {checked,parse,option,unwrap,text,tag,encode,phase,timeText,dateText,list,toList}=base;\n"
  <> "const {cDate,cDatetime,cTime}=base;\n"
  <> string.concat(derived)
}

/// `decode_<name>` and `cursor_args` hooks re-exported explicitly by the generated module.
fn codec_hooks(app: App) -> List(model.Hook) {
  list.filter(app.server.hooks, fn(hook) {
    string.starts_with(hook.name, "decode_") || hook.name == "cursor_args"
  })
}

/// Top-level names owned by `codec.mjs` (imports, destructured helpers, tables).
/// Callers like `runtime.mjs` access these via `c.<name>`, so they cannot be renamed.
const own_names = [
  "toList", "party", "time", "blob", "color", "er", "page", "secret", "codec",
  "sealedOwner", "scalar", "integerKeys", "base", "checked", "parse", "option",
  "unwrap", "text", "tag", "encode", "phase", "timeText", "dateText", "cDate",
  "cDatetime", "cTime", "list",
]

/// JS identifier used in `codec.mjs` for an entity or collection module (imported,
/// exported, and referenced by `runtime.mjs` as `c.<name>`). Normally the camelCase
/// module name (`article` -> `article`); prefixed with `module_` only when it collides
/// with `codec.mjs`'s own names (`tag`, `page`, `text`, ...), JS reserved words,
/// payload-sum aliases, hook names, or decoder names.
pub fn module_alias(app: App, module: String) -> String {
  let name = camel(module)
  case list.contains(taken_names(app), name) {
    True -> "module_" <> name
    False -> name
  }
}

fn taken_names(app: App) -> List(String) {
  list.flatten([
    own_names,
    naming.js_reserved,
    list.map(sum_types(app), sum_alias),
    list.map(codec_hooks(app), fn(hook) { camel(hook.name) }),
    list.map(app.entities, fn(entity) { "decode" <> entity.name }),
  ])
}

fn alias(app: App, module: String) -> String {
  module_alias(app, module)
}

fn sum_alias(name: String) -> String {
  camel(naming.snake(name)) <> "Codec"
}

fn camel(snake: String) -> String {
  case string.split(snake, "_") {
    [] -> snake
    [first, ..rest] -> first <> string.concat(list.map(rest, naming.pascal))
  }
}

/// Names of sum types that carry payloads (matches the set in `back.sum_files`).
fn sum_types(app: App) -> List(String) {
  app.entities
  |> list.flat_map(fn(entity) {
    list.filter_map(entity.props, fn(prop) {
      case prop.kind {
        model.SumProp(
          type_ref: model.TypeRef(name: name, ..),
          payloads: [_, ..],
        ) -> Ok(name)
        _ -> Error(Nil)
      }
    })
  })
  |> list.unique
}

fn decoder(
  app: App,
  units: List(Unit),
  entity: Entity,
) -> Result(String, String) {
  use values <- result.try(
    list.try_map(entity.props, fn(prop) { prop_value(app, units, entity, prop) }),
  )
  Ok(
    "export function decode"
    <> entity.name
    <> "(r) {\n return "
    <> alias(app, entity.module)
    <> "."
    <> entity.type_name
    <> "$"
    <> entity.type_name
    <> "(\n  "
    <> string.join(values, ",\n  ")
    <> ",\n );\n}\n",
  )
}

fn column(entity: Entity, prop: Prop) -> String {
  case model.field_for_prop(entity, prop.name) {
    Some(field) -> field.column
    None -> prop.name
  }
}

/// Whether the entity has a decoder in the generated codec (via `decode_<module>` hook or derivation).
pub fn decodable(app: App, units: List(Unit), entity: Entity) -> Bool {
  hooked(app, entity) || result.is_ok(decoder(app, units, entity))
}

/// Columns read by the derived decoder as `(property, column)` pairs.
/// `Split` yields its split columns; payload sums yield `<prop>_kind` and payload columns.
/// Returns `None` when a `decode_<module>` hook overrides the decoder (user-written columns are unknown).
pub fn read_columns(
  app: App,
  entity: Entity,
) -> Option(List(#(String, String))) {
  case hooked(app, entity) {
    True -> None
    False ->
      Some(
        list.flat_map(entity.props, fn(prop) {
          case storage.split_columns(app, entity, prop.name), prop.kind {
            [_, ..] as pairs, _ ->
              list.map(pairs, fn(pair) { #(prop.name, pair.1) })
            [], model.SumProp(payloads: [_, ..] as payloads, ..) -> [
              #(prop.name, prop.name <> "_kind"),
              ..list.map(payloads, fn(payload) {
                #(prop.name, naming.snake(payload.name))
              })
            ]
            [], _ -> [#(prop.name, column(entity, prop))]
          }
        }),
      )
  }
}

fn hooked(app: App, entity: Entity) -> Bool {
  list.any(app.server.hooks, fn(hook) {
    hook.name == "decode_" <> entity.module
  })
}

fn prop_value(
  app: App,
  units: List(Unit),
  entity: Entity,
  prop: Prop,
) -> Result(String, String) {
  // Records with `Split` annotations reconstruct the field object from individual columns.
  let raw = case storage.split_columns(app, entity, prop.name) {
    [] -> "r." <> column(entity, prop)
    [first, ..] as pairs -> {
      let object =
        "{"
        <> string.join(
          list.map(pairs, fn(pair) { pair.0 <> ":r." <> pair.1 }),
          ",",
        )
        <> "}"
      case prop.optional {
        True -> "(r." <> first.1 <> "==null?null:" <> object <> ")"
        False -> object
      }
    }
  }
  // Sums with `Text` annotations map stored column values back to snake_case variant names.
  let raw = case storage.text_values(app, entity, prop.name) {
    [] -> raw
    pairs ->
      "({"
      <> string.join(
        list.map(pairs, fn(pair) {
          "'" <> pair.1 <> "':'" <> naming.snake(pair.0) <> "'"
        }),
        ",",
      )
      <> "}["
      <> raw
      <> "]??"
      <> raw
      <> ")"
  }
  case prop.kind {
    model.RelProp(kind: model.Held, ..) ->
      Ok(
        wrap(prop.optional, False, raw, fn(v) {
          "er.held_from_row({key:" <> v <> "})"
        }),
      )
    model.RelProp(kind: model.Has, ..) ->
      Ok(
        wrap(prop.optional, False, raw, fn(v) {
          "er.from_row({key:" <> v <> "})"
        }),
      )
    model.RelProp(kind: model.Link, ..) ->
      Ok("option(" <> raw <> ",v=>er.key(String(v)))")
    model.RelProp(kind: model.Multi, ..) -> Error(prop.name <> " is Multi")
    model.SumProp(type_ref: model.TypeRef(name: name, ..), payloads: [_, ..]) ->
      Ok(sum_alias(name) <> ".decode" <> name <> "(r)")
    model.SumProp(type_ref: type_ref, payloads: []) ->
      value_of(app, units, type_ref.module, type_ref.name, [])
      |> result.map(fn(each) { wrap(prop.optional, prop.repeated, raw, each) })
    // Per-owner sealed value: keep wrapped until the runtime opens it under the read service's allow rule.
    model.ValueProp(type_ref: type_ref) ->
      case seals.owner_type(type_ref), prop.optional || prop.repeated {
        True, False ->
          seals.decoder_js(app, entity, raw, fn(name) {
            case list.find(entity.props, fn(p) { p.name == name }) {
              Ok(found) -> column(entity, found)
              Error(_) -> name
            }
          })
        True, True ->
          Error(
            prop.name <> " is a Sealed(String, OwnerKey) in an Option or List",
          )
        False, _ -> value_prop(app, units, entity, prop, raw, type_ref)
      }
  }
}

fn value_prop(
  app: App,
  units: List(Unit),
  entity: Entity,
  prop: Prop,
  raw: String,
  type_ref: model.TypeRef,
) -> Result(String, String) {
  value_of(
    app,
    units,
    own_module(units, entity, type_ref),
    type_ref.name,
    type_ref.parameters,
  )
  |> result.map(fn(each) { wrap(prop.optional, prop.repeated, raw, each) })
}

/// Fall back to the entity's own module when a type has no explicit module qualifier.
fn own_module(
  units: List(Unit),
  entity: Entity,
  type_ref: model.TypeRef,
) -> Option(String) {
  case type_ref.module, type_ref.name {
    Some(path), _ -> Some(path)
    None, "Int" | None, "Float" | None, "Bool" | None, "String" -> None
    None, name ->
      case
        list.find(units, fn(unit) { unit.path == "entity/" <> entity.module })
      {
        Ok(unit) ->
          case g.find_custom_type(unit.module, name) {
            Some(_) -> Some(unit.path)
            None -> None
          }
        Error(_) -> None
      }
  }
}

fn wrap(
  optional: Bool,
  repeated: Bool,
  raw: String,
  each: fn(String) -> String,
) -> String {
  case optional, repeated {
    False, False -> each(raw)
    True, False -> "option(" <> raw <> ",v=>" <> each("v") <> ")"
    False, True -> "list(" <> raw <> ",v=>" <> each("v") <> ")"
    True, True -> "option(" <> raw <> ",w=>list(w,v=>" <> each("v") <> "))"
  }
}

/// Mapping expression builder for a single type (JS value expression -> Gleam value expression).
fn value_of(
  app: App,
  units: List(Unit),
  module: Option(String),
  name: String,
  _parameters: List(model.TypeShape),
) -> Result(fn(String) -> String, String) {
  case module, name {
    Some("yumemi/party"), "PartyId" ->
      Ok(fn(v) { "checked(party.parse(" <> v <> "))" })
    Some("yumemi/blob"), "Blob" ->
      Ok(fn(v) { "checked(blob.parse(String(" <> v <> ")))" })
    Some("yumemi/front/color"), "Color" ->
      Ok(fn(v) { "checked(color.parse(String(" <> v <> ")))" })
    Some("yumemi/secret"), "Secret" ->
      Ok(fn(v) { "secret.hmac(String(" <> v <> "))" })
    Some("yumemi/time"), "Datetime" -> Ok(fn(v) { "cDatetime(" <> v <> ")" })
    Some("yumemi/time"), "Date" -> Ok(fn(v) { "cDate(" <> v <> ")" })
    Some("yumemi/time"), "Time" -> Ok(fn(v) { "cTime(" <> v <> ")" })
    None, "Int" | None, "Float" -> Ok(fn(v) { "Number(" <> v <> ")" })
    None, "Bool" -> Ok(fn(v) { "Boolean(" <> v <> ")" })
    None, "String" -> Ok(fn(v) { "String(" <> v <> ")" })
    Some(path), _ ->
      case string.starts_with(path, "gen/types/") {
        True ->
          case model.value_type_by_name(app.value_types, name) {
            Some(value) ->
              case value.backing {
                model.IntValue ->
                  Ok(fn(v) {
                    "parse('" <> value.name <> "',Number(" <> v <> "))"
                  })
                model.StringValue ->
                  Ok(fn(v) {
                    "parse('" <> value.name <> "',String(" <> v <> "))"
                  })
              }
            None -> Error("no value type " <> name)
          }
        False -> custom_of(app, units, path, name)
      }
    None, _ -> Error("the module of the type " <> name <> " is unknown")
  }
}

/// Custom type from an app-owned module: fieldless sums map like phases; single-variant records map field by field.
fn custom_of(
  app: App,
  units: List(Unit),
  path: String,
  name: String,
) -> Result(fn(String) -> String, String) {
  use unit <- result.try(
    list.find(units, fn(unit) { unit.path == path })
    |> result.replace_error("cannot read the module of " <> path <> "." <> name),
  )
  case
    g.find_custom_type(unit.module, name),
    g.find_type_alias(unit.module, name)
  {
    Some(custom), _ -> custom_value(app, units, unit, path, name, custom)
    None, Some(type_alias) ->
      annotation_of(app, units, unit, type_alias.aliased)
    None, None ->
      Error(path <> "." <> name <> " is neither a custom type nor an alias")
  }
}

fn custom_value(
  app: App,
  units: List(Unit),
  unit: Unit,
  path: String,
  name: String,
  custom: glance.CustomType,
) -> Result(fn(String) -> String, String) {
  let owner = case
    list.find(app.entities, fn(entity) { entity.module == last(path) })
  {
    Ok(entity) -> alias(app, entity.module)
    Error(_) -> alias(app, last(path))
  }
  case list.all(custom.variants, fn(variant) { variant.fields == [] }) {
    True -> Ok(fn(v) { "phase(" <> owner <> "," <> v <> ")" })
    False ->
      case custom.variants {
        [variant] -> {
          use fields <- result.try(
            list.try_map(variant.fields, fn(field) {
              use label <- result.try(
                g.variant_field_label(field)
                |> option.to_result("a field of " <> name <> " has no name"),
              )
              use each <- result.try(annotation_of(
                app,
                units,
                unit,
                g.variant_field_type(field),
              ))
              Ok(#(label, each))
            }),
          )
          Ok(fn(v) {
            owner
            <> "."
            <> custom.name
            <> "$"
            <> variant.name
            <> "("
            <> string.join(
              list.map(fields, fn(pair) { { pair.1 }(v <> "." <> pair.0) }),
              ",",
            )
            <> ")"
          })
        }
        _ -> Error(name <> " has more than one constructor with a payload")
      }
  }
}

/// Map a record field type annotation (e.g. `Option(Color)`) using module imports.
fn annotation_of(
  app: App,
  units: List(Unit),
  unit: Unit,
  annotation: glance.Type,
) -> Result(fn(String) -> String, String) {
  case annotation {
    glance.NamedType(name: "Option", parameters: [inner], ..) -> {
      use each <- result.try(annotation_of(app, units, unit, inner))
      Ok(fn(v) { "option(" <> v <> ",x=>" <> each("x") <> ")" })
    }
    glance.NamedType(name: "List", parameters: [inner], ..) -> {
      use each <- result.try(annotation_of(app, units, unit, inner))
      Ok(fn(v) { "list(" <> v <> ",x=>" <> each("x") <> ")" })
    }
    glance.NamedType(name: name, module: qualifier, ..) -> {
      let module = case qualifier {
        Some(alias) -> import_path_of_alias(unit, alias)
        None ->
          case import_path_of_type(unit, name) {
            Some(path) -> Some(path)
            None ->
              case g.find_custom_type(unit.module, name) {
                Some(_) -> Some(unit.path)
                None -> None
              }
          }
      }
      value_of(app, units, module, name, [])
    }
    _ -> Error("cannot read the field type")
  }
}

fn import_path_of_type(unit: Unit, name: String) -> Option(String) {
  unit.module.imports
  |> list.find(fn(definition) {
    list.any(definition.definition.unqualified_types, fn(item) {
      item.name == name
    })
  })
  |> result.map(fn(definition) { definition.definition.module })
  |> option.from_result
}

fn import_path_of_alias(unit: Unit, alias: String) -> Option(String) {
  unit.module.imports
  |> list.find(fn(definition) {
    case definition.definition.alias {
      Some(glance.Named(name)) -> name == alias
      _ -> last(definition.definition.module) == alias
    }
  })
  |> result.map(fn(definition) { definition.definition.module })
  |> option.from_result
}

fn last(path: String) -> String {
  path |> string.split("/") |> list.last |> result.unwrap(path)
}
