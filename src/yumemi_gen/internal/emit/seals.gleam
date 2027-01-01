//// Per-owner encryption keys for `Sealed(String, OwnerKey)` (`pub const seals: List(server.Seal)`).
//// Emitted only for apps that declare `seals`; output for other apps is unchanged.
////
//// - `db/framework/seal_<name>.sql`: DDL for the per-owner DEK table `framework.<name>_key` (generated; applied separately).
//// - `framework/seal_<name>_{get,put}`: default SQL added to `sql.mjs` (an app-level override wins).
//// - `seals` in `runtime.mjs`: maps seal name to `{kek, previous}` (used by `yumemi/server/seal.mjs`).
//// - Verb placeholder `['owner_sealed', prop, [seal, Entity, owner_prop | null, owner_type, key_type]]` (`verb.gleam`),
////   and decoder `sealedOwner(..)` (`codec.gleam`).
////
//// Article 76 (exit 4): `name` must match `[a-z_][a-z0-9_]*` and be unique, `kek` must be non-empty,
//// `previous` must differ from `kek`, and `PerOwner(entity:)` must name an entity with exactly one key.
//// Env name format and collisions are checked by article 62.
//// Article 77 (exit 4): an entity with a `Sealed(String, OwnerKey)` field must match exactly one seal
//// (as the owner itself or via a non-Option, non-List `Held`/`Has` relation), have at most one such field
//// (the AAD does not include the field name), have exactly one key, and not wrap the field in `Option` or `List`.
////
//// Key rotation: seals referenced by `Rekey(seal:)` in `server.cron` also receive
//// `framework/seal_<name>_rekey_{page,swap,count}` defaults and a `rekey<Name>` job in `cron_runtime.mjs`
//// calling `cron.rekey` (`rekeySeal` in `server/seal.mjs`).
//// Article 84 (exit 4): `Rekey(seal:)` must reference a declared seal that specifies `previous`.

import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import yumemi/schema
import yumemi_gen/internal/digest
import yumemi_gen/internal/emit/types.{type File, File}
import yumemi_gen/internal/model.{type App, type Entity}
import yumemi_gen/internal/stop.{type Note, Note}

/// Returns whether the app declares any seals.
pub fn declared(app: App) -> Bool {
  app.server.seals != []
}

/// Returns whether the type reference is `Sealed(String, OwnerKey)`.
pub fn owner_type(type_ref: model.TypeRef) -> Bool {
  case type_ref.name, type_ref.parameters {
    "Sealed", [_, model.NamedShape(name: "OwnerKey", ..)] -> True
    _, _ -> False
  }
}

/// Returns whether a field definition has type `Sealed(String, OwnerKey)`.
pub fn owner_field(field: model.FieldDef) -> Bool {
  case field.value {
    model.TypeValue(reference) -> owner_type(reference)
    _ -> False
  }
}

fn owner_props(entity: Entity) -> List(model.Prop) {
  list.filter(entity.props, fn(prop) {
    case prop.kind {
      model.ValueProp(type_ref) -> owner_type(type_ref)
      _ -> False
    }
  })
}

/// Returns `#(seal, owner_rel_prop)` for an entity's sealed field.
/// `owner_rel_prop` is `None` when the entity is the owner itself; returns `Error` unless exactly one seal matches.
pub fn seal_of(
  app: App,
  entity: Entity,
) -> Result(#(model.Seal, Option(String)), Nil) {
  let found =
    list.flat_map(app.server.seals, fn(seal) {
      let model.PerOwner(entity: owner) = seal.dek
      case owner == entity.module {
        True -> [#(seal, None)]
        False ->
          list.filter_map(entity.props, fn(prop) {
            case prop.kind, prop.optional, prop.repeated {
              model.RelProp(kind: model.Held, target_module: target, ..),
                False,
                False
              | model.RelProp(kind: model.Has, target_module: target, ..),
                False,
                False
                if target == owner
              -> Ok(#(seal, Some(prop.name)))
              _, _, _ -> Error(Nil)
            }
          })
      }
    })
  case found {
    [one] -> Ok(one)
    _ -> Error(Nil)
  }
}

pub fn files(app: App) -> List(File) {
  list.map(app.server.seals, fn(seal) {
    File(path: "db/framework/seal_" <> seal.name <> ".sql", text: ddl(seal))
  })
}

fn owner_column(seal: model.Seal) -> String {
  let model.PerOwner(entity: owner) = seal.dek
  owner <> "_id"
}

/// Header hash comes from the DDL body (depends only on the seal name and owner).
fn ddl(seal: model.Seal) -> String {
  let body = ddl_body(seal)
  "-- GENERATED from yumemi framework.seal_key [sha256:"
  <> digest.short(body)
  <> "] — do not edit\n"
  <> body
}

fn ddl_body(seal: model.Seal) -> String {
  let f = schema.framework
  let model.PerOwner(entity: owner) = seal.dek
  let table = seal.name <> "_key"
  let column = owner_column(seal)
  "-- Apply this to the app's database before you deploy this version; yumemi does not run it.
-- One DEK row per owner row (Entity `"
  <> owner
  <> "`) of seal `"
  <> seal.name
  <> "`.
-- The DEK is 32 random bytes wrapped with AES-GCM under the KEK (`"
  <> seal.kek
  <> "`) (version 1 byte, nonce 12 bytes, ciphertext and tag); the AAD is
-- `"
  <> seal.name
  <> "_key` and the owner's key. key_id is the `sha256:` fingerprint of the wrapping KEK. The runtime creates the row when it first seals (outside the write
-- transaction), so there is no foreign key to the owner's table (so the owner and the sealed value can be made in the same request).
CREATE SCHEMA IF NOT EXISTS "
  <> f
  <> ";

CREATE TABLE IF NOT EXISTS "
  <> f
  <> "."
  <> table
  <> " (
  "
  <> column
  <> " text NOT NULL,
  dek bytea NOT NULL CHECK (octet_length(dek) BETWEEN 16 AND 256),
  key_id text NOT NULL CHECK (char_length(key_id) BETWEEN 1 AND 80),
  CONSTRAINT "
  <> table
  <> "_pkey PRIMARY KEY ("
  <> column
  <> ")
);
"
}

/// Distinct seal names referenced by `Rekey(seal:)` in `server.cron`, in declaration order.
pub fn rekeyed(app: App) -> List(String) {
  list.flat_map(app.server.cron, fn(cron) {
    list.filter_map(cron.jobs, fn(job) {
      case job {
        model.RekeyJob(seal: seal) -> Ok(seal)
        _ -> Error(Nil)
      }
    })
  })
  |> list.unique
}

pub fn queries(app: App) -> List(#(String, String)) {
  let f = schema.framework
  let rekeyed = rekeyed(app)
  list.flat_map(app.server.seals, fn(seal) {
    let table = f <> "." <> seal.name <> "_key"
    let column = owner_column(seal)
    let rekey = case list.contains(rekeyed, seal.name) {
      True -> rekey_queries(seal, table, column)
      False -> []
    }
    // Leave the owner key parameter untyped so it works for both existing `uuid` columns and `text` columns.
    list.append(
      [
        #(
          "framework/seal_" <> seal.name <> "_get",
          "-- GENERATED from framework.seal_get — do not edit\n"
            <> "SELECT encode(dek,'hex') AS dek, key_id FROM "
            <> table
            <> " WHERE "
            <> column
            <> "=$1;\n",
        ),
        // Of two concurrent inserts only one wins; the loser (0 rows) re-reads the inserted row via `get`.
        #(
          "framework/seal_" <> seal.name <> "_put",
          "-- GENERATED from framework.seal_put — do not edit\n"
            <> "INSERT INTO "
            <> table
            <> "("
            <> column
            <> ",dek,key_id) VALUES($1,decode($2,'hex'),$3) ON CONFLICT ("
            <> column
            <> ") DO NOTHING RETURNING "
            <> column
            <> ";\n",
        ),
      ],
      rekey,
    )
  })
}

/// The three SQL statements for key rotation:
/// - `page`: fetches rows with the `previous` key_id in owner order (`$3` skips rows left unopened),
///   casting the owner to `::text` so AAD matches the write side.
/// - `swap`: CAS update requiring matching owner, old `dek`, and old `key_id` (0 rows if deleted or already rotated).
/// - `count`: counts remaining rows not on the current `key_id` and rows matching neither key_id.
fn rekey_queries(
  seal: model.Seal,
  table: String,
  column: String,
) -> List(#(String, String)) {
  let key = "framework/seal_" <> seal.name <> "_rekey_"
  [
    #(
      key <> "page",
      "-- GENERATED from framework.seal_rekey_page — do not edit\n"
        <> "SELECT "
        <> column
        <> "::text AS owner, encode(dek,'hex') AS dek, key_id FROM "
        <> table
        <> " WHERE key_id=$1 ORDER BY "
        <> column
        <> " LIMIT $2 OFFSET $3;\n",
    ),
    #(
      key <> "swap",
      "-- GENERATED from framework.seal_rekey_swap — do not edit\n"
        <> "UPDATE "
        <> table
        <> " SET dek=decode($2,'hex'), key_id=$3 WHERE "
        <> column
        <> "=$1 AND dek=decode($4,'hex') AND key_id=$5 RETURNING "
        <> column
        <> ";\n",
    ),
    #(
      key <> "count",
      "-- GENERATED from framework.seal_rekey_count — do not edit\n"
        <> "SELECT count(*) FILTER (WHERE key_id<>$1)::integer AS remaining, "
        <> "count(*) FILTER (WHERE key_id<>$1 AND ($2::text IS NULL OR key_id<>$2))::integer AS unknown FROM "
        <> table
        <> ";\n",
    ),
  ]
}

/// JS literal `{name,kek,previous}` passed by `cron_runtime.mjs` jobs to the framework (`None` if undeclared; article 84 rejects it).
pub fn seal_js(app: App, name: String) -> Option(String) {
  list.find(app.server.seals, fn(seal) { seal.name == name })
  |> option.from_result
  |> option.map(seal_literal)
}

fn seal_literal(seal: model.Seal) -> String {
  "{name:"
  <> quoted(seal.name)
  <> ",kek:"
  <> quoted(seal.kek)
  <> ",previous:"
  <> case seal.previous {
    Some(previous) -> quoted(previous)
    None -> "null"
  }
  <> "}"
}

/// `seals` declaration emitted in `runtime.mjs` (empty string when no seals are declared).
pub fn spec_js(app: App) -> String {
  case app.server.seals {
    [] -> ""
    seals ->
      "const seals={"
      <> string.join(
        list.map(seals, fn(seal) { seal.name <> ":" <> seal_literal(seal) }),
        ",",
      )
      <> "};\n"
  }
}

/// Third element of the verb placeholder: `[seal, Entity, owner_prop | null, owner_col_type, row_key_col_type]`.
/// `kind` maps a property name to its SQL column type so the runtime formats owner and row keys
/// consistently with DB output (e.g. lowercase UUID) before computing AAD and looking up DEKs.
pub fn token_js(
  app: App,
  entity: Entity,
  kind: fn(String) -> String,
) -> String {
  case seal_of(app, entity) {
    Ok(#(seal, owner)) ->
      "["
      <> quoted(seal.name)
      <> ","
      <> quoted(entity.module)
      <> ","
      <> case owner {
        Some(prop) -> quoted(prop)
        None -> "null"
      }
      <> ","
      <> quoted(kind(option.unwrap(owner, entity.key_prop)))
      <> ","
      <> quoted(kind(entity.key_prop))
      <> "]"
    Error(_) -> "null"
  }
}

/// Decoder expression for a sealed column (`raw` is the column JS expression; `column` maps a property name to its column).
pub fn decoder_js(
  app: App,
  entity: Entity,
  raw: String,
  column: fn(String) -> String,
) -> Result(String, String) {
  case seal_of(app, entity), entity.key_props {
    Ok(#(seal, owner)), [key] -> {
      let owner_raw = case owner {
        Some(prop) -> "r." <> column(prop)
        None -> "r." <> column(key)
      }
      Ok(
        "sealedOwner("
        <> raw
        <> ","
        <> quoted(seal.name)
        <> ","
        <> quoted(entity.module)
        <> ","
        <> owner_raw
        <> ",r."
        <> column(key)
        <> ")",
      )
    }
    _, _ ->
      Error(
        entity.module
        <> ": Sealed(String, OwnerKey) does not match exactly one seal",
      )
  }
}

/// Whether the decoder needs to import `sealedOwner`.
pub fn used(app: App) -> Bool {
  list.any(app.entities, fn(entity) { owner_props(entity) != [] })
}

fn quoted(text: String) -> String {
  "'"
  <> text
  |> string.replace("\\", "\\\\")
  |> string.replace("'", "\\'")
  <> "'"
}

fn snake_name(name: String) -> Bool {
  case string.to_graphemes(name) {
    [] -> False
    [first, ..rest] ->
      string.contains("abcdefghijklmnopqrstuvwxyz_", first)
      && list.all(rest, fn(c) {
        string.contains("abcdefghijklmnopqrstuvwxyz0123456789_", c)
      })
  }
}

/// Validates articles 76, 77, and 84.
pub fn notes(app: App) -> List(Note) {
  list.append(seal_notes(app), rekey_notes(app))
}

/// Article 84: key rotation declarations.
fn rekey_notes(app: App) -> List(Note) {
  list.filter_map(rekeyed(app), fn(name) {
    let found = case
      list.find(app.server.seals, fn(seal) { seal.name == name })
    {
      Error(_) -> Ok("seals has no name \"" <> name <> "\"")
      Ok(model.Seal(previous: None, ..)) ->
        Ok("seal " <> name <> " has no previous (no key to rewrap from)")
      Ok(_) -> Error(Nil)
    }
    result.map(found, fn(text) {
      Note(
        class: stop.Conflict,
        text: "server.gleam: Rekey(seal: \""
          <> name
          <> "\"): "
          <> text
          <> " (article 84)",
      )
    })
  })
}

fn seal_notes(app: App) -> List(Note) {
  let names = list.map(app.server.seals, fn(seal) { seal.name })
  let declarations =
    list.flat_map(app.server.seals, fn(seal) {
      let model.PerOwner(entity: owner) = seal.dek
      let name = case snake_name(seal.name) {
        True -> []
        False -> [
          "name \""
          <> seal.name
          <> "\" is not a name of the form [a-z_][a-z0-9_]*",
        ]
      }
      let twice = case list.count(names, fn(other) { other == seal.name }) > 1 {
        True -> ["name \"" <> seal.name <> "\" appears more than once"]
        False -> []
      }
      let kek = case seal.kek == "", seal.previous {
        True, _ -> [seal.name <> " has an empty kek"]
        False, Some(previous) if previous == seal.kek -> [
          seal.name <> " has previous equal to kek \"" <> seal.kek <> "\"",
        ]
        False, _ -> []
      }
      let entity = case
        list.find(app.entities, fn(entity) { entity.module == owner })
      {
        Error(_) -> [
          seal.name
          <> ": PerOwner(entity: \""
          <> owner
          <> "\") is not an Entity",
        ]
        Ok(found) ->
          case found.key_props {
            [_] -> []
            _ -> [
              seal.name
              <> ": owner "
              <> owner
              <> " does not have exactly one key",
            ]
          }
      }
      list.flatten([name, twice, kek, entity])
    })
    |> list.unique
    |> list.map(fn(text) {
      Note(
        class: stop.Conflict,
        text: "server.gleam: seals: " <> text <> " (article 76)",
      )
    })
  let fields =
    list.flat_map(app.entities, fn(entity) {
      case owner_props(entity) {
        [] -> []
        props -> {
          let shape =
            list.filter_map(props, fn(prop) {
              case prop.optional || prop.repeated {
                True ->
                  Ok(
                    prop.name
                    <> " is an Option or a List (a per-owner field is one value)",
                  )
                False -> Error(Nil)
              }
            })
          let count = case props {
            [_, _, ..] -> [
              "more than one Sealed(String, OwnerKey) field (the AAD does not carry the field name)",
            ]
            _ -> []
          }
          let seal = case app.server.seals, seal_of(app, entity) {
            [], _ -> ["seals is not declared"]
            _, Ok(_) -> []
            _, Error(_) -> [
              "does not match exactly one seal (a seal matches when its PerOwner entity is this Entity, or the target of a Held / Has relation that is neither Option nor List)",
            ]
          }
          let key = case entity.key_props {
            [_] -> []
            _ -> [
              "does not have exactly one key (the AAD is the row's one key)",
            ]
          }
          list.flatten([shape, count, seal, key])
          |> list.map(fn(text) {
            Note(
              class: stop.Conflict,
              text: "entity/"
                <> entity.module
                <> ".gleam: "
                <> text
                <> " (article 77)",
            )
          })
        }
      }
    })
  list.append(declarations, fields)
}
