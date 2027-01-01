//// Human verification (`challenge` provider declaration and `Challenged(action)` requirement) and RAISE (P0001)
//// domain-error HTTP status. Codegen copies `gen/fixtures/challenge` (notes with `challenge`, `Challenged` on `note_create`,
//// and `[Workers, Lambda]`).
//// Entry verification (`http.mjs`) runs in `yumemi_016_b8_check.mjs` against fake spec and siteverify.

import gleam/list
import gleam/string
import gleeunit/should
import simplifile
import yumemi_gen
import yumemi_gen/internal/stop

const fixture = "gen/fixtures/challenge"

@external(javascript, "./yumemi_s1_test_ffi.mjs", "copy_app")
fn copy_app(from: String) -> String

@external(javascript, "./yumemi_s1_test_ffi.mjs", "remove_app")
fn remove_app(dir: String) -> Nil

@external(javascript, "./yumemi_s1_test_ffi.mjs", "edit")
fn edit(dir: String, path: String, from: String, to: String) -> Bool

@external(javascript, "./yumemi_016_b8_test_ffi.mjs", "check")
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

fn clause_70(lines: List(String)) -> List(String) {
  list.filter(lines, fn(line) { string.contains(line, "(article 70)") })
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

/// An app declaring `challenge` emits the provider table in `http_runtime.mjs` and both secret names in the Lambda env/secrets tables.
pub fn challenge_is_generated_test() {
  let #(code, lines, files) = generated(fixture, [])
  #(code, lines) |> should.equal(#(0, []))
  let http = text_of(files, "src/gen/http_runtime.mjs")
  string.contains(
    http,
    "const challenge={field:'challenge',secret:'CHALLENGE_SECRET',provider:'CHALLENGE_PROVIDER'};\n",
  )
  |> should.be_true
  string.contains(http, ",failures") |> should.be_false
  string.contains(http, ",challenge});\n") |> should.be_true
  let table = text_of(files, "src/gen/targets.json")
  string.contains(
    table,
    "\"name\": \"CHALLENGE_SECRET\",\n      \"kind\": \"secret\"",
  )
  |> should.be_true
  string.contains(
    table,
    "\"name\": \"CHALLENGE_PROVIDER\",\n      \"kind\": \"vars\"",
  )
  |> should.be_true
  // Flag permitting test secrets; the generated table marks it as non-production.
  string.contains(
    table,
    "\"name\": \"YUMEMI_CHALLENGE_TEST\",\n      \"kind\": \"vars\",\n      \"by\": \"app\",\n      \"source\": \"the challenge test flag (optional; only 1 accepts the provider's public test secret; do not set it in production)\"",
  )
  |> should.be_true
  string.contains(
    text_of(files, "src/gen/shell.lambda.mjs"),
    "const secrets=['CHALLENGE_SECRET', ",
  )
  |> should.be_true
}

/// Committed fixture output matches regenerated output byte-for-byte.
pub fn regenerated_fixture_matches_test() {
  let #(_, _, files) = generated(fixture, [])
  list.each(
    [
      "src/gen/http_runtime.mjs", "src/gen/registry.mjs", "src/gen/targets.json",
      "src/gen/shell.lambda.mjs", "src/gen/shell.mjs", "src/gen/build.mjs",
    ],
    fn(path) {
      let assert Ok(committed) = simplifile.read(fixture <> "/" <> path)
      #(path, text_of(files, path)) |> should.equal(#(path, committed))
    },
  )
}

/// Apps without `challenge` (`notes`) omit the provider table; `lambda_target` omits the test-secret flag row.
pub fn undeclared_app_has_no_challenge_test() {
  let #(_, _, files) = generated("gen/fixtures/lambda_target", [])
  let table = text_of(files, "src/gen/targets.json")
  string.contains(table, "\"name\": \"DATABASE_URL\"") |> should.be_true
  string.contains(table, "YUMEMI_CHALLENGE_TEST") |> should.be_false
  let #(_, _, files) = generated("gen/fixtures/notes", [])
  let http = text_of(files, "src/gen/http_runtime.mjs")
  string.contains(http, "challenge") |> should.be_false
  let assert Ok(committed) =
    simplifile.read("gen/fixtures/notes/src/gen/http_runtime.mjs")
  http |> should.equal(committed)
}

// -- Article 70 ----------------------------------------------------------------

const server = "src/server.gleam"

const create = "src/service/note_create.gleam"

const declared =
  "pub const challenge: server.Challenge = server.Challenge(\n  field: \"challenge\","

const required = "[Challenged(action: \"note_create\")]"

/// `Challenged` requires a `challenge` provider declaration.
pub fn challenged_needs_a_challenge_test() {
  let #(code, lines, _) =
    generated(fixture, [
      #(
        server,
        declared,
        "pub const unused: server.Challenge = server.Challenge(\n  field: \"challenge\",",
      ),
    ])
  code |> should.equal(4)
  clause_70(lines)
  |> should.equal([
    "[exit 4 contradiction] service.note_create requires Challenged: no provider is declared (article 70) — write pub const challenge: server.Challenge in src/server.gleam",
  ])
}

/// `action` must be a literal up to 32 alphanumeric/`_` chars supported by both providers (`-` is rejected since only Turnstile allows it).
pub fn challenged_action_shape_test() {
  let #(code, lines, _) =
    generated(fixture, [
      #(create, required, "[Challenged(action: \"note create\")]"),
    ])
  code |> should.equal(4)
  clause_70(lines)
  |> should.equal([
    "[exit 4 contradiction] service.note_create requires Challenged: the action \"note create\" is not a name of up to 32 letters, digits and _ (it would not fit both the Turnstile and the reCAPTCHA widget) (article 70)",
  ])
  let #(code, lines, _) =
    generated(fixture, [
      #(create, required, "[Challenged(action: \"note-create\")]"),
    ])
  code |> should.equal(4)
  clause_70(lines)
  |> should.equal([
    "[exit 4 contradiction] service.note_create requires Challenged: the action \"note-create\" is not a name of up to 32 letters, digits and _ (it would not fit both the Turnstile and the reCAPTCHA widget) (article 70)",
  ])
  let #(code, lines, _) =
    generated(fixture, [
      #(
        create,
        required,
        "[Challenged(action: action)]\n\nconst action = \"x\"",
      ),
    ])
  code |> should.equal(4)
  clause_70(lines)
  |> should.equal([
    "[exit 4 contradiction] service.note_create requires Challenged: write the action as a string literal (article 70)",
  ])
  let #(code, lines, _) =
    generated(fixture, [
      #(
        create,
        required,
        "[Challenged(action: \"" <> string.repeat("a", 33) <> "\")]",
      ),
    ])
  code |> should.equal(4)
  list.length(clause_70(lines)) |> should.equal(1)
  let #(code, _, _) =
    generated(fixture, [
      #(create, required, "[Challenged(\"" <> string.repeat("a", 32) <> "\")]"),
    ])
  code |> should.equal(0)
}

/// `Challenged` cannot be placed on read Services because the token travels in the request body.
pub fn challenged_read_service_stops_test() {
  let #(code, lines, _) =
    generated(fixture, [
      #(
        "src/service/note_list.gleam",
        "import yumemi/effect.{",
        "import yumemi/require.{type Requirement, Challenged}\nimport yumemi/effect.{",
      ),
      #(
        "src/service/note_list.gleam",
        "pub type Args {",
        "pub const requires: List(Requirement(Args)) = [Challenged(action: \"list\")]\n\npub type Args {",
      ),
    ])
  code |> should.equal(4)
  clause_70(lines)
  |> should.equal([
    "[exit 4 contradiction] service.note_list requires Challenged: it is on a read Service (article 70) — the token travels in the body, so put it only on a write Service",
  ])
}

/// `field` must not collide with Args fields and must match `[a-z_][a-z0-9_]*`.
pub fn challenge_field_test() {
  let #(code, lines, _) =
    generated(fixture, [
      #(server, "field: \"challenge\",", "field: \"title\","),
    ])
  code |> should.equal(4)
  clause_70(lines)
  |> should.equal([
    "[exit 4 contradiction] service.note_create requires Challenged: the Service's Args has a field named like the challenge field \"title\" (article 70) — take the token out of that field of the body",
  ])
  let #(code, lines, _) =
    generated(fixture, [
      #(server, "field: \"challenge\",", "field: \"cf-turnstile-response\","),
    ])
  code |> should.equal(4)
  clause_70(lines)
  |> should.equal([
    "[exit 4 contradiction] server.gleam: the challenge field \"cf-turnstile-response\" is not a [a-z_][a-z0-9_]* name (article 70)",
  ])
}

// -- Entry verification (child node) --------------------------------------------

pub fn siteverify_passes_and_refuses_test() {
  all_ok("pass")
}

pub fn siteverify_closes_test() {
  all_ok("closed")
}

pub fn token_stays_out_of_the_service_and_logs_test() {
  all_ok("token")
}

pub fn provider_switches_by_env_test() {
  all_ok("switch")
}

pub fn undeclared_is_unchanged_test() {
  all_ok("plain")
}

pub fn test_secret_needs_the_mark_test() {
  all_ok("testkey")
}

pub fn idempotent_retry_and_fresh_token_test() {
  all_ok("order")
}

pub fn p0001_status_reads_the_failures_table_test() {
  all_ok("p0001")
}
