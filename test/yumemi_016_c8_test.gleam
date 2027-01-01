//// Bundling frontend faces into the Lambda function. `shell.lambda.mjs` imports face entrypoints and passes
//// host/path routing (`faces`) and static file tables (`statics`) to `lambda`. `targets.json` lists face entrypoints
//// and static directories. Faces declaring `FaceEntry` use a hand-written module. Tests copy `gen/fixtures/article`
//// (faces: public, admin) with targets added. Routing (app, face, static, unknown host), in-process face->app calls,
//// and hand-written wrappers run in `yumemi_016_c8_check.mjs` (child node) against the generated shell.
////

import gleam/list
import gleam/string
import gleeunit/should
import yumemi_gen
import yumemi_gen/internal/emit/lambda as lambda_emit
import yumemi_gen/internal/stop

const fixture = "gen/fixtures/article"

@external(javascript, "./yumemi_s1_test_ffi.mjs", "copy_app")
fn copy_app(from: String) -> String

@external(javascript, "./yumemi_s1_test_ffi.mjs", "remove_app")
fn remove_app(dir: String) -> Nil

@external(javascript, "./yumemi_s1_test_ffi.mjs", "edit")
fn edit(dir: String, path: String, from: String, to: String) -> Bool

@external(javascript, "./yumemi_016_c2_test_ffi.mjs", "put")
fn put(dir: String, file: String, text: String) -> Nil

@external(javascript, "./yumemi_016_c8_test_ffi.mjs", "c8_check")
fn c8_check() -> String

/// Copies `article`, adds targets declaration (omitted if empty) and files, and runs codegen, returning (diagnostics, written_files).
fn generated(
  decl: String,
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

/// Filters diagnostics to errors (exit 1 or higher).
fn stops(lines: List(String)) -> List(String) {
  list.filter(lines, fn(line) { !string.starts_with(line, "[exit 0") })
}

const lambda = "[server.Workers, server.Lambda(faces: [])]"

const shell = "src/gen/shell.lambda.mjs"

// -- 1: shell includes faces ----------------------------------------------------

/// Shell imports each face's generated shell and passes host tables in declaration order, media paths, face modules,
/// and static file tables to `lambda` without errors.
pub fn the_shell_carries_the_faces_test() {
  let #(lines, files) = generated(lambda, [])
  stops(lines) |> should.equal([])
  let text = text_of(files, shell)
  string.contains(
    text,
    "import * as face_admin from '../../../../../admin/build/dev/javascript/admin/gen/shell.mjs';\n",
  )
  |> should.be_true
  string.contains(
    text,
    "import * as face_public from '../../../../../public/build/dev/javascript/public/gen/shell.mjs';\n",
  )
  |> should.be_true
  string.contains(
    text,
    "const faces={routes:[{host:'PUBLIC_HOST',prefix:'/api',face:'public'},{host:'ADMIN_HOST',prefix:'/api/admin',face:'admin'}],media:'/media',modules:{'admin':face_admin,'public':face_public}};\n",
  )
  |> should.be_true
  // Static files: hand-written files use byte hash, generated `style.css` uses text hash, post-bundle `client.mjs` is null.
  string.contains(
    text,
    "['/fixture.css','text/css; charset=utf-8','6cc780eb0d64']",
  )
  |> should.be_true
  string.contains(
    text,
    "['/_yumemi/client.mjs','text/javascript; charset=utf-8',null]",
  )
  |> should.be_true
  string.ends_with(
    text,
    "export const handler=lambda(app,{build,crons,secrets,count,sockets,faces,statics});\n",
  )
  |> should.be_true
  // Imports appear at module top (before `observe`).
  let assert Ok(#(head, _)) = string.split_once(text, "const observe=")
  string.contains(head, "import * as face_public") |> should.be_true
}

/// `targets.json` lists face entry modules (relative to app dir), static dirs/bundle paths, and default CloudFront behavior.
pub fn targets_json_lists_the_faces_and_the_statics_test() {
  let #(_, files) = generated(lambda, [])
  let json = text_of(files, "src/gen/targets.json")
  string.contains(
    json,
    "\"faces\": [\n    {\n      \"face\": \"admin\",\n      \"dir\": \"admin\",\n      \"module\": \"admin/build/dev/javascript/admin/gen/shell.mjs\"\n    },",
  )
  |> should.be_true
  string.contains(
    json,
    "{\n      \"face\": \"public\",\n      \"from\": \"public/priv/static\",\n      \"to\": \"static/public\",\n      \"files\": 4\n    }",
  )
  |> should.be_true
  // Default behavior (catch-all) is last.
  string.contains(
    json,
    "{\n        \"pattern\": \"/api/*\",\n        \"origin\": \"lambda\"\n      },\n      {\n        \"pattern\": \"*\",\n        \"origin\": \"lambda\"\n      }\n    ]",
  )
  |> should.be_true
}

// ── 4:FaceEntry ────────────────────────────────────────────────────────────────

/// `FaceEntry` imports hand-written `<face_dir>/<module>.mjs` (from the face dir, not build dir) with no pending error;
/// article 58 passes when the file exists, and other faces keep their generated shells.
pub fn face_entry_names_the_star_module_test() {
  let #(lines, files) =
    generated(
      "[server.Workers, server.Lambda(faces: [server.FaceEntry(face: \"admin\", module: \"worker/entry\")])]",
      [
        #(
          "admin/worker/entry.mjs",
          "import shell from \"../build/dev/javascript/admin/gen/shell.mjs\";\nexport default {fetch: (request, env, ctx) => shell.fetch(request, env, ctx)};\n",
        ),
      ],
    )
  stops(lines) |> should.equal([])
  let text = text_of(files, shell)
  string.contains(
    text,
    "import * as face_admin from '../../../../../admin/worker/entry.mjs';\n",
  )
  |> should.be_true
  string.contains(
    text,
    "import * as face_public from '../../../../../public/build/dev/javascript/public/gen/shell.mjs';\n",
  )
  |> should.be_true
  string.contains(
    text_of(files, "src/gen/targets.json"),
    "\"module\": \"admin/worker/entry.mjs\"",
  )
  |> should.be_true
}

/// Article 58: missing face on entrypoint exits 4; missing module file exits 3.
pub fn clause_58_test() {
  let only_58 = fn(lines) {
    list.filter(lines, fn(line) { string.contains(line, "(article 58)") })
  }
  let #(lines, _) =
    generated(
      "[server.Workers, server.Lambda(faces: [server.FaceEntry(face: \"www\", module: \"worker/entry\")])]",
      [],
    )
  only_58(lines)
  |> should.equal([
    "[exit 4 contradiction] server.gleam: the face www of FaceEntry(face: \"www\", module: \"worker/entry\") in targets is not an entry (article 58) — write face as an entry name of src/entry.gleam (public, admin)",
  ])
  let #(lines, _) =
    generated(
      "[server.Workers, server.Lambda(faces: [server.FaceEntry(face: \"admin\", module: \"worker/entry\")])]",
      [],
    )
  only_58(lines)
  |> should.equal([
    "[exit 3 missing declaration] server.gleam: FaceEntry(face: \"admin\", module: \"worker/entry\") has no file admin/worker/entry.mjs (article 58) — write module as a path from the face's dir (without an extension, outside src/) and put the file there",
  ])
}

// -- 2 & 5: face output and faceless app shells unchanged ----------------------

/// Declaring `Lambda` leaves face output (`public/`, `admin/`) byte-identical (still uses `env.APP.fetch`).
pub fn face_outputs_do_not_change_test() {
  let face_files = fn(files: List(#(String, String))) {
    list.filter(files, fn(file) {
      string.starts_with(file.0, "public/")
      || string.starts_with(file.0, "admin/")
    })
  }
  let #(_, plain) = generated("", [])
  let #(_, declared) = generated(lambda, [])
  let before = face_files(plain)
  { before != [] } |> should.be_true
  face_files(declared) |> should.equal(before)
  string.contains(
    text_of(declared, "public/src/gen/shell.mjs"),
    "env.APP.fetch(",
  )
  |> should.be_true
}

/// Apps without faces (`lambda_target`) keep the standard shell with empty faces/statics and no default behavior in `targets.json`.
pub fn no_face_app_keeps_the_shell_test() {
  let dir = copy_app("gen/fixtures/lambda_target")
  let assert Ok(#(made, _)) = yumemi_gen.generate(dir)
  remove_app(dir)
  let files = list.map(made, fn(file) { #(file.path, file.text) })
  let text = text_of(files, shell)
  string.ends_with(
    text,
    "export const handler=lambda(app,{build,crons,secrets,count,sockets});\n",
  )
  |> should.be_true
  string.contains(text, "faces") |> should.be_false
  let json = text_of(files, "src/gen/targets.json")
  string.contains(json, "\"faces\": [],\n  \"statics\": [],") |> should.be_true
  string.contains(json, "\"pattern\": \"*\"") |> should.be_false
}

// ── 3:content-type ────────────────────────────────────────────────────────────

pub fn content_type_test() {
  lambda_emit.content_type("/fixture.css")
  |> should.equal("text/css; charset=utf-8")
  lambda_emit.content_type("/_yumemi/client.mjs")
  |> should.equal("text/javascript; charset=utf-8")
  lambda_emit.content_type("/fonts/Noto.WOFF2") |> should.equal("font/woff2")
  lambda_emit.content_type("/icon.svg") |> should.equal("image/svg+xml")
  lambda_emit.content_type("/a.b/no_extension")
  |> should.equal("application/octet-stream")
  lambda_emit.content_type("/.well-known/x")
  |> should.equal("application/octet-stream")
}

// -- 6: fake events through generated shell ------------------------------------

/// Feeds fake Function URL events into generated `shell.lambda.mjs`: host/path routing (app, face, static, unknown host),
/// in-process face->app calls, static content-type/ETag/304/HEAD, and hand-written FaceEntry wrapper
/// (17 checks passing).
pub fn generated_shell_routes_test() {
  let out = c8_check()
  string.split(out, "\n")
  |> list.filter(fn(line) { !string.starts_with(line, "ok ") })
  |> should.equal([])
  string.split(out, "\n") |> list.length |> should.equal(17)
}
