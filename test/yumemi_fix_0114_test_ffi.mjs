import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { spawnSync } from "node:child_process";

// Run an ES module in a child Node process and return its stdout (keeps async checks inside synchronous gleeunit tests).
function node(code) {
  const result = spawnSync(process.execPath, ["--input-type=module", "-e", code], {
    cwd: process.cwd(),
    encoding: "utf8",
    timeout: 60000,
  });
  return `${result.stdout}${result.stderr ? `\nSTDERR ${result.stderr}` : ""}`.trim();
}

const retry = JSON.stringify(path.resolve("build/dev/javascript/yumemi/yumemi/server/read_retry.mjs"));

/// Verifies read-only classification, timeout -> retry -> success, logging on double failure, and no retry on SQLSTATE errors.
export function driver_read_retry() {
  return node(`
import { readOnly, readWithRetry } from ${retry};
const out = [];
const check = (name, ok) => out.push((ok ? "ok " : "NG ") + name);
check("select", readOnly("-- GENERATED\\nSELECT id FROM app.page_view WHERE id=$1::uuid LIMIT 1;"));
check("with select", readOnly("WITH a AS (SELECT 1) SELECT * FROM a"));
check("literal update", readOnly("SELECT 'update' AS x, \\"delete\\" FROM t"));
check("updated_at", readOnly("SELECT updated_at FROM t"));
check("cte update", !readOnly("WITH x AS (UPDATE t SET a=1 RETURNING *) SELECT * FROM x"));
check("insert", !readOnly("INSERT INTO t VALUES (1)"));
check("for update", !readOnly("SELECT * FROM t FOR UPDATE"));
check("app function", !readOnly("SELECT * FROM framework.insert_links_guarded($1::jsonb);"));
check("nextval", !readOnly("SELECT nextval('s')"));
check("two statements", !readOnly("SELECT 1; SELECT 2;"));
const lines = [];
const log = line => lines.push(JSON.parse(line));
// First call stalls until aborted by signal; second call resolves.
let calls = 0;
const stall = signal => new Promise((resolve, reject) => { signal.addEventListener("abort", () => reject(signal.reason)); });
const rows = await readWithRetry(signal => (++calls === 1 ? stall(signal) : Promise.resolve([{ id: 1 }])), { key: "k/read", timeoutMs: 50, log });
check("timeout then retry", calls === 2 && rows[0].id === 1 && lines.length === 1 && lines[0].body === "timeout" && lines[0].attempt === 1 && lines[0].key === "k/read");
// Both calls fail: log two lines with bodies and rethrow the second error.
lines.length = 0; calls = 0;
let thrown = null;
try {
  await readWithRetry(() => { calls++; const e = new Error("Server error (HTTP status 503): upstream stalled " + calls); return Promise.reject(e); }, { key: "k/read", timeoutMs: 50, log });
} catch (error) { thrown = error; }
check("both fail", calls === 2 && thrown?.message.endsWith("stalled 2") && lines.length === 2 && lines[1].attempt === 2 && lines[0].body.includes("upstream stalled 1"));
// SQLSTATE failures are neither retried nor logged.
lines.length = 0; calls = 0; thrown = null;
try {
  await readWithRetry(() => { calls++; return Promise.reject(Object.assign(new Error("dup"), { code: "23505" })); }, { key: "k/read", timeoutMs: 50, log });
} catch (error) { thrown = error; }
check("sqlstate once", calls === 1 && thrown?.code === "23505" && lines.length === 0);
console.log(out.join("\\n"));
`);
}

// Interactive component styles are emitted into the SSR `<style>` element alongside block styles.
// Class names are hashed from the CSS text (independent of constructor names) and never panic outside `collect`.
import { class_name, collect } from "../yumemi/yumemi/front/sketch_css.mjs";
import { class$ as cssClass, Color, Hex, Background } from "../yumemi/yumemi/front/css.mjs";
import { listOf } from "./yumemi_gen/internal/list_ffi.mjs";

export function island_stylesheet() {
  const out = [];
  const check = (name, ok) => out.push((ok ? "ok " : "NG ") + name);
  const red = () => cssClass(listOf([new Color(new Hex("#ff0000"))]));
  let bare = "";
  try { bare = class_name(red()); } catch (error) { bare = "THROW"; }
  check("bare class does not panic", /^css-[0-9A-F]{8}$/.test(bare));
  const [css, name] = collect(() => class_name(red()));
  check("collected name", name === bare);
  check("style has class css", css.includes("." + name) && /color:\s*#ff0000/.test(css));
  const [css2, name2] = collect(() => class_name(red()));
  check("second render same", css2 === css && name2 === name);
  const [both] = collect(() => { class_name(red()); class_name(red()); return class_name(cssClass(listOf([new Background(new Hex("#00ff00"))]))); });
  check("dedup within page", (both.match(new RegExp("\\." + name + " ", "g")) ?? []).length === 1);
  check("two classes", both.includes("background"));
  // Class names stay identical even when JS constructor names change (e.g. under minification).
  const original = Color.name;
  Object.defineProperty(Color, "name", { value: "Zq", configurable: true });
  let renamed = "";
  try { renamed = class_name(red()); } finally { Object.defineProperty(Color, "name", { value: original, configurable: true }); }
  check("constructor name independent", renamed === name);
  const [outside] = collect(() => "");
  check("collect is scoped", outside === "");
  return out.join("\n");
}

// Pure predicates in `navigate.mjs`: Navigation API event acceptance, route matching, and document swappability.
// (Modified-key clicks and targeted links are opened in separate documents by the browser and do not trigger interceptable events.)
import { accept, matches, swappable } from "../yumemi/yumemi/front/navigate.mjs";

function navigate(href, extra = {}) {
  return { canIntercept: true, defaultPrevented: false, hashChange: false, downloadRequest: null, formData: null, navigationType: "push", userInitiated: true, info: undefined, destination: { url: new URL(href, "https://www.example/").href, sameDocument: false }, ...extra };
}
function fakeDoc({ scripts, head = true }) {
  const headEl = { tag: "head" };
  const els = scripts.map((s) => ({ getAttribute: (n) => s[n] ?? null, parentElement: s.inHead === false ? {} : headEl }));
  return {
    head: headEl,
    body: {},
    querySelectorAll: () => els,
  };
}

export function navigation_rules() {
  const out = [];
  const check = (name, ok) => out.push((ok ? "ok " : "NG ") + name);
  const routes = ["/muse/:handle/reserve", "/muse/:handle/reserve/course", "/me"];
  const here = new URL("https://www.example/muse/aoi/reserve");
  check("route param", matches("/muse/:handle/reserve", "/muse/aoi/reserve"));
  check("route empty param", !matches("/muse/:handle/reserve", "/muse//reserve"));
  check("route hyphen", matches("/for_stores/api", "/for-stores/api"));
  check("routed link", accept(navigate("/muse/aoi/reserve/course?slot=1"), routes, here)?.href === "https://www.example/muse/aoi/reserve/course?slot=1");
  check("unrouted link", accept(navigate("/search"), routes, here) === null);
  check("not interceptable", accept(navigate("/me", { canIntercept: false }), routes, here) === null);
  check("script navigation", accept(navigate("/me", { userInitiated: false }), routes, here) === null);
  check("other origin", accept(navigate("https://evil.example/me"), routes, here) === null);
  check("hash only", accept(navigate("/muse/aoi/reserve#a", { hashChange: true }), routes, here) === null);
  check("prevented", accept(navigate("/me", { defaultPrevented: true }), routes, here) === null);
  check("from unrouted page", accept(navigate("/me"), routes, new URL("https://www.example/search")) === null);
  const client = { src: "/_yumemi/client.mjs", type: "module" };
  check("swappable", swappable(fakeDoc({ scripts: [client] })));
  check("inline script falls back", !swappable(fakeDoc({ scripts: [client, {}] })));
  // Runtime navigations (`GoTo` and reload lists) are accepted when tagged via `event.info`.
  check("runtime go marked", accept(navigate("/me", { userInitiated: false, info: { yumemi: "go" } }), routes, here)?.pathname === "/me");
  // Links with a `download` attribute perform a full page load.
  check("download", accept(navigate("/me", { downloadRequest: "me.txt" }), routes, here) === null);
  // POST forms are handled by the browser; GET forms behave like links.
  check("post form", accept(navigate("/me", { formData: {} }), routes, here) === null);
  // Back/forward traversals are intercepted even when not user-initiated; reloads only when marked by `reload()`.
  check("traverse", accept(navigate("/me", { navigationType: "traverse", userInitiated: false, destination: { url: "https://www.example/me", sameDocument: true } }), routes, here)?.pathname === "/me");
  check("reload marked", accept(navigate("/muse/aoi/reserve", { navigationType: "reload", userInitiated: false, info: { yumemi: "reload" } }), routes, here)?.pathname === "/muse/aoi/reserve");
  check("reload unmarked", accept(navigate("/muse/aoi/reserve", { navigationType: "reload" }), routes, here) === null);
  return out.join("\n");
}

// Ensures no mutating SQL shape is misclassified as read-only while typical read queries remain retryable.
export function read_classification() {
  return node(`
import { readOnly } from ${retry};
const writes = {
  "unqualified user fn": "SELECT do_write($1)",
  "set-returning user fn in FROM": "SELECT * FROM bump_counter($1)",
  "SELECT INTO": "SELECT * INTO app.snapshot FROM app.muse",
  "literal -- hides CTE UPDATE": "WITH a AS (SELECT '--' AS x), b AS (UPDATE app.muse SET phase='x' RETURNING id) SELECT * FROM b",
  "E-string hides CTE UPDATE": "WITH a AS (SELECT E'\\\\'' AS x), b AS (UPDATE t SET y=1 RETURNING *) SELECT * FROM b",
  "comment quote hides UPDATE": "WITH a AS (SELECT 1 /* ' */), b AS (UPDATE t SET y=1 RETURNING *) SELECT * FROM b",
  "quoted schema call": 'SELECT * FROM "framework"."insert_x"($1)',
  "quoted fn": 'SELECT "do_write"($1)',
  "schema call": "SELECT * FROM framework.insert_links_guarded($1)",
  "FOR NO KEY UPDATE": "SELECT * FROM t FOR NO KEY UPDATE",
  "FOR SHARE": "SELECT * FROM t FOR SHARE",
  "advisory lock": "SELECT pg_try_advisory_lock(1)",
  "nextval": "SELECT nextval('s')",
  "two statements": "SELECT 1; DELETE FROM t",
};
const reads = {
  "plain": "SELECT id, name FROM app.muse WHERE handle = $1",
  "jsonb": "SELECT to_jsonb(m) FROM jsonb_array_elements_text($1::jsonb) WITH ORDINALITY AS keys(value,ord) JOIN app.muse m ON m.id = keys.value::uuid",
  "aggregate": "WITH x AS MATERIALIZED (SELECT count(*) FILTER (WHERE a) AS n FROM t) SELECT coalesce(max(n), 0) FROM x",
  "percentile": "SELECT percentile_cont(0.5) WITHIN GROUP (ORDER BY ms) FROM generate_series(1, 3) AS g(ms)",
  "literal words": "SELECT 'update; insert into' AS x, $$delete$$ AS y -- drop table\\n FROM t",
  "cast": "SELECT $1::numeric(10,2), CAST($2 AS varchar(20))",
  "vector": "SELECT id FROM app.article c ORDER BY c.embedding OPERATOR(public.<=>) $1::public.vector LIMIT 5",
};
for (const [name, sql] of Object.entries(writes)) console.log((readOnly(sql) ? "NG write read as read " : "ok write ") + name);
for (const [name, sql] of Object.entries(reads)) console.log((readOnly(sql) ? "ok read " : "NG read counted as write ") + name);
`);
}

// Gate `after_response`: inject only the pageview `<meta>` tag into `<head>` for both full loads and navigation fetches
// (no inline script; reporting is performed solely by `client.mjs`).
export function gate_marks_navigation_fetch(text) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "yumemi-gate-"));
  const genDir = path.join(dir, "gen");
  fs.mkdirSync(genDir, { recursive: true });
  fs.copyFileSync(path.resolve("build/dev/javascript/prelude.mjs"), path.join(dir, "gleam.mjs"));
  fs.writeFileSync(path.join(genDir, "gate.mjs"), text);
  fs.writeFileSync(
    path.join(genDir, "route.mjs"),
    'import { List$Empty, List$NonEmpty } from "../gleam.mjs";\nexport const routes = [{path: "/search"}, {path: "/muse/:handle"}, {path: "/me"}].reduceRight((acc, item) => List$NonEmpty(item, acc), List$Empty());\n',
  );
  const out = node(`
import { serve } from ${JSON.stringify(path.join(genDir, "gate.mjs"))};
const html = "<!doctype html><html><head><title>t</title></head><body><main>x</main></body></html>";
const env = (adult) => ({ APP: { fetch: async () => new Response(JSON.stringify({ declared: adult ? { adult: true } : {}, anonymous: false, subject: null }), { status: 200 }) } });
const app = serve(async () => new Response(html, { status: 200, headers: { "content-type": "text/html; charset=utf-8" } }));
const get = async (p, adult, nav) => {
  const r = await app.fetch(new Request("https://www.example" + p, { headers: nav ? { "x-yumemi-navigate": "1" } : {} }), env(adult));
  return { body: await r.text(), csp: r.headers.get("content-security-policy") };
};
const check = (name, ok) => console.log((ok ? "ok " : "NG ") + name);
const load = await get("/search", true, false);
check("load gets mark in head, no script", load.body.includes('<meta name="yumemi-pageview"></head>') && !load.body.includes("<script"));
const nav = await get("/search", true, true);
check("navigate gets the same mark", nav.body === load.body);
const minor = await get("/search", false, true);
check("no declaration no mark", !minor.body.includes("yumemi-pageview") && !minor.body.includes("<script"));
const other = await get("/me", true, true);
check("not counted page no mark", !other.body.includes("yumemi-pageview"));
`);
  fs.rmSync(dir, { recursive: true, force: true });
  return out;
}
