//// Gear validation rules (articles 53-57, 85, and 86) and shell wiring helpers.
////
//// A gear is a local or git Gleam package declaring `[yumemi] gear = true` in `gleam.toml`,
//// discovered from the app's lockfile (or path dependency closure when no lockfile exists).
//// Unreadable packages fail closed because the generator cannot tell whether they are gears
//// (Hex packages and `yumemi` before `gleam deps download` are exempt; Hex gears are rejected
//// once downloaded). Apps without gears emit no diagnostics.
////
//// | Article | Rejects | exit |
//// |---|---|---|
//// | 53 | Hex-sourced gear or unreadable package in app lockfile | 4 |
//// | 54 | `pub const service`, `collection`, or `allow` inside a gear module | 4 |
//// | 55 | Gear targets/modules fail to cover app targets, Workers APIs without `targets`, malformed target tables, or invalid Durable Object declarations | 4 (3 if missing module file) |
//// | 56 | Gear JS / `@external` imports outside the gear, `yumemi/server/target.mjs`, or allowlist; out-of-target APIs; disallowed env reads (also scans non-gear local/git deps imported by the gear) | 4 |
//// | 57 | String literal arguments passed to `x.secret("...")` / `x.vars("...")` | 4 |
//// | 85 | Invalid or missing `"<gear>:<path>"` reference (exit 3), shared hook/fetch/pure pointing at a single-target module, or colliding Durable Object class/adapter names | 4 |
//// | 86 | Target-specific module file (or its `@external` FFI) imported by a file with a different target scope | 4 |
////
//// Shell wiring: `"<gear>:<path>"` in `Hook`/`Fetch`/`Pure` resolves to `'../../<gear>/<path>.mjs'`.
//// Target-specific gear modules are imported only by the matching shell (`shell.mjs` for Workers,
//// `shell.lambda.mjs` for Lambda). Durable Objects declared under `[yumemi.targets.workers]` as
//// `durable_objects = [{ class, adapter, methods }]` are wrapped with `durableObject` and exported
//// only from `shell.mjs` when Workers is enabled; bindings and wrangler config remain app-managed.
////
//// Lexical scanning (`scan`, `workers_parts`) inspects source text directly and does not track
//// aliasing (`const b = env.X; b.get()`). App override warnings reuse `workers_parts`.
////
//// `yumemi gear check` (`gear_check`) runs target-independent checks (articles 54, 56, 57,
//// target syntax in article 55, and article 53 on the gear's own lockfile).

import argv

import glance
import gleam/int
import gleam/io
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import yumemi_gen/internal/kit/lock
import yumemi_gen/internal/model.{type App}
import yumemi_gen/internal/naming
import yumemi_gen/internal/source
import yumemi_gen/internal/stop.{type Note, Note}

@external(javascript, "./gear_ffi.mjs", "scan_js")
fn scan_js(text: String) -> List(#(Int, String, String))

@external(javascript, "./gear_ffi.mjs", "workers_parts")
fn scan_workers(text: String) -> List(#(Int, String))

@external(javascript, "./gear_ffi.mjs", "gleam_externals")
fn gleam_externals(text: String) -> List(#(Int, String))

@external(javascript, "./gear_ffi.mjs", "line_of_byte")
fn line_of_byte(text: String, offset: Int) -> Int

@external(javascript, "./gear_ffi.mjs", "js_files")
fn js_files(dir: String) -> List(String)

@external(javascript, "./gear_ffi.mjs", "read_text")
fn read_text(file: String) -> #(String, Bool)

@external(javascript, "./gear_ffi.mjs", "is_file")
fn is_file(file: String) -> Bool

@external(javascript, "./gear_ffi.mjs", "exported_names")
fn exported_names(text: String) -> List(String)

type Entry =
  #(
    String,
    String,
    String,
    Bool,
    Bool,
    List(String),
    List(#(String, String)),
    String,
    Bool,
    List(String),
    String,
    List(#(String, String, List(String))),
    List(String),
  )

@external(javascript, "./gear_ffi.mjs", "gear_entries")
fn gear_entries(dir: String) -> #(Bool, List(Entry))

@external(javascript, "./gear_ffi.mjs", "gear_self")
fn gear_self(dir: String) -> Result(Entry, String)

@external(javascript, "../gen_ffi.mjs", "absolute")
fn absolute(dir: String) -> String

@external(javascript, "../gen_ffi.mjs", "halt")
fn halt(code: Int) -> Nil

// ── Entrypoint (invoked by `yumemi gear check` inside a gear directory) ─────

pub fn main() {
  case argv.load().arguments {
    ["--gear", dir] -> {
      let dir = absolute(dir)
      let notes = gear_check(dir)
      io.println("Applied the gear articles: " <> dir)
      case notes {
        [] -> Nil
        _ -> io.println_error(stop.report(notes))
      }
      case stop.worst(notes) {
        0 -> Nil
        code -> {
          io.println_error("Exit code: " <> int.to_string(code))
          halt(code)
        }
      }
    }
    _ -> {
      io.println_error(
        "Usage: gleam run -m yumemi_gen/gear -- --gear <gear dir>",
      )
      halt(2)
    }
  }
}

// ── Scanning ────────────────────────────────────────────────────────────────

/// One lexical scan hit. `kind` is `"import"` (`text` is specifier or `"?"` if unreadable),
/// `"workers"` (Workers runtime API), `"env"` (`x.env.<name>`, `x.env[...]`, `process.env`),
/// or `"name"` (string literal argument to `secret(...)`/`vars(...)`).
pub type Finding {
  Finding(line: Int, kind: String, text: String)
}

/// Lexical scan of JS source (comments and string contents stripped before matching).
pub fn scan(text: String) -> List(Finding) {
  scan_js(text)
  |> list.map(fn(row) { Finding(line: row.0, kind: row.1, text: row.2) })
}

/// Returns only Workers API hits (including `cloudflare:*` imports) as `#(line, text)`. Reused for app override warnings.
pub fn workers_parts(text: String) -> List(#(Int, String)) {
  scan_workers(text)
}

// ── Reading ─────────────────────────────────────────────────────────────────

/// One package entry from the app lockfile along with its gear metadata.
pub type Package {
  Package(
    name: String,
    source: String,
    dir: String,
    /// `[yumemi] gear = true`
    gear: Bool,
    /// `[yumemi] targets = [..]` (`None` when omitted)
    targets: option.Option(List(String)),
    /// Per-target module path (`[yumemi.targets.<target>] module = "..."`)
    modules: List(#(String, String)),
    unreadable: String,
    toml_missing: Bool,
    /// Lockfile requirements (direct dependency names when inspecting the gear itself)
    requirements: List(String),
    /// Parse error message for `[yumemi.targets.<target>]` (article 55)
    targets_unreadable: String,
    /// Durable Objects declared under `[yumemi.targets.workers]` as `#(class, adapter, methods)`.
    /// Empty if any entry fails validation.
    objects: List(#(String, String, List(String))),
    /// Validation errors for `durable_objects` entries (article 55)
    object_problems: List(String),
  )
}

/// Reads app dependency packages (from the lockfile if present, otherwise path closure from `gleam.toml`).
pub fn packages(app_dir: String) -> #(Bool, List(Package)) {
  let #(present, entries) = gear_entries(app_dir)
  #(present, list.map(entries, package))
}

fn package(entry: Entry) -> Package {
  let #(
    name,
    source,
    dir,
    gear,
    declared,
    targets,
    modules,
    unreadable,
    toml_missing,
    requirements,
    targets_unreadable,
    objects,
    object_problems,
  ) = entry
  Package(
    name: name,
    source: source,
    dir: dir,
    gear: gear,
    targets: case declared {
      True -> Some(targets)
      False -> None
    },
    modules: modules,
    unreadable: unreadable,
    toml_missing: toml_missing,
    requirements: requirements,
    targets_unreadable: targets_unreadable,
    objects: objects,
    object_problems: object_problems,
  )
}

/// A package qualifies as a gear when marked with `gear = true`, sourced from `local` or `git`, and readable.
pub fn gears(app_dir: String) -> List(Package) {
  packages(app_dir).1
  |> list.filter(accepted)
}

fn accepted(package: Package) -> Bool {
  package.gear
  && package.unreadable == ""
  && package.targets_unreadable == ""
  && { package.source == "local" || package.source == "git" }
}

// ── Gear module references and shell wiring ─────────────────────────────────

/// Splits `"<gear>:<path>"` into `#(gear, path)`. Returns `Error` when no `:` is present (plain app-relative path).
pub fn reference(module: String) -> Result(#(String, String), Nil) {
  string.split_once(module, ":")
}

/// Resolves an extensionless import path relative to `src/`: `"<gear>:<path>"` maps to
/// `../<gear>/<path>` (yielding `'../../<gear>/<path>.mjs'` from `src/gen/`); plain paths pass through unchanged.
pub fn import_path(module: String) -> String {
  case reference(module) {
    Ok(#(gear, path)) -> "../" <> gear <> "/" <> path
    Error(_) -> module
  }
}

/// Directory of a recognized gear package (used to check `"<gear>:<path>"` existence).
pub fn gear_dir(app_dir: String, name: String) -> Result(String, Nil) {
  gears(app_dir)
  |> list.find(fn(package) { package.name == name })
  |> result.map(fn(package) { package.dir })
}

/// Target-specific gear modules to import in shells: `#(target, "<gear>/<path>")`, sorted by gear name.
/// Workers modules go into `shell.mjs`, Lambda modules into `shell.lambda.mjs`.
pub fn shell_modules(app: App, app_dir: String) -> List(#(String, String)) {
  let declared = app_targets(app)
  gears(app_dir)
  |> list.sort(fn(left, right) { string.compare(left.name, right.name) })
  |> list.flat_map(fn(package) {
    list.filter_map(package.modules, fn(row) {
      case list.contains(declared, row.0) {
        True -> Ok(#(row.0, package.name <> "/" <> row.1))
        False -> Error(Nil)
      }
    })
  })
}

/// Gear Durable Objects exported by the Workers shell (ordered by gear name, then declaration order).
/// Empty when Workers is not declared or no gear declares DOs; gears with invalid entries are skipped (article 55 reports them).
pub fn objects(app: App, app_dir: String) -> List(model.GearObject) {
  case list.contains(app_targets(app), "workers") {
    False -> []
    True ->
      gears(app_dir)
      |> list.sort(fn(left, right) { string.compare(left.name, right.name) })
      |> list.flat_map(fn(package) {
        case list.key_find(package.modules, "workers") {
          Error(_) -> []
          Ok(module) ->
            list.map(package.objects, fn(object) {
              let #(class, adapter, methods) = object
              model.GearObject(
                gear: package.name,
                module: module,
                class: class,
                adapter: adapter,
                methods: methods,
              )
            })
        }
      })
  }
}

/// Article 85: checks Durable Object class/adapter name collisions across gears and against
/// `YumemiLive`, `AppSystem`, and `systems` entrypoint classes (intra-gear collisions are checked by article 55).
fn object_conflicts(app: App, app_dir: String) -> List(Note) {
  case objects(app, app_dir) {
    [] -> []
    all -> {
      let reserved =
        list.append(
          [
            #(
              "AppSystem",
              "the shell's AppSystem (the entry of calls between apps)",
            ),
            #("YumemiLive", "the signal's YumemiLive (0.14)"),
          ],
          list.map(app.server.systems, fn(system) {
            #(
              naming.pascal(system.name),
              "the entry class of " <> system.name <> " in systems",
            )
          }),
        )
      let place = fn(object: model.GearObject) {
        object.gear <> "/gleam.toml: [yumemi.targets.workers] durable_objects"
      }
      let fix =
        "rename the class or adapter in the gear's gleam.toml so each is used once in the app, and match the class_name in the app's wrangler"
      let reserved_notes =
        list.flat_map(all, fn(object) {
          list.filter_map(
            [#("class", object.class), #("adapter", object.adapter)],
            fn(row) {
              case list.key_find(reserved, row.1) {
                Ok(owner) ->
                  Ok(conflict(
                    place(object)
                      <> ": the "
                      <> row.0
                      <> " \""
                      <> row.1
                      <> "\" collides with "
                      <> owner,
                    85,
                    "the shell exports " <> owner <> " under the same name",
                    fix,
                  ))
                Error(_) -> Error(Nil)
              }
            },
          )
        })
      let class_notes =
        all
        |> list.map(fn(object) { object.class })
        |> list.unique
        |> list.filter_map(fn(class) {
          let owners =
            list.filter(all, fn(object) { object.class == class })
            |> list.map(fn(object) { object.gear })
            |> list.unique
          case owners {
            [_, _, ..] ->
              Ok(conflict(
                "gears "
                  <> string.join(owners, ", ")
                  <> ": the durable_objects class \""
                  <> class
                  <> "\" appears in more than one gear",
                85,
                "the shell exports each class by its name, so a name can be written once",
                fix,
              ))
            _ -> Error(Nil)
          }
        })
      let adapter_notes =
        all
        |> list.map(fn(object) { object.adapter })
        |> list.unique
        |> list.filter_map(fn(adapter) {
          let sources =
            list.filter(all, fn(object) { object.adapter == adapter })
            |> list.map(fn(object) { object.gear <> "/" <> object.module })
            |> list.unique
          case sources {
            [_, _, ..] ->
              Ok(conflict(
                "the durable_objects adapter \""
                  <> adapter
                  <> "\" comes from different modules: "
                  <> string.join(sources, ", "),
                85,
                "the shell imports each adapter by its name, so one name cannot come from two modules",
                "rename the adapter the gear's Workers module exports, and match the adapter in the gear's gleam.toml",
              ))
            _ -> Error(Nil)
          }
        })
      let crossed_notes =
        list.filter_map(all, fn(object) {
          case
            list.find(all, fn(other) {
              other.gear != object.gear && other.adapter == object.class
            })
          {
            Ok(other) ->
              Ok(conflict(
                place(object)
                  <> ": the class \""
                  <> object.class
                  <> "\" has the name of an adapter of gear "
                  <> other.gear,
                85,
                "the shell imports adapters and exports classes, so they cannot share a name",
                fix,
              ))
            Error(_) -> Error(Nil)
          }
        })
      list.flatten([reserved_notes, class_notes, adapter_notes, crossed_notes])
    }
  }
}

/// Articles 53 and 85: validates `"<gear>:<path>"` references in `Hook`, `Fetch`, and `Pure`.
/// Because these modules are imported by shared runtime files, a target-specific module may only
/// be referenced when the app targets that single target. Gear DOs are declared in the gear's `gleam.toml`.
fn reference_notes(app: App, app_dir: String) -> List(Note) {
  let rows =
    list.flatten([
      list.map(app.server.hooks, fn(hook) {
        #("Hook(name: \"" <> hook.name <> "\") in hooks", hook.module)
      }),
      list.flat_map(app.server.connectors, fn(connector) {
        list.filter_map(connector.ports, fn(port) {
          case port {
            model.FetchPort(name: name, module: module, ..) ->
              Ok(#(
                "Fetch(name: \""
                  <> name
                  <> "\") of "
                  <> connector.name
                  <> " in connectors",
                module,
              ))
            model.PurePort(name: name, module: module, ..) ->
              Ok(#(
                "Pure(name: \""
                  <> name
                  <> "\") of "
                  <> connector.name
                  <> " in connectors",
                module,
              ))
            _ -> Error(Nil)
          }
        })
      }),
    ])
    |> list.filter(fn(row) { result.is_ok(reference(row.1)) })
  case rows {
    [] -> []
    _ -> {
      let all = packages(app_dir).1
      let declared = app_targets(app)
      list.flat_map(rows, fn(row) {
        let #(slot, module) = row
        let assert Ok(#(name, path)) = reference(module)
        let place = "server.gleam: the module \"" <> module <> "\" of " <> slot
        case list.find(all, fn(package) { package.name == name }) {
          // Packages marked as gears but disallowed (Hex, unreadable) are rejected by articles 53/55 on the package side.
          Ok(package) if package.gear ->
            case accepted(package) {
              True -> module_reference_notes(place, package, path, declared)
              False -> []
            }
          _ -> [
            conflict(
              place <> ": " <> name <> " is not a gear in the app's lock",
              53,
              "\"<gear>:<path>\" points at a module of a gear ([yumemi] gear = true) in the app's lock",
              "add the gear to [dependencies] in gleam.toml by path or git, run gleam deps download and generate again (for a module in the app's src/, write it without :)",
            ),
          ]
        }
      })
    }
  }
}

fn module_reference_notes(
  place: String,
  package: Package,
  path: String,
  declared: List(String),
) -> List(Note) {
  let base = package.dir <> "/src/" <> path
  let owner =
    list.filter_map(package.modules, fn(row) {
      case row.1 == path {
        True -> Ok(row.0)
        False -> Error(Nil)
      }
    })
  case
    valid_module(path),
    is_file(base <> ".mjs") || is_file(base <> ".gleam"),
    owner
  {
    False, _, _ -> [
      conflict(
        place <> ": cannot read the path",
        85,
        "the path in \"<gear>:<path>\" is a path from the gear's src/",
        "write the path from the gear's src/ without an extension (for example \""
          <> package.name
          <> ":egress\")",
      ),
    ]
    True, False, _ -> [
      Note(
        class: stop.Missing,
        text: place
          <> ": no file "
          <> package.name
          <> "/src/"
          <> path
          <> ".mjs (and no .gleam) (article 85) — put the file in the gear, or fix the module path",
      ),
    ]
    True, True, [target] if declared != [target] -> [
      conflict(
        place
          <> ": it is the "
          <> label(target)
          <> " module of gear "
          <> package.name,
        85,
        "the modules of Hook, Fetch and Pure are loaded from files both shells import, so pointing at the "
          <> label(target)
          <> " module puts "
          <> label(target)
          <> " parts into the "
          <> string.join(
          list.map(list.filter(declared, fn(other) { other != target }), label),
          " and ",
        )
          <> " shell",
        "the shell imports a per-target module, so the app does not point at it; point at a shared module of the gear and write the per-target differences inside the gear (the per-target module hands its implementation to the shared file)",
      ),
    ]
    _, _, _ -> []
  }
}

// ── Validation rules ────────────────────────────────────────────────────────

/// Declared targets of the app and whether they were explicitly written (defaults to `["workers"]`).
type Cover {
  Cover(declared: List(String), written: Bool)
}

/// Validates articles 53-57, 85, and 86 for all gears in `app_dir`'s lockfile and any `"<gear>:<path>"` references.
/// Returns `[]` for apps that do not use gears.
pub fn notes(app: App, app_dir: String) -> List(Note) {
  list.flatten([
    check_targets(
      app_dir,
      option.map(app.server.targets, fn(_) { app_targets(app) }),
    ),
    reference_notes(app, app_dir),
    object_conflicts(app, app_dir),
  ])
}

/// Validates articles 53-57 against the app's declared targets (`"workers"` / `"lambda"`).
pub fn check(app_dir: String, declared: List(String)) -> List(Note) {
  check_targets(app_dir, Some(declared))
}

/// Variant of `check` distinguishing omitted targets (`None`, treated as `["workers"]` for article 55 messages).
pub fn check_targets(
  app_dir: String,
  declared: option.Option(List(String)),
) -> List(Note) {
  app_check(
    app_dir,
    Some(case declared {
      Some(declared) -> Cover(declared, True)
      None -> Cover(["workers"], False)
    }),
  )
}

/// `yumemi gear check` entrypoint: runs target-independent checks (articles 54, 56, 57, target
/// syntax in article 55, article 53 on the gear's lockfile, and article 56 on imported non-gear local/git packages).
pub fn gear_check(dir: String) -> List(Note) {
  case gear_self(dir) {
    Ok(entry) -> self_check(dir, package(entry))
    // Could not write temporary directory (environment failure, not a gear error; report with exit 4 without an article number).
    Error(reason) -> [
      Note(
        class: stop.Conflict,
        text: "cannot write a temporary dir ("
          <> reason
          <> ") — gear check reads the gear's gleam.toml from a stand-in package in the OS's temporary dir; point TMPDIR at a writable dir and run it again",
      ),
    ]
  }
}

fn self_check(dir: String, self: Package) -> List(Note) {
  case self.unreadable, self.gear {
    "", True -> {
      let #(present, all) = packages(dir)
      list.append(
        gear_notes(self, all, None),
        list.flat_map(all, package_notes(lock_file(present), all, _, None)),
      )
    }
    "", False -> [
      Note(
        class: stop.Missing,
        text: "gleam.toml: "
          <> self.name
          <> " has no [yumemi] gear = true (not a gear) — if it is a gear, write gear = true in [yumemi] of gleam.toml",
      ),
    ]
    reason, _ ->
      case self.toml_missing {
        True -> [
          Note(
            class: stop.Missing,
            text: "no gleam.toml (" <> reason <> ") — run it in the gear's dir",
          ),
        ]
        False -> [
          conflict(
            "cannot read gleam.toml (" <> reason <> ")",
            53,
            "a package that cannot be read cannot be told apart from a gear, so it stops",
            "keep gleam.toml in a form gleam can read",
          ),
        ]
      }
  }
}

fn lock_file(present: Bool) -> String {
  case present {
    True -> "manifest.toml"
    False -> "gleam.toml (no lock)"
  }
}

fn app_check(app_dir: String, cover: option.Option(Cover)) -> List(Note) {
  let #(present, all) = packages(app_dir)
  list.flat_map(all, package_notes(lock_file(present), all, _, cover))
}

/// Runs articles 53-57 on one lockfile package. `cover` is the app's targets (`None` skips coverage checks during `gear check`).
fn package_notes(
  file: String,
  all: List(Package),
  package: Package,
  cover: option.Option(Cover),
) -> List(Note) {
  {
    // Hex packages and `yumemi` are classified as non-gears even without `gleam.toml` (before `gleam deps download`).
    let by_name =
      package.source == "hex"
      || {
        list.contains(lock.framework_packages, package.name)
        && package.source == "local"
      }
    case
      package.unreadable != "" && !{ package.toml_missing && by_name },
      package.gear
    {
      True, _ -> [unreadable_note(file, package)]
      False, False -> []
      False, True ->
        case package.source {
          "local" | "git" -> gear_notes(package, all, cover)
          _ -> [
            conflict(
              file
                <> ": gear "
                <> package.name
                <> " comes from "
                <> package.source,
              53,
              "a gear never comes from Hex",
              "clone it into your place and add it by path or by your own git ("
                <> package.name
                <> " = { path = \"…\" } or { git = \"…\", ref = \"…\" } in [dependencies] of gleam.toml)",
            ),
          ]
        }
    }
  }
}

fn unreadable_note(file: String, package: Package) -> Note {
  conflict(
    file
      <> ": "
      <> case package.name {
      "" -> "lock"
      name -> name
    }
      <> ": cannot read it ("
      <> package.unreadable
      <> ")",
    53,
    "a package that cannot be read cannot be told apart from a gear, so it stops",
    case package.toml_missing {
      True ->
        "run gleam deps download in the dir with manifest.toml and generate again"
      False ->
        "keep the lock and gleam.toml in a form gleam can read, and write a gear's targets with [yumemi] targets or [yumemi.targets.<target>] module"
    },
  )
}

/// App's declared targets (`"workers"` / `"lambda"`), defaulting to `["workers"]`.
pub fn app_targets(app: App) -> List(String) {
  case app.server.targets {
    None -> ["workers"]
    Some(targets) ->
      list.map(targets, fn(target) {
        case target {
          model.WorkersTarget -> "workers"
          model.LambdaTarget(..) -> "lambda"
        }
      })
      |> list.unique
  }
}

fn label(target: String) -> String {
  case target {
    "workers" -> "Workers"
    "lambda" -> "Lambda"
    other -> other
  }
}

fn gear_notes(
  package: Package,
  all: List(Package),
  cover: option.Option(Cover),
) -> List(Note) {
  case package.targets_unreadable {
    "" -> {
      let #(target_notes, supported, modules) = target_notes(package)
      let #(graph, unresolved) = case modules {
        [] -> #([], [])
        _ -> package_graph(package)
      }
      let ranges = module_ranges(modules, graph)
      list.flatten([
        target_notes,
        case target_notes, cover {
          [], Some(cover) -> cover_notes(package, supported, cover)
          _, _ -> []
        },
        const_notes(package),
        object_notes(package, modules),
        script_notes(package, supported, ranges),
        // Single-target gears only enter that target's shell, so skip cross-target import tracing.
        case supported {
          Some([_]) -> []
          _ -> graph_notes(package, graph, ranges, unresolved)
        },
        helper_notes(package, all, supported),
      ])
    }
    // Skip scanning when target tables are malformed (fix article 55 first).
    reason -> [
      conflict(
        package.name <> "/gleam.toml: " <> reason,
        55,
        "a gear's targets are written with [yumemi] targets or [yumemi.targets.<target>] module",
        "write only the line module = \"<path>\" in a [yumemi.targets.<target>] table (the Workers table may also hold durable_objects; the targets are workers and lambda)",
      ),
      ..const_notes(package)
    ]
  }
}

/// Article 55: validates Durable Object entry shape (`object_problems`) and verifies that each
/// adapter is explicitly exported (`export class`, `export const`, `export { ... }`; `export *` is not followed)
/// by the `[yumemi.targets.workers]` module. Skipped if the module file itself is missing.
fn object_notes(
  package: Package,
  files: List(#(String, String)),
) -> List(Note) {
  let toml = package.name <> "/gleam.toml"
  let form =
    "durable_objects = [{ class = \"<exported name>\", adapter = \"<class in the Workers module>\", methods = [\"<RPC method>\"] }]"
  let shape =
    list.map(package.object_problems, fn(problem) {
      conflict(
        toml <> ": " <> problem,
        55,
        "a gear's Durable Objects are written in [yumemi.targets.workers] as items with 3 keys (class, adapter and methods)",
        "rewrite it as " <> form,
      )
    })
  let place = case package.objects, list.key_find(files, "workers") {
    [_, ..], Ok(file) -> {
      let #(text, _) = read_text(package.dir <> "/src/" <> file)
      let names = exported_names(text)
      list.filter_map(package.objects, fn(object) {
        let #(class, adapter, _) = object
        case list.contains(names, adapter) {
          True -> Error(Nil)
          False ->
            Ok(conflict(
              toml
                <> ": [yumemi.targets.workers] durable_objects: "
                <> package.name
                <> "/src/"
                <> file
                <> " does not export the adapter \""
                <> adapter
                <> "\" of the class \""
                <> class
                <> "\" by name",
              55,
              "the shell imports the adapter from the Workers module by name",
              "write export class "
                <> adapter
                <> " in the Workers module (export * is not followed; export it by name)",
            ))
        }
      })
    }
    _, _ -> []
  }
  list.append(shape, place)
}

/// Validates article 55 syntax and extracts supported targets (`None` means all declared targets) and per-target module files.
fn target_notes(
  package: Package,
) -> #(List(Note), option.Option(List(String)), List(#(String, String))) {
  let toml = package.name <> "/gleam.toml"
  let fix = "write \"workers\" and \"lambda\" once each"
  case package.targets, package.modules {
    // When both forms are present, interpret via per-target modules so diagnostics stay consistent.
    Some(_), [_, ..] -> {
      let #(notes, supported, files) = module_notes(package, toml)
      #(
        [
          conflict(
            toml
              <> ": both [yumemi] targets and [yumemi.targets.<target>] are written",
            55,
            "a gear's targets are written one way",
            "with per-target modules, delete targets from [yumemi] (the targets with a module are the gear's targets)",
          ),
          ..notes
        ],
        supported,
        files,
      )
    }
    Some(targets), [] -> {
      let unknown =
        list.filter(targets, fn(target) {
          !list.contains(["workers", "lambda"], target)
        })
      let notes = case targets, unknown, list.unique(targets) == targets {
        [], _, _ -> [
          conflict(
            toml <> ": [yumemi] targets is empty",
            55,
            "a gear with no targets fits no app",
            "list the targets it runs on; "
              <> fix
              <> " (if it runs on every target, delete the targets line)",
          ),
        ]
        _, [_, ..], _ -> [
          conflict(
            toml
              <> ": [yumemi] targets has an unknown target: "
              <> string.join(
              list.map(unknown, fn(name) { "\"" <> name <> "\"" }),
              ", ",
            ),
            55,
            "the targets are workers and lambda",
            fix,
          ),
        ]
        _, [], False -> [
          conflict(
            toml <> ": [yumemi] targets lists a target twice",
            55,
            "each target is written once",
            fix,
          ),
        ]
        _, [], True -> []
      }
      #(notes, Some(targets), [])
    }
    None, [] -> #([], None, [])
    None, _ -> module_notes(package, toml)
  }
}

/// Validates per-target module entries and returns supported targets and module files.
fn module_notes(
  package: Package,
  toml: String,
) -> #(List(Note), option.Option(List(String)), List(#(String, String))) {
  let modules = package.modules
  let checked =
    list.map(modules, fn(row) {
      let #(target, module) = row
      let place =
        toml
        <> ": [yumemi.targets."
        <> target
        <> "] module = \""
        <> module
        <> "\""
      case valid_module(module) {
        False -> #(
          Error(conflict(
            place <> ": cannot read the path",
            55,
            "module is a path from the gear's src/",
            "write the path from src/ without an extension (for example module = \"egress_do\")",
          )),
          target,
        )
        True -> {
          let base = package.dir <> "/src/" <> module
          case is_file(base <> ".mjs"), is_file(base <> ".gleam") {
            True, _ -> #(Ok(module <> ".mjs"), target)
            _, True -> #(Ok(module <> ".gleam"), target)
            False, False -> #(
              Error(Note(
                class: stop.Missing,
                text: place
                  <> ": no file "
                  <> package.name
                  <> "/src/"
                  <> module
                  <> ".mjs (and no .gleam) (article 55) — put the file there, or delete the table",
              )),
              target,
            )
          }
        }
      }
    })
  let notes =
    list.filter_map(checked, fn(row) {
      case row.0 {
        Error(note) -> Ok(note)
        Ok(_) -> Error(Nil)
      }
    })
  let files =
    list.filter_map(checked, fn(row) {
      case row.0 {
        Ok(file) -> Ok(#(row.1, file))
        Error(_) -> Error(Nil)
      }
    })
  #(notes, Some(list.map(modules, fn(row) { row.0 })), files)
}

fn valid_module(module: String) -> Bool {
  module != ""
  && !string.starts_with(module, "/")
  && !string.ends_with(module, ".mjs")
  && !string.ends_with(module, ".gleam")
  && !list.any(string.split(module, "/"), fn(part) {
    part == "" || part == "." || part == ".."
  })
}

/// Article 55: checks whether the gear's targets cover all targets declared by the app.
fn cover_notes(
  package: Package,
  supported: option.Option(List(String)),
  cover: Cover,
) -> List(Note) {
  case supported {
    None -> []
    Some(targets) ->
      case
        list.filter(cover.declared, fn(target) {
          !list.contains(targets, target)
        })
      {
        [] -> []
        missing -> {
          let labels = fn(names) {
            string.join(list.map(names, label), " and ")
          }
          // Tailor the fix message to the gear declaration form and whether the app wrote targets explicitly.
          let gear_fix = case package.modules {
            [] ->
              "add "
              <> string.join(
                list.map(missing, fn(target) { "\"" <> target <> "\"" }),
                " and ",
              )
              <> " to the gear's [yumemi] targets (if the gear runs there too), or delete [yumemi] targets and split it into per-target modules with [yumemi.targets.<target>] module = \"…\""
            _ ->
              "add a "
              <> labels(missing)
              <> " module to the gear with "
              <> string.join(
                list.map(missing, fn(target) {
                  "[yumemi.targets." <> target <> "] module = \"…\""
                }),
                " and ",
              )
          }
          let #(app_fact, app_fix) = case cover.written {
            True -> #(
              "the app declares " <> labels(cover.declared),
              "drop "
                <> labels(missing)
                <> " from targets in the app's server.gleam",
            )
            False -> #(
              "the app writes no targets (read as Workers)",
              "write "
                <> labels(targets)
                <> " in targets in the app's server.gleam",
            )
          }
          [
            conflict(
              package.name
                <> "/gleam.toml: gear "
                <> package.name
                <> " runs only on "
                <> labels(targets)
                <> ", and "
                <> app_fact,
              55,
              "an app takes only gears that run on every target it declares",
              gear_fix <> ", or " <> app_fix,
            ),
          ]
        }
      }
  }
}

/// Article 54: forbids `pub const service`, `collection`, and `allow` in gear modules.
fn const_notes(package: Package) -> List(Note) {
  case source.load(package.dir) {
    Error(source.ParseFailed(path: path, detail: detail)) -> [
      Note(
        class: stop.Syntax,
        text: package.name <> ": " <> path <> ": " <> detail,
      ),
    ]
    Error(source.BuilderFailed(path: path, detail: detail)) -> [
      Note(
        class: stop.Conflict,
        text: package.name <> ": " <> path <> ": " <> detail,
      ),
    ]
    Error(source.ReadFailed(path: path)) -> [
      Note(class: stop.Missing, text: package.name <> ": cannot read " <> path),
    ]
    Ok(units) ->
      list.flat_map(units, fn(unit) {
        unit.module.constants
        |> list.sort(fn(left, right) {
          int.compare(
            left.definition.location.start,
            right.definition.location.start,
          )
        })
        |> list.filter_map(fn(definition) {
          let constant = definition.definition
          case
            constant.publicity,
            list.contains(["service", "collection", "allow"], constant.name)
          {
            glance.Public, True ->
              Ok(conflict(
                package.name
                  <> "/src/"
                  <> unit.path
                  <> ".gleam:"
                  <> string.inspect(line_of_byte(
                  unit.text,
                  constant.location.start,
                ))
                  <> ": the gear has pub const "
                  <> constant.name,
                54,
                "Entities, Services and Authorization belong to the app",
                "move the declaration pub const "
                  <> constant.name
                  <> " to the app's src/ and keep only functions and types in the gear (the app passes names and settings as arguments)",
              ))
            _, _ -> Error(Nil)
          }
        })
      })
  }
}

/// Scanning pass for articles 55-57. `supported` lists gear targets; `ranges` holds per-target module scopes.
fn script_notes(
  package: Package,
  supported: option.Option(List(String)),
  ranges: List(#(String, String)),
) -> List(Note) {
  // Single-target gears allow that target's APIs across all files; per-target modules allow only their own target's APIs.
  let allowed = fn(file) {
    case supported {
      Some([only]) -> [only]
      _ -> owners(ranges, file)
    }
  }
  scan_package(package, fn(file, found) {
    finding_note(package, None, supported, file, allowed(file), found)
  })
}

// ── Per-target module scopes and import tracing ─────────────────────────────

/// In-gear import edge (`to` is relative to the gear's `src/`). `external` marks a Gleam `@external` reference.
type Edge {
  Edge(line: Int, to: String, external: Bool)
}

/// Unresolved relative import targeting inside the gear: `#(file, line, specifier)`.
type Unresolved {
  Unresolved(file: String, line: Int, specifier: String)
}

/// Collects intra-gear import edges (relative JS imports, `@external`, and local Gleam imports)
/// and unresolved intra-gear relative imports for each file under `src/`.
fn package_graph(
  package: Package,
) -> #(List(#(String, List(Edge))), List(Unresolved)) {
  let scripts = js_files(package.dir)
  let units = case source.load(package.dir) {
    Ok(units) -> units
    Error(_) -> []
  }
  let modules = list.map(units, fn(unit) { unit.path })
  // Classify a relative import as an edge or unresolved; non-relative and external paths are handled by article 56.
  let local = fn(file, line, specifier, external) {
    case local_file(package.name, file, specifier, scripts, modules) {
      Ok(to) -> Ok(Ok(Edge(line, to, external)))
      Error(True) -> Ok(Error(Unresolved(file, line, specifier)))
      Error(False) -> Error(Nil)
    }
  }
  let rows =
    list.append(
      list.map(scripts, fn(file) {
        let #(text, _) = read_text(package.dir <> "/src/" <> file)
        #(
          file,
          scan(text)
            |> list.filter_map(fn(found) {
              case found.kind {
                "import" -> local(file, found.line, found.text, False)
                _ -> Error(Nil)
              }
            }),
        )
      }),
      list.map(units, fn(unit) {
        let file = unit.path <> ".gleam"
        let externals =
          gleam_externals(unit.text)
          |> list.filter_map(fn(row) { local(file, row.0, row.1, True) })
        let imports =
          list.filter_map(unit.module.imports, fn(definition) {
            let import_ = definition.definition
            case list.contains(modules, import_.module) {
              True ->
                Ok(
                  Ok(Edge(
                    line_of_byte(unit.text, import_.location.start),
                    import_.module <> ".gleam",
                    False,
                  )),
                )
              False -> Error(Nil)
            }
          })
        #(file, list.append(externals, imports))
      }),
    )
  #(
    list.map(rows, fn(row) { #(row.0, result.values(row.1)) }),
    list.flat_map(rows, fn(row) {
      list.filter_map(row.1, fn(found) {
        case found {
          Error(unresolved) -> Ok(unresolved)
          Ok(_) -> Error(Nil)
        }
      })
    }),
  )
}

/// Resolves a relative import specifier against `file`'s directory to a path under `src/`.
/// If `.mjs` is absent but a matching `.gleam` exists, maps to that `.gleam`.
/// On failure, returns `Error(True)` for intra-gear paths (`?`/`#`, missing extension, missing file)
/// and `Error(False)` for non-relative paths, external paths, or `gleam.mjs`.
fn local_file(
  gear: String,
  file: String,
  specifier: String,
  scripts: List(String),
  modules: List(String),
) -> Result(String, Bool) {
  case
    string.starts_with(specifier, "./") || string.starts_with(specifier, "../")
  {
    False -> Error(False)
    True -> {
      let folder =
        string.split(file, "/")
        |> list.reverse
        |> list.drop(1)
      case resolve(list.append(folder, [gear]), string.split(specifier, "/")) {
        // `gleam.mjs` is the generated Gleam prelude copy and carries no target-specific APIs.
        Ok([package, "gleam.mjs"]) if package == gear -> Error(False)
        Ok([package, first, ..rest]) if package == gear -> {
          let path = string.join([first, ..rest], "/")
          case list.contains(scripts, path), string.ends_with(path, ".mjs") {
            True, _ -> Ok(path)
            False, True -> {
              let module = string.drop_end(path, 4)
              case list.contains(modules, module) {
                True -> Ok(module <> ".gleam")
                False -> Error(True)
              }
            }
            False, False -> Error(True)
          }
        }
        _ -> Error(False)
      }
    }
  }
}

/// Per-target module scope pairs `#(target, file)`: the module file itself plus, for `.gleam`
/// modules, any intra-gear JS referenced by `@external`. Transitive Gleam/JS imports stay outside
/// the scope as target-independent files.
fn module_ranges(
  modules: List(#(String, String)),
  graph: List(#(String, List(Edge))),
) -> List(#(String, String)) {
  list.flat_map(modules, fn(row) {
    let #(target, file) = row
    let ffi = case string.ends_with(file, ".gleam") {
      True ->
        list.key_find(graph, file)
        |> result.unwrap([])
        |> list.filter_map(fn(edge) {
          case edge.external {
            True -> Ok(#(target, edge.to))
            False -> Error(Nil)
          }
        })
      False -> []
    }
    [#(target, file), ..ffi]
  })
  |> list.unique
}

/// Targets whose module scope includes `file` (`[]` when target-independent).
fn owners(ranges: List(#(String, String)), file: String) -> List(String) {
  list.filter_map(ranges, fn(row) {
    case row.1 == file {
      True -> Ok(row.0)
      False -> Error(Nil)
    }
  })
}

/// Article 86: rejects imports across different target scopes (e.g. Lambda -> Workers or
/// target-independent -> target-specific). Unresolved intra-gear relative imports (`?v=1`, `#a`,
/// extensionless, missing file) fail closed because Node strips `?` and `#` when loading.
fn graph_notes(
  package: Package,
  graph: List(#(String, List(Edge))),
  ranges: List(#(String, String)),
  unresolved: List(Unresolved),
) -> List(Note) {
  let labels = fn(names) { string.join(list.map(names, label), " and ") }
  let unresolved_notes =
    list.map(unresolved, fn(found) {
      conflict(
        package.name
          <> "/src/"
          <> found.file
          <> ":"
          <> string.inspect(found.line)
          <> ": import \""
          <> found.specifier
          <> "\" does not resolve to a file in the gear (a path with ? or #, a path without an extension, or a file that is not there)",
        86,
        "an import that does not resolve cannot be traced, so it cannot be told whether it leaves the per-target module",
        "import a file in the gear by its path with the extension and without ? or # (a Gleam module is <path>.mjs)",
      )
    })
  let crossing =
    list.flat_map(graph, fn(node) {
      let #(file, edges) = node
      let from = owners(ranges, file)
      list.filter_map(edges, fn(edge) {
        let to = owners(ranges, edge.to)
        let place =
          package.name
          <> "/src/"
          <> file
          <> ":"
          <> string.inspect(edge.line)
          <> ": "
        case to, from {
          [], _ -> Error(Nil)
          _, _ if to == from -> Error(Nil)
          _, [] ->
            Ok(conflict(
              place
                <> "imports "
                <> edge.to
                <> ", the "
                <> labels(to)
                <> " module",
              86,
              "only the shell of its target imports a per-target module; imported from a shared file, it goes into the other target's shell too",
              "drop this import, and write the per-target differences by importing the shared file from the per-target module and handing it the implementation",
            ))
          _, _ ->
            Ok(conflict(
              place
                <> "the "
                <> labels(from)
                <> " module imports "
                <> edge.to
                <> " of the "
                <> labels(to)
                <> " module",
              86,
              "a per-target module does not import another target's module; doing so puts "
                <> labels(to)
                <> " parts into the "
                <> labels(from)
                <> " shell",
              "move what both use into a shared file and import it from both modules",
            ))
        }
      })
    })
  list.append(unresolved_notes, crossing)
}

/// Runs article 56 scanning on non-gear local/git packages transitively imported by a gear
/// (stopping traversal at Hex, gear, and yumemi packages). Only single-target gears allow that
/// target's APIs; unreadable packages are rejected by article 53.
fn helper_notes(
  gear: Package,
  all: List(Package),
  supported: option.Option(List(String)),
) -> List(Note) {
  let allowed = case supported {
    Some([only]) -> [only]
    _ -> []
  }
  reach(gear.requirements, all, [])
  |> list.sort(string.compare)
  |> list.filter_map(fn(name) { list.find(all, fn(row) { row.name == name }) })
  |> list.flat_map(fn(helper) {
    scan_package(helper, fn(file, found) {
      finding_note(helper, Some(gear.name), supported, file, allowed, found)
    })
  })
}

/// Non-gear local/git package names reachable from `names` via `requirements`.
fn reach(
  names: List(String),
  all: List(Package),
  seen: List(String),
) -> List(String) {
  case names {
    [] -> seen
    [name, ..rest] ->
      case
        list.contains(seen, name),
        list.find(all, fn(row) { row.name == name })
      {
        False, Ok(row) ->
          case
            !row.gear
            && row.unreadable == ""
            && !list.contains(lock.framework_packages, row.name)
            && { row.source == "local" || row.source == "git" }
          {
            True ->
              reach(list.append(rest, row.requirements), all, [name, ..seen])
            False -> reach(rest, all, seen)
          }
        _, _ -> reach(rest, all, seen)
      }
  }
}

/// Scans JS files and Gleam `@external` attributes under `src/` and converts hits via `note`.
fn scan_package(
  package: Package,
  note: fn(String, Finding) -> Result(Note, Nil),
) -> List(Note) {
  let scripts =
    js_files(package.dir)
    |> list.flat_map(fn(file) {
      let #(text, _) = read_text(package.dir <> "/src/" <> file)
      scan(text)
      |> list.filter_map(fn(found) { note(file, found) })
    })
  let externals = case source.load(package.dir) {
    Error(_) -> []
    Ok(units) ->
      list.flat_map(units, fn(unit) {
        let file = unit.path <> ".gleam"
        gleam_externals(unit.text)
        |> list.filter_map(fn(row) {
          note(file, Finding(line: row.0, kind: "import", text: row.1))
        })
      })
  }
  list.append(scripts, externals)
}

/// Converts one scan hit into a diagnostic note. When `via` is `Some(gear)`, only article 56 applies (not article 57).
fn finding_note(
  package: Package,
  via: option.Option(String),
  supported: option.Option(List(String)),
  file: String,
  allowed: List(String),
  found: Finding,
) -> Result(Note, Nil) {
  let place =
    package.name
    <> "/src/"
    <> file
    <> ":"
    <> string.inspect(found.line)
    <> ": "
    <> case via {
      Some(gear) -> "in a package gear " <> gear <> " imports, "
      None -> ""
    }
  let workers = list.contains(allowed, "workers")
  let lambda = list.contains(allowed, "lambda")
  let workers_note = fn(what) {
    case via, supported {
      Some(gear), _ ->
        Ok(conflict(
          place <> what <> " is a Workers part",
          56,
          "a package a gear imports in Gleam gets the same scan as the gear",
          "move the Workers parts to the [yumemi.targets.workers] module of gear "
            <> gear
            <> ", or make that package a gear ([yumemi] gear = true) and write its targets",
        ))
      None, None ->
        Ok(conflict(
          place <> what <> " is a Workers part",
          55,
          "a gear without targets is read as running on every declared target",
          "write targets = [\"workers\"] in [yumemi] of the gear's gleam.toml, or move the Workers parts to a module with [yumemi.targets.workers] module = \"…\" and add a Lambda module next to it",
        ))
      None, Some(_) ->
        Ok(conflict(
          place
            <> what
            <> " is a Workers part, and this file is not the Workers module",
          56,
          "only a Workers-only gear or the [yumemi.targets.workers] module may use Workers parts",
          "move the Workers parts to the [yumemi.targets.workers] module, and use the target contract (x.after, x.secret and x.vars) where it does the job",
        ))
    }
  }
  case found.kind {
    "workers" ->
      case workers {
        True -> Error(Nil)
        False -> workers_note(found.text)
      }
    "env" | "env_whole" -> env_note(place, found, workers)
    "name" ->
      case via {
        Some(_) -> Error(Nil)
        None ->
          Ok(conflict(
            place <> "the name in " <> found.text <> " is a string literal",
            57,
            "the app's declaration decides the env names",
            "take the name from the app as an argument and write x."
              <> case string.starts_with(found.text, "vars") {
              True -> "vars"
              False -> "secret"
            }
              <> "(name)",
          ))
      }
    _ ->
      case import_class(package.name, file, found.text) {
        Ok(Nil) -> Error(Nil)
        Error("workers") ->
          case workers {
            True -> Error(Nil)
            False -> workers_note("import \"" <> found.text <> "\"")
          }
        Error("node") ->
          case lambda, via {
            True, _ -> Error(Nil)
            False, None ->
              Ok(import_note(
                place,
                found.text,
                "a Lambda part, and this file is not the Lambda module",
                "only a Lambda-only gear or the [yumemi.targets.lambda] module may use node:*; move it to that module",
              ))
            // Diagnostic wording for a non-gear package imported by a gear.
            False, Some(gear) ->
              Ok(import_note(
                place,
                found.text,
                "a Lambda part, and a package the gear imports is not a per-target module",
                "move the node:* parts to the [yumemi.targets.lambda] module of gear "
                  <> gear
                  <> ", or make that package a gear ([yumemi] gear = true) and write its targets",
              ))
          }
        Error(why) ->
          Ok(
            import_note(place, found.text, why, case via {
              None ->
                "import only relative paths in the gear, ../yumemi/yumemi/server/target.mjs and the builds of the allow table ("
                <> string.join(lock.allowed, ", ")
                <> "); do not use npm packages"
              Some(gear) ->
                "a package gear "
                <> gear
                <> " imports may also import only relative paths in that package, ../yumemi/yumemi/server/target.mjs and the builds of the allow table ("
                <> string.join(lock.allowed, ", ")
                <> "); do not use npm packages"
            }),
          )
      }
  }
}

/// Env access checks (article 56). Files allowed to use Workers APIs may access `env.<name>`
/// (for DO namespaces or bindings not expressible via `x.secret`), but still reject capturing `env`
/// as a whole variable. Target-independent files reject all direct `env` forms. `process.env` is always rejected.
fn env_note(place: String, found: Finding, workers: Bool) -> Result(Note, Nil) {
  let fact = case found.kind {
    "env_whole" ->
      place
      <> found.text
      <> " is put whole into a variable (destructuring or an alias)"
    _ -> place <> found.text <> " reads env"
  }
  case workers && found.text != "process.env", found.kind {
    True, "env" -> Error(Nil)
    True, _ ->
      Ok(conflict(
        fact,
        56,
        "even in a file that may use Workers parts, env is read so that the whole expression shows in the text; put whole into a variable, the scan cannot tell the parts",
        "write the binding in one expression from x.env.<name> (x.env.<name>.get(…) or f(x.env.<name>)); do not put env in a variable",
      ))
    False, _ ->
      Ok(conflict(
        fact,
        56,
        "a gear reads secrets and settings only with x.secret and x.vars; x.env, env and process.env are not the target contract, and reading them knows the app's names",
        "read with x.secret(name) and x.vars(name) and take the name from the app as an argument (if a Workers binding is needed, move that read to the [yumemi.targets.workers] module)",
      ))
  }
}

fn import_note(
  place: String,
  specifier: String,
  why: String,
  fix: String,
) -> Note {
  conflict(
    place
      <> "import \""
      <> case specifier {
      "?" -> "(not a string literal)"
      _ -> specifier
    }
      <> "\": "
      <> why,
    56,
    "a gear touches only the target contract",
    fix,
  )
}

/// Classifies an import specifier: `Ok` if allowed, or `Error(reason)` (`"workers"`/`"node"` for target APIs).
/// Relative paths are resolved from `<gear>/<file>` against the build root.
fn import_class(
  gear: String,
  file: String,
  specifier: String,
) -> Result(Nil, String) {
  case
    specifier,
    string.starts_with(specifier, "./") || string.starts_with(specifier, "../")
  {
    "?", _ ->
      Error(
        "a dynamic import without a string literal, so its target cannot be read",
      )
    _, False ->
      case
        string.starts_with(specifier, "cloudflare:"),
        string.starts_with(specifier, "node:")
      {
        True, _ -> Error("workers")
        _, True -> Error("node")
        _, _ ->
          Error("a bare name (an npm package), or an absolute path or URL")
      }
    _, True -> {
      let folder =
        string.split(file, "/")
        |> list.reverse
        |> list.drop(1)
      case resolve(list.append(folder, [gear]), string.split(specifier, "/")) {
        Ok([package, _, ..]) if package == gear -> Ok(Nil)
        Ok(["yumemi", "yumemi", "server", "target.mjs"]) -> Ok(Nil)
        Ok(["prelude.mjs"]) -> Ok(Nil)
        Ok([package, _, ..]) ->
          case list.contains(lock.allowed, package) {
            True -> Ok(Nil)
            False ->
              Error(
                "points at the build of "
                <> package
                <> " (outside the gear, and neither yumemi/server/target.mjs nor the allow table)",
              )
          }
        _ -> Error("points outside the build")
      }
    }
  }
}

/// Applies `parts` onto reversed directory segments `base` relative to the build root (`Error` if escaping root).
fn resolve(
  base: List(String),
  parts: List(String),
) -> Result(List(String), Nil) {
  case parts {
    [] -> Ok(list.reverse(base))
    [".", ..rest] | ["", ..rest] -> resolve(base, rest)
    ["..", ..rest] ->
      case base {
        [] -> Error(Nil)
        [_, ..up] -> resolve(up, rest)
      }
    [part, ..rest] -> resolve([part, ..base], rest)
  }
}

/// Formats a diagnostic: `<file>:<line>: <fact> (article N) — <reason>; <fix>`.
fn conflict(fact: String, number: Int, why: String, fix: String) -> Note {
  Note(
    class: stop.Conflict,
    text: fact
      <> " (article "
      <> string.inspect(number)
      <> ") — "
      <> why
      <> "; "
      <> fix,
  )
}
