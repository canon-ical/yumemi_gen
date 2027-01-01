//// Tests for custom face failure pages. When a face declares `pub const page: Page(..)` in `src/failure.gleam`,
//// the generated shell and gate render that page for HTML failure responses (403/404/5xx/exceptions), keeping the
//// original status code. Shell, gate, and navigation checks run in `yumemi_failure_check.mjs` (Node + Chromium).
//// Faces without a custom declaration use the standard failure page (`yumemi_standard_failure_test.gleam`).

import glance
import gleam/list
import gleam/option.{None}
import gleam/string
import gleeunit/should
import simplifile
import yumemi_gen/internal/emit/front as front_emit
import yumemi_gen/internal/emit/hash
import yumemi_gen/internal/face
import yumemi_gen/internal/reader
import yumemi_gen/internal/reader/front as reader_front
import yumemi_gen/internal/source
import yumemi_gen/internal/stop

@external(javascript, "./yumemi_failure_test_ffi.mjs", "failure_check")
fn failure_check() -> String

@external(javascript, "./yumemi_s1_test_ffi.mjs", "legacy_fixture")
fn legacy_fixture(name: String) -> String

/// The article fixture in the constructor form these tests patch as text (`test/fixtures_legacy/`); the generator reads
/// both that form and the builder form of `yumemi` 1.0.
fn article_fixture() -> String {
  legacy_fixture("article")
}

const failure_page =
  "import yumemi/front.{type Page, Area, CurrentRoute, Failure, Fixed, Flow, Frame, Page, Var}
import yumemi/front/css
import gen/blocks
import gen/service
import gleam/option.{None}
import layout
import style

pub const page: Page(service.Service, blocks.Block) = Page(
  of: None,
  layout: layout.public,
  theme: None,
  vars: [Var(\"failure\", Failure), Var(\"route\", CurrentRoute)],
  sp: Frame(
    areas: [
      Area(name: \"page\", flow: css.Stack(gap: style.s2), pin: css.NoPin, style: style.page),
    ],
    placements: [Fixed(area: \"page\", block: blocks.FailureNote, cell: Flow)],
    cols: [],
    rows: [],
    template: [],
  ),
  pc: None,
  tablet: None,
)
"

const failure_note =
  "import yumemi/front/el

pub type In =
  Nil

pub type Arg {
  Arg(failure: String, route: String)
}

pub fn view(_it: In, arg: Arg) -> el.Element {
  el.text(arg.failure <> arg.route)
}
"

fn unit(path: String, text: String) -> source.Unit {
  let assert Ok(module) = glance.module(text)
  source.Unit(path: path, text: text, module: module)
}

fn replace(
  units: List(source.Unit),
  extra: List(source.Unit),
) -> List(source.Unit) {
  let paths = list.map(extra, fn(item) { item.path })
  list.append(
    list.filter(units, fn(item) { !list.contains(paths, item.path) }),
    extra,
  )
}

fn fixture_text(path: String) -> String {
  let assert Ok(text) =
    simplifile.read(article_fixture() <> "/public/src/" <> path <> ".gleam")
  text
}

fn declared(page: String) -> List(source.Unit) {
  [unit("failure", page), unit("blocks/failure_note", failure_note)]
}

fn model(
  face_extra: List(source.Unit),
) -> #(List(#(String, String)), List(stop.Note), reader_front.Front) {
  let assert Ok(back_units) = source.load(article_fixture())
  let assert Ok(app) = reader.read(back_units)
  let assert Ok(face_units) = source.load(article_fixture() <> "/public")
  let face_units = replace(face_units, face_extra)
  let assert Ok(front_model) =
    reader_front.read_with_package_and_entries(
      "public",
      "public",
      face_units,
      app.services,
      app.entries,
    )
  let package =
    face.Package(
      name: "public",
      path: article_fixture() <> "/public",
      pages: face.UndeclaredPages,
      units: face_units,
    )
  let files =
    front_emit.emit(app, back_units, package, front_model, hash.of(back_units))
    |> list.map(fn(file) { #(file.path, file.text) })
  #(files, reader_front.notes(front_model, app.services), front_model)
}

fn text_of(files: List(#(String, String)), path: String) -> String {
  let assert Ok(#(_, text)) = list.find(files, fn(file) { file.0 == path })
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

/// Diagnostics for failure-page validation rules (plus normal Page checks applied to the failure page).
fn failure_lines(notes: List(stop.Note)) -> List(String) {
  notes
  |> list.filter(fn(note) { note.class != stop.Warning })
  |> list.map(stop.line)
}

fn stops_with(extra: List(source.Unit), part: String) -> Nil {
  let #(_, notes, _) = model(extra)
  let lines = failure_lines(notes)
  case list.any(lines, fn(line) { string.contains(line, part) }) {
    True -> Nil
    False -> {
      let _ = should.equal(lines, [part])
      Nil
    }
  }
}

/// Face with declaration: loader `gen/load/failure.gleam` (no fragment function), shell `failureSpec`,
/// failure-page runtime and exports, and gate failure hook.
pub fn a_declared_failure_page_reaches_the_shell_and_the_gate_test() {
  let #(files, notes, front) = model(declared(failure_page))
  failure_lines(notes) |> should.equal([])
  { front.failure != None } |> should.be_true
  let loader = text_of(files, "public/src/gen/load/failure.gleam")
  has(
    loader,
    "pub type Vars {\n  Vars(\n    failure: String,\n    route: String,\n    www_origin: String,\n    auth_origin: String,\n  )\n}\n",
  )
  has(loader, "pub fn render(it: Data) -> el.Element {")
  // Bare render for gate-returned failures (content Block only, no Layout).
  has(loader, "pub fn render_bare(it: Data) -> el.Element {")
  has(
    loader,
    "fn bare_view(it: Data) -> el.Element {\n  html.div_([el.attribute(\"data-yumemi-failure\", \"bare\")], page_children(it))\n}\n",
  )
  string.contains(loader, "yumemi-block") |> should.be_false
  let shell = text_of(files, "public/src/gen/shell.mjs")
  has(
    shell,
    "{gen/route.gleam,gen/load/**,pages/**,layout.gleam,shell.gleam,failure.gleam}",
  )
  has(shell, "import * as failureLoader from \"./load/failure.mjs\";")
  has(
    shell,
    "const failureSpec = {\n  definition: resolveDecl(failureDefinition.page),\n  loader: failureLoader,\n",
  )
  has(
    shell,
    "    { name: \"failure\", optional: false, from: { type: \"failure\" } },\n",
  )
  has(
    shell,
    "    { name: \"route\", optional: false, from: { type: \"route\", value: \"\" } },\n",
  )
  has(
    shell,
    "function failure(status, body) {\n  return gate.plain(status, body);\n}\n",
  )
  has(
    shell,
    "  if (!gate.isPlain(response) || !gate.wantsPage(request)) return response;\n",
  )
  has(
    shell,
    "    return failurePage(request, env, failure(404, \"not found\"));\n",
  )
  has(
    shell,
    "  if (block !== null) return guarded(() => renderBlock(request, env, matched, before.session, block));\n",
  )
  // Failures stopped by the gate render bare; post-gate failures inside dispatch render framed with Layout.
  has(shell, "}, gateFailurePage);\n\n")
  has(
    shell,
    "function gateFailurePage(request, env, response) {\n  return failurePage(request, env, response, false);\n}\n",
  )
  has(
    shell,
    "async function failurePage(request, env, response, framed = true) {\n",
  )
  has(shell, "export {failureFor as failure};\n")
  // The failure page is excluded from page and route tables.
  string.contains(text_of(files, "public/src/gen/route.gleam"), "failure")
  |> should.be_false
  let gate = text_of(files, "public/src/gen/gate.mjs")
  has(gate, "export function serve(dispatch, failure = null) {")
  has(
    gate,
    "        return withPolicy(request, await failure(request, env, before.response));\n",
  )
  has(
    gate,
    "    if (readsSession && wantsPage(request) && rules.some(coversEvery)) {\n",
  )
  has(gate, "export {text as plain};\n")
  // Unmatched-route failure pages also apply `Every`'s CSP (this fixture's gate declares no CSP).
  has(gate, "const cspUnmatched = null;\n")
  has(
    gate,
    "      if (before.route === null && response.headers.has(\"x-yumemi-failure\")) return withPolicy(before.request, response);\n",
  )
  // Grid CSS for the failure page is also emitted in `style.css`.
  has(
    text_of(files, "public/priv/static/_yumemi/style.css"),
    "[data-yumemi-grid=\"page:failure\"]",
  )
}

/// Exit code 4 violations: `of`, Widget, Live, reading Block, and Path/Query/Session Vars.
pub fn failure_page_contradictions_stop_test() {
  stops_with(
    declared(
      string.replace(
        failure_page,
        "of: None,",
        "of: option.Some(service.ArticleRead),",
      )
      |> string.replace("import gleam/option.{None}", "import gleam/option")
      |> string.replace("None", "option.None"),
    ),
    "[exit 4 contradiction] public/failure: of: Some(ArticleRead) (article 45) — the failure page takes of: None",
  )
  stops_with(
    declared(
      string.replace(
        failure_page,
        "placements: [Fixed(area: \"page\", block: blocks.FailureNote, cell: Flow)],",
        "placements: [Fixed(area: \"page\", block: blocks.FailureNote, cell: Flow), Widget(area: \"page\", of: service.WidgetList, render: One(blocks.Feed))],",
      )
      |> string.replace("Page, Var}", "Page, Var, Widget, One}"),
    ),
    "Widget(of: WidgetList) (article 45) — the placements of the failure page are only Fixed",
  )
  stops_with(
    declared(
      string.replace(
        failure_page,
        "Fixed(area: \"page\", block: blocks.FailureNote, cell: Flow)",
        "Live(area: \"page\", block: blocks.FailureNote, cell: Flow, edge: Bottom)",
      )
      |> string.replace("Page, Var}", "Page, Var, Live, Bottom}"),
    ),
    "Live(block: FailureNote) (article 45) — the placements of the failure page are only Fixed",
  )
  stops_with(
    declared(string.replace(
      failure_page,
      "Fixed(area: \"page\", block: blocks.FailureNote, cell: Flow)",
      "Fixed(area: \"page\", block: blocks.FailureNote, cell: Flow), Fixed(area: \"page\", block: blocks.Summary, cell: Flow)",
    )),
    "Fixed(block: Summary): the Block takes a Service Out (article 45)",
  )
  stops_with(
    declared(
      string.replace(
        failure_page,
        "Var(\"route\", CurrentRoute)",
        "Var(\"route\", CurrentRoute), Var(\"term\", Query(\"term\"))",
      )
      |> string.replace("Page, Var}", "Page, Var, Query}"),
    ),
    "Var.term (article 45) — the Vars of the failure page are only Failure and CurrentRoute",
  )
}

/// `Failure` cannot be placed outside the failure page (Page/Layout); `src/failure.gleam` must declare a Page.
/// If a Layout has a reading `Fixed` Block, faces declaring a failure page reject it.
pub fn failure_outside_and_missing_declarations_stop_test() {
  let status =
    fixture_text("pages/status/page")
    |> string.replace(
      "vars: [Var(\"widget\", Query(\"widget\"))],",
      "vars: [Var(\"widget\", Query(\"widget\")), Var(\"oops\", Failure)],",
    )
    |> string.replace("Query, Var}", "Query, Var, Failure}")
  stops_with(
    [unit("pages/status/page", status)],
    "public/pages/status/page: Var.oops: Failure goes only on the failure page (src/failure.gleam) (article 45)",
  )
  stops_with(
    [unit("failure", "pub const nothing = 1\n")],
    "[exit 3 missing declaration] public/failure: src/failure.gleam has no `pub const page: Page(..)`",
  )
  let layout =
    fixture_text("layout")
    |> string.replace(
      "Fixed(area: \"header\", block: blocks.SiteHeader, cell: Flow)",
      "Fixed(area: \"header\", block: blocks.Summary, cell: Flow)",
    )
  stops_with(
    [unit("layout", layout), ..declared(failure_page)],
    "public/layout: Fixed(block: Summary): the Block takes a Service Out (article 45)",
  )
  // Without a failure page, the same Layout remains allowed.
  let #(_, notes, _) = model([unit("layout", layout)])
  list.any(failure_lines(notes), fn(line) {
    string.contains(line, "(article 45)")
  })
  |> should.be_false
}

/// Generates and builds a face with a failure page; exercises shell/gate in Node and client navigation in Chromium.
pub fn generated_failure_page_serves_test() {
  let out = failure_check()
  string.split(out, "\n")
  |> list.filter(fn(line) { !string.starts_with(line, "ok ") })
  |> should.equal([])
  string.split(out, "\n")
  |> list.filter(fn(line) { string.starts_with(line, "ok ") })
  |> list.length
  |> should.equal(63)
}
