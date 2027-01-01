//// Tests for `server.database` declarations and the standard Postgres connector (`yumemi/server/postgres.mjs`).
//// Generator tests add declarations to copies of `gen/fixtures/notes` and `gen/fixtures/lambda_target`.
//// Runtime behavior runs against a real PostgreSQL and workerd (Hyperdrive binding) via `yumemi_020_d1_check.mjs`.

import gleam/list
import gleam/string
import gleeunit/should
import yumemi_gen
import yumemi_gen/internal/stop

@external(javascript, "./yumemi_s1_test_ffi.mjs", "copy_app")
fn copy_app(from: String) -> String

@external(javascript, "./yumemi_s1_test_ffi.mjs", "remove_app")
fn remove_app(dir: String) -> Nil

@external(javascript, "./yumemi_s1_test_ffi.mjs", "edit")
fn edit(dir: String, path: String, from: String, to: String) -> Bool

@external(javascript, "./yumemi_020_d1_test_ffi.mjs", "d1_check")
fn d1_check() -> String

const notes_head =
  "// ★ src/server.gleam ── back の宣言(yumemi/server)。この app は Service だけで足り、上書きする口は無い。"

const lambda_head = "pub const targets: List(server.Target) = ["

/// Copies `from`, applies `edits`, and generates. Returns `(exit_code, diagnostics, generated_files)`.
fn generated(
  from: String,
  edits: List(#(String, String, String)),
) -> #(Int, List(String), List(#(String, String))) {
  let dir = copy_app(from)
  list.each(edits, fn(item) {
    let #(path, old, new) = item
    edit(dir, path, old, new) |> should.be_true
  })
  let assert Ok(#(files, found)) = yumemi_gen.generate(dir)
  remove_app(dir)
  #(
    stop.worst(found),
    list.map(found, stop.line),
    list.map(files, fn(file) { #(file.path, file.text) }),
  )
}

fn text_of(files: List(#(String, String)), path: String) -> String {
  case list.find(files, fn(file) { file.0 == path }) {
    Ok(file) -> file.1
    Error(_) -> ""
  }
}

fn declared(value: String) -> List(#(String, String, String)) {
  [
    #(
      "src/server.gleam",
      notes_head,
      notes_head
        <> "\nimport yumemi/server\n\npub const database: server.Database = "
        <> value
        <> "\n",
    ),
  ]
}

fn article_91(lines: List(String)) -> List(String) {
  list.filter(lines, fn(line) { string.contains(line, "(article 91)") })
}

/// App declaring `Postgres(env)`: succeeds, shell constructs `database` via `postgres.mjs` `postgres(env)`,
/// and does not import `driver.mjs` (`@neondatabase/serverless` stays out of the bundle). Other lines are unchanged.
pub fn postgres_shell_test() {
  let #(code, lines, files) =
    generated(
      "gen/fixtures/notes",
      declared("server.Postgres(env: \"HYPERDRIVE\")"),
    )
  #(code, lines) |> should.equal(#(0, []))
  let shell = text_of(files, "src/gen/shell.mjs")
  string.contains(
    shell,
    "/server/postgres.mjs';\nconst database=postgres(\"HYPERDRIVE\");\n",
  )
  |> should.be_true
  string.contains(shell, "driver.mjs") |> should.be_false
  let #(_, _, plain) = generated("gen/fixtures/notes", [])
  let neon = text_of(plain, "src/gen/shell.mjs")
  string.contains(neon, "import { database } from '") |> should.be_true
  string.contains(neon, "/server/driver.mjs';\n") |> should.be_true
  // Only the import line differs (the leading input hash line changes with the declaration).
  let rest = fn(text) {
    string.split(text, "\n")
    |> list.filter(fn(line) {
      !string.contains(line, "driver.mjs")
      && !string.contains(line, "postgres")
      && !string.contains(line, "sha256:")
    })
  }
  rest(shell) |> should.equal(rest(neon))
}

/// App declaring `NeonHttp` emits the same shell as an app with no declaration.
pub fn neon_http_is_the_default_test() {
  let #(code, lines, files) =
    generated("gen/fixtures/notes", declared("server.NeonHttp"))
  #(code, lines) |> should.equal(#(0, []))
  let #(_, _, plain) = generated("gen/fixtures/notes", [])
  let strip = fn(text) {
    string.split(text, "\n")
    |> list.filter(fn(line) { !string.contains(line, "sha256:") })
  }
  strip(text_of(files, "src/gen/shell.mjs"))
  |> should.equal(strip(text_of(plain, "src/gen/shell.mjs")))
}

/// Rejects invalid env var names (exit 4, single-line English diagnostic with fix guidance).
pub fn env_name_is_stopped_test() {
  let #(code, lines, _) =
    generated(
      "gen/fixtures/notes",
      declared("server.Postgres(env: \"hyperdrive\")"),
    )
  code |> should.equal(4)
  article_91(lines)
  |> should.equal([
    "[exit 4 contradiction] server.gleam: the env name hyperdrive of database Postgres(env:) is not [A-Z][A-Z0-9_]* (article 91) — rewrite it to the name of the Hyperdrive binding or the connection string secret, with upper-case letters, digits and _ (for example HYPERDRIVE)",
  ])
}

/// `Lambda` with `NeonHttp` is allowed (`Postgres` and `Lambda` are supported together — see `yumemi_020_d2_test`).
pub fn lambda_with_neon_http_test() {
  let #(neon_code, neon_lines, _) =
    generated("gen/fixtures/lambda_target", [
      #(
        "src/server.gleam",
        lambda_head,
        "pub const database: server.Database = server.NeonHttp\n\n"
          <> lambda_head,
      ),
    ])
  #(neon_code, article_91(neon_lines)) |> should.equal(#(0, []))
}

/// Unparseable declarations fail in the reader with exit 4 and fix guidance (no generation).
pub fn unreadable_database_is_stopped_test() {
  let dir = copy_app("gen/fixtures/notes")
  list.each(declared("server.Postgres(env: 1)"), fn(item) {
    let #(path, old, new) = item
    edit(dir, path, old, new) |> should.be_true
  })
  let result = yumemi_gen.generate(dir)
  remove_app(dir)
  let assert Error(note) = result
  #(stop.code(note.class), stop.line(note))
  |> should.equal(#(
    4,
    "[exit 4 contradiction] server: database: env is not a String literal — write database as server.Postgres(env: \"HYPERDRIVE\") with the env name that holds the connection, or server.NeonHttp (deleting the const is the same as NeonHttp)",
  ))
}

/// End-to-end connector checks: rows/params, transactions, error classification, read retries/timeouts, and Hyperdrive on workerd.
pub fn postgres_connector_test() {
  let out = d1_check()
  string.split(out, "\n")
  |> list.filter(fn(line) { !string.starts_with(line, "ok ") })
  |> should.equal([])
  string.split(out, "\n") |> list.length |> should.equal(39)
}
