//// Satisfying browser declarations via account consent (`ConsentDeclaration`) and rejecting faces that call
//// a counting-route Service (article 67). Codegen copies the `cms` fixture; entry verification (`http.mjs`)
//// runs in `yumemi_016_b9_check.mjs` against a fake spec.

import gleam/list
import gleam/string
import gleeunit/should
import yumemi_gen
import yumemi_gen/internal/stop

const cms = "gen/fixtures/cms"

@external(javascript, "./yumemi_s1_test_ffi.mjs", "copy_app")
fn copy_app(from: String) -> String

@external(javascript, "./yumemi_s1_test_ffi.mjs", "remove_app")
fn remove_app(dir: String) -> Nil

@external(javascript, "./yumemi_s1_test_ffi.mjs", "edit")
fn edit(dir: String, path: String, from: String, to: String) -> Bool

@external(javascript, "./yumemi_016_b9_test_ffi.mjs", "check")
fn check(which: String) -> String

@external(javascript, "./yumemi_016_b9_test_ffi.mjs", "write_file")
fn write_file(dir: String, path: String, text: String) -> Nil

/// Copies `from`, applies `edits`, and runs codegen, returning (exit_code, diagnostic_text, `http_runtime.mjs` contents).
fn generated(
  from: String,
  edits: List(#(String, String, String)),
) -> #(Int, List(String), String) {
  generated_writing(from, edits, [])
}

/// Variant of `generated` that also writes extra files `(path, content)` into the copy.
fn generated_writing(
  from: String,
  edits: List(#(String, String, String)),
  files: List(#(String, String)),
) -> #(Int, List(String), String) {
  let dir = copy_app(from)
  list.each(edits, fn(item) {
    let #(path, old, new) = item
    edit(dir, path, old, new) |> should.be_true
  })
  list.each(files, fn(item) { write_file(dir, item.0, item.1) })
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

fn quiet(lines: List(String)) -> List(String) {
  list.filter(lines, fn(line) { !string.contains(line, "[exit 0 warning]") })
}

fn says(lines: List(String), text: String) -> Bool {
  list.any(lines, fn(line) { string.contains(line, text) })
}

// -- Codegen: ConsentDeclaration ------------------------------------------------

const server = "src/server.gleam"

/// Replaces the `adult` declaration in the cms copy with one backed by `consent`.
fn consent_declaration(consent: String) -> List(#(String, String, String)) {
  [
    #(
      server,
      "Declaration(kind: \"adult\", claim: \"adult_declared_at\", max_age_days: 395),",
      "server.ConsentDeclaration(kind: \"adult\", claim: \"adult_declared_at\", max_age_days: 395, consent: \""
        <> consent
        <> "\"),",
    ),
    #(
      server,
      "[\"use\", \"handling\", \"identity\"]",
      "[\"use\", \"handling\", \"identity\", \"adult\"]",
    ),
  ]
}

/// Codegen succeeds and emits the consent name on `browserCookie`; declarations without `consent` omit it.
pub fn consent_declaration_is_generated_test() {
  let #(code, lines, http) = generated(cms, consent_declaration("adult"))
  quiet(lines) |> should.equal([])
  code |> should.equal(0)
  string.contains(
    http,
    "declarations:[{kind:'adult',claim:'adult_declared_at',maxAgeDays:395,consent:'adult'},{kind:'region',claim:'region_declared_at',maxAgeDays:30}]}",
  )
  |> should.be_true
}

/// An unknown consent name not listed in `consents` exits 4 (same check as article 32).
pub fn consent_declaration_names_a_declared_consent_test() {
  let #(code, lines, _) = generated(cms, consent_declaration("adulthood"))
  code |> should.equal(4)
  says(
    lines,
    "server.gleam: ConsentDeclaration(kind: \"adult\") in browser.declarations: the consent \"adulthood\" is not in `consents` of src/server.gleam",
  )
  |> should.be_true
}

/// Without `ConsentDeclaration`, cms output omits the `consent` field.
pub fn plain_declaration_is_unchanged_test() {
  let #(code, _, http) = generated(cms, [])
  code |> should.equal(0)
  string.contains(http, "consent:") |> should.be_false
  string.contains(
    http,
    "declarations:[{kind:'adult',claim:'adult_declared_at',maxAgeDays:395},{kind:'region',claim:'region_declared_at',maxAgeDays:30}]}",
  )
  |> should.be_true
}

// -- Codegen: face calling a counting-route Service (article 67) ----------------

const gate = "public/src/gate.gleam"

const resolve = "src/service/page_resolve.gleam"

/// Switches the counting route in the cms copy to `ToService("page_resolve")`.
fn to_service() -> List(#(String, String, String)) {
  [
    #(
      gate,
      "sink: Store(
      resolve: Some(\"page_resolve\"),
      rollup_by: [\"section\"],
      exclude_when: [\"own\"],
    ),",
      "sink: ToService(\"page_resolve\"),",
    ),
    #(gate, "Slug, Store,", "Slug, ToService,"),
    #(
      resolve,
      "Args(path: String)",
      "Args(id: title.Title, client_at: time.Datetime, kind: NavKind, path: title.Title, prev: option.Option(title.Title), referrer_path: option.Option(String), referrer_host: option.Option(title.Title), source_key: option.Option(title.Title))",
    ),
    #(
      resolve,
      "import gleam/string",
      "import gleam/option\nimport gleam/string\nimport gen/types/title\nimport yumemi/time\n\npub type NavKind {\n  Initial\n  Reload\n  Spa\n}",
    ),
  ]
}

/// Face Block reading the Out type of a counting-route Service (api emits a route, runtime does not call it).
fn face_calls_counted() -> List(#(String, String, String)) {
  list.append(to_service(), [
    #(
      "public/src/blocks/notice.gleam",
      "import yumemi/front/el",
      "import yumemi/front/el\nimport gen/out/page_resolve",
    ),
    #(
      "public/src/blocks/notice.gleam",
      "pub type In =\n  Nil",
      "pub type In =\n  page_resolve.Out",
    ),
  ])
}

/// A face calling a counting-route Service exits 4 naming both face and Service; other apps pass.
pub fn face_calling_a_counted_service_stops_test() {
  let #(code, lines, _) = generated(cms, to_service())
  code |> should.equal(0)
  says(lines, "(article 67)") |> should.be_false
  let #(code, lines, _) = generated(cms, face_calls_counted())
  code |> should.equal(4)
  says(
    lines,
    "public: the face calls page_resolve, the counting sink Service of the gate's pageview (public), which has no api route (404 at run time) (article 67) — do not call it from a face; only the pageview endpoint calls a counting sink Service",
  )
  |> should.be_true
}

const counted_stop =
  "public: the face calls page_resolve, the counting sink Service of the gate's pageview (public), which has no api route (404 at run time) (article 67) — do not call it from a face; only the pageview endpoint calls a counting sink Service"

/// Face Layout Widget referencing a counting-route Service in `of`.
pub fn widget_calling_a_counted_service_stops_test() {
  let #(code, lines, _) =
    generated(
      cms,
      list.append(to_service(), [
        #(
          "public/src/layout.gleam",
          "Widget(area: \"page\", of: service.WidgetList, render: One(blocks.Feed)),",
          "Widget(area: \"page\", of: service.PageResolve, render: One(blocks.Feed)),",
        ),
      ]),
    )
  code |> should.equal(4)
  says(lines, counted_stop) |> should.be_true
}

/// Face Component `calls` referencing a counting-route Service.
pub fn component_calls_a_counted_service_stops_test() {
  let #(code, lines, _) =
    generated_writing(cms, to_service(), [
      #(
        "public/src/components/count_send.gleam",
        component("[service.PageResolve]", ""),
      ),
    ])
  code |> should.equal(4)
  says(lines, counted_stop) |> should.be_true
}

/// Face Component `reloads` `read` referencing a counting-route Service (while `calls` targets another Service).
pub fn component_reloads_a_counted_service_stops_test() {
  let #(code, lines, _) =
    generated_writing(cms, to_service(), [
      #(
        "public/src/components/count_send.gleam",
        component(
          "[service.WidgetList]",
          "\npub const reloads: live.Reloads(service.Service, resolve.Field) = live.Reloads(\n  read: service.PageResolve,\n  on: [resolve.Path],\n)\n",
        ),
      ),
    ])
  code |> should.equal(4)
  says(lines, counted_stop) |> should.be_true
}

/// Helper returning Component source calling a counting-route Service (`calls` plus optional `reloads` line).
fn component(calls: String, reloads: String) -> String {
  "//// 数える口の Service を呼ぶ Component(第 67 条の test)。

import gen/live/page_resolve as resolve
import gen/route
import gen/service
import yumemi/front/el.{type Element}
import yumemi/front/html
import yumemi/front/live

pub const calls: List(service.Service) = " <> calls <> "

pub const after_send: List(#(service.Service, live.After(route.Route))) = []
" <> reloads <> "
pub fn view(_it: resolve.Args) -> Element {
  html.div_([], [el.text(\"数える\")])
}
"
}

// -- Entry verification (child node) --------------------------------------------

fn all_ok(output: String) -> Nil {
  let lines = string.split(output, "\n")
  list.filter(lines, fn(line) { !string.starts_with(line, "ok ") })
  |> should.equal([])
  { output != "" } |> should.be_true
}

/// Anonymous requests use cookie declarations only; signed-in browser requests use consent only; API key/MCP use cookies only.
pub fn declaration_reads_the_account_consent_test() {
  check("read") |> all_ok
}

/// Hand-written `judge` runs after mapping and can override per-entrypoint exceptions.
pub fn judge_hook_runs_after_the_mapping_test() {
  check("hook") |> all_ok
}

/// Session reads re-bake declarations onto the cookie for consenting accounts (`Set-Cookie` and `framework/browser` entry).
pub fn session_read_bakes_the_declaration_test() {
  check("bake") |> all_ok
}

/// When re-baking fails (DB or key error), the response is unchanged and one log line is emitted without secret values.
pub fn failed_bake_keeps_the_response_test() {
  check("fail") |> all_ok
}

/// Without `consent` on browser declarations, reads and session reads behave as before.
pub fn plain_browser_is_unchanged_test() {
  check("plain") |> all_ok
}
