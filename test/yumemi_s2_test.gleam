//// Outbox sweeping: requests that commit an outbox row trigger a sweep regardless of HTTP status,
//// and overlapping sweeps claim and send each row only once.

import gleam/list
import gleam/string
import gleeunit/should
import yumemi_gen

// ── fetch handler ──────────────────────────────────────────────────────────

@external(javascript, "./yumemi_s2_test_ffi.mjs", "fetch_sweeps")
fn fetch_sweeps() -> String

/// Requests that enqueue an outbox row via manual SQL or generated writes sweep once on 200, 500, or throw;
/// GET, rolled-back transactions, and failed statements sweep zero times; 202 keeps sweeping.
pub fn fetch_sweeps_when_outbox_is_written_test() {
  let out = fetch_sweeps()
  string.contains(out, "NG ") |> should.be_false
  string.contains(out, "STDERR") |> should.be_false
  string.split(out, "\n") |> list.length |> should.equal(9)
}

// ── sweep ────────────────────────────────────────────────────────────────────

@external(javascript, "./yumemi_s2_test_ffi.mjs", "concurrent_sweeps")
fn concurrent_sweeps() -> String

/// Overlapping sweeps only send rows claimed by `framework/outbox_claim`.
/// Without claiming (pre-0.11.6 behavior), the same fake DB double-sends every row.
pub fn overlapping_sweeps_send_each_row_once_test() {
  let out = concurrent_sweeps()
  string.contains(out, "NG ") |> should.be_false
  string.contains(out, "STDERR") |> should.be_false
  string.split(out, "\n") |> list.length |> should.equal(7)
}

// ── Generation: default claim query ────────────────────────────────────────

@external(javascript, "./yumemi_s1_test_ffi.mjs", "copy_app")
fn copy_app(from: String) -> String

@external(javascript, "./yumemi_s1_test_ffi.mjs", "remove_app")
fn remove_app(dir: String) -> Nil

@external(javascript, "./yumemi_s2_test_ffi.mjs", "write")
fn write(dir: String, path: String, text: String) -> Nil

fn sql_of(dir: String) -> String {
  let assert Ok(#(files, _)) = yumemi_gen.generate(dir)
  let assert Ok(file) =
    list.find(files, fn(file) { file.path == "src/gen/sql.mjs" })
  file.text
}

/// Uses the generated default `framework/outbox_claim` query unless the app provides a custom SQL override.
pub fn outbox_claim_default_and_app_override_test() {
  let dir = copy_app("gen/fixtures/article")
  let default = sql_of(dir)
  write(
    dir,
    "db/queries/framework/outbox_claim.sql",
    "UPDATE framework.outbox SET sent_at=now() WHERE id=$1 AND sent_at IS NULL RETURNING id;\n",
  )
  let starred = sql_of(dir)
  remove_app(dir)
  string.contains(
    default,
    "\"framework/outbox_claim\": \"-- GENERATED from framework.outbox_claim — do not edit\\nUPDATE framework.outbox SET sent_at=now() WHERE id=$1 AND done_at IS NULL\\nAND (sent_at IS NULL OR sent_at<now()-interval '1 hour') RETURNING id;\\n\"",
  )
  |> should.be_true
  string.contains(
    starred,
    "\"framework/outbox_claim\": \"UPDATE framework.outbox SET sent_at=now() WHERE id=$1 AND sent_at IS NULL RETURNING id;\\n\"",
  )
  |> should.be_true
  string.contains(starred, "GENERATED from framework.outbox_claim")
  |> should.be_false
}
