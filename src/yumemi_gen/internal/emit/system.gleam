//// Emitter for cross-app read entrypoints (`server.systems`) and callers (`SystemCall`).
//// Returns generated code strings only; placement is handled by the backend shell emitters
//// (`shell.mjs` for Workers, `shell.lambda.mjs` for Lambda, and connector `.gleam` modules)
//// and the runtime connector table. Runtime logic lives in `yumemi/server/system.mjs`.
////
//// | Declaration | Workers | Lambda |
//// |---|---|---|
//// | `systems` entry | `export const <Pascal>=systemEntrypoint(..)` (`WorkerEntrypoint`) + signed `POST <prefix>/_yumemi/system/<name>/<method>` | signed `POST <prefix>/_yumemi/system/<name>/<method>` |
//// | `AppSystem` (when `Lambda` is declared) | existing `export const AppSystem` + signed `POST <prefix>/_yumemi/system/app/<method>` | signed `POST <prefix>/_yumemi/system/app/<method>` |
//// | connector `SystemCall` | service binding `<SYSTEM>` RPC (falls back to signed POST) | signed POST to `<SYSTEM>_URL` |
////
//// Keys are scoped per entry: `AppSystem` HTTP uses `YUMEMI_APP_SYSTEM_KEY`; each entry `<name>`
//// uses `<NAME>_SYSTEM_KEY` (and optional `_PREVIOUS`). Callers sign with `<NAME>_SYSTEM_KEY`.
////
//// Replay protection uses signature v2 (per-request nonce): `systemHttp` receives `database`,
//// `observe`, and `run`, inserting accepted nonces into `framework.system_nonce` (DDL and SQL
//// defaults come from `emit/system_nonce`, emitted only for apps exposing these endpoints).
////
//// Apps declaring none of `systems`, `SystemCall`, or `Lambda` produce unchanged output.
//// (`AppSystem` HTTP is also added to the Workers shell when `Lambda` is declared so either
//// target can be switched independently.)
////
//// Article 69 (exit 4): entry/method names must match `[a-z][a-z0-9_]*`; entry name cannot be `app`;
//// names must be unique; PascalCase class names cannot collide with `AppSystem`, `YumemiLive`,
//// gear Durable Object classes (`gear_objects`), or other entries; methods cannot use reserved
//// `WorkerEntrypoint` names; each entry needs at least one method; each method must point to an
//// existing read-only service whose allow clauses are exclusively `System`, returning at least
//// one unique field from a single-constructor `Out` record. `SystemCall` names follow the same
//// format, cannot target `app`, and cannot use reserved method names. Derived env/binding names
//// (`<NAME>`, `<NAME>_URL`, `<NAME>_SYSTEM_KEY`, `..._PREVIOUS`) must not collide with framework
//// names, other entries/`SystemCall`s, or other app-declared env/binding names.

import glance
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import yumemi_gen/internal/glance_util as g
import yumemi_gen/internal/model.{type App}
import yumemi_gen/internal/naming
import yumemi_gen/internal/source.{type Unit}
import yumemi_gen/internal/stop.{type Note, Note}

const framework = "../../yumemi/yumemi/server/"

/// HTTP name for `AppSystem` (`appSystemName` in `server/system.mjs`).
const app_system = "app"

/// HTTP signing key env name for `AppSystem` (`appKeyName` in `server/system.mjs`).
pub const app_key = "YUMEMI_APP_SYSTEM_KEY"

/// Annotation for per-entry signing key rows in `targets.json`.
pub const key_note =
  "a different value per entry; the caller and the callee share only that entry's value"

/// Annotation for `YUMEMI_APP_SYSTEM_KEY` in `targets.json`: the env name is shared across apps,
/// but values must stay distinct per app so one app cannot mint `app/session` for another.
pub const app_key_note =
  "a different value per app (the IdP keeps a key for each calling app)"

/// Signing key env name for a system entry (`keyNames` in `server/system.mjs`).
pub fn key_name(system: String) -> String {
  case system == app_system {
    True -> app_key
    False -> string.uppercase(system) <> "_SYSTEM_KEY"
  }
}

/// Returns whether the app declares any `server.systems` entries.
pub fn declared(app: App) -> Bool {
  app.server.systems != []
}

/// Unique `(system, method, connector)` tuples for connector `SystemCall` ports.
pub fn calls(app: App) -> List(#(String, String, String)) {
  app.server.connectors
  |> list.flat_map(fn(connector) {
    list.filter_map(connector.ports, fn(port) {
      case port {
        model.SystemPort(system: system, method: method, ..) ->
          Ok(#(system, method, connector.name))
        _ -> Error(Nil)
      }
    })
  })
  |> list.unique
}

/// Connector table lookup key used by `ctx.call`: `system:<system>/<method>`.
pub fn call_key(system: String, method: String) -> String {
  "system:" <> system <> "/" <> method
}

fn called(app: App) -> List(String) {
  calls(app) |> list.map(fn(call) { call.0 }) |> list.unique
}

/// Env rows `(source, name, "vars" | "secret")` read by system entries and `SystemCall` ports.
/// Callees receive per-entry key and previous key; callers receive `<SYSTEM>_URL` and signing key.
pub fn env_rows(app: App) -> List(#(String, String, String)) {
  list.append(
    list.flat_map(app.server.systems, fn(system) {
      let key = key_name(system.name)
      [
        #(
          "systems " <> system.name <> " signing key (32 characters or more)",
          key,
          "secret",
        ),
        #(
          "systems "
            <> system.name
            <> " previous key (optional, accepted only during rotation)",
          key <> "_PREVIOUS",
          "secret",
        ),
      ]
    }),
    list.flat_map(called(app), fn(system) {
      [
        #(
          "connectors SystemCall("
            <> system
            <> ") https URL of the called entry up to its prefix",
          string.uppercase(system) <> "_URL",
          "vars",
        ),
        #(
          "connectors SystemCall("
            <> system
            <> ") signing key (32 characters or more)",
          key_name(system),
          "secret",
        ),
      ]
    }),
  )
}

/// Env names for signing keys (annotated with `key_note`).
pub fn key_names(app: App) -> List(String) {
  env_rows(app)
  |> list.filter(fn(row) { row.2 == "secret" })
  |> list.map(fn(row) { row.1 })
}

// ── Generated code ──────────────────────────────────────────────────────────

/// Entry declaration table: `{<system>:{<method>:{service,fields}}}`.
fn table(app: App) -> String {
  "const systemTable={"
  <> string.join(
    list.map(app.server.systems, fn(system) {
      system.name
      <> ":{"
      <> string.join(
        list.map(system.methods, fn(method) {
          method.name
          <> ":{service:"
          <> quoted(method.service)
          <> ",fields:["
          <> string.join(list.map(method.fields, quoted), ",")
          <> "]}"
        }),
        ",",
      )
      <> "}"
    }),
    ",",
  )
  <> "};\n"
}

/// Shared imports for building system method handlers (`database` and `observe` come from the shell).
fn methods_text() -> String {
  "import * as systemRegistry from './registry.mjs';\n"
  <> "import * as systemCodec from './codec.mjs';\n"
  <> "import { decode as systemDecode, apiEncode as systemEncode, logicFailureStatus as systemFailureStatus } from './http_runtime.mjs';\n"
  <> "import { invoke as systemInvoke, step as systemStep } from './runtime.mjs';\n"
}

fn methods_value() -> String {
  "const systems=systemMethods({table:systemTable,registry:systemRegistry,invoke:systemInvoke,step:systemStep,c:systemCodec,decode:systemDecode,apiEncode:systemEncode,failureStatus:systemFailureStatus,database,observe});\n"
}

/// Constructs the shell's `systemHttp` handler. `with_app` enables HTTP endpoints for `AppSystem` (when `Lambda` is declared).
fn http_value(app: App, mcp: Bool, with_app: Bool) -> String {
  let deps = case mcp {
    True ->
      "database,observe,issueSession,revokeParty,resolveSession,run,grantSubjects,issueGrant,refreshGrant,revokeGrant,mcpEntries"
    False -> "database,observe,issueSession,revokeParty,resolveSession,run"
  }
  let prefixes =
    list.map(app.entries, fn(entry) { entry.prefix })
    |> list.unique
    |> list.map(quoted)
  "const system=systemHttp({prefixes:["
  <> string.join(prefixes, ",")
  <> "],systems:httpSystems({app:"
  <> case with_app {
    True -> "appMethods({" <> deps <> "})"
    False -> "null"
  }
  <> ",methods:"
  <> case declared(app) {
    True -> "systems"
    False -> "null"
  }
  <> ",names:["
  <> string.join(
    list.map(app.server.systems, fn(system) { quoted(system.name) }),
    ",",
  )
  <> "]}),database,observe,run});\n"
}

fn http_import(app: App, with_app: Bool) -> String {
  "import { systemHttp, httpSystems"
  <> case declared(app) {
    True -> ", systemMethods"
    False -> ""
  }
  <> case with_app {
    True -> ", appMethods"
    False -> ""
  }
  <> " } from '"
  <> framework
  <> "system.mjs';\n"
}

/// Snippets injected into the Workers shell (`worker.mjs` import additions, extra imports, setup body, handler field).
/// Empty when neither `systems` nor `with_app` is enabled.
pub fn workers_text(
  app: App,
  mcp: Bool,
  with_app: Bool,
) -> #(String, String, String, String) {
  case declared(app) || with_app {
    False -> #("", "", "", "")
    True -> #(
      case declared(app) {
        True -> ", systemEntrypoint"
        False -> ""
      },
      http_import(app, with_app)
        <> case declared(app) {
        True -> methods_text()
        False -> ""
      },
      case declared(app) {
        True -> table(app) <> methods_value()
        False -> ""
      }
        <> http_value(app, mcp, with_app),
      ",system",
    )
  }
}

/// Workers shell `WorkerEntrypoint` exports (empty when no `systems` are declared).
pub fn workers_exports(app: App) -> String {
  string.concat(
    list.map(app.server.systems, fn(system) {
      "export const "
      <> naming.pascal(system.name)
      <> "=systemEntrypoint(systems,"
      <> quoted(system.name)
      <> ",["
      <> string.join(
        list.map(system.methods, fn(method) { quoted(method.name) }),
        ",",
      )
      <> "]);\n"
    }),
  )
}

/// Lambda shell imports and setup (`AppSystem` is always included; `systems` entries only when declared).
/// `mcp` indicates whether the app has MCP entries.
pub fn lambda_text(app: App, mcp: Bool) -> #(String, String) {
  let imports =
    http_import(app, True)
    <> case mcp {
      True -> "import { entries as mcpEntries } from './mcp_tools.mjs';\n"
      False -> ""
    }
    <> case declared(app) {
      True -> methods_text()
      False -> ""
    }
  let body =
    case declared(app) {
      True -> table(app) <> methods_value()
      False -> ""
    }
    <> http_value(app, mcp, True)
  #(imports, body)
}

/// Runtime connector table entries (`'system:<system>/<method>':systemCall(..)`), name table entries, and import.
/// Empty when no `SystemCall` ports are declared.
pub fn runtime_text(app: App) -> #(String, String, String) {
  case calls(app) {
    [] -> #("", "", "")
    all -> #(
      "import { systemCall } from '" <> framework <> "system.mjs';\n",
      string.concat(
        list.map(all, fn(call) {
          " "
          <> quoted(call_key(call.0, call.1))
          <> ":systemCall("
          <> quoted(call.0)
          <> ","
          <> quoted(call.1)
          <> "),\n"
        }),
      ),
      string.concat(
        list.map(all, fn(call) {
          "," <> quoted(call_key(call.0, call.1)) <> ":" <> quoted(call.2)
        }),
      ),
    )
  }
}

/// Generated connector `.gleam` function body (`call` comes from operations).
pub fn port_text(name: String, system: String, method: String) -> String {
  "pub fn "
  <> name
  <> "(input: a) -> connector.Read(b) {\n  connector.read(fn(ctx) { call(ctx, \""
  <> call_key(system, method)
  <> "\", input) })\n}"
}

fn quoted(text: String) -> String {
  "'" <> text <> "'"
}

// ── Article 69 ──────────────────────────────────────────────────────────────

/// Reserved `WorkerEntrypoint` method names that would collide with runtime overrides or RPC stubs.
const reserved_methods = [
  "fetch", "connect", "constructor", "then", "dup", "queue", "scheduled", "tail",
  "trace", "email", "test", "alarm", "ctx", "env",
]

/// Env and binding names reserved by the framework or Workers runtime.
/// Names prefixed with `YUMEMI_`, `AWS_`, or `LAMBDA_` are also reserved.
const reserved_envs = [
  "DATABASE_URL", "DATABASE_READ_TIMEOUT_MS", "DLEAM_SQL_ENDPOINT",
  "SECRET_HMAC", "COOKIE_DOMAIN", "IDEMPOTENCY_HASH_KEY",
  "IDEMPOTENCY_HASH_KEY_PREVIOUS", "IDEMPOTENCY_RETENTION_HOURS",
  "MCP_AUTHORIZATION_SERVER", "ISOLATE_MARKER", "OUTBOX", "RATELIMITS",
  "API_RATE_LIMIT", "ASSETS",
]

const reserved_heads = ["YUMEMI_", "AWS_", "LAMBDA_"]

/// Env and binding names derived from an entry name (keys) or `SystemCall` name (binding, URL, key).
fn derived(name: String, call: Bool) -> List(String) {
  let key = key_name(name)
  case call {
    True -> [string.uppercase(name), string.uppercase(name) <> "_URL", key]
    False -> [key, key <> "_PREVIOUS"]
  }
}

/// Returns `(env_or_binding, owner)` pairs derived from `systems` and `SystemCall` declarations.
/// Used by article 69 for collision checks and by article 91 (`database.gleam`) against `Postgres(env)`.
pub fn owners(app: App) -> List(#(String, String)) {
  let names = list.map(app.server.systems, fn(system) { system.name })
  list.append(
    list.flat_map(
      list.filter(list.unique(names), fn(name) { name != app_system }),
      fn(name) {
        list.map(derived(name, False), fn(env) { #(env, "systems " <> name) })
      },
    ),
    list.flat_map(
      list.filter(called(app), fn(name) { name != app_system }),
      fn(name) {
        list.map(derived(name, True), fn(env) { #(env, "SystemCall " <> name) })
      },
    ),
  )
}

/// Returns whether `env` matches a reserved framework env/binding name or reserved prefix.
pub fn framework_name(env: String) -> Bool {
  list.contains(reserved_envs, env)
  || list.any(reserved_heads, fn(head) { string.starts_with(env, head) })
}

/// Validates article 69. `declared` holds `(source, name, kind)` rows from other app declarations
/// (`targets.declared_env_rows`, passed as an argument because `targets` imports this module).
pub fn notes(
  app: App,
  units: List(Unit),
  declared: List(#(String, String, String)),
) -> List(Note) {
  let systems = app.server.systems
  let reserved =
    list.append(
      ["AppSystem", "YumemiLive"],
      list.map(app.server.gear_objects, fn(object) { object.class }),
    )
  let names = list.map(systems, fn(system) { system.name })
  let owners = owners(app)
  list.flatten([
    list.flat_map(systems, fn(system) {
      let where = "systems " <> system.name
      let method_names = list.map(system.methods, fn(method) { method.name })
      list.flatten([
        case lower_name(system.name) {
          True -> []
          False -> [where <> ": the name is not [a-z][a-z0-9_]*"]
        },
        case system.name == app_system {
          True -> [
            where
            <> ": the name app is the HTTP name of AppSystem (<prefix>/_yumemi/system/app/…) — rename it",
          ]
          False -> []
        },
        case
          list.contains(reserved, naming.pascal(system.name))
          || list.any(systems, fn(other) {
            other.name != system.name
            && naming.pascal(other.name) == naming.pascal(system.name)
          })
        {
          True -> [
            where
            <> ": the class name "
            <> naming.pascal(system.name)
            <> " overlaps another export of the shell — rename it",
          ]
          False -> []
        },
        case system.methods {
          [] -> [where <> " has no methods"]
          _ -> []
        },
        list.map(repeated(method_names), fn(name) {
          where <> ": method " <> name <> " appears more than once"
        }),
        list.filter(method_names, fn(name) {
          list.contains(reserved_methods, name)
        })
          |> list.unique
          |> list.map(fn(name) {
            where
            <> ": method name "
            <> name
            <> " is a reserved name of WorkerEntrypoint — rename it"
          }),
        list.flat_map(system.methods, fn(method) {
          method_notes(app, units, where <> " method " <> method.name, method)
        }),
      ])
    }),
    list.map(repeated(names), fn(name) {
      "systems entry " <> name <> " appears more than once"
    }),
    list.flat_map(calls(app), fn(call) {
      let where =
        "connectors "
        <> call.2
        <> " SystemCall("
        <> call.0
        <> ", "
        <> call.1
        <> ")"
      list.flatten([
        case lower_name(call.0) && lower_name(call.1) {
          True -> []
          False -> [where <> ": system or method is not [a-z][a-z0-9_]*"]
        },
        case call.0 == app_system {
          True -> [
            where
            <> ": system app is AppSystem (the session issuing endpoint of another app) — only read entries can be called",
          ]
          False -> []
        },
        // The callee cannot declare a method with a reserved name.
        case list.contains(reserved_methods, call.1) {
          True -> [
            where
            <> ": method "
            <> call.1
            <> " is a reserved name of WorkerEntrypoint (the callee cannot declare it) — rename it",
          ]
          False -> []
        },
      ])
    }),
    list.filter_map(owners, fn(owner) {
      case framework_name(owner.0) {
        True ->
          Ok(
            owner.1
            <> ": the name makes "
            <> owner.0
            <> ", which overlaps a framework env or binding name — rename it",
          )
        False -> Error(Nil)
      }
    })
      |> list.unique,
    // Check collisions with other app declarations (e.g. an R2 binding `FILES` vs `SystemCall(files, ...)`).
    list.flat_map(owners, fn(owner) {
      list.filter_map(declared, fn(row) {
        case row.1 == owner.0 {
          True ->
            Ok(
              owner.1
              <> ": the name makes "
              <> owner.0
              <> ", which overlaps the env or binding name of "
              <> row.0
              <> " — rename one of them",
            )
          False -> Error(Nil)
        }
      })
    })
      |> list.unique,
    list.map(owners, fn(owner) { owner.0 })
      |> repeated
      |> list.map(fn(env) {
        "env or binding name "
        <> env
        <> " is made by both "
        <> string.join(
          list.filter(owners, fn(owner) { owner.0 == env })
            |> list.map(fn(owner) { owner.1 })
            |> list.unique,
          " and ",
        )
        <> " — rename one of them"
      }),
  ])
  |> list.map(fn(text) {
    let text = case string.split_once(text, " — ") {
      Ok(#(why, fix)) -> why <> " (article 69) — " <> fix
      Error(_) -> text <> " (article 69)"
    }
    Note(class: stop.Conflict, text: "server.gleam: " <> text)
  })
}

fn method_notes(
  app: App,
  units: List(Unit),
  where: String,
  method: model.SystemMethod,
) -> List(String) {
  let name = case lower_name(method.name) {
    True -> []
    False -> [where <> ": the name is not [a-z][a-z0-9_]*"]
  }
  let fields = case method.fields {
    [] -> [where <> " returns no fields"]
    _ ->
      list.map(repeated(method.fields), fn(field) {
        where <> ": returned field " <> field <> " appears more than once"
      })
  }
  let service = case
    list.find(app.services, fn(service) { service.module == method.service })
  {
    Error(_) -> [where <> ": Service " <> method.service <> " does not exist"]
    Ok(service) ->
      list.flatten([
        case service.effect {
          model.ReadEffect -> []
          model.WriteEffect -> [
            where <> ": Service " <> method.service <> " is not a read Service",
          ]
        },
        // The subject is the entry itself; runtime calls it with `SystemActor`, so only `System` allow clauses are permitted.
        case service.subjects == [model.SubjectSystem] {
          True -> []
          False -> [
            where
            <> ": the allow of Service "
            <> method.service
            <> " is not only System clauses (the subject is the entry itself) — move a read the entry exposes into a Service allowed to System only",
          ]
        },
        case out_fields(units, method.service) {
          None -> [
            where
            <> ": the Out of Service "
            <> method.service
            <> " is not a one-constructor record with fields (the returned fields cannot be looked up)",
          ]
          Some(labels) ->
            list.filter(method.fields, fn(field) {
              !list.contains(labels, field)
            })
            |> list.map(fn(field) {
              where
              <> ": returned field "
              <> field
              <> " is not in the Out of Service "
              <> method.service
            })
        },
      ])
  }
  list.flatten([name, fields, service])
}

/// Returns field labels if the service's `Out` type is a single-constructor record with labelled fields.
fn out_fields(
  units: List(Unit),
  service: String,
) -> option.Option(List(String)) {
  case list.find(units, fn(unit) { unit.path == "service/" <> service }) {
    Error(_) -> None
    Ok(unit) ->
      case g.find_custom_type(unit.module, "Out") {
        Some(glance.CustomType(
          variants: [glance.Variant(fields: fields, ..)],
          ..,
        ))
          if fields != []
        -> {
          let labels =
            list.filter_map(fields, fn(field) {
              option.to_result(g.variant_field_label(field), Nil)
            })
          case list.length(labels) == list.length(fields) {
            True -> Some(labels)
            False -> None
          }
        }
        _ -> None
      }
  }
}

fn repeated(items: List(String)) -> List(String) {
  items
  |> list.filter(fn(item) {
    list.length(list.filter(items, fn(other) { other == item })) > 1
  })
  |> list.unique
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
