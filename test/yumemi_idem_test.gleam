//// Idempotency keys (`Idempotency-Key`, `framework.idempotency`) to prevent duplicate writes on retry.
//// The generator emits the four default SQL queries, table DDL, and cron cleanup; the runtime records
//// results at the start of write transactions. Uses `gen/fixtures/notes` as the test fixture.

import gleam/list
import gleam/string
import gleeunit/should
import simplifile
import yumemi_gen
import yumemi_gen/internal/stop

const fixture = "gen/fixtures/notes"

@external(javascript, "./yumemi_s1_test_ffi.mjs", "copy_app")
fn copy_app(from: String) -> String

@external(javascript, "./yumemi_s1_test_ffi.mjs", "remove_app")
fn remove_app(dir: String) -> Nil

@external(javascript, "./yumemi_idem_test_ffi.mjs", "write")
fn write(dir: String, path: String, text: String) -> Nil

@external(javascript, "./yumemi_idem_test_ffi.mjs", "idem_check")
fn idem_check(which: String) -> String

fn generated(
  extra: List(#(String, String)),
) -> #(Int, List(#(String, String))) {
  let dir = copy_app(fixture)
  list.each(extra, fn(item) { write(dir, item.0, item.1) })
  let result = yumemi_gen.generate(dir)
  remove_app(dir)
  case result {
    Ok(#(files, notes)) -> #(
      stop.worst(notes),
      list.map(files, fn(file) { #(file.path, file.text) }),
    )
    Error(note) -> #(stop.code(note.class), [])
  }
}

fn text_of(files: List(#(String, String)), path: String) -> String {
  let assert Ok(#(_, text)) = list.find(files, fn(file) { file.0 == path })
  text
}

fn all_ok(out: String, count: Int) -> Nil {
  string.contains(out, "NG ") |> should.be_false
  string.contains(out, "STDERR") |> should.be_false
  string.split(out, "\n") |> list.length |> should.equal(count)
}

/// Verifies the four default queries in `sql.mjs`, the `(party, key)` unique constraint in `db/framework/idempotency.sql`, and purge wiring in `shell.mjs`.
pub fn generator_adds_the_idempotency_sql_ddl_and_purge_test() {
  let #(code, files) = generated([])
  code |> should.equal(0)
  let sql = text_of(files, "src/gen/sql.mjs")
  list.each(
    [
      "\"framework/idempotency_find\": \"-- GENERATED from framework.idempotency_find — do not edit\\nSELECT request_hash,result FROM framework.idempotency WHERE party=$1 AND key=$2;\\n\"",
      "\"framework/idempotency_record\": \"-- GENERATED from framework.idempotency_record — do not edit\\nINSERT INTO framework.idempotency(party,key,request_hash,result,created_at) VALUES($1,$2,$3,$4::jsonb,$5::timestamptz);\\n\"",
      "\"framework/idempotency_repair\":",
      "\"framework/idempotency_sweep\": \"-- GENERATED from framework.idempotency_sweep — do not edit\\nDELETE FROM framework.idempotency WHERE created_at<$1::timestamptz;\\n\"",
    ],
    fn(needle) { string.contains(sql, needle) |> should.be_true },
  )
  let ddl = text_of(files, "db/framework/idempotency.sql")
  string.contains(ddl, " [sha256:") |> should.be_true
  string.contains(ddl, "CREATE TABLE IF NOT EXISTS framework.idempotency (")
  |> should.be_true
  string.contains(ddl, "CONSTRAINT idempotency_pkey PRIMARY KEY (party, key)")
  |> should.be_true
  string.contains(ddl, "result jsonb NOT NULL") |> should.be_true
  let shell = text_of(files, "src/gen/shell.mjs")
  string.contains(
    shell,
    "import { purgeIdempotency } from '../../yumemi/yumemi/server/cron.mjs';",
  )
  |> should.be_true
  string.contains(
    shell,
    "  execution.waitUntil(purgeIdempotency({db,env,run}));\n",
  )
  |> should.be_true
}

/// Verbs that create ordered entities emit an SQL statement to fill the recorded `order` in the same transaction,
/// referenced as the 5th element of `created`. Unordered entities (notes) omit it.
/// Tested against the committed `article` fixture output.
pub fn ordered_create_fills_the_record_order_test() {
  let assert Ok(sql) = simplifile.read("gen/fixtures/article/src/gen/sql.mjs")
  string.contains(
    sql,
    "UPDATE framework.idempotency\\nSET result=jsonb_set(result,'{body}',to_jsonb(replace(result->>'body',$3,COALESCE((SELECT \\\"order\\\"::text FROM app.article WHERE slug=$4),$5))))\\nWHERE party=$1 AND key=$2;\\n\"",
  )
  |> should.be_true
  let assert Ok(runtime) =
    simplifile.read("gen/fixtures/article/src/gen/runtime.mjs")
  string.contains(
    runtime,
    "created:['article','ArticleCreated',['id','title','body','version','=order','category'],'slug','verb/create_article_idempotency_order']",
  )
  |> should.be_true
  let #(code, files) = generated([])
  code |> should.equal(0)
  string.contains(text_of(files, "src/gen/sql.mjs"), "_idempotency_order")
  |> should.be_false
}

/// Hand-written app SQL (`db/queries/framework/idempotency_sweep.sql`) overrides the generated default retention query.
pub fn app_sql_wins_over_the_default_test() {
  let mine =
    "DELETE FROM framework.idempotency WHERE created_at<$1::timestamptz - interval '1 day';\n"
  let #(code, files) =
    generated([#("db/queries/framework/idempotency_sweep.sql", mine)])
  code |> should.equal(0)
  let sql = text_of(files, "src/gen/sql.mjs")
  string.contains(sql, "interval '1 day'") |> should.be_true
  string.contains(sql, "GENERATED from framework.idempotency_sweep")
  |> should.be_false
}

/// Entry point and runtime with a fake transactional DB: same key and body replay the same response,
/// different body returns 409, keyless writes behave as before, retries after a dropped post-commit response
/// write only one row, concurrent duplicates serialize on the primary key, lookup is scoped by party,
/// rejections are recorded, `order` is filled in the same transaction, and retried writes from `db_error` are recorded.
/// `request_hash` uses an env-keyed HMAC (`h1:`); missing, short, or unreadable keys reject keyed writes with 503
/// without writing, while previous keys (`_PREVIOUS`) and legacy unprefixed rows still match to prevent duplicates.
pub fn server_replays_and_conflicts_test() {
  idem_check("server") |> all_ok(75)
}

/// Client: attaches a key to write requests, preserves the key and inputs on 503 or network failures
/// without advancing to the failure `After` action, clears the key once settled, and reuses uploaded file keys on retry.
pub fn client_keeps_the_key_until_settled_test() {
  idem_check("client") |> all_ok(14)
}

/// Cron: deletes rows older than the retention window (default 24 hours, configured via `IDEMPOTENCY_RETENTION_HOURS`).
pub fn purge_window_test() {
  idem_check("purge") |> all_ok(3)
}
