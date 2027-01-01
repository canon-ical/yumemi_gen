// Tests rate-limit quotas (`quotas`), the counter statement (`framework/counter_take`), and Lambda `limit`.
// Invoked by `yumemi_016_b6_test_ffi.mjs` as `node test/yumemi_016_b6_check.mjs <which>`, printing one ok / NG line per check.
// Uses a fake `run` implementing `framework/counter_take` keyed by (name, key, window_start).
// `party`: counts by session party key; requests over the limit return 429 `quota_exceeded` (with `quota` and `reason: exhausted`).
//   Two Services sharing a quota share one counter.
// `browser`: anonymous requests use the browser mark key and limit. Missing party and mark (`reason: unidentified`) or limit 0
//   (`reason: exhausted`) return 429 without incrementing.
// `day`: calendar-day windows reset at midnight in `zone` (Asia/Tokyo boundary, UTC, and DST transitions).
// `order`: counting runs before the Service, outside its transaction. 5xx errors refund 1 count; business errors (4xx) do not.
//   Idempotent retries after a 5xx are not double-counted; replays and 400 decode errors are not counted.
//   Services outside quotas and specs without `quotas` emit no counter statements.
// `lambda`: Lambda `limit` calls `count` on a 1-minute window; missing `count` throws.
//   API key entries count only after resolving a valid key (unknown keys return 401 without counting).
// `sweep`: removes counter windows that started more than 2 days ago.
const out = [];
const check = (name, ok, detail) => out.push((ok ? "ok " : "NG ") + name + (ok ? "" : " " + JSON.stringify(detail)));

const { Result$isOk, Result$Error$0 } = await import("../build/dev/javascript/yumemi/gleam.mjs");
const { Outcome$Fail } = await import("../build/dev/javascript/yumemi/yumemi/step.mjs");
const { http } = await import("../build/dev/javascript/yumemi/yumemi/server/http.mjs");
const { target } = await import("../build/dev/javascript/yumemi/yumemi/server/target.mjs");
const { dayStart, minuteStart, takeCount } = await import("../build/dev/javascript/yumemi/yumemi/server/counter.mjs");
const { sweepCounters, counterRetentionDays } = await import("../build/dev/javascript/yumemi/yumemi/server/cron.mjs");
const { lambda } = await import("../build/dev/javascript/yumemi/yumemi/server/target/lambda.mjs");

const Args$Args = (...fields) => ({ fields });
const c = {
  tag: (value) => value?.tag ?? (typeof value === "string" ? value : undefined), toList: (items) => items,
  checked: (value) => value, scalar: {}, parse: (_scalar, value) => value, encode: (value) => value ?? null,
};
const allow = [{ who: { tag: "anyone" }, at: { tag: "any_phase" }, owner: { tag: "no_owner" } }];
const record = (name, method, effect) => ({
  name, method, path: "/api/" + name, args: method === "GET" ? [] : [["title", ["text"]]],
  module: { Args$Args, effect: { tag: effect }, service: { allow }, requires: [] },
});
const list = record("note_list", "GET", "read");
const read = record("note_read", "GET", "read");
const create = record("note_create", "POST", "write");
const edit = record("note_edit", "POST", "write");
const entry = { name: "api", prefix: "/api", credential: null };
// Same quota table as fixture `gen/fixtures/quota`.
const quotas = [
  { name: "search", services: ["note_list", "note_read"], party: 3, browser: 2, zone: "Asia/Tokyo" },
  { name: "post", services: ["note_create"], party: 1, browser: 0, zone: "Asia/Tokyo" },
];

const targetWith = () => target({
  after: null, secret: async () => null, vars: (name) => ({ API_HOST: "api.app.test", IDEMPOTENCY_HASH_KEY: undefined })[name],
  outbox: null, limit: async () => true, signal: null, app: null, assets: null,
}, undefined);

// Fake DB counting only `framework/counter_take`, recording event order including Service invocations.
function database() {
  const rows = new Map();
  const events = [];
  const run = async (db, name, params) => {
    events.push({ name, params, db });
    if (name === "framework/counter_take") {
      const [counter, key, window] = params;
      const id = counter + "|" + key + "|" + window;
      const n = (rows.get(id) ?? 0) + 1;
      rows.set(id, n);
      return [{ n }];
    }
    if (name === "framework/counter_give") {
      const [counter, key, window] = params;
      const id = counter + "|" + key + "|" + window;
      if (rows.get(id) > 0) rows.set(id, rows.get(id) - 1);
      return [];
    }
    return [];
  };
  return { rows, events, run, takes: () => events.filter((e) => e.name === "framework/counter_take") };
}

function build(dbx, extra = {}, outcome = () => [{ done: true }]) {
  const runtime = {
    run: dbx.run,
    invoke: async (s) => { dbx.events.push({ name: "invoke", service: s.record.name }); return outcome(s); },
    resolveSession: async () => null,
  };
  return http({
    c, registry: [list, read, create, edit], attached: [], hosts: { api: "API_HOST" }, runtime, roles: {}, ports: {},
    accepted: {}, args: {}, modules: {}, phaseGates: {}, quotas, ...extra,
  });
}

async function send(h, { rec = list, party = null, browser = null, at = "2026-11-12T03:00:00.000Z", headers = {}, body = { title: "t" } } = {}) {
  const post = rec.method !== "GET";
  const request = new Request("https://api.app.test" + rec.path, { method: rec.method, headers: { ...(post ? { "content-type": "application/json" } : {}), ...headers }, ...(post ? { body: JSON.stringify(body) } : {}) });
  const s = { request, url: new URL(request.url), target: targetWith(), trace: [], setCookies: [], pathArgs: {}, entry, record: rec,
    hosts: ["api.app.test"], at, db: { marker: "db" }, resolved: party ? { party } : null, browser: browser ? { id: browser, claims: {}, declared: {} } : null };
  for (const stage of [h.decode, h.judge]) {
    const passed = await stage(s);
    if (!Result$isOk(passed)) return { status: Result$Error$0(passed).status, body: null };
  }
  const value = await h.execute(s);
  const text = await value.text();
  return { status: value.status, body: text ? JSON.parse(text) : null };
}
const exceeded = (got, name, reason = "exhausted") => got.status === 429 && got.body?.code === "quota_exceeded" && got.body?.quota === name && got.body?.reason === reason;

async function party() {
  const dbx = database();
  const h = build(dbx);
  const got = [];
  for (let i = 0; i < 3; i++) got.push(await send(h, { party: "p-1", rec: i === 1 ? read : list }));
  check("party: 3 requests under party: 3 pass (note_list and note_read share search)", got.every((g) => g.status === 200), got);
  const fourth = await send(h, { party: "p-1" });
  check("party: the 4th is 429 quota_exceeded with quota search", exceeded(fourth, "search"), fourth);
  const takes = dbx.takes();
  check("party: counted under quota:search with key p:<party> and the Tokyo day", takes.length === 4 && takes.every((t) => t.params[0] === "quota:search" && t.params[1] === "p:p-1" && t.params[2] === "2026-11-11T15:00:00.000Z"), takes.map((t) => t.params));
  check("party: the 4th did not run the Service", dbx.events.filter((e) => e.name === "invoke").length === 3, dbx.events);
  const other = await send(h, { party: "p-2" });
  check("party: another party has its own count", other.status === 200, other);
  const withBrowser = await send(h, { party: "p-1", browser: "a".repeat(32) });
  check("party: a session party is counted by party even with a browser mark", exceeded(withBrowser, "search"), withBrowser);
}

async function browser() {
  const dbx = database();
  const h = build(dbx);
  const id = "b".repeat(32);
  const a = await send(h, { browser: id });
  const b = await send(h, { browser: id });
  const third = await send(h, { browser: id });
  check("browser: browser: 2 lets 2 through and the 3rd is 429", a.status === 200 && b.status === 200 && exceeded(third, "search"), [a, b, third]);
  check("browser: keyed b:<id>", dbx.takes().every((t) => t.params[1] === "b:" + id), dbx.takes().map((t) => t.params));
  const before = dbx.takes().length;
  const none = await send(h, {});
  check("browser: no party and no browser mark is 429 reason unidentified without a count", exceeded(none, "search", "unidentified") && dbx.takes().length === before, none);
  const zero = await send(h, { rec: create, browser: id });
  check("browser: browser: 0 (post) is 429 reason exhausted without a count", exceeded(zero, "post") && dbx.takes().length === before, zero);
  const first = await send(h, { rec: create, party: "p-1" });
  const second = await send(h, { rec: create, party: "p-1" });
  check("browser: party: 1 (post) lets 1 write through", first.status === 200 && exceeded(second, "post"), [first, second]);
}

async function day() {
  // JST 23:59:59.999 and the following 00:00:00.000.
  const late = Date.parse("2026-11-12T14:59:59.999Z");
  const next = Date.parse("2026-11-12T15:00:00.000Z");
  check("day: Asia/Tokyo 23:59:59.999 is the 12th's window", dayStart(late, "Asia/Tokyo") === "2026-11-11T15:00:00.000Z", dayStart(late, "Asia/Tokyo"));
  check("day: Asia/Tokyo 00:00 is the 13th's window", dayStart(next, "Asia/Tokyo") === "2026-11-12T15:00:00.000Z", dayStart(next, "Asia/Tokyo"));
  check("day: the Tokyo day is not the UTC day", dayStart(late, "UTC") === "2026-11-12T00:00:00.000Z" && dayStart(Date.parse("2026-11-12T00:30:00Z"), "Asia/Tokyo") === "2026-11-11T15:00:00.000Z");
  // DST timezone: America/New_York on 2026-03-08 (spring forward at 02:00) and 11-01 (fall back at 02:00).
  check("day: New York before and after the spring change keeps the local midnight", dayStart(Date.parse("2026-03-08T12:00:00Z"), "America/New_York") === "2026-03-08T05:00:00.000Z" && dayStart(Date.parse("2026-03-09T03:59:00Z"), "America/New_York") === "2026-03-08T05:00:00.000Z" && dayStart(Date.parse("2026-03-09T04:00:00Z"), "America/New_York") === "2026-03-09T04:00:00.000Z");
  check("day: New York on the autumn change day starts at local midnight (EDT)", dayStart(Date.parse("2026-11-01T23:00:00Z"), "America/New_York") === "2026-11-01T04:00:00.000Z" && dayStart(Date.parse("2026-11-02T05:00:00Z"), "America/New_York") === "2026-11-02T05:00:00.000Z");
  const dbx = database();
  const h = build(dbx);
  const at = (ms) => new Date(ms).toISOString();
  const got = [];
  for (let i = 0; i < 3; i++) got.push(await send(h, { party: "p-1", at: at(late - 1000 * i) }));
  const spent = await send(h, { party: "p-1", at: at(late) });
  const fresh = await send(h, { party: "p-1", at: at(next) });
  check("day: spent at 23:59:59.999 JST, counted afresh at 00:00 JST", got.every((g) => g.status === 200) && exceeded(spent, "search") && fresh.status === 200, [got, spent, fresh]);
  check("day: the new day's row is 1", dbx.rows.get("quota:search|p:p-1|2026-11-12T15:00:00.000Z") === 1 && dbx.rows.get("quota:search|p:p-1|2026-11-11T15:00:00.000Z") === 4, [...dbx.rows]);
}

async function order() {
  // Count executes before the Service as a standalone autocommit statement on the same db (outside the transaction).
  let dbx = database();
  let h = build(dbx);
  await send(h, { party: "p-1" });
  check("order: one count, then the Service", JSON.stringify(dbx.events.map((e) => e.name)) === JSON.stringify(["framework/counter_take", "invoke"]) && dbx.events[0].db.marker === "db", dbx.events);
  // Refund 1 count when the Service fails with 5xx so transient errors do not consume the user's daily quota.
  dbx = database();
  h = build(dbx, {}, () => { throw new Error("boom"); });
  // Capture `request.unavailable` logs so the child stderr stays clean.
  const quiet = console.error;
  console.error = () => {};
  let failed;
  try { failed = await send(h, { party: "p-1" }); } finally { console.error = quiet; }
  check("order: a Service failing with 5xx gives its count back (one counter_give after the Service)", failed.status === 503 && dbx.rows.get("quota:search|p:p-1|2026-11-11T15:00:00.000Z") === 0 && JSON.stringify(dbx.events.map((e) => e.name)) === JSON.stringify(["framework/counter_take", "invoke", "framework/counter_give"]) && JSON.stringify(dbx.events[2].params) === JSON.stringify(dbx.events[0].params), [failed, dbx.events]);
  // Also refund on connector failures (503 upstream_unavailable).
  dbx = database();
  h = build(dbx, {}, () => { throw Object.assign(new Error("upstream_unavailable"), { status: 503, connector: "mail" }); });
  const connector = await send(h, { party: "p-1" });
  check("order: a connector failure (503) gives its count back", connector.status === 503 && dbx.rows.get("quota:search|p:p-1|2026-11-11T15:00:00.000Z") === 0, [connector, dbx.events]);
  // Do not refund on business failures (4xx).
  dbx = database();
  h = build(dbx, {}, () => Outcome$Fail("not_found"));
  const business = await send(h, { party: "p-1" });
  check("order: a business failure (4xx) keeps its count", business.status >= 400 && business.status < 500 && dbx.rows.get("quota:search|p:p-1|2026-11-11T15:00:00.000Z") === 1 && !dbx.events.some((e) => e.name === "framework/counter_give"), [business, dbx.events]);
  // A failing refund still returns 503 and logs one line.
  dbx = database();
  const giveDown = async (db, name, params) => { if (name === "framework/counter_give") throw new Error("db down"); return dbx.run(db, name, params); };
  h = build({ ...dbx, run: giveDown }, {}, () => { throw new Error("boom"); });
  const logged = [];
  console.error = (line) => logged.push(line);
  let unreturned;
  try { unreturned = await send(h, { party: "p-1" }); } finally { console.error = quiet; }
  check("order: a failing give back keeps the 503 and logs quota.give_failed", unreturned.status === 503 && logged.some((line) => String(line).includes('"quota.give_failed"')), [unreturned, logged]);
  // Services outside quotas and specs without quotas are never counted.
  dbx = database();
  h = build(dbx);
  const unlisted = await send(h, { rec: edit, party: "p-1" });
  check("order: a Service outside every quota is not counted", unlisted.status === 200 && dbx.takes().length === 0, [unlisted, dbx.events]);
  dbx = database();
  h = build(dbx, { quotas: undefined });
  const plain = await send(h, {});
  check("order: a spec without quotas never counts (no party, no mark still passes)", plain.status === 200 && dbx.takes().length === 0, [plain, dbx.events]);
  // Replays (cached idempotent responses) and decode failures are not counted.
  dbx = database();
  const stored = { request_hash: null, result: null };
  const replayRun = async (db, name, params) => {
    if (name === "framework/idempotency_find") return stored.result ? [stored] : [];
    return dbx.run(db, name, params);
  };
  h = build({ ...dbx, run: replayRun }, {}, (s) => { stored.request_hash = s.idempotency.hash; stored.result = { status: 200, body: { done: true }, headers: {} }; return [{ done: true }]; });
  const key = { "idempotency-key": "k-0123456789abcdef" };
  const keyTarget = target({ after: null, secret: async (n) => (n === "IDEMPOTENCY_HASH_KEY" ? "x".repeat(40) : null), vars: (n) => ({ API_HOST: "api.app.test" })[n], outbox: null, limit: async () => true, signal: null, app: null, assets: null }, undefined);
  const sendKeyed = async () => {
    const request = new Request("https://api.app.test" + create.path, { method: "POST", headers: { "content-type": "application/json", ...key }, body: JSON.stringify({ title: "t" }) });
    const s = { request, url: new URL(request.url), target: keyTarget, trace: [], setCookies: [], pathArgs: {}, entry, record: create, hosts: ["api.app.test"], at: "2026-11-12T03:00:00.000Z", db: {}, resolved: { party: "p-9" }, browser: null };
    for (const stage of [h.decode, h.judge]) { const passed = await stage(s); if (!Result$isOk(passed)) return { status: Result$Error$0(passed).status }; }
    const value = await h.execute(s);
    return { status: value.status, replayed: value.headers.get("idempotency-replayed") };
  };
  const firstKeyed = await sendKeyed();
  const replay = await sendKeyed();
  check("order: a replay of the same Idempotency-Key returns the record without a count (post: party 1)", firstKeyed.status === 200 && replay.status === 200 && dbx.takes().length === 1, [firstKeyed, replay, dbx.takes().length]);
  // Retrying an idempotent request after a 5xx (no record stored) still succeeds for party: 1 and counts once.
  dbx = database();
  stored.request_hash = null;
  stored.result = null;
  let flaky = true;
  h = build({ ...dbx, run: replayRun }, {}, (s) => {
    if (flaky) { flaky = false; throw new Error("boom"); }
    stored.request_hash = s.idempotency.hash; stored.result = { status: 200, body: { done: true }, headers: {} }; return [{ done: true }];
  });
  console.error = () => {};
  let broken;
  try { broken = await sendKeyed(); } finally { console.error = quiet; }
  const retried = await sendKeyed();
  const again = await sendKeyed();
  const postRow = "quota:post|p:p-9|2026-11-11T15:00:00.000Z";
  check("order: a keyed request that failed with 5xx and is resent with the same key counts once (post: party 1 passes)", broken.status === 503 && retried.status === 200 && again.status === 200 && again.replayed === "true" && dbx.rows.get(postRow) === 1 && dbx.takes().length === 2, [broken, retried, again, dbx.rows.get(postRow), dbx.takes().length]);
  dbx = database();
  h = build(dbx);
  const bad = await send(h, { rec: create, party: "p-1", body: { title: 1 } });
  check("order: a request refused in decode (400) is not counted", bad.status === 400 && dbx.takes().length === 0, [bad, dbx.events]);
}

async function lambdaLimit() {
  let now = Date.parse("2026-11-12T03:00:59.000Z");
  const seen = [];
  const rows = new Map();
  const count = async (env, name, key, window) => {
    seen.push({ env, name, key, window });
    const id = name + "|" + key + "|" + window;
    rows.set(id, (rows.get(id) ?? 0) + 1);
    return rows.get(id);
  };
  let t;
  const app = { fetch: async (_request, target) => { t = target; return new Response(""); }, deliver: async () => ({ retry: [] }), scheduled: async () => {} };
  // Only trust x-forwarded-host when the CloudFront origin secret header matches (otherwise the shell returns 403).
  const event = { version: "2.0", routeKey: "$default", rawPath: "/api/notes", rawQueryString: "", headers: { host: "fn.lambda-url.test", "x-forwarded-host": "api.app.test", "x-yumemi-origin-secret": "origin-secret-0123456789" }, requestContext: { http: { method: "GET", path: "/api/notes", protocol: "HTTP/1.1", sourceIp: "203.0.113.1" }, domainName: "fn.lambda-url.test" }, isBase64Encoded: false };
  const env = { DATABASE_URL: "postgres://x", YUMEMI_ORIGIN_SECRET: "origin-secret-0123456789" };
  await lambda(app, { env, now: () => now, count, awslambda: null, log: () => {} })(event, {});
  const results = [];
  for (let i = 0; i < 3; i++) results.push(await t.limit("api_key", "digest-1", 2));
  check("lambda: perMinute 2 lets 2 through in one minute, the 3rd is over", JSON.stringify(results) === "[true,true,false]", results);
  check("lambda: counted as limit:api_key with the minute window and the x.env copy", seen.every((x) => x.name === "limit:api_key" && x.key === "digest-1" && x.window === "2026-11-12T03:00:00.000Z" && x.env.DATABASE_URL === "postgres://x"), seen);
  now = Date.parse("2026-11-12T03:01:00.000Z");
  const nextMinute = await t.limit("api_key", "digest-1", 2);
  check("lambda: the next minute counts afresh", nextMinute === true && seen.at(-1).window === "2026-11-12T03:01:00.000Z", seen.at(-1));
  check("lambda: minuteStart drops seconds", minuteStart(Date.parse("2026-11-12T03:01:59.999Z")) === "2026-11-12T03:01:00.000Z");
  await lambda(app, { env, now: () => now, awslambda: null, log: () => {} })(event, {});
  let thrown = null;
  try { await t.limit("api_key", "digest-1", 2); } catch (error) { thrown = error; }
  check("lambda: without count the limit throws limit_unavailable (503), it does not allow", thrown?.code === "limit_unavailable" && thrown?.status === 503, thrown);
  await lambda(app, { env, now: () => now, count: async () => { throw new Error("db down"); }, awslambda: null, log: () => {} })(event, {});
  thrown = null;
  try { await t.limit("api_key", "digest-1", 2); } catch (error) { thrown = error; }
  check("lambda: a failing count throws (the entry makes it 503 rate_limit)", thrown?.message === "db down", thrown);
  // API key entries count only after resolving a valid key: unknown keys return 401 without inserting rows.
  rows.clear();
  seen.length = 0;
  await lambda(app, { env, now: () => now, count, awslambda: null, log: () => {} })(event, {});
  const keyEntry = { name: "api", prefix: "/api", credential: { tag: "api_key", per_minute: 2 } };
  const hk = http({
    c, registry: [list], attached: [], hosts: { api: "API_HOST" }, roles: {}, ports: {}, accepted: {}, args: {}, modules: {}, phaseGates: {},
    entryCredential: (e) => e.credential, apiKeyPattern: "[a-z0-9_]{8,64}",
    runtime: {
      run: async () => [], invoke: async () => [], resolveSession: async () => null,
      apiKeyHmac: async (_t, raw) => "d:" + raw, resolveApiKey: async (_db, digest) => (digest === "d:key_known_0001" ? { id: "k-1", party: "p-1" } : null),
    },
  });
  const ask = async (raw) => {
    const request = new Request("https://api.app.test/api/note_list", { headers: { authorization: "Bearer " + raw } });
    const s = { request, url: new URL(request.url), target: t, trace: [], setCookies: [], cookies: {}, pathArgs: {}, entry: keyEntry, record: list, hosts: ["api.app.test"], at: new Date(now).toISOString(), db: {} };
    for (const stage of [hk.admit, hk.resolve]) { const passed = await stage(s); if (!Result$isOk(passed)) return Result$Error$0(passed).status; }
    return 200;
  };
  const unknown = [];
  for (let i = 0; i < 5; i++) unknown.push(await ask("key_unknown_000" + i));
  check("lambda: unknown API keys are 401 and never counted (no row however many)", unknown.every((status) => status === 401) && seen.length === 0 && rows.size === 0, [unknown, seen]);
  const knownGot = [];
  for (let i = 0; i < 3; i++) knownGot.push(await ask("key_known_0001"));
  check("lambda: a resolved key is counted as limit:api_key and the 3rd is 429", JSON.stringify(knownGot) === "[200,200,429]" && rows.size === 1 && seen.every((x) => x.name === "limit:api_key" && x.key === "d:key_known_0001"), [knownGot, seen]);
  // takeCount converts the returned n to a number and throws if no row is returned.
  const n = await takeCount({ db: {}, run: async (_db, name, params) => (name === "framework/counter_take" && params.length === 3 ? [{ n: "7" }] : []), name: "limit:x", key: "k", window: "w" });
  let missing = null;
  try { await takeCount({ db: {}, run: async () => [], name: "limit:x", key: "k", window: "w" }); } catch (error) { missing = error; }
  check("lambda: takeCount returns the count and throws on no row", n === 7 && missing !== null, [n, missing?.message]);
}

async function sweep() {
  const calls = [];
  await sweepCounters({ db: { marker: 1 }, run: async (db, name, params) => { calls.push({ db, name, params }); return []; }, at: "2026-11-12T16:00:00.000Z" });
  check("sweep: deletes windows that started more than 2 days before at", counterRetentionDays === 2 && calls.length === 1 && calls[0].name === "framework/counter_sweep" && calls[0].params[0] === "2026-11-10T16:00:00.000Z", calls);
  // The current calendar day window (at most 25 hours old in any timezone) is newer than the cutoff.
  const at = Date.parse("2026-11-12T16:00:00.000Z");
  const cutoff = Date.parse(calls[0].params[0]);
  const zones = ["Pacific/Kiritimati", "Pacific/Pago_Pago", "Asia/Tokyo", "America/New_York", "UTC"];
  check("sweep: the current day's window is newer than the cutoff in every zone", zones.every((zone) => Date.parse(dayStart(at, zone)) > cutoff), zones.map((zone) => dayStart(at, zone)));
}

const which = process.argv[2];
const runs = { party, browser, day, order, lambda: lambdaLimit, sweep };
await runs[which]();
console.log(out.join("\n"));
