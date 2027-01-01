//// Emits `src/gen/http_runtime.mjs` — the HTTP entry dispatch tables. Checks 1–10 are implemented
//// in `yumemi/server/http.mjs` (`http(spec)`); this module outputs only the tables derived from declarations.
////
//// - `hosts`: entry name (`src/entry.gleam`) -> env var `<NAME>_HOST`
//// - `args`: decode vocabulary derived from Service `Args` field types (value types, ints, dates,
////   blobs, cursors, colors, enums, `Option`, `List`). Fields that cannot be derived use app hooks
////   `arg_<service>_<key>` / `arg_<key>` (declared hooks take precedence).
//// - `phaseGates`: Services without a root whose allow clauses are all `As<Entity>` restricting phases.
//// - `accepted`: field name for `Accepted` responses (the root Entity name).
//// - `ports`: attached ports not handled by framework roles (`Declare`, `ReadSession`,
////   `SwitchSubject`), backed by app hooks `attached_<name>`.
//// - `roles` / `browserCookie`: verbatim declarations of `attached_roles` and `browser` so the
////   framework stays agnostic to app port, cookie, and declaration kind names. Kind-scoped roles
////   encode as `declare:<kind>` / `needs_declared:<kind>`.
//// - `pageviews`: frontend pageview intake config, entry name -> `{only, fields, sink}`. For
////   `ToService` sinks, `browser` records whether the Service carries the browser marker to root
////   (`Carried(.., "browser", ..)`); if not, no browser cookie is set.
//// - `emptyIsNone` / `idempotencyOff` / `origins`: `intake` declarations (omitted when undeclared).
//// - `failures`: `failures` declarations (code -> status, Service -> code -> status, constraint -> code; omitted when undeclared).
//// - `challenge`: `challenge` declaration (field name, secret name, provider-selector env; omitted when undeclared).
//// - `quotas`: `quotas` declarations (name, target Services, party/browser caps, timezone; omitted when undeclared).
//// - `hooks`: app hook slots (`args_before`, `api_encode`, `failure_status`, `failure`, `respond`,
////   `route_skip`, `origin`, `early`, `judge`, `raw_body`, `attached_args`, `external_id`, `db_error`, `write_gate`).

import glance
import gleam/bit_array
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import yumemi_gen/internal/emit/blobs
import yumemi_gen/internal/emit/root
import yumemi_gen/internal/gear
import yumemi_gen/internal/glance_util as g
import yumemi_gen/internal/model.{type App, type Service}
import yumemi_gen/internal/naming
import yumemi_gen/internal/reader
import yumemi_gen/internal/source.{type Unit}
import yumemi_gen/internal/stop

const framework = "../../yumemi/yumemi/server/"

/// Roles implemented by framework JS that do not require an app hook `attached_<name>`.
const framework_roles = ["declare", "read_session", "switch_subject"]

const business_hooks = [
  "args_before", "api_encode", "failure_status", "failure", "respond",
  "route_skip", "origin", "origin_always", "early", "judge", "raw_body",
  "attached_args", "external_id", "db_error", "write_gate", "api_key_pattern",
]

pub fn text(
  app: App,
  units: List(Unit),
  header: String,
) -> #(String, List(stop.Note)) {
  let hook_names = list.map(app.server.hooks, fn(hook) { hook.name })
  let mcp_enabled = list.any(app.entries, model.entry_mcp)
  let rows =
    app.services
    |> list.map(fn(service) {
      #(
        service,
        list.map(service.args, fn(arg) {
          #(arg, arg_type(app, units, hook_names, service, arg))
        }),
      )
    })
  let missing =
    list.flat_map(rows, fn(row) {
      list.filter_map(row.1, fn(pair) {
        case pair.1 {
          Error(detail) ->
            Ok(
              "http: "
              <> row.0.module
              <> "."
              <> { pair.0 }.name
              <> ": cannot derive a decoder from its type ("
              <> detail
              <> ") — declare hook arg_"
              <> row.0.module
              <> "_"
              <> { pair.0 }.name
              <> " or arg_"
              <> { pair.0 }.name,
            )
          Ok(_) -> Error(Nil)
        }
      })
    })
  let empty_none =
    list.filter_map(app.server.intake, fn(row) {
      case row {
        model.EmptyIsNone(service: name) -> Ok(name)
        _ -> Error(Nil)
      }
    })
    |> list.unique
  let empty_missing =
    list.filter(empty_none, fn(name) {
      !list.any(app.services, fn(service) { service.module == name })
    })
    |> list.map(fn(name) {
      "http: intake EmptyIsNone(service: \"" <> name <> "\"): no such Service"
    })
  // Services opting out of idempotency recording (`intake` `Idempotent(enabled: False)`). `enabled: True` matches the default and is omitted.
  let idempotent =
    list.filter_map(app.server.intake, fn(row) {
      case row {
        model.Idempotent(service: name, enabled: enabled) ->
          Ok(#(name, enabled))
        _ -> Error(Nil)
      }
    })
  let idempotency_off =
    idempotent
    |> list.filter(fn(row) { !row.1 })
    |> list.map(fn(row) { row.0 })
    |> list.unique
  let idempotent_notes =
    idempotent
    |> list.map(fn(row) { row.0 })
    |> list.unique
    |> list.filter_map(fn(name) {
      let declared = "http: intake Idempotent(service: \"" <> name <> "\")"
      case list.find(app.services, fn(service) { service.module == name }) {
        Error(_) -> Ok(declared <> ": no such Service")
        Ok(service) ->
          case
            service.effect,
            list.contains(idempotent, #(name, True))
            && list.contains(idempotent, #(name, False))
          {
            _, True ->
              Ok(
                declared
                <> " appears with both enabled: True and enabled: False",
              )
            model.ReadEffect, _ ->
              Ok(
                declared
                <> ": the Service is a read (idempotency records are for write Services only)",
              )
            _, _ -> Error(Nil)
          }
      }
    })
  // Per-entry allowed origins (`intake` `Origins`): entry name -> env var name
  let origins =
    list.filter_map(app.server.intake, fn(row) {
      case row {
        model.Origins(entry: entry, env: env) -> Ok(#(entry, env))
        _ -> Error(Nil)
      }
    })
  let origin_notes =
    origins
    |> list.map(fn(row) { row.0 })
    |> list.unique
    |> list.filter_map(fn(name) {
      let declared = "http: intake Origins(entry: \"" <> name <> "\")"
      case list.find(app.entries, fn(entry) { entry.name == name }) {
        Error(_) -> Ok(declared <> ": no such entry")
        Ok(entry) ->
          case
            entry.credential,
            list.length(list.filter(origins, fn(row) { row.0 == name }))
          {
            _, count if count > 1 -> Ok(declared <> " appears more than once")
            model.ApiKeyCredential, _ ->
              Ok(
                declared
                <> ": the entry uses an API key and does not look at Origin",
              )
            _, _ -> Error(Nil)
          }
      }
    })
  // Diagnostics for `failures` declarations (Article 65) and routed pageview Services (Article 66)
  let failure_notes = failure_notes(app)
  let counted_route_notes = counted_route_notes(app)
  let attached_names =
    list.map(app.attached, fn(route) { naming.snake(route.name) })
  let framework_attached =
    app.server.attached_roles
    |> list.filter(fn(row) { list.contains(framework_roles, row.role) })
    |> list.map(fn(row) { row.attached })
  let port_missing =
    attached_names
    |> list.filter(fn(name) {
      !list.contains(framework_attached, name)
      && !list.contains(hook_names, "attached_" <> name)
    })
    |> list.map(fn(name) {
      "http: hooks has no hook attached_" <> name <> " for attached " <> name
    })
  let notes =
    list.map(
      list.flatten([
        missing,
        port_missing,
        empty_missing,
        idempotent_notes,
        origin_notes,
        failure_notes,
        counted_route_notes,
      ]),
      fn(text) { stop.Note(class: stop.Conflict, text: text) },
    )
  let enum_modules =
    rows
    |> list.flat_map(fn(row) {
      list.filter_map(row.1, fn(pair) {
        case pair.1 {
          Ok(#(_, modules)) -> Ok(modules)
          Error(_) -> Error(Nil)
        }
      })
    })
    |> list.flatten
    |> list.unique
    |> list.sort(string.compare)
  let used_hooks =
    hook_names
    |> list.filter(fn(name) {
      list.contains(business_hooks, name)
      || string.starts_with(name, "arg_")
      || string.starts_with(name, "attached_")
      || string.starts_with(name, "service_")
    })
  let hook_imports =
    app.server.hooks
    |> list.filter(fn(hook) { list.contains(used_hooks, hook.name) })
    |> list.map(fn(hook) {
      "import { "
      <> camel(hook.name)
      <> " as h_"
      <> camel(hook.name)
      <> " } from '../"
      <> gear.import_path(hook.module)
      <> ".mjs';\n"
    })
    |> string.concat
  let imports =
    string.concat([
      "import { registry, live } from './registry.mjs';\n",
      "import { attached } from './attached.mjs';\n",
      "import * as c from './codec.mjs';\n",
      "import * as runtime from './runtime.mjs';\n",
      "import { http } from '" <> framework <> "http.mjs';\n",
      case mcp_enabled {
        True -> "import { tools as mcpTools } from './mcp_tools.mjs';\n"
        False -> ""
      },
      list.map(enum_modules, fn(path) {
        "import * as "
        <> module_alias(path)
        <> " from '../"
        <> path
        <> ".mjs';\n"
      })
        |> string.concat,
      hook_imports,
    ])
  let hosts =
    app.entries
    |> list.map(fn(entry) {
      entry.name <> ":" <> quoted(string.uppercase(entry.name) <> "_HOST")
    })
  let args =
    rows
    |> list.map(fn(row) {
      " "
      <> row.0.module
      <> ":["
      <> string.join(
        list.filter_map(row.1, fn(pair) {
          case pair.1 {
            Ok(#(text, _)) ->
              Ok("[" <> quoted({ pair.0 }.name) <> "," <> text <> "]")
            Error(_) ->
              Ok(
                "["
                <> quoted({ pair.0 }.name)
                <> ",['hook',"
                <> quoted("arg_" <> row.0.module <> "_" <> { pair.0 }.name)
                <> "]]",
              )
          }
        }),
        ",",
      )
      <> "],\n"
    })
  let modules =
    list.map(enum_modules, fn(path) {
      quoted(path) <> ":" <> module_alias(path)
    })
  let gates =
    app.services
    |> list.filter_map(fn(service) { phase_gate(app, service) })
  let accepted =
    app.services
    |> list.filter_map(fn(service) {
      case root.root_for(app, service) {
        Some(entity) -> Ok(service.module <> ":" <> quoted(entity.module))
        None -> Error(Nil)
      }
    })
  let ports =
    attached_names
    |> list.filter(fn(name) { !list.contains(framework_attached, name) })
    |> list.filter(fn(name) { list.contains(hook_names, "attached_" <> name) })
    |> list.map(fn(name) { name <> ":h_" <> camel("attached_" <> name) })
  // Services handled via app-provided ports (`service_<name>`) instead of `invoke`, e.g. Durable Object-backed Entities
  let ports =
    list.append(
      ports,
      app.services
        |> list.filter(fn(service) {
          list.contains(hook_names, "service_" <> service.module)
        })
        |> list.map(fn(service) {
          service.module <> ":h_" <> camel("service_" <> service.module)
        }),
    )
  let hooks =
    used_hooks
    |> list.filter(fn(name) {
      !string.starts_with(name, "attached_")
      && !string.starts_with(name, "service_")
      && name != "api_key_pattern"
    })
    |> list.map(fn(name) { name <> ":h_" <> camel(name) })
  let subjects =
    app.entities
    |> list.filter(fn(entity) { entity.subject })
    |> list.map(fn(entity) { quoted(entity.module) })
  let roles =
    app.server.attached_roles
    |> list.map(fn(row) { row.attached })
    |> list.unique
    |> list.map(fn(name) {
      name
      <> ":["
      <> string.join(
        app.server.attached_roles
          |> list.filter(fn(row) { row.attached == name })
          |> list.map(fn(row) {
            case row.kind {
              "" -> quoted(row.role)
              kind -> quoted(row.role <> ":" <> kind)
            }
          }),
        ",",
      )
      <> "]"
    })
  let browser_cookie = case app.server.browser {
    None -> "null"
    Some(declared) ->
      "{cookie:"
      <> quoted(declared.cookie)
      <> ",binding:"
      <> quoted(declared.key_binding)
      <> ",maxAgeDays:"
      <> int.to_string(declared.max_age_days)
      <> ",declarations:["
      <> string.join(
        list.map(declared.declarations, fn(d) {
          "{kind:"
          <> quoted(d.kind)
          <> ",claim:"
          <> quoted(d.claim)
          <> ",maxAgeDays:"
          <> int.to_string(d.max_age_days)
          // Consent name for `ConsentDeclaration` (omitted for plain `Declaration`)
          <> case d.consent {
            Some(consent) -> ",consent:" <> quoted(consent)
            None -> ""
          }
          <> "}"
        }),
        ",",
      )
      <> "]}"
  }
  let pageviews =
    list.map(app.server.counted, fn(counted) { pageview_js(app, counted) })
  let body =
    string.concat([
      "const hosts={",
      string.join(hosts, ","),
      "};\n",
      "const args={\n",
      string.concat(args),
      "};\n",
      "const modules={",
      string.join(modules, ","),
      "};\n",
      "const phaseGates={",
      string.join(gates, ","),
      "};\n",
      "const accepted={",
      string.join(accepted, ","),
      "};\n",
      "const ports={",
      string.join(ports, ","),
      "};\n",
      "const hooks={",
      string.join(hooks, ","),
      "};\n",
      "const subjects=[",
      string.join(subjects, ","),
      "];\n",
      "const roles={",
      string.join(roles, ","),
      "};\n",
      "const browserCookie=",
      browser_cookie,
      ";\n",
      "const pageviews={",
      string.join(pageviews, ","),
      "};\n",
      "const subjectFree=[",
      string.join(list.map(app.server.subject_free, quoted), ","),
      "];\n",
      case empty_none {
        [] -> ""
        names ->
          "const emptyIsNone=["
          <> string.join(list.map(names, quoted), ",")
          <> "];\n"
      },
      case idempotency_off {
        [] -> ""
        names ->
          "const idempotencyOff=["
          <> string.join(list.map(names, quoted), ",")
          <> "];\n"
      },
      case origins {
        [] -> ""
        rows ->
          "const origins={"
          <> string.join(
            list.map(rows, fn(row) { row.0 <> ":" <> quoted(row.1) }),
            ",",
          )
          <> "};\n"
      },
      case app.server.failures {
        [] -> ""
        rows -> "const failures=" <> failures_js(rows) <> ";\n"
      },
      case app.server.challenge {
        None -> ""
        Some(challenge) ->
          "const challenge={field:"
          <> quoted(challenge.field)
          <> ",secret:"
          <> quoted(challenge.secret)
          <> ",provider:"
          <> quoted(challenge.provider)
          <> "};\n"
      },
      case app.server.quotas {
        [] -> ""
        rows -> "const quotas=" <> quotas_js(rows) <> ";\n"
      },
      blobs.spec_js(app, units),
      "const keyPattern=",
      case list.contains(hook_names, "api_key_pattern") {
        True -> "h_apiKeyPattern"
        False -> "'[0-9a-f]{64}'"
      },
      ";\n",
      "export const {sessionCookie,cookies,signBrowser,verifyBrowser,host,route,origin,browser,admit,resolve,subject,decode,judge,execute,apiEncode,logicFailureStatus}=http({registry,live,attached,c,runtime,hosts,args,modules,phaseGates,accepted,ports,hooks,subjects,roles,browserCookie,pageviews,subjectFree,apiKeyPattern:keyPattern",
      // MCP tool definitions (omitted for apps without an MCP entry)
      case mcp_enabled {
        True -> ",mcpTools"
        False -> ""
      },
      // Services treating empty strings as `None` (omitted when `intake` is undeclared)
      case empty_none {
        [] -> ""
        _ -> ",emptyIsNone"
      },
      // Services disabling idempotency and per-entry origins (omitted when undeclared)
      case idempotency_off {
        [] -> ""
        _ -> ",idempotencyOff"
      },
      case origins {
        [] -> ""
        _ -> ",origins"
      },
      // Failure code -> status and constraint -> code mappings (omitted when undeclared)
      case app.server.failures {
        [] -> ""
        _ -> ",failures"
      },
      // Human-verification challenge config (omitted when undeclared)
      case app.server.challenge {
        None -> ""
        Some(_) -> ",challenge"
      },
      // Quota definitions (omitted when undeclared)
      case app.server.quotas {
        [] -> ""
        _ -> ",quotas"
      },
      // Blob storage and authorization config (omitted when undeclared)
      case blobs.declared(app) {
        True -> ",blobs"
        False -> ""
      },
      // Auth config (omitted byte-for-byte when `auth == None`)
      case app.server.auth {
        None -> ""
        Some(auth) ->
          ",sessionDays:"
          <> int.to_string(auth.session_days)
          <> ",cookieDomainEnv:"
          <> case auth.cookie {
            model.CookieDomain(env: env) -> quoted(env)
            model.HostOnly -> "null"
          }
          <> ",authHostEnv:"
          <> quoted(case auth.host {
            model.OwnHost(env: env) -> env
            model.SharedHost(entry: entry) -> string.uppercase(entry) <> "_HOST"
          })
      },
      "});\n",
    ])
  #(header <> imports <> body, notes)
}

/// Renders the `quotas` table in declaration order (`http.mjs`'s `quota` checks entries in order
/// and stops on the first exceeded cap). Validated by Article 71.
fn quotas_js(rows: List(model.Quota)) -> String {
  "["
  <> string.join(
    list.map(rows, fn(row) {
      "{name:"
      <> quoted(row.name)
      <> ",services:["
      <> string.join(list.map(row.services, quoted), ",")
      <> "],party:"
      <> int.to_string(row.party)
      <> ",browser:"
      <> int.to_string(row.browser)
      <> ",zone:"
      <> quoted(row.zone)
      <> "}"
    }),
    ",",
  )
  <> "]"
}

/// Renders the `failures` table in declaration order: `status` (code -> status), `services`
/// (Service -> code -> status, overriding `status`), and `constraints` (DB constraint name -> code).
/// Validated by Article 65.
fn failures_js(rows: List(model.Failure)) -> String {
  let status =
    list.filter_map(rows, fn(row) {
      case row {
        model.StatusFailure(code: code, status: status) ->
          Ok(quoted(code) <> ":" <> int.to_string(status))
        _ -> Error(Nil)
      }
    })
  let pairs =
    list.filter_map(rows, fn(row) {
      case row {
        model.ServiceStatusFailure(service: service, code: code, status: status) ->
          Ok(#(service, quoted(code) <> ":" <> int.to_string(status)))
        _ -> Error(Nil)
      }
    })
  let services =
    pairs
    |> list.map(fn(pair) { pair.0 })
    |> list.unique
    |> list.map(fn(service) {
      quoted(service)
      <> ":{"
      <> string.join(
        list.filter_map(pairs, fn(pair) {
          case pair.0 == service {
            True -> Ok(pair.1)
            False -> Error(Nil)
          }
        }),
        ",",
      )
      <> "}"
    })
  let constraints =
    list.filter_map(rows, fn(row) {
      case row {
        model.ConstraintFailure(name: name, code: code) ->
          Ok(quoted(name) <> ":" <> quoted(code))
        _ -> Error(Nil)
      }
    })
  "{status:{"
  <> string.join(status, ",")
  <> "},services:{"
  <> string.join(services, ",")
  <> "},constraints:{"
  <> string.join(constraints, ",")
  <> "}}"
}

/// Article 65 — Failure code and status declarations (exit 4): status outside 400..599, missing
/// Service on `ServiceStatus`, duplicate `Status`/`ServiceStatus`/`Constraint`, invalid failure code
/// (`[a-z][a-z0-9_]*`), or constraint name that is not a bare SQL identifier or exceeds 63 bytes.
fn failure_notes(app: App) -> List(String) {
  let rows = app.server.failures
  let services = list.map(app.services, fn(service) { service.module })
  let twice = fn(keys: List(a)) {
    list.filter(keys, fn(key) {
      list.length(list.filter(keys, fn(other) { other == key })) > 1
    })
    |> list.unique
  }
  let status_codes =
    list.filter_map(rows, fn(row) {
      case row {
        model.StatusFailure(code: code, ..) -> Ok(code)
        _ -> Error(Nil)
      }
    })
  let service_codes =
    list.filter_map(rows, fn(row) {
      case row {
        model.ServiceStatusFailure(service: service, code: code, ..) ->
          Ok(#(service, code))
        _ -> Error(Nil)
      }
    })
  let constraint_names =
    list.filter_map(rows, fn(row) {
      case row {
        model.ConstraintFailure(name: name, ..) -> Ok(name)
        _ -> Error(Nil)
      }
    })
  let each =
    list.flat_map(rows, fn(row) {
      let #(declared, code, status) = case row {
        model.StatusFailure(code: code, status: status) -> #(
          "Status(code: \"" <> code <> "\")",
          code,
          Some(status),
        )
        model.ServiceStatusFailure(service: service, code: code, status: status) -> #(
          "ServiceStatus(service: \""
            <> service
            <> "\", code: \""
            <> code
            <> "\")",
          code,
          Some(status),
        )
        model.ConstraintFailure(name: name, code: code) -> #(
          "Constraint(name: \"" <> name <> "\")",
          code,
          None,
        )
      }
      let declared = "http: failures " <> declared <> ": "
      list.flatten([
        case status {
          Some(status) if status < 400 || status > 599 -> [
            declared
            <> "status "
            <> int.to_string(status)
            <> " is outside 400–599 (article 65)",
          ]
          _ -> []
        },
        case word(code, "abcdefghijklmnopqrstuvwxyz") {
          True -> []
          False -> [
            declared
            <> "code \""
            <> code
            <> "\" is not [a-z][a-z0-9_]* (article 65) — spell a business failure code that way",
          ]
        },
        case row {
          model.ServiceStatusFailure(service: service, ..) ->
            case list.contains(services, service) {
              True -> []
              False -> [declared <> "no such Service (article 65)"]
            }
          model.ConstraintFailure(name: name, ..) ->
            case
              word(name, "abcdefghijklmnopqrstuvwxyz_"),
              bit_array.byte_size(bit_array.from_string(name)) > 63
            {
              False, _ -> [
                declared
                <> "the constraint name is not a plain SQL identifier (article 65)",
              ]
              // PostgreSQL truncates identifiers at 63 bytes, so `error.constraint` would not match the declaration
              True, True -> [
                declared
                <> "the constraint name is longer than 63 bytes (article 65) — shorten it; PostgreSQL truncates identifiers at 63 bytes",
              ]
              True, False -> []
            }
          model.StatusFailure(..) -> []
        },
      ])
    })
  list.flatten([
    each,
    list.map(twice(status_codes), fn(code) {
      "http: failures Status(code: \""
      <> code
      <> "\") appears more than once (article 65)"
    }),
    list.map(twice(service_codes), fn(pair) {
      "http: failures ServiceStatus(service: \""
      <> pair.0
      <> "\", code: \""
      <> pair.1
      <> "\") appears more than once (article 65)"
    }),
    list.map(twice(constraint_names), fn(name) {
      "http: failures Constraint(name: \""
      <> name
      <> "\") appears more than once (article 65)"
    }),
  ])
}

/// Returns whether `name` starts with a character in `heads` followed by lowercase letters, digits, or `_`.
fn word(name: String, heads: String) -> Bool {
  case string.to_graphemes(name) {
    [] -> False
    [first, ..rest] ->
      string.contains(heads, first)
      && list.all(rest, fn(char) {
        string.contains("abcdefghijklmnopqrstuvwxyz0123456789_", char)
      })
  }
}

/// Article 66 — Pageview sink Services must not have routes (exit 4): a Service targeted by
/// `ToService` must not be referenced by `Route`, `RouteVia`, or `aliases`. Pageview Services are
/// invoked solely via `<prefix>/_yumemi/pageviews` so bot/prefetch/origin checks cannot be bypassed.
/// `Internal` entries produce no route and are allowed.
fn counted_route_notes(app: App) -> List(String) {
  app.server.counted
  |> list.filter_map(fn(counted) {
    case counted.sink {
      model.ServiceSink(service) -> Ok(#(counted.face, service))
      _ -> Error(Nil)
    }
  })
  |> list.flat_map(fn(pair) {
    let #(face, service) = pair
    let tail =
      "names "
      <> service
      <> ", the counting sink Service of the gate's pageview ("
      <> face
      <> ") (article 66) — only the pageview endpoint calls a counting sink Service; give it no route"
    list.append(
      list.filter_map(app.server.routes, fn(route) {
        case route {
          model.OverrideRoute(service: name, method: method, path: path, ..)
            if name == service
          -> Ok("http: routes " <> method <> " " <> path <> " " <> tail)
          _ -> Error(Nil)
        }
      }),
      list.filter_map(app.server.aliases, fn(alias) {
        case alias {
          model.ServiceAlias(name: name, service: target, ..)
            if target == service
          -> Ok("http: aliases " <> name <> " " <> tail)
          _ -> Error(Nil)
        }
      }),
    )
  })
  |> list.unique
}

fn quoted(text: String) -> String {
  "'" <> text <> "'"
}

fn camel(snake: String) -> String {
  case string.split(snake, "_") {
    [] -> snake
    [first, ..rest] -> first <> string.concat(list.map(rest, naming.pascal))
  }
}

fn module_alias(path: String) -> String {
  "m_" <> string.replace(path, "/", "_")
}

/// Services without a root whose allow clauses are all `As<Entity>` with `Only([..])` close the
/// gate on the actor's phase. Emitted only when every `As<X>` matches the allow Entity itself;
/// otherwise phase filtering is left to the read SQL's allow join.
fn phase_gate(app: App, service: Service) -> Result(String, Nil) {
  case root.root_for(app, service) {
    Some(_) -> Error(Nil)
    None -> {
      let clauses = case list.key_find(app.clauses, service.module) {
        Ok(found) -> found
        Error(_) -> []
      }
      let phases =
        list.map(clauses, fn(clause) {
          case clause {
            model.Clause(who: who, at: model.OnlyAt(items), ..) ->
              case root.who_is_allow_entity(app, service, who) {
                True -> Ok(items)
                False -> Error(Nil)
              }
            _ -> Error(Nil)
          }
        })
      case clauses != [] && list.all(phases, fn(item) { item != Error(Nil) }) {
        True -> {
          let names =
            phases
            |> list.flat_map(fn(item) {
              case item {
                Ok(items) -> items
                Error(_) -> []
              }
            })
            |> list.map(fn(name) {
              let last = case string.split(name, ".") |> list.last {
                Ok(found) -> found
                Error(_) -> name
              }
              quoted(naming.snake(last))
            })
            |> list.unique
          Ok(service.module <> ":[" <> string.join(names, ",") <> "]")
        }
        False -> Error(Nil)
      }
    }
  }
}

/// Maps an `Args` field type to its JS decode vocabulary string and any enum modules to import.
fn arg_type(
  app: App,
  units: List(Unit),
  hooks: List(String),
  service: Service,
  arg: model.Arg,
) -> Result(#(String, List(String)), String) {
  let specific = "arg_" <> service.module <> "_" <> arg.name
  let general = "arg_" <> arg.name
  case list.contains(hooks, specific), list.contains(hooks, general) {
    True, _ -> Ok(#("['hook'," <> quoted(specific) <> "]", []))
    _, True -> Ok(#("['hook'," <> quoted(general) <> "]", []))
    _, _ -> shape_type(app, units, "service/" <> service.module, [], arg.type_)
  }
}

/// `home` is the module path for unqualified types (`module: None`); `trail` records `<path>.<name>` to break recursion.
fn shape_type(
  app: App,
  units: List(Unit),
  home: String,
  trail: List(String),
  shape: model.TypeShape,
) -> Result(#(String, List(String)), String) {
  case shape {
    model.NamedShape(
      module: Some("gleam/option"),
      name: "Option",
      parameters: [inner],
    )
    | model.NamedShape(module: None, name: "Option", parameters: [inner]) -> {
      use #(text, modules) <- result_try(shape_type(
        app,
        units,
        home,
        trail,
        inner,
      ))
      Ok(#("['option'," <> text <> "]", modules))
    }
    model.NamedShape(module: None, name: "List", parameters: [inner]) -> {
      use #(text, modules) <- result_try(shape_type(
        app,
        units,
        home,
        trail,
        inner,
      ))
      Ok(#("['list'," <> text <> "]", modules))
    }
    model.NamedShape(module: None, name: "Int", ..) -> Ok(#("['integer']", []))
    model.NamedShape(module: None, name: "Float", ..) -> Ok(#("['float']", []))
    model.NamedShape(module: None, name: "Bool", ..) -> Ok(#("['bool']", []))
    model.NamedShape(module: None, name: "String", ..) -> Ok(#("['text']", []))
    model.NamedShape(module: Some("yumemi/time"), name: "Date", ..) ->
      Ok(#("['date']", []))
    model.NamedShape(module: Some("yumemi/time"), name: "Datetime", ..) ->
      Ok(#("['datetime']", []))
    model.NamedShape(module: Some("yumemi/time"), name: "Time", ..) ->
      Ok(#("['time']", []))
    model.NamedShape(module: Some("yumemi/blob"), name: "Blob", ..) ->
      Ok(#("['blob']", []))
    model.NamedShape(module: Some("yumemi/page"), name: "Cursor", ..) ->
      Ok(#("['cursor']", []))
    model.NamedShape(module: Some("yumemi/page"), name: "PageSize", ..) ->
      Ok(#("['integer']", []))
    model.NamedShape(module: Some("yumemi/er"), name: "Key", ..) ->
      Ok(#("['key']", []))
    model.NamedShape(module: Some("yumemi/front/color"), name: "Color", ..) ->
      Ok(#("['color']", []))
    model.NamedShape(module: Some(path), name: name, ..) ->
      case string.starts_with(path, "gen/types/") {
        True -> value_type(app, string.drop_start(path, 10))
        False ->
          case path, name {
            "ledger_store", "LedgerStoreId" | "ledger", "LedgerStoreId" ->
              Ok(#("['scalar','ledger_store_id']", []))
            _, _ -> custom_type(app, units, trail, path, name)
          }
      }
    model.NamedShape(module: None, name: name, ..) ->
      custom_type(app, units, trail, home, name)
    model.TupleShape(_) -> Error("a tuple")
  }
}

fn result_try(
  result: Result(a, e),
  next: fn(a) -> Result(b, e),
) -> Result(b, e) {
  case result {
    Ok(value) -> next(value)
    Error(error) -> Error(error)
  }
}

fn value_type(
  app: App,
  scalar: String,
) -> Result(#(String, List(String)), String) {
  case list.find(app.value_types, fn(value) { value.name == scalar }) {
    Ok(model.ValueType(backing: model.IntValue, ..)) ->
      Ok(#("['int'," <> quoted(scalar) <> "]", []))
    _ -> Ok(#("['scalar'," <> quoted(scalar) <> "]", []))
  }
}

/// Converts a custom type: payloadless sum types become `enum`, single-constructor all-labeled records
/// become `['record', module, ctor_name, [[field, type_vocab]...]]`. Other sums cannot be derived.
fn custom_type(
  app: App,
  units: List(Unit),
  trail: List(String),
  path: String,
  name: String,
) -> Result(#(String, List(String)), String) {
  // Reuse `reader.record_of` so record detection matches live payload encoding in `emit/front.gleam`
  let record = case reader.record_of(units, path, name) {
    Some(#(unit, glance.CustomType(parameters: [], ..), variant)) ->
      Ok(#(unit, variant))
    Some(_) ->
      Error(Some(path <> "." <> name <> " is a record with type parameters"))
    None -> Error(None)
  }
  case record {
    Error(Some(detail)) -> Error(detail)
    Error(None) -> enum_type(units, path, name)
    Ok(#(unit, variant)) -> {
      let key = path <> "." <> name
      case list.contains(trail, key) {
        True -> Error(key <> " is a record that has itself as a field")
        False -> {
          let fields =
            list.try_map(variant.fields, fn(field) {
              let label = case g.variant_field_label(field) {
                Some(label) -> label
                None -> ""
              }
              let shape =
                reader.shape_in(unit.module, g.variant_field_type(field))
              case shape_type(app, units, path, [key, ..trail], shape) {
                Ok(#(text, modules)) ->
                  Ok(#("[" <> quoted(label) <> "," <> text <> "]", modules))
                Error(detail) -> Error(key <> "." <> label <> ": " <> detail)
              }
            })
          use fields <- result_try(fields)
          Ok(
            #(
              "['record',"
                <> quoted(path)
                <> ","
                <> quoted(variant.name)
                <> ",["
                <> string.join(list.map(fields, fn(field) { field.0 }), ",")
                <> "]]",
              [path, ..list.flat_map(fields, fn(field) { field.1 })],
            ),
          )
        }
      }
    }
  }
}

/// Converts a payloadless sum type to `['enum', module, [snake_name...]]`.
fn enum_type(
  units: List(Unit),
  path: String,
  name: String,
) -> Result(#(String, List(String)), String) {
  case list.find(units, fn(unit) { unit.path == path }) {
    Error(_) -> Error("cannot read the module of " <> path <> "." <> name)
    Ok(unit) ->
      case g.find_custom_type(unit.module, name) {
        None -> Error("no type " <> path <> "." <> name)
        Some(custom) -> {
          let bare =
            list.all(custom.variants, fn(variant: glance.Variant) {
              variant.fields == []
            })
          case bare {
            False ->
              Error(path <> "." <> name <> " has constructors with payloads")
            True -> {
              let values =
                list.map(custom.variants, fn(variant: glance.Variant) {
                  quoted(naming.snake(variant.name))
                })
              Ok(
                #(
                  "['enum',"
                    <> quoted(path)
                    <> ",["
                    <> string.join(values, ",")
                    <> "]]",
                  [path],
                ),
              )
            }
          }
        }
      }
  }
}

/// Renders one frontend's pageview config (`<entry>:{only,fields,sink}`).
fn pageview_js(app: App, counted: model.Counted) -> String {
  let only =
    list.map(counted.only, fn(when) {
      case when {
        model.WhenDeclared(kind) ->
          "{type:'declared',kind:" <> quoted(kind) <> "}"
        model.WhenSignedIn -> "{type:'signed-in'}"
      }
    })
  let fields =
    list.map(counted.fields, fn(field) {
      case field {
        model.NavKindField -> "{type:'kind'}"
        model.ClientAtField -> "{type:'client_at'}"
        model.PathField -> "{type:'path'}"
        model.PreviousField -> "{type:'previous'}"
        model.ReferrerField -> "{type:'referrer'}"
        model.FromQueryField(name: name, max: max, ..) ->
          "{type:'query',name:"
          <> quoted(name)
          <> ",max:"
          <> int.to_string(max)
          <> "}"
      }
    })
  let sink = case counted.sink {
    model.ServiceSink(service) ->
      "{type:'service',service:"
      <> quoted(service)
      <> ",browser:"
      <> case carries_browser(app, service) {
        True -> "true"
        False -> "false"
      }
      <> "}"
    model.StoreSink(
      resolve: resolve,
      rollup_by: rollup_by,
      exclude_when: exclude,
    ) ->
      "{type:'store',resolve:"
      <> case resolve {
        Some(name) -> quoted(name)
        None -> "null"
      }
      <> ",rollupBy:["
      <> string.join(list.map(rollup_by, quoted), ",")
      <> "],excludeWhen:["
      <> string.join(list.map(exclude, quoted), ",")
      <> "]}"
  }
  quoted(counted.face)
  <> ":{only:["
  <> string.join(only, ",")
  <> "],fields:["
  <> string.join(fields, ",")
  <> "],sink:"
  <> sink
  <> "}"
}

/// Returns whether the Service carries the browser marker (`Carried(.., "browser", ..)`) to root.
pub fn carries_browser(app: App, service: String) -> Bool {
  list.any(app.server.roots, fn(shape) {
    case shape {
      model.Carried(service: name, name: "browser", ..) -> name == service
      _ -> False
    }
  })
}

/// Checks whether an `Args` field type can be decoded from pageview event field `field`.
/// Event values are strings (`kind` is `initial`, `reload`, or `spa`). String-decoded types
/// (string, value types, hooks) accept any field; `client_at` also accepts datetimes; `kind`
/// accepts enums covering all three values. `Option` unwraps to its inner type. Returns `Error`
/// when decoding cannot be derived.
pub fn decodes_from_event(
  app: App,
  units: List(Unit),
  service: Service,
  arg: model.Arg,
  field: String,
) -> Result(Bool, Nil) {
  let hook_names = list.map(app.server.hooks, fn(hook) { hook.name })
  case arg_type(app, units, hook_names, service, arg) {
    Error(_) -> Error(Nil)
    Ok(#(text, _)) -> {
      let inner = case string.starts_with(text, "['option',") {
        True -> text |> string.drop_start(10) |> string.drop_end(1)
        False -> text
      }
      Ok(
        inner == "['text']"
        || string.starts_with(inner, "['scalar',")
        || string.starts_with(inner, "['hook',")
        || { field == "client_at" && inner == "['datetime']" }
        || {
          field == "kind"
          && string.starts_with(inner, "['enum',")
          && list.all(["initial", "reload", "spa"], fn(value) {
            string.contains(inner, quoted(value))
          })
        },
      )
    }
  }
}
