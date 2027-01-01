//// Regression tests for BlobCopy `from`, attached endpoint bodies, `Split` decoding in codecs,
//// component stylesheets, and client-side navigation between pages.

import glance
import gleam/list
import gleam/string
import gleeunit/should
import simplifile
import yumemi_gen/internal/emit/back
import yumemi_gen/internal/emit/front as front_emit
import yumemi_gen/internal/emit/hash
import yumemi_gen/internal/face
import yumemi_gen/internal/reader
import yumemi_gen/internal/reader/front as reader_front
import yumemi_gen/internal/source

const article_fixture = "gen/fixtures/article"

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

fn back_file(units: List(source.Unit), path: String) -> String {
  let assert Ok(app) = reader.read(units)
  let assert Ok(file) =
    back.emit(app, units, hash.of(units), [], []).files
    |> list.find(fn(file) { file.path == path })
  file.text
}

// ── Split record decoding ───────────────────────────────────────────

/// Add a record (`Origin`) split across two columns with `Split` to `Category`.
fn split_category() -> source.Unit {
  unit(
    "entity/category",
    "import gen/types/category_name.{type CategoryName}\n"
      <> "import gleam/option.{type Option}\n\n"
      <> "pub type Origin {\n  Origin(chat: String, message: CategoryName)\n}\n\n"
      <> "pub type Category {\n  Category(name: CategoryName, origin: Option(Origin), first: Origin)\n}\n\n"
      <> "pub fn key(it: Category) -> CategoryName {\n  it.name\n}\n\n"
      <> "pub const collection: String = \"categories\"\n",
  )
}

fn split_server() -> source.Unit {
  let assert Ok(units) = source.load(article_fixture)
  let assert Ok(server) = list.find(units, fn(item) { item.path == "server" })
  unit(
    "server",
    string.replace(
      server.text,
      "import yumemi/server.{",
      "import yumemi/server.{Split, ",
    )
      <> "\npub const storage: List(server.Storage) = [\n"
      <> "  Split(entity: \"category\", property: \"origin\", columns: [#(\"chat\", \"origin_chat\"), #(\"message\", \"origin_id\")]),\n"
      <> "  Split(entity: \"category\", property: \"first\", columns: [#(\"chat\", \"first_chat\"), #(\"message\", \"first_id\")]),\n"
      <> "]\n",
  )
}

/// Reconstruct a `Split` record field from its individual columns instead of referencing an undefined identifier.
pub fn codec_reads_split_record_from_columns_test() {
  let assert Ok(units) = source.load(article_fixture)
  let units = replace(units, [split_category(), split_server()])
  let codec = back_file(units, "src/gen/codec.mjs")
  string.contains(
    codec,
    "option((r.origin_chat==null?null:{chat:r.origin_chat,message:r.origin_id}),v=>category.Origin$Origin(String(v.chat),parse('category_name',String(v.message))))",
  )
  |> should.be_true
  string.contains(
    codec,
    "category.Origin$Origin(String({chat:r.first_chat,message:r.first_id}.chat),parse('category_name',String({chat:r.first_chat,message:r.first_id}.message)))",
  )
  |> should.be_true
  // Do not emit the comma-separated column names (`a,b`) directly as a JS expression.
  string.contains(codec, "r.origin_chat,origin_id") |> should.be_false
  string.contains(codec, "r.first_chat,first_id") |> should.be_false
}

// ── Read retry on timeout ───────────────────────────────────────────

@external(javascript, "./yumemi_fix_0114_test_ffi.mjs", "driver_read_retry")
fn driver_read_retry() -> String

/// The driver times out and retries read queries once, logging non-DB failures with their body; writes are never retried.
pub fn driver_reads_retry_once_on_timeout_test() {
  let out = driver_read_retry()
  string.contains(out, "NG ") |> should.be_false
  string.contains(out, "STDERR") |> should.be_false
  string.split(out, "\n") |> list.length |> should.equal(13)
}

// ── BlobCopy and attached endpoint bodies ───────────────────────────

/// Replace backend and face units and return a single generated face file.
fn face_file(
  back_extra: List(source.Unit),
  face_extra: List(source.Unit),
  path: String,
) -> Result(String, Nil) {
  let assert Ok(back_units) = source.load(article_fixture)
  let back_units = replace(back_units, back_extra)
  let assert Ok(app) = reader.read(back_units)
  let assert Ok(face_units) = source.load(article_fixture <> "/public")
  let face_units = replace(face_units, face_extra)
  let assert Ok(front_model) =
    reader_front.read("public", face_units, app.services)
  let package =
    face.Package(
      name: "public",
      path: article_fixture <> "/public",
      pages: face.UndeclaredPages,
      units: face_units,
    )
  front_emit.emit(app, back_units, package, front_model, hash.of(back_units))
  |> list.find(fn(file) { file.path == path })
  |> result_map(fn(file) {
    // Generated Gleam files must parse as valid Gleam syntax.
    case string.ends_with(file.path, ".gleam") {
      True -> {
        let assert Ok(_) = glance.module(file.text)
        Nil
      }
      False -> Nil
    }
    file.text
  })
}

fn result_map(value: Result(a, Nil), f: fn(a) -> b) -> Result(b, Nil) {
  case value {
    Ok(inner) -> Ok(f(inner))
    Error(Nil) -> Error(Nil)
  }
}

/// BlobCopy live supports copying from a URL in addition to file uploads.
/// `Args` holds both `file` and `from`; when no file is present, the runtime sends `{from}` as JSON
/// and writes the returned `key` into the `OutKey` slot.
pub fn blob_copy_live_copies_from_url_test() {
  let assert Ok(text) = face_file([], [], "public/src/gen/live/blob_copy.gleam")
  string.contains(
    text,
    "pub type Args {\n  Args(file: String, from: String)\n}",
  )
  |> should.be_true
  string.contains(text, "pub type Field {\n  File\n  From\n}") |> should.be_true
  string.contains(text, "pub type Slot {\n  OutKey\n}") |> should.be_true
  let assert Ok(runtime) =
    simplifile.read("build/dev/javascript/yumemi/yumemi/front/interactive.mjs")
  string.contains(runtime, "body: JSON.stringify({ from: args.from }),")
  |> should.be_true
}

fn switch_server() -> source.Unit {
  let assert Ok(units) = source.load(article_fixture)
  let assert Ok(server) = list.find(units, fn(item) { item.path == "server" })
  unit(
    "server",
    server.text
      |> string.replace(
        "import yumemi/server.{",
        "import yumemi/server.{SwitchSubject, ",
      )
      |> string.replace(
        "  ReadSession(attached: \"fixture_session\"),\n",
        "  ReadSession(attached: \"fixture_session\"),\n  SwitchSubject(attached: \"fixture_sync\"),\n",
      ),
  )
}

fn sync_component() -> source.Unit {
  unit(
    "components/subject_switch",
    // `pub const target` is folded into `calls`, and `view` takes `Args`.
    "import yumemi/front\nimport yumemi/front/css\nimport yumemi/front/el\n"
      <> "import gen/api\nimport gen/live/fixture_sync as sync\nimport gen/service\n\n"
      <> "pub const calls: List(front.Target(service.Service, api.Attached)) = [front.Entry(api.FixtureSync)]\n\n"
      <> "pub fn view(_it: sync.Args) -> el.Element {\n"
      <> "  sync.send(css.class([]), [el.text(\"switch\")])\n}\n",
  )
}

/// Live bindings for an attached endpoint whose framework role reads a request body (e.g. `SwitchSubject`)
/// carry `{kind, id}` in `Args` and include them in the runtime entry spec.
pub fn attached_live_sends_role_body_test() {
  let assert Ok(text) =
    face_file(
      [switch_server()],
      [sync_component()],
      "public/src/gen/live/fixture_sync.gleam",
    )
  string.contains(text, "pub type Field {\n  Kind\n  Id\n}") |> should.be_true
  string.contains(text, "pub type Args {\n  Args(kind: String, id: String)\n}")
  |> should.be_true
  string.contains(text, "#(\"kind\", live.json_string(args.kind)),")
  |> should.be_true
  let assert Ok(client) =
    face_file(
      [switch_server()],
      [sync_component()],
      "public/priv/static/_yumemi/client.mjs",
    )
  string.contains(
    client,
    "\"fixture_sync\": { \"method\": \"POST\", \"path\": \"/fixture/sync\", \"read\": false, \"upload\": false, \"accepted\": false, \"entry\": true, \"args\": [{ \"name\": \"kind\", \"wire\": \"text\", \"blob\": false }, { \"name\": \"id\", \"wire\": \"text\", \"blob\": false }]",
  )
  |> should.be_true
}

/// An attached endpoint with no role body keeps empty `Args` and sends `null` as the request body.
pub fn attached_live_without_role_body_keeps_null_test() {
  let assert Ok(text) =
    face_file([], [sync_component()], "public/src/gen/live/fixture_sync.gleam")
  string.contains(text, "pub type Field\n") |> should.be_true
  string.contains(text, "pub type Args {\n  Args\n}") |> should.be_true
  let assert Ok(client) =
    face_file([], [sync_component()], "public/priv/static/_yumemi/client.mjs")
  string.contains(client, "\"entry\": true, \"args\": []") |> should.be_true
  let assert Ok(runtime) =
    simplifile.read("build/dev/javascript/yumemi/yumemi/front/interactive.mjs")
  string.contains(runtime, "spec.entry && spec.args.length === 0 ? \"null\"")
  |> should.be_true
}

// ── Component stylesheets ───────────────────────────────────────────

@external(javascript, "./yumemi_fix_0114_test_ffi.mjs", "island_stylesheet")
fn island_stylesheet() -> String

/// Rendering an element with a sketch CSS class does not panic even outside a stylesheet collection scope.
pub fn island_renders_sketch_class_under_stylesheet_test() {
  let out = island_stylesheet()
  string.contains(out, "NG ") |> should.be_false
  string.split(out, "\n") |> list.length |> should.equal(8)
}

// ── Client navigation ───────────────────────────────────────────────

fn counting_gate() -> source.Unit {
  unit(
    "gate",
    "import yumemi/gate.{Exact, Gate, NavKind, Pageview, Path, SignIn, Store}\n"
      <> "import gleam/option.{None}\n\n"
      <> "pub const gate: gate.Gate = Gate(\n"
      <> "  sign_in: SignIn(path: \"/auth/sign-in\", fallback_origin: \"https://auth.example\"),\n"
      <> "  rules: [],\n  redirects: [],\n  csp: [],\n"
      <> "  pageview: Pageview(pages: [Exact(\"/status\")], only: [], fields: [NavKind, Path], sink: Store(resolve: None, rollup_by: [], exclude_when: [])),\n"
      <> ")\n",
  )
}

/// The generated client configures client-side navigation over the face's page routes
/// and registers each interactive component by custom element tag without a separate `boot()` call.
pub fn client_starts_navigation_over_page_routes_test() {
  let assert Ok(text) =
    face_file([], [], "public/priv/static/_yumemi/client.mjs")
  string.contains(
    text,
    "import { go as navigateGo, reload as reloadPage, start as startNavigation } from \"__YUMEMI_BUILD__/yumemi/yumemi/front/navigate.mjs\";",
  )
  |> should.be_true
  string.contains(text, "boot") |> should.be_false
  string.contains(
    text,
    "startNavigation({ routes: [\"/article/:slug\", \"/status\"] });",
  )
  |> should.be_true
  string.contains(text, "  \"like-button\": {\n") |> should.be_true
}

/// Pages counted for pageviews remain in the client navigation route table.
/// Navigate requests are not reported directly, so no pageview sink is passed to `startNavigation`.
pub fn navigation_keeps_counted_pages_and_passes_pageview_test() {
  let assert Ok(text) =
    face_file([], [counting_gate()], "public/priv/static/_yumemi/client.mjs")
  string.contains(
    text,
    // No separate `boot()` call is emitted.
    "startNavigation({ routes: [\"/article/:slug\", \"/status\"] });",
  )
  |> should.be_true
}

/// Pages with gate-configured CSP directives stay in the route table with their per-route CSP string
/// so the client only swaps documents whose CSP matches the current document.
pub fn navigation_carries_csp_pages_test() {
  // CSP is configured via `gate.csp` rather than an entry-level `frame_src`.
  let csp_gate =
    unit(
      "gate",
      "import yumemi/gate.{Csp, Exact, FrameSrc, Gate, NoPageview, SignIn}\n\n"
        <> "pub const gate: gate.Gate = Gate(\n"
        <> "  sign_in: SignIn(path: \"/auth/sign-in\", fallback_origin: \"https://auth.example\"),\n"
        <> "  rules: [],\n  redirects: [],\n  csp: [Csp(pages: [Exact(\"/status\")], directives: [FrameSrc([\"frames.example\"])])],\n"
        <> "  pageview: NoPageview,\n"
        <> ")\n",
    )
  let assert Ok(text) =
    face_file([], [csp_gate], "public/priv/static/_yumemi/client.mjs")
  string.contains(
    text,
    // Each CSP directive includes `'self'`.
    "startNavigation({ routes: [\"/article/:slug\", \"/status\"], csp: { \"/status\": \"frame-src 'self' https://frames.example\" } });",
  )
  |> should.be_true
}

/// Post-action `ReloadPage` and `GoTo` transitions delegate to `navigate.mjs`'s `reload` and `go`
/// instead of calling `location.assign`.
pub fn done_reload_goes_through_navigation_test() {
  let assert Ok(text) =
    face_file([], [], "public/priv/static/_yumemi/client.mjs")
  string.contains(
    text,
    "import { go as navigateGo, reload as reloadPage, start as startNavigation } from \"__YUMEMI_BUILD__/yumemi/yumemi/front/navigate.mjs\";",
  )
  |> should.be_true
  string.contains(text, "  go: navigateGo, reload: reloadPage,\n")
  |> should.be_true
  string.contains(text, "location.assign") |> should.be_false
}

@external(javascript, "./yumemi_fix_0114_test_ffi.mjs", "navigation_rules")
fn navigation_rules() -> String

/// Checks Navigation API event filtering and document-swappability rules in `navigate.mjs`.
pub fn navigation_intercepts_only_routed_plain_clicks_test() {
  let out = navigation_rules()
  string.contains(out, "NG ") |> should.be_false
  string.split(out, "\n") |> list.length |> should.equal(19)
}

@external(javascript, "./yumemi_fix_0114_test_ffi.mjs", "read_classification")
fn read_classification() -> String

/// Ensures write SQL (user functions, `SELECT INTO`, CTE updates after literals, quoted calls) is never classified as read-only for retry.
pub fn read_classification_never_reads_writes_test() {
  let out = read_classification()
  string.contains(out, "NG ") |> should.be_false
  string.contains(out, "STDERR") |> should.be_false
  string.split(out, "\n") |> list.length |> should.equal(21)
}
