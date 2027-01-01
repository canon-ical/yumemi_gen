//// Parsing gate declarations (`src/gate.gleam`), emitting `gen/gate.mjs`, and literal-first route ordering.

import glance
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
import yumemi_gen/internal/reader/gate
import yumemi_gen/internal/source
import yumemi_gen/internal/stop

fn unit(path: String, text: String) -> source.Unit {
  let assert Ok(module) = glance.module(text)
  source.Unit(path: path, text: text, module: module)
}

const www_routes = [
  "/", "/about/external", "/claim/:code", "/for_stores/api/v1", "/me",
  "/me/chats", "/me/chats/:id", "/muse/:handle", "/muse/:handle/article",
  "/search",
]

const www_gate =
  "
import yumemi/gate.{
  ClientAt, Csp, Declared, Deny, Exact, FrameSrc, FromQuery, Gate, NavKind,
  Pageview, Path, Prefix, Previous, Redirect, Referrer, Rule, SafeParam, SignIn,
  SignedIn, Slug, ToService, ToSignIn, WhenDeclared,
}

pub const gate: gate.Gate = Gate(
  sign_in: SignIn(path: \"/auth/sign-in\", fallback_origin: \"https://auth.example\"),
  rules: [
    Rule(pages: [Prefix(\"/me\")], except: [], checks: [
      SignedIn(fail: ToSignIn(status: 302, back: False)),
      Declared(kind: \"adult\", fail: Deny(status: 403, body: \"declaration required\")),
    ]),
    Rule(pages: [Exact(\"/claim/:code\")], except: [], checks: [
      SignedIn(fail: ToSignIn(status: 303, back: True)),
    ]),
  ],
  redirects: [
    Redirect(pages: [Exact(\"/\")], when: WhenDeclared(\"adult\"), to: SafeParam(param: \"returnTo\", fallback: \"/search\")),
  ],
  csp: [Csp(pages: [Exact(\"/\"), Exact(\"/about/external\")], directives: [FrameSrc([\"frames.example\"])])],
  pageview: Pageview(
    pages: [Exact(\"/search\"), Prefix(\"/muse\")],
    only: [WhenDeclared(\"adult\")],
    fields: [NavKind, ClientAt, Path, Previous, Referrer, FromQuery(name: \"source_key\", param: \"r\", pattern: Slug(max: 16))],
    sink: ToService(\"pageview_record\"),
  ),
)
"

const entry_source =
  "
pub const entries = [
  Http(name: \"www\", hosts: [Www], prefix: \"/api\", admit: Anonymous, subject: AnySubject, services: All, pages: AllPages),
  Http(name: \"muses\", hosts: [Muses], prefix: \"/api\", admit: Authenticated, subject: Subjects([Muse]), services: All, pages: AllPages),
]
"

fn entries() -> List(model.Entry) {
  [
    model.Entry(
      name: "www",
      prefix: "/api",
      admit: model.AnonymousAdmit,
      subject: model.AnyEntrySubject,
      services: model.AllServices,
      credential: model.SessionCredential,
    ),
    model.Entry(
      name: "muses",
      prefix: "/api",
      admit: model.AuthenticatedAdmit,
      subject: model.NamedEntrySubjects(["Muse"]),
      services: model.AllServices,
      credential: model.SessionCredential,
    ),
  ]
}

fn read_www(text: String) -> #(gate.Gate, List(stop.Note)) {
  gate.read(
    "www",
    [unit("gate", text)],
    [unit("entry", entry_source)],
    entries(),
    www_routes,
    Some("/api/session"),
  )
}

// ── Route table ordering ─────────────────────────────────────────────────────

pub fn route_order_puts_literal_before_param_test() {
  [
    "/rosters/:id/remove", "/rosters/:id", "/rosters/new", "/rosters", "/",
    "/articles/:id", "/articles/new", "/page/widget/:id", "/page/widget/new",
  ]
  |> list.sort(front_emit.route_order)
  |> should.equal([
    "/", "/articles/new", "/articles/:id", "/page/widget/new",
    "/page/widget/:id", "/rosters", "/rosters/new", "/rosters/:id",
    "/rosters/:id/remove",
  ])
}

// ── Declaration parsing ──────────────────────────────────────────────────────

pub fn gate_declaration_reads_prefix_rules_and_redirects_test() {
  let #(read, notes) = read_www(www_gate)
  notes |> should.equal([])
  read.declared |> should.be_true
  read.sign_in_fallback |> should.equal("https://auth.example")
  read.csp
  |> should.equal([
    gate.Csp(
      pages: [gate.Exact("/"), gate.Exact("/about/external")],
      directives: [
        #("frame-src", ["frames.example"]),
      ],
    ),
  ])
  read.rules
  |> should.equal([
    gate.Rule(pages: [gate.Prefix("/me")], except: [], checks: [
      gate.SignedIn(gate.ToSignIn(302, False)),
      gate.Declared("adult", gate.Deny(403, "declaration required")),
    ]),
    gate.Rule(pages: [gate.Exact("/claim/:code")], except: [], checks: [
      gate.SignedIn(gate.ToSignIn(303, True)),
    ]),
  ])
  read.redirects
  |> should.equal([
    gate.Redirect(
      pages: [gate.Exact("/")],
      when: model.WhenDeclared("adult"),
      to: gate.SafeParam("returnTo", "/search"),
    ),
  ])
}

pub fn gate_match_outside_routes_is_conflict_test() {
  let text =
    string.replace(www_gate, "Exact(\"/about/external\")", "Exact(\"/nope\")")
  let text = string.replace(text, "Prefix(\"/me\")", "Prefix(\"/you\")")
  let #(_, notes) = read_www(text)
  notes
  |> list.map(fn(note) { note.class })
  |> should.equal([stop.Conflict, stop.Conflict])
  notes
  |> list.all(fn(note) { string.starts_with(note.text, "www/gate: ") })
  |> should.be_true
}

pub fn gate_bad_fail_status_is_conflict_test() {
  let text =
    string.replace(
      www_gate,
      "ToSignIn(status: 303, back: True)",
      "ToSignIn(status: 200, back: True)",
    )
  let #(read, notes) = read_www(text)
  notes |> list.map(fn(note) { note.class }) |> should.equal([stop.Conflict])
  gate.is_empty(read) |> should.be_true
}

pub fn gate_without_const_is_missing_test() {
  let #(_, notes) = read_www("pub const other = 1\n")
  notes |> list.map(fn(note) { note.class }) |> should.equal([stop.Missing])
}

pub fn authenticated_face_without_declaration_gets_admit_gate_test() {
  let #(read, notes) =
    gate.read(
      "muses",
      [],
      [unit("entry", entry_source)],
      entries(),
      ["/"],
      Some("/api/session"),
    )
  notes |> should.equal([])
  read.declared |> should.be_false
  read.rules
  |> should.equal([
    gate.Rule(pages: [gate.Every], except: [], checks: [gate.Admitted(["muse"])]),
  ])
}

pub fn anonymous_face_without_declaration_has_no_gate_test() {
  let #(read, notes) =
    gate.read(
      "www",
      [],
      [unit("entry", entry_source)],
      entries(),
      www_routes,
      None,
    )
  notes |> should.equal([])
  gate.is_empty(read) |> should.be_true
  read.csp |> should.equal([])
}

// ── gate.mjs ───────────────────────────────────────────────────────────────

pub fn gate_mjs_carries_rules_csp_and_expanded_pageview_routes_test() {
  let #(read, _) = read_www(www_gate)
  let text = gate_emit.text("// header", read, www_routes)
  text |> string.contains("{type: \"prefix\", path: \"/me\"}") |> should.be_true
  text
  |> string.contains(
    "  \"/about/external\": \"frame-src 'self' https://frames.example\",",
  )
  |> should.be_true
  // Prefix("/muse") is expanded into the route table during generation (the client uses the same table)
  text
  |> string.contains(
    "const pageviewRoutes = [\"/muse/:handle\", \"/muse/:handle/article\", \"/search\"];",
  )
  |> should.be_true
  text
  |> string.contains(
    "const pageviewOnly = [{type: \"declared\", kind: \"adult\"}];",
  )
  |> should.be_true
  // Single sender (client.mjs): the gate only injects a marker meta tag and emits no inline script
  text |> string.contains("<script") |> should.be_false
  text |> string.contains("keepalive") |> should.be_false
  text
  |> string.contains("export async function before_route(request, env)")
  |> should.be_true
  text
  |> string.contains(
    "export async function after_response(request, env, response)",
  )
  |> should.be_true
  text |> string.contains("const readsSession = true;") |> should.be_true
  text
  |> string.contains("const sessionPath = \"/api/session\";")
  |> should.be_true
  text |> string.contains("\"/api/session\", request.url") |> should.be_false
}

/// Exit 3 if the gate reads a session without `ReadSession` in `attached_roles` (the framework does not know endpoint names).
pub fn gate_reading_session_without_read_session_role_is_missing_test() {
  let #(read, notes) =
    gate.read(
      "muses",
      [],
      [unit("entry", entry_source)],
      entries(),
      ["/"],
      None,
    )
  notes |> list.map(fn(note) { note.class }) |> should.equal([stop.Missing])
  gate_emit.text("// header", read, ["/"])
  |> string.contains("const sessionPath = null;")
  |> should.be_true
}

pub fn empty_gate_mjs_does_not_read_session_test() {
  let #(read, _) = gate.read("www", [], [], entries(), www_routes, None)
  let text = gate_emit.text("// header", read, www_routes)
  text |> string.contains("const readsSession = false;") |> should.be_true
  text |> string.contains("const pageviewRoutes = [];") |> should.be_true
  text |> string.contains("const cspRoutes = {};") |> should.be_true
}

// ── Generated fixture output ─────────────────────────────────────────────────

pub fn fixture_shell_is_served_through_gate_hooks_test() {
  let assert Ok(shell) =
    simplifile.read("gen/fixtures/article/public/src/gen/shell.mjs")
  shell
  |> string.contains("import * as gate from \"./gate.mjs\";")
  |> should.be_true
  shell
  |> string.contains(
    "export default gate.serve(async (request, env, before) => {",
  )
  |> should.be_true
  // Empty queries and whitespace-only queries (`?q=%20`) are sent as None (same as absent)
  shell
  |> string.contains(
    "value = found === null || found.trim() === \"\" ? Option$None() : Option$Some(found);",
  )
  |> should.be_true
  let assert Ok(admin_gate) =
    simplifile.read("gen/fixtures/article/admin/src/gen/gate.mjs")
  admin_gate
  |> string.contains("checks: [{type: \"admitted\", kinds: [\"staff\"]}]")
  |> should.be_true
  // The session endpoint uses the fixture's `ReadSession(attached: "fixture_session")` path
  admin_gate
  |> string.contains("const sessionPath = \"/fixture/session\";")
  |> should.be_true
}

// ── Client entry point ───────────────────────────────────────────────────────

const copy_link_source =
  "
import lustre

pub fn app() {
  lustre.element(Nil)
}
"

const no_app_source =
  "
import yumemi/front
import gen/service

pub const calls: List(front.Target(service.Service, Nil)) = [
  front.Of(service.ArticleCreate),
]

pub fn view(it) {
  it
}
"

fn client_fixture() -> #(List(stop.Note), String) {
  let assert Ok(back_units) = source.load("gen/fixtures/article")
  let assert Ok(app) = reader.read(back_units)
  let assert Ok(face_units) = source.load("gen/fixtures/article/public")
  let face_units =
    list.append(face_units, [
      unit("components/copy_link", copy_link_source),
      unit("components/no_app", no_app_source),
    ])
  let assert Ok(front_model) =
    reader_front.read("public", face_units, app.services)
  let package =
    face.Package(
      name: "public",
      path: "gen/fixtures/article/public",
      pages: face.UndeclaredPages,
      units: face_units,
    )
  let files =
    front_emit.emit(app, back_units, package, front_model, hash.of(back_units))
  let assert Ok(client) =
    list.find(files, fn(file) {
      file.path == "public/priv/static/_yumemi/client.mjs"
    })
  #(reader_front.notes(front_model, app.services), client.text)
}

/// The client passes the component table to the runtime and defines each custom element tag (no Lustre registration).
/// Modules exporting `pub fn app` fail rule 9 (reversing the older requirement for `app()`),
/// and legacy views that do not accept `calls` Args fail rule 11.
pub fn client_registers_every_app_component_and_flags_missing_app_test() {
  let #(notes, client) = client_fixture()
  client
  |> string.contains("startInteractive({")
  |> should.be_true
  client |> string.contains("\"like-button\": {") |> should.be_true
  client |> string.contains("lustre") |> should.be_false
  let texts = list.map(notes, fn(note) { note.text })
  list.any(texts, fn(text) {
    string.contains(text, "components/copy_link")
    && string.contains(text, "(article 9)")
  })
  |> should.be_true
  list.any(texts, fn(text) {
    string.contains(text, "components/copy_link")
    && string.contains(text, "(article 1)")
  })
  |> should.be_true
  list.any(texts, fn(text) {
    string.contains(text, "components/no_app")
    && string.contains(text, "(article 11)")
  })
  |> should.be_true
  // A component failing rule 11 emits neither a mount function nor a table entry
  client |> string.contains("no-app") |> should.be_false
}

// ── Live module for an attached Entry (same shape as a generated browser entry) ────

const attached_entry_source =
  "
import yumemi/front
import gen/api
import gen/live/fixture_browser as browser
import yumemi/front/css
import yumemi/front/el

pub const calls: List(api.Target) = [front.Entry(api.FixtureBrowser)]

pub fn view(_it: browser.Args) -> el.Element {
  browser.send(css.class([]), [el.text(\"go\")])
}
"

/// An attached upload `Entry` live module has the same shape as a Service (bind, send, when, out),
/// and its request is registered in the runtime table by method and path (replacing transport_ffi.mjs).
pub fn attached_entry_live_sends_blob_fields_test() {
  let assert Ok(back_units) = source.load("gen/fixtures/article")
  let assert Ok(app) = reader.read(back_units)
  let assert Ok(face_units) = source.load("gen/fixtures/article/public")
  let face_units =
    list.append(face_units, [
      unit("components/browser_fixture", attached_entry_source),
    ])
  let assert Ok(front_model) =
    reader_front.read("public", face_units, app.services)
  let package =
    face.Package(
      name: "public",
      path: "gen/fixtures/article/public",
      pages: face.UndeclaredPages,
      units: face_units,
    )
  let files =
    front_emit.emit(app, back_units, package, front_model, hash.of(back_units))
  let assert Ok(live) =
    list.find(files, fn(file) {
      file.path == "public/src/gen/live/fixture_browser.gleam"
    })
  live.text
  |> string.contains(
    "pub fn send(class: css.Class, children: List(el.Element)) -> el.Element {\n  live.send(\"fixture_browser\", class, children)\n}",
  )
  |> should.be_true
  list.any(files, fn(file) { string.ends_with(file.path, "transport_ffi.mjs") })
  |> should.be_false
}

@external(javascript, "./yumemi_fix_0114_test_ffi.mjs", "gate_marks_navigation_fetch")
fn gate_marks_navigation_fetch(text: String) -> String

/// On both full page loads and client navigation fetches, the gate only injects a counting marker meta tag into head
/// (only for declared adult sessions, 200 HTML responses, and pageview Pages), never an inline script.
pub fn gate_marks_navigation_fetch_instead_of_script_test() {
  let #(read, _) = read_www(www_gate)
  let out =
    gate_marks_navigation_fetch(gate_emit.text("// header", read, www_routes))
  string.contains(out, "NG ") |> should.be_false
  string.contains(out, "STDERR") |> should.be_false
  string.split(out, "\n") |> list.length |> should.equal(4)
}
