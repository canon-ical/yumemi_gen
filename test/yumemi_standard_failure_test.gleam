//// Standard failure page: for faces without `src/failure.gleam`, the generated shell and gate render
//// `yumemi/front/standard_failure.mjs` with the original status for page requests (gate 403/404/503/`Deny`,
//// shell root-read failures, render exceptions, unmatched routes), while non-page requests keep plain text.
//// Faces that declare `src/failure.gleam` emit the exact same output as before.
////
//// - Generated code & fixture regeneration: `yumemi_standard_failure_check.mjs`
//// - Runtime behavior (Node & Chromium): `yumemi_standard_failure_serve_check.mjs` and `page_check` in `yumemi_standard_failure_test_ffi.mjs`

import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleeunit/should
import simplifile
import yumemi_gen/internal/emit/front as front_emit
import yumemi_gen/internal/emit/gate as gate_emit
import yumemi_gen/internal/emit/hash
import yumemi_gen/internal/face
import yumemi_gen/internal/model
import yumemi_gen/internal/reader
import yumemi_gen/internal/reader/front as reader_front
import yumemi_gen/internal/reader/gate.{
  Deny, Every, Exact, Gate, Redirect, Rule, SafeParam, SignedIn, SubjectKind,
  ToSignIn,
}
import yumemi_gen/internal/source

pub type Done

@external(javascript, "./yumemi_standard_failure_test_ffi.mjs", "page_check")
fn page_check() -> Done

@external(javascript, "./yumemi_standard_failure_test_ffi.mjs", "regenerate_check")
fn regenerate_check() -> String

@external(javascript, "./yumemi_standard_failure_test_ffi.mjs", "serve_check")
fn serve_check() -> String

const routes = ["/article/:slug", "/enter", "/home", "/open"]

fn ruled() -> gate.Gate {
  Gate(
    declared: True,
    sign_in_path: "/auth/sign-in",
    sign_in_fallback: "https://auth.example",
    rules: [
      Rule(pages: [Every], except: [Exact("/open")], checks: [
        SignedIn(fail: ToSignIn(status: 302, back: False)),
      ]),
      Rule(pages: [Exact("/article/:slug")], except: [], checks: [
        SubjectKind(
          kinds: ["member"],
          fail: Deny(status: 403, body: "members only"),
        ),
      ]),
    ],
    redirects: [
      Redirect(
        pages: [Exact("/enter")],
        when: model.WhenSignedIn,
        to: SafeParam(param: "next", fallback: "/home"),
      ),
    ],
    csp: [],
    pageview: None,
    session_path: Some("/api/session"),
  )
}

/// Emit a single face from a fixture app and return `(path, text)` pairs.
fn emit(fixture: String, face_name: String) -> List(#(String, String)) {
  let assert Ok(back_units) = source.load(fixture)
  let assert Ok(app) = reader.read(back_units)
  let assert Ok(face_units) = source.load(fixture <> "/" <> face_name)
  let assert Ok(front_model) =
    reader_front.read_with_package_and_entries(
      face_name,
      face_name,
      face_units,
      app.services,
      app.entries,
    )
  let package =
    face.Package(
      name: face_name,
      path: fixture <> "/" <> face_name,
      pages: face.UndeclaredPages,
      units: face_units,
    )
  front_emit.emit(app, back_units, package, front_model, hash.of(back_units))
  |> list.map(fn(file) { #(file.path, file.text) })
}

fn text_of(files: List(#(String, String)), path: String) -> String {
  let assert Ok(#(_, text)) = list.find(files, fn(file) { file.0 == path })
  text
}

fn committed(fixture: String, path: String) -> String {
  let assert Ok(text) = simplifile.read(fixture <> "/" <> path)
  text
}

fn has(text: String, part: String) -> Nil {
  case string.contains(text, part) {
    True -> Nil
    False -> {
      let _ = should.equal(part, "(not found in the emitted text)")
      Nil
    }
  }
}

fn lacks(text: String, part: String) -> Nil {
  case string.contains(text, part) {
    False -> Nil
    True -> {
      let _ = should.equal(part, "(must not be in the emitted text)")
      Nil
    }
  }
}

fn all_ok(out: String, count: Int) -> Nil {
  string.split(out, "\n")
  |> list.filter(fn(line) { !string.starts_with(line, "ok ") })
  |> should.equal([])
  string.split(out, "\n")
  |> list.filter(fn(line) { string.starts_with(line, "ok ") })
  |> list.length
  |> should.equal(count)
}

// ── Gate ───────────────────────────────────────────────────────────────────────

/// `PlainFailure` and `FailurePage` preserve the exact output of `text_failure(_, _, _, _, False / True)`.
pub fn gate_failure_values_keep_the_old_texts_test() {
  list.each([False, True], fn(live) {
    gate_emit.text_with(
      "// h",
      ruled(),
      routes,
      live,
      gate_emit.PlainFailure,
      None,
    )
    |> should.equal(gate_emit.text_failure("// h", ruled(), routes, live, False))
    gate_emit.text_with(
      "// h",
      ruled(),
      routes,
      live,
      gate_emit.FailurePage,
      None,
    )
    |> should.equal(gate_emit.text_failure("// h", ruled(), routes, live, True))
  })
}

/// `StandardFailure` tags plain failures, exports `plain`/`isPlain`/`wantsPage`, and passes gate failures
/// through `serve`'s second argument without applying rules or rewriting CSP on unmatched paths.
pub fn the_standard_gate_hands_plain_failures_to_the_shell_test() {
  let text =
    gate_emit.text_with(
      "// h",
      ruled(),
      routes,
      False,
      gate_emit.StandardFailure,
      None,
    )
  has(text, "const plainFailures = new WeakSet();\n")
  has(text, "export {text as plain};\n")
  has(text, "export function isPlain(response) {\n")
  has(text, "export function wantsPage(request) {\n")
  has(text, "export function serve(dispatch, failure = null) {\n")
  has(
    text,
    "        if (failure === null || !plainFailures.has(before.response)) return before.response;\n        return failure(request, env, before.response);\n",
  )
  has(
    text,
    "  if (!matched) return {request, route: null, session: undefined};\n",
  )
  has(
    text,
    "      const response = await dispatch(before.request, env, before);\n      return after_response(before.request, env, response);\n",
  )
  lacks(text, "coversEvery")
  lacks(text, "withPolicy")
  lacks(text, "cspUnmatched")
  lacks(text, "x-yumemi-failure")
}

/// When combined with browser cookies, the outer `serve` wrapper also forwards the second `failure` argument.
pub fn the_standard_gate_with_browser_cookies_passes_the_failure_test() {
  let text =
    gate_emit.text_with(
      "// h",
      ruled(),
      routes,
      False,
      gate_emit.StandardFailure,
      Some("_fx"),
    )
  has(text, "function serveBare(dispatch, failure = null) {\n")
  has(
    text,
    "export function serve(dispatch, failure = null) {\n  const bare = serveBare(dispatch, failure);\n",
  )
  lacks(text, "export function serve(dispatch) {\n")
}

// ── Shell ──────────────────────────────────────────────────────────────────────

/// Faces without a failure page import the standard failure page and route plain failures through `standardPage`
/// both before and after the gate. Matches the committed fixture output.
pub fn faces_without_a_failure_page_get_the_standard_page_test() {
  let fixture = "gen/fixtures/article"
  let files = emit(fixture, "public")
  let shell = text_of(files, "public/src/gen/shell.mjs")
  has(
    shell,
    "import * as standardFailure from \"../../yumemi/yumemi/front/standard_failure.mjs\";\n",
  )
  has(
    shell,
    "function failure(status, body) {\n  return gate.plain(status, body);\n}\n",
  )
  has(
    shell,
    "async function standardPage(request, response) {\n  if (!gate.isPlain(response) || !gate.wantsPage(request)) return response;\n  await response.body?.cancel();\n  return standardFailure.standardFailurePage(response.status);\n}\n",
  )
  has(
    shell,
    "    if (env.SVELTE) return env.SVELTE.fetch(request);\n    return standardPage(request, failure(404, \"not found\"));\n",
  )
  has(
    shell,
    "  if (block !== null) return guarded(() => renderBlock(request, env, matched, before.session, block));\n",
  )
  has(
    shell,
    "  return standardPage(request, await guarded(() => renderPage(request, env, matched, before.session)));\n}, standardGateFailure);\n",
  )
  has(shell, "export {failureFor as failure};\n")
  lacks(shell, "failureSpec")
  lacks(shell, "failurePage")
  lacks(shell, "x-yumemi-failure")
  let gate = text_of(files, "public/src/gen/gate.mjs")
  has(gate, "export function serve(dispatch, failure = null) {\n")
  lacks(gate, "coversEvery")
  shell |> should.equal(committed(fixture, "public/src/gen/shell.mjs"))
  gate |> should.equal(committed(fixture, "public/src/gen/gate.mjs"))
  text_of(files, "public/priv/static/_yumemi/style.css")
  |> should.equal(committed(fixture, "public/priv/static/_yumemi/style.css"))
  list.any(files, fn(file) { string.contains(file.0, "load/failure") })
  |> should.be_false
}

/// Faces declaring a failure page (`article_failure/public`) match the committed shell, gate, and `style.css`
/// and never import the standard failure page.
pub fn a_declared_failure_page_is_the_same_as_0_18_test() {
  let fixture = "gen/fixtures/article_failure"
  let files = emit(fixture, "public")
  list.each(
    [
      "public/src/gen/shell.mjs", "public/src/gen/gate.mjs",
      "public/priv/static/_yumemi/style.css",
    ],
    fn(path) { text_of(files, path) |> should.equal(committed(fixture, path)) },
  )
  lacks(text_of(files, "public/src/gen/shell.mjs"), "standard")
}

// ── Runtime behavior ───────────────────────────────────────────────────────────

/// Standard failure page runtime: headers, titles, messages, logo, and no external resource references per status.
pub fn the_standard_page_test() {
  page_check()
}

/// Regenerated fixtures match committed copies byte-for-byte, and `style: []` layout areas build with `plain_area`.
pub fn regenerated_fixtures_test() {
  all_ok(regenerate_check(), 21)
}

/// Serves a generated face in Node and Chromium: page requests get the standard page with the original status; non-page requests get plain text.
pub fn generated_standard_page_serves_test() {
  all_ok(serve_check(), 49)
}
