//// Blob storage and authorization — emitted only for apps declaring `pub const blobs: server.Blobs`
//// (output for apps without it is completely unchanged).
////
//// - `db/framework/blob.sql` — DDL for tracking uploaded blobs. Emitted by the generator and
////   applied to the app database separately by the migration step.
//// - Default SQL `framework/blob_{attach,pending,record,sweep}` — added to `sql.mjs` (overridable
////   by app-provided SQL). The runtime converts `orphan_hours` into a cutoff timestamp parameter.
//// - Orphan reclamation: only when `reclaim: True` is declared, builds a predicate checking whether
////   a key is referenced by any Entity field (`Blob`, `List`, `Option`, single-constructor records,
////   aliases, including nested forms: `=` for text columns, `@>` template matching for jsonb and
////   JSON-encoded text record columns, `ANY` for `text[]`). Used by `framework/blob_detach` (clears
////   the attached mark on unreferenced rows) and `framework/blob_sweep` ("not referenced"). When
////   `reclaim: False` or no `Blob` field exists, neither predicates nor `blob_detach` are emitted
////   so references in app-managed tables are never deleted.
//// - `blobs` spec in `http_runtime.mjs` (store env name, recording, TTL, authorization table),
////   consumed by `yumemi/server/blobs.mjs` and `http.mjs`.
//// - Env rows in `targets.json` (R2 binding on Workers, bucket name on Lambda, endpoint, region, keys).
////
//// Article 73 — Blob storage (exit 4): `orphan_hours` < 1, invalid or duplicate `access.kind`
//// (`[a-z][a-z0-9_]*`), missing/non-read/System-only/unrouted/no-Args `service`, or empty/duplicate/
//// missing/non-`Blob`|`List(Blob)`|`Option(Blob)` `fields` (where `Out` must be a single-constructor
//// record with labeled fields). Store env naming and Lambda collisions are checked by Article 62.
////
//// Article 83 — Edge image transforms and caching (exit 4): `edge` declared without `blobs`,
//// `images` without `media` variants, invalid `images`/`cache` env name (`[A-Z][A-Z0-9_]*`), or
//// `cache.seconds` outside 60..2592000 (30 days).
//// Non-fatal warning (exit 0): declaring `edge` with a `Lambda` target emits a one-line warning
//// noting features omitted on Lambda (image transforms and in-function edge caching).
////
//// Article 78 — Blob reclamation (exit 4): with `reclaim: True`, an Entity `Blob` field whose
//// storage shape cannot be expressed as a SQL predicate — multi-constructor, unlabeled, opaque,
//// parameterized, or tuple types; self-recursive records; text columns storing neither a raw key
//// nor a JSON object (e.g. an aliased `List` serialized as a SQL array); nested `Split` columns or
//// `Text` storage; or Entities living in a Durable Object container.

import glance
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import yumemi/schema
import yumemi_gen/internal/digest
import yumemi_gen/internal/emit/entry
import yumemi_gen/internal/emit/types.{type File, File}
import yumemi_gen/internal/emit/verb
import yumemi_gen/internal/glance_util as g
import yumemi_gen/internal/model.{type App}
import yumemi_gen/internal/naming
import yumemi_gen/internal/reader
import yumemi_gen/internal/source.{type Unit}
import yumemi_gen/internal/stop.{type Note, Note}
import yumemi_gen/internal/storage

/// Whether blob storage is declared in this app.
pub fn declared(app: App) -> Bool {
  option.is_some(app.server.blobs)
}

pub fn files(app: App) -> List(File) {
  case declared(app) {
    True -> [File(path: "db/framework/blob.sql", text: ddl())]
    False -> []
  }
}

pub fn queries(app: App, units: List(Unit)) -> List(#(String, String)) {
  case app.server.blobs {
    None -> []
    Some(blobs) -> {
      let f = schema.framework
      let live = live_sql(app, units)
      [
        // Mark blobs as attached inside a write Service transaction. Locks rows for $1 with `FOR UPDATE`
        // and sets `attached_at` only if all keys exist, are unattached, and were uploaded after
        // cutoff $3; otherwise raises P0001 (`blob_not_found`) to roll back the transaction. $1 must
        // not contain duplicates. When `record_party` is enabled, verifies that the uploader matches
        // writer $4 and also allows already-attached keys (for edit forms re-submitting existing
        // images), applying the expiry check only to unattached keys while keeping the original
        // `attached_at`. Without `record_party`, ownership cannot be verified so attached keys are rejected.
        #(
          "framework/blob_attach",
          "-- GENERATED from framework.blob_attach — do not edit\n"
            <> "WITH held AS (SELECT key FROM "
            <> f
            <> case blobs.record_party {
            True ->
              ".blob WHERE key=ANY($1::text[]) AND party=$4::text AND (attached_at IS NOT NULL OR created_at>$3::timestamptz)"
            False ->
              ".blob WHERE key=ANY($1::text[]) AND attached_at IS NULL AND created_at>$3::timestamptz"
          }
            <> " FOR UPDATE), attached AS (UPDATE "
            <> f
            <> case blobs.record_party {
            True ->
              ".blob SET attached_at=COALESCE(attached_at,$2::timestamptz)"
            False -> ".blob SET attached_at=$2::timestamptz"
          }
            <> " WHERE key IN (SELECT key FROM held) RETURNING key)\n"
            <> "SELECT "
            <> f
            <> ".require_rows(CASE WHEN count(*)=cardinality($1::text[]) THEN 1 ELSE 0 END,'blob_not_found') FROM attached;\n",
        ),
        // Selects unattached rows uploaded after cutoff $2 for `x.blobs.complete`/`abort`
        // (matching uploader party $3 when `record_party` is enabled).
        #(
          "framework/blob_pending",
          "-- GENERATED from framework.blob_pending — do not edit\n"
            <> "SELECT key FROM "
            <> f
            <> ".blob WHERE key=$1 AND attached_at IS NULL AND created_at>$2::timestamptz"
            <> case blobs.record_party {
            True -> " AND party=$3::text"
            False -> ""
          }
            <> ";\n",
        ),
        #(
          "framework/blob_record",
          "-- GENERATED from framework.blob_record — do not edit\n"
            <> "INSERT INTO "
            <> f
            <> ".blob(key,party,created_at) VALUES($1,$2,$3::timestamptz);\n",
        ),
        // Deletes up to $2 oldest unattached rows older than cutoff $1 and returns their keys
        // (re-checks `attached_at IS NULL` in the DELETE). When Entities contain `Blob` fields,
        // skips any key still referenced by an Entity row.
        #(
          "framework/blob_sweep",
          "-- GENERATED from framework.blob_sweep — do not edit\n"
            <> "DELETE FROM "
            <> f
            <> ".blob WHERE key IN (SELECT key FROM "
            <> f
            <> case live {
            Some(referenced) ->
              ".blob b WHERE attached_at IS NULL AND created_at<$1::timestamptz AND NOT ("
              <> referenced
              <> ")"
            None ->
              ".blob WHERE attached_at IS NULL AND created_at<$1::timestamptz"
          }
            <> " ORDER BY created_at LIMIT $2::int) AND attached_at IS NULL RETURNING key;\n",
        ),
      ]
      |> list.append(case live {
        None -> []
        // Detach unreferenced blobs: clears `attached_at` and resets `created_at` to $1 on up to $2
        // attached rows that are no longer referenced by any Entity `Blob` field (so `blob_sweep`
        // deletes them after `orphan_hours` if still unreferenced). Uses `SKIP LOCKED` to avoid
        // blocking concurrent `blob_attach` (`FOR UPDATE`) calls.
        Some(referenced) -> [
          #(
            "framework/blob_detach",
            "-- GENERATED from framework.blob_detach — do not edit\n"
              <> "UPDATE "
              <> f
              <> ".blob SET attached_at=NULL, created_at=$1::timestamptz WHERE key IN (SELECT key FROM "
              <> f
              <> ".blob b WHERE attached_at IS NOT NULL AND NOT ("
              <> referenced
              <> ") ORDER BY attached_at LIMIT $2::int FOR UPDATE SKIP LOCKED) RETURNING key;\n",
          ),
        ]
      })
      |> list.sort(fn(a, b) { string.compare(a.0, b.0) })
    }
  }
}

/// Location of a single `Blob` field on an Entity: schema-qualified table, column, and encoding shape.
pub type BlobColumn {
  BlobColumn(table: String, column: String, shape: ColumnShape)
}

pub type ColumnShape {
  /// `Blob`, `Option(Blob)`, or a `Blob` alias in a text column, or a field split out by `SplitColumns`.
  Single
  /// Template inside a jsonb column (`List(Blob)` as `[key]`, record as `{"<field>": ...}`), queried with `@>`.
  Json(Template)
  /// Record stored in a text column (serialized as JSON by the driver); cast to `::jsonb` and matched with `@>`.
  TextJson(Template)
  /// `List(Blob)` stored as a SQL `text[]` array column.
  SqlArray
}

/// Path template to a key inside a jsonb value. `Key` is the key string, `Member` is an object field,
/// `Each` is an array element. `Option` is represented as either the value or null so it is omitted.
pub type Template {
  Key
  Member(label: String, inner: Template)
  Each(inner: Template)
}

/// Collects all Entity `Blob` column locations (in declaration order) and any unrepresentable fields
/// (for Article 78 diagnostics). Traverses records (single-constructor, all-labeled, including other
/// modules), `List`, `Option`, nesting, and aliases. Ignores `Derived` properties (no DB column).
pub fn columns(
  app: App,
  units: List(Unit),
) -> #(List(BlobColumn), List(String)) {
  let found =
    list.flat_map(app.entities, fn(entity) {
      let path = "entity/" <> entity.module
      let annotated = case list.find(units, fn(unit) { unit.path == path }) {
        Error(_) -> []
        Ok(unit) ->
          case g.find_custom_type(unit.module, entity.type_name) {
            Some(glance.CustomType(variants: [variant], ..)) ->
              list.filter_map(variant.fields, fn(field) {
                case g.variant_field_label(field) {
                  Some(label) ->
                    Ok(#(
                      label,
                      reader.shape_in(unit.module, g.variant_field_type(field)),
                    ))
                  None -> Error(Nil)
                }
              })
            _ -> []
          }
      }
      let derived = storage.derived(app, entity)
      list.filter_map(entity.props, fn(prop) {
        // Relation columns (`Has`, `Held`, `Link`, `Multi`) hold the target Entity's key
        case
          prop.kind,
          list.contains(derived, prop.name),
          list.key_find(annotated, prop.name)
        {
          model.RelProp(..), _, _ -> Error(Nil)
          _, False, Ok(shape) -> Ok(#(entity, prop, shape))
          _, _, _ -> Error(Nil)
        }
      })
      |> list.map(fn(item) {
        let #(entity, prop, shape) = item
        let where = path <> " field " <> prop.name
        case templates(units, path, [], shape) {
          Error(reason) -> #([], [where <> ": " <> reason])
          Ok([]) -> #([], [])
          Ok(found) -> placed(app, entity, prop, where, found)
        }
      })
    })
  #(
    list.flat_map(found, fn(item) { item.0 }),
    list.flat_map(found, fn(item) { item.1 }),
  )
}

/// Places a template onto a column according to `storage` (`SplitColumns`, `Array`) and the SQL column type
/// (`text` for raw key strings or JSON objects, `jsonb` for templates).
fn placed(
  app: App,
  entity: model.Entity,
  prop: model.Prop,
  where: String,
  found: List(Template),
) -> #(List(BlobColumn), List(String)) {
  let table = entity.schema <> "." <> entity.table
  let row =
    list.find(app.server.storage, fn(row) {
      case row {
        model.SplitColumns(entity: module, property: property, ..)
        | model.ArrayColumn(entity: module, property: property, ..)
        | model.TextSum(entity: module, property: property, ..) ->
          module == entity.module && property == prop.name
        _ -> False
      }
    })
  let field =
    list.find(entity.fields, fn(field) {
      field.name == entity.name <> naming.pascal(prop.name)
    })
  case row, field, prop.kind {
    _, _, model.SumProp(..) -> #([], [
      where <> ": a Blob inside a type with 2 or more constructors",
    ])
    Ok(model.SplitColumns(columns: split, ..)), _, _ ->
      list.map(found, fn(template) {
        case template {
          Member(label: label, inner: Key) ->
            case list.key_find(split, label) {
              Ok(column) -> #([BlobColumn(table, column, Single)], [])
              // Non-split fields are not written as separate columns
              Error(_) -> #([], [])
            }
          Member(label: label, ..) -> #([], [
            where
            <> ", field "
            <> label
            <> ": a Blob in a storage Split column (it holds JSON text)",
          ])
          _ -> #([], [
            where
            <> ": a Blob where the storage Split is not on a field of a one-constructor record",
          ])
        }
      })
      |> list.fold(#([], []), fn(acc, item) {
        #(list.append(acc.0, item.0), list.append(acc.1, item.1))
      })
    Ok(model.ArrayColumn(..)), Ok(field), _ ->
      case found, verb.sql_type_field(app, field) {
        [Each(Key)], "text[]" -> #(
          [BlobColumn(table, field.column, SqlArray)],
          [],
        )
        _, _ -> #([], [
          where
          <> ": a Blob where the storage Array column is not a text[] of keys",
        ])
      }
    Ok(_), _, _ -> #([], [where <> ": a Blob in a storage Text column"])
    Error(_), Ok(field), _ ->
      case verb.sql_type_field(app, field), found {
        "text", [Key] -> #([BlobColumn(table, field.column, Single)], [])
        // Top-level records (objects) are stored as JSON text. Lists (SQL array literals) and shapes mixing raw keys cannot be queried here.
        "text", _ ->
          case
            list.all(found, fn(template) {
              case template {
                Member(..) -> True
                _ -> False
              }
            })
          {
            True -> #(
              list.map(found, fn(template) {
                BlobColumn(table, field.column, TextJson(template))
              }),
              [],
            )
            False -> #([], [
              where
              <> ": a Blob that goes into a text column as neither a key string nor a JSON object",
            ])
          }
        "jsonb", _ -> #(
          list.map(found, fn(template) {
            BlobColumn(table, field.column, Json(template))
          }),
          [],
        )
        kind, _ -> #([], [
          where
          <> ": a Blob that goes into a "
          <> kind
          <> " column other than as the key string itself",
        ])
      }
    _, Error(_), _ -> #([], [where <> ": a Blob with no column"])
  }
}

/// Builds JSON templates for `Blob` occurrences matching codec `encode` output, or `Error(reason)`
/// if unrepresentable. `home` is the module path for unqualified types; `trail` tracks `<path>.<name>`
/// of records currently being traversed.
fn templates(
  units: List(Unit),
  home: String,
  trail: List(String),
  shape: model.TypeShape,
) -> Result(List(Template), String) {
  case shape {
    model.NamedShape(module: Some("yumemi/blob"), name: "Blob", ..) -> Ok([Key])
    model.NamedShape(
      module: Some("gleam/option"),
      name: "Option",
      parameters: [inner],
    )
    | model.NamedShape(module: None, name: "Option", parameters: [inner]) ->
      templates(units, home, trail, inner)
    model.NamedShape(module: None, name: "List", parameters: [inner]) ->
      templates(units, home, trail, inner)
      |> result_map(list.map(_, Each))
    model.TupleShape(_) -> blobless(units, home, shape, "a Blob inside a tuple")
    model.NamedShape(module: module, name: name, parameters: parameters) -> {
      let path = option.unwrap(module, home)
      let key = path <> "." <> name
      let unit = list.find(units, fn(unit) { unit.path == path })
      let alias = case unit {
        Ok(unit) -> g.find_type_alias(unit.module, name)
        Error(_) -> None
      }
      case unit, alias, reader.record_of(units, path, name) {
        Ok(unit),
          Some(glance.TypeAlias(parameters: [], aliased: aliased, ..)),
          _
        -> templates(units, path, trail, reader.shape_in(unit.module, aliased))
        _, Some(_), _ ->
          blobless(
            units,
            home,
            shape,
            "a Blob inside alias " <> key <> ", which has type parameters",
          )
        _, None, Some(#(unit, glance.CustomType(parameters: [], ..), variant))
        ->
          case list.contains(trail, key) {
            True ->
              blobless(
                units,
                home,
                shape,
                "a Blob inside record "
                  <> key
                  <> ", which has itself as a field",
              )
            False -> {
              let fields =
                list.try_map(variant.fields, fn(field) {
                  let label = option.unwrap(g.variant_field_label(field), "")
                  templates(
                    units,
                    unit.path,
                    [key, ..trail],
                    reader.shape_in(unit.module, g.variant_field_type(field)),
                  )
                  |> result_map(fn(found) { #(label, found) })
                })
              case fields {
                Error(reason) -> Error(reason)
                // Single-field records named `key` or `value` are unwrapped by the codec
                Ok([#("key", found)]) | Ok([#("value", found)]) -> Ok(found)
                Ok(fields) ->
                  Ok(
                    list.flat_map(fields, fn(field) {
                      list.map(field.1, Member(js_label(field.0), _))
                    }),
                  )
              }
            }
          }
        _, None, _ ->
          blobless(
            units,
            home,
            model.NamedShape(
              module: Some(path),
              name: name,
              parameters: parameters,
            ),
            "a Blob inside "
              <> key
              <> ", which is not a record (2 or more constructors, unlabelled fields, opaque or type parameters)",
          )
      }
    }
  }
}

/// Succeeds if `shape` contains no `Blob`, otherwise returns `Error(reason)`.
fn blobless(
  units: List(Unit),
  home: String,
  shape: model.TypeShape,
  reason: String,
) -> Result(List(Template), String) {
  case mentions(units, home, [], shape) {
    True -> Error(reason)
    False -> Ok([])
  }
}

/// Whether `Blob` appears anywhere inside a type (follows type arguments, aliases, and custom type fields).
fn mentions(
  units: List(Unit),
  home: String,
  seen: List(String),
  shape: model.TypeShape,
) -> Bool {
  case shape {
    model.NamedShape(module: Some("yumemi/blob"), name: "Blob", ..) -> True
    model.TupleShape(items) -> list.any(items, mentions(units, home, seen, _))
    // Type arguments on framework types (`er.Key(E)`, `Sealed`, etc.) do not carry blob values
    model.NamedShape(module: Some("yumemi/" <> _), ..) -> False
    model.NamedShape(module: module, name: name, parameters: parameters) ->
      list.any(parameters, mentions(units, home, seen, _))
      || {
        let path = option.unwrap(module, home)
        let key = path <> "." <> name
        case
          list.contains(seen, key),
          list.find(units, fn(unit) { unit.path == path })
        {
          False, Ok(unit) -> {
            let seen = [key, ..seen]
            let inside = fn(annotation) {
              mentions(
                units,
                path,
                seen,
                reader.shape_in(unit.module, annotation),
              )
            }
            case
              g.find_type_alias(unit.module, name),
              g.find_custom_type(unit.module, name)
            {
              Some(alias), _ -> inside(alias.aliased)
              None, Some(custom) ->
                list.any(custom.variants, fn(variant) {
                  list.any(variant.fields, fn(field) {
                    inside(g.variant_field_type(field))
                  })
                })
              None, None -> False
            }
          }
          _, _ -> False
        }
      }
  }
}

/// Matches Gleam's JavaScript `$`-escaping of reserved record field names (used by codec `encode`).
fn js_label(label: String) -> String {
  case label {
    "then" | "constructor" | "prototype" -> label <> "$"
    _ -> label
  }
}

fn result_map(result: Result(a, e), f: fn(a) -> b) -> Result(b, e) {
  case result {
    Ok(value) -> Ok(f(value))
    Error(error) -> Error(error)
  }
}

/// Builds the SQL predicate checking whether `b.key` appears in any Entity `Blob` column.
/// Returns `Some` only when `reclaim: True`, at least one column exists, and Article 78 passes
/// (otherwise `None`: no detach SQL is emitted and sweep removes only unattached blobs). `b` aliases `framework.blob`.
pub fn live_sql(app: App, units: List(Unit)) -> Option(String) {
  case app.server.blobs, columns(app, units) {
    Some(model.Blobs(reclaim: True, ..)), #([_, ..] as found, []) ->
      Some(string.join(
        list.map(found, fn(column) {
          let name = "t.\"" <> column.column <> "\""
          "EXISTS(SELECT 1 FROM "
          <> column.table
          <> " t WHERE "
          <> case column.shape {
            Single -> name <> "=b.key"
            Json(template) -> name <> " @> " <> json_of(template)
            TextJson(template) -> name <> "::jsonb @> " <> json_of(template)
            SqlArray -> "b.key=ANY(" <> name <> ")"
          }
          <> ")"
        }),
        " OR ",
      ))
    _, _ -> None
  }
}

/// Renders a jsonb template matching `b.key`.
fn json_of(template: Template) -> String {
  case template {
    Key -> "to_jsonb(b.key)"
    Each(Key) -> "jsonb_build_array(b.key)"
    Each(inner) -> "jsonb_build_array(" <> json_of(inner) <> ")"
    Member(label, Key) -> "jsonb_build_object('" <> label <> "',b.key)"
    Member(label, inner) ->
      "jsonb_build_object('" <> label <> "'," <> json_of(inner) <> ")"
  }
}

/// Header hash is computed from the DDL body (independent of app inputs; changes with framework version).
pub fn ddl() -> String {
  let body = ddl_body()
  "-- GENERATED from yumemi framework.blob [sha256:"
  <> digest.short(body)
  <> "] — do not edit\n"
  <> body
}

fn ddl_body() -> String {
  let f = schema.framework
  "-- Apply this to the app's database before you deploy this version; yumemi does not run it.
-- One row per uploaded media (key, uploading party, upload time, attach time).
-- `x.blobs.put` of ★ writes it before media storage, a write Service with `Blob` Args sets the attached mark, and cron deletes
-- rows and media still unattached after `orphan_hours`. Apply before you deploy an app that declares `blobs`.
CREATE SCHEMA IF NOT EXISTS "
  <> f
  <> ";

CREATE TABLE IF NOT EXISTS "
  <> f
  <> ".blob (
  key text NOT NULL,
  party text,
  created_at timestamptz NOT NULL,
  attached_at timestamptz,
  CONSTRAINT blob_pkey PRIMARY KEY (key)
);
-- Looks up unattached rows, oldest first (`framework/blob_sweep`)
CREATE INDEX IF NOT EXISTS blob_unattached ON "
  <> f
  <> ".blob (created_at) WHERE attached_at IS NULL;
"
}

/// Renders the `blobs` definition for `http_runtime.mjs` (empty string when undeclared).
pub fn spec_js(app: App, units: List(Unit)) -> String {
  case app.server.blobs {
    None -> ""
    Some(blobs) ->
      "const blobs={store:"
      <> quoted(blobs.store)
      <> ",recordParty:"
      <> case blobs.record_party {
        True -> "true"
        False -> "false"
      }
      <> ",orphanHours:"
      <> int.to_string(blobs.orphan_hours)
      <> case live_sql(app, units) {
        Some(_) -> ",detach:true"
        None -> ""
      }
      <> edge_js(app)
      <> ",access:["
      <> string.join(
        list.map(blobs.access, fn(access) {
          "{kind:"
          <> quoted(access.kind)
          <> ",service:"
          <> quoted(access.service)
          <> ",fields:["
          <> string.join(list.map(access.fields, quoted), ",")
          <> "]"
          <> case app.server.edge {
            Some(_) -> ",id:" <> quoted(id_kind(app, units, access.service))
            None -> ""
          }
          <> "}"
        }),
        ",",
      )
      <> "]};\n"
  }
}

/// Renders the `edge` section inside the `blobs` spec (empty string when undeclared).
/// `variants` maps media variant names to `{width, height, fit}` for `?v=<name>` lookup and transforms.
fn edge_js(app: App) -> String {
  case app.server.edge {
    None -> ""
    Some(edge) ->
      ",edge:{images:"
      <> case edge.images {
        Some(name) -> quoted(name)
        None -> "null"
      }
      <> ",cache:"
      <> case edge.cache {
        Some(cache) ->
          "{env:"
          <> quoted(cache.env)
          <> ",seconds:"
          <> int.to_string(cache.seconds)
          <> "}"
        None -> "null"
      }
      <> ",variants:{"
      <> case app.server.media {
        Some(media) ->
          string.join(
            list.map(media.variants, fn(variant) {
              variant.name
              <> ":{width:"
              <> int.to_string(variant.width)
              <> ",height:"
              <> case variant.height {
                Some(height) -> int.to_string(height)
                None -> "null"
              }
              <> ",fit:"
              <> quoted(variant.fit)
              <> "}"
            }),
            ",",
          )
        None -> ""
      }
      <> "}}"
  }
}

/// Rows for the env table as `(source, name, "vars" | "secret")`.
pub fn env_rows(app: App) -> List(#(String, String, String)) {
  case app.server.blobs {
    None -> []
    Some(blobs) -> {
      let store = blobs.store
      [
        // Source label is also used in Article 69 collision messages. Workers uses an R2 binding; Lambda uses an S3 bucket name.
        #("blobs store", store, "vars"),
        #(
          "blobs endpoint (Lambda, optional — the S3-compatible endpoint of R2 https://<account>.r2.cloudflarestorage.com or another; AWS S3 if absent)",
          store <> "_ENDPOINT",
          "vars",
        ),
        #(
          "blobs signing region (Lambda, optional — AWS_REGION by default; auto for R2)",
          store <> "_REGION",
          "vars",
        ),
        #(
          "blobs key id (Lambda, optional — the key of an R2 API token; the execution role's key if absent)",
          store <> "_ACCESS_KEY_ID",
          "secret",
        ),
        #(
          "blobs key secret (Lambda, optional — set it together with the key id)",
          store <> "_SECRET_ACCESS_KEY",
          "secret",
        ),
      ]
      |> list.append(case app.server.edge {
        // Edge cache purge (CloudFront distribution on Lambda). Workers `<env>_ZONE`/`<env>_TOKEN` and Images bindings are omitted on Lambda.
        Some(model.Edge(cache: Some(cache), ..)) -> [
          #(
            "edge cache distribution (Lambda, optional — the ID of the CloudFront distribution; nothing is kept at the edge if absent)",
            cache.env <> "_DISTRIBUTION",
            "vars",
          ),
        ]
        _ -> []
      })
    }
  }
}

/// Articles 73, 78, and 83 diagnostics plus Lambda feature-omission warnings.
pub fn notes(app: App, units: List(Unit)) -> List(Note) {
  list.append(store_notes(app, units), edge_notes(app))
}

/// Article 83 diagnostics and warnings for apps targeting `Lambda`.
fn edge_notes(app: App) -> List(Note) {
  case app.server.edge {
    None -> []
    Some(edge) -> {
      let variants = case app.server.media {
        Some(media) -> media.variants
        None -> []
      }
      let names =
        list.flatten([
          case edge.images {
            Some(name) -> [#("images", name)]
            None -> []
          },
          case edge.cache {
            Some(cache) -> [#("cache env", cache.env)]
            None -> []
          },
        ])
      let conflicts =
        list.flatten([
          case app.server.blobs {
            None -> [
              "blobs is not declared (edge adds to the media reads of blobs)",
            ]
            Some(_) -> []
          },
          case edge.images, variants {
            Some(_), [] -> [
              "images is written but media has no variants (nothing to transform to)",
            ]
            _, _ -> []
          },
          list.filter_map(names, fn(item) {
            case env_name(item.1) {
              True -> Error(Nil)
              False ->
                Ok(item.0 <> " \"" <> item.1 <> "\" is not [A-Z][A-Z0-9_]*")
            }
          }),
          case edge.cache {
            Some(cache) if cache.seconds < 60 || cache.seconds > 2_592_000 -> [
              "cache seconds is outside 60–2592000 (30 days)",
            ]
            _ -> []
          },
        ])
        |> list.map(fn(text) {
          Note(
            class: stop.Conflict,
            text: "server.gleam: edge: " <> text <> " (article 83)",
          )
        })
      let lambda =
        list.any(option.unwrap(app.server.targets, []), fn(target) {
          case target {
            model.LambdaTarget(..) -> True
            _ -> False
          }
        })
      let dropped =
        list.flatten([
          case edge.images {
            Some(_) -> [
              "media transforms (Images): only transformed variants (<key>/<name> in media storage) are served, otherwise the original",
            ]
            None -> []
          },
          case edge.cache {
            Some(cache) -> [
              "the edge cache in the function (Cache API): public media is kept in CloudFront by the response's s-maxage, and purge is CreateInvalidation (env "
              <> cache.env
              <> "_DISTRIBUTION; nothing is kept at the edge if absent)",
            ]
            None -> []
          },
        ])
      let warning = case lambda, dropped {
        True, [_, ..] -> [
          Note(
            class: stop.Warning,
            text: "server.gleam: edge: Lambda drops "
              <> string.join(dropped, "; ")
              <> " (also listed in dropped of health)",
          ),
        ]
        _, _ -> []
      }
      list.append(conflicts, warning)
    }
  }
}

fn env_name(text: String) -> Bool {
  case string.to_graphemes(text) {
    [first, ..rest] ->
      string.contains("ABCDEFGHIJKLMNOPQRSTUVWXYZ", first)
      && list.all(rest, fn(c) {
        string.contains("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_", c)
      })
    [] -> False
  }
}

/// Articles 73 and 78 diagnostics.
fn store_notes(app: App, units: List(Unit)) -> List(Note) {
  case app.server.blobs {
    None -> []
    Some(blobs) -> {
      let hours = case blobs.orphan_hours < 1 {
        True -> [
          "orphan_hours is less than 1 (unattached media are kept at least 1 hour before deletion)",
        ]
        False -> []
      }
      let kinds = list.map(blobs.access, fn(access) { access.kind })
      let access =
        list.flat_map(blobs.access, fn(access) {
          access_notes(app, units, access, kinds)
        })
      // Article 78: when `reclaim: True`, reject `Blob` fields that attach can track but the predicate cannot inspect (prevents silent deletion during sweep).
      let reclaim = case blobs.reclaim {
        True -> columns(app, units).1
        False -> []
      }
      list.append(hours, access)
      |> list.unique
      |> list.map(fn(text) {
        Note(
          class: stop.Conflict,
          text: "server.gleam: blobs: " <> text <> " (article 73)",
        )
      })
      |> list.append(
        list.map(list.unique(reclaim), fn(text) {
          Note(
            class: stop.Conflict,
            text: "server.gleam: blobs reclaim: "
              <> text
              <> " (the predicate for detached media cannot be seen, so attached media would be reclaimed and deleted) (article 78)"
              <> " — change the type to a record, List, Option or alias, or set reclaim: False",
          )
        }),
      )
    }
  }
}

fn access_notes(
  app: App,
  units: List(Unit),
  access: model.BlobAccess,
  kinds: List(String),
) -> List(String) {
  let where = "access \"" <> access.kind <> "\""
  list.flatten([
    case lower_name(access.kind) {
      True -> []
      False -> [where <> ": kind is not [a-z][a-z0-9_]*"]
    },
    case list.count(kinds, fn(kind) { kind == access.kind }) > 1 {
      True -> [where <> ": kind appears more than once"]
      False -> []
    },
    case access.fields {
      [] -> [where <> ": fields is empty"]
      fields ->
        list.filter(fields, fn(field) {
          list.count(fields, fn(other) { other == field }) > 1
        })
        |> list.unique
        |> list.map(fn(field) {
          where <> ": field " <> field <> " appears more than once"
        })
    },
    case
      list.find(app.services, fn(service) { service.module == access.service })
    {
      Error(_) -> [where <> ": Service " <> access.service <> " does not exist"]
      Ok(service) ->
        list.flatten([
          case service.effect {
            model.ReadEffect -> []
            model.WriteEffect -> [
              where
              <> ": Service "
              <> access.service
              <> " is not a read Service",
            ]
          },
          // Blob endpoints look up Services from the entry route table, so unrouted or System-only Services would always 404.
          case
            service.subjects != []
            && list.all(service.subjects, fn(subject) {
              subject == model.SubjectSystem
            })
          {
            True -> [
              where
              <> ": the allow of Service "
              <> access.service
              <> " is System only (the media endpoint calls it as the viewer)",
            ]
            False ->
              case
                list.any(entry.routes(app), fn(route) {
                  route.service == access.service
                })
              {
                True -> []
                False -> [
                  where
                  <> ": Service "
                  <> access.service
                  <> " has no route on any entry (the media endpoint looks the Service up among the entries' routes)",
                ]
              }
          },
          case has_args(units, access.service) {
            True -> []
            False -> [
              where
              <> ": the Args of Service "
              <> access.service
              <> " has no fields (the first field takes the id from the URL)",
            ]
          },
          case out_fields(units, access.service) {
            None -> [
              where
              <> ": the Out of Service "
              <> access.service
              <> " is not a one-constructor record with fields (the key fields cannot be looked up)",
            ]
            Some(labelled) ->
              list.filter_map(access.fields, fn(field) {
                case list.key_find(labelled, field) {
                  Error(_) ->
                    Ok(
                      where
                      <> ": field "
                      <> field
                      <> " is not in the Out of Service "
                      <> access.service,
                    )
                  Ok(shape) ->
                    case blob_field(shape) {
                      True -> Error(Nil)
                      False ->
                        Ok(
                          where
                          <> ": the type of field "
                          <> field
                          <> " is not Blob, List(Blob) or Option(Blob) (the Out of Service "
                          <> access.service
                          <> ")",
                        )
                    }
                }
              })
          },
        ])
    },
  ])
}

/// Field names and types of single-constructor record `type_name` in the Service's module (`None` if any field is unlabeled).
fn record_labels(
  units: List(Unit),
  service: String,
  type_name: String,
) -> Option(List(#(String, model.TypeShape))) {
  case list.find(units, fn(unit) { unit.path == "service/" <> service }) {
    Error(_) -> None
    Ok(unit) ->
      case g.find_custom_type(unit.module, type_name) {
        Some(glance.CustomType(
          variants: [glance.Variant(fields: fields, ..)],
          ..,
        ))
          if fields != []
        -> {
          let labelled =
            list.filter_map(fields, fn(field) {
              case g.variant_field_label(field) {
                Some(label) ->
                  Ok(#(
                    label,
                    reader.shape_in(unit.module, g.variant_field_type(field)),
                  ))
                None -> Error(Nil)
              }
            })
          case list.length(labelled) == list.length(fields) {
            True -> Some(labelled)
            False -> None
          }
        }
        _ -> None
      }
  }
}

/// SQL type of the `<id>` parameter (first field of the read Service's `Args`).
/// Included as `id` on `access` entries when `edge` is declared so the runtime canonicalizes
/// edge keys, tags, and purge IDs (`canonicalKey` in `seal.mjs`). Defaults to `text` for anything
/// other than uuid value types, `Int`, `Range`, or `Key` targeting a uuid key.
fn id_kind(app: App, units: List(Unit), service: String) -> String {
  case record_labels(units, service, "Args") {
    Some([#(_, shape), ..]) -> shape_kind(app, shape)
    _ -> "text"
  }
}

fn shape_kind(app: App, shape: model.TypeShape) -> String {
  case shape {
    model.NamedShape(module: None, name: "Int", ..) -> "integer"
    model.NamedShape(
      module: Some("yumemi/er"),
      name: "Key",
      parameters: [model.NamedShape(name: entity, ..)],
    ) ->
      case model.entity_by_name(app.entities, entity) {
        Some(found) ->
          case
            found.key_columns,
            list.find(found.fields, fn(field) {
              field.column == found.key_column
            })
          {
            [_], Ok(field) -> verb.sql_type_field(app, field)
            _, _ -> "text"
          }
        None -> "text"
      }
    model.NamedShape(module: Some(path), ..) ->
      case
        string.starts_with(path, "gen/types/"),
        list.find(app.value_types, fn(value) {
          value.name == string.drop_start(path, 10)
        })
      {
        True, Ok(value_type) ->
          case value_type.spec {
            "Uuid" -> "uuid"
            "Range" -> "integer"
            _ -> "text"
          }
        _, _ -> "text"
      }
    _ -> "text"
  }
}

fn out_fields(
  units: List(Unit),
  service: String,
) -> Option(List(#(String, model.TypeShape))) {
  record_labels(units, service, "Out")
}

/// Supported blob field types: `Blob`, `List(Blob)`, and `Option(Blob)`.
fn blob_field(shape: model.TypeShape) -> Bool {
  case shape {
    model.NamedShape(module: None, name: "List", parameters: [inner])
    | model.NamedShape(
        module: Some("gleam/option"),
        name: "Option",
        parameters: [inner],
      )
    | model.NamedShape(module: None, name: "Option", parameters: [inner]) ->
      blob(inner)
    _ -> blob(shape)
  }
}

fn blob(shape: model.TypeShape) -> Bool {
  case shape {
    model.NamedShape(module: Some("yumemi/blob"), name: "Blob", parameters: []) ->
      True
    _ -> False
  }
}

fn has_args(units: List(Unit), service: String) -> Bool {
  option.is_some(record_labels(units, service, "Args"))
}

fn lower_name(text: String) -> Bool {
  case string.to_graphemes(text) {
    [] -> False
    [first, ..rest] ->
      string.contains("abcdefghijklmnopqrstuvwxyz", first)
      && list.all(rest, fn(char) {
        string.contains("abcdefghijklmnopqrstuvwxyz0123456789_", char)
      })
  }
}

fn quoted(text: String) -> String {
  "'"
  <> text
  |> string.replace("\\", "\\\\")
  |> string.replace("'", "\\'")
  <> "'"
}
