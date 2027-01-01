// Tests exposing HTTP entries over MCP. Invoked by `yumemi_mcp_test_ffi.mjs` as `node test/yumemi_mcp_check.mjs`,
// printing one ok / NG line per check. Working copies live in `build/mcp-fx` (gitignored).
//
// 1. Generation: copies the article fixture, switches only `admin` to `HttpApi(..., credential: SessionMcp, pages: AllPages)`,
//    and runs `yumemi_gen`. Verifies exit 4 without `framework/grant_resolve` or `grant_subjects`, exit 0 with both,
//    and that the HTTP route table matches `Session`.
// 2. Parity: drives all admin Services x subject kinds x Args over both HTTP and MCP using the generated registry, args, and
//    mcp_tools; checks normalized `{class, code, body}` matches a fixed expectation table (only "nobody" differs: 403 vs 401).
// 3. Tool sets: `tools/list` matches the generated admin routes and `mcp-tools.json`, excluding System Services.
// 4. Mutations: confirms skipping authorization or using separate route discovery fails parity/set checks.
// 5. Wire & grants: Bearer auth (missing, malformed, expired, revoked, floor, wrong entry -> 401 + resource_metadata),
//    cookies ignored, GET 405, metadata, initialize/ping/notifications, framework tools, `_idempotency_key`, audit columns,
//    and grant issue / refresh / reuse detection / revoke.
import fs from "node:fs";
import path from "node:path";
import { spawnSync } from "node:child_process";
import { pathToFileURL } from "node:url";
import { localizeYumemi, migrateApp } from "./yumemi_fixture_deps.mjs";

const root = path.resolve(path.dirname(new URL(import.meta.url).pathname), "..");
const work = path.join(root, "build", "mcp-fx");
const built = path.join(root, "build/dev/javascript/yumemi");
const out = [];
// Capture and discard runtime logs (`mcp.read`, `request.unavailable`, etc.) so only check results print to stdout.
const logged = [];
console.log = (...args) => logged.push(args.map(String).join(" "));
console.error = (...args) => logged.push(args.map(String).join(" "));
const check = (name, ok, detail = "") => out.push(`${ok ? "ok" : "NG"} ${name}${ok || detail === "" ? "" : ` ── ${typeof detail === "string" ? detail : JSON.stringify(detail)}`}`);

// ── 1. Generation ───────────────────────────────────────────────────────────
fs.rmSync(work, { recursive: true, force: true });
fs.mkdirSync(work, { recursive: true });
const runner = path.join(work, "gen-run.mjs");
fs.writeFileSync(runner, `import { main } from ${JSON.stringify(pathToFileURL(path.join(root, "build/dev/javascript/yumemi_gen/yumemi_gen.mjs")).href)};\nmain();\n`);
function copyFixture(name) {
  const app = path.join(work, name);
  fs.cpSync(path.join(root, "gen/fixtures/article"), app, { recursive: true });
  for (const face of ["public", "admin"]) {
    fs.rmSync(path.join(app, face, "build"), { recursive: true, force: true });
    fs.rmSync(path.join(app, face, "node_modules"), { recursive: true, force: true });
    fs.mkdirSync(path.join(app, face, "node_modules/.bin"), { recursive: true });
    fs.symlinkSync(path.join(root, "node_modules/.bin/esbuild"), path.join(app, face, "node_modules/.bin/esbuild"));
    fs.symlinkSync(path.join(root, "node_modules/esbuild"), path.join(app, face, "node_modules/esbuild"));
    const toml = path.join(app, face, "gleam.toml");
    fs.writeFileSync(toml, localizeYumemi(fs.readFileSync(toml, "utf8"), root));
  }
  return app;
}
function generate(app, tag) {
  migrateApp(app);
  const result = spawnSync(process.execPath, [runner, app, app], { cwd: root, encoding: "utf8", timeout: 300000 });
  fs.writeFileSync(path.join(work, `gen-${tag}.txt`), `${result.stdout ?? ""}${result.stderr ?? ""}`);
  return result;
}
const entrySource = fs.readFileSync(path.join(root, "test/fixtures_legacy/article/src/entry.gleam.txt"), "utf8");
// Rewrite only the admin entry declaration (leave public untouched).
const mcpEntrySource = entrySource
  .replace("Authenticated, Http, ReadOnly,", "AllPages, Authenticated, Http, HttpApi, ReadOnly, SessionMcp,")
  .replace('  Http(\n    name: "admin",', '  HttpApi(\n    name: "admin",')
  .replace('    subject: Subjects([Staff]),\n    services: All,\n  ),', '    subject: Subjects([Staff]),\n    services: All,\n    credential: SessionMcp,\n    pages: AllPages,\n  ),');
const publicBlock = (text) => text.slice(text.indexOf('name: "public"'), text.indexOf("),", text.indexOf('name: "public"')));
check("fixture copy: only the admin declaration changes (the public declaration is byte-identical)", mcpEntrySource !== entrySource && publicBlock(mcpEntrySource) === publicBlock(entrySource) && mcpEntrySource.includes("credential: SessionMcp"));

const resolveSql = `-- ★ 検査 6 の 1 文(test の写し)
SELECT g.id AS grant_id,g.entry,g.client,g.credential_version,COALESCE(f.version,0) AS credential_floor,
 g.access_expires_at,g.expires_at,g.revoked_at,g.party,g.subject_kind,g.subject_id,NULL::text AS handle,NULL::text AS phase,
 false AS suspended,'[]'::jsonb AS consents,'[]'::jsonb AS subjects,
 (SELECT st.party FROM app.staff st WHERE g.subject_kind='staff' AND st.id::text=g.subject_id) AS subject_party,
 (SELECT to_jsonb(st) FROM app.staff st WHERE g.subject_kind='staff' AND st.id::text=g.subject_id) AS staff
FROM framework."grant" g LEFT JOIN framework.credential_floor f ON f.party=g.party
WHERE g.access_hash=$1 AND g.revoked_at IS NULL AND g.access_expires_at>$2::timestamptz AND g.expires_at>$2::timestamptz
 AND g.credential_version>=COALESCE(f.version,0);
`;
const subjectsSql = `-- ★ 同意の画面と grant_issue の照合の 1 文(test の写し)
SELECT st.party,'staff' AS kind,st.id::text AS id,st.name FROM app.staff st WHERE st.party=$1;
`;
const plainApp = copyFixture("plain");
const plainRun = generate(plainApp, "plain");
const noResolveApp = copyFixture("no-resolve");
fs.writeFileSync(path.join(noResolveApp, "src/entry.gleam"), mcpEntrySource);
const noResolveRun = generate(noResolveApp, "no-resolve");
check("generator: a SessionMcp entry without the ★ framework/grant_resolve stops with exit 4", noResolveRun.status === 4 && /grant_resolve/.test(noResolveRun.stdout + noResolveRun.stderr), noResolveRun.status);
const noSubjectsApp = copyFixture("no-subjects");
fs.writeFileSync(path.join(noSubjectsApp, "src/entry.gleam"), mcpEntrySource);
fs.mkdirSync(path.join(noSubjectsApp, "db/queries/framework"), { recursive: true });
fs.writeFileSync(path.join(noSubjectsApp, "db/queries/framework/grant_resolve.sql"), resolveSql);
const noSubjectsRun = generate(noSubjectsApp, "no-subjects");
check("generator: a SessionMcp entry without the ★ framework/grant_subjects stops with exit 4 (grant_resolve alone is not enough)",
  noSubjectsRun.status === 4 && /grant_subjects/.test(noSubjectsRun.stdout + noSubjectsRun.stderr) && !/no db\/queries\/framework\/grant_resolve\.sql/.test(noSubjectsRun.stdout + noSubjectsRun.stderr), noSubjectsRun.status);
const app = copyFixture("mcp");
fs.writeFileSync(path.join(app, "src/entry.gleam"), mcpEntrySource);
fs.mkdirSync(path.join(app, "db/queries/framework"), { recursive: true });
fs.writeFileSync(path.join(app, "db/queries/framework/grant_resolve.sql"), resolveSql);
fs.writeFileSync(path.join(app, "db/queries/framework/grant_subjects.sql"), subjectsSql);
const mcpRun = generate(app, "mcp");
check("generator: the fixture with admin = SessionMcp generates with exit 0", mcpRun.status === 0 && plainRun.status === 0, `${mcpRun.status} ${plainRun.status} ${(mcpRun.stdout + mcpRun.stderr).slice(-300)}`);
const read = (dir, file) => fs.readFileSync(path.join(dir, file), "utf8");
// File body excluding the first line (input hash header).
const bodyOf = (dir, file) => read(dir, file).split("\n").slice(1).join("\n");
const exists = (dir, file) => fs.existsSync(path.join(dir, file));
check("generator: the HTTP route table (gen/entry/http.gleam) of SessionMcp is the same text as of Session (but the input hash)", bodyOf(app, "src/gen/entry/http.gleam") === bodyOf(plainApp, "src/gen/entry/http.gleam"));
check("generator: registry.mjs and the admin face's gate are unchanged by SessionMcp (but the input hash)", bodyOf(app, "src/gen/registry.mjs") === bodyOf(plainApp, "src/gen/registry.mjs") && bodyOf(app, "admin/src/gen/gate.mjs") === bodyOf(plainApp, "admin/src/gen/gate.mjs"));
check("generator: an app without a SessionMcp entry gets no MCP files, no grant SQL, no mcpTools", !exists(plainApp, "src/gen/mcp-tools.json") && !exists(plainApp, "src/gen/mcp_tools.mjs") && !exists(plainApp, "db/framework/grant.sql")
  && !read(plainApp, "src/gen/sql.mjs").includes("grant_issue") && !read(plainApp, "src/gen/http_runtime.mjs").includes("mcpTools") && !read(plainApp, "src/gen/shell.mjs").includes("grant"));
check("generator: every app gets framework/audit_entry and its DDL", read(plainApp, "src/gen/sql.mjs").includes('"framework/audit_entry"') && read(plainApp, "db/framework/audit_entry.sql").includes("ADD COLUMN IF NOT EXISTS medium text"));
const sqlText = read(app, "src/gen/sql.mjs");
check("generator: SessionMcp adds grant.sql and the grant_issue / _refresh / _refresh_reuse / _revoke defaults; the ★ grant_resolve and grant_subjects are kept", exists(app, "db/framework/grant.sql")
  && ["framework/grant_issue", "framework/grant_refresh", "framework/grant_refresh_reuse", "framework/grant_revoke", "framework/grant_resolve", "framework/grant_subjects"].every((key) => sqlText.includes(`"${key}"`))
  && read(app, "db/framework/grant.sql").includes('CREATE TABLE IF NOT EXISTS framework."grant"') && read(app, "db/framework/grant.sql").includes("CREATE TABLE IF NOT EXISTS framework.grant_refresh_used"));
check("generator: http_runtime passes mcpTools, runtime exports the grant functions, AppSystem gets them with mcpEntries",
  read(app, "src/gen/http_runtime.mjs").includes("import { tools as mcpTools } from './mcp_tools.mjs';") && /subjectFree,apiKeyPattern:keyPattern,mcpTools\}\)/.test(read(app, "src/gen/http_runtime.mjs"))
  && read(app, "src/gen/runtime.mjs").includes("grantHmac,resolveGrant,grantSubjects,issueGrant,refreshGrant,revokeGrant,")
  && read(app, "src/gen/shell.mjs").includes("appSystem({database,observe,issueSession,revokeParty,resolveSession,run,grantSubjects,issueGrant,refreshGrant,revokeGrant,mcpEntries})"));

// Read generated tables.
const toolsJson = JSON.parse(read(app, "src/gen/mcp-tools.json"));
const mcpTools = await import(pathToFileURL(path.join(app, "src/gen/mcp_tools.mjs")).href);
const argsTable = Function(`return ${/const args=(\{[\s\S]*?\n\});/.exec(read(app, "src/gen/http_runtime.mjs"))[1]}`)();
const acceptedTable = Function(`return ${/const accepted=(\{[^\n]*\});/.exec(read(app, "src/gen/http_runtime.mjs"))[1]}`)();
const routeRows = [...read(app, "src/gen/entry/http.gleam").matchAll(/Route\(\s*face: "([a-z]+)",\s*method: "([A-Z]+)",\s*path: "([^"]+)",\s*service: "([a-z_]+)"/g)].map((m) => ({ face: m[1], method: m[2], path: m[3], service: m[4] }));
const adminServices = [...new Set(routeRows.filter((r) => r.face === "admin").map((r) => r.service))].sort();
const registryRows = [...read(app, "src/gen/registry.mjs").matchAll(/\{ name: '([a-z_]+)', module: ([a-z_]+), root: [a-z_]+, method: '([A-Z]+)', path: '([^']+)', fields: \[[^\]]*\], folded: [a-z]+(?:, entry: '([a-z]+)')?(?:, entries: \[([^\]]*)\])?(?:, target: '([a-z_]+)')? \}/g)]
  .map((m) => ({ name: m[1], module: m[2], method: m[3], path: m[4], entry: m[5], entries: m[6] ? m[6].split(",").map((x) => x.trim().replace(/'/g, "")) : undefined, target: m[7] }));
check("generated: mcp-tools.json has the admin entry only, with the admin route's Services", JSON.stringify(Object.keys(toolsJson)) === '["admin"]' && JSON.stringify(toolsJson.admin.map((t) => t.name).sort()) === JSON.stringify(adminServices) && adminServices.length === 6, { json: toolsJson.admin?.map((t) => t.name), adminServices });
const def = (name) => mcpTools.tools[name];
check("generated: annotations follow the HTTP method (GET read-only, POST create not destructive, other POST destructive)",
  def("article_list").annotations.readOnlyHint === true && def("article_list").annotations.destructiveHint === false
  && def("article_create").annotations.readOnlyHint === false && def("article_create").annotations.destructiveHint === false && def("article_create").annotations.idempotentHint === false
  && def("article_publish").annotations.destructiveHint === true && def("article_retract").annotations.destructiveHint === true
  && Object.values(mcpTools.tools).every((t) => t.annotations.openWorldHint === false), Object.fromEntries(Object.entries(mcpTools.tools).map(([k, v]) => [k, v.annotations])));
check("generated: description is the first //// paragraph", def("article_create").description === "Service create ── 記事を新規に作る。作られた記事は Lifecycle の先頭(Draft)から始まる。 個体を指さない集合レベルの Service なので、Root に root 個体は入らない。", def("article_create").description);
check("generated: inputSchema is the Args (required, arrays, the optional cursor) and writes alone get _idempotency_key",
  JSON.stringify(def("article_create").inputSchema.required) === '["slug","title","body","category","tags"]' && def("article_create").inputSchema.properties.tags.type === "array"
  && def("article_create").inputSchema.properties._idempotency_key?.type === "string" && def("article_list").inputSchema.properties._idempotency_key === undefined
  && JSON.stringify(def("article_list").inputSchema.required) === '["limit"]' && def("article_list").inputSchema.properties.limit.type === "integer", def("article_create").inputSchema);
check("generated: outputSchema is the local Out record (object with its fields), absent when Out is not a local record",
  def("article_create").outputSchema?.type === "object" && JSON.stringify(Object.keys(def("article_create").outputSchema.properties)) === '["slug","phase"]' && def("article_publish").outputSchema === undefined, def("article_create").outputSchema);
check("generated: mcpEntries is admin -> [staff]", JSON.stringify(mcpTools.entries) === '{"admin":["staff"]}', mcpTools.entries);

// ── 2. Parity ───────────────────────────────────────────────────────────────
const { Result$isOk, Result$Ok$0, Result$Error$0, List$isEmpty, List$isNonEmpty } = await import(pathToFileURL(path.join(built, "gleam.mjs")).href);
const { Option$isNone, Option$isSome, Option$Some$0 } = await import(pathToFileURL(path.join(root, "build/dev/javascript/gleam_stdlib/gleam/option.mjs")).href);
const { Outcome$Fail, Outcome$Accepted, Outcome$Done } = await import(pathToFileURL(path.join(built, "yumemi/step.mjs")).href);
const { named, listOf, arrayOf } = await import(pathToFileURL(path.join(built, "yumemi/server/codec.mjs")).href);
const E = await import(pathToFileURL(path.join(built, "yumemi/entry.mjs")).href);
const { runtime: makeRuntime } = await import(pathToFileURL(path.join(built, "yumemi/server/runtime.mjs")).href);

const invalid = (field) => Object.assign(new Error("invalid_argument"), { status: 400, field });
const c = {
  tag: (value) => value.constructor.name.replace(/_$/, "").replace(/([a-z0-9])([A-Z])/g, "$1_$2").toLowerCase(),
  encode(value) {
    if (value == null || typeof value !== "object") return value;
    if (Option$isNone(value)) return null;
    if (Option$isSome(value)) return c.encode(Option$Some$0(value));
    if (List$isEmpty(value) || List$isNonEmpty(value)) return arrayOf(value).map(c.encode);
    if (Array.isArray(value)) return value.map(c.encode);
    if (!Object.keys(value).length) return c.tag(value);
    return Object.fromEntries(Object.entries(value).map(([k, v]) => [k, c.encode(v)]));
  },
  parse(key, raw) {
    if (typeof raw !== "string") throw invalid(key);
    if (key === "slug" && !/^[a-z0-9]+(-[a-z0-9]+)*$/.test(raw)) throw invalid(key);
    if (key === "title" && !raw.trim()) throw invalid(key);
    return raw;
  },
  checked(result, field = "value") { if (!result.ok) throw invalid(field); return result.value; },
  toList: listOf,
  text: (value) => (value == null ? null : value),
  unwrap: (value) => value,
  er: { key: (raw) => raw },
  page: { cursor: (raw) => ({ ok: /^[A-Za-z0-9=]+$/.test(raw), value: raw }) },
  blob: { parse: (raw) => ({ ok: raw.length > 0, value: raw }) },
  scalar: {},
};
class Read {}
class Write {}
class Anyone {}
class Staff {}
class System {}
class AnyPhase {}
class Only { constructor(list) { this[0] = list; } }
class Published {}
class NoOwner {}
named({ At$isOnly: (v) => v instanceof Only, At$Only$0: (v) => v[0] });
// Read effect and allow clauses from the fixture Service source.
function moduleOf(service) {
  const text = read(app, `src/service/${service}.gleam`);
  const allow = [];
  if (/allow\.staff/.test(text)) allow.push({ who: new Staff(), at: new AnyPhase(), owner: new NoOwner() });
  if (/who: allow\.Anyone,\s*at: allow\.Only\(\[article\.Published\]\)/.test(text)) allow.push({ who: new Anyone(), at: new Only(listOf([new Published()])), owner: new NoOwner() });
  const fields = argsTable[service].map(([key]) => key);
  const Args$Args = (...values) => Object.fromEntries(fields.map((key, i) => [key, values[i]]));
  return { effect: /Effect = Write/.test(text) ? new Write() : new Read(), service: { allow }, Args$Args, root: /Args\(slug: Slug\)/.test(text) };
}
const modules = Object.fromEntries(adminServices.concat(["article_blob_save", "article_title"]).map((name) => [name, moduleOf(name)]));
check("fixture: every admin Service has an allow clause and an effect read from its source", adminServices.every((name) => modules[name].service.allow.length > 0));
// Overlay fixture Service declarations onto generated registry rows and add one System-only Service (must be excluded).
const sweep = { effect: new Write(), service: { allow: [{ who: new System(), at: new AnyPhase(), owner: new NoOwner() }] }, Args$Args: () => ({}), root: false };
const registry = registryRows.map((row) => ({ ...row, module: modules[row.target ?? row.name] ?? modules[row.module], fields: argsTable[row.target ?? row.name]?.map(([k]) => k) ?? [] }))
  .concat([{ name: "article_sweep", module: sweep, method: "POST", path: "/api/admin/articles/sweep", fields: [] }]);
check("fixture: the generated registry rows are read (13 rows)", registryRows.length === 13, registryRows.length);
const attached = [
  { name: "fixture_session", method: "GET", path: "/fixture/session", who: "anyone" },
  { name: "blob_copy", method: "POST", path: "/api/blobs", who: "party" },
];

class AlreadyPublished {}
class NotPublished {}
class SlugTaken {}
const articles = new Map([["draft-one", "draft"], ["pub-one", "published"]]);
// Root rows (by slug), clause phase filtering, and stubbed Service logic.
const seen = [];
async function invoke(s) {
  const name = s.record.name;
  seen.push({ service: name, medium: s.medium, entry: s.entry?.name, client: s.client ?? null });
  const slug = s.args.slug;
  let phase = null;
  if (s.record.module.root) {
    phase = articles.get(slug);
    if (!phase || !s.clauses.some((clause) => clause.phases === null || clause.phases.includes(phase))) throw Object.assign(new Error("not_found"), { status: 404 });
  }
  switch (name) {
    case "article_create": return articles.has(slug) ? Outcome$Fail(new SlugTaken()) : Outcome$Done({ slug, phase: "draft" });
    case "article_publish": return phase === "draft" ? Outcome$Done({ slug, phase: "published" }) : Outcome$Fail(new AlreadyPublished());
    case "article_retract": return phase === "published" ? Outcome$Accepted() : Outcome$Fail(new NotPublished());
    case "article_read": return Outcome$Done({ slug, phase, title: "T" });
    case "article_list": return Outcome$Done({ page: { items: [...articles.keys()], limit: s.args.limit }, counts: [] });
    case "widget_list": return Outcome$Done([{ slug: "pub-one" }]);
    case "article_sweep": return Outcome$Done({ swept: 0 });
  }
  throw new Error("unexpected service " + name);
}

const HMAC = "test-secret-hmac-0123456789abcdef0123456789";
const env = { PUBLIC_HOST: "public.test", ADMIN_HOST: "admin.test", COOKIE_DOMAIN: "test", SECRET_HMAC: { get: async () => HMAC } };
const at = "2026-11-01T12:00:00.000Z";
// Principal projections (shared shape between session and grant queries).
const principals = {
  party: { party: "p-party", subject_kind: null, subject_id: null, suspended: false, consents: [] },
  staff: { party: "p-staff", subject_kind: "staff", subject_id: "s-1", suspended: false, consents: [] },
  suspended: { party: "p-sus", subject_kind: "staff", subject_id: "s-2", suspended: true, consents: [] },
  muse: { party: "p-muse", subject_kind: "muse", subject_id: "m-1", suspended: false, consents: [] },
};
const grants = new Map();
const floors = new Map();
const spentRefresh = new Map();
const subjectRows = [
  { party: "p-staff", kind: "staff", id: "s-1", name: "Staff One" }, { party: "p-staff", kind: "muse", id: "m-9", name: "Not on admin" },
  { party: "p-sus", kind: "staff", id: "s-2", name: null }, { party: "p-muse", kind: "muse", id: "m-1" }, { party: "p-low", kind: "staff", id: 7 },
  { kind: "staff", id: "s-x" },
];
const sessions = new Map(Object.entries(principals).map(([kind, value]) => [`sess-${kind}`, { id: `sess-${kind}`, ...value }]));
const audits = [];
const db = {
  async query(_text, params, key) {
    switch (key) {
      case "framework/session_resolve_staff": return sessions.has(params[0]) ? [sessions.get(params[0])] : [];
      case "framework/grant_resolve": {
        // Deliberately unfiltered stub to verify the runtime re-checks every column.
        const row = [...grants.values()].find((g) => g.access_hash === params[0]);
        return row ? [{ subject_party: row.party, ...row, grant_id: row.id, credential_floor: floors.get(row.party) ?? 0 }] : [];
      }
      // Deliberately unfiltered by party to verify the runtime checks row party ownership.
      case "framework/grant_subjects": return subjectRows;
      case "framework/grant_issue": {
        if ((floors.get(params[1]) ?? 0) > params[6]) return [];
        const [id, party, entry, subject_kind, subject_id, client, credential_version, access_hash, access_expires_at, refresh_hash, expires_at, created_at] = params;
        grants.set(id, { id, party, entry, subject_kind, subject_id, client, credential_version, access_hash, access_expires_at, refresh_hash, expires_at, created_at, revoked_at: null, ...principalOf(subject_kind, party) });
        return [{ id }];
      }
      case "framework/grant_refresh": {
        const row = [...grants.values()].find((g) => g.refresh_hash === params[0] && g.revoked_at === null && Date.parse(g.expires_at) > Date.parse(params[5]) && g.credential_version >= (floors.get(g.party) ?? 0));
        if (!row) return [];
        Object.assign(row, { access_hash: params[1], access_expires_at: params[2], refresh_hash: params[3], expires_at: params[4], used_at: params[5] });
        spentRefresh.set(params[0], row.id);
        return [{ id: row.id, entry: row.entry, client: row.client }];
      }
      case "framework/grant_refresh_reuse": {
        const row = grants.get(spentRefresh.get(params[0]));
        if (!row || row.revoked_at !== null) return [];
        row.revoked_at = params[1];
        return [{ id: row.id }];
      }
      case "framework/grant_revoke": {
        const row = [...grants.values()].find((g) => (g.id === params[0] || g.access_hash === params[0] || g.refresh_hash === params[0]) && g.revoked_at === null);
        if (!row) return [];
        row.revoked_at = params[1];
        return [{ id: row.id }];
      }
    }
    throw new Error("unknown key " + key);
  },
  async transaction(operations) { for (const operation of operations) audits.push(operation); return operations.map(() => []); },
};
const principalOf = (kind, party) => Object.values(principals).find((p) => p.subject_kind === kind && p.party === party) ?? { party, subject_kind: kind, suspended: false, consents: [] };
const real = makeRuntime({ SQL: { "framework/grant_resolve": "-", "framework/grant_subjects": "-", "framework/grant_issue": "-", "framework/grant_refresh": "-", "framework/grant_refresh_reuse": "-", "framework/grant_revoke": "-", "framework/session_resolve_staff": "-", "framework/audit": "-", "framework/audit_entry": "-", k: "-" }, c });
const rt = { ...real, invoke };
const entries = [
  E.with_services(E.with_subjects(E.with_admit(E.http("public", listOf(["PublicHost"]), "/api"), E.Admit$Anonymous()), E.Subjects$AnySubject()), E.Services$All()),
  E.with_services(E.with_subjects(E.with_admit(E.http_api("admin", listOf(["AdminHost"]), "/api/admin", E.Credential$SessionMcp()), E.Admit$Authenticated()), E.Subjects$Subjects(listOf([new Staff()]))), E.Services$All()),
];
// Seed grant rows directly (per subject kind, for entry `admin`).
const tokens = {};
async function putGrant(kind, extra = {}) {
  const token = "yma_" + Buffer.from(crypto.getRandomValues(new Uint8Array(32))).toString("base64url");
  const p = principals[kind] ?? principals.staff;
  const id = crypto.randomUUID();
  grants.set(id, { id, entry: "admin", client: "client-1", credential_version: 1, access_hash: await rt.grantHmac(env, token), access_expires_at: "2026-11-01T13:00:00.000Z", refresh_hash: "r-" + id, expires_at: "2026-12-01T00:00:00.000Z", revoked_at: null, ...p, ...extra });
  return token;
}
for (const kind of Object.keys(principals)) tokens[kind] = await putGrant(kind);

async function loadHttp(file) {
  const { http } = await import(pathToFileURL(file).href + "?" + Math.random());
  return http({ registry, attached, c, runtime: rt, hosts: { public: "PUBLIC_HOST", admin: "ADMIN_HOST" }, args: argsTable, modules: {}, phaseGates: {}, accepted: acceptedTable,
    ports: {}, hooks: { raw_body: (_s, type) => type === "image/png" }, subjects: ["staff", "muse"], roles: { fixture_session: ["read_session"] }, browserCookie: null, pageviews: {}, subjectFree: [], apiKeyPattern: "[0-9a-f]{64}", mcpTools: mcpTools.tools });
}
// Same stage sequence as generated `gen/entry/http.gleam` dispatch.
async function dispatch(h, request) {
  let state = await h.host({ request, env, db, at, execution: { waitUntil() {} } }, listOf(entries));
  for (const stage of [h.route, h.origin, h.browser, h.admit, h.resolve, h.subject, h.decode, h.judge]) {
    if (!Result$isOk(state)) return Result$Error$0(state);
    state = await stage(Result$Ok$0(state));
  }
  if (!Result$isOk(state)) return Result$Error$0(state);
  return h.execute(Result$Ok$0(state));
}
const routeOf = (service) => routeRows.find((r) => r.face === "admin" && r.service === service);
function httpRequest(service, args, kind) {
  const r = routeOf(service);
  const rest = { ...args };
  const url = new URL("https://admin.test" + r.path.replace(/\{([a-z_]+)\}/g, (_m, key) => { const v = rest[key]; delete rest[key]; return encodeURIComponent(v); }));
  const headers = new Headers({ origin: "https://admin.test" });
  if (kind !== "none") headers.set("cookie", `session=sess-${kind}`);
  if (r.method === "GET") {
    for (const [key, value] of Object.entries(rest)) url.searchParams.set(key, String(value));
    return new Request(url, { method: "GET", headers });
  }
  headers.set("content-type", "application/json");
  return new Request(url, { method: r.method, headers, body: JSON.stringify(rest) });
}
const mcpUrl = "https://admin.test/api/admin/_yumemi/mcp";
function mcpRequest(body, { token, cookie, method = "POST" } = {}) {
  const headers = new Headers({ "content-type": "application/json", accept: "application/json, text/event-stream" });
  if (token) headers.set("authorization", "Bearer " + token);
  if (cookie) headers.set("cookie", cookie);
  return new Request(mcpUrl, { method, headers, body: method === "POST" ? JSON.stringify(body) : undefined });
}
let rpcId = 0;
async function rpc(h, method, params, options) {
  const response = await dispatch(h, mcpRequest({ jsonrpc: "2.0", id: ++rpcId, method, params }, options));
  const text = await response.text();
  return { response, body: text ? JSON.parse(text) : null };
}
const classOf = (status) => (status === 200 ? "ok" : status === 202 ? "accepted" : "refused");
async function normalHttp(h, service, args, kind) {
  const response = await dispatch(h, httpRequest(service, args, kind));
  const text = await response.text();
  const body = text ? JSON.parse(text) : null;
  return { class: classOf(response.status), status: response.status, code: body?.code ?? null, body };
}
async function normalMcp(h, service, args, kind) {
  const { response, body } = await rpc(h, "tools/call", { name: service, arguments: args }, { token: kind === "none" ? undefined : tokens[kind] });
  if (response.status !== 200) return { class: "refused", status: response.status, code: body?.code ?? null, body };
  const result = body.result;
  const status = result._meta?.["yumemi/status"];
  // `content[0].text` holds the JSON body; `structuredContent` is the object directly or wrapped as `{value}`.
  const body2 = JSON.parse(result.content[0].text);
  const wrapped = body2 && typeof body2 === "object" && !Array.isArray(body2) ? body2 : { value: body2 };
  if (JSON.stringify(wrapped) !== JSON.stringify(result.structuredContent)) return { class: "broken", status, code: null, body: result };
  return { class: result.isError ? "refused" : classOf(status), status, code: result.structuredContent?.code ?? null, body: body2 };
}
// Arg combinations per Service: valid, invalid spec, and missing root key.
const argCases = {
  article_create: { ok: { slug: "new-one", title: "T", body: "B", category: "c1", tags: ["t1"] }, spec: { slug: "BAD SLUG", title: "T", body: "B", category: "c1", tags: [] }, taken: { slug: "pub-one", title: "T", body: "B", category: "c1", tags: [] } },
  article_list: { ok: { limit: 10 }, spec: { limit: "ten" }, cursor: { limit: 10, cursor: "abc=" } },
  article_publish: { ok: { slug: "draft-one" }, already: { slug: "pub-one" }, spec: { slug: "BAD SLUG" }, missing: { slug: "nope" } },
  article_read: { ok: { slug: "pub-one" }, draft: { slug: "draft-one" }, spec: { slug: "BAD SLUG" }, missing: { slug: "nope" } },
  article_retract: { ok: { slug: "pub-one" }, draft: { slug: "draft-one" }, spec: { slug: "BAD SLUG" }, missing: { slug: "nope" } },
  widget_list: { ok: {}, widget: { widget: "w", slug: "pub-one" } },
};
const kinds = ["none", "party", "staff", "suspended", "muse"];
// Independent expectation table (not derived from HTTP responses).
function expected(service, caseName, kind) {
  if (kind === "none") return null; // "nobody" differs by transport (asserted separately below).
  const write = ["article_create", "article_publish", "article_retract"].includes(service);
  if (kind === "muse") return ["refused", "forbidden"]; // Outside the entry's subject set.
  if (caseName === "spec") return ["refused", "invalid_argument"];
  const staff = kind === "staff" || kind === "suspended";
  const anyoneRead = ["article_list", "article_read", "widget_list"].includes(service);
  if (!staff && !anyoneRead) return ["refused", "forbidden"];
  if (write && kind === "suspended") return ["refused", "suspended"];
  if (caseName === "missing") return ["refused", "not_found"];
  if (service === "article_read" && caseName === "draft" && !staff) return ["refused", "not_found"];
  if (service === "article_create" && caseName === "taken") return ["refused", "slug_taken"];
  if (service === "article_publish" && caseName === "already") return ["refused", "already_published"];
  if (service === "article_retract" && caseName === "draft") return ["refused", "not_published"];
  if (service === "article_retract") return ["accepted", null];
  return ["ok", null];
}
async function parity(h) {
  const rows = [];
  for (const service of adminServices)
    for (const [caseName, args] of Object.entries(argCases[service]))
      for (const kind of kinds) {
        const a = await normalHttp(h, service, args, kind);
        const b = await normalMcp(h, service, args, kind);
        rows.push({ service, caseName, kind, http: a, mcp: b, want: expected(service, caseName, kind) });
      }
  const bad = rows.filter((row) => {
    if (row.kind === "none") return !(row.http.status === 403 && row.http.code === "forbidden" && row.mcp.status === 401 && row.mcp.code === "unauthorized");
    const same = row.http.class === row.mcp.class && row.http.code === row.mcp.code && JSON.stringify(row.http.body) === JSON.stringify(row.mcp.body);
    const want = row.http.class === row.want[0] && row.http.code === row.want[1] && row.mcp.class === row.want[0] && row.mcp.code === row.want[1];
    return !same || !want;
  });
  return { rows, bad };
}
// Tool sets: `tools/list` vs callable tools matching generated admin routes.
async function toolSets(h) {
  const listed = (await rpc(h, "tools/list", {}, { token: tokens.staff })).body.result.tools.map((t) => t.name).filter((n) => !["upload_file", "current_subject"].includes(n)).sort();
  const callable = [];
  for (const name of [...new Set(registry.map((r) => r.target ?? r.name))]) {
    // `{}` fails Args validation before root lookup (except read-only `widget_list`), so `not_found` means the tool does not exist.
    const { body } = await rpc(h, "tools/call", { name, arguments: {} }, { token: tokens.staff });
    if (body.result.structuredContent?.code !== "not_found") callable.push(name);
  }
  return { listed, callable: callable.sort() };
}

const h = await loadHttp(path.join(built, "yumemi/server/http.mjs"));
const result = await parity(h);
check(`parity: ${result.rows.length} calls (${adminServices.length} Services × subject kinds × Args) answer the same {class, code, body} on HTTP and MCP, and match the table`, result.bad.length === 0 && result.rows.length === 100, result.bad.slice(0, 3));
check("parity: the only difference is \"nobody\" ── HTTP 403 forbidden / MCP 401 unauthorized", result.rows.filter((r) => r.kind === "none").every((r) => r.http.status === 403 && r.mcp.status === 401) && result.rows.some((r) => r.kind === "none"));
check("parity: the matrix reaches ok, accepted, invalid_argument, forbidden, suspended, not_found and a business code",
  ["ok", "accepted"].every((k) => result.rows.some((r) => r.http.class === k)) && ["invalid_argument", "forbidden", "suspended", "not_found", "already_published", "slug_taken"].every((k) => result.rows.some((r) => r.mcp.code === k)));
const sets = await toolSets(h);
check("set: tools/list (staff) = the admin Services of the generated route table, no System Service", JSON.stringify(sets.listed) === JSON.stringify(adminServices) && !sets.listed.includes("article_sweep"), sets.listed);
check("set: the tools callable by name are the same set (public-prefix and System Services are not_found, like HTTP 404)", JSON.stringify(sets.callable) === JSON.stringify(adminServices), sets.callable);
const sweepHttp = await dispatch(h, new Request("https://admin.test/api/admin/articles/sweep", { method: "POST", headers: { origin: "https://admin.test", cookie: "session=sess-staff", "content-type": "application/json" }, body: "{}" }));
check("set: the System Service is HTTP 404 too", sweepHttp.status === 404, sweepHttp.status);
const partyList = (await rpc(h, "tools/list", {}, { token: tokens.party })).body.result.tools.map((t) => t.name).sort();
check("set: tools/list is decided by the entry's subject set, not by who calls", JSON.stringify(partyList.filter((n) => adminServices.includes(n))) === JSON.stringify(adminServices), partyList);

// ── 4. Mutations ────────────────────────────────────────────────────────────
const source = fs.readFileSync(path.join(built, "yumemi/server/http.mjs"), "utf8");
async function mutant(tag, from, to) {
  if (!source.includes(from)) return null;
  const file = path.join(built, `yumemi/server/http_mutant_${tag}.mjs`);
  fs.writeFileSync(file, source.replace(from, to));
  try { return await loadHttp(file); } finally { fs.rmSync(file, { force: true }); }
}
const noJudge = await mutant("judge", "for(const stage of [subject,decode,judge])", "for(const stage of [subject,decode])");
const noJudgeResult = noJudge ? await parity(noJudge) : null;
check("mutation: an MCP endpoint that skips check 9 fails the parity", noJudgeResult !== null && noJudgeResult.bad.length > 0, noJudgeResult?.bad.length);
// Breaking shared authorization passes on both HTTP and MCP, so the independent expectation table catches it.
const openJudge = await mutant("shared", "if(!matched.length) fail('forbidden',403);", "");
const openJudgeResult = openJudge ? await parity(openJudge) : null;
check("mutation: a shared check 9 that lets everyone through fails against the table (expectations are not taken from HTTP)", openJudgeResult !== null && openJudgeResult.bad.length > 0, openJudgeResult?.bad.length);
const ownRoutes = await mutant("routes", "for(const r of routesFor(entry)) {\n   if(!under(r.path,entry.prefix)", "for(const r of [...registry,...attached]) {\n   if(!under(r.path,entry.prefix)");
const ownSets = ownRoutes ? await toolSets(ownRoutes) : null;
const ownParity = ownRoutes ? await parity(ownRoutes) : null;
check("mutation: an MCP endpoint with its own route candidates (not routesFor) fails the set check",
  ownSets !== null && (JSON.stringify(ownSets.listed) !== JSON.stringify(adminServices) || JSON.stringify(ownSets.callable) !== JSON.stringify(adminServices)), { ownSets, parity: ownParity?.bad.length });

// ── 5. Wire protocol ────────────────────────────────────────────────────────
const challenge = (response) => response.status === 401 && response.headers.get("www-authenticate") === 'Bearer resource_metadata="https://admin.test/api/admin/_yumemi/mcp/metadata"';
check("wire: no Bearer is 401 with WWW-Authenticate resource_metadata", challenge((await rpc(h, "tools/list", {})).response));
check("wire: a session cookie is not read (cookie without Bearer is 401)", challenge((await rpc(h, "tools/list", {}, { cookie: "session=sess-staff" })).response));
check("wire: a malformed Bearer is 401", challenge((await dispatch(h, new Request(mcpUrl, { method: "POST", headers: { authorization: "Bearer nope" }, body: "{}" })))));
const expired = await putGrant("staff", { access_expires_at: "2026-11-01T11:00:00.000Z" });
const revoked = await putGrant("staff", { revoked_at: "2026-11-01T10:00:00.000Z" });
const otherEntry = await putGrant("staff", { entry: "public" });
const floored = await putGrant("staff", { party: "p-floored", credential_version: 1 });
floors.set("p-floored", 2);
const outlived = await putGrant("staff", { expires_at: "2026-11-01T11:59:00.000Z" });
for (const [name, token] of Object.entries({ "an expired access token": expired, "a revoked grant": revoked, "a grant for another entry": otherEntry, "a grant below credential_floor": floored, "a grant past its own expiry": outlived, "an unknown token": "yma_" + "A".repeat(43) }))
  check(`wire: ${name} is 401`, challenge((await rpc(h, "tools/list", {}, { token })).response));
const getResponse = await dispatch(h, mcpRequest(null, { method: "GET", token: tokens.staff }));
check("wire: GET on the endpoint is 405 (no SSE)", getResponse.status === 405 && getResponse.headers.get("allow") === "POST", getResponse.status);
const meta = await dispatch(h, new Request(mcpUrl + "/metadata"));
const metaBody = await meta.json();
check("wire: the metadata endpoint answers RFC 9728 with the resource URL and the env's authorization server", meta.status === 200 && metaBody.resource === mcpUrl && JSON.stringify(metaBody.authorization_servers) === "[]" && JSON.stringify(metaBody.bearer_methods_supported) === '["header"]', metaBody);
const init = await rpc(h, "initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "t", version: "1" } }, { token: tokens.staff });
check("wire: initialize answers the protocol version, tools capability, no Mcp-Session-Id", init.body.result.protocolVersion === "2025-06-18" && init.body.result.capabilities.tools && init.response.headers.get("mcp-session-id") === null, init.body);
const note = await dispatch(h, mcpRequest({ jsonrpc: "2.0", method: "notifications/initialized" }, { token: tokens.staff }));
check("wire: a notification is 202 with no body", note.status === 202 && (await note.text()) === "");
check("wire: ping answers {}", JSON.stringify((await rpc(h, "ping", {}, { token: tokens.staff })).body.result) === "{}");
check("wire: an unknown method is -32601", (await rpc(h, "resources/list", {}, { token: tokens.staff })).body.error.code === -32601);
const parseError = await dispatch(h, new Request(mcpUrl, { method: "POST", headers: { authorization: "Bearer " + tokens.staff }, body: "{" }));
check("wire: a body that is not JSON is -32700", (await parseError.json()).error.code === -32700);
const unknownTool = (await rpc(h, "tools/call", { name: "no_such_tool", arguments: {} }, { token: tokens.staff })).body.result;
check("wire: an unknown tool is isError not_found (HTTP's 404), not a JSON-RPC error", unknownTool.isError === true && unknownTool.structuredContent.code === "not_found");
const listedDefs = (await rpc(h, "tools/list", {}, { token: tokens.staff })).body.result.tools;
const sorted = (value) => JSON.stringify(value, (_k, v) => (v && typeof v === "object" && !Array.isArray(v) ? Object.fromEntries(Object.entries(v).sort(([a], [b]) => a.localeCompare(b))) : v));
check("wire: tools/list carries the generated definition (annotations, inputSchema, description)", sorted(listedDefs.find((t) => t.name === "article_publish")) === sorted(mcpTools.tools.article_publish), listedDefs.find((t) => t.name === "article_publish"));
check("wire: the MCP read logs one line with the grant id and the tool name", logged.some((line) => { try { const x = JSON.parse(line); return x.yumemi === "mcp.read" && x.tool === "article_read" && typeof x.grant === "string"; } catch { return false; } }));
const badKey = (await rpc(h, "tools/call", { name: "article_publish", arguments: { slug: "draft-one", _idempotency_key: " " } }, { token: tokens.staff })).body.result;
const goodKey = (await rpc(h, "tools/call", { name: "article_publish", arguments: { slug: "draft-one", _idempotency_key: "k-1" } }, { token: tokens.staff })).body.result;
check("wire: _idempotency_key is taken out of the Args and goes the header's way (bad key 400 idempotency_key, no hash key 503)",
  badKey.structuredContent.code === "invalid_argument" && badKey.structuredContent.field === "idempotency_key" && goodKey.structuredContent.code === "unavailable", { badKey, goodKey });
const textContent = (await rpc(h, "tools/call", { name: "article_read", arguments: { slug: "pub-one" } }, { token: tokens.staff })).body.result;
check("wire: content carries the same JSON as text", JSON.parse(textContent.content[0].text).slug === "pub-one" && textContent.structuredContent.slug === "pub-one");

// Framework tools (attached `/api/session` and `/api/blobs` on an MCP entry with prefix `/api`).
const frameworkEntries = [E.with_services(E.with_subjects(E.with_admit(E.http_api("admin", listOf(["AdminHost"]), "/api", E.Credential$SessionMcp()), E.Admit$Authenticated()), E.Subjects$Subjects(listOf([new Staff()]))), E.Services$All())];
let uploaded = null;
const { http: httpFactory } = await import(pathToFileURL(path.join(built, "yumemi/server/http.mjs")).href);
const hf = httpFactory({ registry: [], attached: [{ name: "session_read", method: "GET", path: "/api/session", who: "anyone" }, { name: "blob_put", method: "POST", path: "/api/blobs", who: "party" }], c, runtime: rt,
  hosts: { admin: "ADMIN_HOST" }, args: {}, modules: {}, phaseGates: {}, accepted: {}, hooks: { raw_body: (_s, type) => type === "image/png" }, subjects: ["staff"], roles: { session_read: ["read_session"] }, browserCookie: null, pageviews: {}, subjectFree: [], apiKeyPattern: "[0-9a-f]{64}",
  ports: { blob_put: async (s, x) => { uploaded = { bytes: new Uint8Array(s.blobRaw), type: s.blobContentType, party: s.resolved.party }; return x.response(s, { key: "post/k.png" }); } } });
async function frameworkRpc(method, params) {
  const request = new Request("https://admin.test/api/_yumemi/mcp", { method: "POST", headers: { authorization: "Bearer " + tokens.staff, "content-type": "application/json" }, body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }) });
  let state = await hf.host({ request, env, db, at }, listOf(frameworkEntries));
  state = await hf.route(Result$Ok$0(state));
  return (await Result$Error$0(state).json()).result;
}
const frameworkList = (await frameworkRpc("tools/list", {})).tools.map((t) => t.name).sort();
check("framework tools: upload_file and current_subject are listed when their attached routes are candidates", JSON.stringify(frameworkList) === '["current_subject","upload_file"]', frameworkList);
const who = await frameworkRpc("tools/call", { name: "current_subject", arguments: {} });
check("framework tools: current_subject answers the grant's party and subject", who.structuredContent.party === "p-staff" && who.structuredContent.subject.kind === "staff" && who.isError === false, who);
const up = await frameworkRpc("tools/call", { name: "upload_file", arguments: { content: Buffer.from([1, 2, 3]).toString("base64"), content_type: "image/png" } });
check("framework tools: upload_file passes the base64 bytes to the blob route's raw body", up.structuredContent.key === "post/k.png" && JSON.stringify([...uploaded.bytes]) === "[1,2,3]" && uploaded.type === "image/png" && uploaded.party === "p-staff", { up, uploaded });
const upBad = await frameworkRpc("tools/call", { name: "upload_file", arguments: { content: "!!", content_type: "image/png" } });
const upType = await frameworkRpc("tools/call", { name: "upload_file", arguments: { content: "AQID", content_type: "text/html" } });
check("framework tools: bad base64 and a refused content type are invalid_argument", upBad.structuredContent.field === "content" && upType.structuredContent.field === "content_type", { upBad, upType });

// Audit columns (runtime `finish`).
audits.length = 0;
const context = rt.makeContext({ record: { name: "article_publish" }, db, at, seed: "seed-1", resolved: { party: "p-staff" }, entry: { name: "admin" }, medium: "mcp", client: "client-1", env });
context.pending.push({ key: "k", sql: "-", params: [] });
await context.finish(undefined);
const auditRows = audits.filter((x) => x.key === "framework/audit_entry");
check("audit: each stage row carries entry, medium and client when framework/audit_entry is in the SQL", auditRows.length === 6 && auditRows.every((x) => x.params.slice(6).join(",") === "admin,mcp,client-1"), auditRows.map((x) => x.params));
const legacy = makeRuntime({ SQL: { "framework/audit": "-", k: "-" }, c });
audits.length = 0;
const legacyContext = legacy.makeContext({ record: { name: "article_publish" }, db, at, seed: "seed-2", resolved: { party: "p-staff" }, env });
legacyContext.pending.push({ key: "k", sql: "-", params: [] });
await legacyContext.finish(undefined);
check("audit: without framework/audit_entry the 6-hole framework/audit is kept", audits.filter((x) => x.key === "framework/audit").length === 6 && audits.every((x) => x.key !== "framework/audit_entry"));
seen.length = 0;
await dispatch(h, httpRequest("article_publish", { slug: "draft-one" }, "staff"));
await rpc(h, "tools/call", { name: "article_publish", arguments: { slug: "draft-one" } }, { token: tokens.staff });
check("audit: the state the runtime gets names the medium (HTTP session / MCP mcp + client)", JSON.stringify(seen) === JSON.stringify([{ service: "article_publish", medium: "session", entry: "admin", client: null }, { service: "article_publish", medium: "mcp", entry: "admin", client: "client-1" }]), seen);

// Grant issue / refresh / revoke (runtime API called by AppSystem).
const issued = await real.issueGrant(db, env, { party: "p-staff", entry: "admin", subject_kind: "staff", subject_id: "s-1", client: "client-9", credential_version: 1, expires_at: "2026-12-01T12:00:00.000Z" }, at);
check("grant: issue answers access / refresh tokens and an access expiry of 1 hour", /^yma_[A-Za-z0-9_-]{43}$/.test(issued.access_token) && /^ymr_[A-Za-z0-9_-]{43}$/.test(issued.refresh_token) && issued.access_expires_at === "2026-11-01T13:00:00.000Z", issued);
const row = grants.get(issued.grant);
check("grant: the row holds HMAC images, not the tokens", row.access_hash !== issued.access_token && row.refresh_hash !== issued.refresh_token && /^[0-9a-f]{64}$/.test(row.access_hash) && row.access_hash !== row.refresh_hash);
check("grant: the issued access token opens the MCP endpoint", (await rpc(h, "tools/list", {}, { token: issued.access_token })).response.status === 200);
const rotated = await real.refreshGrant(db, env, issued.refresh_token, "2026-12-15T12:00:00.000Z", at);
check("grant: refresh rotates both tokens and extends the grant", rotated && rotated.grant === issued.grant && rotated.access_token !== issued.access_token && grants.get(issued.grant).expires_at === "2026-12-15T12:00:00.000Z", rotated);
check("grant: the old access token no longer opens the endpoint", challenge((await rpc(h, "tools/list", {}, { token: issued.access_token })).response));
check("grant: revoke by the refresh token answers the grant id, then the access token is 401", (await real.revokeGrant(db, env, rotated.refresh_token, at)) === issued.grant && challenge((await rpc(h, "tools/list", {}, { token: rotated.access_token })).response));
// Reuse detection: presenting a rotated refresh token revokes the entire grant; unknown tokens revoke nothing.
const stolen = await real.issueGrant(db, env, { party: "p-staff", entry: "admin", subject_kind: "staff", subject_id: "s-1", client: "client-8", credential_version: 1, expires_at: "2026-12-01T12:00:00.000Z" }, at);
const legit = await real.refreshGrant(db, env, stolen.refresh_token, "2026-12-15T12:00:00.000Z", at);
check("grant: an unknown refresh token answers null and revokes nothing", (await real.refreshGrant(db, env, "ymr_" + "A".repeat(43), "2026-12-15T12:00:00.000Z", at)) === null && grants.get(stolen.grant).revoked_at === null && (await rpc(h, "tools/list", {}, { token: legit.access_token })).response.status === 200);
const replayed = await real.refreshGrant(db, env, stolen.refresh_token, "2026-12-15T12:00:00.000Z", at);
check("grant: a spent refresh token presented again answers null and revokes the grant (OAuth 2.1 reuse detection)",
  replayed === null && grants.get(stolen.grant).revoked_at === at && challenge((await rpc(h, "tools/list", {}, { token: legit.access_token })).response)
  && (await real.refreshGrant(db, env, legit.refresh_token, "2026-12-15T12:00:00.000Z", at)) === null, { replayed, row: grants.get(stolen.grant) });
floors.set("p-low", 3);
check("grant: issue below credential_floor answers null", (await real.issueGrant(db, env, { party: "p-low", entry: "admin", subject_kind: "staff", subject_id: "7", client: "c", credential_version: 2, expires_at: "2026-12-01T12:00:00.000Z" }, at)) === null);
// Subject check: only issue grants for rows from `grant_subjects` matching party, kind, and id.
const throws = async (call) => { try { await call(); return false; } catch { return true; } };
check("grant: issue refuses a subject of another party, of another kind, and a row without the party column (throws, nothing issued)",
  await throws(() => real.issueGrant(db, env, { party: "p-staff", entry: "admin", subject_kind: "staff", subject_id: "s-2", client: "c", credential_version: 1, expires_at: "2026-12-01T12:00:00.000Z" }, at))
  && await throws(() => real.issueGrant(db, env, { party: "p-staff", entry: "admin", subject_kind: "muse", subject_id: "s-1", client: "c", credential_version: 1, expires_at: "2026-12-01T12:00:00.000Z" }, at))
  && await throws(() => real.issueGrant(db, env, { party: "p-staff", entry: "admin", subject_kind: "staff", subject_id: "s-x", client: "c", credential_version: 1, expires_at: "2026-12-01T12:00:00.000Z" }, at))
  && ![...grants.values()].some((g) => g.subject_id === "s-2" && g.party === "p-staff" || g.subject_id === "s-x"));

// AppSystem grant RPCs (called by IdP via service binding), validated against `mcpEntries`.
// RPCs issue with the current timestamp.
const later = new Date(Date.now() + 30 * 86400e3).toISOString();
const later2 = new Date(Date.now() + 40 * 86400e3).toISOString();
const { registerHooks } = await import("node:module");
registerHooks({
  resolve(specifier, context, next) {
    if (specifier === "cloudflare:workers") return { url: "data:text/javascript,export class DurableObject {} export class WorkerEntrypoint {}", shortCircuit: true };
    return next(specifier, context);
  },
});
const { appSystem } = await import(pathToFileURL(path.join(built, "yumemi/server/worker.mjs")).href);
const System_ = appSystem({ database: () => db, observe: null, issueSession: null, revokeParty: null, resolveSession: null, run: null,
  grantSubjects: real.grantSubjects, issueGrant: real.issueGrant, refreshGrant: real.refreshGrant, revokeGrant: real.revokeGrant, mcpEntries: mcpTools.entries });
const system = Object.assign(new System_(), { env });
const viaRpc = await system.grant_issue("p-staff", "admin", "staff", "s-1", "client-rpc", 1, later);
const refused = async (call) => { try { await call(); return false; } catch { return true; } };
check("AppSystem: grant_issue issues for an MCP entry and a kind in its subject set", /^yma_/.test(viaRpc?.access_token ?? "") && grants.get(viaRpc.grant).client === "client-rpc");
check("AppSystem: grant_issue refuses an entry that is not MCP and a kind outside the entry's subject set",
  await refused(() => system.grant_issue("p-staff", "public", "staff", "s-1", "c", 1, later)) && await refused(() => system.grant_issue("p-muse", "admin", "muse", "m-1", "c", 1, later)));
check("AppSystem: grant_refresh and grant_revoke reach the runtime", (await system.grant_refresh(viaRpc.refresh_token, later2))?.grant === viaRpc.grant && (await system.grant_revoke(viaRpc.grant)) === viaRpc.grant);
const pick = (list) => JSON.stringify(list);
check("AppSystem: grant_subjects answers the party's subjects whose kind is in the entry's subject set ({kind, id, name?})",
  pick(await system.grant_subjects("p-staff", "admin")) === pick([{ kind: "staff", id: "s-1", name: "Staff One" }]) && pick(await system.grant_subjects("p-sus", "admin")) === pick([{ kind: "staff", id: "s-2" }])
  && pick(await system.grant_subjects("p-low", "admin")) === pick([{ kind: "staff", id: "7" }]), await system.grant_subjects("p-staff", "admin"));
check("AppSystem: grant_subjects leaves out other parties' subjects and kinds outside the set, and throws for an entry that is not MCP",
  pick(await system.grant_subjects("p-muse", "admin")) === "[]" && pick(await system.grant_subjects("p-none", "admin")) === "[]"
  && await refused(() => system.grant_subjects("p-staff", "public")) && await refused(() => system.grant_subjects("p-staff", "nope")));
check("AppSystem: grant_issue refuses a subject the party does not have", await refused(() => system.grant_issue("p-staff", "admin", "staff", "s-2", "c", 1, later)));
const plainSystem = Object.assign(new (appSystem({ database: () => db }))(), { env });
check("AppSystem: an app without an MCP entry refuses the grant RPCs", await refused(() => plainSystem.grant_issue("p", "admin", "staff", "s", "c", 1, later)) && await refused(() => plainSystem.grant_subjects("p", "admin")));

process.stdout.write(out.join("\n") + "\n");
process.exit(0);
