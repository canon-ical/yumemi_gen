//// Code generation for pre-dispatch entry hooks (`server.before`). Returns generated text only;
//// file placement belongs to `back` (Workers shell `shell.mjs` and Lambda shell `shell.lambda.mjs`).
//// The runtime implementation is `front` in framework `server/before.mjs`.
////
//// The shell imports each app-provided hook function in declaration order (camelCase of the
//// hook name, aliased as `before<n>`) and passes `front([[name, fn], ..])` to `handlers` and
//// `lambdaApp`. Both shells run `front` after health/system endpoints and before dispatch.
//// Apps that do not declare `before` are completely unchanged and their JS files are not read.
////
//// Article 74 — Entry before-hooks (exit 4): a hook in `before` is missing from `hooks`, or the
//// same hook is listed twice.
//// Article 75 — Entry before-hook modules: `src/<module>.mjs` is missing (exit 3), or does not
//// export the camelCase function name (exit 4, same mapping as cron hooks). Files containing an
//// unresolvable `export * from '<package>'` are not rejected when the name cannot be found, to
//// avoid false positives on valid exports.

import gleam/int
import gleam/list
import gleam/result
import gleam/string
import yumemi_gen/internal/gear
import yumemi_gen/internal/model.{type App}
import yumemi_gen/internal/naming
import yumemi_gen/internal/stop.{type Note, Note}

const framework = "../../yumemi/yumemi/server/"

/// Returns `(exists, exported_names, has_unresolvable_star_export)`.
@external(javascript, "./before_ffi.mjs", "module_exports")
fn module_exports(
  app_dir: String,
  module: String,
) -> #(Bool, List(String), Bool)

/// Whether any `before` hook is declared.
pub fn declared(app: App) -> Bool {
  app.server.before != []
}

/// JS export name for a hook (camelCase of the `hooks` entry name, same rule as cron hooks).
pub fn function_name(hook: String) -> String {
  case string.split(hook, "_") {
    [] -> hook
    [first, ..rest] -> first <> string.concat(list.map(rest, naming.pascal))
  }
}

fn module_of(app: App, hook: String) -> Result(String, Nil) {
  list.find(app.server.hooks, fn(found) { found.name == hook })
  |> result.map(fn(found) { found.module })
}

/// Shell imports and `handlers`/`lambdaApp` option snippet (`,before:front([..])`). Empty when undeclared.
pub fn shell_text(app: App) -> #(String, String) {
  case declared(app) {
    False -> #("", "")
    True -> {
      let rows =
        list.index_map(app.server.before, fn(hook, index) { #(hook, index) })
      #(
        "import { front } from '"
          <> framework
          <> "before.mjs';\n"
          <> string.concat(
          list.map(rows, fn(row) {
            let #(hook, index) = row
            "import { "
            <> function_name(hook)
            <> " as before"
            <> int.to_string(index)
            <> " } from '../"
            <> gear.import_path(result.unwrap(module_of(app, hook), ""))
            <> ".mjs';\n"
          }),
        ),
        ",before:front(["
          <> string.join(
          list.map(rows, fn(row) {
            let #(hook, index) = row
            "['" <> hook <> "',before" <> int.to_string(index) <> "]"
          }),
          ",",
        )
          <> "])",
      )
    }
  }
}

// ── Articles 74 & 75 ─────────────────────────────────────────────────────────

/// Validates Articles 74 and 75. Reads app-provided hook files under `app_dir` (skipped when undeclared).
pub fn notes(app: App, app_dir: String) -> List(Note) {
  let hooks = app.server.before
  let doubled =
    list.filter(list.unique(hooks), fn(hook) {
      list.length(list.filter(hooks, fn(other) { other == hook })) > 1
    })
    |> list.map(fn(hook) {
      Note(
        class: stop.Conflict,
        text: "server.gleam: before lists \""
          <> hook
          <> "\" twice (article 74) — a step is called once",
      )
    })
  let stars =
    list.unique(hooks)
    |> list.flat_map(fn(hook) {
      case module_of(app, hook) {
        Error(_) -> [
          Note(
            class: stop.Conflict,
            text: "server.gleam: before \""
              <> hook
              <> "\" is not in hooks (article 74) — declare the ★ function in hooks with Hook(name:, module:)",
          ),
        ]
        Ok(module) -> star_notes(app_dir, hook, module)
      }
    })
  list.append(doubled, stars)
}

fn star_notes(app_dir: String, hook: String, module: String) -> List(Note) {
  // `"<gear>:<path>"` resolves to the gear's `src/<path>.mjs`. Unknown gears are caught by Article 53, so skip here.
  case gear.reference(module) {
    Error(_) ->
      exported_notes(app_dir, hook, module, "src/" <> module <> ".mjs")
    Ok(#(name, path)) ->
      case gear.gear_dir(app_dir, name) {
        Ok(dir) ->
          exported_notes(dir, hook, path, name <> "/src/" <> path <> ".mjs")
        Error(_) -> []
      }
  }
}

fn exported_notes(
  app_dir: String,
  hook: String,
  module: String,
  file: String,
) -> List(Note) {
  let name = function_name(hook)
  case module_exports(app_dir, module) {
    #(False, _, _) -> [
      Note(
        class: stop.Missing,
        text: "server.gleam: before \""
          <> hook
          <> "\": the module file "
          <> file
          <> " does not exist (article 75)",
      ),
    ]
    #(True, names, open) ->
      case list.contains(names, name), open {
        True, _ | False, True -> []
        False, False -> [
          Note(
            class: stop.Conflict,
            text: "server.gleam: before \""
              <> hook
              <> "\": "
              <> file
              <> " does not export the function "
              <> name
              <> " (article 75)"
              <> case names {
              [] -> ""
              _ -> " — it exports " <> string.join(names, ", ")
            },
          ),
        ]
      }
  }
}
