//// Target declaration (`targets`) parsing, build stamp `build.mjs`, `<prefix>/_yumemi/health`,
//// and articles 58, 61, and 62.

import glance
import gleam/list
import gleam/string
import gleeunit/should
import yumemi_gen
import yumemi_gen/internal/reader
import yumemi_gen/internal/source
import yumemi_gen/internal/stop
import yumemi_gen/internal/targets

const fixture = "gen/fixtures/article"

@external(javascript, "./yumemi_s1_test_ffi.mjs", "copy_app")
fn copy_app(from: String) -> String

@external(javascript, "./yumemi_s1_test_ffi.mjs", "remove_app")
fn remove_app(dir: String) -> Nil

@external(javascript, "./yumemi_s1_test_ffi.mjs", "edit")
fn edit(dir: String, path: String, from: String, to: String) -> Bool

@external(javascript, "./yumemi_016_c2_test_ffi.mjs", "put")
fn put(dir: String, file: String, text: String) -> Nil

@external(javascript, "./yumemi_016_c2_test_ffi.mjs", "c2_check")
fn c2_check() -> String

/// Copies `article`, prepends `targets` const to `src/server.gleam` (if non-empty), applies `edits`,
/// writes `files`, and runs codegen, returning `(diagnostics, written_files)`.
fn generated(
  decl: String,
  edits: List(#(String, String, String)),
  files: List(#(String, String)),
) -> #(List(String), List(#(String, String))) {
  let dir = copy_app(fixture)
  case decl {
    "" -> Nil
    _ ->
      edit(
        dir,
        "src/server.gleam",
        "pub const attached",
        "pub const targets: List(server.Target) = "
          <> decl
          <> "\n\npub const attached",
      )
      |> should.be_true
  }
  list.each(edits, fn(item) {
    let #(path, from, to) = item
    edit(dir, path, from, to) |> should.be_true
  })
  list.each(files, fn(item) { put(dir, item.0, item.1) })
  let assert Ok(#(files, notes)) = yumemi_gen.generate(dir)
  remove_app(dir)
  #(
    list.map(notes, stop.line),
    list.map(files, fn(file) { #(file.path, file.text) }),
  )
}

fn text_of(files: List(#(String, String)), path: String) -> String {
  let assert Ok(#(_, text)) = list.find(files, fn(file) { file.0 == path })
  text
}

fn has(files: List(#(String, String)), path: String) -> Bool {
  list.any(files, fn(file) { file.0 == path })
}

/// Filters to articles 58..62 and missing-target-generator (exit 1) lines only, excluding unrelated article errors.
fn clauses(lines: List(String)) -> List(String) {
  list.filter(lines, fn(line) {
    string.contains(line, "(article 58)")
    || string.contains(line, "(article 61)")
    || string.contains(line, "(article 62)")
    || string.contains(line, "server.gleam: targets")
  })
}

/// Extracts the header hash `[sha256:<hash>]` from generated output.
fn header_hash(text: String) -> String {
  let assert [_, rest, ..] = string.split(text, "[sha256:")
  let assert [hash, ..] = string.split(rest, "]")
  hash
}

// -- 1 & 2: parsing and generated output ---------------------------------------

/// Apps without `targets` emit no `build.mjs` and no health endpoint.
pub fn without_targets_nothing_is_added_test() {
  let #(lines, files) = generated("", [], [])
  clauses(lines) |> should.equal([])
  has(files, "src/gen/build.mjs") |> should.be_false
  let shell = text_of(files, "src/gen/shell.mjs")
  string.contains(shell, "health") |> should.be_false
  string.contains(shell, "build") |> should.be_false
  string.contains(
    shell,
    "const worker=handlers({dispatch,database,observe,sweep,consume});\n",
  )
  |> should.be_true
}

/// Apps declaring `[Workers]` emit `build.mjs`, import it in the shell, and wire health on each entrypoint without errors.
pub fn workers_writes_build_and_health_test() {
  let #(lines, files) = generated("[server.Workers]", [], [])
  clauses(lines) |> should.equal([])
  let shell = text_of(files, "src/gen/shell.mjs")
  let input = header_hash(shell)
  text_of(files, "src/gen/build.mjs")
  |> should.equal(
    "//// GENERATED from server.targets [sha256:"
    <> input
    <> "] — do not edit\nexport const build={yumemi:'0.16.0',input:'"
    <> input
    <> "',targets:['workers']};\n",
  )
  // `input` matches the header hash of other generated backend files.
  header_hash(text_of(files, "src/gen/registry.mjs")) |> should.equal(input)
  string.contains(
    shell,
    "import { handlers, appSystem, durableObject } from '../../yumemi/yumemi/server/worker.mjs';\nimport { health } from '../../yumemi/yumemi/server/health.mjs';\nimport { build } from './build.mjs';\n",
  )
  |> should.be_true
  string.contains(
    shell,
    "const worker=handlers({dispatch,database,observe,sweep,consume,health:health({build,target:'workers',prefixes:['/api','/api/admin']})});\n",
  )
  |> should.be_true
}

/// Declarations including `Lambda` emit `build.mjs`, health, `shell.lambda.mjs`, and `targets.json`
/// (shell and manifest contents are verified in `yumemi_016_c4b_test`).
pub fn lambda_writes_build_and_the_lambda_shell_test() {
  let #(lines, files) =
    generated("[server.Workers, server.Lambda(faces: [])]", [], [])
  clauses(lines) |> should.equal([])
  string.contains(
    text_of(files, "src/gen/build.mjs"),
    ",targets:['workers','lambda']};\n",
  )
  |> should.be_true
  string.contains(text_of(files, "src/gen/shell.mjs"), "health:health(")
  |> should.be_true
  has(files, "src/gen/shell.lambda.mjs") |> should.be_true
  has(files, "src/gen/targets.json") |> should.be_true
}

// -- 3: articles 58, 61, and 62 (unit checks against reader output) -------------

fn unit(path: String, text: String) -> source.Unit {
  let assert Ok(module) = glance.module(text)
  source.Unit(path: path, text: text, module: module)
}

/// Parses `text` as `fixture`'s server, runs rules with `faces` and `exists`, and returns lines matching `clause`.
fn clause_lines(
  fixture: String,
  text: String,
  faces: List(#(String, String)),
  exists: fn(String) -> Bool,
  clause: String,
) -> List(String) {
  let assert Ok(units) = source.load(fixture)
  let units =
    list.append(list.filter(units, fn(item) { item.path != "server" }), [
      unit("server", text),
    ])
  let assert Ok(app) = reader.read(units)
  targets.notes(app, faces, exists)
  |> list.map(stop.line)
  |> list.filter(fn(line) { string.contains(line, article_mark(clause)) })
}

fn declared(targets: String) -> String {
  "import yumemi/server\n\npub const targets: List(server.Target) = "
  <> targets
  <> "\n"
}

/// Entrypoints (public `/api`, admin `/api/admin`) and face packages for `article`.
fn article(targets: String, exists: fn(String) -> Bool) -> List(String) {
  clause_lines(
    fixture,
    declared(targets),
    [#("public", "/app/public"), #("admin", "/app/admin")],
    exists,
    "58",
  )
}

pub fn clause_58_empty_and_twice_test() {
  let none = fn(_) { False }
  article("[]", none)
  |> should.equal([
    "[exit 4 contradiction] server.gleam: targets is empty (article 58) — write at least one target ([server.Workers] for Workers only; deleting the const goes back to the 0.15.0 generated files, without build.mjs and health)",
  ])
  article("[server.Workers, server.Workers]", none)
  |> should.equal([
    "[exit 4 contradiction] server.gleam: targets lists Workers more than once (article 58) — write each target once (put the Lambda faces in one Lambda(faces: [..]))",
  ])
  article(
    "[server.Lambda(faces: []), server.Workers, server.Lambda(faces: [])]",
    none,
  )
  |> should.equal([
    "[exit 4 contradiction] server.gleam: targets lists Lambda more than once (article 58) — write each target once (put the Lambda faces in one Lambda(faces: [..]))",
  ])
  article("[server.Workers, server.Lambda(faces: [])]", none)
  |> should.equal([])
}

fn face_entry(face: String, module: String) -> String {
  "[server.Lambda(faces: [server.FaceEntry(face: \""
  <> face
  <> "\", module: \""
  <> module
  <> "\")])]"
}

pub fn clause_58_face_entry_test() {
  // Face missing from entrypoints (exit 4).
  article(face_entry("www", "worker/entry"), fn(_) { True })
  |> should.equal([
    "[exit 4 contradiction] server.gleam: the face www of FaceEntry(face: \"www\", module: \"worker/entry\") in targets is not an entry (article 58) — write face as an entry name of src/entry.gleam (public, admin)",
  ])
  // Missing module file (exit 3). Looks for `.mjs` under the face package root directory.
  let asked = fn(path) { path == "/app/public/worker/entry.mjs" }
  article(face_entry("public", "worker/entry"), asked) |> should.equal([])
  // `.gleam` files and paths under `src/` are ignored (`.mjs` under face `src/` is rejected by articles 5/6).
  article(face_entry("admin", "edge"), fn(path) {
    path == "/app/admin/edge.gleam" || path == "/app/admin/src/edge.mjs"
  })
  |> should.equal([
    "[exit 3 missing declaration] server.gleam: FaceEntry(face: \"admin\", module: \"edge\") has no file admin/edge.mjs (article 58) — write module as a path from the face's dir (without an extension, outside src/) and put the file there",
  ])
  article(face_entry("admin", "worker/entry"), asked)
  |> should.equal([
    "[exit 3 missing declaration] server.gleam: FaceEntry(face: \"admin\", module: \"worker/entry\") has no file admin/worker/entry.mjs (article 58) — write module as a path from the face's dir (without an extension, outside src/) and put the file there",
  ])
  // Entrypoint exists, but the face package directory is missing (exit 3).
  clause_lines(
    fixture,
    declared(face_entry("admin", "edge")),
    [],
    fn(_) { True },
    "58",
  )
  |> should.equal([
    "[exit 3 missing declaration] server.gleam: the face admin of FaceEntry(face: \"admin\", module: \"edge\") has no package: admin/, where the module is looked for, is not there (article 58) — put the face's package there, or delete the FaceEntry (the generated shell.mjs becomes the entrance)",
  ])
}

/// End-to-end codegen check (passes discovered face packages and file existence to rules); passes once the file exists.
pub fn clause_58_through_the_generator_test() {
  let only_58 = fn(lines) {
    list.filter(lines, fn(line) { string.contains(line, "(article 58)") })
  }
  let #(lines, _) =
    generated(face_entry("public", "worker/entry"), [], [
      #("admin/worker/entry.mjs", "export const handler = null;\n"),
    ])
  only_58(lines)
  |> should.equal([
    "[exit 3 missing declaration] server.gleam: FaceEntry(face: \"public\", module: \"worker/entry\") has no file public/worker/entry.mjs (article 58) — write module as a path from the face's dir (without an extension, outside src/) and put the file there",
  ])
}

fn routed(targets: String, path: String) -> String {
  "import yumemi/server\n\n"
  <> case targets {
    "" -> ""
    _ -> "pub const targets: List(server.Target) = " <> targets <> "\n"
  }
  <> "pub const attached: List(server.Attached) = [server.Attached(name: \"fixture_browser\", method: server.Get, path: \""
  <> path
  <> "\", who: server.Anyone)]\n"
  <> "pub const routes: List(server.Route) = [server.Route(service: \"note_list\", method: server.Get, path: \"/api/_yumemi/live\")]\n"
}

pub fn clause_61_framework_paths_test() {
  let lines = fn(targets, path) {
    clause_lines(fixture, routed(targets, path), [], fn(_) { True }, "61")
  }
  lines("[server.Workers]", "/api/admin/_yumemi/system/crm/note")
  |> should.equal([
    "[exit 4 contradiction] server.gleam: the path /api/_yumemi/live of note_list in routes is under /api/_yumemi/ of the entry public (article 61) — move the path out of it; /api/_yumemi/ (health, live, mcp, system/… and others) belongs to the framework",
    "[exit 4 contradiction] server.gleam: the path /api/admin/_yumemi/system/crm/note of fixture_browser in attached is under /api/admin/_yumemi/ of the entry admin (article 61) — move the path out of it; /api/admin/_yumemi/ (health, live, mcp, system/… and others) belongs to the framework",
  ])
  lines("[server.Workers]", "/api/_yumemi/health")
  |> list.length
  |> should.equal(2)
  lines("[server.Workers]", "/api/_yumemi")
  |> list.length
  |> should.equal(2)
  // Segment merely starting with `_yumemi` is not a framework endpoint.
  lines("[server.Workers]", "/api/_yumemix/health")
  |> list.length
  |> should.equal(1)
  // Apps without `targets` are not checked by this rule.
  lines("", "/api/_yumemi/health") |> should.equal([])
}

/// Parses `text` as `notes`'s server and returns article 62 lines only.
fn env_lines(text: String) -> List(String) {
  clause_lines("gen/fixtures/notes", text, [], fn(_) { False }, "62")
}

fn browser_server(targets: String, key: String) -> String {
  "import yumemi/server\n\npub const targets: List(server.Target) = "
  <> targets
  <> "\n\npub const browser: server.BrowserCookie = server.BrowserCookie(cookie: \"b\", key_binding: \""
  <> key
  <> "\", max_age_days: 30, declarations: [])\n"
}

pub fn clause_62_env_names_test() {
  env_lines(browser_server("[server.Workers]", "browser-key"))
  |> should.equal([
    "[exit 4 contradiction] server.gleam: the env name browser-key of key_binding of browser is not [A-Z][A-Z0-9_]* (article 62) — rewrite it to start with an upper-case letter and use only upper-case letters, digits and _ (every target reads it by the same name)",
  ])
  // Lambda-specific names are only rejected for apps declaring `Lambda`.
  env_lines(browser_server("[server.Workers]", "AWS_BROWSER_KEY"))
  |> should.equal([])
  env_lines(browser_server(
    "[server.Workers, server.Lambda(faces: [])]",
    "AWS_BROWSER_KEY",
  ))
  |> should.equal([
    "[exit 4 contradiction] server.gleam: the env name AWS_BROWSER_KEY of key_binding of browser collides with a name Lambda defines (names starting with AWS_, _HANDLER, _X_AMZN_TRACE_ID, LAMBDA_TASK_ROOT, LAMBDA_RUNTIME_DIR, LANG, PATH, LD_LIBRARY_PATH, NODE_PATH, NODE_OPTIONS, PYTHONPATH, GEM_PATH, TZ) (article 62) — rewrite it to another name (on Lambda its value cannot be set, or the runtime's value replaces it)",
  ])
  env_lines(browser_server("[server.Lambda(faces: [])]", "TZ"))
  |> list.length
  |> should.equal(1)
  env_lines(browser_server("[server.Lambda(faces: [])]", "BROWSER_KEY"))
  |> should.equal([])
  // Apps without `targets` are skipped.
  env_lines(
    "import yumemi/server\n\npub const browser: server.BrowserCookie = server.BrowserCookie(cookie: \"b\", key_binding: \"browser-key\", max_age_days: 30, declarations: [])\n",
  )
  |> should.equal([])
}

/// Name sources checked for collisions: entrypoint host, browser, challenge, intake Origins, and seals.
pub fn clause_62_sources_test() {
  let assert Ok(units) = source.load("gen/fixtures/notes")
  let text =
    "import gleam/option.{Some}\nimport yumemi/server\n\npub const targets: List(server.Target) = [server.Workers]\n"
    <> "pub const challenge: server.Challenge = server.Challenge(field: \"t\", secret: \"TURNSTILE_SECRET\", provider: \"CHALLENGE_PROVIDER\")\n"
    <> "pub const intake: List(server.Intake) = [server.Origins(entry: \"api\", env: \"API_ORIGINS\")]\n"
    <> "pub const seals: List(server.Seal) = [server.Seal(name: \"chat\", kek: \"KEK_A\", previous: Some(\"KEK_A_PREV\"), dek: server.PerOwner(entity: \"note\"))]\n"
  let units =
    list.append(list.filter(units, fn(item) { item.path != "server" }), [
      unit("server", text),
    ])
  let assert Ok(app) = reader.read(units)
  targets.env_names(app)
  |> list.map(fn(row) { row.1 })
  |> should.equal([
    "API_HOST", "KEK_A", "KEK_A_PREV", "TURNSTILE_SECRET", "CHALLENGE_PROVIDER",
    "API_ORIGINS",
  ])
}

pub fn env_name_shapes_test() {
  list.map(
    ["A", "API_HOST", "K2_", "a", "_HANDLER", "API-HOST", "2A", ""],
    targets.env_name,
  )
  |> should.equal([True, True, True, False, False, False, False, False])
  list.map(
    [
      "AWS_REGION",
      "AWS_LAMBDA_FUNCTION_NAME",
      "LAMBDA_TASK_ROOT",
      "TZ",
      "PATH",
      "AWSX",
      "API_HOST",
    ],
    targets.lambda_name,
  )
  |> should.equal([True, True, True, True, True, False, False])
}

// -- 2 & 4: health and Workers shell (child node) -------------------------------

/// Verifies health responses (OK, DB error, 2s timeout), `handlers` answering before dispatch,
/// and that runtime modules do not import the Workers shell.
pub fn health_and_shell_test() {
  let out = c2_check()
  string.split(out, "\n")
  |> list.filter(fn(line) { !string.starts_with(line, "ok ") })
  |> should.equal([])
  string.split(out, "\n")
  |> list.length
  |> should.equal(12)
}

fn article_mark(n: String) -> String {
  "(article " <> n <> ")"
}
