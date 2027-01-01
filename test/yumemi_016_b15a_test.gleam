//// 0.16.0 `EmptyIsNone` (treat empty strings as None) and nested record Args.
//// Tests both generated tables (`['record', ...]` in `args`, plus `emptyIsNone`) and entry decoding
//// (`http.mjs` `decodeArg` via `yumemi_016_b15a_check.mjs` in child Node).

import gleam/list
import gleam/string
import gleeunit/should
import yumemi_gen
import yumemi_gen/internal/stop

const notes = "gen/fixtures/notes"

@external(javascript, "./yumemi_s1_test_ffi.mjs", "copy_app")
fn copy_app(from: String) -> String

@external(javascript, "./yumemi_s1_test_ffi.mjs", "remove_app")
fn remove_app(dir: String) -> Nil

@external(javascript, "./yumemi_s1_test_ffi.mjs", "edit")
fn edit(dir: String, path: String, from: String, to: String) -> Bool

@external(javascript, "./yumemi_016_b15a_test_ffi.mjs", "check")
fn check(which: String) -> String

fn generated(
  edits: List(#(String, String, String)),
) -> #(Int, List(stop.Note), List(#(String, String))) {
  let dir = copy_app(notes)
  list.each(edits, fn(item) {
    let #(path, from, to) = item
    edit(dir, path, from, to) |> should.be_true
  })
  let assert Ok(#(files, found)) = yumemi_gen.generate(dir)
  remove_app(dir)
  #(
    stop.worst(found),
    found,
    list.map(files, fn(file) { #(file.path, file.text) }),
  )
}

fn text_of(files: List(#(String, String)), path: String) -> String {
  let assert Ok(#(_, text)) = list.find(files, fn(file) { file.0 == path })
  text
}

fn args_line(files: List(#(String, String))) -> String {
  let assert Ok(line) =
    text_of(files, "src/gen/http_runtime.mjs")
    |> string.split("\n")
    |> list.find(fn(line) { string.starts_with(line, " note_create:[") })
  line
}

const record_args = [
  #(
    "src/service/note_create.gleam",
    "  Args(title: NoteTitle, body: NoteBody)\n}",
    "  Args(title: NoteTitle, body: NoteBody, meta: Meta, extra: Option(Meta), many: List(Inner))\n}\n\npub type Meta {\n  Meta(tags: List(String), memo: Option(String), inner: Inner, size: Int)\n}\n\npub type Inner {\n  Inner(on: Bool, note: Option(String))\n}",
  ),
]

const with_option = [
  #(
    "src/service/note_create.gleam",
    "import yumemi/effect",
    "import gleam/option.{type Option}\nimport yumemi/effect",
  ),
]

fn intake(text: String) -> List(#(String, String, String)) {
  [
    #(
      "src/server.gleam",
      "// ★ src/server.gleam",
      "import yumemi/server\n\npub const intake: List(server.Intake) = ["
        <> text
        <> "]\n\n// ★ src/server.gleam",
    ),
  ]
}

// ── Generation: record vocabulary ────────────────────────────────────────────

/// Non-recursive records expand nested records, Option, List, and value types into the `args` table
/// and include constructor modules in `modules`.
pub fn record_arg_is_written_into_args_table_test() {
  let #(code, found, files) = generated(list.append(with_option, record_args))
  list.map(found, stop.line)
  |> list.filter(fn(line) { !string.contains(line, "[exit 0 warning]") })
  |> should.equal([])
  code |> should.equal(0)
  let line = args_line(files)
  line
  |> string.contains(
    "['meta',['record','service/note_create','Meta',[['tags',['list',['text']]],['memo',['option',['text']]],['inner',['record','service/note_create','Inner',",
  )
  |> should.be_true
  line
  |> string.contains(
    "['extra',['option',['record','service/note_create','Meta',",
  )
  |> should.be_true
  line
  |> string.contains("['many',['list',['record','service/note_create','Inner',")
  |> should.be_true
  let http = text_of(files, "src/gen/http_runtime.mjs")
  string.contains(
    http,
    "import * as m_service_note_create from '../service/note_create.mjs';",
  )
  |> should.be_true
  string.contains(http, "'service/note_create':m_service_note_create")
  |> should.be_true
}

/// Records may reference types from other modules (resolved using the defining module's imports).
pub fn record_in_another_module_test() {
  let #(code, _, files) =
    generated(
      list.append(with_option, [
        #(
          "src/service/note_create.gleam",
          "import yumemi/effect",
          "import service/note_edit\nimport yumemi/effect",
        ),
        #(
          "src/service/note_create.gleam",
          "  Args(title: NoteTitle, body: NoteBody)\n}",
          "  Args(title: NoteTitle, body: NoteBody, place: note_edit.Place)\n}",
        ),
        #(
          "src/service/note_edit.gleam",
          "pub type Error",
          "pub type Place {\n  Place(city: String, zip: Option(String))\n}\n\npub type Error",
        ),
        #(
          "src/service/note_edit.gleam",
          "import yumemi/effect",
          "import gleam/option.{type Option}\nimport yumemi/effect",
        ),
      ]),
    )
  code |> should.equal(0)
  args_line(files)
  |> string.contains(
    "['place',['record','service/note_edit','Place',[['city',['text']],['zip',['option',['text']]]]]]",
  )
  |> should.be_true
  text_of(files, "src/gen/http_runtime.mjs")
  |> string.contains(
    "import * as m_service_note_edit from '../service/note_edit.mjs';",
  )
  |> should.be_true
}

/// Self-recursive records and records with underivable field types (tuples) fail with exit 4 suggesting `hook arg_<field>`.
pub fn record_that_cannot_be_derived_stops_test() {
  let #(code, found, _) =
    generated([
      #(
        "src/service/note_create.gleam",
        "  Args(title: NoteTitle, body: NoteBody)\n}",
        "  Args(title: NoteTitle, body: NoteBody, tree: Tree)\n}\n\npub type Tree {\n  Tree(name: String, kids: List(Tree))\n}",
      ),
    ])
  code |> should.equal(4)
  let lines = list.map(found, stop.line)
  list.any(lines, fn(line) {
    string.contains(
      line,
      "note_create.tree: cannot derive a decoder from its type",
    )
    && string.contains(line, " is a record that has itself as a field")
  })
  |> should.be_true
}

// ── Generation: EmptyIsNone ──────────────────────────────────────────────────

/// Declaring `EmptyIsNone` succeeds and emits the `emptyIsNone` table to the entry runtime.
pub fn empty_is_none_is_generated_test() {
  let #(code, found, files) =
    generated(intake("server.EmptyIsNone(service: \"note_create\")"))
  list.map(found, stop.line)
  |> list.filter(fn(line) { !string.contains(line, "[exit 0 warning]") })
  |> should.equal([])
  code |> should.equal(0)
  let http = text_of(files, "src/gen/http_runtime.mjs")
  string.contains(http, "const emptyIsNone=['note_create'];\n")
  |> should.be_true
  string.contains(
    http,
    ",subjectFree,apiKeyPattern:keyPattern,emptyIsNone});\n",
  )
  |> should.be_true
}

/// Apps without declarations omit `emptyIsNone` from `http_runtime.mjs`.
pub fn undeclared_app_has_no_empty_is_none_test() {
  let #(code, _, files) = generated([])
  code |> should.equal(0)
  text_of(files, "src/gen/http_runtime.mjs")
  |> string.contains("emptyIsNone")
  |> should.be_false
}

/// Referencing an unknown Service fails with exit 4 naming it.
pub fn empty_is_none_names_an_unknown_service_test() {
  let #(code, found, _) =
    generated(intake("server.EmptyIsNone(service: \"no_such\")"))
  code |> should.equal(4)
  list.map(found, stop.line)
  |> list.any(fn(line) {
    string.contains(line, "EmptyIsNone(service: \"no_such\"): no such Service")
  })
  |> should.be_true
}

// ── Entry decoding (child Node) ──────────────────────────────────────────────

fn all_ok(output: String) -> Nil {
  let lines = string.split(output, "\n")
  list.filter(lines, fn(line) { !string.starts_with(line, "ok ") })
  |> should.equal([])
  { output != "" } |> should.be_true
}

/// `EmptyIsNone` toggles how `''` is decoded.
pub fn empty_is_none_splits_the_reading_of_empty_test() {
  check("empty") |> all_ok
}

/// Nested records decode properly and report the field path on errors (POST body and GET query).
pub fn nested_record_args_are_decoded_test() {
  check("record") |> all_ok
}

/// Live form submission sends record fields as JSON bodies (POST).
pub fn live_sends_a_record_as_json_test() {
  check("live") |> all_ok
}
