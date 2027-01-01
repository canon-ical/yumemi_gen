//// Regression tests for five 0.12.1 fixes in generated output without changing app code:
//// (1) generated forms do not leak fields into the URL without JS, (2) two same-named read imports do not collide,
//// (3) author display styles cannot override closed dialogs, (4) `when(Failed)` stays hidden on handled refusals, (5) requirement codes map to Refused.

import gleam/list
import gleam/string
import gleeunit/should
import yumemi/front/attr
import yumemi/front/el
import yumemi/front/html
import yumemi/front/live as front_live
import yumemi_gen
import yumemi_gen/internal/emit/hash
import yumemi_gen/internal/emit/reads
import yumemi_gen/internal/reader
import yumemi_gen/internal/source
import yumemi_gen/internal/stop

const fixture = "gen/fixtures/article"

@external(javascript, "./yumemi_s1_test_ffi.mjs", "copy_app")
fn copy_app(from: String) -> String

@external(javascript, "./yumemi_s1_test_ffi.mjs", "remove_app")
fn remove_app(dir: String) -> Nil

@external(javascript, "./yumemi_s1_test_ffi.mjs", "edit")
fn edit(dir: String, path: String, from: String, to: String) -> Bool

@external(javascript, "./yumemi_0121_test_ffi.mjs", "runtime_read")
fn runtime_read() -> String

@external(javascript, "./yumemi_0121_test_ffi.mjs", "runtime_states")
fn runtime_states() -> String

@external(javascript, "./yumemi_0121_test_ffi.mjs", "hidden_in_chromium")
fn hidden_in_chromium(css: String) -> String

/// Copy the fixture, apply `edits`, run the generator, and return (exit_code, diagnostics, written_files).
fn generated(
  edits: List(#(String, String, String)),
) -> #(Int, List(String), List(#(String, String))) {
  let dir = copy_app(fixture)
  list.each(edits, fn(item) {
    let #(path, from, to) = item
    edit(dir, path, from, to) |> should.be_true
  })
  let assert Ok(#(files, notes)) = yumemi_gen.generate(dir)
  remove_app(dir)
  #(
    stop.worst(notes),
    list.map(notes, fn(note) { stop.line(note) }),
    list.map(files, fn(file) { #(file.path, file.text) }),
  )
}

fn text_of(files: List(#(String, String)), suffix: String) -> String {
  let assert Ok(#(_, text)) =
    list.find(files, fn(file) { string.ends_with(file.0, suffix) })
  text
}

fn ok_lines(out: String, count: Int) -> Nil {
  string.contains(out, "NG ") |> should.be_false
  string.contains(out, "STDERR") |> should.be_false
  string.split(out, "\n") |> list.length |> should.equal(count)
}

// ── 1. Generated form method ─────────────────────────────────────────────────

/// Interactive component forms use `method="dialog"` so a submit bypassed by the runtime sends nothing externally
/// (without a method attribute, a GET form would put fields in the URL).
pub fn component_form_sends_nothing_without_the_runtime_test() {
  front_live.component(
    "reply-form",
    "{}",
    html.textarea_([attr.name("reply_post.body")], []),
  )
  |> el.to_string
  |> string.contains("<form method=\"dialog\"><fieldset><textarea")
  |> should.be_true
}

/// App-written GET pagination forms keep their declared method (neither POST nor dialog).
pub fn star_get_form_keeps_its_method_test() {
  let text =
    html.form_([attr.method("get")], [
      html.input_([attr.name("page"), attr.value("2")]),
    ])
    |> el.to_string
  string.contains(text, "<form method=\"get\">") |> should.be_true
  string.contains(text, "dialog") |> should.be_false
  string.contains(text, "post") |> should.be_false
}

const summary = "public/src/blocks/summary.gleam"

const like =
  "interactive.like_button(article_publish.Args(slug: it.article.slug)),\n"

fn stops_on_component_in_form(lines: List(String)) -> Bool {
  list.any(lines, fn(line) {
    string.contains(line, "[exit 4") && string.contains(line, "(article 44)")
  })
}

/// Reject components placed inside an app `html.form` (rule 44): the HTML parser drops the inner form so fields
/// submit using the outer form's method (GET leaks fields to the URL). Checked directly, via pipes, and through local helpers.
pub fn component_inside_a_star_form_stops_test() {
  let #(code, lines, _) =
    generated([
      #(
        summary,
        like,
        "html.form_([attr.method(\"get\")], [\n        "
          <> like
          <> "      ]),\n",
      ),
    ])
  code |> should.equal(4)
  stops_on_component_in_form(lines) |> should.be_true
  list.any(lines, string.contains(
    _,
    "public/blocks/summary: an interactive Component is inside an html.form of ★",
  ))
  |> should.be_true
  // Via pipe and a helper function in the same module
  let #(code, lines, _) =
    generated([
      #(
        summary,
        like,
        "[liked(it.article.slug)] |> html.form_([attr.method(\"get\")], _),\n",
      ),
      #(
        summary,
        "pub fn view(",
        "fn liked(slug: String) -> el.Element {\n  interactive.like_button(article_publish.Args(slug: slug))\n}\n\npub fn view(",
      ),
    ])
  code |> should.equal(4)
  stops_on_component_in_form(lines) |> should.be_true
}

/// Also traces components passed through helper functions across modules.
pub fn component_through_another_module_inside_a_form_stops_test() {
  let #(code, lines, _) =
    generated([
      #(
        summary,
        "pub fn view(",
        "pub fn liked(slug: String) -> el.Element {\n  interactive.like_button(article_publish.Args(slug: slug))\n}\n\npub fn view(",
      ),
      #(
        "public/src/blocks/article.gleam",
        "import gen/escapes\n",
        "import gen/escapes\nimport blocks/summary as summary_block\n",
      ),
      #(
        "public/src/blocks/article.gleam",
        "      html.div_([], [\n        interactive.like_button(",
        "      html.form_([attr.method(\"get\")], [summary_block.liked(\"x\")]),\n      html.div_([], [\n        interactive.like_button(",
      ),
    ])
  code |> should.equal(4)
  list.any(lines, fn(line) {
    string.contains(
      line,
      "public/blocks/article: an interactive Component is inside an html.form of ★",
    )
  })
  |> should.be_true
}

/// A component placed beside a form, or an app form without a component, is allowed.
pub fn component_beside_a_star_form_passes_test() {
  let #(code, lines, _) =
    generated([
      #(
        summary,
        like,
        "html.form_([attr.method(\"get\")], [html.input_([attr.name(\"page\")])]),\n      "
          <> like,
      ),
    ])
  code |> should.equal(0)
  stops_on_component_in_form(lines) |> should.be_false
}

// ── 2. Same-named read imports ───────────────────────────────────────────────

/// Generated read bindings pass both the name and owning Service (`read_of`), preventing runtime collisions when
/// a Service imports two same-named reads. The name itself is preserved for app contexts that resolve by name alone.
pub fn generated_reads_carry_the_owner_test() {
  let assert Ok(units) = source.load(fixture)
  let assert Ok(app) = reader.read(units)
  let files = reads.emit(app, hash.of(units))
  let with_query =
    list.filter(files, fn(file) { string.contains(file.text, "query(ctx, \"") })
  { with_query != [] } |> should.be_true
  list.each(files, fn(file) {
    let service =
      file.path
      |> string.replace("src/gen/reads/", "")
      |> string.replace(".gleam", "")
    let calls = string.split(file.text, "query(ctx, \"") |> list.drop(1)
    // Arrow-only modules (relation reads) have no query
    case calls {
      [] -> Nil
      _ ->
        string.contains(
          file.text,
          "@external(javascript, \"../operations_ffi.mjs\", \"read_of\")\nfn query(ctx: Context, owner: String, name: String, input: a) -> Promise(b)\n",
        )
        |> should.be_true
    }
    list.each(calls, fn(rest) {
      string.starts_with(rest, service <> "\", \"") |> should.be_true
    })
  })
}

/// The runtime looks up the owning Service's table directly; unowned calls and name-only contexts keep existing behavior.
pub fn runtime_reads_the_qualified_query_test() {
  ok_lines(runtime_read(), 9)
}

// ── 3. Closed dialog visibility ──────────────────────────────────────────────

/// Generated CSS (`style.css` and SSR `<style>`) hides closed dialogs with `!important`, including inside `@layer`.
pub fn closed_dialog_stays_hidden_test() {
  let #(code, _, files) = generated([])
  code |> should.equal(0)
  let rule = "dialog:not([open]) { display: none !important; }"
  let layered = "@layer yumemi-closed-dialog { " <> rule <> " }"
  let style = text_of(files, "public/priv/static/_yumemi/style.css")
  string.contains(style, rule <> "\n" <> layered) |> should.be_true
  let shell = text_of(files, "public/src/gen/shell.mjs")
  string.contains(shell, layered) |> should.be_true
}

// ── 3b hidden(0.14.2)───────────────────────────────────────────────────

/// Generated CSS hides `[hidden]` elements with `!important`, including inside `@layer` (except `until-found`).
/// This subsumes the dedicated `el.fresh` rule; an element with `display:flex` computes to `none` in Chromium.
pub fn hidden_stays_hidden_test() {
  let #(code, _, files) = generated([])
  code |> should.equal(0)
  let rule =
    "[hidden]:not([hidden=until-found i]) { display: none !important; }"
  let layered = "@layer yumemi-hidden { " <> rule <> " }"
  let style = text_of(files, "public/priv/static/_yumemi/style.css")
  string.contains(style, rule <> "\n" <> layered) |> should.be_true
  string.contains(style, "[data-yumemi-fresh][hidden]") |> should.be_false
  let shell = text_of(files, "public/src/gen/shell.mjs")
  string.contains(shell, layered) |> should.be_true
  ok_lines(hidden_in_chromium(style), 14)
}

// ── 4. Failed and Refused states ─────────────────────────────────────────────

/// `when(Failed)` branches use `failed` (`error` is also set on refusals). The runtime omits `failed` when the
/// component defines a `when(Refused(..))` branch for that code, and sets `failed` for unhandled refusals.
pub fn failed_branch_is_not_shown_on_a_refusal_test() {
  let #(_, _, files) = generated([])
  let style = text_of(files, "public/priv/static/_yumemi/style.css")
  string.contains(
    style,
    "article-manage:not(:state(failed):state(sent-article_publish)) [data-yumemi-when~=\"article_publish.failed\"] { display: none; }",
  )
  |> should.be_true
  string.contains(
    style,
    "article-manage:not([data-yumemi-state~=\"failed\"][data-yumemi-state~=\"sent-article_publish\"]) [data-yumemi-when~=\"article_publish.failed\"] { display: none; }",
  )
  |> should.be_true
  string.contains(style, ":not(:state(error):state(sent-") |> should.be_false
  ok_lines(runtime_states(), 9)
}

// ── 5. Requirement refusal codes ─────────────────────────────────────────────

const publish = "src/service/article_publish.gleam"

/// A `Consented` requirement adds `ConsentMissing` to the live module's `Error`, and records `consent_missing` /
/// `refused-consent-missing` in the client table and state CSS without modifying the app component.
/// The table's `refused` list keeps the Service's own `Error` codes.
pub fn requirement_codes_ride_on_refused_test() {
  let #(code, lines, files) =
    generated([
      #(
        publish,
        "import gen/verb\n",
        "import gen/verb\nimport yumemi/require.{type Requirement, Consented}\n",
      ),
      #(
        publish,
        "pub const faces: List(Face) = [Public, Admin]\n",
        "pub const faces: List(Face) = [Public, Admin]\n\npub const requires: List(Requirement(Args)) = [Consented(\"use\"), Consented(\"handling\")]\n",
      ),
      #(
        "src/server.gleam",
        "pub const attached: List(server.Attached) = [",
        "pub const consents: List(String) = [\"use\", \"handling\"]\n\npub const attached: List(server.Attached) = [",
      ),
    ])
  let _ = lines
  code |> should.equal(0)
  let live = text_of(files, "public/src/gen/live/article_publish.gleam")
  string.contains(
    live,
    "pub type Error {\n  AlreadyPublished\n  AlreadyRetracted\n  ConsentMissing\n}\n",
  )
  |> should.be_true
  string.contains(live, "    ConsentMissing -> \"consent-missing\"\n")
  |> should.be_true
  // Two Consented requirements emit only one constructor
  string.split(live, "  ConsentMissing\n") |> list.length |> should.equal(2)
  string.contains(live, "DeclarationMissing") |> should.be_false
  let client = text_of(files, "public/priv/static/_yumemi/client.mjs")
  string.contains(
    client,
    "\"refused\": [\"already_published\", \"already_retracted\"], \"requires\": [\"consent_missing\"]",
  )
  |> should.be_true
  let style = text_of(files, "public/priv/static/_yumemi/style.css")
  string.contains(
    style,
    "article-manage:not(:state(refused-consent-missing):state(sent-article_publish)) [data-yumemi-when~=\"article_publish.refused-consent-missing\"] { display: none; }",
  )
  |> should.be_true
  // Services without requirements gain no extra constructor
  let create = text_of(files, "public/src/gen/live/article_create.gleam")
  string.contains(create, "ConsentMissing") |> should.be_false
}

/// `Declared` adds `DeclarationMissing`; if the app already defines that constructor, reuse it without duplicating.
pub fn declared_and_a_star_constructor_of_the_same_name_test() {
  let #(code, _, files) =
    generated([
      #(
        publish,
        "import gen/verb\n",
        "import gen/verb\nimport yumemi/require.{type Requirement, Consented, Declared}\n",
      ),
      #(
        publish,
        "pub const faces: List(Face) = [Public, Admin]\n",
        "pub const faces: List(Face) = [Public, Admin]\n\npub const requires: List(Requirement(Args)) = [Declared(\"adult\"), Consented(\"use\")]\n",
      ),
      #(
        publish,
        "  AlreadyRetracted\n}",
        "  AlreadyRetracted\n  ConsentMissing\n}",
      ),
      #(
        "src/server.gleam",
        "Anyone, Attached, Get, Hook, ImageVariant, Media, Party, Post, ReadSession,",
        "Anyone, Attached, BrowserCookie, Declaration, Get, Hook, ImageVariant, Media, Party, Post, ReadSession,",
      ),
      #(
        "src/server.gleam",
        "pub const attached: List(server.Attached) = [",
        "pub const consents: List(String) = [\"use\"]\n\npub const browser: server.BrowserCookie = BrowserCookie(cookie: \"_fx\", key_binding: \"FX_KEY\", max_age_days: 30, declarations: [Declaration(kind: \"adult\", claim: \"declared_at\", max_age_days: 30)])\n\npub const attached: List(server.Attached) = [",
      ),
    ])
  let live = text_of(files, "public/src/gen/live/article_publish.gleam")
  string.contains(
    live,
    "pub type Error {\n  AlreadyPublished\n  AlreadyRetracted\n  ConsentMissing\n  DeclarationMissing\n}\n",
  )
  |> should.be_true
  code |> should.equal(0)
  // App-defined constructor belongs to the Service's `Error`, so it goes in `refused` and is not duplicated in `requires`
  let client = text_of(files, "public/priv/static/_yumemi/client.mjs")
  string.contains(
    client,
    "\"refused\": [\"already_published\", \"already_retracted\", \"consent_missing\"], \"requires\": [\"declaration_missing\"]",
  )
  |> should.be_true
}

/// `NeedsDeclared` on an attached endpoint maps to `DeclarationMissing`.
pub fn needs_declared_attached_route_test() {
  let #(_, _, files) =
    generated([
      #(
        "src/server.gleam",
        "  ReadSession(attached: \"fixture_session\"),\n",
        "  ReadSession(attached: \"fixture_session\"),\n  NeedsDeclared(attached: \"blob_copy\", kind: \"adult\"),\n",
      ),
      #(
        "src/server.gleam",
        "Anyone, Attached, Get, Hook, ImageVariant, Media, Party, Post, ReadSession,",
        "Anyone, Attached, Get, Hook, ImageVariant, Media, NeedsDeclared, Party, Post, ReadSession,",
      ),
    ])
  let live = text_of(files, "public/src/gen/live/blob_copy.gleam")
  string.contains(live, "pub type Error {\n  DeclarationMissing\n}\n")
  |> should.be_true
  let client = text_of(files, "public/priv/static/_yumemi/client.mjs")
  string.contains(
    client,
    "\"refused\": [], \"requires\": [\"declaration_missing\"]",
  )
  |> should.be_true
}
