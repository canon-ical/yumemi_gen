//// Generated face gates and shells forward only browser declaration `Set-Cookie` headers (named by `BrowserCookie`)
//// from session-read responses onto page responses. Enabled only when `ConsentDeclaration` is declared;
//// other apps keep identical output. Gate behavior is tested by writing `gate.mjs` and running it in a child node
//// process (`yumemi_016_f2_check.mjs`) wired to `consentBake` in `http.mjs`.

import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleeunit/should
import yumemi_gen
import yumemi_gen/internal/emit/gate as gate_emit
import yumemi_gen/internal/model
import yumemi_gen/internal/reader/gate.{
  Consented, Declared, Deny, Every, Exact, Gate, Redirect, Rule, SafeParam,
  SignedIn, SubjectKind, ToSignIn,
}
import yumemi_gen/internal/stop

const cms = "gen/fixtures/cms"

@external(javascript, "./yumemi_s1_test_ffi.mjs", "copy_app")
fn copy_app(from: String) -> String

@external(javascript, "./yumemi_s1_test_ffi.mjs", "remove_app")
fn remove_app(dir: String) -> Nil

@external(javascript, "./yumemi_s1_test_ffi.mjs", "edit")
fn edit(dir: String, path: String, from: String, to: String) -> Bool

@external(javascript, "./yumemi_016_f2_test_ffi.mjs", "check")
fn check(which: String) -> String

@external(javascript, "./yumemi_016_f2_test_ffi.mjs", "write_gate")
fn write_gate(variant: String, text: String) -> Nil

const routes = [
  "/article/:slug", "/enter", "/for_stores", "/forbidden", "/home", "/members",
  "/open",
]

/// Gate requiring sign-in on all pages (except `/open`), consent `use` on `/members`, member role on `/forbidden`, and redirecting `/enter` to `next`.
fn ruled() -> gate.Gate {
  Gate(
    declared: True,
    sign_in_path: "/auth/sign-in",
    sign_in_fallback: "https://auth.example",
    rules: [
      Rule(pages: [Every], except: [Exact("/open")], checks: [
        SignedIn(fail: ToSignIn(status: 302, back: False)),
      ]),
      Rule(pages: [Exact("/members")], except: [], checks: [
        Consented(kind: "use", fail: ToSignIn(status: 302, back: True)),
      ]),
      Rule(pages: [Exact("/forbidden")], except: [], checks: [
        SubjectKind(
          kinds: ["member"],
          fail: Deny(status: 403, body: "members only"),
        ),
      ]),
      Rule(pages: [Exact("/article/:slug")], except: [], checks: [
        Declared(kind: "adult", fail: Deny(status: 404, body: "not found")),
      ]),
    ],
    redirects: [
      Redirect(
        pages: [Exact("/enter")],
        when: model.WhenDeclared("adult"),
        to: SafeParam(param: "next", fallback: "/home"),
      ),
    ],
    csp: [],
    pageview: None,
    session_path: Some("/api/session"),
  )
}

/// Face where the gate does not read the session (no rules or redirects); the shell reads it directly.
fn unread() -> gate.Gate {
  Gate(..ruled(), rules: [], redirects: [])
}

fn generated(
  edits: List(#(String, String, String)),
) -> List(#(String, String)) {
  let dir = copy_app(cms)
  list.each(edits, fn(item) {
    let #(path, old, new) = item
    edit(dir, path, old, new) |> should.be_true
  })
  let assert Ok(#(files, _)) = yumemi_gen.generate(dir)
  remove_app(dir)
  list.map(files, fn(file) { #(file.path, file.text) })
}

fn text_of(files: List(#(String, String)), path: String) -> String {
  let assert Ok(text) = list.key_find(files, path)
  text
}

const consent_edits = [
  #(
    "src/server.gleam",
    "Contain, Cover, Declaration, Declare,",
    "Contain, ConsentDeclaration, Cover, Declaration, Declare,",
  ),
  #(
    "src/server.gleam",
    "    Declaration(kind: \"adult\", claim: \"adult_declared_at\", max_age_days: 395),",
    "    ConsentDeclaration(kind: \"adult\", claim: \"adult_declared_at\", max_age_days: 395, consent: \"identity\"),",
  ),
]

// -- Generated output -----------------------------------------------------------

pub fn consent_app_gate_passes_the_browser_cookie_test() {
  let files = generated(consent_edits)
  let gate = text_of(files, "public/src/gen/gate.mjs")
  gate
  |> string.contains("const browserCookie = \"_fx\";\n")
  |> should.be_true
  gate
  |> string.contains(
    "    const session = await response.json();\n    holdBrowserCookies(request, response);\n",
  )
  |> should.be_true
  gate
  |> string.contains("export function holdBrowserCookies(request, response) {")
  |> should.be_true
  gate
  |> string.contains("    browserCookieLines.set(routed, heldFor(request));\n")
  |> should.be_true
  // Single public export (`serve` wrapper) delegating to `serveBare`; gates without a custom error page also receive the
  // default error page as a second argument.
  gate
  |> string.contains("function serveBare(dispatch, failure = null) {\n")
  |> should.be_true
  // Responses carrying added `Set-Cookie` headers are never cached.
  gate
  |> string.contains(
    "  headers.set(\"cache-control\", \"private, no-store\");\n",
  )
  |> should.be_true
  gate
  |> string.split("export function serve(")
  |> list.length
  |> should.equal(2)
  // The shell forwards `Set-Cookie` lines from its own session read into the gate.
  let shell = text_of(files, "public/src/gen/shell.mjs")
  shell
  |> string.contains(
    "          if (response.ok) {\n            // Once the body is read, hand the reissued browser cookie line to the gate (016-f2; `gate.serve` adds it to the page response).\n            session = await response.json();\n            gate.holdBrowserCookies(request, response);\n          }\n",
  )
  |> should.be_true
  shell
  |> string.contains("if (response.ok) session = await response.json();")
  |> should.be_false
}

pub fn plain_app_gate_and_shell_are_unchanged_test() {
  // Apps without `ConsentDeclaration` (`cms` has only `Declaration`) omit re-baking code and match committed output.
  let files = generated([])
  let gate = text_of(files, "public/src/gen/gate.mjs")
  let shell = text_of(files, "public/src/gen/shell.mjs")
  gate |> string.contains("browserCookie") |> should.be_false
  gate |> string.contains("getSetCookie") |> should.be_false
  shell |> string.contains("holdBrowserCookies") |> should.be_false
  let consent = generated(consent_edits)
  // Adding `ConsentDeclaration` changes the build hash.
  text_of(consent, "public/src/gen/gate.mjs")
  |> string.slice(0, 200)
  |> should.not_equal(string.slice(gate, 0, 200))
}

/// Browser cookie name colliding with session cookie name (`session`) exits 4 (article 72).
pub fn session_named_browser_cookie_stops_test() {
  let dir = copy_app(cms)
  edit(dir, "src/server.gleam", "  cookie: \"_fx\",", "  cookie: \"session\",")
  |> should.be_true
  let assert Error(found) = yumemi_gen.generate(dir)
  remove_app(dir)
  stop.worst([found]) |> should.equal(4)
  stop.line(found)
  |> string.contains(
    "browser: the cookie name \"session\" is the name of the session cookie (article 72)",
  )
  |> should.be_true
}

pub fn none_cookie_is_the_same_text_test() {
  // `text_cookies(.., None)` matches `text_failure` verbatim (existing apps stay unchanged).
  list.each([#(ruled(), False), #(ruled(), True), #(unread(), False)], fn(item) {
    let #(read, failure) = item
    gate_emit.text_cookies("// header", read, routes, False, failure, None)
    |> should.equal(gate_emit.text_failure(
      "// header",
      read,
      routes,
      False,
      failure,
    ))
    gate_emit.text_cookies("// header", read, routes, True, failure, None)
    |> should.equal(gate_emit.text_failure(
      "// header",
      read,
      routes,
      True,
      failure,
    ))
  })
}

// -- Gate behavior (child node) ------------------------------------------------

fn write_all() -> Nil {
  write_gate(
    "plain",
    gate_emit.text_cookies("// f2", ruled(), routes, False, False, Some("_fx")),
  )
  write_gate(
    "failure",
    gate_emit.text_cookies("// f2", ruled(), routes, False, True, Some("_fx")),
  )
  write_gate(
    "unread",
    gate_emit.text_cookies("// f2", unread(), routes, False, False, Some("_fx")),
  )
  write_gate(
    "none",
    gate_emit.text_cookies("// f2", ruled(), routes, False, False, None),
  )
}

fn passes(out: String) -> Nil {
  out |> string.contains("ok ") |> should.be_true
  out |> string.contains("NG ") |> should.be_false
  out |> string.contains("STDERR") |> should.be_false
}

pub fn gate_passes_the_baked_cookie_to_the_page_test() {
  write_all()
  passes(check("page"))
}

pub fn gate_passes_the_cookie_on_its_stops_test() {
  write_all()
  passes(check("stops"))
}

pub fn failure_page_keeps_the_cookie_test() {
  write_all()
  passes(check("failure"))
}

pub fn shell_read_passes_the_cookie_test() {
  write_all()
  passes(check("shell"))
}

pub fn gate_without_the_name_passes_nothing_test() {
  write_all()
  passes(check("none"))
}
