import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { spawnSync } from "node:child_process";

// Runs an ES module in a child Node process and returns stdout (gleeunit tests are synchronous, so async checks run in a subprocess).
function node(code) {
  const result = spawnSync(process.execPath, ["--input-type=module", "-e", code], {
    cwd: process.cwd(),
    encoding: "utf8",
    timeout: 60000,
  });
  return `${result.stdout}${result.stderr ? `\nSTDERR ${result.stderr}` : ""}`.trim();
}

// Gate RedirectBack (return path inside the face) and FixedKeep (preserve query string).
export function gate_redirect_back(text) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "yumemi-gate-s1-"));
  const genDir = path.join(dir, "gen");
  fs.mkdirSync(genDir, { recursive: true });
  fs.copyFileSync(path.resolve("build/dev/javascript/prelude.mjs"), path.join(dir, "gleam.mjs"));
  fs.writeFileSync(path.join(genDir, "gate.mjs"), text);
  fs.writeFileSync(
    path.join(genDir, "route.mjs"),
    'import { List$Empty, List$NonEmpty } from "../gleam.mjs";\nexport const routes = [{path: "/"}, {path: "/about/external"}, {path: "/me"}, {path: "/me/chats"}, {path: "/search"}, {path: "/:handle/:page"}].reduceRight((acc, item) => List$NonEmpty(item, acc), List$Empty());\n',
  );
  const out = node(`
import { serve } from ${JSON.stringify(path.join(genDir, "gate.mjs"))};
const sessions = {
  anonymous: { anonymous: true, declared: {}, subject: null },
  minor: { anonymous: false, declared: {}, subject: null },
  adult: { anonymous: false, declared: { adult: true }, subject: null },
};
const env = (who) => ({ APP: { fetch: async () => new Response(JSON.stringify(sessions[who]), { status: 200 }) } });
const app = serve(async () => new Response("<!doctype html><html><head></head><body>x</body></html>", { status: 200, headers: { "content-type": "text/html" } }));
const get = async (url, who, nav) => {
  const r = await app.fetch(new Request(url, { headers: nav ? { "x-yumemi-navigate": "1" } : {} }), env(who));
  return { status: r.status, location: r.headers.get("location") };
};
const check = (name, ok, got) => console.log((ok ? "ok " : "NG ") + name + (ok ? "" : " " + JSON.stringify(got)));
const www = "https://www.example";

let r = await get(www + "/me/chats?tab=a b&x=1", "anonymous", false);
check("inside face with encoded path+search", r.status === 302 && r.location === "/?returnTo=" + encodeURIComponent("/me/chats?tab=a%20b&x=1"), r);
r = await get(www + "/me", "anonymous", false);
check("no query", r.status === 302 && r.location === "/?returnTo=%2Fme", r);
r = await get(www + "/me/chats?q=1", "minor", false);
check("location with query joins by &", r.status === 302 && r.location === "/about/external?kind=adult&next=%2Fme%2Fchats%3Fq%3D1", r);
r = await get(www + "/me/chats?tab=a", "anonymous", true);
check("client navigation fetch gets the same 302", r.status === 302 && r.location === "/?returnTo=%2Fme%2Fchats%3Ftab%3Da", r);
// 面の外:path が // で始まる要求(https://www.example//evil.example)は戻り先にしない(open redirect にしない)
r = await get(www + "//evil.example", "anonymous", false);
check("outside face drops param", r.status === 302 && r.location === "/", r);
r = await get(www + "/me", "adult", false);
check("passes when signed-in adult", r.status === 200, r);
r = await get(www + "/search?x=1&y=%2F#frag", "adult", false);
check("FixedKeep keeps query", r.status === 302 && r.location === "/me/chats?x=1&y=%2F", r);
r = await get(www + "/search", "adult", true);
check("FixedKeep without query", r.status === 302 && r.location === "/me/chats", r);
r = await get(www + "/about/external?x=1", "adult", false);
check("Fixed drops query (unchanged)", r.status === 302 && r.location === "/search", r);
r = await get(www + "/search?x=1", "anonymous", false);
check("FixedKeep only when signed-in", r.status === 200, r);
`);
  fs.rmSync(dir, { recursive: true, force: true });
  return out;
}

// Copies a fixture directory for tests (e.g. removing root.sql or adding an entry).
export function copy_app(from) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "yumemi-s1-app-"));
  const skip = (source) => !/[\\/](build|node_modules)$/.test(source);
  const dir = path.join(root, path.basename(from));
  fs.cpSync(from, dir, { recursive: true, filter: skip });
  // Fixtures read static docs from the sibling docs/ directory.
  const docs = path.join(path.dirname(from), "docs");
  if (fs.existsSync(docs)) fs.cpSync(docs, path.join(root, "docs"), { recursive: true, filter: skip });
  fs.writeFileSync(path.join(root, ".fixture"), from);
  return dir;
}

export function remove_app(dir) {
  fs.rmSync(path.dirname(dir), { recursive: true, force: true });
}

export function remove(dir, file) {
  fs.rmSync(path.join(dir, file));
}

// The tests were written against the constructor form (`Http(...)`, `pub const faces = ...`) of the fixtures. The fixtures
// now use the builder form of `yumemi` 1.0, so an edit whose text is not in the builder form is applied to the constructor
// form of that file (`test/fixtures_legacy/<fixture>/<file>.txt`): the generator still reads the constructor form.
const switched = new Set();

export function edit(dir, file, from, to) {
  const target = path.join(dir, file);
  let text = fs.readFileSync(target, "utf8");
  if (!switched.has(target)) {
    // the first edit of a file starts from its constructor form, when one is kept
    switched.add(target);
    const marker = path.join(path.dirname(dir), ".fixture");
    const fixture = fs.existsSync(marker) ? path.relative("gen/fixtures", fs.readFileSync(marker, "utf8")) : null;
    const legacy = fixture === null ? null : path.join("test/fixtures_legacy", fixture, file + ".txt");
    // only a file nobody has touched yet (a test that appended to the file keeps its text)
    const untouched = fixture !== null && fs.existsSync(path.join("gen/fixtures", fixture, file)) && fs.readFileSync(path.join("gen/fixtures", fixture, file), "utf8") === text;
    if (untouched && legacy !== null && fs.existsSync(legacy)) {
      const old = fs.readFileSync(legacy, "utf8");
      if (old.includes(from)) text = old;
    }
  }
  if (!text.includes(from)) return false;
  fs.writeFileSync(target, text.replace(from, to));
  return true;
}

// Checks entry restrictions (`entries` / `entry`) in `yumemi/server/http.mjs` subject stage.
export function entries_check() {
  const http = JSON.stringify(path.resolve("build/dev/javascript/yumemi/yumemi/server/http.mjs"));
  const gleam = JSON.stringify(path.resolve("build/dev/javascript/yumemi/gleam.mjs"));
  return node(`
import { http } from ${http};
import { Result$isOk, Result$Error$0 } from ${gleam};
const c = { tag: (value) => value };
const h = http({ c, registry: [], attached: [], hosts: {}, runtime: {}, roles: {} });
const run = async (record, entry) => {
  const out = await h.subject({ trace: [], setCookies: [], env: {}, record, entry: { name: entry, subject: "any_subject" }, resolved: null });
  return Result$isOk(out) ? 200 : Result$Error$0(out).status;
};
const check = (name, ok, got) => console.log((ok ? "ok " : "NG ") + name + (ok ? "" : " " + got));
let got = await run({ name: "course_add", module: {}, entries: ["console", "admin"] }, "www");
check("outside entries is 403", got === 403, got);
got = await run({ name: "course_add", module: {}, entries: ["console", "admin"] }, "admin");
check("inside entries passes", got === 200, got);
got = await run({ name: "course_add", module: {}, entries: ["console", "admin"] }, "console");
check("other inside entry passes", got === 200, got);
got = await run({ name: "feed", module: {} }, "www");
check("every face passes", got === 200, got);
got = await run({ name: "only", module: {}, entry: "admin" }, "www");
check("one face entry is 403 outside", got === 403, got);
got = await run({ name: "only", module: {}, entry: "admin" }, "admin");
check("one face entry passes inside", got === 200, got);
`);
}

// A copy of a fixture (`gen/fixtures/<name>`) in the constructor form the tests were written against: the copy of
// `copy_app` with the files of `test/fixtures_legacy/<name>` laid over it. One copy per process.
const legacyCopies = new Map();
export function legacy_fixture(name) {
  if (legacyCopies.has(name)) return legacyCopies.get(name);
  const dir = copy_app(path.join("gen/fixtures", name));
  const overlay = (from, to) => {
    for (const entry of fs.readdirSync(from, { withFileTypes: true })) {
      const source = path.join(from, entry.name);
      if (entry.isDirectory()) overlay(source, path.join(to, entry.name));
      else if (entry.name.endsWith(".gleam.txt")) fs.copyFileSync(source, path.join(to, entry.name.slice(0, -4)));
    }
  };
  const legacy = path.join("test/fixtures_legacy", name);
  if (fs.existsSync(legacy)) overlay(legacy, dir);
  legacyCopies.set(name, dir);
  return dir;
}
