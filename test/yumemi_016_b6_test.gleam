//// Request quotas (`quotas`), the `framework.counter` table, and Lambda `limit` enforcement.
//// Codegen tests copy `gen/fixtures/quota` (notes with `quotas` and `[Workers, Lambda]`). Entry counting (`http.mjs`),
//// calendar-day windows, Lambda 1-minute windows, and cleanup run in `yumemi_016_b6_check.mjs` against fake spec and DB.

import gleam/list
import gleam/string
import gleeunit/should
import simplifile
import yumemi_gen
import yumemi_gen/internal/stop

const fixture = "gen/fixtures/quota"

@external(javascript, "./yumemi_s1_test_ffi.mjs", "copy_app")
fn copy_app(from: String) -> String

@external(javascript, "./yumemi_s1_test_ffi.mjs", "remove_app")
fn remove_app(dir: String) -> Nil

@external(javascript, "./yumemi_s1_test_ffi.mjs", "edit")
fn edit(dir: String, path: String, from: String, to: String) -> Bool

@external(javascript, "./yumemi_016_b6_test_ffi.mjs", "check")
fn check(which: String) -> String

/// Copies `from`, applies `edits`, and runs codegen, returning (exit_code, diagnostic_text, written_files).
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

fn has(files: List(#(String, String)), path: String) -> Bool {
  list.any(files, fn(file) { file.0 == path })
}

fn clause_71(lines: List(String)) -> List(String) {
  list.filter(lines, fn(line) { string.contains(line, "(article 71)") })
}

/// Verifies child node output contains at least one ok line and no NG lines.
fn all_ok(which: String) {
  let text = check(which)
  #(which, string.contains(text, "ok ")) |> should.equal(#(which, True))
  string.split(text, "\n")
  |> list.filter(fn(line) { !string.starts_with(line, "ok ") })
  |> should.equal([])
}

// -- Codegen --------------------------------------------------------------------

/// An app declaring `quotas` succeeds and emits the quota table in `http_runtime.mjs`, counter DDL/SQL defaults,
/// cleanup in both shells, and `limit` counting (`count`) in the Lambda shell.
pub fn quota_is_generated_test() {
  let #(code, lines, files) = generated(fixture, [])
  #(code, lines) |> should.equal(#(0, []))
  let http = text_of(files, "src/gen/http_runtime.mjs")
  string.contains(
    http,
    "const quotas=[{name:'search',services:['note_list','note_read'],party:3,browser:2,zone:'Asia/Tokyo'},{name:'post',services:['note_create'],party:1,browser:0,zone:'Asia/Tokyo'}];\n",
  )
  |> should.be_true
  string.contains(http, ",quotas});\n") |> should.be_true
  let ddl = text_of(files, "db/framework/counter.sql")
  string.contains(
    ddl,
    "CONSTRAINT counter_pkey PRIMARY KEY (name, key, window_start)",
  )
  |> should.be_true
  string.contains(
    ddl,
    "CREATE INDEX IF NOT EXISTS counter_window_start ON framework.counter (window_start);",
  )
  |> should.be_true
  let sql = text_of(files, "src/gen/sql.mjs")
  string.contains(
    sql,
    "INSERT INTO framework.counter(name,key,window_start,n) VALUES($1,$2,$3::timestamptz,1)\\nON CONFLICT (name,key,window_start) DO UPDATE SET n=framework.counter.n+1 RETURNING n;\\n",
  )
  |> should.be_true
  string.contains(
    sql,
    "DELETE FROM framework.counter WHERE window_start<$1::timestamptz;\\n",
  )
  |> should.be_true
  string.contains(
    text_of(files, "src/gen/shell.mjs"),
    "  execution.waitUntil(sweepCounters({db,run,at}));\n",
  )
  |> should.be_true
  let lambda = text_of(files, "src/gen/shell.lambda.mjs")
  string.contains(lambda, ",sweepCounters({db,run,at})];\n") |> should.be_true
  string.contains(
    lambda,
    "const count=(env,name,key,window)=>takeCount({db:database(env,observe),run,name,key,window});\n",
  )
  |> should.be_true
}

/// Committed fixture outputs match regenerated output byte-for-byte (`quota`, `lambda_target`, `challenge`).
pub fn regenerated_fixtures_match_test() {
  list.each(
    [
      #(fixture, "src/gen/http_runtime.mjs"),
      #(fixture, "src/gen/sql.mjs"),
      #(fixture, "src/gen/shell.mjs"),
      #(fixture, "src/gen/shell.lambda.mjs"),
      #(fixture, "src/gen/targets.json"),
      #(fixture, "db/framework/counter.sql"),
      #("gen/fixtures/lambda_target", "src/gen/shell.mjs"),
      #("gen/fixtures/lambda_target", "src/gen/shell.lambda.mjs"),
      #("gen/fixtures/lambda_target", "src/gen/sql.mjs"),
      #("gen/fixtures/lambda_target", "db/framework/counter.sql"),
      #("gen/fixtures/challenge", "src/gen/shell.lambda.mjs"),
      #("gen/fixtures/challenge", "db/framework/counter.sql"),
    ],
    fn(row) {
      let #(dir, path) = row
      let #(_, _, files) = generated(dir, [])
      let assert Ok(committed) = simplifile.read(dir <> "/" <> path)
      #(dir, path, text_of(files, path))
      |> should.equal(#(dir, path, committed))
    },
  )
}

/// Apps without `quotas` (`notes`) emit no counter table, SQL, cleanup, or quota table; `http_runtime.mjs` matches committed output
/// (the committed `sql.mjs` and `shell.mjs` in `notes` are older snapshots, so they are not compared here;
/// full-fixture diffs are verified against the baseline generator).
pub fn undeclared_app_has_no_counter_test() {
  let #(_, _, files) = generated("gen/fixtures/notes", [])
  has(files, "db/framework/counter.sql") |> should.be_false
  string.contains(text_of(files, "src/gen/sql.mjs"), "counter")
  |> should.be_false
  string.contains(text_of(files, "src/gen/shell.mjs"), "sweepCounters")
  |> should.be_false
  let http = text_of(files, "src/gen/http_runtime.mjs")
  string.contains(http, "quotas") |> should.be_false
  let assert Ok(committed) =
    simplifile.read("gen/fixtures/notes/src/gen/http_runtime.mjs")
  http |> should.equal(committed)
}

/// Workers-only apps (no `targets`) declaring `quotas` also use `framework.counter`: table, SQL, and Workers cleanup are emitted, no Lambda shell.
pub fn workers_only_quota_counts_test() {
  let #(code, lines, files) =
    generated(fixture, [
      #(
        "src/server.gleam",
        "pub const targets: List(server.Target) = [\n  server.Workers,\n  server.Lambda(faces: []),\n]\n",
        "",
      ),
    ])
  #(code, lines) |> should.equal(#(0, []))
  has(files, "db/framework/counter.sql") |> should.be_true
  has(files, "db/framework/cron_lease.sql") |> should.be_false
  has(files, "src/gen/shell.lambda.mjs") |> should.be_false
  let shell = text_of(files, "src/gen/shell.mjs")
  string.contains(shell, "import { purgeIdempotency, sweepCounters } from ")
  |> should.be_true
  // Without explicit targets the shell has no scheduled timestamp, so cleanup cuts windows using invocation time.
  string.contains(shell, "  execution.waitUntil(sweepCounters({db,run}));\n")
  |> should.be_true
}

// -- Article 71 ----------------------------------------------------------------

const server = "src/server.gleam"

const search =
  "    name: \"search\",\n    services: [\"note_list\", \"note_read\"],\n    party: 3,\n    browser: 2,\n    zone: \"Asia/Tokyo\","

fn search_with(name: String, services: String, party: String, zone: String) {
  "    name: \""
  <> name
  <> "\",\n    services: "
  <> services
  <> ",\n    party: "
  <> party
  <> ",\n    browser: 2,\n    zone: \""
  <> zone
  <> "\","
}

fn stops(text: String) -> #(Int, List(String)) {
  let #(code, lines, _) = generated(fixture, [#(server, search, text)])
  #(code, clause_71(lines))
}

const head = "[exit 4 contradiction] server.gleam: quotas \""

/// Validates quota name, services list, and limit shapes.
pub fn quota_shape_test() {
  stops(search_with("Search", "[\"note_list\"]", "3", "Asia/Tokyo"))
  |> should.equal(
    #(4, [
      head <> "Search\": name is not a [a-z_][a-z0-9_]* name (article 71)",
    ]),
  )
  stops(search_with("post", "[\"note_list\"]", "3", "Asia/Tokyo"))
  |> should.equal(
    #(4, [
      head <> "post\": name appears more than once in quotas (article 71)",
      head <> "post\": name appears more than once in quotas (article 71)",
    ]),
  )
  stops(search_with("search", "[]", "3", "Asia/Tokyo"))
  |> should.equal(#(4, [head <> "search\": services is empty (article 71)"]))
  stops(search_with("search", "[\"note_find\"]", "3", "Asia/Tokyo"))
  |> should.equal(
    #(4, [
      head
      <> "search\": \"note_find\" in services is not a Service (article 71)",
    ]),
  )
  stops(search_with("search", "[\"note_list\"]", "-1", "Asia/Tokyo"))
  |> should.equal(
    #(4, [
      head <> "search\": a limit (party or browser) is negative (article 71)",
    ]),
  )
}

/// `zone` must be a valid IANA timezone name (offsets, abbreviations, unknown names, and wrong casing exit 4).
/// `UTC` and `Area/Location` names are accepted (including aliases normalized by ICU).
pub fn quota_zone_test() {
  list.each(
    [
      "+09:00",
      "JST",
      "Asia/Nowhere",
      "asia/tokyo",
      "Asia/tokyo",
      "ASIA/TOKYO",
      "",
    ],
    fn(zone) {
      stops(search_with("search", "[\"note_list\"]", "3", zone))
      |> should.equal(
        #(4, [
          head
          <> "search\": the zone \""
          <> zone
          <> "\" is not an IANA time zone name (the form Asia/Tokyo or UTC, spelled with the right case) (article 71)",
        ]),
      )
    },
  )
  list.each(
    [
      "UTC", "America/New_York", "America/Argentina/Buenos_Aires", "Etc/GMT-9",
      "US/Eastern",
    ],
    fn(zone) {
      stops(search_with("search", "[\"note_list\"]", "3", zone))
      |> should.equal(#(0, []))
    },
  )
}

const browser_cookie =
  "pub const browser: server.BrowserCookie =\n  server.BrowserCookie(\n    cookie: \"_qb\",\n    key_binding: \"QUOTA_BROWSER_KEY\",\n    max_age_days: 400,\n    declarations: [],\n  )\n"

/// Quotas with `browser > 0` require a browser declaration: `browser: 2` without one exits 4,
/// while quotas where all limits have `browser: 0` pass without a browser declaration.
pub fn quota_browser_needs_cookie_test() {
  let #(code, lines, _) = generated(fixture, [#(server, browser_cookie, "")])
  #(code, clause_71(lines))
  |> should.equal(
    #(4, [
      head
      <> "search\": browser is above 0 but no browser mark (BrowserCookie) is declared, so anonymous requests always get 429 (article 71) — set browser to 0, or declare browser",
    ]),
  )
  let #(code, lines, _) =
    generated(fixture, [
      #(server, browser_cookie, ""),
      #(server, "    browser: 2,", "    browser: 0,"),
    ])
  #(code, clause_71(lines)) |> should.equal(#(0, []))
}

// -- Entry counting (child node) -----------------------------------------------

pub fn party_count_test() {
  all_ok("party")
}

pub fn browser_count_test() {
  all_ok("browser")
}

pub fn calendar_day_test() {
  all_ok("day")
}

pub fn count_order_test() {
  all_ok("order")
}

pub fn lambda_limit_test() {
  all_ok("lambda")
}

pub fn sweep_test() {
  all_ok("sweep")
}
