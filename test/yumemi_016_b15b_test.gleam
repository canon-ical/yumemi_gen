//// 0.16.0 `Idempotent(enabled: False)`, per-entry `Origins`, pageview sink path checks,
//// and reading `t.vars`/`t.secret` instead of raw env. Covers generated tables (`idempotencyOff`, `origins`),
//// `reader.record_of`, and entry checks (`http.mjs` via `yumemi_016_b15b_check.mjs`).

import glance
import gleam/list
import gleam/option
import gleam/string
import gleeunit/should
import yumemi_gen
import yumemi_gen/internal/reader
import yumemi_gen/internal/source
import yumemi_gen/internal/stop

const notes = "gen/fixtures/notes"

@external(javascript, "./yumemi_s1_test_ffi.mjs", "copy_app")
fn copy_app(from: String) -> String

@external(javascript, "./yumemi_s1_test_ffi.mjs", "remove_app")
fn remove_app(dir: String) -> Nil

@external(javascript, "./yumemi_s1_test_ffi.mjs", "edit")
fn edit(dir: String, path: String, from: String, to: String) -> Bool

@external(javascript, "./yumemi_016_b15b_test_ffi.mjs", "check")
fn check(which: String) -> String

fn generated(
  edits: List(#(String, String, String)),
) -> #(Int, List(String), String) {
  let dir = copy_app(notes)
  list.each(edits, fn(item) {
    let #(path, from, to) = item
    edit(dir, path, from, to) |> should.be_true
  })
  let assert Ok(#(files, found)) = yumemi_gen.generate(dir)
  remove_app(dir)
  let http = case
    list.find(files, fn(file) { file.path == "src/gen/http_runtime.mjs" })
  {
    Ok(file) -> file.text
    Error(_) -> ""
  }
  #(stop.worst(found), list.map(found, stop.line), http)
}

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

fn quiet(lines: List(String)) -> List(String) {
  list.filter(lines, fn(line) { !string.contains(line, "[exit 0 warning]") })
}

fn says(lines: List(String), text: String) -> Bool {
  list.any(lines, fn(line) { string.contains(line, text) })
}

// ── Generation: Idempotent ───────────────────────────────────────────────────

/// `Idempotent(enabled: False)` succeeds and emits the `idempotencyOff` table to the entry runtime.
pub fn idempotent_off_is_generated_test() {
  let #(code, lines, http) =
    generated(intake(
      "server.Idempotent(service: \"note_create\", enabled: False)",
    ))
  quiet(lines) |> should.equal([])
  code |> should.equal(0)
  string.contains(http, "const idempotencyOff=['note_create'];\n")
  |> should.be_true
  string.contains(
    http,
    ",subjectFree,apiKeyPattern:keyPattern,idempotencyOff});\n",
  )
  |> should.be_true
}

/// `enabled: True` matches the default and is omitted from the table.
pub fn idempotent_on_is_the_default_test() {
  let #(code, lines, http) =
    generated(intake(
      "server.Idempotent(service: \"note_create\", enabled: True)",
    ))
  quiet(lines) |> should.equal([])
  code |> should.equal(0)
  string.contains(http, "idempotencyOff") |> should.be_false
}

/// Unknown Service, read Service, or conflicting True/False entries fail with exit 4.
pub fn idempotent_conflicts_stop_test() {
  let #(code, lines, _) =
    generated(intake(
      "server.Idempotent(service: \"no_such\", enabled: False), server.Idempotent(service: \"note_list\", enabled: False), server.Idempotent(service: \"note_edit\", enabled: False), server.Idempotent(service: \"note_edit\", enabled: True)",
    ))
  code |> should.equal(4)
  says(lines, "Idempotent(service: \"no_such\"): no such Service")
  |> should.be_true
  says(lines, "Idempotent(service: \"note_list\"): the Service is a read")
  |> should.be_true
  says(
    lines,
    "Idempotent(service: \"note_edit\") appears with both enabled: True and enabled: False",
  )
  |> should.be_true
}

// ── Generation: Origins ──────────────────────────────────────────────────────

/// `Origins` succeeds and emits the `origins` table (entry name -> env name) to the entry runtime.
pub fn origins_is_generated_test() {
  let #(code, lines, http) =
    generated(intake("server.Origins(entry: \"api\", env: \"API_ORIGINS\")"))
  quiet(lines) |> should.equal([])
  code |> should.equal(0)
  string.contains(http, "const origins={api:'API_ORIGINS'};\n")
  |> should.be_true
  string.contains(http, ",subjectFree,apiKeyPattern:keyPattern,origins});\n")
  |> should.be_true
}

/// Unknown entry or duplicate entries fail with exit 4.
pub fn origins_conflicts_stop_test() {
  let #(code, lines, _) =
    generated(intake(
      "server.Origins(entry: \"no_such\", env: \"A\"), server.Origins(entry: \"api\", env: \"A\"), server.Origins(entry: \"api\", env: \"B\")",
    ))
  code |> should.equal(4)
  says(lines, "Origins(entry: \"no_such\"): no such entry") |> should.be_true
  says(lines, "Origins(entry: \"api\") appears more than once")
  |> should.be_true
}

/// All three declarations may coexist; tables preserve declaration order.
pub fn all_intake_words_together_test() {
  let #(code, lines, http) =
    generated(intake(
      "server.EmptyIsNone(service: \"note_create\"), server.Idempotent(service: \"note_create\", enabled: False), server.Origins(entry: \"api\", env: \"API_ORIGINS\")",
    ))
  quiet(lines) |> should.equal([])
  code |> should.equal(0)
  string.contains(
    http,
    ",subjectFree,apiKeyPattern:keyPattern,emptyIsNone,idempotencyOff,origins});\n",
  )
  |> should.be_true
}

/// Apps without declarations omit `idempotencyOff` and `origins` from `http_runtime.mjs`.
pub fn undeclared_app_has_no_b15b_words_test() {
  let #(code, _, http) = generated([])
  code |> should.equal(0)
  string.contains(http, "idempotencyOff") |> should.be_false
  string.contains(http, "origins") |> should.be_false
}

// ── Record classification (shared between back and live) ─────────────────────

fn unit(path: String, text: String) -> source.Unit {
  let assert Ok(module) = glance.module(text)
  source.Unit(path: path, text: text, module: module)
}

/// `reader.record_of`: app unit types with one constructor, all-named fields, non-opaque. `gen/types/*` and `yumemi/*` are value types.
/// Hand-placed records under `src/gen/` also classify as records consistently across back and live.
pub fn record_of_is_one_line_test() {
  let text =
    "pub type Meta {\n  Meta(a: String, b: Int)\n}\npub type Sum {\n  One(a: String)\n  Two(b: String)\n}\npub opaque type Hidden {\n  Hidden(a: String)\n}\npub type Bare {\n  Bare(String)\n}\npub type Box(a) {\n  Box(item: a)\n}\n"
  let units = [
    unit("service/note_create", text),
    unit("gen/hand", text),
    unit("gen/types/link_id", text),
  ]
  let is = fn(path, name) {
    option.is_some(reader.record_of(units, path, name))
  }
  is("service/note_create", "Meta") |> should.be_true
  is("gen/hand", "Meta") |> should.be_true
  is("gen/types/link_id", "Meta") |> should.be_false
  is("yumemi/party", "Meta") |> should.be_false
  is("service/note_create", "Sum") |> should.be_false
  is("service/note_create", "Hidden") |> should.be_false
  is("service/note_create", "Bare") |> should.be_false
  is("service/no_such", "Meta") |> should.be_false
  // Generic records also classify as records (back prompts for a hook; live sends as JSON)
  is("service/note_create", "Box") |> should.be_true
}

/// Args using a generic record fail on back with exit 4 (prompting for a hook).
pub fn record_with_type_parameters_stops_test() {
  let #(code, lines, _) =
    generated([
      #(
        "src/service/note_create.gleam",
        "  Args(title: NoteTitle, body: NoteBody)\n}",
        "  Args(title: NoteTitle, body: NoteBody, box: Box(String))\n}\n\npub type Box(a) {\n  Box(item: a)\n}",
      ),
    ])
  code |> should.equal(4)
  says(lines, "service/note_create.Box is a record with type parameters")
  |> should.be_true
}

// ── Entry checks (child Node) ────────────────────────────────────────────────

fn all_ok(output: String) -> Nil {
  let lines = string.split(output, "\n")
  list.filter(lines, fn(line) { !string.starts_with(line, "ok ") })
  |> should.equal([])
  { output != "" } |> should.be_true
}

/// Services in `idempotencyOff` neither read nor write idempotency records; others keep existing behavior.
pub fn idempotent_off_skips_the_record_test() {
  check("idempotent") |> all_ok
}

/// Entry host, cookie domain, isolate marker, MCP metadata, and Bearer resolve from Target alone (without raw env).
pub fn target_only_reaches_the_entry_test() {
  check("target") |> all_ok
}

/// Browser keys shorter than 32 characters are treated as absent.
pub fn short_browser_key_is_refused_test() {
  check("keys") |> all_ok
}

/// Writes and socket endpoints on `Origins` entries accept only origins listed in the env var.
pub fn origins_limit_the_entry_test() {
  check("origins") |> all_ok
}

/// The pageview sink ignores events whose path contains `?` or `#`.
pub fn pageview_path_is_a_pathname_test() {
  check("pageview") |> all_ok
}

/// `unnamed_type` failures log their message (SQLSTATE class 22 remains suppressed).
pub fn unnamed_type_message_is_logged_test() {
  check("log") |> all_ok
}

/// Live GET submissions encode JSON fields as a single JSON param and send empty lists as `[]`.
pub fn live_get_sends_json_fields_test() {
  check("live") |> all_ok
}
