//// Regression tests for 0.12.2 fixes: create Services on Entities with DB-managed keys (`pub const auto_key = ["id"]`)
//// returning 400, and parameterized page sizes < 1 returning 503. App code is unchanged.
//// Uses `gen/fixtures/notes` (Note is an `auto_key` Entity).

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

@external(javascript, "./yumemi_0122b_test_ffi.mjs", "runtime_check")
fn runtime_check(which: String, verb: String) -> String

/// Copy the fixture, apply `edits`, generate, and return (exit_code, diagnostic_lines, written_files).
fn generated(
  edits: List(#(String, String, String)),
) -> #(Int, String, List(#(String, String))) {
  generated_from(fixture, edits)
}

fn generated_from(
  from: String,
  edits: List(#(String, String, String)),
) -> #(Int, String, List(#(String, String))) {
  let dir = copy_app(from)
  list.each(edits, fn(item) {
    let #(path, from, to) = item
    edit(dir, path, from, to) |> should.be_true
  })
  let result = yumemi_gen.generate(dir)
  remove_app(dir)
  case result {
    Ok(#(files, notes)) -> #(
      stop.worst(notes),
      string.join(list.map(notes, stop.line), "\n"),
      list.map(files, fn(file) { #(file.path, file.text) }),
    )
    Error(note) -> #(stop.code(note.class), stop.line(note), [])
  }
}

fn text_of(files: List(#(String, String)), path: String) -> String {
  let assert Ok(#(_, text)) = list.find(files, fn(file) { file.0 == path })
  text
}

/// Extract the `<name>:{..}` entry from the generated `runtime.mjs` verb table.
fn verb_line(files: List(#(String, String)), name: String) -> String {
  let assert Ok(line) =
    text_of(files, "src/gen/runtime.mjs")
    |> string.split("\n")
    |> list.find(fn(line) { string.starts_with(line, " " <> name <> ":{key:") })
  line
}

fn ok_lines(out: String, count: Int) -> Nil {
  string.contains(out, "NG ") |> should.be_false
  string.contains(out, "STDERR") |> should.be_false
  string.split(out, "\n") |> list.length |> should.equal(count)
}

// ── auto_key ────────────────────────────────────────────────────────────

/// An `auto_key` key is absent from Draft; staging the create verb allocates it from the request seed and passes it to INSERT.
/// The created value (`NoteCreated`) carries that allocated key. Previously INSERT relied on the DB DEFAULT and built
/// the created value before commit, failing with 400 in `c.parse('note_id', null)`.
pub fn auto_key_create_stages_a_runtime_key_test() {
  let #(code, _, files) = generated([])
  code |> should.equal(0)
  text_of(files, "src/gen/draft/note.gleam")
  |> string.contains("NoteDraft(\n    title: NoteTitle,")
  |> should.be_true
  text_of(files, "src/gen/sql.mjs")
  |> string.contains(
    "INSERT INTO app.note(id,title,body,created_at)\\nVALUES($1::uuid,$2,$3,$4::timestamptz) RETURNING id,title,body,created_at;",
  )
  |> should.be_true
  runtime_check("auto", verb_line(files, "create_note")) |> ok_lines(5)
}

/// Reject `auto_key` keys that are not Uuid (serial or string), since allocation only supports UUIDs.
pub fn auto_key_on_a_non_uuid_key_stops_test() {
  let #(code, reason, _) =
    generated([
      #(
        "src/types.gleam",
        "note_id: Spec = Uuid",
        "note_id: Spec = Text(min: 1, max: 40)",
      ),
    ])
  code |> should.equal(4)
  string.contains(reason, "entity/note: the key of auto_key is not a Uuid: id")
  |> should.be_true
}

/// Reject composite `auto_key` keys (only a single key can be allocated without corrupting the created value).
pub fn auto_key_on_a_composite_key_stops_test() {
  let #(code, reason, _) =
    generated_from("gen/fixtures/flag", [
      #(
        "src/entity/chunk.gleam",
        "pub const collection: String = \"chunks\"",
        "pub const collection: String = \"chunks\"\n\npub const auto_key: List(String) = [\"a\"]",
      ),
    ])
  code |> should.equal(4)
  string.contains(
    reason,
    "entity/chunk: auto_key works only on a key of one Property",
  )
  |> should.be_true
}

// ── Parameterized page size < 1 ──────────────────────────────────────────────

/// Parameterized pages also record the parameter name (`sizeField`) in keyset; the runtime rejects size < 1
/// before running SQL with 400 `invalid_argument` (field = parameter name), avoiding a 503 `unavailable`
/// from a `TypeError` in `cursorText(keyset, undefined)`.
pub fn page_size_below_one_is_invalid_argument_test() {
  let #(_, _, files) = generated([])
  text_of(files, "src/gen/runtime.mjs")
  |> string.contains(
    "keyset:{size:20,sizeArg:0,sizeField:'limit',uniform:true,",
  )
  |> should.be_true
  runtime_check("size", "") |> ok_lines(5)
}
