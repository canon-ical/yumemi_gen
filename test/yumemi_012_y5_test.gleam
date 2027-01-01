//// Gate and CMS features: declarations, consents, pageview endpoint and Store, CSP, media variants, and failure messages.
//// Rules 32-40 copy `gen/fixtures/cms`, break one spot each, and check exit codes.
//// Runtime checks run `yumemi/server/http.mjs` with a fake spec; sender checks run `yumemi/front/pageview.mjs` with a fake window.

import gleam/list
import gleam/string
import gleeunit/should
import simplifile
import yumemi_gen
import yumemi_gen/internal/stop

const fixture = "gen/fixtures/cms"

@external(javascript, "./yumemi_s1_test_ffi.mjs", "copy_app")
fn copy_app(from: String) -> String

@external(javascript, "./yumemi_s1_test_ffi.mjs", "remove_app")
fn remove_app(dir: String) -> Nil

@external(javascript, "./yumemi_s1_test_ffi.mjs", "edit")
fn edit(dir: String, path: String, from: String, to: String) -> Bool

/// Copy the fixture, replace `from` with `to` in `path`, generate, and return (exit_code, diagnostic_lines).
fn broken(edits: List(#(String, String, String))) -> #(Int, List(String)) {
  let dir = copy_app(fixture)
  list.each(edits, fn(item) {
    let #(path, from, to) = item
    edit(dir, path, from, to) |> should.be_true
  })
  let assert Ok(#(_, notes)) = yumemi_gen.generate(dir)
  remove_app(dir)
  #(stop.worst(notes), list.map(notes, fn(note) { stop.line(note) }))
}

fn names(lines: List(String), text: String) -> Bool {
  list.any(lines, fn(line) { string.contains(line, text) })
}

const gate = "public/src/gate.gleam"

const server = "src/server.gleam"

// ── fixture ───────────────────────────────────────────────────────────────

pub fn cms_fixture_generates_without_notes_test() {
  let assert Ok(#(files, notes)) = yumemi_gen.generate(fixture)
  notes |> should.equal([])
  let paths = list.map(files, fn(file) { file.path })
  list.contains(paths, "db/framework/pageview.sql") |> should.be_true
  list.contains(paths, "public/src/gen/media.gleam") |> should.be_true
  list.contains(paths, "public/priv/static/_yumemi/client.mjs")
  |> should.be_true
}

// ── Rule 32: missing declaration kind or missing browser declarations ────────

pub fn declared_kind_outside_browser_declarations_is_exit_four_test() {
  let #(code, lines) =
    broken([
      #(
        gate,
        "only: [WhenDeclared(\"adult\")]",
        "only: [WhenDeclared(\"teen\")]",
      ),
    ])
  code |> should.equal(4)
  names(
    lines,
    "public/gate: the browser declaration \"teen\" is not in browser.declarations of src/server.gleam",
  )
  |> should.be_true
  let #(code, lines) =
    broken([
      #(
        "src/service/article_read.gleam",
        "[Declared(\"adult\")]",
        "[Declared(\"aldut\")]",
      ),
    ])
  code |> should.equal(4)
  names(
    lines,
    "service.article_read requires: the browser declaration \"aldut\"",
  )
  |> should.be_true
  let #(code, lines) =
    broken([
      #(
        server,
        "kind: \"adult\"),\n  NeedsDeclared",
        "kind: \"adlt\"),\n  NeedsDeclared",
      ),
    ])
  code |> should.equal(4)
  names(
    lines,
    "attached_roles fixture_declare: the browser declaration \"adlt\"",
  )
  |> should.be_true
}

pub fn declared_without_browser_is_exit_four_test() {
  let #(code, lines) =
    broken([
      #(
        server,
        "pub const browser: server.BrowserCookie",
        "const browser_off: server.BrowserCookie",
      ),
    ])
  // Declarations referenced in gate/requirements/roles without browser declarations (rule 32 exit 4) or Store markers (rule 37 exit 3)
  code |> should.equal(4)
  names(lines, "has no `browser` declaration in src/server.gleam")
  |> should.be_true
  names(
    lines,
    "[exit 3 missing declaration] public/gate: pageview: Store: src/server.gleam has no `browser` declaration",
  )
  |> should.be_true
}

// ── Rule 33: Declaration duplicates, spelling, and duration ──────────────────

pub fn declaration_duplicate_spelling_and_period_are_exit_four_test() {
  let #(code, lines) =
    broken([
      #(
        server,
        "kind: \"region\", claim: \"region_declared_at\"",
        "kind: \"adult\", claim: \"adult_declared_at\"",
      ),
    ])
  code |> should.equal(4)
  names(lines, "the browser declaration kind \"adult\" appears twice")
  |> should.be_true
  names(
    lines,
    "the browser declaration claim \"adult_declared_at\" appears twice",
  )
  |> should.be_true
  let #(code, lines) =
    broken([#(server, "kind: \"region\"", "kind: \"Region\"")])
  code |> should.equal(4)
  names(lines, "the browser declaration kind \"Region\" is not [a-z][a-z0-9_]*")
  |> should.be_true
  let #(code, lines) =
    broken([#(server, "max_age_days: 395", "max_age_days: 401")])
  code |> should.equal(4)
  names(
    lines,
    "the max_age_days 401 of \"adult\" is outside 1 to the cookie's max_age_days (400)",
  )
  |> should.be_true
}

// ── Rules 34 & 35: Pageview endpoint Pages and fields ────────────────────────

pub fn pageview_page_outside_routes_is_exit_four_test() {
  let #(code, lines) =
    broken([
      #(
        gate,
        "pages: [Prefix(\"/article\"), Exact(\"/status\")]",
        "pages: [Prefix(\"/article\"), Exact(\"/nope\")]",
      ),
    ])
  code |> should.equal(4)
  names(
    lines,
    "public/gate: Exact(\"/nope\"): the Page is not a route of the face",
  )
  |> should.be_true
}

pub fn pageview_fields_overlap_and_spelling_are_exit_four_test() {
  let #(code, lines) =
    broken([
      #(
        gate,
        "      ClientAt,\n      Path,",
        "      ClientAt,\n      Path,\n      Path,",
      ),
    ])
  code |> should.equal(4)
  names(lines, "pageview: the field `path` appears twice") |> should.be_true
  let #(code, lines) =
    broken([#(gate, "name: \"source_key\"", "name: \"path\"")])
  code |> should.equal(4)
  names(lines, "pageview: the field `path` appears twice") |> should.be_true
  let #(code, lines) = broken([#(gate, "param: \"r\"", "param: \"r-x\"")])
  code |> should.equal(4)
  names(lines, "the param `r-x` of FromQuery is not [A-Za-z0-9_]+")
  |> should.be_true
  let #(code, lines) = broken([#(gate, "Slug(max: 16)", "Slug(max: 65)")])
  code |> should.equal(4)
  names(lines, "the Slug(max: 65) of FromQuery is outside 1–64")
  |> should.be_true
}

/// Fields are a closed vocabulary: raw regex strings are disallowed, so writing a string in `FromQuery.pattern` fails.
pub fn pageview_field_with_regex_string_is_exit_four_test() {
  let #(code, lines) =
    broken([#(gate, "pattern: Slug(max: 16)", "pattern: \"[a-z]+\"")])
  code |> should.equal(4)
  names(lines, "the `pattern` of FromQuery is Slug(max:)") |> should.be_true
}

// ── Rule 36: ToService target Service and Args ───────────────────────────────

const store_sink =
  "sink: Store(
      resolve: Some(\"page_resolve\"),
      rollup_by: [\"section\"],
      exclude_when: [\"own\"],
    ),"

pub fn to_service_missing_or_args_mismatch_is_exit_four_test() {
  let #(code, lines) =
    broken([
      #(gate, store_sink, "sink: ToService(\"ghost\"),"),
      #(gate, "Slug, Store,", "Slug, ToService,"),
    ])
  code |> should.equal(4)
  names(lines, "the Service of ToService(\"ghost\") is not there")
  |> should.be_true
  // `article_read`'s Args (`slug`) cannot be constructed from fields
  let #(code, lines) =
    broken([
      #(gate, store_sink, "sink: ToService(\"article_read\"),"),
      #(gate, "Slug, Store,", "Slug, ToService,"),
    ])
  code |> should.equal(4)
  names(
    lines,
    "the Args field `slug` is not among the fields built from fields",
  )
  |> should.be_true
}

/// `ToService` is a named escape hatch: valid uses pass with exit 0 and are counted per surface.
pub fn to_service_is_counted_as_escape_with_warning_test() {
  let #(code, lines) =
    broken([
      #(gate, store_sink, "sink: ToService(\"page_resolve\"),"),
      #(gate, "Slug, Store,", "Slug, ToService,"),
      #(
        "src/service/page_resolve.gleam",
        "Args(path: String)",
        "Args(id: String, path: String, kind: String, source_key: option.Option(String))",
      ),
      #(
        "src/service/page_resolve.gleam",
        "import gleam/string",
        "import gleam/option\nimport gleam/string",
      ),
    ])
  code |> should.equal(0)
  lines
  |> should.equal([
    // `ToService` count is included in the per-surface escape-hatch summary line
    "[exit 0 warning] public: escape hatches — 0 escape kinds at 0 places (0 inside interactive Components), raw CSS in 0 files with 0 rules, 1 ToService counting sinks",
  ])
  // Optional field (`source_key`) must be accepted as `Option`
  let #(code, lines) =
    broken([
      #(gate, store_sink, "sink: ToService(\"page_resolve\"),"),
      #(gate, "Slug, Store,", "Slug, ToService,"),
      #(
        "src/service/page_resolve.gleam",
        "Args(path: String)",
        "Args(path: String, source_key: String)",
      ),
    ])
  code |> should.equal(4)
  names(
    lines,
    "the Args field `source_key` may be absent, so take it as an Option",
  )
  |> should.be_true
}

// ── Rule 37: Store resolve and fields ────────────────────────────────────────

pub fn store_resolve_and_columns_are_checked_test() {
  let #(code, lines) =
    broken([#(gate, "Some(\"page_resolve\")", "Some(\"ghost\")")])
  code |> should.equal(4)
  names(lines, "Store: the resolve Service is not there: ghost")
  |> should.be_true
  let #(code, lines) =
    broken([#(gate, "rollup_by: [\"section\"]", "rollup_by: [\"shop\"]")])
  code |> should.equal(4)
  names(
    lines,
    "Store: rollup_by `shop` is not in the Out of service.page_resolve",
  )
  |> should.be_true
  let #(code, lines) =
    broken([#(gate, "exclude_when: [\"own\"]", "exclude_when: [\"section\"]")])
  code |> should.equal(4)
  names(lines, "Store: exclude_when `section` is not a Bool") |> should.be_true
}

// ── Rule 38: CSP Pages and hosts ─────────────────────────────────────────────

pub fn csp_page_and_host_spelling_are_exit_four_test() {
  let #(code, lines) =
    broken([
      #(
        gate,
        "Csp(pages: [Exact(\"/status\")]",
        "Csp(pages: [Exact(\"/gone\")]",
      ),
    ])
  code |> should.equal(4)
  names(lines, "Exact(\"/gone\"): the Page is not a route of the face")
  |> should.be_true
  let #(code, lines) =
    broken([
      #(
        gate,
        "ImgSrc([\"img.example\"])",
        "ImgSrc([\"https://img.example/x\"])",
      ),
    ])
  code |> should.equal(4)
  names(
    lines,
    "the csp host \"https://img.example/x\" is not spelled as a host",
  )
  |> should.be_true
}

// ── Rule 39: Media variants ──────────────────────────────────────────────────

pub fn media_variant_names_and_background_are_exit_four_test() {
  let #(code, lines) = broken([#(server, "name: \"w800\"", "name: \"thumb\"")])
  code |> should.equal(4)
  names(lines, "the variant name \"thumb\" appears twice") |> should.be_true
  let #(code, lines) =
    broken([
      #(server, "theme_background: \"w1600\"", "theme_background: \"w2400\""),
    ])
  code |> should.equal(4)
  names(lines, "theme_background \"w2400\" is not in variants")
  |> should.be_true
  let #(code, lines) = broken([#(server, "name: \"w800\"", "name: \"W800\"")])
  code |> should.equal(4)
  names(lines, "the variant name \"W800\" is not [a-z][a-z0-9_]*")
  |> should.be_true
}

pub fn media_module_builds_url_per_segment_test() {
  let assert Ok(text) =
    simplifile.read(fixture <> "/public/src/gen/media.gleam")
  text |> string.contains("pub type Variant {") |> should.be_true
  text |> string.contains("  Thumb\n") |> should.be_true
  text
  |> string.contains("pub const theme_background: Variant = W1600")
  |> should.be_true
  text
  |> string.contains("\"/media/\" <> key <> \"?v=\" <> name(variant)")
  |> should.be_true
}

// ── Rule 40: Consent kind missing from consents ──────────────────────────────

pub fn consent_kind_outside_consents_is_exit_four_test() {
  let #(code, lines) =
    broken([
      #(
        "src/service/article_publish.gleam",
        "Consented(\"handling\")",
        "Consented(\"terms\")",
      ),
    ])
  code |> should.equal(4)
  names(
    lines,
    "service.article_publish requires: the consent \"terms\" is not in `consents` of src/server.gleam",
  )
  |> should.be_true
  let #(code, lines) =
    broken([#(gate, "Consented(kind: \"use\"", "Consented(kind: \"tos\"")])
  code |> should.equal(4)
  names(lines, "public/gate: the consent \"tos\"") |> should.be_true
  // Legacy 0.11 requirement names are rejected
  let #(code, lines) =
    broken([
      #("src/service/article_publish.gleam", "Consented(\"use\"), ", "Use, "),
    ])
  code |> should.equal(4)
  names(
    lines,
    ": the item `Use` is none of Declared, Consented and ConsentedFor",
  )
  |> should.be_true
}

// ── Generated output: marker-only gate, single sender, failure messages ────

pub fn generated_gate_has_no_inline_script_and_two_texts_test() {
  let assert Ok(gate_mjs) =
    simplifile.read(fixture <> "/public/src/gen/gate.mjs")
  gate_mjs |> string.contains("<script") |> should.be_false
  gate_mjs |> string.contains("adult declaration") |> should.be_false
  gate_mjs |> string.contains("muse not found") |> should.be_false
  gate_mjs |> string.contains("session read failed") |> should.be_false
  // 5xx on reads maps to 503 `unavailable` instead of folding into 403 (three message bodies)
  gate_mjs
  |> string.contains(
    "if (read.status === 404) return text(404, \"not found\");",
  )
  |> should.be_true
  gate_mjs
  |> string.contains("return text(503, \"unavailable\");")
  |> should.be_true
  gate_mjs
  |> string.contains("return text(403, \"forbidden\");")
  |> should.be_true
  let assert Ok(shell) = simplifile.read(fixture <> "/public/src/gen/shell.mjs")
  shell |> string.contains("failure(403, \"forbidden\")") |> should.be_true
  shell |> string.contains("failure(404, \"not found\")") |> should.be_true
  shell |> string.contains("adult declaration") |> should.be_false
  let assert Ok(client) =
    simplifile.read(fixture <> "/public/priv/static/_yumemi/client.mjs")
  // Single sender: `pageview.mjs` `start` called once; `navigate.mjs` receives no pageview config
  count(client, "\"/api/_yumemi/pageviews\"") |> should.equal(1)
  client |> string.contains("pageview: {") |> should.be_false
}

fn count(text: String, part: String) -> Int {
  list.length(string.split(text, part)) - 1
}

/// Ensure the app-specific string `adult` does not appear in framework, runtime, generator, or README (fixtures/tests excluded).
pub fn adult_is_gone_from_framework_test() {
  adult_spellings() |> should.equal("")
}

// ── runtime(node)──────────────────────────────────────────────────────────

@external(javascript, "./yumemi_012_y5_test_ffi.mjs", "runtime_checks")
fn runtime_checks() -> String

@external(javascript, "./yumemi_012_y5_test_ffi.mjs", "sender_checks")
fn sender_checks() -> String

@external(javascript, "./yumemi_012_y5_test_ffi.mjs", "adult_spellings")
fn adult_spellings() -> String

pub fn runtime_declarations_consents_and_session_test() {
  let out = runtime_checks()
  string.contains(out, "NG ") |> should.be_false
  string.contains(out, "STDERR") |> should.be_false
  count(out, "ok ") |> should.equal(20)
}

pub fn sender_sends_once_per_load_and_navigation_test() {
  let out = sender_checks()
  string.contains(out, "NG ") |> should.be_false
  string.contains(out, "STDERR") |> should.be_false
  count(out, "ok ") |> should.equal(9)
}

@external(javascript, "./yumemi_012_y5_test_ffi.mjs", "gate_checks")
fn gate_checks() -> String

pub fn gate_passes_declared_consent_and_marks_counted_pages_test() {
  let out = gate_checks()
  string.contains(out, "NG ") |> should.be_false
  string.contains(out, "STDERR") |> should.be_false
  count(out, "ok ") |> should.equal(7)
}
