//// Regression tests for four 0.12.2 fixes allowing a minimal app to generate, boot, and list without changing app code:
//// (1) look up entry hosts by entry name, (2) point `gen/verb.gleam` FFI to generated output,
//// (3) resolve imports when queue kinds or subject Entities are absent, (4) slice `Paged(size: Param(..))` by per-request size.
//// Uses `gen/fixtures/notes` (Host `ApiHost`, entry `api`, no queues/subjects, no hand-written bridges).

import gleam/list
import gleam/string
import gleeunit/should
import yumemi_gen
import yumemi_gen/internal/stop

const fixture = "gen/fixtures/notes"

@external(javascript, "./yumemi_s1_test_ffi.mjs", "copy_app")
fn copy_app(from: String) -> String

@external(javascript, "./yumemi_s1_test_ffi.mjs", "remove_app")
fn remove_app(dir: String) -> Nil

@external(javascript, "./yumemi_s1_test_ffi.mjs", "edit")
fn edit(dir: String, path: String, from: String, to: String) -> Bool

@external(javascript, "./yumemi_0122_test_ffi.mjs", "runtime_check")
fn runtime_check(which: String) -> String

@external(javascript, "./yumemi_0122_test_ffi.mjs", "unresolved_imports")
fn unresolved_imports(
  dir: String,
  paths: List(String),
  texts: List(String),
) -> String

/// Copy the fixture, apply `edits`, generate, and return (exit_code, written_files, missing_imports).
fn generated(
  edits: List(#(String, String, String)),
) -> #(Int, List(#(String, String)), String) {
  let dir = copy_app(fixture)
  list.each(edits, fn(item) {
    let #(path, from, to) = item
    edit(dir, path, from, to) |> should.be_true
  })
  let assert Ok(#(files, notes)) = yumemi_gen.generate(dir)
  let pairs = list.map(files, fn(file) { #(file.path, file.text) })
  let missing =
    unresolved_imports(
      dir,
      list.map(pairs, fn(pair) { pair.0 }),
      list.map(pairs, fn(pair) { pair.1 }),
    )
  remove_app(dir)
  #(stop.worst(notes), pairs, missing)
}

fn text_of(files: List(#(String, String)), path: String) -> String {
  let assert Ok(#(_, text)) = list.find(files, fn(file) { file.0 == path })
  text
}

fn has(files: List(#(String, String)), path: String) -> Bool {
  list.any(files, fn(file) { file.0 == path })
}

fn ok_lines(out: String, count: Int) -> Nil {
  string.contains(out, "NG ") |> should.be_false
  string.contains(out, "STDERR") |> should.be_false
  string.split(out, "\n") |> list.length |> should.equal(count)
}

// ── 1. Entry host lookup ─────────────────────────────────────────────────────

/// Generated `hosts` maps entry name -> `<NAME>_HOST`, and the runtime looks it up by entry name.
/// Previously looking up by Host variant name (`ApiHost` -> `api_host`) returned 404 for every request on entry `api`.
/// An entry with no host variants (`hosts: []`) still matches no host.
pub fn entrance_host_follows_the_entry_name_test() {
  let #(code, files, _) = generated([])
  code |> should.equal(0)
  text_of(files, "src/gen/http_runtime.mjs")
  |> string.contains("const hosts={api:'API_HOST'};")
  |> should.be_true
  runtime_check("host") |> ok_lines(6)
}

// ── 2 & 3. Generated import resolution ───────────────────────────────────────

/// `src/gen/verb.gleam`'s `stage` imports from the generated `src/gen/operations_ffi.mjs`.
/// Previously it pointed to `../operations_ffi.mjs`, breaking bundles in apps without a hand-written bridge.
pub fn verb_stage_comes_from_the_generated_ffi_test() {
  let #(_, files, _) = generated([])
  let verb = text_of(files, "src/gen/verb.gleam")
  string.contains(
    verb,
    "@external(javascript, \"./operations_ffi.mjs\", \"stage\")",
  )
  |> should.be_true
  string.contains(verb, "../operations_ffi.mjs") |> should.be_false
  text_of(files, "src/gen/operations_ffi.mjs")
  |> string.contains("export { stage,")
  |> should.be_true
}

/// Emit `src/gen/queue_runtime.mjs` even without queue kinds (shell imports `sweep` / `consume`).
/// Without any kinds, `sweep` sends nothing.
pub fn no_queue_kind_still_writes_the_queue_runtime_test() {
  let #(_, files, _) = generated([])
  text_of(files, "src/gen/shell.mjs")
  |> string.contains("import { sweep,consume } from './queue_runtime.mjs';")
  |> should.be_true
  let queue = text_of(files, "src/gen/queue_runtime.mjs")
  string.contains(queue, "export const registeredKinds=[];") |> should.be_true
  string.contains(queue, "export const sweep=") |> should.be_true
  string.contains(queue, "export const consume=") |> should.be_true
  // Also skip outbox SQL and runtime reads (do not require framework outbox tables when there are no kinds)
  string.contains(queue, "outbox.mjs") |> should.be_false
  string.contains(queue, "import") |> should.be_false
}

/// Without a subject Entity, `runtime.mjs` does not import `./subject.mjs` (`gen/subject.gleam` is absent).
/// With a subject Entity, it imports `./subject.mjs` and emits `gen/subject.gleam` as before.
pub fn subject_import_follows_the_subject_file_test() {
  let #(_, files, _) = generated([])
  has(files, "src/gen/subject.gleam") |> should.be_false
  text_of(files, "src/gen/runtime.mjs")
  |> string.contains("subject.mjs")
  |> should.be_false
  let #(_, files, missing) =
    generated([
      #(
        "src/entity/note.gleam",
        "pub const collection",
        "pub const subject = True\n\npub const collection",
      ),
    ])
  has(files, "src/gen/subject.gleam") |> should.be_true
  text_of(files, "src/gen/runtime.mjs")
  |> string.contains("import * as subject from './subject.mjs';\n")
  |> should.be_true
  missing |> should.equal("")
}

/// Every relative import and `@external` target in generated output exists in generated files or app code (no hand-written bridges).
pub fn every_generated_import_resolves_test() {
  let #(code, _, missing) = generated([])
  code |> should.equal(0)
  missing |> should.equal("")
}

// ── 4 Paged(size: Param(..)) ────────────────────────────────────────────

/// Parameterized pages store the parameter position (`sizeArg`) in keyset and slice using the same value passed to `LIMIT $n + 1`.
/// Previously a hardcoded 20 caused limit != 20 to return limit+1 rows with `next: null`.
pub fn page_size_hole_cuts_the_page_test() {
  let #(_, files, _) = generated([])
  let runtime = text_of(files, "src/gen/runtime.mjs")
  string.contains(
    runtime,
    "'note_list/items':{key:'note_list/items',args:[['enc'],['cursor']],allow:[],out:['page',['entity','note']],keyset:{size:20,sizeArg:0,",
  )
  |> should.be_true
  text_of(files, "src/gen/sql.mjs")
  |> string.contains("LIMIT $1 + 1;")
  |> should.be_true
  runtime_check("page") |> ok_lines(10)
}

/// Constant-size pages (`Paged(size: Num(5), ..)`) keep existing behavior: slice by keyset size with no `sizeArg`.
pub fn constant_page_size_is_unchanged_test() {
  let #(code, files, _) =
    generated([
      #("src/service/note_list.gleam", "size: q.Param(Limit)", "size: q.Num(5)"),
    ])
  code |> should.equal(0)
  let runtime = text_of(files, "src/gen/runtime.mjs")
  string.contains(runtime, "keyset:{size:5,uniform:true,") |> should.be_true
  string.contains(runtime, "sizeArg") |> should.be_false
  text_of(files, "src/gen/sql.mjs")
  |> string.contains("LIMIT 6;")
  |> should.be_true
}
