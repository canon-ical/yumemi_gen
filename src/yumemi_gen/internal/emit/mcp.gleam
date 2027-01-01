//// MCP entry support — tool definitions for Services reachable from `credential: SessionMcp`
//// entries, plus DDL and SQL for `framework.grant` and `audit_entry` columns.
////
//// - `src/gen/mcp-tools.json` — per-entry tool array (contract file); `src/gen/mcp_tools.mjs` —
////   runtime constants (Service -> tool definition, MCP entry -> allowed subject kinds). Emitted
////   only for apps with an MCP entry.
//// - Tool set matches HTTP route candidates (runtime pulls from `routesFor(entry)` and reads tool
////   metadata here): `name` is the Service module name, `inputSchema` derives from `Args` (same
////   vocabulary as HTTP decode), `outputSchema` from `Out` (when it is a labeled record),
////   `description` from the first `////` paragraph (capped at 1,000 chars), and `annotations` from
////   HTTP method and presence of connector calls. Write tools accept optional `_idempotency_key`.
//// - `db/framework/grant.sql` and default SQL `framework/grant_{issue,refresh,refresh_reuse,revoke}`
////   (only for apps with an MCP entry). `framework/grant_resolve` (same projection as session
////   resolve) and `framework/grant_subjects` query the app's subject tables, so they must be
////   app-provided (or auto-derived when `app.server.auth != None`).
//// - `db/framework/audit_entry.sql` and default SQL `framework/audit_entry` — adds entry, medium,
////   and client columns to audit rows for all apps (apply the DDL before deploying).

import glance
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import yumemi/schema
import yumemi_gen/internal/digest
import yumemi_gen/internal/emit/entry as entry_emit
import yumemi_gen/internal/emit/types.{type File, File}
import yumemi_gen/internal/glance_util as g
import yumemi_gen/internal/model.{type App, type Service}
import yumemi_gen/internal/naming
import yumemi_gen/internal/source.{type Unit}
import yumemi_gen/internal/stop

/// Maximum length of a tool description in characters.
const description_limit = 1000

pub fn enabled(app: App) -> Bool {
  list.any(app.entries, model.entry_mcp)
}

pub fn files(app: App, units: List(Unit)) -> List(File) {
  let audit = File(path: "db/framework/audit_entry.sql", text: audit_ddl())
  case enabled(app) {
    False -> [audit]
    True -> {
      let tools = tool_rows(app, units)
      [
        audit,
        File(path: "db/framework/grant.sql", text: grant_ddl()),
        File(path: "src/gen/mcp-tools.json", text: tools_json(app, tools)),
        File(path: "src/gen/mcp_tools.mjs", text: tools_module(app, tools)),
      ]
    }
  }
}

/// Requires app-provided `framework/grant_resolve` and `framework/grant_subjects` (not generated
/// since they query app subject tables). Skipped when `app.server.auth != None` because defaults are derived automatically.
pub fn notes(
  app: App,
  app_queries: List(#(String, String)),
) -> List(stop.Note) {
  let has = fn(key) { list.any(app_queries, fn(query) { query.0 == key }) }
  case enabled(app), app.server.auth {
    False, _ | _, Some(_) -> []
    True, None ->
      [
        #(
          "framework/grant_resolve",
          "the one statement of check 6: the same projection as the session statement (with subject_party and suspended) plus entry, grant_id, client, credential_version, credential_floor, access_expires_at, expires_at and revoked_at",
        ),
        #(
          "framework/grant_subjects",
          "the one statement the consent screen and grant_issue check against: return the party's subjects as rows of {party, kind, id, name?}, with the same conditions as the session's subjects",
        ),
      ]
      |> list.filter(fn(pair) { !has(pair.0) })
      |> list.map(fn(pair) {
        stop.Note(
          class: stop.Conflict,
          text: "mcp: credential: there is a SessionMcp entry but no db/queries/"
            <> pair.0
            <> ".sql — write "
            <> pair.1,
        )
      })
  }
}

pub fn queries(app: App) -> List(#(String, String)) {
  let f = schema.framework
  let audit = #(
    "framework/audit_entry",
    "-- GENERATED from framework.audit_entry — do not edit\n"
      <> "INSERT INTO "
      <> f
      <> ".audit(request_id,stage,service,party,result,at,entry,medium,client) VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9);\n",
  )
  case enabled(app) {
    False -> [audit]
    True -> [
      audit,
      #(
        "framework/grant_issue",
        "-- GENERATED from framework.grant_issue — do not edit\n"
          <> "WITH f AS (\n INSERT INTO "
          <> f
          <> ".credential_floor(party,version) VALUES($2,0)\n ON CONFLICT(party) DO UPDATE SET version=credential_floor.version RETURNING version\n)\n"
          <> "INSERT INTO "
          <> f
          <> ".\"grant\"(id,party,entry,subject_kind,subject_id,client,credential_version,access_hash,access_expires_at,refresh_hash,expires_at,created_at)\n"
          <> "SELECT $1::uuid,$2,$3,$4,$5,$6,$7::integer,$8,$9::timestamptz,$10,$11::timestamptz,$12::timestamptz FROM f WHERE $7::integer>=f.version\n"
          <> "RETURNING id;\n",
      ),
      // Record rotated refresh token hashes in `grant_refresh_used` for reuse detection (`grant_refresh_reuse`)
      #(
        "framework/grant_refresh",
        "-- GENERATED from framework.grant_refresh — do not edit\n"
          <> "WITH g AS (\n UPDATE "
          <> f
          <> ".\"grant\" g SET access_hash=$2,access_expires_at=$3::timestamptz,refresh_hash=$4,expires_at=$5::timestamptz,used_at=$6::timestamptz\n"
          <> " WHERE g.refresh_hash=$1 AND g.revoked_at IS NULL AND g.expires_at>$6::timestamptz\n"
          <> "  AND g.credential_version>=COALESCE((SELECT version FROM "
          <> f
          <> ".credential_floor WHERE party=g.party),0)\n"
          <> " RETURNING g.id,g.entry,g.client\n), u AS (\n INSERT INTO "
          <> f
          <> ".grant_refresh_used(refresh_hash,grant_id,used_at) SELECT $1,id,$6::timestamptz FROM g\n)\n"
          <> "SELECT id,entry,client FROM g;\n",
      ),
      // A previously rotated refresh token was presented again: revoke its grant (OAuth 2.1 reuse detection)
      #(
        "framework/grant_refresh_reuse",
        "-- GENERATED from framework.grant_refresh_reuse — do not edit\n"
          <> "UPDATE "
          <> f
          <> ".\"grant\" g SET revoked_at=$2::timestamptz FROM "
          <> f
          <> ".grant_refresh_used u\n"
          <> "WHERE u.refresh_hash=$1 AND g.id=u.grant_id AND g.revoked_at IS NULL\n"
          <> "RETURNING g.id;\n",
      ),
      #(
        "framework/grant_revoke",
        "-- GENERATED from framework.grant_revoke — do not edit\n"
          <> "UPDATE "
          <> f
          <> ".\"grant\" SET revoked_at=$2::timestamptz\n"
          <> "WHERE (id::text=$1 OR access_hash=$1 OR refresh_hash=$1) AND revoked_at IS NULL\n"
          <> "RETURNING id;\n",
      ),
      #(
        "framework/grant_revoke_client",
        "-- GENERATED from framework.grant_revoke_client — do not edit\n"
          <> "UPDATE "
          <> f
          <> ".\"grant\"\n"
          <> "SET revoked_at = $2::timestamptz\n"
          <> "WHERE (access_hash = $1 OR refresh_hash = $1)\n"
          <> "  AND client = $3\n"
          <> "  AND revoked_at IS NULL\n"
          <> "RETURNING id;\n",
      ),
    ]
  }
}

// ── DDL ─────────────────────────────────────────────────────────────────

fn generated(name: String, body: String) -> String {
  "-- GENERATED from yumemi framework."
  <> name
  <> " [sha256:"
  <> digest.short(body)
  <> "] — do not edit\n"
  <> body
}

pub fn grant_ddl() -> String {
  let f = schema.framework
  generated(
    "grant",
    "-- Apply this to the app's database before you deploy this version; yumemi does not run it.
-- One row per OAuth grant of the MCP endpoint (0.15.0).
-- Tokens are kept as HMAC images (`SECRET_HMAC`), never in plain text. The subject (party, subject) is the one chosen on the consent screen and does not change.
-- Only rows with revoked_at NULL, within their expiries (access and grant), and credential_version at or above credential_floor are in effect.
CREATE SCHEMA IF NOT EXISTS "
      <> f
      <> ";

CREATE TABLE IF NOT EXISTS "
      <> f
      <> ".\"grant\" (
  id uuid NOT NULL,
  party text NOT NULL,
  entry text NOT NULL,
  subject_kind text NOT NULL,
  subject_id text NOT NULL,
  client text NOT NULL,
  credential_version integer NOT NULL CHECK (credential_version >= 0),
  access_hash text NOT NULL,
  access_expires_at timestamptz NOT NULL,
  refresh_hash text NOT NULL,
  expires_at timestamptz NOT NULL,
  created_at timestamptz NOT NULL,
  used_at timestamptz,
  revoked_at timestamptz,
  CONSTRAINT grant_pkey PRIMARY KEY (id),
  CONSTRAINT grant_access_hash_key UNIQUE (access_hash),
  CONSTRAINT grant_refresh_hash_key UNIQUE (refresh_hash)
);
-- Listing and revoking per party
CREATE INDEX IF NOT EXISTS grant_party ON "
      <> f
      <> ".\"grant\" (party);

-- Images of rotated (used) refresh tokens. If one is presented again, the grant is revoked (OAuth 2.1 reuse detection). Deleted with the grant.
CREATE TABLE IF NOT EXISTS "
      <> f
      <> ".grant_refresh_used (
  refresh_hash text NOT NULL,
  grant_id uuid NOT NULL,
  used_at timestamptz NOT NULL,
  CONSTRAINT grant_refresh_used_pkey PRIMARY KEY (refresh_hash),
  CONSTRAINT grant_refresh_used_grant_fkey FOREIGN KEY (grant_id) REFERENCES "
      <> f
      <> ".\"grant\" (id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS grant_refresh_used_grant ON "
      <> f
      <> ".grant_refresh_used (grant_id);
",
  )
}

pub fn audit_ddl() -> String {
  let f = schema.framework
  generated(
    "audit_entry",
    "-- Apply this to the app's database before you deploy this version; yumemi does not run it.
-- Entry, medium and client columns on audit rows (0.15.0).
-- medium is session, api_key or mcp; client is the MCP client id (NULL otherwise). Rows of queue consumers have NULL in all 3 columns.
-- Apply before you deploy the 0.15.0 Worker (the generated `framework/audit_entry` writes these columns).
ALTER TABLE "
      <> f
      <> ".audit ADD COLUMN IF NOT EXISTS entry text;
ALTER TABLE "
      <> f
      <> ".audit ADD COLUMN IF NOT EXISTS medium text;
ALTER TABLE "
      <> f
      <> ".audit ADD COLUMN IF NOT EXISTS client text;
",
  )
}

// ── Tool definitions ─────────────────────────────────────────────────────────

type J {
  JObj(List(#(String, J)))
  JArr(List(J))
  JStr(String)
  JInt(Int)
  JBool(Bool)
}

fn encode(value: J) -> String {
  case value {
    JObj(fields) ->
      "{"
      <> list.map(fields, fn(field) {
        encode(JStr(field.0)) <> ":" <> encode(field.1)
      })
      |> string.join(",")
      <> "}"
    JArr(items) -> "[" <> list.map(items, encode) |> string.join(",") <> "]"
    JStr(text) -> "\"" <> escape(text) <> "\""
    JInt(number) -> int.to_string(number)
    JBool(True) -> "true"
    JBool(False) -> "false"
  }
}

fn escape(text: String) -> String {
  text
  |> string.to_utf_codepoints
  |> list.map(fn(point) {
    case string.utf_codepoint_to_int(point) {
      0x22 -> "\\\""
      0x5C -> "\\\\"
      0x0A -> "\\n"
      0x0D -> "\\r"
      0x09 -> "\\t"
      0x2028 -> "\\u2028"
      0x2029 -> "\\u2029"
      code if code < 0x20 ->
        "\\u" <> string.pad_start(int.to_base16(code), 4, "0")
      _ -> string.from_utf_codepoints([point])
    }
  })
  |> string.concat
}

type Tool {
  Tool(service: String, entries: List(String), definition: J)
}

/// One tool per Service routed on an MCP entry (`entry.routes`), using that route's HTTP method.
fn tool_rows(app: App, units: List(Unit)) -> List(Tool) {
  let mcp_entries =
    app.entries |> list.filter(model.entry_mcp) |> list.map(fn(e) { e.name })
  let routes =
    entry_emit.routes(app)
    |> list.filter(fn(route) { list.contains(mcp_entries, route.face) })
  routes
  |> list.map(fn(route) { route.service })
  |> list.unique
  |> list.sort(string.compare)
  |> list.filter_map(fn(name) {
    case list.find(app.services, fn(service) { service.module == name }) {
      Error(_) -> Error(Nil)
      Ok(service) -> {
        let mine = list.filter(routes, fn(route) { route.service == name })
        let method = case mine {
          [first, ..] -> first.method
          [] -> "POST"
        }
        Ok(Tool(
          service: name,
          entries: mine |> list.map(fn(route) { route.face }) |> list.unique,
          definition: definition(app, units, service, method),
        ))
      }
    }
  })
}

fn definition(
  app: App,
  units: List(Unit),
  service: Service,
  method: String,
) -> J {
  let unit =
    list.find(units, fn(unit) { unit.path == "service/" <> service.module })
  let text = case unit {
    Ok(unit) -> unit.text
    Error(_) -> ""
  }
  let write = method != "GET"
  let fields =
    list.flatten([
      [#("name", JStr(service.module))],
      case description(text) {
        "" -> []
        line -> [#("description", JStr(line))]
      },
      [#("inputSchema", input_schema(app, units, service, write))],
      case unit {
        Ok(unit) ->
          case output_schema(unit) {
            Some(schema) -> [#("outputSchema", schema)]
            None -> []
          }
        Error(_) -> []
      },
      [#("annotations", annotations(service, method, text))],
    ])
  JObj(fields)
}

/// Extracts the first paragraph of `////` module doc comments (stops at an empty `////` or non-`////`
/// line), joins lines with single spaces, and truncates at 1,000 characters.
pub fn description(text: String) -> String {
  text
  |> string.split("\n")
  |> list.drop_while(fn(line) { !string.starts_with(line, "////") })
  |> list.take_while(fn(line) {
    string.starts_with(line, "////")
    && string.trim(string.drop_start(line, 4)) != ""
  })
  |> list.map(fn(line) { string.trim(string.drop_start(line, 4)) })
  |> string.join(" ")
  |> string.slice(0, description_limit)
}

/// Derives MCP annotations from the HTTP method; sets `openWorldHint` only when Logic calls a Connector.
fn annotations(service: Service, method: String, text: String) -> J {
  let verb = case list.last(string.split(service.module, "_")) {
    Ok(word) -> word
    Error(_) -> ""
  }
  let #(read_only, destructive, idempotent) = case method, verb {
    "GET", _ -> #(True, False, True)
    "POST", "create" -> #(False, False, False)
    "PUT", _ -> #(False, True, True)
    "DELETE", _ -> #(False, True, True)
    _, _ -> #(False, True, False)
  }
  let open =
    string.contains(text, "step.call(")
    || string.contains(text, "step.call_write(")
  JObj([
    #("readOnlyHint", JBool(read_only)),
    #("destructiveHint", JBool(destructive)),
    #("idempotentHint", JBool(idempotent)),
    #("openWorldHint", JBool(open)),
  ])
}

fn input_schema(
  app: App,
  units: List(Unit),
  service: Service,
  write: Bool,
) -> J {
  let properties =
    list.map(service.args, fn(arg) {
      #(arg.name, shape_schema(app, units, service, arg.type_))
    })
  let required =
    service.args
    |> list.filter(fn(arg) { !optional(arg.type_) })
    |> list.map(fn(arg) { JStr(arg.name) })
  let properties = case write {
    True ->
      list.append(properties, [
        #(
          "_idempotency_key",
          JObj([
            #("type", JStr("string")),
            #(
              "description",
              JStr(
                "Optional. The same key with the same arguments runs the write once (1-255 printable ASCII).",
              ),
            ),
          ]),
        ),
      ])
    False -> properties
  }
  JObj([
    #("type", JStr("object")),
    #("properties", JObj(properties)),
    #("required", JArr(required)),
  ])
}

fn optional(shape: model.TypeShape) -> Bool {
  case shape {
    model.NamedShape(module: Some("gleam/option"), name: "Option", ..)
    | model.NamedShape(module: None, name: "Option", ..) -> True
    _ -> False
  }
}

fn typed(name: String) -> J {
  JObj([#("type", JStr(name))])
}

fn formatted(format: String) -> J {
  JObj([#("type", JStr("string")), #("format", JStr(format))])
}

/// Converts HTTP decode vocabulary (`args` in `http_runtime.mjs`) to JSON Schema; unsupported types emit `{}`.
fn shape_schema(
  app: App,
  units: List(Unit),
  service: Service,
  shape: model.TypeShape,
) -> J {
  case shape {
    model.NamedShape(
      module: Some("gleam/option"),
      name: "Option",
      parameters: [inner],
    )
    | model.NamedShape(module: None, name: "Option", parameters: [inner]) ->
      shape_schema(app, units, service, inner)
    model.NamedShape(module: None, name: "List", parameters: [inner]) ->
      JObj([
        #("type", JStr("array")),
        #("items", shape_schema(app, units, service, inner)),
      ])
    model.NamedShape(module: None, name: "Int", ..) -> typed("integer")
    model.NamedShape(module: None, name: "Float", ..) -> typed("number")
    model.NamedShape(module: None, name: "Bool", ..) -> typed("boolean")
    model.NamedShape(module: None, name: "String", ..) -> typed("string")
    model.NamedShape(module: Some("yumemi/time"), name: "Date", ..) ->
      formatted("date")
    model.NamedShape(module: Some("yumemi/time"), name: "Datetime", ..) ->
      formatted("date-time")
    model.NamedShape(module: Some("yumemi/time"), name: "Time", ..) ->
      typed("string")
    model.NamedShape(module: Some("yumemi/blob"), name: "Blob", ..) ->
      JObj([
        #("type", JStr("string")),
        #("description", JStr("a blob key from upload_file")),
      ])
    model.NamedShape(module: Some("yumemi/page"), name: "Cursor", ..) ->
      typed("string")
    model.NamedShape(module: Some("yumemi/page"), name: "PageSize", ..) ->
      JObj([#("type", JStr("integer")), #("minimum", JInt(1))])
    model.NamedShape(module: Some("yumemi/er"), name: "Key", ..) ->
      typed("string")
    model.NamedShape(module: Some("yumemi/front/color"), name: "Color", ..) ->
      typed("string")
    model.NamedShape(module: Some(path), name: name, ..) ->
      case string.starts_with(path, "gen/types/") {
        True -> value_schema(app, string.drop_start(path, 10))
        False -> enum_schema(units, path, name)
      }
    model.NamedShape(module: None, name: name, ..) ->
      enum_schema(units, "service/" <> service.module, name)
    model.TupleShape(_) -> JObj([])
  }
}

fn value_schema(app: App, scalar: String) -> J {
  case list.find(app.value_types, fn(value) { value.name == scalar }) {
    Ok(model.ValueType(range: Some(#(min, max)), ..)) ->
      JObj([
        #("type", JStr("integer")),
        #("minimum", JInt(min)),
        #("maximum", JInt(max)),
      ])
    Ok(model.ValueType(backing: model.IntValue, ..)) -> typed("integer")
    Ok(model.ValueType(spec: "Uuid", ..)) -> formatted("uuid")
    Ok(model.ValueType(spec: "Url", ..)) -> formatted("uri")
    _ -> typed("string")
  }
}

/// Payloadless sum types map to a snake_case `enum`; all other types are unconstrained.
fn enum_schema(units: List(Unit), path: String, name: String) -> J {
  case list.find(units, fn(unit) { unit.path == path }) {
    Error(_) -> JObj([])
    Ok(unit) ->
      case g.find_custom_type(unit.module, name) {
        None -> JObj([])
        Some(custom) ->
          case
            list.all(custom.variants, fn(variant: glance.Variant) {
              variant.fields == []
            })
          {
            False -> JObj([])
            True ->
              JObj([
                #("type", JStr("string")),
                #(
                  "enum",
                  JArr(
                    list.map(custom.variants, fn(variant: glance.Variant) {
                      JStr(naming.snake(variant.name))
                    }),
                  ),
                ),
              ])
          }
      }
  }
}

/// Emits an object schema when `Out` is a single-constructor record with labeled fields (constraining primitive, List, and Option types).
fn output_schema(unit: Unit) -> Option(J) {
  case g.find_custom_type(unit.module, "Out") {
    Some(custom) ->
      case custom.variants {
        [glance.Variant(fields: fields, ..)] if fields != [] -> {
          let labelled =
            list.filter_map(fields, fn(field) {
              case field {
                glance.LabelledVariantField(item: item, label: label) ->
                  Ok(#(label, item))
                glance.UnlabelledVariantField(..) -> Error(Nil)
              }
            })
          case list.length(labelled) == list.length(fields) {
            False -> None
            True ->
              Some(
                JObj([
                  #("type", JStr("object")),
                  #(
                    "properties",
                    JObj(
                      list.map(labelled, fn(pair) {
                        #(pair.0, out_type(pair.1))
                      }),
                    ),
                  ),
                  #(
                    "required",
                    JArr(
                      labelled
                      |> list.filter(fn(pair) { !out_optional(pair.1) })
                      |> list.map(fn(pair) { JStr(pair.0) }),
                    ),
                  ),
                ]),
              )
          }
        }
        _ -> None
      }
    None -> None
  }
}

fn out_optional(item: glance.Type) -> Bool {
  case item {
    glance.NamedType(name: "Option", ..) -> True
    _ -> False
  }
}

fn out_type(item: glance.Type) -> J {
  case item {
    glance.NamedType(name: "Int", module: None, ..) -> typed("integer")
    glance.NamedType(name: "Float", module: None, ..) -> typed("number")
    glance.NamedType(name: "Bool", module: None, ..) -> typed("boolean")
    glance.NamedType(name: "String", module: None, ..) -> typed("string")
    glance.NamedType(name: "List", module: None, parameters: [inner], ..) ->
      JObj([#("type", JStr("array")), #("items", out_type(inner))])
    glance.NamedType(name: "Option", parameters: [inner], ..) -> out_type(inner)
    _ -> JObj([])
  }
}

// ── Generated output ─────────────────────────────────────────────────────────

fn tools_json(app: App, tools: List(Tool)) -> String {
  let body =
    app.entries
    |> list.filter(model.entry_mcp)
    |> list.map(fn(entry) {
      #(
        entry.name,
        JArr(
          tools
          |> list.filter(fn(tool) { list.contains(tool.entries, entry.name) })
          |> list.map(fn(tool) { tool.definition }),
        ),
      )
    })
  encode(JObj(body)) <> "\n"
}

fn tools_module(app: App, tools: List(Tool)) -> String {
  let entries =
    app.entries
    |> list.filter(model.entry_mcp)
    |> list.map(fn(entry) {
      #(entry.name, case entry.subject {
        model.AnyEntrySubject -> "null"
        model.NamedEntrySubjects(names) ->
          encode(JArr(list.map(names, fn(name) { JStr(naming.snake(name)) })))
      })
    })
  let body =
    "// Service -> the MCP tool definition (name, description, inputSchema, outputSchema, annotations). The set is routesFor of the runtime.\n"
    <> "export const tools={\n"
    <> list.map(tools, fn(tool) {
      " " <> tool.service <> ":" <> encode(tool.definition) <> ",\n"
    })
    |> string.concat
    <> "};\n"
    <> "// MCP entry -> the kinds a grant's subject can be (null for AnySubject). Checked by grant_issue of AppSystem.\n"
    <> "export const entries={"
    <> list.map(entries, fn(pair) { pair.0 <> ":" <> pair.1 })
    |> string.join(",")
    <> "};\n"
  "//// GENERATED from entry.entries / service declarations (MCP tools) [sha256:"
  <> digest.short(body)
  <> "] — do not edit\n"
  <> body
}
