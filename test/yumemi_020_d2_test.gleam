//// Tests for apps declaring `database: Postgres(env)` alongside `Lambda`.
//// Generator tests add the declaration to copies of `gen/fixtures/lambda_target` ([Workers, Lambda]) and `gen/fixtures/notes`.
//// Connection reuse (`postgres.mjs` `postgresPool`) runs against a real local PostgreSQL inside the Lambda shell
//// (`target/lambda.mjs` `lambda(lambdaApp(..))`) via `yumemi_020_d2_check.mjs`.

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

@external(javascript, "./yumemi_020_d2_test_ffi.mjs", "d2_check")
fn d2_check() -> String

@external(javascript, "./yumemi_020_d2_test_ffi.mjs", "d2r2_check")
fn d2r2_check() -> String

@external(javascript, "./yumemi_020_d2_test_ffi.mjs", "env_names")
fn env_names(targets_json: String) -> List(String)

@external(javascript, "./yumemi_020_d2_test_ffi.mjs", "env_row")
fn env_row(targets_json: String, name: String) -> String

const lambda_head = "pub const targets: List(server.Target) = ["

const both = "server.Workers,\n  server.Lambda(faces: []),\n]"

const notes_head =
  "// ★ src/server.gleam ── back の宣言(yumemi/server)。この app は Service だけで足り、上書きする口は無い。"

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

/// Adds `database` to a copy of `lambda_target` (keeping `targets: [Workers, Lambda]`).
fn lambda_declared(value: String) -> List(#(String, String, String)) {
  [
    #(
      "src/server.gleam",
      lambda_head,
      "pub const database: server.Database = " <> value <> "\n\n" <> lambda_head,
    ),
  ]
}

/// Adds `database` to a copy of `notes` (no `targets` — defaults to `[Workers]`).
fn notes_declared(value: String) -> List(#(String, String, String)) {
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

/// Diagnostics excluding exit-0 warnings.
fn stopped(lines: List(String)) -> List(String) {
  list.filter(lines, fn(line) { !string.starts_with(line, "[exit 0 ") })
}

fn article_91(lines: List(String)) -> List(String) {
  list.filter(lines, fn(line) { string.contains(line, "(article 91)") })
}

/// `Postgres(env)` with `[Workers, Lambda]` succeeds. Workers emits `postgres(env)` (per-statement; Hyperdrive
/// binding or URL string); Lambda emits `postgresPool(env)` (reused within the execution environment).
/// Neither shell imports `driver.mjs`. Other lines of the Lambda shell are unchanged.
pub fn lambda_with_postgres_test() {
  let #(code, lines, files) =
    generated(
      "gen/fixtures/lambda_target",
      lambda_declared("server.Postgres(env: \"DATABASE_URL\")"),
    )
  // Fixture warning about Workers-only primitives (exit 0) is emitted regardless of the declaration.
  #(code, stopped(lines)) |> should.equal(#(0, []))
  let lambda = text_of(files, "src/gen/shell.lambda.mjs")
  string.contains(
    lambda,
    "/server/postgres.mjs';\nconst database=postgresPool(\"DATABASE_URL\");\n",
  )
  |> should.be_true
  string.contains(lambda, "driver.mjs") |> should.be_false
  let workers = text_of(files, "src/gen/shell.mjs")
  string.contains(
    workers,
    "/server/postgres.mjs';\nconst database=postgres(\"DATABASE_URL\");\n",
  )
  |> should.be_true
  string.contains(workers, "driver.mjs") |> should.be_false
  // Only the import line and const line differ (input hash, version marker, and statics hash change with the declaration).
  let #(_, _, plain) = generated("gen/fixtures/lambda_target", [])
  let rest = fn(text) {
    string.split(text, "\n")
    |> list.filter(fn(line) {
      !string.contains(line, "driver.mjs")
      && !string.contains(line, "postgres")
      && !string.contains(line, "sha256:")
    })
  }
  rest(lambda) |> should.equal(rest(text_of(plain, "src/gen/shell.lambda.mjs")))
}

/// `targets.json` env table: adds the declared var (string, app, plaintext secret note) and drops Neon-only
/// `DATABASE_URL` and `DLEAM_SQL_ENDPOINT`. Keeps `DATABASE_READ_TIMEOUT_MS` (also read by `postgres.mjs`).
pub fn targets_json_env_rows_test() {
  let #(code, _, files) =
    generated(
      "gen/fixtures/lambda_target",
      lambda_declared("server.Postgres(env: \"SUPABASE_DB_URL\")"),
    )
  code |> should.equal(0)
  let json = text_of(files, "src/gen/targets.json")
  let names = env_names(json)
  list.contains(names, "SUPABASE_DB_URL") |> should.be_true
  list.contains(names, "DATABASE_URL") |> should.be_false
  list.contains(names, "DLEAM_SQL_ENDPOINT") |> should.be_false
  list.contains(names, "DATABASE_READ_TIMEOUT_MS") |> should.be_true
  env_row(json, "SUPABASE_DB_URL")
  |> should.equal(
    "{\"name\":\"SUPABASE_DB_URL\",\"kind\":\"vars\",\"by\":\"app\",\"source\":\"the Postgres connection string of database Postgres(env:) (postgres.mjs reads it and keeps its connections within the execution environment; without it every request fails)\",\"note\":\"the connection string holds the password and sits in the Lambda env in the clear (moving it to Secrets Manager is later work)\"}",
  )
  // When the app chooses `DATABASE_URL`, emit only the app's entry (no duplicate Neon row).
  let #(_, _, same) =
    generated(
      "gen/fixtures/lambda_target",
      lambda_declared("server.Postgres(env: \"DATABASE_URL\")"),
    )
  let same_json = text_of(same, "src/gen/targets.json")
  env_names(same_json)
  |> list.filter(fn(name) { name == "DATABASE_URL" })
  |> should.equal(["DATABASE_URL"])
  string.contains(env_row(same_json, "DATABASE_URL"), "\"by\":\"app\"")
  |> should.be_true
  list.contains(env_names(same_json), "DLEAM_SQL_ENDPOINT") |> should.be_false
  // Apps without a declaration keep the existing table (including Neon entries).
  let #(_, _, plain) = generated("gen/fixtures/lambda_target", [])
  let plain_names = env_names(text_of(plain, "src/gen/targets.json"))
  list.contains(plain_names, "DATABASE_URL") |> should.be_true
  list.contains(plain_names, "DLEAM_SQL_ENDPOINT") |> should.be_true
}

/// `[Lambda]`-only apps also pass with the same declaration.
pub fn lambda_only_test() {
  let edits =
    list.append(lambda_declared("server.Postgres(env: \"DATABASE_URL\")"), [
      #("src/server.gleam", both, "server.Lambda(faces: []),\n]"),
    ])
  let #(code, lines, files) = generated("gen/fixtures/lambda_target", edits)
  #(code, stopped(lines)) |> should.equal(#(0, []))
  string.contains(
    text_of(files, "src/gen/shell.lambda.mjs"),
    "const database=postgresPool(\"DATABASE_URL\");",
  )
  |> should.be_true
}

/// Rejects env var names colliding with framework names or reserved prefixes (exit 4, English message). `DATABASE_URL` is allowed.
pub fn framework_names_are_stopped_test() {
  let framework = fn(name) {
    "[exit 4 contradiction] server.gleam: the env name "
    <> name
    <> " of database Postgres(env:) is a name the framework reads or reserves (SECRET_HMAC, OUTBOX, ASSETS and the rest, or a name starting with YUMEMI_, AWS_ or LAMBDA_) (article 91) — rename it (DATABASE_URL may be used)"
  }
  list.each(
    ["SECRET_HMAC", "ASSETS", "OUTBOX", "DLEAM_SQL_ENDPOINT", "YUMEMI_DB"],
    fn(name) {
      let #(code, lines, _) =
        generated(
          "gen/fixtures/notes",
          notes_declared("server.Postgres(env: \"" <> name <> "\")"),
        )
      #(code, article_91(lines)) |> should.equal(#(4, [framework(name)]))
    },
  )
  let #(code, lines, _) =
    generated(
      "gen/fixtures/lambda_target",
      lambda_declared("server.Postgres(env: \"AWS_DB\")"),
    )
  #(code, article_91(lines)) |> should.equal(#(4, [framework("AWS_DB")]))
  let #(allowed, allowed_lines, _) =
    generated(
      "gen/fixtures/notes",
      notes_declared("server.Postgres(env: \"DATABASE_URL\")"),
    )
  #(allowed, allowed_lines) |> should.equal(#(0, []))
}

/// On apps targeting `Lambda`, rejects Lambda-reserved env var names (`PATH`, `TZ`, etc.). Allowed without `Lambda`.
pub fn lambda_defined_names_are_stopped_test() {
  let #(code, lines, _) =
    generated(
      "gen/fixtures/lambda_target",
      lambda_declared("server.Postgres(env: \"TZ\")"),
    )
  code |> should.equal(4)
  article_91(lines)
  |> should.equal([
    "[exit 4 contradiction] server.gleam: the env name TZ of database Postgres(env:) collides with a name Lambda defines (_HANDLER, _X_AMZN_TRACE_ID, LAMBDA_TASK_ROOT, LAMBDA_RUNTIME_DIR, LANG, PATH, LD_LIBRARY_PATH, NODE_PATH, NODE_OPTIONS, PYTHONPATH, GEM_PATH, TZ) (article 91) — rename it (on Lambda its value cannot be set, or the runtime's value replaces it)",
  ])
  let #(workers, workers_lines, _) =
    generated(
      "gen/fixtures/notes",
      notes_declared("server.Postgres(env: \"TZ\")"),
    )
  #(workers, workers_lines) |> should.equal(#(0, []))
}

/// Rejects env var names colliding with other app declarations (e.g. `<ENTRY>_HOST`).
pub fn declared_names_are_stopped_test() {
  let #(code, lines, _) =
    generated(
      "gen/fixtures/lambda_target",
      lambda_declared("server.Postgres(env: \"PUBLIC_HOST\")"),
    )
  code |> should.equal(4)
  article_91(lines)
  |> should.equal([
    "[exit 4 contradiction] server.gleam: the env name PUBLIC_HOST of database Postgres(env:) is also the env or binding name of the host of the entry public (the entry name in upper case + _HOST) (article 91) — rename one of them",
  ])
}

/// End-to-end pool checks: freeze/thaw writes and reads, post-failure connections, `t.after`, SQS,
/// Scheduler, WebSocket, `count`, `sockets`, health, clean handler exit, and bundling.
pub fn postgres_pool_test() {
  let out = d2_check()
  let lines = string.split(out, "\n")
  lines
  |> list.filter(fn(line) { !string.starts_with(line, "ok ") })
  |> should.equal([])
  list.length(lines) |> should.equal(39)
}

/// Hyperdrive binding reads prepend an unused `random()` CTE (URL strings and Lambda are unchanged).
/// Rewritten queries return identical rows/columns on PostgreSQL, and rewritten fixture SQL parses cleanly.
/// Post-connect `28P01`, `28000`, and `3D000` return 503 with `connector: "postgres"`.
/// Post-connect `58000` returns 503 with `connector: "postgres"`; statement `08P01` (wrong param count) remains a DB error.
pub fn hyperdrive_guard_and_auth_failures_test() {
  let out = d2r2_check()
  let lines = string.split(out, "\n")
  lines
  |> list.filter(fn(line) { !string.starts_with(line, "ok ") })
  |> should.equal([])
  list.length(lines) |> should.equal(43)
}
