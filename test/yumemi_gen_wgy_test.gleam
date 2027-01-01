//// Tests for `src/server.gleam` declarations, attached endpoint routing, route overrides and target resolution,
//// and generated backend modules (registry / codec / queue / cron / shell).

import glance
import gleam/list
import gleam/string
import gleeunit/should
import yumemi_gen
import yumemi_gen/internal/emit/back
import yumemi_gen/internal/emit/codec
import yumemi_gen/internal/emit/entry
import yumemi_gen/internal/emit/hash
import yumemi_gen/internal/emit/reads
import yumemi_gen/internal/emit/root
import yumemi_gen/internal/emit/types
import yumemi_gen/internal/emit/verb
import yumemi_gen/internal/reader
import yumemi_gen/internal/reader/cms
import yumemi_gen/internal/reader/server as server_reader
import yumemi_gen/internal/source
import yumemi_gen/internal/stop

const article_fixture = "gen/fixtures/article"

const ambiguous_fixture = "gen/fixtures/route_ambiguous"

fn unit(path: String, text: String) -> source.Unit {
  let assert Ok(module) = glance.module(text)
  source.Unit(path: path, text: text, module: module)
}

fn units_with(app_dir: String, extra: List(source.Unit)) -> List(source.Unit) {
  let assert Ok(units) = source.load(app_dir)
  let paths = list.map(extra, fn(item) { item.path })
  list.append(
    list.filter(units, fn(item) { !list.contains(paths, item.path) }),
    extra,
  )
}

fn without(app_dir: String, path: String) -> List(source.Unit) {
  let assert Ok(units) = source.load(app_dir)
  list.filter(units, fn(item) { item.path != path })
}

fn back_files(units: List(source.Unit)) -> List(#(String, String)) {
  let assert Ok(app) = reader.read(units)
  back.emit(app, units, hash.of(units), [], []).files
  |> list.map(fn(file) { #(file.path, file.text) })
}

fn file(files: List(#(String, String)), path: String) -> String {
  let assert Ok(#(_, text)) = list.find(files, fn(item) { item.0 == path })
  text
}

fn server(text: String) -> source.Unit {
  unit(
    "server",
    "import yumemi/server.{Alias, Anyone, ApiKey, Attached, AttachedAlias, Cron, Delete, EachDue, Get, Hook, Hooked, Internal, Party, Post, Put, Route, RouteVia, Session}\n\n"
      <> text,
  )
}

// ── Direction ───────────────────────────────────────────────────────────────

/// Attached routes are read from `src/server.gleam`; generated `http_runtime.mjs` is never an input.
pub fn attached_is_read_from_the_server_declaration_test() {
  let assert Ok(units) = source.load(article_fixture)
  let assert Ok(app) = reader.read(units)
  app.attached
  |> list.map(fn(route) {
    route.name <> " " <> route.method <> " " <> route.who
  })
  |> should.equal([
    "FixtureBrowser GET anyone", "FixtureSync POST party", "BlobCopy POST party",
    "FixtureSession GET anyone",
  ])
  let assert Ok(bare) = reader.read(without(article_fixture, "server"))
  bare.attached |> should.equal([])
  bare.server.declared |> should.be_false
}

/// Unrecognized declaration shapes stop the reader instead of silently dropping endpoints.
pub fn unreadable_server_declaration_stops_the_reader_test() {
  let units =
    units_with(article_fixture, [
      server(
        "pub const routes: List(server.Route) = [Route(service: \"article_list\", method: Patch, path: \"/x\")]\n",
      ),
    ])
  let assert Error(reader.Unsupported(where: "server", detail: detail)) =
    reader.read(units)
  string.contains(detail, "method is not Get / Post / Put / Delete")
  |> should.be_true
}

/// References to unknown services, attached endpoints, or hooks stop with exit 4 and name the offending entry.
pub fn unknown_names_in_the_server_declaration_are_exit_four_test() {
  let units =
    units_with(article_fixture, [
      server(
        "pub const routes: List(server.Route) = [Internal(service: \"ghost\"), Internal(service: \"article_list\"), Internal(service: \"article_list\")]\n"
        <> "pub const aliases: List(server.Alias) = [AttachedAlias(name: \"x_v1\", attached: \"nope\", method: Post, path: \"/v1/x\", credential: ApiKey, who: Party)]\n"
        <> "pub const cron: List(server.Cron) = [Cron(schedule: \"0 1 * * *\", jobs: [Hooked(service: \"article_list\", hook: \"missing\")])]\n",
      ),
    ])
  let assert Ok(app) = reader.read(units)
  let notes = server_reader.notes(app)
  list.length(notes) |> should.equal(4)
  list.all(notes, fn(note) { note.class == stop.Conflict }) |> should.be_true
  [
    "routes: no such Service: ghost",
    "routes: the same Service in 2 rows: article_list",
    "no such attached: nope",
    "the hook is not in hooks: missing",
  ]
  |> list.each(fn(text) {
    list.any(notes, fn(note) { string.contains(note.text, text) })
    |> should.be_true
  })
}

// ── Route overrides ─────────────────────────────────────────────────────────

/// Overrides replace the derived `(method, path)` and are exposed only on matching entries; `Internal` exposes no HTTP route.
pub fn route_override_replaces_the_derived_route_test() {
  let units =
    units_with(article_fixture, [
      server(
        "pub const routes: List(server.Route) = [\n"
        <> "  Route(service: \"article_list\", method: Get, path: \"/api/listing/:page\"),\n"
        <> "  RouteVia(service: \"article_read\", method: Get, path: \"/api/v1/articles/:slug\", credential: ApiKey),\n"
        <> "  Internal(service: \"widget_list\"),\n"
        <> "]\n",
      ),
    ])
  let assert Ok(app) = reader.read(units)
  let routes = entry.routes(app)
  let of = fn(service) {
    routes
    |> list.filter(fn(route) { route.service == service })
    |> list.map(fn(route) {
      route.face <> " " <> route.method <> " " <> route.path
    })
  }
  of("article_list")
  |> should.equal([
    "admin GET /api/listing/{page}",
    "public GET /api/listing/{page}",
  ])
  // Both fixture entries use Session, so the ApiKey override exposes no route.
  of("article_read") |> should.equal([])
  of("widget_list") |> should.equal([])
  let assert Ok(route) =
    list.find(routes, fn(route) { route.service == "article_list" })
  route.path_keys |> should.equal(["page"])
}

/// Even when name prefixes are ambiguous, targets resolve via the `allow` entity (or candidates holding it).
pub fn ambiguous_target_resolves_by_the_allow_entity_test() {
  let units =
    units_with(ambiguous_fixture, [
      unit(
        "entity/muse",
        "pub type Muse {\n  Muse(id: String)\n}\n\npub fn key(it: Muse) -> String {\n  it.id\n}\n\npub const collection: String = \"muses\"\n",
      ),
      unit(
        "entity/muse_schedule",
        "import entity/muse.{type Muse}\nimport yumemi/er.{type Held}\n\npub type MuseSchedule {\n  MuseSchedule(id: String, muse: Held(Muse))\n}\n\npub fn key(it: MuseSchedule) -> String {\n  it.id\n}\n\npub const collection: String = \"muse_schedules\"\n",
      ),
      unit(
        "service/schedule_add",
        "import yumemi/effect.{type Effect, Write}\nimport yumemi/step.{type Start, type Step}\nimport gen/allow/muse as allow\nimport gen/face.{type Face, Test}\nimport gen/root/schedule_add.{type Actor, type Root, type Service, Service}\n\npub const effect: Effect = Write\n\npub const faces: List(Face) = [Test]\n\npub type Args {\n  Args\n}\n\npub type Error\n\npub const service: Service(Args, Nil, Error) = Service(allow: [allow.Anyone], logic: logic)\n\npub fn logic(_by: Actor, _it: Root, _args: Args) -> Step(Nil, Error, Start) {\n  todo\n}\n",
      ),
    ])
  let assert Ok(app) = reader.read(units)
  let assert [route] =
    entry.routes(app)
    |> list.filter(fn(route) { route.service == "schedule_add" })
  route.method |> should.equal("POST")
  route.path |> should.equal("/test/muse_schedules")
}

// ── Generated backend modules ───────────────────────────────────────────────

/// `registry.mjs` emits one row per service, including overrides, credentials, single-entry locks, aliases, and attached aliases.
pub fn registry_rows_follow_the_declarations_test() {
  let units =
    units_with(article_fixture, [
      server(
        "pub const routes: List(server.Route) = [RouteVia(service: \"article_read\", method: Get, path: \"/api/v1/articles/:slug\", credential: ApiKey), Internal(service: \"widget_list\")]\n"
        <> "pub const aliases: List(server.Alias) = [\n"
        <> "  Alias(name: \"article_publish_v1\", service: \"article_publish\", method: Put, path: \"/api/v1/articles/:external_id/publish\", credential: ApiKey, external_id: True),\n"
        <> "  AttachedAlias(name: \"blob_copy_v1\", attached: \"blob_copy\", method: Post, path: \"/api/v1/blobs\", credential: ApiKey, who: Party),\n"
        <> "]\n"
        <> "pub const attached: List(server.Attached) = [Attached(name: \"blob_copy\", method: Post, path: \"/api/blobs\", who: Party)]\n",
      ),
    ])
  let registry = file(back_files(units), "src/gen/registry.mjs")
  string.starts_with(registry, "//// GENERATED from ") |> should.be_true
  string.contains(registry, "[sha256:") |> should.be_true
  [
    "{ name: 'article_read', module: article_read, root: root_article_read, method: 'GET', path: '/api/v1/articles/:slug', fields: ['slug'], folded: null, credential: 'api_key' },",
    "{ name: 'widget_list', module: widget_list, root: root_widget_list, method: null, path: null,",
    "{ name: 'article_retract', module: article_retract, root: root_article_retract, method: 'POST', path: '/api/admin/articles/:slug/retract', fields: ['slug'], folded: null, entry: 'admin' },",
    "{ name: 'article_publish_v1', module: article_publish, root: root_article_publish, method: 'PUT', path: '/api/v1/articles/:external_id/publish', fields: ['slug'], folded: null, credential: 'api_key', target: 'article_publish', externalId: true },",
    "{ name: 'blob_copy_v1', module: null, root: null, method: 'POST', path: '/api/v1/blobs', fields: [], folded: null, credential: 'api_key', target: 'blob_copy', who: 'party' },",
    // Session routes with different prefixes per face emit the second as a `<service>_<entry>` alias row.
    "{ name: 'article_list_public', module: article_list, root: root_article_list, method: 'GET', path: '/api/articles', fields: ['limit', 'cursor'], folded: null, target: 'article_list' },",
    "import { validateWho } from '../../yumemi/yumemi/server/contracts.mjs';",
  ]
  |> list.each(fn(row) { string.contains(registry, row) |> should.be_true })
}

/// Apps without a `server` declaration emit no backend files.
pub fn no_server_declaration_means_no_back_files_test() {
  back_files(without(article_fixture, "server")) |> should.equal([])
}

/// `codec.mjs` derives decoders from entity property types; declared `decode_*` hooks are re-exported and take precedence.
pub fn codec_derives_decoders_and_reexports_hooks_test() {
  let units =
    units_with(article_fixture, [
      server(
        "pub const hooks: List(server.Hook) = [Hook(name: \"decode_staff\", module: \"hooks\"), Hook(name: \"decode_totals\", module: \"hooks\")]\n",
      ),
    ])
  let codec = file(back_files(units), "src/gen/codec.mjs")
  string.contains(codec, "export function decodeCategory(r) {")
  |> should.be_true
  // Entities with non-derivable properties (Multi) are omitted and listed in the header comment.
  string.contains(
    codec,
    "Decoders the declarations do not give (and no hook): article(tags is Multi)",
  )
  |> should.be_true
  string.contains(codec, "export function decodeStaff(r) {") |> should.be_false
  string.contains(codec, "export { decodeStaff } from '../hooks.mjs';")
  |> should.be_true
  string.contains(codec, "export { decodeTotals } from '../hooks.mjs';")
  |> should.be_true
  string.contains(
    codec,
    "import { codec } from '../../yumemi/yumemi/server/codec.mjs';",
  )
  |> should.be_true
  string.contains(codec, "export const scalar = {") |> should.be_true
  string.contains(codec, "parse('category_name',String(r.name))")
  |> should.be_true
}

/// Cron job JS names and shell schedule branches derive from declarations; only declared hooks are imported.
/// Durable Object class exports are declared via gear manifests.
pub fn cron_and_shell_follow_the_declarations_test() {
  let units =
    units_with(article_fixture, [
      server(
        "pub const cron: List(server.Cron) = [Cron(schedule: \"0 16 * * *\", jobs: [Hooked(service: \"article_list\", hook: \"list_args\"), EachDue(service: \"article_publish\", query: \"due\")])]\n"
        <> "pub const hooks: List(server.Hook) = [Hook(name: \"list_args\", module: \"hooks\")]\n",
      ),
    ])
  let files = back_files(units)
  let cron = file(files, "src/gen/cron_runtime.mjs")
  string.contains(cron, "export async function listArticle(") |> should.be_true
  string.contains(cron, "export async function publishDue(") |> should.be_true
  string.contains(cron, "query:'article_publish/due',idKey:'slug'")
  |> should.be_true
  string.contains(cron, "import { listArgs } from '../hooks.mjs';")
  |> should.be_true
  let shell = file(files, "src/gen/shell.mjs")
  string.contains(
    shell,
    "if(controller.cron==='0 16 * * *') execution.waitUntil(Promise.all([listArticle(db,t),publishDue(db,t)]));",
  )
  |> should.be_true
  // Pass a Workers Target holding `execution` so cron jobs' deferred work is awaited via `waitUntil`.
  string.contains(shell, "  const t=workersTarget(env,execution);\n")
  |> should.be_true
  string.contains(
    shell,
    "import { handlers, appSystem, durableObject, workersTarget } from '",
  )
  |> should.be_true
  string.contains(shell, "execution.waitUntil(sweep(db,env));")
  |> should.be_true
}

/// `sql.mjs` merges generated SQL with app `db/queries`, keeping the app's file when both define the same key.
pub fn sql_bundle_keeps_the_app_file_on_the_same_key_test() {
  let assert Ok(units) = source.load(article_fixture)
  let assert Ok(app) = reader.read(units)
  let out =
    back.emit(
      app,
      units,
      hash.of(units),
      [#("article_list/items", "-- app\nSELECT 1;\n")],
      [
        model_file("db/queries/article_list/items.sql", "-- generated\n"),
        model_file("db/queries/article_read/root.sql", "SELECT 2;\n"),
      ],
    )
  let assert Ok(sql) =
    list.find(out.files, fn(item) { item.path == "src/gen/sql.mjs" })
  string.contains(
    sql.text,
    "\"article_list/items\": \"-- app\\nSELECT 1;\\n\",",
  )
  |> should.be_true
  string.contains(sql.text, "\"article_read/root\": \"SELECT 2;\\n\",")
  |> should.be_true
  string.contains(sql.text, "-- generated") |> should.be_false
}

fn model_file(path: String, text: String) -> types.File {
  types.File(path: path, text: text)
}

/// The runtime `attached` table is emitted from the same declaration (no hand-maintained table at runtime).
pub fn attached_table_for_the_runtime_comes_from_the_declaration_test() {
  let assert Ok(units) = source.load(article_fixture)
  let attached = file(back_files(units), "src/gen/attached.mjs")
  [
    " {name:'fixture_browser',method:'GET',path:'/fixture/browser',who:'anyone'},",
    " {name:'fixture_sync',method:'POST',path:'/fixture/sync',who:'party'},",
    " {name:'blob_copy',method:'POST',path:'/api/blobs',who:'party'},",
  ]
  |> list.each(fn(row) { string.contains(attached, row) |> should.be_true })
}

// ── Connectors ──────────────────────────────────────────────────────────────

/// Connector declarations emit only FFI bindings; concrete types are provided by hand-written wrappers.
pub fn connector_ports_follow_the_declaration_test() {
  let units =
    units_with(article_fixture, [
      server(
        "pub const connectors = [
  Connector(name: \"heaven\", ports: [
    Pure(name: \"is_girl_page\", module: \"heaven_ffi\", js: \"isGirlPage\", arity: 1),
    Fetch(name: \"resolve\", module: \"heaven_ffi\", js: \"resolve\", arity: 2),
  ]),
  Connector(name: \"idp\", ports: [
    Call(name: \"invite\", op: \"invite\"),
    Send(name: \"notify\", op: \"notify\"),
    Enqueue(name: \"article_index\", kind: \"article_index\"),
  ]),
]",
      ),
    ])
  let files = back_files(units)
  let heaven = file(files, "src/gen/connector/heaven.gleam")
  string.starts_with(
    heaven,
    "//// GENERATED from server.connectors.heaven [sha256:",
  )
  |> should.be_true
  string.contains(
    heaven,
    "@external(javascript, \"../../heaven_ffi.mjs\", \"isGirlPage\")\npub fn is_girl_page(a1: a1) -> r",
  )
  |> should.be_true
  string.contains(
    heaven,
    "fn resolve_raw(ctx: Context, a1: a1, a2: a2) -> Promise(r)",
  )
  |> should.be_true
  string.contains(heaven, "pub fn resolve(a1: a1, a2: a2) -> connector.Read(r)")
  |> should.be_true
  string.contains(heaven, "operations_ffi") |> should.be_false
  let idp = file(files, "src/gen/connector/idp.gleam")
  string.contains(
    idp,
    "connector.read(fn(ctx) { call(ctx, \"invite\", input) })",
  )
  |> should.be_true
  string.contains(
    idp,
    "pub fn notify(input: a) -> connector.Write(Nil) {\n  connector.write(fn(ctx) { call(ctx, \"notify\", input) })",
  )
  |> should.be_true
  string.contains(
    idp,
    "connector.write(fn(ctx) { enqueue(ctx, \"article_index\", input) })",
  )
  |> should.be_true
}

/// Unknown connector port constructors stop the reader.
pub fn unreadable_connector_port_stops_the_reader_test() {
  let units =
    units_with(article_fixture, [
      server(
        "pub const connectors = [Connector(name: \"x\", ports: [Other(name: \"y\")])]",
      ),
    ])
  let assert Error(_) = reader.read(units)
}

// ── Storage and column mapping ──────────────────────────────────────────────

fn storage_units(storage: String) -> List(source.Unit) {
  units_with(article_fixture, [
    unit(
      "server",
      "import yumemi/server.{Array, Column, Split, Text}\n\n"
        <> "pub const storage: List(server.Storage) = "
        <> storage
        <> "\n",
    ),
  ])
}

/// `Column` renames columns in INSERT / RETURNING / UPDATE without changing the parameter count.
pub fn storage_renames_columns_test() {
  let units =
    storage_units(
      "[Column(entity: \"article\", property: \"title\", column: \"headline\")]",
    )
  let assert Ok(app) = reader.read(units)
  server_reader.notes(app) |> should.equal([])
  let files =
    verb.sql(app, hash.of(units))
    |> list.map(fn(file) { #(file.path, file.text) })
  let create = file(files, "db/queries/verb/create_article.sql")
  string.contains(create, "headline") |> should.be_true
  string.contains(create, ",title,") |> should.be_false
  let assert Ok(plain) = reader.read(without(article_fixture, "server"))
  let before =
    verb.sql(plain, hash.of(units))
    |> list.map(fn(file) { #(file.path, file.text) })
    |> file("db/queries/verb/create_article.sql")
  string.split(create, "$")
  |> list.length
  |> should.equal(string.split(before, "$") |> list.length)
}

/// `Text` maps constructor snake names to column values; `Split` splits one parameter into multiple columns.
/// Unknown entities or properties stop with exit 4.
pub fn storage_text_split_and_unknown_names_test() {
  let units =
    storage_units(
      "[Text(entity: \"article\", property: \"body\", values: [#(\"Short\", \"s\")]), Split(entity: \"article\", property: \"slug\", columns: [#(\"a\", \"slug_a\"), #(\"b\", \"slug_b\")]), Array(entity: \"ghost\", property: \"x\", element: \"uuid\"), Column(entity: \"article\", property: \"nope\", column: \"y\")]",
    )
  let assert Ok(app) = reader.read(units)
  let files =
    verb.sql(app, hash.of(units))
    |> list.map(fn(file) { #(file.path, file.text) })
  let create = file(files, "db/queries/verb/create_article.sql")
  string.contains(create, "slug_a,slug_b") |> should.be_true
  string.contains(create, "::jsonb->>'a')") |> should.be_true
  string.contains(create, "WHEN 'short' THEN 's'") |> should.be_true
  let notes = server_reader.notes(app)
  list.length(notes) |> should.equal(2)
  ["storage: no such Entity: ghost", "storage article: no such Property: nope"]
  |> list.each(fn(text) {
    list.any(notes, fn(note) { string.contains(note.text, text) })
    |> should.be_true
  })
}

// ── Manual SQL reads ────────────────────────────────────────────────────────

/// `ManualRead` emits a typed port in `gen/reads/<service>.gleam` (tupling multiple arguments); unknown services or hooks stop with exit 4.
pub fn manual_read_writes_the_typed_port_test() {
  let units =
    units_with(article_fixture, [
      unit(
        "server",
        "import yumemi/server.{Hook, ManualRead}\n\n"
          <> "pub const hooks: List(server.Hook) = [Hook(name: \"read_counts\", module: \"hooks\")]\n"
          <> "pub const reads: List(server.ManualRead) = [\n"
          <> "  ManualRead(service: \"article_create\", query: \"counts\", args: [#(\"muse\", \"String\"), #(\"since\", \"Date\")], returns: \"List(#(String, Int))\", imports: [\"yumemi/time.{type Date}\"], hook: \"read_counts\"),\n"
          <> "  ManualRead(service: \"ghost\", query: \"x\", args: [#(\"a\", \"String\")], returns: \"Int\", imports: [], hook: \"missing\"),\n"
          <> "]\n",
      ),
    ])
  let assert Ok(app) = reader.read(units)
  let files =
    reads.emit(app, hash.of(units))
    |> list.map(fn(file) { #(file.path, file.text) })
  let text = file(files, "src/gen/reads/article_create.gleam")
  string.contains(text, "import yumemi/time.{type Date}\n") |> should.be_true
  string.contains(
    text,
    "fn query(ctx: Context, owner: String, name: String, input: a) -> Promise(b)",
  )
  |> should.be_true
  string.contains(text, "then then: fn(List(#(String, Int))) -> Step(")
  |> should.be_true
  string.contains(
    text,
    "query(ctx, \"article_create\", \"counts\", #(muse, since))",
  )
  |> should.be_true
  let notes = server_reader.notes(app)
  list.any(notes, fn(note) {
    string.contains(note.text, "reads ghost/x: no such Service")
  })
  |> should.be_true
  list.any(notes, fn(note) {
    string.contains(note.text, "the hook is not in hooks: missing")
  })
  |> should.be_true
}

// ── Root shapes ─────────────────────────────────────────────────────────────

/// `Rootless` omits the entity row, `WithVersion` adds `version: Int`, and `Carried` attaches entry values
/// (importing `gleam/option` when typed as `Option(...)`).
pub fn root_shapes_follow_the_declaration_test() {
  let units =
    units_with(article_fixture, [
      unit(
        "server",
        "import yumemi/server.{Carried, Rootless, WithVersion}\n\n"
          <> "pub const roots: List(server.RootShape) = [\n"
          <> "  Rootless(service: \"article_read\"),\n"
          <> "  WithVersion(service: \"article_publish\"),\n"
          <> "  Carried(service: \"article_read\", name: \"browser\", type_: \"Option(BrowserId)\", import_: \"gen/types/browser_id.{type BrowserId}\"),\n"
          <> "  Rootless(service: \"ghost\"),\n"
          <> "]\n",
      ),
    ])
  let assert Ok(app) = reader.read(units)
  let files =
    root.emit(app, hash.of(units))
    |> list.map(fn(file) { #(file.path, file.text) })
  let read = file(files, "src/gen/root/article_read.gleam")
  string.contains(read, "browser: Option(BrowserId),\n    at: Datetime,")
  |> should.be_true
  string.contains(read, "import gleam/option.{type Option}") |> should.be_true
  string.contains(read, "article.Article") |> should.be_false
  let publish = file(files, "src/gen/root/article_publish.gleam")
  string.contains(publish, "    version: Int,\n") |> should.be_true
  server_reader.notes(app)
  |> list.any(fn(note) {
    string.contains(note.text, "roots: no such Service: ghost")
  })
  |> should.be_true
}

// ── `runtime.mjs` and `http_runtime.mjs` tables ─────────────────────────────

/// `runtime.mjs` passes declarative tables (verb params/transitions, read args, actor resolution) to the framework engine
/// with no service-name branching.
pub fn runtime_tables_follow_the_declarations_test() {
  let files = back_files(without(article_fixture, "noop"))
  let text = file(files, "src/gen/runtime.mjs")
  string.starts_with(
    text,
    "//// GENERATED from service Logic / verb / reads / outbox contracts [sha256:",
  )
  |> should.be_true
  string.contains(text, "from '../../yumemi/yumemi/server/runtime.mjs';")
  |> should.be_true
  string.contains(
    text,
    " create_article:{key:'verb/create_article',tuple:false,params:[['id'],['f','title','title']",
  )
  |> should.be_true
  string.contains(text, "['from',2],['to',2],['at']],transitions:{")
  |> should.be_true
  string.contains(text, " article_create:{kind:'direct',subject:'staff'},")
  |> should.be_true
  string.contains(
    text,
    "'article_list/items':{key:'article_list/items',args:[['enc'],['cursor']],allow:[",
  )
  |> should.be_true
  // Must not emit per-service branching (`name===` / `record.name===`).
  string.contains(text, "name===") |> should.be_false
}

/// `http_runtime.mjs` derives argument decode specs from `Args` types; entry hosts use `<NAME>_HOST`
/// and attached implementations reference declared hooks by name.
pub fn http_tables_follow_the_args_types_test() {
  let files = back_files(without(article_fixture, "noop"))
  let text = file(files, "src/gen/http_runtime.mjs")
  string.contains(
    text,
    " article_create:[['slug',['scalar','slug']],['title',['scalar','title']],['body',['scalar','body']],['category',['key']],['tags',['list',['key']]]],",
  )
  |> should.be_true
  string.contains(text, "from '../../yumemi/yumemi/server/http.mjs';")
  |> should.be_true
  string.contains(
    text,
    "import { attachedBlobCopy as h_attachedBlobCopy } from '../hooks.mjs';",
  )
  |> should.be_true
  string.contains(text, "blob_copy:h_attachedBlobCopy") |> should.be_true
  string.contains(text, "name===") |> should.be_false
}

/// `Text` storage mappings are inverted in codec decoders (column value -> snake name -> constructor).
pub fn text_storage_is_reversed_in_the_codec_test() {
  let units =
    units_with(article_fixture, [
      unit(
        "entity/memo",
        "import gen/types/title.{type Title}

pub type Mode {
  Draft
  Final
}

pub type Memo {
  Memo(title: Title, mode: Mode)
}

pub fn key(it: Memo) -> Title {
  it.title
}

pub const collection: String = \"memos\"
",
      ),
      unit(
        "server",
        "import yumemi/server.{Text}\n\n"
          <> "pub const storage: List(server.Storage) = [Text(entity: \"memo\", property: \"mode\", values: [#(\"Draft\", \"d\"), #(\"Final\", \"f\")])]\n",
      ),
    ])
  let assert Ok(app) = reader.read(units)
  let text = codec.text(app, units, "x")
  string.contains(
    text,
    "phase(memo,({'d':'draft','f':'final'}[r.mode]??r.mode))",
  )
  |> should.be_true
}

fn gate_service(name: String, who: String) -> source.Unit {
  unit("service/" <> name, "import entity/article
import yumemi/effect.{type Effect, Read}
import yumemi/step.{type Start, type Step}
import gen/allow/article as allow
import gen/face.{type Face, Public}
import gen/query as q
import gen/root/" <> name <> ".{type Actor, type Root, type Service, Service}

pub const effect: Effect = Read

pub const faces: List(Face) = [Public]

pub type Args {
  Args(title: String)
}

pub type Out {
  Out
}

pub type Error

pub type P {
  Title
}

pub const items: q.Select(P) = q.Select(
  from: q.Article,
  join: [],
  where: [q.Eq(q.ArticleTitle, q.Param(Title))],
  group: [],
  having: [],
  agg: [],
  along: [],
  with: [],
  order: [],
  limit: q.NoLimit,
)

pub const service: Service(Args, Out, Error) = Service(
  allow: [allow.Clause(who: allow." <> who <> ", at: allow.Only([article.Published]), owner: allow.NoOwner)],
  logic: logic,
)

pub fn logic(_by: Actor, _it: Root, _args: Args) -> Step(Out, Error, Start) {
  step.done(Out)
}
")
}

/// `phaseGates` only applies to rootless services whose `As<X>` matches the allow entity itself;
/// mismatched entities (`gen/allow/article` with `AsStaff`) are enforced in SQL against the allow row instead.
pub fn phase_gate_is_only_for_the_allow_entity_as_subject_test() {
  let units =
    units_with(article_fixture, [
      gate_service("article_gate_own", "AsArticle"),
      gate_service("article_gate_other", "AsStaff"),
    ])
    |> list.filter(fn(item) { item.path != "noop" })
  let assert Ok(gates) =
    file(back_files(units), "src/gen/http_runtime.mjs")
    |> string.split("\n")
    |> list.find(fn(line) { string.starts_with(line, "const phaseGates=") })
  string.contains(gates, "article_gate_own:['published']") |> should.be_true
  string.contains(gates, "article_gate_other") |> should.be_false
}

/// When writing into the app directory itself, only pre-existing `-- GENERATED` files under `db/queries` are updated;
/// new generated SQL is bundled in `sql.mjs` only, and hand-written files are untouched. Output to another directory writes all files.
pub fn into_app_writes_only_existing_generated_queries_test() {
  let files = [
    types.File(path: "db/queries/a/old.sql", text: "-- GENERATED\nSELECT 1;"),
    types.File(path: "db/queries/a/new.sql", text: "-- GENERATED\nSELECT 2;"),
    types.File(path: "db/queries/a/star.sql", text: "-- GENERATED\nSELECT 3;"),
    types.File(path: "src/gen/sql.mjs", text: "export const SQL = {};"),
  ]
  let generated = fn(path) { path == "db/queries/a/old.sql" }
  yumemi_gen.into_app(files, True, generated)
  |> list.map(fn(file) { file.path })
  |> should.equal(["db/queries/a/old.sql", "src/gen/sql.mjs"])
  yumemi_gen.into_app(files, False, generated)
  |> list.length
  |> should.equal(4)
}

/// Framework-handled attached endpoint roles and browser cookie declarations are passed from `src/server.gleam`;
/// framework JS hardcodes no endpoint, cookie, or declaration names, and role-handled endpoints need no hook.
pub fn attached_roles_and_browser_cookie_follow_the_declaration_test() {
  let units =
    units_with(article_fixture, [
      server(
        "pub const attached: List(server.Attached) = [Attached(name: \"adult\", method: Post, path: \"/api/adult\", who: Anyone), Attached(name: \"me\", method: Get, path: \"/api/me\", who: Anyone), Attached(name: \"asset\", method: Get, path: \"/asset/:key\", who: Anyone)]\n"
        <> "pub const hooks: List(server.Hook) = [Hook(name: \"attached_asset\", module: \"hooks\")]\n"
        <> "pub const attached_roles: List(server.AttachedRole) = [Declare(attached: \"adult\", kind: \"adult\"), ReadSession(attached: \"me\"), TailPath(attached: \"asset\"), NeedsDeclared(attached: \"asset\", kind: \"adult\")]\n"
        <> "pub const browser: server.BrowserCookie = BrowserCookie(cookie: \"_fx\", key_binding: \"FX_KEY\", max_age_days: 30, declarations: [Declaration(kind: \"adult\", claim: \"declared_at\", max_age_days: 30)])\n",
      ),
    ])
    |> list.filter(fn(item) { item.path != "noop" })
  let assert Ok(app) = reader.read(units)
  server_reader.notes(app) |> should.equal([])
  let text = file(back_files(units), "src/gen/http_runtime.mjs")
  string.contains(
    text,
    "const roles={adult:['declare:adult'],me:['read_session'],asset:['tail_path','needs_declared:adult']};",
  )
  |> should.be_true
  string.contains(
    text,
    "const browserCookie={cookie:'_fx',binding:'FX_KEY',maxAgeDays:30,declarations:[{kind:'adult',claim:'declared_at',maxAgeDays:30}]};",
  )
  |> should.be_true
  string.contains(text, "const ports={asset:h_attachedAsset};")
  |> should.be_true
  string.contains(text, "roles,browserCookie,") |> should.be_true
}

/// Role references to missing attached endpoints and `Declare` without a `browser` declaration stop with exit 4;
/// when omitted, `browserCookie` is `null`.
pub fn attached_roles_without_their_attached_are_exit_four_test() {
  let units =
    units_with(article_fixture, [
      server(
        "pub const attached: List(server.Attached) = [Attached(name: \"adult\", method: Post, path: \"/api/adult\", who: Anyone)]\n"
        <> "pub const attached_roles: List(server.AttachedRole) = [Declare(attached: \"adult\", kind: \"adult\"), ReadSession(attached: \"ghost\")]\n",
      ),
    ])
  let assert Ok(app) = reader.read(units)
  let notes = list.append(server_reader.notes(app), cms.notes(app, units))
  list.length(notes) |> should.equal(2)
  notes
  |> list.all(fn(note) { note.class == stop.Conflict })
  |> should.be_true
  [
    "attached_roles: no such attached: ghost",
    "attached_roles adult: the browser declaration \"adult\" has no `browser` declaration in src/server.gleam",
  ]
  |> list.each(fn(text) {
    list.any(notes, fn(note) { string.contains(note.text, text) })
    |> should.be_true
  })
  let text =
    file(
      back_files(list.filter(units, fn(item) { item.path != "noop" })),
      "src/gen/http_runtime.mjs",
    )
  string.contains(text, "const browserCookie=null;") |> should.be_true
}

// ── Queue consumer party ────────────────────────────────────────────────────

fn queue_units(server_text: String) -> List(source.Unit) {
  let assert Ok(units) = source.load(article_fixture)
  let assert Ok(publish) =
    list.find(units, fn(item) { item.path == "service/article_publish" })
  units_with(article_fixture, [
    unit(
      "service/article_publish",
      publish.text <> "\n// step.call_write(queue.article_retract(args))\n",
    ),
    unit("server", server_text),
  ])
}

fn queue_runtime(units: List(source.Unit)) -> String {
  let assert Ok(app) = reader.read(units)
  back.emit(
    app,
    units,
    hash.of(units),
    [#("article_publish/root", "SELECT 1")],
    [],
  ).files
  |> list.map(fn(file) { #(file.path, file.text) })
  |> file("src/gen/queue_runtime.mjs")
}

/// The party used to read a borrowed root comes from `QueueParty` in `roots`; the outbox runtime hardcodes no subject name.
pub fn queue_consumer_party_follows_the_declaration_test() {
  let declared =
    queue_units(
      "import yumemi/server.{QueueParty}\n\n"
      <> "pub const roots: List(server.RootShape) = [\n"
      <> "  QueueParty(service: \"article_retract\", party: \"queue\"),\n"
      <> "]\n",
    )
    |> queue_runtime
  string.contains(
    declared,
    " article_retract:{base:'article_publish',module:articleRetract,root:rootArticleRetract,actor:()=>allowArticle.SystemActor$SystemActor(),field:'article',party:'queue'},\n",
  )
  |> should.be_true
  string.contains(declared, "staffRoot") |> should.be_false
  let bare =
    queue_units("pub const roots = []\n")
    |> queue_runtime
  string.contains(bare, "field:'article'},\n") |> should.be_true
  string.contains(bare, "party:") |> should.be_false
}

// ── Output placement when target contains the app directory ─────────────────

/// Maps backend and face output paths relative to the chosen placement (`<root>/api <root>`, `<root>/api <root>/api`, or separate output dir).
pub fn place_puts_back_and_faces_where_they_live_test() {
  let root =
    yumemi_gen.Placement(app: "api", faces: [
      #("www", "www"),
      #("console", "console"),
    ])
  yumemi_gen.place(root, "src/gen/runtime.mjs")
  |> should.equal("api/src/gen/runtime.mjs")
  yumemi_gen.place(root, "db/queries/allow/ledger.sql")
  |> should.equal("api/db/queries/allow/ledger.sql")
  yumemi_gen.place(root, "www/src/gen/gate.mjs")
  |> should.equal("www/src/gen/gate.mjs")
  yumemi_gen.place(root, "_diagnostics.txt") |> should.equal("_diagnostics.txt")
  let app = yumemi_gen.Placement(app: "", faces: [#("console", "../console")])
  yumemi_gen.place(app, "src/gen/runtime.mjs")
  |> should.equal("src/gen/runtime.mjs")
  yumemi_gen.place(app, "console/priv/static/_yumemi/client.mjs")
  |> should.equal("../console/priv/static/_yumemi/client.mjs")
  let apart = yumemi_gen.Placement(app: "", faces: [])
  yumemi_gen.place(apart, "console/src/gen/gate.mjs")
  |> should.equal("console/src/gen/gate.mjs")
}

// ── `subject_free` ──────────────────────────────────────────────────────────

/// Services exempted from the entry subject-set check are emitted to `subjectFree`; unknown service names stop with exit 4.
pub fn subject_free_follows_the_declaration_test() {
  let units =
    units_with(article_fixture, [
      server("pub const subject_free = [\"article_read\", \"ghost\"]\n"),
    ])
    |> list.filter(fn(item) { item.path != "noop" })
  let assert Ok(app) = reader.read(units)
  app.server.subject_free |> should.equal(["article_read", "ghost"])
  server_reader.notes(app)
  |> list.map(fn(note) { note.text })
  |> should.equal(["server.gleam: subject_free: no such Service: ghost"])
  let text = file(back_files(units), "src/gen/http_runtime.mjs")
  string.contains(text, "const subjectFree=['article_read','ghost'];")
  |> should.be_true
  string.contains(text, "browserCookie,pageviews,subjectFree,apiKeyPattern")
  |> should.be_true
  let bare =
    file(
      back_files(without(article_fixture, "noop")),
      "src/gen/http_runtime.mjs",
    )
  string.contains(bare, "const subjectFree=[];") |> should.be_true
}
