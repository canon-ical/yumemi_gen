//// End-to-end dual-target parity test. Copies `gen/fixtures/both_targets` (targets [Workers, Lambda],
//// public face, read/write Services, per-row wake, blobs, `before`, `edge`), builds the committed output,
//// and sends the same request sequence to Workers (app, face, and edge Workers on workerd) and Lambda
//// (generated `shell.lambda.mjs` with fake events). Execution lives in `yumemi_016_i1_check.mjs` (child node),
//// which also verifies `wrangler.jsonc` routes match `target/faces.mjs`. Also asserts committed outputs match the generator.

import gleam/list
import gleam/string
import gleeunit/should
import simplifile
import yumemi_gen

const fixture = "gen/fixtures/both_targets"

@external(javascript, "./yumemi_s1_test_ffi.mjs", "copy_app")
fn copy_app(from: String) -> String

@external(javascript, "./yumemi_s1_test_ffi.mjs", "remove_app")
fn remove_app(dir: String) -> Nil

@external(javascript, "./yumemi_016_i1_test_ffi.mjs", "i1_check")
fn i1_check() -> String

/// Status and body match across both targets for read, write, wake, face page, static file, blob, `before`, and health;
/// wake runs only once across both targets; wrangler routes and generated routing match (60 checks total).
pub fn both_targets_answer_the_same_test() {
  let out = i1_check()
  string.split(out, "\n")
  |> list.filter(fn(line) { !string.starts_with(line, "ok ") })
  |> should.equal([])
  string.split(out, "\n") |> list.length |> should.equal(60)
}

/// Committed generated outputs (app `src/gen/**`, `db/**`; face `src/gen/**`, `priv/static/_yumemi/**`) match current generator output.
/// Fails if a file was edited without regenerating. `.gleam` files are formatted after generation (changing import order),
/// so only existence is checked for `.gleam`; other files (`.mjs`, `.json`, `.sql`, `.css`) are compared byte-for-byte.
/// `db/queries/verb/` is excluded (SQL lives in `sql.mjs`). Also checks that errors and warnings are unchanged.
pub fn regenerated_fixture_matches_test() {
  let dir = copy_app(fixture)
  let assert Ok(#(files, notes)) = yumemi_gen.generate(dir)
  remove_app(dir)
  { list.length(files) > 50 } |> should.be_true
  files
  |> list.filter(fn(file) { !string.starts_with(file.path, "db/queries/verb/") })
  |> list.each(fn(file) {
    let assert Ok(committed) = simplifile.read(fixture <> "/" <> file.path)
    case string.ends_with(file.path, ".gleam") {
      True -> Nil
      False -> #(file.path, file.text) |> should.equal(#(file.path, committed))
    }
  })
  // No errors; only the two expected warnings: face escape count and edge drop on Lambda.
  list.length(notes) |> should.equal(2)
}
