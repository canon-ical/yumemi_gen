// Checks `<prefix>/_yumemi/health` (`server/health.mjs`), Workers `handlers` (`worker.mjs`), and runtime import boundaries
// using a fake DB and execution context. Run by `yumemi_016_c2_test_ffi.mjs`
// via `node test/yumemi_016_c2_check.mjs`, printing one ok/NG per line.
//
// 1. health: responds only to GET `<prefix>/_yumemi/health`; returns 200 if `SELECT 1` succeeds, 503 `error` on failure,
//    or 503 `timeout` after 2s. Body contains only `{target, yumemi, input, db}` with no raw DB error text.
// 2. handlers: when `health` is provided, answers before dispatch (opening DB only for health); otherwise keeps legacy behavior.
// 3. Runtime modules (`http`, `runtime`, `outbox`, `cron`, `live`) and `target/env.mjs` never import `target/workers.mjs`,
//    `worker.mjs`, or `cloudflare:workers`.
import path from "node:path";
import { pathToFileURL } from "node:url";
import { registerHooks } from "node:module";

const resolved = [];
registerHooks({
  resolve(specifier, context, next) {
    if (specifier === "cloudflare:workers") {
      resolved.push(specifier);
      return { url: "data:text/javascript,export class DurableObject {} export class WorkerEntrypoint {}", shortCircuit: true };
    }
    const result = next(specifier, context);
    resolved.push(result.url);
    return result;
  },
});

const root = path.resolve(path.dirname(new URL(import.meta.url).pathname), "..");
const built = path.join(root, "build/dev/javascript/yumemi");
const out = [];
const check = (name, ok, detail = "") => out.push(`${ok ? "ok" : "NG"} ${name}${ok || detail === "" ? "" : ` ── ${typeof detail === "string" ? detail : JSON.stringify(detail)}`}`);
const load = (file) => import(pathToFileURL(path.join(built, file)).href);

// -- 3. Import graph (checked first before loading worker.mjs pollutes the graph) --
{
  for (const file of ["http", "runtime", "outbox", "cron", "live"]) await load(`yumemi/server/${file}.mjs`);
  await load("yumemi/server/target/env.mjs");
  await load("yumemi/server/health.mjs");
  const workers = resolved.filter((url) => url === "cloudflare:workers" || /\/server\/(target\/workers|worker)\.mjs$/.test(url));
  check("runtime: http・runtime・outbox・cron・live・target/env・health do not import target/workers.mjs, worker.mjs or cloudflare:workers",
    workers.length === 0 && resolved.some((url) => url.endsWith("/server/target/env.mjs")), workers);
}

const { health } = await load("yumemi/server/health.mjs");
const { handlers } = await load("yumemi/server/worker.mjs");
const build = { yumemi: "0.16.0", input: "f73d0a56be22", targets: ["workers", "lambda"] };
const answer = health({ build, target: "workers", prefixes: ["/api", "/api/admin"] });
const db = (query) => () => ({ query });
const body = async (response) => response && { status: response.status, type: response.headers.get("content-type"), cache: response.headers.get("cache-control"), text: await response.text() };

// ── 1. health ──────────────────────────────────────────────────────────────
{
  const asked = [];
  const ok = await body(await answer(new Request("https://api.test/api/_yumemi/health"), db(async (...args) => { asked.push(args); return [{ "?column?": 1 }]; })));
  check("health: SELECT 1 passes → 200 with {target, yumemi, input, db:'ok'} only, JSON, no-store",
    ok.status === 200 && ok.text === '{"target":"workers","yumemi":"0.16.0","input":"f73d0a56be22","db":"ok"}'
      && ok.type === "application/json; charset=utf-8" && ok.cache === "no-store", ok);
  check("health: the probe is exactly SELECT 1 with no parameters", JSON.stringify(asked) === '[["SELECT 1",[],"framework/health"]]', asked);
  const admin = await body(await answer(new Request("https://admin.test/api/admin/_yumemi/health"), db(async () => [])));
  check("health: every entry's prefix answers", admin.status === 200, admin);

  const failed = await body(await answer(new Request("https://api.test/api/_yumemi/health"), db(async () => { throw new Error("connect postgres://user:secret@db/x refused"); })));
  check("health: a failing SELECT 1 → 503 db:'error', and the failure text (secrets) is not in the body",
    failed.status === 503 && failed.text === '{"target":"workers","yumemi":"0.16.0","input":"f73d0a56be22","db":"error"}' && !failed.text.includes("secret"), failed);
  const thrown = await body(await answer(new Request("https://api.test/api/_yumemi/health"), () => { throw new Error("DATABASE_URL is missing"); }));
  check("health: a DB that cannot even open → 503 db:'error'", thrown.status === 503 && thrown.text.endsWith('"db":"error"}'), thrown);

  // Never-resolving `SELECT 1`: assert the timeout duration passed to the timer rather than wall-clock timing.
  const realSetTimeout = globalThis.setTimeout;
  const cuts = [];
  globalThis.setTimeout = (fn, ms, ...rest) => { cuts.push(ms); return realSetTimeout(fn, ms, ...rest); };
  let slow;
  try {
    slow = await body(await answer(new Request("https://api.test/api/_yumemi/health"), db(() => new Promise(() => {}))));
  } finally {
    globalThis.setTimeout = realSetTimeout;
  }
  check("health: SELECT 1 slower than 2 s is cut at 2 s → 503 db:'timeout'",
    slow.status === 503 && slow.text.endsWith('"db":"timeout"}') && JSON.stringify(cuts) === "[2000]", [slow, cuts]);

  let opened = 0;
  const count = () => { opened++; return { query: async () => [] }; };
  const others = [
    await answer(new Request("https://api.test/api/_yumemi/health", { method: "POST" }), count),
    await answer(new Request("https://api.test/api/_yumemi/health", { method: "HEAD" }), count),
    await answer(new Request("https://api.test/_yumemi/health"), count),
    await answer(new Request("https://api.test/api/_yumemi/health/x"), count),
    await answer(new Request("https://api.test/api/notes"), count),
  ];
  check("health: other methods and other paths are not answered (null) and open no DB", others.every((x) => x === null) && opened === 0, [others, opened]);
  const bare = health({ build: { ...build, targets: ["workers"] }, target: "lambda", prefixes: [""] });
  const rootPrefix = await body(await bare(new Request("https://x.test/_yumemi/health"), db(async () => [])));
  check("health: an empty prefix answers /_yumemi/health, and target is the shell's name",
    rootPrefix.status === 200 && rootPrefix.text === '{"target":"lambda","yumemi":"0.16.0","input":"f73d0a56be22","db":"ok"}', rootPrefix);
}

// ── 2. handlers ────────────────────────────────────────────────────────────
{
  const dispatched = [];
  let opened = 0;
  const parts = (extra) => ({
    dispatch: async (input) => { dispatched.push(new URL(input.request.url).pathname); return new Response("app", { status: 200 }); },
    database: () => { opened++; return { query: async () => [] }; },
    observe: () => {},
    sweep: async () => 0,
    consume: async () => {},
    ...extra,
  });
  const execution = { waitUntil: () => {} };
  const worker = handlers(parts({ health: answer }));
  const h = await worker.fetch(new Request("https://api.test/api/_yumemi/health"), {}, execution);
  check("handlers: health answers before dispatch (dispatch is not called), opening the DB once",
    h.status === 200 && (await h.json()).db === "ok" && dispatched.length === 0 && opened === 1, [h.status, dispatched, opened]);
  const a = await worker.fetch(new Request("https://api.test/api/notes"), {}, execution);
  check("handlers: other requests go to dispatch as before", a.status === 200 && (await a.text()) === "app" && JSON.stringify(dispatched) === '["/api/notes"]', dispatched);
  dispatched.length = 0;
  const plain = handlers(parts({}));
  const p = await plain.fetch(new Request("https://api.test/api/_yumemi/health"), {}, execution);
  check("handlers: without health (an app that declares no targets) the health path goes to dispatch as in 0.15.0",
    p.status === 200 && (await p.text()) === "app" && JSON.stringify(dispatched) === '["/api/_yumemi/health"]', dispatched);
}

console.log(out.join("\n"));
