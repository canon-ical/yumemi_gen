//// Prevents duplicate `wakeDue` function declarations in `cron_runtime.mjs` that pass generation but fail wrangler build.
//// When two wake Services share the same suffix after dropping the leading word and the same read (e.g. `note_wake`
//// and `memo_wake` with `due`), both shortened to `wakeDue`. Only colliding jobs switch to the full Service name + read.
//// Non-colliding apps keep their existing short names (e.g. `wakeDue` in `both_targets`, `publishDue` in
//// `yumemi_016_b5_test`).
//// 

import gleam/list
import gleam/string
import gleeunit/should
import simplifile
import yumemi_gen
import yumemi_gen/internal/emit/back
import yumemi_gen/internal/model
import yumemi_gen/internal/stop

const fixture = "gen/fixtures/both_targets"

@external(javascript, "./yumemi_s1_test_ffi.mjs", "copy_app")
fn copy_app(from: String) -> String

@external(javascript, "./yumemi_s1_test_ffi.mjs", "remove_app")
fn remove_app(dir: String) -> Nil

@external(javascript, "./yumemi_s1_test_ffi.mjs", "edit")
fn edit(dir: String, path: String, from: String, to: String) -> Bool

@external(javascript, "./yumemi_019_y4_test_ffi.mjs", "bundle")
fn bundle(dir: String, entries: String) -> String

const bundled = [
  "src/gen/cron_runtime.mjs", "src/gen/shell.mjs", "src/gen/shell.lambda.mjs",
]

fn text_of(files: List(#(String, String)), path: String) -> String {
  let assert Ok(#(_, text)) = list.find(files, fn(file) { file.0 == path })
  text
}

/// Counts non-overlapping occurrences.
fn count(text: String, part: String) -> Int {
  list.length(string.split(text, part)) - 1
}

fn write(dir: String, path: String, text: String) -> Nil {
  let full = dir <> "/" <> path
  let parent =
    string.split(full, "/")
    |> list.reverse
    |> list.drop(1)
    |> list.reverse
    |> string.join("/")
  let assert Ok(_) = simplifile.create_directory_all(parent)
  let assert Ok(_) = simplifile.write(full, text)
  Nil
}

/// Copies `both_targets`, generates, writes outputs, and bundles `bundled` with esbuild. When `twin` is true,
/// adds a `memo_wake` Service mirroring `note_wake` and registers its `due` wake.
/// Returns `(generated_files, notes, bundle_output)`.
fn generated_and_bundled(
  twin: Bool,
) -> #(List(#(String, String)), List(String), String) {
  let dir = copy_app(fixture)
  case twin {
    True -> {
      let assert Ok(module) =
        simplifile.read(fixture <> "/src/service/note_wake.gleam")
      write(
        dir,
        "src/service/memo_wake.gleam",
        string.replace(module, "note_wake", "memo_wake"),
      )
      ["due.sql", "root.sql"]
      |> list.each(fn(name) {
        let assert Ok(sql) =
          simplifile.read(fixture <> "/db/queries/note_wake/" <> name)
        write(dir, "db/queries/memo_wake/" <> name, sql)
      })
      edit(
        dir,
        "src/server.gleam",
        "  server.Wake(service: \"note_wake\", query: \"due\"),\n",
        "  server.Wake(service: \"note_wake\", query: \"due\"),\n  server.Wake(service: \"memo_wake\", query: \"due\"),\n",
      )
      |> should.be_true
    }
    False -> Nil
  }
  let assert Ok(#(files, notes)) = yumemi_gen.generate(dir)
  let files = list.map(files, fn(file) { #(file.path, file.text) })
  list.each(files, fn(file) { write(dir, file.0, file.1) })
  let out = bundle(dir, string.join(bundled, "\n"))
  remove_app(dir)
  #(files, list.map(notes, stop.line), out)
}

/// Two colliding wakes become `noteWakeDue` and `memoWakeDue`; both shells import and call those names,
/// and the generated cron JS and shells bundle cleanly with esbuild (no duplicate declarations).
pub fn colliding_wakes_get_distinct_job_names_test() {
  let #(files, notes, out) = generated_and_bundled(True)
  list.filter(notes, fn(line) { !string.starts_with(line, "[exit 0 ") })
  |> should.equal([])
  // Check bundling before name assertions so a broken generator is caught by esbuild's duplicate declaration error.
  string.split(out, "\n")
  |> should.equal(list.map(bundled, fn(path) { "ok " <> path }))
  let cron = text_of(files, "src/gen/cron_runtime.mjs")
  count(cron, "export async function noteWakeDue(") |> should.equal(1)
  count(cron, "export async function memoWakeDue(") |> should.equal(1)
  count(cron, "function wakeDue(") |> should.equal(0)
  string.contains(
    cron,
    "query:'note_wake/due',idKey:'note_id',db,env,at,run,invoke:invokeImpl,sweep:sweepImpl,codec:c,schedule,job:'noteWakeDue'});",
  )
  |> should.be_true
  string.contains(
    cron,
    "query:'memo_wake/due',idKey:'note_id',db,env,at,run,invoke:invokeImpl,sweep:sweepImpl,codec:c,schedule,job:'memoWakeDue'});",
  )
  |> should.be_true
  let calls =
    "noteWakeDue(db,t,at,undefined,undefined,controller.cron),memoWakeDue(db,t,at,undefined,undefined,controller.cron)"
  let shell = text_of(files, "src/gen/shell.mjs")
  string.contains(
    shell,
    "import { noteWakeDue, memoWakeDue } from './cron_runtime.mjs';",
  )
  |> should.be_true
  string.contains(shell, calls) |> should.be_true
  let lambda = text_of(files, "src/gen/shell.lambda.mjs")
  string.contains(
    lambda,
    "import { noteWakeDue, memoWakeDue } from './cron_runtime.mjs';",
  )
  |> should.be_true
  string.contains(lambda, string.replace(calls, "controller.cron", "cron"))
  |> should.be_true
}

/// Only colliding jobs are renamed: a single wake (`both_targets`) keeps `wakeDue`, matching the committed fixture
/// byte-for-byte and bundling cleanly.
pub fn single_wake_keeps_the_fixture_test() {
  let #(files, _, out) = generated_and_bundled(False)
  bundled
  |> list.each(fn(path) {
    let assert Ok(committed) = simplifile.read(fixture <> "/" <> path)
    #(path, text_of(files, path) == committed) |> should.equal(#(path, True))
  })
  count(
    text_of(files, "src/gen/cron_runtime.mjs"),
    "export async function wakeDue(",
  )
  |> should.equal(1)
  string.split(out, "\n")
  |> should.equal(list.map(bundled, fn(path) { "ok " <> path }))
}

/// Jobs that still collide even with full names (`x_a_b` + `c` vs `x_a` + `b_c` -> `xABC`) stop with exit 4.
/// A `Rekey` job `rekeyS` and `EachDue(x_rekey, s)` disambiguate by lengthening `EachDue`.
pub fn job_names_that_still_collide_stop_test() {
  back.job_names([
    model.EachDue(service: "x_a_b", query: "c"),
    model.EachDue(service: "y_a", query: "b_c"),
  ])
  |> should.equal(["xABC", "yABC"])
  back.job_name_notes([
    model.EachDue(service: "x_a_b", query: "c"),
    model.EachDue(service: "y_a", query: "b_c"),
  ])
  |> should.equal([])
  back.job_name_notes([
    model.EachDue(service: "x_a_b", query: "c"),
    model.EachDue(service: "x_a", query: "b_c"),
  ])
  |> list.map(stop.line)
  |> should.equal([
    "[exit 4 contradiction] server.gleam: cron: two jobs get the same function name in src/gen/cron_runtime.mjs (xABC) — rename one of their Services",
  ])
  back.job_names([
    model.RekeyJob(seal: "s"),
    model.EachDue(service: "x_rekey", query: "s"),
  ])
  |> should.equal(["rekeyS", "xRekeyS"])
}
