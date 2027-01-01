//// Lambda live-signal implementation (API Gateway WebSocket, `framework.live_socket` table, expiry sweep).
//// Tests generated DDL/SQL and shell `sockets` wiring here; `$connect` ticket verification, signaling, Gone/expiry
//// cleanup, `$disconnect`, and missing-signal behavior run in `yumemi_016_c7_check.mjs` (child node).
//// Workers DO expiry is tested in `yumemi_live_test` (workerd with injectable clock).

import gleam/list
import gleam/string
import gleeunit/should
import yumemi_gen
import yumemi_gen/internal/emit/live_socket

@external(javascript, "./yumemi_s1_test_ffi.mjs", "copy_app")
fn copy_app(from: String) -> String

@external(javascript, "./yumemi_s1_test_ffi.mjs", "remove_app")
fn remove_app(dir: String) -> Nil

@external(javascript, "./yumemi_016_c7_test_ffi.mjs", "c7_check")
fn c7_check(which: String) -> String

fn generated(fixture: String) -> List(#(String, String)) {
  let dir = copy_app(fixture)
  let assert Ok(#(made, _)) = yumemi_gen.generate(dir)
  remove_app(dir)
  list.map(made, fn(file) { #(file.path, file.text) })
}

fn text_of(files: List(#(String, String)), path: String) -> String {
  let assert Ok(#(_, text)) = list.find(files, fn(file) { file.0 == path })
  text
}

fn has(files: List(#(String, String)), path: String) -> Bool {
  list.any(files, fn(file) { file.0 == path })
}

fn all_ok(out: String, count: Int) {
  string.split(out, "\n")
  |> list.filter(fn(line) { !string.starts_with(line, "ok ") })
  |> should.equal([])
  string.split(out, "\n") |> list.length |> should.equal(count)
}

/// `$connect`: only inserts connections with valid ticket, Origin, and secret header (rejects others, expired, or forged tickets).
pub fn connect_verifies_the_token_test() {
  all_ok(c7_check("connect"), 14)
}

/// Signals send `1` only to matching recipient rows and remove Gone or expired rows.
pub fn publish_reaches_only_its_destination_test() {
  all_ok(c7_check("publish"), 9)
}

/// Every cron wake closes and deletes expired rows (outside the cron lease).
pub fn sweep_closes_expired_sockets_test() {
  all_ok(c7_check("sweep"), 6)
}

/// `$disconnect` deletes the row; `$default` is a no-op.
pub fn disconnect_drops_the_row_test() {
  all_ok(c7_check("disconnect"), 4)
}

/// Targets without signal config (missing endpoint or table handler) neither issue tickets nor accept `$connect`.
pub fn no_signal_no_token_test() {
  all_ok(c7_check("none"), 4)
}

/// Apps declaring `Lambda` (`lambda_target`) emit table DDL/SQL defaults, shell `sockets`, and endpoint in the env table.
pub fn lambda_app_writes_the_socket_table_test() {
  let files = generated("gen/fixtures/lambda_target")
  text_of(files, "db/framework/live_socket.sql")
  |> should.equal(live_socket.ddl())
  let ddl = live_socket.ddl()
  string.contains(
    ddl,
    "CONSTRAINT live_socket_pkey PRIMARY KEY (connection_id)",
  )
  |> should.be_true
  string.contains(
    ddl,
    "CREATE INDEX IF NOT EXISTS live_socket_to ON framework.live_socket (\"to\");",
  )
  |> should.be_true
  let sql = text_of(files, "src/gen/sql.mjs")
  list.each(["put", "to", "drop", "expired"], fn(name) {
    string.contains(sql, "\"framework/live_socket_" <> name <> "\": ")
    |> should.be_true
  })
  string.contains(
    text_of(files, "src/gen/shell.lambda.mjs"),
    "const sockets=env=>({db:database(env,observe),run});\nexport const handler=lambda(app,{build,crons,secrets,count,sockets});\n",
  )
  |> should.be_true
  string.contains(
    text_of(files, "src/gen/targets.json"),
    "\"name\": \"YUMEMI_LIVE_ENDPOINT\"",
  )
  |> should.be_true
  // Workers shell is unchanged (only the Lambda shell uses this table).
  string.contains(text_of(files, "src/gen/shell.mjs"), "sockets")
  |> should.be_false
}

/// Apps without `Lambda` (`notes`, `manual_lock`) emit no table DDL or SQL.
pub fn undeclared_app_has_no_socket_table_test() {
  list.each(["gen/fixtures/notes", "gen/fixtures/manual_lock"], fn(fixture) {
    let files = generated(fixture)
    has(files, "db/framework/live_socket.sql") |> should.be_false
    string.contains(text_of(files, "src/gen/sql.mjs"), "live_socket")
    |> should.be_false
  })
}
