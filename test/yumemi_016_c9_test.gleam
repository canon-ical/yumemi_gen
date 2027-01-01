//// Cross-app read entrypoints (`systems`, `SystemCall`), signed HTTP for `AppSystem` on Lambda,
//// and marking consumer domain errors as done. Tests codegen and article 69 here; signing, both shells,
//// caller, Queue, sweep, and cron paths run in `yumemi_016_c9_check.mjs` (child node).
////

import gleam/list
import gleam/string
import gleeunit/should
import simplifile
import yumemi_gen
import yumemi_gen/internal/stop

const fixture = "gen/fixtures/lambda_target"

@external(javascript, "./yumemi_s1_test_ffi.mjs", "copy_app")
fn copy_app(from: String) -> String

@external(javascript, "./yumemi_s1_test_ffi.mjs", "remove_app")
fn remove_app(dir: String) -> Nil

@external(javascript, "./yumemi_s1_test_ffi.mjs", "edit")
fn edit(dir: String, path: String, from: String, to: String) -> Bool

@external(javascript, "./yumemi_016_c9_test_ffi.mjs", "c9_check")
fn c9_check() -> String

/// Read Service restricted to system-entrypoint callers only (`allow` contains only `System`).
const digest_service =
  "import yumemi/effect.{type Effect, Read}
import yumemi/step.{type Start, type Step}
import gen/allow/article as allow
import gen/root/article_digest.{type Actor, type Root, type Service, Service}
import gen/types/slug.{type Slug}
import gen/types/title.{type Title}

pub const effect: Effect = Read

pub type Args {
  Args(slug: Slug)
}

pub type Out {
  Out(title: Title, version: Int)
}

pub type Error

pub const service: Service(Args, Out, Error) = Service(
  allow: [allow.Clause(who: allow.System, at: allow.AnyPhase, owner: allow.NoOwner)],
  logic: logic,
)

pub fn logic(_by: Actor, it: Root, _args: Args) -> Step(Out, Error, Start) {
  step.done(Out(title: it.article.title, version: it.article.version))
}
"

/// Copies `lambda_target`, applies `edits`, adds `article_digest` and `server.gleam` snippet, and runs codegen.
fn generated(
  extra: String,
  edits: List(#(String, String, String)),
) -> #(List(#(String, String)), List(String)) {
  let dir = copy_app(fixture)
  let assert Ok(_) =
    simplifile.write(dir <> "/src/service/article_digest.gleam", digest_service)
  let assert Ok(_) =
    simplifile.create_directory_all(dir <> "/db/queries/article_digest")
  let assert Ok(sql) =
    simplifile.read(dir <> "/db/queries/article_title/root.sql")
  let assert Ok(_) =
    simplifile.write(dir <> "/db/queries/article_digest/root.sql", sql)
  let assert Ok(_) = simplifile.append(dir <> "/src/server.gleam", extra)
  list.each(edits, fn(item) {
    let #(path, old, new) = item
    edit(dir, path, old, new) |> should.be_true
  })
  let assert Ok(#(files, notes)) = yumemi_gen.generate(dir)
  remove_app(dir)
  #(
    list.map(files, fn(file) { #(file.path, file.text) }),
    list.map(notes, stop.line),
  )
}

fn text_of(files: List(#(String, String)), path: String) -> String {
  let assert Ok(#(_, text)) = list.find(files, fn(file) { file.0 == path })
  text
}

fn systems(rows: String) -> String {
  "\npub const systems: List(server.System) = [\n" <> rows <> "]\n"
}

fn system(name: String, methods: String) -> String {
  "  server.System(name: \"" <> name <> "\", methods: [" <> methods <> "]),\n"
}

fn method(name: String, service: String, fields: String) -> String {
  "server.SystemMethod(name: \""
  <> name
  <> "\", service: \""
  <> service
  <> "\", fields: ["
  <> fields
  <> "]),"
}

fn calls(system: String, method: String) -> String {
  "\npub const connectors: List(server.Connector) = [\n  server.Connector(name: \"crm\", ports: [server.SystemCall(name: \"remote\", system: \""
  <> system
  <> "\", method: \""
  <> method
  <> "\")]),\n]\n"
}

const good =
  "  server.System(name: \"crm_read\", methods: [server.SystemMethod(name: \"digest\", service: \"article_digest\", fields: [\"title\"])]),\n"

const c69 = "[exit 4 contradiction] server.gleam: "

fn clause(notes: List(String)) -> List(String) {
  list.filter(notes, fn(line) { string.contains(line, "(article 69)") })
}

/// Verifies all 80 checks pass (signing, both shells, caller, Queue, sweep, cron paths, and target host signing).
pub fn system_and_consumer_paths_test() {
  let out = c9_check()
  string.split(out, "\n")
  |> list.filter(fn(line) { !string.starts_with(line, "ok ") })
  |> should.equal([])
  string.split(out, "\n") |> list.length |> should.equal(80)
}

/// Workers shell emits per-entrypoint `WorkerEntrypoint` and HTTP endpoints; Lambda shell emits system and `AppSystem` HTTP;
/// connector uses `system:<entry>/<method>`; `targets.json` lists per-entry keys, `<SYSTEM>_URL`, and caller keys.
pub fn declared_app_writes_both_mouths_test() {
  let #(files, notes) =
    generated(systems(good) <> calls("news_read", "digest"), [])
  clause(notes) |> should.equal([])
  list.any(notes, fn(line) { string.contains(line, "C9") }) |> should.be_false
  let shell = text_of(files, "src/gen/shell.mjs")
  string.contains(
    shell,
    "import { handlers, appSystem, durableObject, workersTarget, systemEntrypoint } from '../../yumemi/yumemi/server/worker.mjs';\n",
  )
  |> should.be_true
  string.contains(
    shell,
    "const systemTable={crm_read:{digest:{service:'article_digest',fields:['title']}}};\n",
  )
  |> should.be_true
  string.contains(
    shell,
    "export const CrmRead=systemEntrypoint(systems,'crm_read',['digest']);\n",
  )
  |> should.be_true
  string.contains(
    shell,
    "export const AppSystem=appSystem({database,observe,issueSession,revokeParty,resolveSession,run});\n",
  )
  |> should.be_true
  // Workers shell also serves system and `AppSystem` HTTP endpoints; `systems` is constructed before `handlers`.
  let http =
    "const system=systemHttp({prefixes:['/api','/api/admin'],systems:httpSystems({app:appMethods({database,observe,issueSession,revokeParty,resolveSession,run}),methods:systems,names:['crm_read']}),database,observe,run});\n"
  string.contains(
    shell,
    "const systems=systemMethods({table:systemTable,registry:systemRegistry,invoke:systemInvoke,step:systemStep,c:systemCodec,decode:systemDecode,apiEncode:systemEncode,failureStatus:systemFailureStatus,database,observe});\n"
      <> http
      <> "const worker=handlers({dispatch,database,observe,sweep,consume,health:health({build,target:'workers',prefixes:['/api','/api/admin']}),system});\n",
  )
  |> should.be_true
  let lambda = text_of(files, "src/gen/shell.lambda.mjs")
  string.contains(lambda, http) |> should.be_true
  list.all(
    [
      "'YUMEMI_APP_SYSTEM_KEY'", "'YUMEMI_APP_SYSTEM_KEY_PREVIOUS'",
      "'CRM_READ_SYSTEM_KEY'", "'CRM_READ_SYSTEM_KEY_PREVIOUS'",
      "'NEWS_READ_SYSTEM_KEY'",
    ],
    fn(name) { string.contains(lambda, name) },
  )
  |> should.be_true
  string.contains(lambda, "'YUMEMI_SYSTEM_KEY'") |> should.be_false
  string.contains(
    lambda,
    "const app=lambdaApp({dispatch,database,observe,sweep,consume,system,",
  )
  |> should.be_true
  text_of(files, "src/gen/connector/crm.gleam")
  |> string.contains("call(ctx, \"system:news_read/digest\", input)")
  |> should.be_true
  string.contains(
    text_of(files, "src/gen/runtime.mjs"),
    "import { systemCall } from '../../yumemi/yumemi/server/system.mjs';\n",
  )
  |> should.be_true
  let json = text_of(files, "src/gen/targets.json")
  string.contains(
    json,
    "\"name\": \"NEWS_READ_URL\",\n      \"kind\": \"vars\",\n      \"by\": \"app\"",
  )
  |> should.be_true
  // Keys are named per entrypoint with one comment line; there is no single shared `YUMEMI_SYSTEM_KEY`.
  list.all(
    [
      #("CRM_READ_SYSTEM_KEY", "app"),
      #("CRM_READ_SYSTEM_KEY_PREVIOUS", "app"),
      #("NEWS_READ_SYSTEM_KEY", "app"),
      #("YUMEMI_APP_SYSTEM_KEY", "framework"),
      #("YUMEMI_APP_SYSTEM_KEY_PREVIOUS", "framework"),
    ],
    fn(row) {
      string.contains(
        json,
        "\"name\": \""
          <> row.0
          <> "\",\n      \"kind\": \"secret\",\n      \"by\": \""
          <> row.1
          <> "\",",
      )
    },
  )
  |> should.be_true
  string.contains(
    json,
    "\"note\": \"a different value per entry; the caller and the callee share only that entry's value\"",
  )
  |> should.be_true
  // Each app uses its own distinct `AppSystem` key.
  string.contains(
    json,
    "\"note\": \"a different value per app (the IdP keeps a key for each calling app)\"",
  )
  |> should.be_true
  string.contains(json, "\"YUMEMI_SYSTEM_KEY") |> should.be_false
}

/// Apps declaring `Lambda` with no entrypoints (`lambda_target`) expose only the `AppSystem` HTTP endpoint in both shells
/// (no `WorkerEntrypoint` entrypoints).
pub fn lambda_app_without_systems_answers_app_system_test() {
  let dir = copy_app(fixture)
  let assert Ok(#(made, _)) = yumemi_gen.generate(dir)
  remove_app(dir)
  let files = list.map(made, fn(file) { #(file.path, file.text) })
  let lambda = text_of(files, "src/gen/shell.lambda.mjs")
  string.contains(lambda, "methods:null,names:[]}),database,observe,run});\n")
  |> should.be_true
  string.contains(lambda, "systemMethods(") |> should.be_false
  let shell = text_of(files, "src/gen/shell.mjs")
  string.contains(
    shell,
    "systems:httpSystems({app:appMethods({database,observe,issueSession,revokeParty,resolveSession,run}),methods:null,names:[]}),database,observe,run});\n",
  )
  |> should.be_true
  string.contains(shell, "systemEntrypoint") |> should.be_false
  string.contains(shell, "systemMethods") |> should.be_false
  string.contains(text_of(files, "src/gen/runtime.mjs"), "systemCall")
  |> should.be_false
}

/// Article 69: validates entrypoint names, methods, Services, return fields, and `SystemCall` shapes.
pub fn clause_69_stops_test() {
  let #(_, notes) =
    generated(
      systems(
        system("app", method("digest", "article_digest", "\"title\""))
        <> system("Crm", method("digest", "article_digest", "\"title\""))
        <> system("crm_read", method("digest", "article_digest", "\"title\""))
        <> system("crm_read", method("digest", "article_digest", "\"title\""))
        <> system("app_system", method("digest", "article_digest", "\"title\""))
        <> system("empty", "")
        <> system(
          "bad",
          method("twice", "article_digest", "\"title\"")
            <> method("twice", "article_digest", "\"title\"")
            <> method("ghost", "article_nothing", "\"title\"")
            <> method("writes", "article_create", "\"title\"")
            <> method("shared", "article_title", "\"title\"")
            <> method("field", "article_digest", "\"body\"")
            <> method("nofield", "article_digest", "")
            <> method("Upper", "article_digest", "\"title\", \"title\""),
        ),
      )
        <> calls("news_read", "Digest"),
      [],
    )
  let lines = clause(notes)
  let has = fn(text) {
    list.any(lines, fn(line) { line == c69 <> text }) |> should.be_true
  }
  has(
    "systems app: the name app is the HTTP name of AppSystem (<prefix>/_yumemi/system/app/…) (article 69) — rename it",
  )
  has("systems Crm: the name is not [a-z][a-z0-9_]* (article 69)")
  has("systems entry crm_read appears more than once (article 69)")
  has(
    "systems app_system: the class name AppSystem overlaps another export of the shell (article 69) — rename it",
  )
  has("systems empty has no methods (article 69)")
  has("systems bad: method twice appears more than once (article 69)")
  has(
    "systems bad method ghost: Service article_nothing does not exist (article 69)",
  )
  has(
    "systems bad method writes: Service article_create is not a read Service (article 69)",
  )
  has(
    "systems bad method shared: the allow of Service article_title is not only System clauses (the subject is the entry itself) (article 69) — move a read the entry exposes into a Service allowed to System only",
  )
  has(
    "systems bad method field: returned field body is not in the Out of Service article_digest (article 69)",
  )
  has("systems bad method nofield returns no fields (article 69)")
  has("systems bad method Upper: the name is not [a-z][a-z0-9_]* (article 69)")
  has(
    "systems bad method Upper: returned field title appears more than once (article 69)",
  )
  has(
    "connectors crm SystemCall(news_read, Digest): system or method is not [a-z][a-z0-9_]* (article 69)",
  )
  // `article_create` is a write Service, not restricted to System, and lacks `title` in Out (3 errors; 16 total).
  list.length(lines) |> should.equal(16)
}

fn ports(rows: List(#(String, String))) -> String {
  "\npub const connectors: List(server.Connector) = [\n  server.Connector(name: \"crm\", ports: ["
  <> string.join(
    list.index_map(rows, fn(row, i) {
      "server.SystemCall(name: \"remote_"
      <> string.inspect(i)
      <> "\", system: \""
      <> row.0
      <> "\", method: \""
      <> row.1
      <> "\")"
    }),
    ", ",
  )
  <> "]),\n]\n"
}

/// Article 69: validates `SystemCall` `app`, entrypoint class-name collisions, reserved `WorkerEntrypoint` method names,
/// and derived env/binding name collisions with framework names or between entrypoints and `SystemCall` (which would share keys).
pub fn clause_69_keys_and_names_test() {
  let #(_, notes) =
    generated(
      systems(
        good
        <> system("crm__read", method("digest", "article_digest", "\"title\""))
        <> system(
          "reserved",
          method("fetch", "article_digest", "\"title\"")
            <> method("then", "article_digest", "\"title\""),
        ),
      )
        <> ports([
        #("app", "session"),
        #("database", "digest"),
        #("outbox", "send"),
        #("yumemi_app", "session"),
        #("crm_read", "digest"),
        #("news", "digest"),
        #("news_url", "digest"),
      ]),
      [],
    )
  let lines = clause(notes)
  let has = fn(text) {
    list.any(lines, fn(line) { line == c69 <> text }) |> should.be_true
  }
  has(
    "systems crm_read: the class name CrmRead overlaps another export of the shell (article 69) — rename it",
  )
  has(
    "systems crm__read: the class name CrmRead overlaps another export of the shell (article 69) — rename it",
  )
  has(
    "systems reserved: method name fetch is a reserved name of WorkerEntrypoint (article 69) — rename it",
  )
  has(
    "systems reserved: method name then is a reserved name of WorkerEntrypoint (article 69) — rename it",
  )
  has(
    "connectors crm SystemCall(app, session): system app is AppSystem (the session issuing endpoint of another app) (article 69) — only read entries can be called",
  )
  has(
    "SystemCall database: the name makes DATABASE_URL, which overlaps a framework env or binding name (article 69) — rename it",
  )
  has(
    "SystemCall outbox: the name makes OUTBOX, which overlaps a framework env or binding name (article 69) — rename it",
  )
  has(
    "SystemCall yumemi_app: the name makes YUMEMI_APP, which overlaps a framework env or binding name (article 69) — rename it",
  )
  has(
    "SystemCall yumemi_app: the name makes YUMEMI_APP_SYSTEM_KEY, which overlaps a framework env or binding name (article 69) — rename it",
  )
  has(
    "env or binding name CRM_READ_SYSTEM_KEY is made by both systems crm_read and SystemCall crm_read (article 69) — rename one of them",
  )
  has(
    "env or binding name NEWS_URL is made by both SystemCall news and SystemCall news_url (article 69) — rename one of them",
  )
  // `yumemi_app` adds 3 errors: `YUMEMI_APP`, `YUMEMI_APP_URL`, `YUMEMI_APP_SYSTEM_KEY` (12 total).
  list.length(lines) |> should.equal(12)
}

/// Article 69: also checks `SystemCall` method names against reserved `WorkerEntrypoint` names and checks derived
/// env/binding names against other declarations (e.g. blob store R2 bindings).
pub fn clause_69_declared_names_test() {
  let #(_, notes) =
    generated(
      ports([#("files", "get"), #("news", "fetch")])
        <> "\npub const blobs: server.Blobs = server.Blobs(store: \"FILES\", record_party: False, orphan_hours: 1, reclaim: False, access: [])\n",
      [],
    )
  let lines = clause(notes)
  let has = fn(text) {
    list.any(lines, fn(line) { line == c69 <> text }) |> should.be_true
  }
  has(
    "SystemCall files: the name makes FILES, which overlaps the env or binding name of blobs store (article 69) — rename one of them",
  )
  has(
    "connectors crm SystemCall(news, fetch): method fetch is a reserved name of WorkerEntrypoint (the callee cannot declare it) (article 69) — rename it",
  )
  list.length(lines) |> should.equal(2)
}
