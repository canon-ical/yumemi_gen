//// Backend generated bundle for apps declaring `src/server.gleam`.
//// Framework runtime JS (`yumemi/server/*.mjs`) is imported rather than copied;
//// generated files hold only derived tables and wiring. App-specific logic is
//// imported only from user-written hooks declared in `hooks`.
////
//// | file | input |
//// |---|---|
//// | `src/gen/registry.mjs` | Service declarations, entries, `server.routes` / `server.aliases`; `folded` computed from Service source at codegen time |
//// | `src/gen/sql.mjs` | App `db/queries/**` plus generated SQL paths not overridden by the app |
//// | `src/gen/subject.gleam` | Entities with `subject: True` |
//// | `src/gen/key.gleam` | Entities whose key is a single value type (`new_<entity>()` for `Uuid` keys) |
//// | `src/gen/<sum>.mjs` | Sum properties with payloads (`entity.visit.Source` -> `source.mjs`) |
//// | `src/gen/queue_runtime.mjs` | Queue kinds invoked via `queue.<kind>` with Service Args/root (empty stubs if none) |
//// | `src/gen/cron_runtime.mjs` | `server.cron` |
//// | `src/gen/shell.mjs` | `server.cron` / gear `durable_objects` (`server.gear_objects`; adds `build` and `/_yumemi/health` when `server.targets` is declared) |
//// | `src/gen/build.mjs` | `server.targets` (version stamp `{yumemi, input, targets}`) |
//// | `src/gen/shell.lambda.mjs` | `Lambda` in `server.targets` (`emit/lambda` writes `lambda_shell` and `targets.json`) |
//// | `db/framework/cron_lease.sql` | `Lambda` in `server.targets` (wake-lease table and `framework/cron_lease_*` SQL defaults) |
//// | `db/framework/system_nonce.sql` | `server.systems` or `Lambda` in `server.targets` (signed HTTP nonce table and SQL default) |
//// | `db/framework/counter.sql` | `server.quotas` or `Lambda` in `server.targets` (rate/quota counter table and SQL defaults) |
//// | `src/gen/attached.mjs` | `server.attached` (consulted alongside registry by entry routing/checks) |
//// | `src/gen/codec.mjs` | Entities and value types (`emit/codec`) |
//// | `src/gen/names.mjs` | Module list `modules` registered via `named(...modules)` (reachable app modules plus generated `src/gen/**/*.gleam`) |
//// | `src/gen/operations_ffi.mjs` | Reverse `with` arrows (root child lists) |
//// | `src/gen/entry/{auth,queue,system}.gleam` | Fixed session/outbox contracts from the framework |

import glance
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import yumemi/schema
import yumemi_gen/internal/database
import yumemi_gen/internal/digest
import yumemi_gen/internal/emit/auth_app
import yumemi_gen/internal/emit/before
import yumemi_gen/internal/emit/blobs
import yumemi_gen/internal/emit/codec
import yumemi_gen/internal/emit/counter
import yumemi_gen/internal/emit/cron_lease
import yumemi_gen/internal/emit/entry
import yumemi_gen/internal/emit/hash
import yumemi_gen/internal/emit/http
import yumemi_gen/internal/emit/idempotency
import yumemi_gen/internal/emit/live_socket
import yumemi_gen/internal/emit/mcp
import yumemi_gen/internal/emit/pageview
import yumemi_gen/internal/emit/root
import yumemi_gen/internal/emit/runtime
import yumemi_gen/internal/emit/seals
import yumemi_gen/internal/emit/system
import yumemi_gen/internal/emit/system_nonce
import yumemi_gen/internal/emit/types.{type File, File}
import yumemi_gen/internal/emit/wake
import yumemi_gen/internal/emit/window
import yumemi_gen/internal/gear
import yumemi_gen/internal/glance_util as g
import yumemi_gen/internal/model.{type App, type Entity, type Service}
import yumemi_gen/internal/naming
import yumemi_gen/internal/source.{type Unit}
import yumemi_gen/internal/stop
import yumemi_gen/internal/targets

@external(javascript, "../../gen_ffi.mjs", "foldable")
fn foldable(source: String, kinds: List(String)) -> Bool

@external(javascript, "../../gen_ffi.mjs", "queue_calls")
fn queue_calls(source: String) -> List(String)

@external(javascript, "../../gen_ffi.mjs", "json_string")
fn json_string(text: String) -> String

const framework = "../../yumemi/yumemi/server/"

const auth_client = "../../yumemi_auth/yumemi_auth/client/"

/// `yumemi` version stamped into `src/gen/build.mjs` (kept in sync with `gleam.toml`).
const release = "0.16.0"

pub type Output {
  Output(files: List(File), notes: List(stop.Note))
}

/// `app_queries` lists `db/queries/**` paths (without `.sql`); `generated` contains all outputs from this run.
pub fn emit(
  app: App,
  units: List(Unit),
  hashes: hash.Hashes,
  app_queries: List(#(String, String)),
  generated: List(File),
) -> Output {
  case app.server.declared {
    False -> Output(files: [], notes: [])
    True -> {
      let input = back_hash(units, hashes)
      let queries =
        bundle(
          app_queries,
          generated,
          list.flatten([
            pageview.queries(app),
            idempotency.queries(),
            lease_queries(app),
            nonce_queries(app),
            counter_queries(app),
            blobs.queries(app, units),
            seals.queries(app),
            mcp.queries(app),
            auth_app.queries(app),
          ]),
        )
      let kinds = queue_kinds(app, units)
      let #(queue_file, queue_notes) =
        queue_text(app, units, kinds, queries, input)
      let #(cron_file, cron_notes) = cron_text(app, input)
      let #(http_file, http_notes) =
        http.text(
          app,
          units,
          js_header(
            "entry.entries / service declarations / framework dispatch",
            input,
          ),
        )
      let #(runtime_file, runtime_notes) =
        runtime.text(
          app,
          units,
          queries,
          generated,
          kinds,
          js_header("service Logic / verb / reads / outbox contracts", input),
        )
      let back_files =
        list.flatten([
          [
            File(
              path: "src/gen/registry.mjs",
              text: registry_text(app, units, input),
            ),
            File(path: "src/gen/sql.mjs", text: sql_text(queries, input)),
            File(path: "src/gen/codec.mjs", text: codec.text(app, units, input)),
            File(path: "src/gen/attached.mjs", text: attached_text(app, input)),
            File(path: "src/gen/shell.mjs", text: shell_text(app, input)),
            File(
              path: "src/gen/operations_ffi.mjs",
              text: operations_text(app, input),
            ),
            File(path: "src/gen/entry/auth.gleam", text: auth_text(input)),
            File(
              path: "src/gen/entry/queue.gleam",
              text: queue_entry_text(input),
            ),
            File(path: "src/gen/entry/system.gleam", text: system_text(input)),
            File(path: "src/gen/runtime.mjs", text: runtime_file),
            File(path: "src/gen/http_runtime.mjs", text: http_file),
          ],
          subject_file(app, input),
          key_file(app, input),
          connector_files(app, input),
          sum_files(app, units, input),
          queue_file,
          cron_file,
          pageview.files(app),
          idempotency.files(),
          lease_files(app),
          nonce_files(app),
          counter_files(app),
          blobs.files(app),
          mcp.files(app, units),
          auth_app.files(app),
          build_files(app, input),
        ])
      let files = [
        File(
          path: "src/gen/names.mjs",
          text: names_text(
            app,
            units,
            list.append(generated, back_files),
            input,
          ),
        ),
        ..back_files
      ]
      Output(
        files: files,
        notes: list.flatten([
          root_sql_notes(app, units, queries),
          queue_notes,
          cron_notes,
          runtime_notes,
          http_notes,
          mcp.notes(app, app_queries),
        ]),
      )
    }
  }
}

/// Services with a root Entity load it from `db/queries/<name>/root.sql`. Missing SQL causes
/// exit 3 at codegen time instead of a runtime 503. Exempt: services implemented via a
/// `service_<name>` hook (or DO port), queue consumers borrowing their producer's root,
/// `Rootless` services, and `Carried`-only roots without an Entity.
fn root_sql_notes(
  app: App,
  units: List(Unit),
  queries: List(#(String, String)),
) -> List(stop.Note) {
  let rooted = fn(name) {
    list.any(queries, fn(pair) { pair.0 == name <> "/root" })
  }
  let hook_names = list.map(app.server.hooks, fn(hook) { hook.name })
  sorted_services(app)
  |> list.filter_map(fn(service) {
    let port = list.contains(hook_names, "service_" <> service.module)
    let consumer = fn() {
      list.any(app.services, fn(other) {
        other.module != service.module
        && rooted(other.module)
        && list.contains(
          queue_calls(service_source(units, other.module)),
          service.module,
        )
      })
    }
    case root.root_for(app, service) {
      Some(entity) ->
        case rooted(service.module) || port || consumer() {
          True -> Error(Nil)
          False ->
            Ok(stop.Note(
              class: stop.Missing,
              text: "service."
                <> service.module
                <> ": root("
                <> entity.module
                <> ") has no db/queries/"
                <> service.module
                <> "/root.sql to read it (503 at run time)",
            ))
        }
      None -> Error(Nil)
    }
  })
}

pub fn back_hash(units: List(Unit), hashes: hash.Hashes) -> String {
  let server =
    units
    |> list.filter(fn(unit) { unit.path == "server" })
    |> list.map(fn(unit) { unit.text })
    |> string.concat
  digest.short(hash.entry(hashes) <> hashes.entities <> server)
}

/// Match the four-slash `////` header style used by generated Gleam files.
fn js_header(source: String, input: String) -> String {
  "//// GENERATED from "
  <> source
  <> " [sha256:"
  <> input
  <> "] — do not edit\n"
}

fn gleam_header(source: String, input: String) -> String {
  "//// GENERATED from "
  <> source
  <> " [sha256:"
  <> input
  <> "] — do not edit\n\n"
}

fn quoted(text: String) -> String {
  "'" <> text <> "'"
}

fn js_list(items: List(String)) -> String {
  "[" <> string.join(list.map(items, quoted), ", ") <> "]"
}

fn camel(snake: String) -> String {
  case string.split(snake, "_") {
    [] -> snake
    [first, ..rest] -> first <> string.concat(list.map(rest, naming.pascal))
  }
}

fn service_source(units: List(Unit), module: String) -> String {
  case list.find(units, fn(unit) { unit.path == "service/" <> module }) {
    Ok(unit) -> unit.text
    Error(_) -> ""
  }
}

fn sorted_services(app: App) -> List(Service) {
  list.sort(app.services, fn(left, right) {
    string.compare(left.module, right.module)
  })
}

// ── registry ────────────────────────────────────────────────────────────────

type Pair {
  Pair(method: String, path: String, credential: Option(String))
}

/// Service `(method, path)`: explicit override, then Session entry derivation, then ApiKey entry derivation.
/// Returns `None` for non-HTTP Services (queue, cron, or internal calls only).
fn pair_of(
  app: App,
  routes: List(entry.Route),
  service: Service,
) -> Option(Pair) {
  case model.server_route(app.server, service.module) {
    Some(model.InternalRoute(..)) -> None
    Some(model.OverrideRoute(method: method, path: path, credential: via, ..)) ->
      Some(Pair(method: method, path: path, credential: via))
    None -> {
      let mine =
        list.filter(routes, fn(route) { route.service == service.module })
      case
        list.find(mine, fn(route) { route.credential == "Session" }),
        list.find(mine, fn(route) { route.credential == "ApiKey" })
      {
        Ok(route), _ -> Some(Pair(route.method, colon(route.path), None))
        Error(_), Ok(route) ->
          Some(Pair(route.method, colon(route.path), Some("api_key")))
        Error(_), Error(_) -> None
      }
    }
  }
}

/// When a Service has distinct paths across Session entries (different prefixes), the first face's
/// path is the primary row and the rest become `<service>_<entry>` alias rows pointing at `target`.
fn face_aliases(
  app: App,
  routes: List(entry.Route),
  service: Service,
) -> List(String) {
  case model.server_route(app.server, service.module) {
    Some(_) -> []
    None -> {
      let mine =
        list.filter(routes, fn(route) {
          route.service == service.module && route.credential == "Session"
        })
      case mine {
        [] -> []
        [first, ..rest] ->
          rest
          |> list.filter(fn(route) {
            route.method != first.method || route.path != first.path
          })
          |> list.fold([], fn(acc: List(entry.Route), route) {
            case
              list.any(acc, fn(other) {
                other.method == route.method && other.path == route.path
              })
            {
              True -> acc
              False -> list.append(acc, [route])
            }
          })
          |> list.map(fn(route) {
            "  { name: "
            <> quoted(service.module <> "_" <> route.face)
            <> ", module: "
            <> service.module
            <> ", root: root_"
            <> service.module
            <> ", method: "
            <> quoted(route.method)
            <> ", path: "
            <> quoted(colon(route.path))
            <> ", fields: "
            <> fields_of(service)
            <> ", folded: null, target: "
            <> quoted(service.module)
            <> " },\n"
          })
      }
    }
  }
}

fn colon(path: String) -> String {
  path |> string.replace("{", ":") |> string.replace("}", "")
}

fn folded_of(units: List(Unit), service: Service) -> String {
  let source = service_source(units, service.module)
  let kinds = queue_calls(source)
  case kinds != [] && foldable(source, kinds) {
    True -> "{ point: 1, kinds: " <> js_list(kinds) <> " }"
    False -> "null"
  }
}

/// Services restricted to a single face emit `entry`, causing check 7 to return 403 outside that entry.
fn only_entry(app: App, service: Service) -> Option(String) {
  case service.faces_declared, service.faces {
    True, [face] ->
      list.find(app.entries, fn(entry) { naming.pascal(entry.name) == face })
      |> result.map(fn(entry) { entry.name })
      |> option.from_result
    _, _ -> None
  }
}

/// Services restricted to a subset of >= 2 faces emit `entries` when at least one eligible entry
/// (matching Session/ApiKey medium and ReadOnly compatibility) remains outside the declared faces.
/// Services accessible from every eligible entry emit nothing.
fn entry_field(app: App, service: Service, pair: Option(Pair)) -> String {
  let named =
    list.filter(app.entries, fn(entry) {
      list.contains(service.faces, naming.pascal(entry.name))
    })
  case only_entry(app, service), service.faces_declared, named {
    Some(name), _, _ -> ", entry: " <> quoted(name)
    // Duplicate face entries (e.g. `[Admin, Admin]`) collapse to a single face.
    None, True, [only] -> ", entry: " <> quoted(only.name)
    None, True, [_, _, ..] -> {
      let aliased =
        list.filter_map(app.server.aliases, fn(alias) {
          case alias {
            model.ServiceAlias(service: target, credential: credential, ..)
              if target == service.module
            -> Ok(credential == "api_key")
            _ -> Error(Nil)
          }
        })
      let kinds = case pair {
        Some(Pair(credential: Some("api_key"), ..)) -> [True, ..aliased]
        Some(_) -> [False, ..aliased]
        None -> aliased
      }
      let open =
        list.filter(app.entries, fn(entry) {
          list.contains(kinds, entry.credential == model.ApiKeyCredential)
          && case entry.services, service.effect {
            model.ReadOnlyServices, model.WriteEffect -> False
            _, _ -> True
          }
          && !list.contains(named, entry)
        })
      case open {
        [] -> ""
        _ -> ", entries: " <> js_list(list.map(named, fn(entry) { entry.name }))
      }
    }
    None, _, _ -> ""
  }
}

fn fields_of(service: Service) -> String {
  js_list(list.map(service.args, fn(arg) { arg.name }))
}

fn registry_text(app: App, units: List(Unit), input: String) -> String {
  let routes = entry.routes(app)
  let services = sorted_services(app)
  let imports =
    services
    |> list.map(fn(service) {
      "import * as "
      <> service.module
      <> " from '../service/"
      <> service.module
      <> ".mjs';\nimport * as root_"
      <> service.module
      <> " from './root/"
      <> service.module
      <> ".mjs';\n"
    })
    |> string.concat
  let rows =
    list.map(services, fn(service) {
      let #(method, path, credential) = case pair_of(app, routes, service) {
        Some(Pair(method, path, credential)) -> #(
          quoted(method),
          quoted(path),
          credential,
        )
        None -> #("null", "null", None)
      }
      "  { name: "
      <> quoted(service.module)
      <> ", module: "
      <> service.module
      <> ", root: root_"
      <> service.module
      <> ", method: "
      <> method
      <> ", path: "
      <> path
      <> ", fields: "
      <> fields_of(service)
      <> ", folded: "
      <> folded_of(units, service)
      <> case credential {
        Some(value) -> ", credential: " <> quoted(value)
        None -> ""
      }
      <> entry_field(app, service, pair_of(app, routes, service))
      <> " },\n"
    })
  let face_rows =
    list.flat_map(services, fn(service) { face_aliases(app, routes, service) })
  let alias_rows =
    list.filter_map(app.server.aliases, fn(alias) {
      case alias {
        model.ServiceAlias(
          name: name,
          service: target,
          method: method,
          path: path,
          credential: credential,
          external_id: external_id,
        ) ->
          case
            list.find(app.services, fn(service) { service.module == target })
          {
            Error(_) -> Error(Nil)
            Ok(service) ->
              Ok(
                "  { name: "
                <> quoted(name)
                <> ", module: "
                <> target
                <> ", root: root_"
                <> target
                <> ", method: "
                <> quoted(method)
                <> ", path: "
                <> quoted(path)
                <> ", fields: "
                <> fields_of(service)
                <> ", folded: null, credential: "
                <> quoted(credential)
                <> ", target: "
                <> quoted(target)
                <> case external_id {
                  True -> ", externalId: true"
                  False -> ""
                }
                <> " },\n",
              )
          }
        model.AttachedAlias(
          name: name,
          attached: target,
          method: method,
          path: path,
          credential: credential,
          who: who,
        ) ->
          Ok(
            "  { name: "
            <> quoted(name)
            <> ", module: null, root: null, method: "
            <> quoted(method)
            <> ", path: "
            <> quoted(path)
            <> ", fields: [], folded: null, credential: "
            <> quoted(credential)
            <> ", target: "
            <> quoted(target)
            <> ", who: "
            <> quoted(who)
            <> " },\n",
          )
      }
    })
  js_header("service declarations / entry.gleam / server.gleam", input)
  <> "import { validateWho } from '"
  <> framework
  <> "contracts.mjs';\n"
  <> "import { named as $named } from '"
  <> framework
  <> "codec.mjs';\n"
  <> "import { modules as $modules } from './names.mjs';\n\n"
  <> imports
  <> "\n$named(...$modules);\n\nexport const registry = [\n"
  <> string.concat(rows)
  <> string.concat(face_rows)
  <> string.concat(alias_rows)
  <> "];\n\n"
  <> "export const byName = Object.fromEntries(registry.filter((record) => !record.target && record.module).map((record) => [record.name, record]));\n\n"
  <> live_text(app, services)
  <> "for (const record of registry) if(record.module) validateWho(record.module.service.allow);\n"
}

/// Type-name registry (`src/gen/names.mjs`). Runtime `tag` (`yumemi/server/codec.mjs`) resolves
/// value classes by module export name rather than `constructor.name` (which minifiers mangle).
/// Only modules declaring custom types with constructors are exported and passed to `named(...modules)`
/// so tree-shakers with `"sideEffects": false` cannot drop them.
/// Includes app modules reachable via imports from Entities, Services, collections, and entries
/// (avoiding pulling unrelated runtime-specific modules into the bundle), plus generated
/// `src/gen/**/*.gleam` except `src/gen/entry/` (which would cycle back through `http_runtime.mjs`).
fn names_text(
  app: App,
  units: List(Unit),
  generated: List(File),
  input: String,
) -> String {
  let roots =
    list.flatten([
      list.map(app.entities, fn(entity) { "entity/" <> entity.module }),
      list.map(app.services, fn(service) { "service/" <> service.module }),
      list.map(app.collections, fn(collection) { collection.module }),
      ["entry"],
    ])
  let app_modules =
    reachable(units, roots, [])
    |> list.filter(fn(unit) { constructed(unit.module.custom_types) })
    |> list.map(fn(unit) { #(unit.path, from_gen(unit.path)) })
  let gen_modules =
    list.filter_map(generated, fn(file) {
      let path = file.path
      case
        string.starts_with(path, "src/gen/")
        && string.ends_with(path, ".gleam")
        && !string.starts_with(path, "src/gen/entry/")
        && declares_constructors(file.text)
      {
        True -> {
          let module = string.drop_end(string.drop_start(path, 4), 6)
          Ok(#(module, from_gen(module)))
        }
        False -> Error(Nil)
      }
    })
  let modules =
    list.append(app_modules, gen_modules)
    |> list.unique
    |> list.sort(fn(a, b) { string.compare(a.0, b.0) })
  // `$` never appears in Gleam module names, preventing collisions with `named` or other aliases.
  let alias = fn(module: String) { "$" <> string.replace(module, "/", "$") }
  js_header(
    "imports of entity / service / entry.gleam and the types of src/gen",
    input,
  )
  <> string.concat(
    list.map(modules, fn(module) {
      "import * as " <> alias(module.0) <> " from '" <> module.1 <> "';\n"
    }),
  )
  <> "\nexport const modules = ["
  <> string.join(list.map(modules, fn(module) { alias(module.0) }), ", ")
  <> "];\n"
}

/// Relative module path as seen from `src/gen/names.mjs`.
fn from_gen(module: String) -> String {
  case string.starts_with(module, "gen/") {
    True -> "./" <> string.drop_start(module, 4) <> ".mjs"
    False -> "../" <> module <> ".mjs"
  }
}

/// App modules (present in `units`) reachable by imports from `roots`.
fn reachable(
  units: List(Unit),
  roots: List(String),
  seen: List(Unit),
) -> List(Unit) {
  case roots {
    [] -> list.reverse(seen)
    [path, ..rest] ->
      case
        list.any(seen, fn(unit) { unit.path == path }),
        list.find(units, fn(unit) { unit.path == path })
      {
        False, Ok(unit) ->
          reachable(
            units,
            list.append(
              rest,
              list.map(unit.module.imports, fn(definition) {
                definition.definition.module
              }),
            ),
            [unit, ..seen],
          )
        _, _ -> reachable(units, rest, seen)
      }
  }
}

fn constructed(types: List(glance.Definition(glance.CustomType))) -> Bool {
  list.any(types, fn(definition) { definition.definition.variants != [] })
}

/// Return true if generated Gleam source declares a custom type (`pub type X {`).
fn declares_constructors(text: String) -> Bool {
  string.split(text, "\n")
  |> list.any(fn(line) {
    {
      string.starts_with(line, "pub type ")
      || string.starts_with(line, "pub opaque type ")
    }
    && string.ends_with(line, "{")
  })
}

/// Live-signal target table: maps root-Entity Services to `[entityName, rootIdColumn]`.
/// Read entries only include reads backing `Live` Blocks (`app.server.live_reads`);
/// write entries include all writes with a root Entity.
fn live_text(app: App, services: List(Service)) -> String {
  let rows =
    list.filter_map(services, fn(service) {
      let listed = case service.effect {
        model.ReadEffect -> list.contains(app.server.live_reads, service.module)
        model.WriteEffect -> True
      }
      case root.root_for(app, service) {
        Some(entity) if listed ->
          Ok(
            "  "
            <> service.module
            <> ": ["
            <> quoted(entity.module)
            <> ", 'id'],\n",
          )
        _ -> Error(Nil)
      }
    })
  "// Signal targets (0.14): Service -> [root Entity, id column of the root row]. Only the reads of the face's Live Blocks (0.14.1).\n"
  <> case rows {
    [] -> "export const live = {};\n\n"
    _ -> "export const live = {\n" <> string.concat(rows) <> "};\n\n"
  }
}

// ── sql ─────────────────────────────────────────────────────────────────────

/// Merge app `db/queries/**` with generated SQL paths not present in the app (sorted by path).
/// Handwritten app SQL takes precedence over generated SQL so runtime parameter contracts match.
/// Also provides default framework SQL (`framework/outbox_claim`, `Store`, idempotency keys)
/// when not overridden by handwritten app files.
fn bundle(
  app_queries: List(#(String, String)),
  generated: List(File),
  framework_queries: List(#(String, String)),
) -> List(#(String, String)) {
  let made =
    list.filter_map(generated, fn(file) {
      case
        string.starts_with(file.path, "db/queries/")
        && string.ends_with(file.path, ".sql")
      {
        True ->
          Ok(#(
            file.path |> string.drop_start(11) |> string.drop_end(4),
            file.text,
          ))
        False -> Error(Nil)
      }
    })
    |> list.append([#("framework/outbox_claim", outbox_claim_sql())])
    |> list.append(framework_queries)
  // Only handwritten app SQL overrides generated SQL; stale `-- GENERATED` copies are replaced.
  let kept =
    list.filter(app_queries, fn(pair) {
      !string.starts_with(pair.1, "-- GENERATED")
      || !list.any(made, fn(m) { m.0 == pair.0 })
    })
  let fresh =
    list.filter(made, fn(pair) { !list.any(kept, fn(m) { m.0 == pair.0 }) })
  list.append(kept, fresh)
  |> list.sort(fn(left, right) { string.compare(left.0, right.0) })
}

/// Default claim statement executed by the sweep before sending an outbox row (`$1` = row id).
/// The 1-hour retry window matches `framework/outbox_sweep` so overlapping sweeps claim 0 rows.
fn outbox_claim_sql() -> String {
  "-- GENERATED from framework.outbox_claim — do not edit\n"
  <> "UPDATE "
  <> schema.framework
  <> ".outbox SET sent_at=now() WHERE id=$1 AND done_at IS NULL\n"
  <> "AND (sent_at IS NULL OR sent_at<now()-interval '1 hour') RETURNING id;\n"
}

fn sql_text(queries: List(#(String, String)), input: String) -> String {
  js_header("db/queries/**", input)
  <> "export const SQL = {\n"
  <> string.concat(
    list.map(queries, fn(pair) {
      "  " <> json_string(pair.0) <> ": " <> json_string(pair.1) <> ",\n"
    }),
  )
  <> "};\n"
}

// ── subject / key ───────────────────────────────────────────────────────────

fn subject_file(app: App, input: String) -> List(File) {
  let subjects = list.filter(app.entities, fn(entity) { entity.subject })
  case subjects {
    [] -> []
    _ -> [
      File(
        path: "src/gen/subject.gleam",
        text: gleam_header(
          string.join(
            list.map(subjects, fn(entity) {
              "entity." <> entity.module <> ".subject"
            }),
            " / ",
          ),
          input,
        )
          <> "pub type Subject {\n"
          <> string.concat(
          list.map(subjects, fn(entity) { "  " <> entity.name <> "\n" }),
        )
          <> "}\n",
      ),
    ]
  }
}

/// Entities whose key is a single string value type (`gen/types/<id>`): `#(entity, path, type_name, is_uuid)`.
pub fn keyed_entities(app: App) -> List(#(Entity, String, String, Bool)) {
  list.filter_map(app.entities, fn(entity) {
    case entity.key_type {
      Some(model.NamedShape(module: Some(path), name: name, parameters: [])) ->
        case string.starts_with(path, "gen/types/") {
          False -> Error(Nil)
          True ->
            case model.value_type_by_name(app.value_types, name) {
              Some(model.ValueType(backing: model.StringValue, spec: spec, ..)) ->
                Ok(#(entity, path, name, spec == "Uuid"))
              _ -> Error(Nil)
            }
        }
      _ -> Error(Nil)
    }
  })
}

/// Key constructors for Entities with a single value-type key (plus `new_<entity>()` for `Uuid` keys).
fn key_file(app: App, input: String) -> List(File) {
  let keyed = keyed_entities(app)
  case keyed {
    [] -> []
    _ -> {
      // `new_<entity>()` is emitted only for `Uuid` keys (runtime seeded IDs are UUID-shaped).
      let mintable = list.filter(keyed, fn(item) { item.3 })
      let entity_imports =
        keyed
        |> list.map(fn(item) { "import entity/" <> { item.0 }.module <> "\n" })
      let type_imports =
        keyed
        |> list.map(fn(item) {
          "import " <> item.1 <> ".{type " <> item.2 <> "}\n"
        })
      let imports =
        list.flatten([
          entity_imports,
          ["import yumemi/er.{type Key}\n"],
          case mintable {
            [] -> []
            _ -> ["import yumemi/io.{type Context, type Promise}\n"]
          },
          type_imports,
        ])
        |> list.unique
        |> list.sort(string.compare)
      let functions =
        list.map(keyed, fn(item) {
          let #(entity, path, name, uuid) = item
          let value_module = last_path(path)
          "pub fn "
          <> entity.module
          <> "(id: "
          <> name
          <> ") -> Key("
          <> entity.module
          <> "."
          <> entity.type_name
          <> ") {\n  er.key("
          <> value_module
          <> ".to_string(id))\n}\n"
          <> case uuid {
            False -> ""
            // `step.read(key.new_<entity>(), fn(id) { .. })` shares the `ctx.nextId` sequence with `auto_key`,
            // ensuring deterministic IDs for a given seed and call order.
            True ->
              "\npub fn new_"
              <> entity.module
              <> "() -> fn(Context) -> Promise("
              <> name
              <> ") {\n  fn(context) { seeded_new_id(context, "
              <> "\""
              <> value_module
              <> "\") }\n}\n"
          }
        })
      let external = case mintable {
        [] -> ""
        _ ->
          "\n@external(javascript, \"./operations_ffi.mjs\", \"new_id\")\nfn seeded_new_id(context: Context, scalar: String) -> Promise(id)\n"
      }
      [
        File(
          path: "src/gen/key.gleam",
          text: gleam_header("entity declarations", input)
            <> string.concat(imports)
            <> external
            <> "\n"
            <> string.join(functions, "\n"),
        ),
      ]
    }
  }
}

fn last_path(path: String) -> String {
  path |> string.split("/") |> list.last |> result.unwrap(path)
}

// ── Sum codecs ─────────────────────────────────────────────────────────────

type Variant {
  Variant(name: String, payload: Option(String))
}

/// Codec module for a sum property with payloads (`<prop>_kind` and payload columns).
/// Emits one file per type (`src/gen/<snake(Type)>.mjs` with `encode<Type>` / `decode<Type>`).
fn sum_files(app: App, units: List(Unit), input: String) -> List(File) {
  app.entities
  |> list.flat_map(fn(entity) {
    list.filter_map(entity.props, fn(prop) {
      case prop.kind {
        model.SumProp(
          type_ref: model.TypeRef(module: Some(module), name: name, ..),
          payloads: [_, ..],
        ) -> Ok(#(entity, prop.name, module, name))
        _ -> Error(Nil)
      }
    })
  })
  |> list.unique
  |> list.filter_map(fn(item) {
    let #(_entity, prop, module, name) = item
    use variants <- result.try(variants_of(units, module, name))
    Ok(File(
      path: "src/gen/" <> naming.snake(name) <> ".mjs",
      text: sum_text(prop, module, name, variants, input),
    ))
  })
}

fn variants_of(
  units: List(Unit),
  module: String,
  name: String,
) -> Result(List(Variant), Nil) {
  use unit <- result.try(list.find(units, fn(unit) { unit.path == module }))
  use custom <- result.try(
    g.find_custom_type(unit.module, name) |> option.to_result(Nil),
  )
  list.try_map(custom.variants, fn(variant) {
    case variant.fields {
      [] -> Ok(Variant(variant.name, None))
      [field] ->
        case g.type_name(g.variant_field_type(field)) {
          Some(payload) -> Ok(Variant(variant.name, Some(payload)))
          None -> Error(Nil)
        }
      _ -> Error(Nil)
    }
  })
}

fn sum_text(
  prop: String,
  module: String,
  name: String,
  variants: List(Variant),
  input: String,
) -> String {
  let entity_alias = last_path(module)
  let payloads =
    variants
    |> list.filter_map(fn(variant) { option.to_result(variant.payload, Nil) })
    |> list.unique
  let payload_imports =
    list.map(payloads, fn(payload) {
      "import * as "
      <> camel(naming.snake(payload))
      <> " from './types/"
      <> naming.snake(payload)
      <> ".mjs';\n"
    })
  let kind = prop <> "_kind"
  let encode_rows =
    list.map(variants, fn(variant) {
      let tag = naming.snake(variant.name)
      " if("
      <> entity_alias
      <> "."
      <> name
      <> "$is"
      <> variant.name
      <> "("
      <> prop
      <> "))return {"
      <> kind
      <> ":"
      <> quoted(tag)
      <> string.concat(
        list.map(payloads, fn(payload) {
          ","
          <> naming.snake(payload)
          <> ":"
          <> case variant.payload == Some(payload) {
            True ->
              camel(naming.snake(payload))
              <> ".to_string("
              <> entity_alias
              <> "."
              <> name
              <> "$"
              <> variant.name
              <> "$0("
              <> prop
              <> "))"
            False -> "null"
          }
        }),
      )
      <> "};\n"
    })
  let decode_payload =
    list.filter_map(variants, fn(variant) {
      case variant.payload {
        Some(payload) ->
          Ok(
            " if(row."
            <> kind
            <> "==="
            <> quoted(naming.snake(variant.name))
            <> ") {const key="
            <> camel(naming.snake(payload))
            <> ".parse(row."
            <> naming.snake(payload)
            <> ");if(!Result$isOk(key))throw new Error('invalid "
            <> string.replace(naming.snake(payload), "_", " ")
            <> "');return "
            <> entity_alias
            <> "."
            <> name
            <> "$"
            <> variant.name
            <> "(Result$Ok$0(key));}\n",
          )
        None -> Error(Nil)
      }
    })
  let plain = list.filter(variants, fn(variant) { variant.payload == None })
  js_header(string.replace(module, "/", ".") <> "." <> name, input)
  <> case payloads {
    [] -> ""
    _ -> "import { Result$isOk, Result$Ok$0 } from '../gleam.mjs';\n"
  }
  <> "import * as "
  <> entity_alias
  <> " from '../"
  <> module
  <> ".mjs';\n"
  <> string.concat(payload_imports)
  <> "export function encode"
  <> name
  <> "("
  <> prop
  <> ") {\n"
  <> string.concat(encode_rows)
  <> " throw new Error('invalid "
  <> prop
  <> "');\n}\n"
  <> "export function decode"
  <> name
  <> "(row) {\n"
  <> string.concat(decode_payload)
  <> string.concat(
    list.map(payloads, fn(payload) {
      " if(row."
      <> naming.snake(payload)
      <> "!==null)throw new Error('unexpected "
      <> string.replace(naming.snake(payload), "_", " ")
      <> "');\n"
    }),
  )
  <> " const make={"
  <> string.join(
    list.map(plain, fn(variant) {
      naming.snake(variant.name)
      <> ":"
      <> entity_alias
      <> "."
      <> name
      <> "$"
      <> variant.name
    }),
    ",",
  )
  <> "}[row."
  <> kind
  <> "];\n if(!make)throw new Error('invalid "
  <> prop
  <> " kind');return make();\n}\n"
}

// ── queue ───────────────────────────────────────────────────────────────────

/// Queue kinds invoked via `step.call_write(queue.<kind>(` in Service sources (matching Service names).
pub fn queue_kinds(app: App, units: List(Unit)) -> List(String) {
  app.services
  |> list.flat_map(fn(service) {
    queue_calls(service_source(units, service.module))
  })
  |> list.unique
  |> list.filter(fn(kind) {
    list.any(app.services, fn(service) { service.module == kind })
  })
  |> list.sort(string.compare)
}

fn service_named(app: App, name: String) -> Option(Service) {
  list.find(app.services, fn(service) { service.module == name })
  |> option.from_result
}

/// Scalar name derived from the first argument type (e.g. `ArticleId` -> `article_id`).
fn first_scalar(service: Service) -> Option(String) {
  case service.args {
    [model.Arg(type_: model.NamedShape(name: name, ..), ..), ..] ->
      Some(naming.snake(name))
    _ -> None
  }
}

fn queue_text(
  app: App,
  units: List(Unit),
  kinds: List(String),
  queries: List(#(String, String)),
  input: String,
) -> #(List(File), List(stop.Note)) {
  case kinds {
    // Still emit no-op `sweep` / `consume` when no queue kinds exist so `gen/shell.mjs` and
    // `gen/cron_runtime.mjs` can import them without requiring outbox tables or SQL.
    [] -> #(
      [
        File(
          path: "src/gen/queue_runtime.mjs",
          text: js_header("service queue calls / framework outbox", input)
            <> "export const registeredKinds=[];\n"
            <> "export const sweep=async()=>0;\n"
            <> "export const consume=async()=>{};\n",
        ),
      ],
      [],
    )
    _ -> {
      let rooted = fn(name) {
        list.any(queries, fn(pair) { pair.0 == name <> "/root" })
      }
      let ids =
        list.filter_map(kinds, fn(kind) {
          use service <- result.try(
            service_named(app, kind) |> option.to_result(Nil),
          )
          use id <- result.try(first_scalar(service) |> option.to_result(Nil))
          let versioned = case service.args {
            [_, model.Arg(name: "version", ..), ..] -> ",versioned:true"
            _ -> ""
          }
          Ok(" " <> kind <> ":{id:" <> quoted(id) <> versioned <> "},\n")
        })
      let consumers =
        list.filter_map(kinds, fn(kind) {
          case rooted(kind), service_named(app, kind) {
            True, _ | _, None -> Error(Nil)
            False, Some(service) -> Ok(consumer_of(app, units, service, rooted))
          }
        })
      let notes =
        list.filter_map(consumers, fn(item) {
          case item {
            Error(text) -> Ok(stop.Note(class: stop.Conflict, text: text))
            Ok(_) -> Error(Nil)
          }
        })
      let consumers = list.filter_map(consumers, fn(item) { item })
      let imports =
        list.flat_map(consumers, fn(consumer) { consumer.imports })
        |> list.unique
      #(
        [
          File(
            path: "src/gen/queue_runtime.mjs",
            text: js_header("service queue calls / framework outbox", input)
              <> "import { outbox } from '"
              <> framework
              <> "outbox.mjs';\n"
              <> "import * as registry from './registry.mjs';\n"
              <> "import * as c from './codec.mjs';\n"
              <> "import * as runtime from './runtime.mjs';\n"
              <> string.concat(imports)
              <> "export const registeredKinds="
              <> "["
              <> string.join(list.map(kinds, quoted), ",")
              <> "];\n"
              <> "const ids={\n"
              <> string.concat(ids)
              <> "};\n"
              <> "const consumers={\n"
              <> string.concat(
              list.map(consumers, fn(consumer) { consumer.row }),
            )
              <> "};\n"
              <> "const queue=outbox({kinds:registeredKinds,ids,consumers,registry,codec:c,runtime});\n"
              <> "export const sweep=(db,env)=>queue.sweep(db,env);\n"
              <> "export const consume=(message,db,env,connectors)=>queue.consume(message,db,env,connectors);\n",
          ),
        ],
        notes,
      )
    }
  }
}

type Consumer {
  Consumer(imports: List(String), row: String)
}

/// Queue consumers without their own root query borrow the root Entity and phases from their producer Service.
/// If multiple producers disagree on their root Entity, codegen stops instead of picking arbitrarily.
fn consumer_of(
  app: App,
  units: List(Unit),
  service: Service,
  rooted: fn(String) -> Bool,
) -> Result(Consumer, String) {
  let bases =
    sorted_services(app)
    |> list.filter(fn(other) {
      other.module != service.module
      && rooted(other.module)
      && list.contains(
        queue_calls(service_source(units, other.module)),
        service.module,
      )
    })
  let root_of = fn(base: Service) {
    case root.root_for(app, base) {
      Some(entity) -> Some(entity)
      None -> allow_entity(app, base)
    }
  }
  let entities =
    bases
    |> list.map(fn(base) {
      #(base.module, case root_of(base) {
        Some(entity) -> entity.module
        None -> ""
      })
    })
  use <-
    fn(next) {
      case consumer_roots_conflict(service.module, entities) {
        Some(text) -> Error(text)
        None -> next()
      }
    }
  let base = list.first(bases)
  let entity = case base {
    Ok(base) -> root_of(base)
    Error(_) -> None
  }
  case entity, base, service.allow_module {
    Some(entity), Ok(base), Some(allow) -> {
      let name = camel(service.module)
      let allow_alias = "allow" <> naming.pascal(last_path(allow))
      let party =
        list.find_map(app.server.roots, fn(shape) {
          case shape {
            model.QueueParty(service: name, party: party)
              if name == service.module
            -> Ok(party)
            _ -> Error(Nil)
          }
        })
      Ok(Consumer(
        imports: [
          "import * as "
            <> name
            <> " from '../service/"
            <> service.module
            <> ".mjs';\n",
          "import * as root"
            <> naming.pascal(service.module)
            <> " from './root/"
            <> service.module
            <> ".mjs';\n",
          "import * as "
            <> allow_alias
            <> " from './"
            <> string.drop_start(allow, 4)
            <> ".mjs';\n",
        ],
        row: " "
          <> service.module
          <> ":{base:"
          <> quoted(base.module)
          <> ",module:"
          <> name
          <> ",root:root"
          <> naming.pascal(service.module)
          <> ",actor:()=>"
          <> allow_alias
          <> ".SystemActor$SystemActor(),field:"
          <> quoted(entity.module)
          <> case party {
          Ok(party) -> ",party:" <> quoted(party)
          Error(_) -> ""
        }
          <> "},\n",
      ))
    }
    _, _, _ ->
      Error(
        "queue consumer "
        <> service.module
        <> " has no Service to borrow a root from (a Service that has a root statement and calls it by queue)",
      )
  }
}

/// Error message when producers enqueueing a consumer disagree on their root Entity (`None` if consistent).
@internal
pub fn consumer_roots_conflict(
  consumer: String,
  entities: List(#(String, String)),
) -> Option(String) {
  case list.unique(list.map(entities, fn(pair) { pair.1 })) {
    [] | [_] -> None
    _ ->
      Some(
        "the Services that queue consumer "
        <> consumer
        <> " disagree on the root Entity (which root to borrow is undecided): "
        <> string.join(
          list.map(entities, fn(pair) { pair.0 <> " → " <> pair.1 }),
          ", ",
        )
        <> " — give the Services that queue the consumer the same root Entity, or give the consumer its own root statement",
      )
  }
}

fn allow_entity(app: App, service: Service) -> Option(Entity) {
  case service.allow_module {
    Some(path) -> model.entity_by_module(app.entities, last_path(path))
    None -> None
  }
}

// ── cron ────────────────────────────────────────────────────────────────────

/// JS export name for a cron job: `EachDue(article_release, due)` -> `releaseDue`,
/// `Hooked(metrics_rollup, ..)` -> `rollupMetrics`. Falls back to the full Service name + read
/// when a shortened `EachDue` name collides with another job.
@internal
pub fn job_name(all: List(model.CronJob), job: model.CronJob) -> String {
  let short = short_job_name(job)
  case list.count(all, fn(other) { short_job_name(other) == short }) > 1 {
    True ->
      case job {
        model.EachDue(service: service, query: query) ->
          camel(service <> "_" <> query)
        _ -> short
      }
    False -> short
  }
}

fn short_job_name(job: model.CronJob) -> String {
  case job {
    model.EachDue(service: service, query: query) ->
      camel(verb_of(service) <> "_" <> query)
    model.HookedJob(service: service, ..)
    | model.WindowedJob(service: service, ..) ->
      camel(verb_of(service) <> "_" <> first_word(service))
    model.RekeyJob(seal: seal) -> camel("rekey_" <> seal)
  }
}

fn verb_of(service: String) -> String {
  case string.split(service, "_") {
    [_, ..rest] if rest != [] -> string.join(rest, "_")
    _ -> service
  }
}

fn first_word(service: String) -> String {
  string.split(service, "_") |> list.first |> result.unwrap(service)
}

fn jobs(app: App) -> List(model.CronJob) {
  wake.cron(app)
  |> list.flat_map(fn(cron) { cron.jobs })
  |> list.unique
}

fn hook_module(app: App, name: String) -> Option(String) {
  list.find(app.server.hooks, fn(hook) { hook.name == name })
  |> result.map(fn(hook) { hook.module })
  |> option.from_result
}

fn cron_text(app: App, input: String) -> #(List(File), List(stop.Note)) {
  // Apps declaring `server.targets` accept `schedule` as the final argument to derive deterministic seeds.
  // Appending it last preserves positional compatibility with callers passing `invokeImpl` / `sweepImpl`.
  let #(wake_param, wake_arg) = case woken(app) {
    True -> #(",schedule=null", fn(job) { ",schedule,job:" <> quoted(job) })
    False -> #("", fn(_) { "" })
  }
  case jobs(app) {
    [] -> #([], [])
    all -> {
      let hook_imports =
        list.filter_map(all, fn(job) {
          case job {
            model.HookedJob(hook: hook, ..) ->
              case hook_module(app, hook) {
                Some(module) ->
                  Ok(
                    "import { "
                    <> case hook_local(all, hook) == camel(hook) {
                      True -> camel(hook)
                      False -> camel(hook) <> " as " <> hook_local(all, hook)
                    }
                    <> " } from '../"
                    <> gear.import_path(module)
                    <> ".mjs';\n",
                  )
                None -> Error(Nil)
              }
            model.EachDue(..) | model.WindowedJob(..) | model.RekeyJob(..) ->
              Error(Nil)
          }
        })
        |> list.unique
      let functions =
        list.map(all, fn(job) {
          case job {
            model.EachDue(service: service, query: query) -> {
              let id =
                service_named(app, service)
                |> option.then(first_scalar)
                |> option.unwrap("id")
              "export async function "
              <> job_name(all, job)
              <> "(db,env,at=new Date().toISOString(),invokeImpl=invoke,sweepImpl=sweep"
              <> wake_param
              <> ") {\n"
              <> " return cron.eachDue({record:byName."
              <> service
              <> ",query:"
              <> quoted(service <> "/" <> query)
              <> ",idKey:"
              <> quoted(id)
              <> ",db,env,at,run,invoke:invokeImpl,sweep:sweepImpl,codec:c"
              <> wake_arg(job_name(all, job))
              <> "});\n}\n"
            }
            model.HookedJob(service: service, hook: hook) ->
              "export async function "
              <> job_name(all, job)
              <> "(db,env,at=new Date().toISOString(),invokeImpl=invoke"
              <> wake_param
              <> ") {\n"
              <> " const record=byName."
              <> service
              <> ";\n const {args,report}="
              <> hook_local(all, hook)
              <> "(at,record.module,c);\n"
              <> " await cron.hooked({record,args,db,env,at,invoke:invokeImpl"
              <> wake_arg(job_name(all, job))
              <> "});\n"
              <> " return report;\n}\n"
            // Window bounds are derived from scheduled timestamp `at` in the order of Args fields.
            model.WindowedJob(service: service, windows: windows) ->
              "export async function "
              <> job_name(all, job)
              <> "(db,env,at=new Date().toISOString(),invokeImpl=invoke"
              <> wake_param
              <> ") {\n"
              <> " return cron.windowed({record:byName."
              <> service
              <> ",windows:"
              <> window.literal(window.ordered(app, service, windows))
              <> ",db,env,at,invoke:invokeImpl"
              <> wake_arg(job_name(all, job))
              <> "});\n}\n"
            // Key rotation bypasses Services and executes the 3 SQL statements from `seals.queries` directly.
            model.RekeyJob(seal: seal) ->
              "export async function "
              <> job_name(all, job)
              <> "(db,env,at=new Date().toISOString(),invokeImpl=invoke"
              <> wake_param
              <> ") {\n"
              <> " return cron.rekey({seal:"
              <> option.unwrap(seals.seal_js(app, seal), "null")
              <> ",db,env,at,run,statement});\n}\n"
          }
        })
      #(
        [
          File(
            path: "src/gen/cron_runtime.mjs",
            text: js_header("server.cron / framework cron", input)
              <> "import * as cron from '"
              <> framework
              <> "cron.mjs';\n"
              <> "import { byName } from './registry.mjs';\n"
              <> "import * as c from './codec.mjs';\n"
              // `statement` is the transaction statement for key rotation (`Rekey`).
              <> case seals.rekeyed(app) {
              [] -> "import { run, invoke } from './runtime.mjs';\n"
              _ -> "import { run, invoke, statement } from './runtime.mjs';\n"
            }
              <> "import { sweep } from './queue_runtime.mjs';\n"
              <> string.concat(hook_imports)
              <> string.join(functions, "\n"),
          ),
        ],
        job_name_notes(all),
      )
    }
  }
}

/// JS export names for all jobs in declaration order.
@internal
pub fn job_names(all: List(model.CronJob)) -> List(String) {
  list.map(all, job_name(all, _))
}

/// Reject jobs whose names still collide after expansion or clash with `cron_runtime.mjs` top-level imports (`cron_own`).
@internal
pub fn job_name_notes(all: List(model.CronJob)) -> List(stop.Note) {
  let names = job_names(all)
  let twice = case
    list.filter(list.unique(names), fn(name) {
      list.count(names, fn(other) { other == name }) > 1
    })
  {
    [] -> []
    clashes -> [
      stop.Note(
        class: stop.Conflict,
        text: "server.gleam: cron: two jobs get the same function name in src/gen/cron_runtime.mjs ("
          <> string.join(clashes, ", ")
          <> ") — rename one of their Services",
      ),
    ]
  }
  let own =
    list.unique(names)
    |> list.filter(list.contains(cron_own, _))
    |> list.map(fn(name) {
      stop.Note(
        class: stop.Conflict,
        text: "server.gleam: cron: a job gets the function name "
          <> name
          <> ", which src/gen/cron_runtime.mjs already uses — rename its Service",
      )
    })
  list.append(twice, own)
}

/// Top-level import names owned by `cron_runtime.mjs`.
const cron_own = ["cron", "byName", "c", "run", "invoke", "statement", "sweep"]

/// Parameter and local names inside generated job functions (hooks colliding with these are aliased).
const cron_locals = [
  "db", "env", "at", "invokeImpl", "sweepImpl", "schedule", "record", "args",
  "report",
]

/// Local import alias in `cron_runtime.mjs` for a `Hooked` Args hook.
/// Normally camelCase (`list_args` -> `listArgs`); prefixed with `hook_` only when colliding
/// with job names, `cron_own`, `cron_locals`, or JS reserved words. Exported job names stay unchanged.
fn hook_local(all: List(model.CronJob), hook: String) -> String {
  let name = camel(hook)
  case
    list.contains(cron_own, name)
    || list.contains(cron_locals, name)
    || list.contains(naming.js_reserved, name)
    || list.contains(job_names(all), name)
  {
    True -> "hook_" <> name
    False -> name
  }
}

/// Union of top-level and `scheduled`-scope names owned by `shell.mjs` and `shell.lambda.mjs`.
const shell_names = [
  "handlers", "appSystem", "durableObject", "workersTarget", "systemEntrypoint",
  "health", "build", "purgeIdempotency", "rollupPageviews", "takeLease",
  "sweepLeases", "sweepCounters", "sweepAuthTasks", "scheduledAt", "database",
  "postgres", "postgresPool", "rawDatabase", "guardedDatabase",
  "APP_ISOLATION_SQL", "dispatch", "issueSession", "resolveSession",
  "revokeParty", "run", "grantSubjects", "issueGrant", "refreshGrant",
  "revokeGrant", "mcpEntries", "sweep", "consume", "systemHttp", "httpSystems",
  "appMethods", "systemMethods", "systemTable", "systemRegistry", "systemCodec",
  "systemDecode", "systemEncode", "systemFailureStatus", "systemInvoke",
  "systemStep", "systems", "system", "front", "observe", "worker", "AppSystem",
  "YumemiLive", "lambda", "lambdaApp", "takeCount", "crons", "secrets", "app",
  "count", "sockets", "faces", "statics", "handler", "controller", "env",
  "execution", "db", "t", "at", "cron", "work",
]

/// Local import alias for a cron job inside generated shells.
/// Prefixed with `job_` only when colliding with `shell_names` or gear DO adapter names.
fn shell_job(app: App, name: String) -> String {
  case
    list.contains(shell_names, name)
    || list.any(app.server.gear_objects, fn(object) { object.adapter == name })
  {
    True -> "job_" <> name
    False -> name
  }
}

/// Import line for jobs from `cron_runtime.mjs` inside a generated shell.
fn shell_cron_imports(app: App) -> String {
  case jobs(app) {
    [] -> ""
    all ->
      "import { "
      <> string.join(
        list.map(job_names(all), fn(name) {
          case shell_job(app, name) == name {
            True -> name
            False -> name <> " as " <> shell_job(app, name)
          }
        }),
        ", ",
      )
      <> " } from './cron_runtime.mjs';\n"
  }
}

// ── shell ───────────────────────────────────────────────────────────────────

/// Whether `server.targets` is declared. Such apps normalize scheduled wake timestamps to ISO strings
/// and pass the schedule expression to jobs so seeds are derived from the wake event.
fn woken(app: App) -> Bool {
  option.is_some(app.server.targets)
}

/// Whether any `Windowed` cron job exists (receives scheduled wake time even without `server.targets`).
fn windowed(app: App) -> Bool {
  list.any(jobs(app), fn(job) {
    case job {
      model.WindowedJob(..) -> True
      _ -> False
    }
  })
}

/// Arguments passed to a cron job from a generated shell; passes `undefined` for omitted `invokeImpl` / `sweepImpl` before `schedule`.
fn woke_call(job: model.CronJob, schedule: String) -> String {
  case job {
    model.EachDue(..) -> "(db,t,at,undefined,undefined," <> schedule <> ")"
    _ -> "(db,t,at,undefined," <> schedule <> ")"
  }
}

/// Whether `Lambda` is declared: enables cron wake leases (`framework/cron_lease`) so duplicate wakes
/// across targets run only once, and emits lease DDL and SQL defaults.
fn leased(app: App) -> Bool {
  case app.server.targets {
    Some(declared) -> targets.has_lambda(declared)
    None -> False
  }
}

fn lease_queries(app: App) -> List(#(String, String)) {
  case leased(app) {
    // Live connection table SQL is also emitted only when `Lambda` is declared.
    True -> list.append(cron_lease.queries(), live_socket.queries())
    False -> []
  }
}

fn lease_files(app: App) -> List(File) {
  case leased(app) {
    True -> cron_lease.files()
    False -> []
  }
}

/// Whether to emit the signed HTTP endpoint (`systemHttp`) and nonce table DDL/SQL defaults.
fn signed(app: App) -> Bool {
  system.declared(app) || leased(app)
}

fn nonce_queries(app: App) -> List(#(String, String)) {
  case signed(app) {
    True -> system_nonce.queries()
    False -> []
  }
}

/// Whether to emit the counter-window table DDL/SQL defaults and `sweepCounters` (for `server.quotas` or Lambda rate limiting).
fn counted(app: App) -> Bool {
  app.server.quotas != [] || leased(app)
}

fn counter_queries(app: App) -> List(#(String, String)) {
  case counted(app) {
    True -> counter.queries()
    False -> []
  }
}

fn nonce_files(app: App) -> List(File) {
  case signed(app) {
    True -> system_nonce.files()
    False -> []
  }
}

fn counter_files(app: App) -> List(File) {
  case counted(app) {
    True -> counter.files()
    False -> []
  }
}

/// Cron identifiers imported from `cron.mjs` by generated shells.
fn cron_imports_of(app: App) -> String {
  string.join(
    list.flatten([
      ["purgeIdempotency"],
      case pageview.stored(app) {
        True -> ["rollupPageviews"]
        False -> []
      },
      case leased(app) {
        True -> ["takeLease", "sweepLeases"]
        False -> []
      },
      case counted(app) {
        True -> ["sweepCounters"]
        False -> []
      },
    ]),
    ", ",
  )
}

/// Version stamp emitted only when `server.targets` is declared. Exposed via `/_yumemi/health`
/// so deployments can verify standby targets match the current generated `input` hash.
fn build_files(app: App, input: String) -> List(File) {
  case app.server.targets {
    None -> []
    Some(targets) -> [build_file(targets, input, input)]
  }
}

/// Emit `src/gen/build.mjs`. For `Lambda` apps, `emit/lambda` rewrites `input` to hash both generated and app-owned files.
pub fn build_file(
  targets: List(model.Target),
  header: String,
  input: String,
) -> File {
  File(
    path: "src/gen/build.mjs",
    text: js_header("server.targets", header)
      <> "export const build={yumemi:"
      <> quoted(release)
      <> ",input:"
      <> quoted(input)
      <> ",targets:"
      <> "["
      <> string.join(list.map(targets, target_name) |> list.map(quoted), ",")
      <> "]};\n",
  )
}

fn target_name(target: model.Target) -> String {
  case target {
    model.WorkersTarget -> "workers"
    model.LambdaTarget(..) -> "lambda"
  }
}

/// Additions to the Workers shell when `server.targets` is declared: `build` import and `<prefix>/_yumemi/health` GET handler.
fn shell_health(app: App) -> #(String, String) {
  case app.server.targets {
    None -> #("", "")
    Some(_) -> #(
      "import { health } from '"
        <> framework
        <> "health.mjs';\n"
        <> "import { build } from './build.mjs';\n",
      ",health:health({build,target:'workers',prefixes:"
        <> "["
        <> string.join(
        list.map(app.entries, fn(entry) { entry.prefix })
          |> list.unique
          |> list.map(quoted),
        ",",
      )
        <> "]})",
    )
  }
}

fn app_database_line(app: App, is_lambda: Bool) -> String {
  let base = case is_lambda {
    True -> database.lambda_import_line(app, framework)
    False -> database.import_line(app, framework)
  }
  case app.server.auth {
    None -> base
    Some(_) -> {
      let wrapped = case app.server.database {
        Some(model.PostgresDatabase(env: env)) ->
          string.replace(base, "const database=", "const rawDatabase=")
          <> "const database=guardedDatabase(rawDatabase,{side:'app',sql:APP_ISOLATION_SQL,bindingName:"
          <> quoted(env)
          <> "});\n"
        Some(model.NeonHttpDatabase) | None ->
          string.replace(
            base,
            "import { database }",
            "import { database as rawDatabase }",
          )
          <> "const database=guardedDatabase(rawDatabase,{side:'app',sql:APP_ISOLATION_SQL});\n"
      }
      "import { guardedDatabase, APP_ISOLATION_SQL } from '"
      <> framework
      <> "db_isolation.mjs';\n"
      <> wrapped
    }
  }
}

fn strip_auth_cookies_option(app: App) -> String {
  case app.server.auth {
    Some(model.Auth(host: model.SharedHost(..), ..)) -> ",stripAuthCookies:true"
    _ -> ""
  }
}

/// Lambda shell (`src/gen/shell.lambda.mjs`): wires shared components (`dispatch`, `database`, `sweep`,
/// `consume`, `health`) and cron dispatch into `lambdaApp`, exporting a single streamified `handler`
/// handling Function URL, SQS, and Scheduler events. Cron returns a list of promises awaited by `lambdaApp`.
pub fn lambda_shell(
  app: App,
  input: String,
  crons: List(#(String, String)),
  secrets: List(String),
) -> String {
  let cron_imports = shell_cron_imports(app)
  let branches =
    list.map(wake.cron(app), fn(cron) {
      "  if(cron==="
      <> quoted(cron.schedule)
      <> ") work.push("
      <> string.join(
        list.map(cron.jobs, fn(job) {
          shell_job(app, job_name(jobs(app), job)) <> woke_call(job, "cron")
        }),
        ",",
      )
      <> ");\n  else"
    })
  // HTTP endpoints for `AppSystem` and declared system entries.
  let #(system_imports, system_body) = system.lambda_text(app, mcp.enabled(app))
  // Pre-entry hook middleware (empty if undeclared).
  let #(before_imports, before_option) = before.shell_text(app)
  js_header("entry.entries / server.gleam / framework Lambda adapter", input)
  <> "import { lambda, lambdaApp } from '"
  <> framework
  <> "target/lambda.mjs';\n"
  <> "import { health } from '"
  <> framework
  <> "health.mjs';\n"
  <> "import { build } from './build.mjs';\n"
  <> "import { "
  <> cron_imports_of(app)
  <> " } from '"
  <> framework
  <> "cron.mjs';\n"
  <> app_database_line(app, True)
  <> "import { dispatch } from './entry/http.mjs';\n"
  <> case mcp.enabled(app) {
    True ->
      "import { issueSession,resolveSession,revokeParty,run,grantSubjects,issueGrant,refreshGrant,revokeGrant } from './runtime.mjs';\n"
    False ->
      "import { issueSession,resolveSession,revokeParty,run } from './runtime.mjs';\n"
  }
  <> "import { takeCount } from '"
  <> framework
  <> "counter.mjs';\n"
  <> cron_imports
  <> "import { sweep,consume } from './queue_runtime.mjs';\n"
  <> case option.is_some(app.server.auth) {
    True ->
      "import { sweepAuthTasks } from '" <> auth_client <> "auth_task.mjs';\n"
    False -> ""
  }
  <> gear_imports(app, "lambda", [])
  <> system_imports
  <> before_imports
  <> "const observe=event=>console.log(JSON.stringify({component:'database',...event}));\n"
  <> system_body
  <> "const crons=["
  <> string.join(
    list.map(crons, fn(cron) {
      "{workers:" <> quoted(cron.0) <> ",scheduler:" <> quoted(cron.1) <> "}"
    }),
    ",",
  )
  <> "];\n"
  <> "const secrets="
  <> js_list(secrets)
  <> ";\n"
  <> "const app=lambdaApp({dispatch,database,observe,sweep,consume,system"
  <> before_option
  <> strip_auth_cookies_option(app)
  <> ","
  <> "health:health({build,target:'lambda',prefixes:"
  <> "["
  <> string.join(
    list.map(app.entries, fn(entry) { entry.prefix })
      |> list.unique
      |> list.map(quoted),
    ",",
  )
  <> "]}),\n"
  // `at` is the normalized ISO scheduled timestamp; skip jobs if acquiring the wake lease fails.
  <> " async scheduled(cron,db,t,at) {\n"
  <> "  if(!await takeLease({db,run,cron,at})) return [];\n"
  // Purge expired idempotency keys and wake leases on every scheduled run.
  <> "  const work=[purgeIdempotency({db,env:t,run,at}),sweepLeases({db,run,at})"
  <> case counted(app) {
    True -> ",sweepCounters({db,run,at})"
    False -> ""
  }
  <> case option.is_some(app.server.auth) {
    True -> ",sweepAuthTasks({db,target:t,env:t,run,at})"
    False -> ""
  }
  <> "];\n"
  <> case pageview.stored(app) {
    True ->
      "  if(cron==="
      <> quoted(pageview.rollup_schedule)
      <> ") work.push(rollupPageviews({db,run,at}));\n"
    False -> ""
  }
  <> case branches {
    [] -> "  "
    _ -> string.concat(branches) <> " "
  }
  <> "work.push(sweep(db,t));\n"
  <> "  return work;\n"
  <> " },\n"
  <> "});\n"
  // Rate-limit counter using a 1-minute window via `framework/counter_take`.
  <> "const count=(env,name,key,window)=>takeCount({db:database(env,observe),run,name,key,window});\n"
  // Live signal WebSocket delivery via API Gateway when `YUMEMI_LIVE_ENDPOINT` is set.
  <> "const sockets=env=>({db:database(env,observe),run});\n"
  <> "export const handler=lambda(app,{build,crons,secrets,count,sockets});\n"
}

/// Side-effect imports for per-target gear modules (skips files already imported for gear DOs).
fn gear_imports(app: App, target: String, taken: List(String)) -> String {
  app.server.gear_shells
  |> list.filter_map(fn(row) {
    let path = "../../" <> row.1 <> ".mjs"
    case row.0 == target && !list.contains(taken, path) {
      True -> Ok("import '" <> path <> "';\n")
      False -> Error(Nil)
    }
  })
  |> string.concat
}

/// Relative path from `src/gen/` to a gear DO adapter's Workers module.
fn gear_object_path(object: model.GearObject) -> String {
  "../../" <> object.gear <> "/" <> object.module <> ".mjs"
}

fn shell_text(app: App, input: String) -> String {
  let #(health_imports, health_option) = shell_health(app)
  let cron_imports = shell_cron_imports(app)
  let object_imports =
    list.map(app.server.gear_objects, fn(object) {
      "import { "
      <> object.adapter
      <> " } from '"
      <> gear_object_path(object)
      <> "';\n"
    })
    |> list.unique
  // Pass normalized wake time and schedule expression when `server.targets` is declared; acquire lease when `Lambda` is declared.
  let woke = woken(app)
  let #(at_arg, job_args) = case woke {
    True -> #(",at", woke_call(_, "controller.cron"))
    // `Windowed` jobs always receive the scheduled wake time.
    False -> #("", fn(job) {
      case job {
        model.WindowedJob(..) -> "(db,t,scheduledAt(controller.scheduledTime))"
        _ -> "(db,t)"
      }
    })
  }
  let branches =
    list.map(wake.cron(app), fn(cron) {
      "  if(controller.cron==="
      <> quoted(cron.schedule)
      <> ") execution.waitUntil(Promise.all(["
      <> string.join(
        list.map(cron.jobs, fn(job) {
          shell_job(app, job_name(jobs(app), job)) <> job_args(job)
        }),
        ",",
      )
      <> "]));\n  else"
    })
  // Pass a Target with `execution` to cron jobs so `x.after` tasks are awaited via `waitUntil`.
  let #(cron_target_import, cron_target) = case
    branches != [] || option.is_some(app.server.auth)
  {
    False -> #("", "")
    True -> #(", workersTarget", "  const t=workersTarget(env,execution);\n")
  }
  let objects =
    list.map(app.server.gear_objects, fn(object) {
      "export const "
      <> object.class
      <> "=durableObject("
      <> object.adapter
      <> ","
      <> "["
      <> string.join(list.map(object.methods, quoted), ",")
      <> "]);\n"
    })
  // HTTP endpoints for declared system entries and `AppSystem` (emitted for `Lambda` so single-target switches remain callable).
  let #(system_name, system_imports, system_body, system_option) =
    system.workers_text(app, mcp.enabled(app), leased(app))
  // Pre-entry hook middleware (unchanged when undeclared).
  let #(before_imports, before_option) = before.shell_text(app)
  js_header(
    "entry.entries / server.gleam / framework Cloudflare adapter",
    input,
  )
  <> "import { handlers, appSystem, durableObject"
  <> cron_target_import
  <> system_name
  <> " } from '"
  <> framework
  <> "worker.mjs';\n"
  <> health_imports
  <> "import { "
  <> cron_imports_of(app)
  <> " } from '"
  <> framework
  <> "cron.mjs';\n"
  <> case woke || windowed(app) {
    True -> "import { scheduledAt } from '" <> framework <> "seed.mjs';\n"
    False -> ""
  }
  <> app_database_line(app, False)
  <> "import { dispatch } from './entry/http.mjs';\n"
  <> case mcp.enabled(app) {
    True ->
      "import { issueSession,resolveSession,revokeParty,run,grantSubjects,issueGrant,refreshGrant,revokeGrant } from './runtime.mjs';\n"
      <> "import { entries as mcpEntries } from './mcp_tools.mjs';\n"
    False ->
      "import { issueSession,resolveSession,revokeParty,run } from './runtime.mjs';\n"
  }
  <> cron_imports
  <> "import { sweep,consume } from './queue_runtime.mjs';\n"
  <> case option.is_some(app.server.auth) {
    True ->
      "import { sweepAuthTasks } from '" <> auth_client <> "auth_task.mjs';\n"
    False -> ""
  }
  <> string.concat(object_imports)
  <> gear_imports(
    app,
    "workers",
    list.map(app.server.gear_objects, gear_object_path),
  )
  <> system_imports
  <> before_imports
  <> "const observe=event=>console.log(JSON.stringify({component:'database',...event}));\n"
  <> system_body
  <> "const worker=handlers({dispatch,database,observe,sweep,consume"
  <> health_option
  <> system_option
  <> before_option
  <> strip_auth_cookies_option(app)
  <> "});\n"
  <> "export default {\n"
  <> " fetch: worker.fetch,\n"
  <> " queue: worker.queue,\n"
  <> " async scheduled(controller,env,execution) {\n"
  <> "  const db=database(env,observe);\n"
  <> cron_target
  <> case woke {
    True -> "  const at=scheduledAt(controller.scheduledTime);\n"
    False -> ""
  }
  <> case leased(app) {
    True -> "  if(!await takeLease({db,run,cron:controller.cron,at})) return;\n"
    False -> ""
  }
  // Purge expired idempotency keys on every scheduled run.
  <> "  execution.waitUntil(purgeIdempotency({db,env,run"
  <> at_arg
  <> "}));\n"
  <> case option.is_some(app.server.auth) {
    True ->
      "  execution.waitUntil(sweepAuthTasks({db,target:t,env,run"
      <> at_arg
      <> "}));\n"
    False -> ""
  }
  <> case leased(app) {
    True -> "  execution.waitUntil(sweepLeases({db,run,at}));\n"
    False -> ""
  }
  // Purge expired counter windows alongside idempotency cleanup.
  <> case counted(app) {
    True -> "  execution.waitUntil(sweepCounters({db,run" <> at_arg <> "}));\n"
    False -> ""
  }
  <> case pageview.stored(app) {
    // Aggregate counter Durable Object on its fixed framework schedule (separate from app cron).
    True ->
      "  if(controller.cron==="
      <> quoted(pageview.rollup_schedule)
      <> ") execution.waitUntil(rollupPageviews({db,run"
      <> at_arg
      <> "}));\n"
    False -> ""
  }
  <> case branches {
    [] -> "  "
    _ -> string.concat(branches) <> " "
  }
  <> "execution.waitUntil(sweep(db,env));\n"
  <> " }\n};\n"
  <> case mcp.enabled(app) {
    True ->
      "export const AppSystem=appSystem({database,observe,issueSession,revokeParty,resolveSession,run,grantSubjects,issueGrant,refreshGrant,revokeGrant,mcpEntries});\n"
    False ->
      "export const AppSystem=appSystem({database,observe,issueSession,revokeParty,resolveSession,run});\n"
  }
  // Live-signal Durable Object (used only by apps configured with `YUMEMI_LIVE` and DO migrations).
  <> "export { YumemiLive } from '"
  <> framework
  <> "worker.mjs';\n"
  <> string.concat(objects)
  <> system.workers_exports(app)
}

// ── attached ────────────────────────────────────────────────────────────────

/// Table of non-Service HTTP endpoints (`server.attached`), emitted from the same declaration as face `api.gleam`.
fn attached_text(app: App, input: String) -> String {
  js_header("server.attached", input)
  <> "export const attached=[\n"
  <> string.concat(
    list.map(app.attached, fn(route) {
      " {name:"
      <> quoted(naming.snake(route.name))
      <> ",method:"
      <> quoted(route.method)
      <> ",path:"
      <> quoted(route.path)
      <> ",who:"
      <> quoted(route.who)
      <> "},\n"
    }),
  )
  <> "];\n"
}

// ── operations / entry ──────────────────────────────────────────────────────

/// FFI exports for connectors, verbs, reads, and reverse `with` root child lists.
fn operations_text(app: App, input: String) -> String {
  let children =
    app.reverse_arrows
    |> list.filter_map(fn(arrow) {
      case string.split(arrow.name, "To") {
        [_, plural] -> Ok(naming.snake(plural))
        _ -> Error(Nil)
      }
    })
    |> list.unique
    |> list.sort(string.compare)
  js_header("verb / reads / connector operations", input)
  <> "export { stage, read, read_of, call, enqueue } from '"
  <> framework
  <> "operations.mjs';\n"
  // Invoked by `new_<entity>()` in `src/gen/key.gleam` (omitted when no Entity uses a `Uuid` key).
  <> case list.any(keyed_entities(app), fn(item) { item.3 }) {
    True -> "export { new_id } from '" <> framework <> "operations.mjs';\n"
    False -> ""
  }
  <> string.concat(
    list.map(children, fn(child) {
      "export const root"
      <> naming.pascal(child)
      <> " = root => root."
      <> child
      <> " ?? [];\n"
    }),
  )
}

fn auth_text(input: String) -> String {
  gleam_header("framework session contract", input)
  <> "import yumemi/io.{type Promise}\n\n"
  <> "pub type Database\n\n"
  <> "pub type Resolved\n\n"
  <> "@external(javascript, \"../runtime.mjs\", \"resolveSession\")\n"
  <> "pub fn resolve(database: Database, id: String, at: String) -> Promise(Resolved)\n"
}

fn queue_entry_text(input: String) -> String {
  gleam_header("service commit continuations / framework outbox", input)
  <> "import yumemi/io.{type Context, type Promise}\n"
  <> "import yumemi/step.{type Committed, type Outcome, type Step}\n\n"
  <> "pub fn resume(\n  continuation: Step(out, err, Committed),\n  context: Context,\n) -> Promise(Outcome(out, err)) {\n  step.resume(continuation, context)\n}\n"
}

fn system_text(input: String) -> String {
  gleam_header("framework session / credential_floor contract", input)
  <> "import yumemi/io.{type Promise}\n"
  <> "import gen/entry/auth.{type Database}\n\n"
  <> "pub type Issued\n\n"
  <> "@external(javascript, \"../runtime.mjs\", \"issueSession\")\n"
  <> "pub fn session(\n  database: Database,\n  party: String,\n  expires_at: String,\n  credential_version: Int,\n) -> Promise(Issued)\n\n"
  <> "@external(javascript, \"../runtime.mjs\", \"revokeParty\")\n"
  <> "pub fn revoke(database: Database, party: String, floor: Int) -> Promise(Int)\n"
}

// connector ─────────────────────────────────────────────────────────────

/// Gleam bindings for `server.connectors` ports; operations use framework `call`/`enqueue`, and app JS resolves from `src/`.
fn connector_files(app: App, input: String) -> List(File) {
  list.map(app.server.connectors, fn(found) {
    File(
      path: "src/gen/connector/" <> found.name <> ".gleam",
      text: gleam_header("server.connectors." <> found.name, input)
        <> connector_text(found),
    )
  })
}

fn connector_text(found: model.Connector) -> String {
  let calls =
    list.any(found.ports, fn(port) {
      case port {
        model.CallPort(..)
        | model.SendPort(..)
        | model.SystemPort(..)
        | model.AuthCallPort(..) -> True
        _ -> False
      }
    })
  let enqueues =
    list.any(found.ports, fn(port) {
      case port {
        model.EnqueuePort(..) -> True
        _ -> False
      }
    })
  let stages =
    list.any(found.ports, fn(port) {
      case port {
        model.AuthTaskPort(..) -> True
        _ -> False
      }
    })
  let context =
    list.any(found.ports, fn(port) {
      case port {
        model.PurePort(..) -> False
        _ -> True
      }
    })
  let uses_dict =
    list.any(found.ports, fn(port) {
      case port {
        model.AuthCallPort(method: model.AuthNames, ..)
        | model.AuthCallPort(method: model.AuthClientNames, ..) -> True
        _ -> False
      }
    })
  let uses_option =
    list.any(found.ports, fn(port) {
      case port {
        model.AuthCallPort(method: model.AuthPartyOf, ..)
        | model.AuthCallPort(method: model.AuthPartyInfo, ..)
        | model.AuthCallPort(method: model.AuthCheckSiteKey, ..) -> True
        _ -> False
      }
    })
  let uses_auth =
    list.any(found.ports, fn(port) {
      case port {
        model.AuthCallPort(method: model.AuthNames, ..)
        | model.AuthCallPort(method: model.AuthClientNames, ..)
        | model.AuthCallPort(method: model.AuthCheckSiteKey, ..) -> False
        model.AuthCallPort(..) -> True
        model.AuthTaskPort(method: model.AuthUnlink, ..) -> True
        _ -> False
      }
    })
  let uses_connector =
    list.any(found.ports, fn(port) {
      case port {
        model.PurePort(..) | model.AuthTaskPort(..) -> False
        _ -> True
      }
    })
  let uses_party =
    list.any(found.ports, fn(port) {
      case port {
        model.AuthCallPort(method: model.AuthVerification, ..)
        | model.AuthCallPort(method: model.AuthPartyInfo, ..)
        | model.AuthCallPort(method: model.AuthNames, ..)
        | model.AuthCallPort(method: model.AuthReissue, ..)
        | model.AuthCallPort(method: model.AuthMail, ..)
        | model.AuthCallPort(method: model.AuthCheckStart, ..)
        | model.AuthCallPort(method: model.AuthCheckFinish, ..)
        | model.AuthCallPort(method: model.AuthEraseCall, ..)
        | model.AuthCallPort(method: model.AuthDropCall, ..)
        | model.AuthCallPort(method: model.AuthDisableCall, ..)
        | model.AuthTaskPort(method: model.AuthErase, ..)
        | model.AuthTaskPort(method: model.AuthDrop, ..)
        | model.AuthTaskPort(method: model.AuthDisable, ..)
        | model.AuthTaskPort(method: model.AuthUnlink, ..) -> True
        _ -> False
      }
    })
  let head =
    list.flatten([
      case uses_dict {
        True -> ["import gleam/dict.{type Dict}"]
        False -> []
      },
      case uses_option {
        True -> ["import gleam/option.{type Option}"]
        False -> []
      },
      case uses_auth {
        True -> ["import yumemi_auth as auth"]
        False -> []
      },
      case uses_connector {
        True -> ["import yumemi/connector"]
        False -> []
      },
      case context {
        True -> ["import yumemi/io.{type Context, type Promise}"]
        False -> []
      },
      case uses_party {
        True -> ["import yumemi/party.{type PartyId}"]
        False -> []
      },
      case stages {
        True -> ["import yumemi/verb"]
        False -> []
      },
    ])
  let call_port = case calls {
    True -> [
      "@external(javascript, \"../operations_ffi.mjs\", \"call\")\nfn call(ctx: Context, name: String, input: a) -> Promise(b)",
    ]
    False -> []
  }
  let enqueue_port = case enqueues {
    True -> [
      "@external(javascript, \"../operations_ffi.mjs\", \"enqueue\")\nfn enqueue(ctx: Context, name: String, input: a) -> Promise(Nil)",
    ]
    False -> []
  }
  let stage_port = case stages {
    True -> [
      "@external(javascript, \"../operations_ffi.mjs\", \"stage\")\nfn stage(ctx: Context, name: String, input: a) -> Promise(Nil)",
    ]
    False -> []
  }
  let ports = list.map(found.ports, port_text)
  string.join(
    list.flatten([
      case head {
        [] -> []
        _ -> [string.join(head, "\n")]
      },
      call_port,
      enqueue_port,
      stage_port,
      ports,
    ]),
    "\n\n",
  )
  <> "\n"
}

fn auth_call_port_text(name: String, method: model.AuthCallKind) -> String {
  case method {
    model.AuthVerification ->
      "pub fn "
      <> name
      <> "(party: PartyId) -> connector.Read(auth.Verification) {\n  connector.read(fn(ctx) { call(ctx, \"auth:verification\", party) })\n}"
    model.AuthPartyOf ->
      "pub fn "
      <> name
      <> "(lookup: auth.PartyLookup) -> connector.Read(Option(auth.Account)) {\n  connector.read(fn(ctx) { call(ctx, \"auth:party_of\", lookup) })\n}"
    model.AuthPartyInfo ->
      "pub fn "
      <> name
      <> "(party: PartyId) -> connector.Read(Option(auth.PartyInfo)) {\n  connector.read(fn(ctx) { call(ctx, \"auth:party_info\", party) })\n}"
    model.AuthNames ->
      "pub fn "
      <> name
      <> "(parties: List(PartyId)) -> connector.Read(Dict(String, String)) {\n  connector.read(fn(ctx) { call(ctx, \"auth:names\", parties) })\n}"
    model.AuthClientNames ->
      "pub fn "
      <> name
      <> "(clients: List(String)) -> connector.Read(Dict(String, String)) {\n  connector.read(fn(ctx) { call(ctx, \"auth:client_names\", clients) })\n}"
    model.AuthCheckSiteKey ->
      "pub fn "
      <> name
      <> "() -> connector.Read(Option(String)) {\n  connector.read(fn(ctx) { call(ctx, \"auth:check_site_key\", Nil) })\n}"
    model.AuthInvite ->
      "pub fn "
      <> name
      <> "(email: String) -> connector.Read(auth.Invitation) {\n  connector.read(fn(ctx) { call(ctx, \"auth:invite\", email) })\n}"
    model.AuthReissue ->
      "pub fn "
      <> name
      <> "(party: PartyId, email: String) -> connector.Read(auth.Invitation) {\n  connector.read(fn(ctx) { call(ctx, \"auth:reissue\", #(party, email)) })\n}"
    model.AuthMail ->
      "pub fn "
      <> name
      <> "(\n  party: PartyId,\n  kind: auth.MailKind,\n  subject: String,\n  text: String,\n) -> connector.Read(auth.MailResult) {\n  connector.read(fn(ctx) {\n    call(ctx, \"auth:mail\", #(party, kind, subject, text))\n  })\n}"
    model.AuthCheckStart ->
      "pub fn "
      <> name
      <> "(\n  party: PartyId,\n  phone: String,\n  recaptcha: String,\n  context: String,\n) -> connector.Read(auth.CheckStart) {\n  connector.read(fn(ctx) {\n    call(ctx, \"auth:check_start\", #(party, phone, recaptcha, context))\n  })\n}"
    model.AuthCheckFinish ->
      "pub fn "
      <> name
      <> "(\n  party: PartyId,\n  ticket: String,\n  code: String,\n  context: String,\n) -> connector.Read(auth.CheckFinish) {\n  connector.read(fn(ctx) {\n    call(ctx, \"auth:check_finish\", #(party, ticket, code, context))\n  })\n}"
    model.AuthExchangeToken ->
      "pub fn "
      <> name
      <> "(resource: String) -> connector.Read(auth.ExchangeResult) {\n  connector.read(fn(ctx) { call(ctx, \"auth:token\", resource) })\n}"
    model.AuthEraseCall ->
      "pub fn "
      <> name
      <> "(party: PartyId) -> connector.Read(auth.EraseResult) {\n  connector.read(fn(ctx) { call(ctx, \"auth:erase\", party) })\n}"
    model.AuthDropCall ->
      "pub fn "
      <> name
      <> "(party: PartyId) -> connector.Read(auth.DropResult) {\n  connector.read(fn(ctx) { call(ctx, \"auth:drop\", party) })\n}"
    model.AuthDisableCall ->
      "pub fn "
      <> name
      <> "(party: PartyId) -> connector.Read(auth.DisableResult) {\n  connector.read(fn(ctx) { call(ctx, \"auth:disable\", party) })\n}"
  }
}

fn auth_task_port_text(name: String, method: model.AuthTaskKind) -> String {
  case method {
    model.AuthErase ->
      "pub fn "
      <> name
      <> "(party: PartyId) -> verb.Verb(Nil) {\n  verb.staged(fn(ctx) { stage(ctx, \"auth_task:erase\", party) })\n}"
    model.AuthDrop ->
      "pub fn "
      <> name
      <> "(party: PartyId) -> verb.Verb(Nil) {\n  verb.staged(fn(ctx) { stage(ctx, \"auth_task:drop\", party) })\n}"
    model.AuthDisable ->
      "pub fn "
      <> name
      <> "(party: PartyId) -> verb.Verb(Nil) {\n  verb.staged(fn(ctx) { stage(ctx, \"auth_task:disable\", party) })\n}"
    model.AuthUnlink ->
      "pub fn "
      <> name
      <> "(\n  party: PartyId,\n  provider: auth.Provider,\n) -> verb.Verb(Nil) {\n  verb.staged(fn(ctx) { stage(ctx, \"auth_task:unlink\", #(party, provider)) })\n}"
    model.AuthProofRevoke ->
      "pub fn "
      <> name
      <> "(grant_id: String) -> verb.Verb(Nil) {\n  verb.staged(fn(ctx) { stage(ctx, \"auth_task:proof_revoke\", grant_id) })\n}"
  }
}

fn port_text(port: model.ConnectorPort) -> String {
  case port {
    model.CallPort(name: name, op: op) ->
      "pub fn "
      <> name
      <> "(input: a) -> connector.Read(b) {\n  connector.read(fn(ctx) { call(ctx, \""
      <> op
      <> "\", input) })\n}"
    model.SendPort(name: name, op: op) ->
      "pub fn "
      <> name
      <> "(input: a) -> connector.Write(Nil) {\n  connector.write(fn(ctx) { call(ctx, \""
      <> op
      <> "\", input) })\n}"
    model.EnqueuePort(name: name, kind: kind) ->
      "pub fn "
      <> name
      <> "(input: a) -> connector.Write(Nil) {\n  connector.write(fn(ctx) { enqueue(ctx, \""
      <> kind
      <> "\", input) })\n}"
    model.FetchPort(name: name, module: module, js: js, arity: arity) -> {
      let names = port_arguments(arity)
      "@external(javascript, \"../../"
      <> gear.import_path(module)
      <> ".mjs\", \""
      <> js
      <> "\")\nfn "
      <> name
      <> "_raw(ctx: Context"
      <> string.concat(
        list.map(names, fn(item) { ", " <> item <> ": " <> item }),
      )
      <> ") -> Promise(r)\n\npub fn "
      <> name
      <> "("
      <> string.join(list.map(names, fn(item) { item <> ": " <> item }), ", ")
      <> ") -> connector.Read(r) {\n  connector.read(fn(ctx) { "
      <> name
      <> "_raw(ctx"
      <> string.concat(list.map(names, fn(item) { ", " <> item }))
      <> ") })\n}"
    }
    model.PurePort(name: name, module: module, js: js, arity: arity) -> {
      let names = port_arguments(arity)
      "@external(javascript, \"../../"
      <> gear.import_path(module)
      <> ".mjs\", \""
      <> js
      <> "\")\npub fn "
      <> name
      <> "("
      <> string.join(list.map(names, fn(item) { item <> ": " <> item }), ", ")
      <> ") -> r"
    }
    // System call port mapped to `system:<entry>/<op>` in the runtime connectors table.
    model.SystemPort(name: name, system: target, method: method) ->
      system.port_text(name, target, method)
    model.AuthCallPort(name: name, method: method) ->
      auth_call_port_text(name, method)
    model.AuthTaskPort(name: name, method: method) ->
      auth_task_port_text(name, method)
  }
}

fn port_arguments(arity: Int) -> List(String) {
  case arity <= 0 {
    True -> []
    False ->
      list.append(port_arguments(arity - 1), ["a" <> int.to_string(arity)])
  }
}
