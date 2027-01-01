//// The code generator of the yumemi framework.
////
//// Run it from an app package that lists `yumemi_gen` under `[dev-dependencies]`:
////
//// ```sh
//// gleam run -m yumemi_gen -- <app dir> <out dir>
//// gleam run -m yumemi_gen -- --kit <kit dir>
//// ```
////
//// The generator reads the declarations of the app (`pub fn` builders such as `entries()`, `routes()` and `gate()`)
//// with `glance`, never by compiling them, and writes the generated bundle: types, queries, SQL, the back-end
//// runtime wiring and the front-end shells. It exits with a non-zero code, and writes the reason to stderr and to
//// `_diagnostics.txt`, whenever the output is incomplete.
////
//// The full reference is at <https://yumemi.dev/references/cli>.

import argv
import gleam/int
import gleam/io
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import simplifile
import yumemi_gen/internal/database
import yumemi_gen/internal/emit/allow as allow_emit
import yumemi_gen/internal/emit/auth_app
import yumemi_gen/internal/emit/auth_idp
import yumemi_gen/internal/emit/auth_notes
import yumemi_gen/internal/emit/auth_ui
import yumemi_gen/internal/emit/back
import yumemi_gen/internal/emit/before as before_emit
import yumemi_gen/internal/emit/draft
import yumemi_gen/internal/emit/entry
import yumemi_gen/internal/emit/front as front_emit
import yumemi_gen/internal/emit/hash
import yumemi_gen/internal/emit/lambda as lambda_emit
import yumemi_gen/internal/emit/manual_verb
import yumemi_gen/internal/emit/phase
import yumemi_gen/internal/emit/query
import yumemi_gen/internal/emit/reads
import yumemi_gen/internal/emit/root
import yumemi_gen/internal/emit/seals
import yumemi_gen/internal/emit/sql
import yumemi_gen/internal/emit/static as static_emit
import yumemi_gen/internal/emit/system as system_emit
import yumemi_gen/internal/emit/typed_read
import yumemi_gen/internal/emit/types
import yumemi_gen/internal/emit/verb
import yumemi_gen/internal/emit/wake as wake_emit
import yumemi_gen/internal/emit/window as window_emit
import yumemi_gen/internal/face
import yumemi_gen/internal/gear
import yumemi_gen/internal/kit
import yumemi_gen/internal/kit/guide
import yumemi_gen/internal/layout
import yumemi_gen/internal/model
import yumemi_gen/internal/reader
import yumemi_gen/internal/reader/allow as allow_reader
import yumemi_gen/internal/reader/cms
import yumemi_gen/internal/reader/front
import yumemi_gen/internal/reader/server as server_reader
import yumemi_gen/internal/source.{type Unit}
import yumemi_gen/internal/static_source
import yumemi_gen/internal/stop.{type Note, Note}
import yumemi_gen/internal/targets

/// Runs the generator. Arguments: `<app dir> <out dir>`, or `--kit <kit dir>`.
pub fn main() {
  case argv.load().arguments {
    // Kit check mode: apply kit rules and rewrite `src/<kit>/gen/escapes.gleam`.
    ["--kit", kit_dir] -> run_kit(absolute(kit_dir))
    [app_dir, out_dir] ->
      // Resolve relative paths (e.g. `cd api && gleam run -m yumemi_gen -- . ..`) before discovering sibling faces.
      case run(absolute(app_dir), absolute(out_dir)) {
        Ok(#(count, [])) ->
          io.println(
            "Wrote " <> int.to_string(count) <> " files -> " <> out_dir,
          )
        Ok(#(count, notes)) -> {
          io.println(
            "Wrote " <> int.to_string(count) <> " files -> " <> out_dir,
          )
          io.println_error(stop.report(notes))
          let code = stop.worst(notes)
          io.println_error("Exit code: " <> int.to_string(code))
          halt(code)
        }
        Error(note) -> {
          io.println_error(stop.line(note))
          let code = stop.code(note.class)
          io.println_error("Exit code: " <> int.to_string(code))
          halt(code)
        }
      }
    _ -> {
      io.println_error(
        "Usage: gleam run -m yumemi_gen -- <app dir> <out dir>\n      gleam run -m yumemi_gen -- --kit <kit dir>",
      )
      halt(2)
    }
  }
}

/// Entry point for `--kit`. Uses the same exit codes as app generation (0, 3, 4, 5).
fn run_kit(kit_dir: String) -> Nil {
  case kit.run_kit(kit_dir) {
    Ok(done) -> {
      let _ = case done.written {
        [] -> Nil
        written -> {
          let _ = format_gleam(kit_dir, written)
          Nil
        }
      }
      io.println(
        "Wrote "
        <> int.to_string(list.length(done.written))
        <> " files -> "
        <> kit_dir
        <> case done.removed {
          True ->
            " (removed src/" <> done.name <> "/gen/escapes.gleam: no escapes)"
          False -> ""
        },
      )
      io.println_error(stop.report(done.notes))
      let code = stop.worst(done.notes)
      case code {
        0 -> Nil
        _ -> {
          io.println_error("Exit code: " <> int.to_string(code))
          halt(code)
        }
      }
    }
    Error(note) -> {
      io.println_error(stop.line(note))
      let code = stop.code(note.class)
      io.println_error("Exit code: " <> int.to_string(code))
      halt(code)
    }
  }
}

@external(javascript, "./yumemi_gen/gen_ffi.mjs", "locked_yumemi")
fn locked_yumemi(dir: String) -> String

@external(javascript, "./yumemi_gen/gen_ffi.mjs", "running_yumemi")
fn running_yumemi() -> String

/// Article 41: stop if any package read or written by the generator (app and faces) locks a `yumemi`
/// version that differs from the running generator. Packages without `manifest.toml` are skipped.
@internal
pub fn lock_notes(running: String, packages: List(String)) -> List(Note) {
  case running {
    "" -> []
    _ ->
      packages
      |> list.filter_map(fn(dir) {
        case locked_yumemi(dir) {
          "" -> Error(Nil)
          locked if locked == running -> major_note(dir, locked)
          locked ->
            Ok(Note(
              class: stop.Conflict,
              text: dir
                <> "/manifest.toml: the locked yumemi "
                <> locked
                <> " differs from the running generator "
                <> running
                <> " (article 41) — keep one version, the app's lock; run gleam update yumemi in that package",
            ))
        }
      })
  }
}

@external(javascript, "./yumemi_gen/gen_ffi.mjs", "direct_dependencies")
fn direct_dependencies(dir: String) -> Result(List(String), Nil)

/// Article 92: stop if `src/server.gleam` declares `auth()` or `auth_connectors()` without listing
/// `yumemi_auth` under `[dependencies]` in `gleam.toml`. Skipped if `gleam.toml` cannot be read.
@internal
pub fn auth_dependency_notes(app_dir: String, units: List(Unit)) -> List(Note) {
  let declared = case list.find(units, fn(unit) { unit.path == "server" }) {
    Error(_) -> []
    Ok(unit) ->
      list.filter(["auth", "auth_connectors"], fn(name) {
        list.any(unit.module.functions, fn(definition) {
          definition.definition.name == name
          && definition.definition.parameters == []
        })
        || list.any(unit.module.constants, fn(definition) {
          definition.definition.name == name
        })
      })
  }
  case declared, direct_dependencies(app_dir) {
    [], _ -> []
    _, Error(_) -> []
    [name, ..], Ok(dependencies) ->
      case list.contains(dependencies, "yumemi_auth") {
        True -> []
        False -> [
          Note(
            class: stop.Conflict,
            text: "src/server.gleam: "
              <> name
              <> "() is declared, so add yumemi_auth to [dependencies] in gleam.toml (article 92)",
          ),
        ]
      }
  }
}

/// Article 41 continued: `yumemi_gen` 1.x targets `yumemi` 1.x; reject any other locked major version.
fn major_note(dir: String, locked: String) -> Result(Note, Nil) {
  case string.starts_with(locked, "1.") {
    True -> Error(Nil)
    False ->
      Ok(Note(
        class: stop.Conflict,
        text: dir
          <> "/manifest.toml: the locked yumemi "
          <> locked
          <> " is not a 1.x release, which is what yumemi_gen 1.x generates for (article 41) — run gleam update yumemi in that package",
      ))
  }
}

@external(javascript, "./yumemi_gen/gen_ffi.mjs", "halt")
fn halt(code: Int) -> Nil

@external(javascript, "./yumemi_gen/gen_ffi.mjs", "absolute")
fn absolute(path: String) -> String

@external(javascript, "./yumemi_gen/gen_ffi.mjs", "bundle_front")
fn bundle_front(
  out_dir: String,
  app_dir: String,
  faces: List(#(String, String)),
  accepted: List(#(String, List(String))),
) -> List(String)

/// Whether `inner` equals `outer` or lies underneath it (compared by resolved real path).
@external(javascript, "./yumemi_gen/gen_ffi.mjs", "holds_dir")
fn holds_dir(outer: String, inner: String) -> Bool

/// Relative path from `from` to `to` (`""` if same directory).
@external(javascript, "./yumemi_gen/gen_ffi.mjs", "relative_dir")
fn relative_dir(from: String, to: String) -> String

@external(javascript, "./yumemi_gen/gen_ffi.mjs", "sql_files")
fn sql_files(dir: String) -> List(#(String, String))

@external(javascript, "./yumemi_gen/gen_ffi.mjs", "format_gleam")
fn format_gleam(out_dir: String, files: List(String)) -> String

@external(javascript, "./yumemi_gen/gen_ffi.mjs", "emit_auth_wasm")
fn emit_auth_wasm(out_dir: String, app_dir: String) -> String

/// Generated file bundle and diagnostics. Callers must exit non-zero if any note is present.
@internal
pub fn generate(
  app_dir: String,
) -> Result(#(List(types.File), List(Note)), Note) {
  generate_with_faces(app_dir)
  |> result.map(fn(made) { #(made.0, made.1) })
}

/// Like `generate`, also returning discovered faces `#(name, package_path)` for placement.
fn generate_with_faces(
  app_dir: String,
) -> Result(
  #(List(types.File), List(Note), List(#(String, String)), Bool),
  Note,
) {
  use units <- result.try(source.load(app_dir) |> result.map_error(source_note))
  // Classify services and entities by contents and map relocated modules to internal keys.
  use #(units, placed) <- result.try(layout.classify(units))
  // Remap internal key paths in returned errors back to the modules' actual paths.
  generate_placed(app_dir, units, placed)
  |> result.map_error(fn(note) { layout.relocate_note(note, placed.moved) })
}

fn generate_placed(
  app_dir: String,
  units: List(source.Unit),
  placed: layout.Layout,
) -> Result(
  #(List(types.File), List(Note), List(#(String, String)), Bool),
  Note,
) {
  use app <- result.try(reader.read(units) |> result.map_error(read_note))
  let app =
    model.App(..app, moved: placed.moved)
    |> layout.key_reads
    |> auth_app.with_defaults
  use discovered <- result.try(
    face.discover(app_dir, units)
    |> result.map_error(source_note),
  )
  use static_sources <- result.try(static_sources_for_faces(
    app_dir,
    discovered.packages,
  ))
  use front_models <- result.try(
    list.try_map(discovered.packages, fn(package) {
      front.read_with_package_and_entries(
        package.name,
        face.package_name(package.path),
        package.units,
        app.services,
        app.entries,
      )
      |> result.map(fn(model) { #(package, model) })
      |> result.map_error(front_note)
    }),
  )
  // Read services used by `Live` blocks on any frontend page.
  let live_reads =
    list.flat_map(front_models, fn(item) { front_emit.live_reads(app, item.1) })
    |> list.unique
  // Pass frontend gate `pageview` declarations into the backend entry table (`http_runtime.mjs`).
  let app =
    model.App(
      ..app,
      server: model.Server(
        ..app.server,
        counted: list.filter_map(front_models, fn(item) {
          let #(package, model_) = item
          case front_emit.gate(app, units, package, model_).pageview {
            Some(pageview) ->
              Ok(model.Counted(
                face: package.name,
                only: pageview.only,
                fields: pageview.fields,
                sink: pageview.sink,
              ))
            None -> Error(Nil)
          }
        }),
        live_reads: live_reads,
        // Per-target shell modules imported from locked gear packages (empty if none).
        gear_shells: gear.shell_modules(app, app_dir),
        // Durable Objects declared by locked gear packages in `gleam.toml` (empty if none).
        gear_objects: gear.objects(app, app_dir),
      ),
    )
  let hashes = hash.of(units)
  let app_queries = sql_files(app_dir <> "/db/queries")
  // Entities that get a generated `key.gleam` (shared by article 63's `Key(<Entity>)` and article 64).
  let keyed = back.keyed_entities(app)
  let keyed_names = list.map(keyed, fn(item) { { item.0 }.type_name })
  let allow_usages = allow_reader.read(units)
  let entry_output = entry.emit(app, hashes)
  let lock =
    list.append(
      lock_notes(running_yumemi(), [
        app_dir,
        ..list.map(discovered.packages, fn(package) { package.path })
      ]),
      auth_dependency_notes(app_dir, units),
    )
  let front_notes =
    list.append(
      list.append(lock, discovered.notes),
      list.flat_map(front_models, fn(item) {
        let #(package, model) = item
        list.flatten([
          front.notes(model, app.services),
          front_emit.route_notes(app, package.name, model, hashes),
          front_emit.gate_notes(app, units, package, model),
          front_emit.interactive_notes(app, units, package, model, hashes),
          front_emit.surface_notes(app, units, package, model),
          front_emit.live_notes(app, package, model),
          // Kit rules (articles 46–52) and surface rules applied to kit sources.
          kit.face_notes(package),
        ])
        // Fill in the second diagnostic guidance line with kit names used by this face and its home directory.
        |> guide.fill(kit.face_kit_names(package), kit.home_kit_names(package))
      }),
    )
  let front_notes =
    list.append(front_notes, front_emit.decoder_notes(app, units))
  let collision_notes =
    list.map(query.collisions(app), fn(entry) {
      let #(module, name) = entry
      Note(
        class: stop.Conflict,
        text: module
          <> ": the name "
          <> name
          <> " collides — rename one; constructors share one namespace per module",
      )
    })
  let notes =
    list.flatten([
      // Warning (exit 0) for modules outside standard layout that declare `pub const effect` without a Service marker.
      layout.unmarked_notes(units),
      front_notes,
      verb.notes(app),
      reader.missing_key_notes(units),
      reader.entry_notes(app),
      server_reader.notes(app),
      // Article 67: verify frontend calls to counted services.
      server_reader.counted_call_notes(
        app,
        list.map(front_models, fn(item) {
          let #(package, model) = item
          #(
            package.name,
            list.append(
              model.services,
              list.flat_map(model.components, fn(component) {
                list.append(
                  list.map(component.calls, front.call_target_name),
                  case component.reloads {
                    Some(reloads) -> [reloads.read]
                    None -> []
                  },
                )
              }),
            ),
          )
        }),
      ),
      // Manual verb ports (article 63) and generated `key.gleam` names (article 64).
      manual_verb.notes(app, app_queries, keyed_names),
      // Typed SQL reads (article 68).
      typed_read.notes(app, units, app_queries, keyed_names),
      reader.key_name_notes(app, keyed),
      // Inter-app system read endpoints (article 69); checked against env/binding names from other declarations.
      system_emit.notes(app, units, targets.declared_env_rows(app)),
      targets.notes(
        app,
        list.map(discovered.packages, fn(package) {
          #(package.name, package.path)
        }),
        fn(path) { simplifile.is_file(path) == Ok(True) },
      ),
      // Database adapter validation (article 91).
      database.notes(app),
      // Authentication declaration validation (articles 92–104).
      auth_notes.notes(
        app,
        auth_notes.Context(
          units: units,
          entry_pages: face.http_entries(units)
            |> list.map(fn(e) { #(e.name, e.pages) }),
          face_dirs: list.map(discovered.packages, fn(package) {
            #(package.name, package.path)
          }),
          face_page_routes: list.map(front_models, fn(item) {
            let #(package, model) = item
            #(package.name, list.map(model.pages, fn(page) { page.url }))
          }),
          face_units: list.map(discovered.packages, fn(package) {
            #(package.name, package.units)
          }),
          app_queries: app_queries,
          file_exists: fn(path) { simplifile.is_file(path) == Ok(True) },
          read_file: fn(path) {
            simplifile.read(path) |> result.replace_error(Nil)
          },
        ),
      ),
      // Gear package rules (articles 53–57).
      gear.notes(app, app_dir),
      // Pre-entry hooks (articles 74–75).
      before_emit.notes(app, app_dir),
      // Per-owner encryption keys (articles 76–77).
      seals.notes(app),
      // Per-row scheduled wake-ups (articles 79–80).
      wake_emit.notes(app, app_queries),
      // Windowed cron `Args` (articles 81–82).
      window_emit.notes(app),
      cms.notes(app, units),
      collision_notes,
      root.notes(app),
      allow_emit.notes(app, allow_usages),
      sql.notes(app, hashes),
      entry_output.notes,
    ])
  let made =
    list.flatten([
      types.emit(app.value_types, hashes.types),
      draft.emit(app, hashes),
      query.emit(app, hashes.entities),
      entry_output.files,
      list.flat_map(front_models, fn(item) {
        let #(package, model) = item
        let static_files = case static_sources {
          Some(sources) ->
            static_emit.emit_present(package.name, sources, package.units)
          None -> []
        }
        list.append(
          front_emit.emit(app, units, package, model, hashes),
          static_files,
        )
      }),
      reads.emit(app, hashes),
      sql.emit(app, hashes),
      phase.emit(app, hashes.entities),
      verb.emit(app, hashes),
      manual_verb.emit(app, hashes),
      verb.sql(app, hashes),
      root.emit(app, hashes),
      allow_emit.emit(app, allow_usages, units),
      seals.files(app),
    ])
  let back_output = back.emit(app, units, hashes, app_queries, made)
  // Generated IdP files (only when `auth` is declared). Passed into Lambda's version stamp as
  // generator-owned paths so previous `src/gen/auth/*` outputs are not counted as app source.
  // Stop if a `GateBrand` logo or CSS cannot be read (`Brand` falls back to default styling).
  use auth_ui_opt <- result.try(case app.server.auth {
    None -> Ok(None)
    Some(auth) ->
      case
        list.find(front_models, fn(item) { { item.0 }.name == auth.brand.face })
      {
        Ok(#(pkg, fmodel)) ->
          case
            auth_ui.build_for_brand(auth.brand, fmodel.shell, pkg.path),
            auth.brand
          {
            Ok(built), _ -> Ok(Some(built))
            Error(reason), model.GateBrand(..) ->
              Error(Note(
                class: stop.Missing,
                text: "src/server.gleam: " <> reason,
              ))
            Error(_), model.Brand(..) -> Ok(None)
          }
        Error(_) ->
          case auth.brand {
            model.GateBrand(css: Some(_), ..)
            | model.GateBrand(logo: Some(_), ..) ->
              Error(Note(
                class: stop.Missing,
                text: "src/server.gleam: GateBrand face `"
                  <> auth.brand.face
                  <> "` was not found, so its logo / css cannot be read",
              ))
            _ -> Ok(None)
          }
      }
  })
  let auth_files = case app.server.auth {
    None -> []
    Some(_) ->
      auth_idp.emit_with_ui(
        app,
        units,
        hashes,
        face.package_name(app_dir),
        auth_ui_opt,
      )
  }
  let needs_auth_wasm = case app.server.auth {
    None -> False
    Some(auth) -> {
      let has_workers = case app.server.targets {
        None -> True
        Some(ts) -> list.contains(ts, model.WorkersTarget)
      }
      has_workers && auth_idp.has_password_method(auth)
    }
  }
  // For `Lambda` apps, append the Lambda shell and deploy manifest and include app source in the version hash.
  let #(back_files, lambda_notes) =
    lambda_emit.emit(
      app,
      units,
      hashes,
      app_queries,
      list.append(made, auth_files),
      back_output.files,
      lambda_stars(app, app_dir),
      dir_name(app_dir),
      lambda_faces(app, app_dir, discovered.packages),
    )
  let back_output = back.Output(files: back_files, notes: back_output.notes)
  // Rewrite internal key paths in generated files back to actual module paths (skipping `_diagnostics.txt`).
  let written =
    layout.relocate(list.flatten([made, back_output.files, auth_files]), placed)
  // Rewrite relocated module paths in diagnostics back to actual paths (`leftovers` intentionally names the key path).
  let notes =
    list.flatten([
      layout.relocate_notes(
        list.flatten([notes, back_output.notes, lambda_notes]),
        placed,
      ),
      layout.leftovers(written, placed),
    ])
  let diagnostics = case notes {
    [] -> []
    _ -> [
      types.File(
        path: "_diagnostics.txt",
        text: stop.report(notes)
          <> "\nExit code: "
          <> int.to_string(stop.worst(notes))
          <> "\n",
      ),
    ]
  }
  Ok(#(
    list.flatten([written, diagnostics]),
    notes,
    list.map(discovered.packages, fn(package) { #(package.name, package.path) }),
    needs_auth_wasm,
  ))
}

/// App JS files (only read for `Lambda` apps so non-Lambda builds read the same files as before).
fn lambda_stars(app: model.App, app_dir: String) -> List(#(String, String)) {
  case app.server.targets {
    Some(declared) ->
      case targets.has_lambda(declared) {
        True -> lambda_emit.star_scripts(app_dir)
        False -> []
      }
    None -> []
  }
}

/// Frontend faces bundled into a single Lambda function (reads `priv/static` only for `Lambda` apps).
fn lambda_faces(
  app: model.App,
  app_dir: String,
  packages: List(face.Package),
) -> List(lambda_emit.Face) {
  case app.server.targets {
    Some(declared) ->
      case targets.has_lambda(declared) {
        True ->
          list.map(packages, fn(package) {
            lambda_emit.Face(
              name: package.name,
              dir: relative_dir(app_dir, package.path),
              package: face.package_name(package.path),
              statics: lambda_emit.static_files(package.path),
            )
          })
        False -> []
      }
    None -> []
  }
}

/// App name prefix for warnings (resolved directory basename, e.g. `.` -> `api`).
fn dir_name(dir: String) -> String {
  lambda_emit.app_label(dir)
}

fn read_note(error: reader.Error) -> Note {
  case error {
    reader.NoTypesModule ->
      Note(class: stop.Missing, text: "src/types.gleam: the file is missing")
    reader.NoKeyFunction(module: module) ->
      Note(
        class: stop.Missing,
        text: module
          <> ": no key function — put declarations of types outside the ER in src/types.gleam (src/entity/** holds Entities only)",
      )
    reader.NoEntityType(module: module) ->
      Note(
        class: stop.Missing,
        text: module <> ": cannot read the Entity record type",
      )
    reader.Unsupported(where: where, detail: detail) ->
      Note(class: stop.Conflict, text: where <> ": " <> detail)
    reader.Vocabulary(where: where, detail: detail) ->
      Note(class: stop.Vocabulary, text: where <> ": " <> detail)
    reader.Internal(where: where, detail: detail) ->
      Note(class: stop.NotImplemented, text: where <> ": " <> detail)
  }
}

fn source_note(error: source.Error) -> Note {
  case error {
    source.ParseFailed(path: path, detail: detail) ->
      Note(class: stop.Syntax, text: path <> ": " <> detail)
    source.BuilderFailed(path: path, detail: detail) ->
      Note(class: stop.Conflict, text: path <> ": " <> detail)
    source.ReadFailed(path: path) ->
      Note(class: stop.Missing, text: path <> ": cannot be read")
  }
}

fn static_sources_for_faces(
  app_dir: String,
  packages: List(face.Package),
) -> Result(Option(static_source.Present), Note) {
  case packages {
    [] -> Ok(None)
    _ ->
      static_source.load_present(app_dir)
      |> result.map(Some)
      |> result.map_error(static_source.note)
  }
}

fn front_note(error: front.Error) -> Note {
  case error {
    front.Unsupported(where: where, detail: detail) ->
      Note(class: stop.Conflict, text: where <> ": " <> detail)
  }
}

fn run(app_dir: String, out_dir: String) -> Result(#(Int, List(Note)), Note) {
  use #(generated, notes, face_dirs, needs_auth_wasm) <- result.try(
    generate_with_faces(app_dir),
  )
  let in_place = holds_dir(out_dir, app_dir)
  let placement = case in_place {
    True ->
      Placement(
        app: relative_dir(out_dir, app_dir),
        faces: list.map(face_dirs, fn(face) {
          #(face.0, relative_dir(out_dir, face.1))
        }),
      )
    False -> Placement(app: "", faces: [])
  }
  let faces =
    generated
    |> list.filter_map(fn(file) {
      case string.ends_with(file.path, "/priv/static/_yumemi/client.mjs") {
        True -> first_segment(file.path)
        False -> Error(Nil)
      }
    })
    |> list.unique
    |> list.map(fn(face) { #(face, face_dir(placement, face)) })
  let files =
    into_app(generated, in_place, fn(path) {
      case simplifile.read(out_dir <> "/" <> place(placement, path)) {
        Ok(text) -> string.starts_with(text, "-- GENERATED")
        Error(_) -> False
      }
    })
    |> list.map(fn(file) {
      types.File(..file, path: place(placement, file.path))
    })
  use _ <- result.try(
    simplifile.create_directory_all(out_dir)
    |> result.map_error(io_note),
  )
  use _ <- result.try(
    list.try_each(files, fn(file) {
      let full = out_dir <> "/" <> file.path
      let dir = parent(full)
      use _ <- result.try(simplifile.create_directory_all(dir))
      simplifile.write(full, file.text)
    })
    |> result.map_error(io_note),
  )
  let gleam_files =
    files
    |> list.filter_map(fn(file) {
      case string.ends_with(file.path, ".gleam") {
        True -> Ok(file.path)
        False -> Error(Nil)
      }
    })
  use _ <- result.try(case format_gleam(out_dir, gleam_files) {
    "" -> Ok(Nil)
    detail ->
      Error(Note(
        class: stop.NotImplemented,
        text: "gleam format failed: " <> detail,
      ))
  })
  // Article 52: bundling inputs are restricted to the face itself, yumemi packages, kits, and allowlisted build outputs.
  let accepted =
    list.map(face_dirs, fn(face) { #(face.0, kit.bundle_accepted(face.1)) })
  let bundle_errors = bundle_front(out_dir, app_dir, faces, accepted)
  let wasm_notes = case needs_auth_wasm {
    False -> []
    True -> {
      let wasm_out = case placement.app {
        "" -> out_dir
        rel -> out_dir <> "/" <> rel
      }
      case emit_auth_wasm(wasm_out, app_dir) {
        "" -> []
        detail -> [Note(class: stop.Missing, text: detail)]
      }
    }
  }
  let all_notes = list.flatten([notes, wasm_notes, bundle_notes(bundle_errors)])
  use _ <- result.try(case wasm_notes, bundle_errors {
    [], [] -> Ok(Nil)
    _, _ ->
      simplifile.write(
        out_dir <> "/_diagnostics.txt",
        stop.report(all_notes)
          <> "\nExit code: "
          <> int.to_string(stop.worst(all_notes))
          <> "\n",
      )
      |> result.map_error(io_note)
  })
  Ok(#(list.length(files), all_notes))
}

@internal
pub fn bundle_notes(errors: List(String)) -> List(Note) {
  list.map(errors, fn(error) {
    let class = case
      value_source_bundle_error(error),
      string.contains(error, "esbuild is not in the face's node_modules"),
      string.contains(error, "(article 52)")
    {
      True, _, _ -> stop.ValueSource
      _, True, _ -> stop.Missing
      _, _, True -> stop.Conflict
      False, False, False -> stop.NotImplemented
    }
    Note(class: class, text: error)
  })
}

fn value_source_bundle_error(error: String) -> Bool {
  string.contains(error, "/src/gen/load/")
  && {
    string.contains(error, "view(Nil)")
    || string.contains(error, "space_title.view(it.space_list)")
  }
}

/// Output placement. `app` is the relative path from `out_dir` to `app_dir` (`""` when writing to a
/// separate directory); `faces` maps face name to relative path from `out_dir` (empty when separate).
@internal
pub type Placement {
  Placement(app: String, faces: List(#(String, String)))
}

/// Maps a bundle path (relative to the app, or `<face>/..` for faces) to a path relative to `out_dir`.
@internal
pub fn place(placement: Placement, path: String) -> String {
  case path {
    "_diagnostics.txt" -> path
    _ -> {
      let face = case string.split_once(path, "/") {
        Ok(#(first, rest)) ->
          list.key_find(placement.faces, first)
          |> result.map(fn(dir) { join(dir, rest) })
        Error(_) -> Error(Nil)
      }
      case face {
        Ok(placed) -> placed
        Error(_) -> join(placement.app, path)
      }
    }
  }
}

fn face_dir(placement: Placement, face: String) -> String {
  list.key_find(placement.faces, face) |> result.unwrap(face)
}

fn join(dir: String, path: String) -> String {
  case dir {
    "" -> path
    _ -> dir <> "/" <> path
  }
}

fn first_segment(path: String) -> Result(String, Nil) {
  case string.split(path, "/") {
    [first, ..] -> Ok(first)
    [] -> Error(Nil)
  }
}

/// When writing in place into the app directory, only overwrite existing files under `db/queries/**`
/// that start with `-- GENERATED`; leave hand-written SQL untouched and do not create new files
/// there (generator-only SQL is bundled in `src/gen/sql.mjs`). When writing to a separate directory,
/// emit every file.
@internal
pub fn into_app(
  files: List(types.File),
  app: Bool,
  generated: fn(String) -> Bool,
) -> List(types.File) {
  case app {
    False -> files
    True ->
      list.filter(files, fn(file) {
        !string.starts_with(file.path, "db/queries/") || generated(file.path)
      })
  }
}

fn io_note(error: simplifile.FileError) -> Note {
  Note(
    class: stop.NotImplemented,
    text: "cannot write: " <> string.inspect(error),
  )
}

fn parent(path: String) -> String {
  let parts = string.split(path, "/")
  case list.length(parts) {
    0 | 1 -> "."
    length ->
      parts
      |> list.take(length - 1)
      |> string.join("/")
  }
}
