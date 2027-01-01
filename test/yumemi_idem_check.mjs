// Tests idempotency keys in a child Node process. Invoked by `yumemi_idem_test_ffi.mjs` as
// `node test/yumemi_idem_check.mjs <which>`, printing one ok / NG line per check.
// `server`: runs http execute and runtime with a transactional mock DB (unique constraint, drop-after-commit, concurrent race).
// `client`: runs interactive form submission with a fake DOM (key generation/retention/reset, keeping inputs on 503, reusing uploaded files).
// `purge`: checks cron retention defaults and env override.
const out = [];
const check = (name, ok, detail) => out.push((ok ? "ok " : "NG ") + name + (ok ? "" : " " + JSON.stringify(detail)));

// ── server ────────────────────────────────────────────────────────────────
async function server() {
  const { http } = await import("../build/dev/javascript/yumemi/yumemi/server/http.mjs");
  const { runtime } = await import("../build/dev/javascript/yumemi/yumemi/server/runtime.mjs");
  const step = await import("../build/dev/javascript/yumemi/yumemi/step.mjs");
  const verb = await import("../build/dev/javascript/yumemi/yumemi/verb.mjs");

  // Mock DB: transactions apply to a snapshot and commit atomically (any error rolls everything back).
  const data = { notes: [], rejects: [], idem: new Map(), audit: 0 };
  const log = [];
  // Number of times `verb/create_flaky` throws a unique constraint error (simulating retry via `db_error` hook).
  let flaky = 0;
  const clone = (d) => ({ notes: [...d.notes], rejects: [...d.rejects], idem: new Map(d.idem), audit: d.audit });
  const unique = () => Object.assign(new Error('duplicate key value violates unique constraint "idempotency_pkey"'), { code: "23505", constraint: "idempotency_pkey" });
  function exec(d, key, params) {
    switch (key) {
      case "framework/idempotency_find": {
        const row = d.idem.get(params[0] + "\u0000" + params[1]);
        // Drivers decode jsonb columns into JS values.
        return row ? [{ request_hash: row.request_hash, result: JSON.parse(row.result) }] : [];
      }
      case "framework/idempotency_record":
        if (d.idem.has(params[0] + "\u0000" + params[1])) throw unique();
        d.idem.set(params[0] + "\u0000" + params[1], { request_hash: params[2], result: params[3], created_at: params[4] });
        return [];
      case "framework/idempotency_repair": {
        const row = d.idem.get(params[0] + "\u0000" + params[1]);
        if (row) row.result = params[2];
        return [];
      }
      case "verb/create_note": d.notes.push({ id: params[0], title: params[1] }); return [{ id: params[0], title: params[1] }];
      case "verb/create_flaky":
        if (flaky-- > 0) throw Object.assign(new Error("duplicate key"), { code: "23505", constraint: "note_title_key" });
        d.notes.push({ id: params[0], title: params[1] }); return [{ id: params[0], title: params[1] }];
      case "verb/create_ordered": {
        const order = d.notes.length + 1;
        d.notes.push({ id: params[0], title: params[1], order });
        return [{ id: params[0], title: params[1], order }];
      }
      // Mirrors generated `create_<entity>_idempotency_order`: replaces placeholder ($3) in the recorded body with the row's order.
      case "verb/create_ordered_idempotency_order": {
        const row = d.idem.get(params[0] + "\u0000" + params[1]);
        const note = d.notes.find((x) => x.id === params[3]);
        if (row) { const result = JSON.parse(row.result); result.body = result.body.split(params[2]).join(note ? String(note.order) : params[4]); row.result = JSON.stringify(result); }
        return [];
      }
      case "verb/reject_note": d.rejects.push(params[0]); return [];
      case "framework/audit": d.audit++; return [];
    }
    throw new Error("unknown key " + key);
  }
  const outage = () => Object.assign(new Error("Server error (HTTP status 503): dleam: database unavailable"), { connector: "neon", status: 503 });
  // mode.drop: commits the transaction then drops the response (503) and fails subsequent queries on that request.
  // mode.hold: delays the first transaction until the second transaction commits (simulating two concurrent requests).
  function database(mode = {}) {
    let down = false;
    return {
      async query(text, params, key) {
        log.push(key);
        if (down) throw outage();
        return exec(data, key, params);
      },
      async transaction(operations) {
        log.push("tx:" + operations.map((x) => x.key).join(","));
        if (down) throw outage();
        if (mode.hold) await mode.hold();
        const draft = clone(data);
        let results;
        try { results = operations.map((x) => exec(draft, x.key, x.params)); }
        finally { mode.after?.(); }
        Object.assign(data, draft);
        if (mode.drop) { down = true; throw outage(); }
        return results;
      },
    };
  }

  const NoteCreated$NoteCreated = (id, title, order) => (order !== undefined ? { id, title, order } : { id, title });
  const Root$Root = (at, seed) => ({ at, seed });
  const Args$Args = (title) => ({ title });
  const tagged = (tag) => ({ tag });
  const c = {
    tag: (value) => value?.tag,
    encode: (value) => (value && typeof value === "object" ? JSON.parse(JSON.stringify(value)) : value ?? null),
    parse: (_scalar, value) => value, text: (value) => value, checked: (value) => value,
    time: { datetime: (value) => value }, party: { parse: (value) => value },
  };
  const SQL = Object.fromEntries(["framework/idempotency_find", "framework/idempotency_record", "framework/idempotency_repair", "verb/create_note", "verb/create_flaky", "verb/create_ordered", "verb/create_ordered_idempotency_order", "verb/reject_note", "framework/audit"].map((key) => [key, "-- " + key]));
  const create = (name, key) => ({ key, params: [["id"], ["f", "title", null]], created: name === "ordered" ? ["note", "NoteCreated", ["id", "title", "=order"], "note_id", key + "_idempotency_order"] : ["note", "NoteCreated", ["id", "title"], "note_id"] });
  const stage = (name, input) => verb.staged((ctx) => ctx.stage(name, input));
  const logic = (verbName) => (_actor, _root, args) => {
    if (args.title === "") return step.fail(tagged("empty_title"));
    if (args.title === "reject") return step.reject(stage("reject_note", { title: args.title }), tagged("rejected"));
    return step.apply(stage(verbName, { title: args.title }), (created) => step.done(created));
  };
  const service = (name, effect, verbName) => ({ name, module: { effect: tagged(effect), service: { allow: [] }, Args$Args, logic: logic(verbName) }, root: { Root$Root } });
  const records = {
    note_create: service("note_create", "write", "create_note"),
    note_ordered: service("note_ordered", "write", "create_ordered"),
    note_flaky: service("note_flaky", "write", "create_flaky"),
    note_peek: service("note_peek", "read", "create_note"),
  };
  const rt = runtime({
    SQL, c, roots: {}, actors: {}, manualVerbs: { names: new Set() }, connectors: {}, connectorNames: {}, folds: {}, enqueues: {},
    boundaries: new Set(), relationDecoders: {}, phaseModules: {}, encoders: {}, carried: {}, reads: {}, subjects: [],
    verbs: { create_note: create("note", "verb/create_note"), create_flaky: create("note", "verb/create_flaky"), create_ordered: create("ordered", "verb/create_ordered"),
      reject_note: { key: "verb/reject_note", params: [["f", "title", null]] } },
    drafts: { note: { NoteCreated$NoteCreated } },
  });
  // App `db_error` hook: retries a write that lost a race on a business unique constraint within the same request.
  const hooks = {
    async db_error(s, error, x) {
      if (error.constraint !== "note_title_key") return undefined;
      return x.outcomeResponse(s, await x.invoke({ ...s, trace: [...s.trace] }));
    },
  };
  const h = http({ c, registry: [], attached: [], hosts: {}, runtime: rt, roles: {}, ports: {}, accepted: {}, args: {}, hooks });

  // `request_hash` HMAC keys. Default env holds only the current key.
  const KEY_A = "test-hash-key-A-0123456789abcdef0123456789";
  const KEY_B = "test-hash-key-B-fedcba9876543210fedcba9876";
  const keyed = { IDEMPOTENCY_HASH_KEY: KEY_A };
  const logged = [];
  const consoleError = console.error;
  console.error = (...args) => logged.push(args.map(String).join(" "));
  let seeds = 0;
  async function post({ service = "note_create", title, key, party = "party-a", db = database(), env = keyed }) {
    const headers = new Headers({ "content-type": "application/json" });
    if (key !== undefined) headers.set("idempotency-key", key);
    const request = new Request("https://api.test/api/notes", { method: "POST", headers, body: JSON.stringify({ title }) });
    const record = records[service];
    const s = { request, env, db, trace: [], setCookies: [], record, args: Args$Args(title), rawArgs: { title },
      resolved: party ? { party } : null, clauses: [], at: "2026-10-13T00:00:00.000Z", seed: "seed-" + ++seeds };
    const response = await h.execute(s);
    return { status: response.status, body: await response.text(), replayed: response.headers.get("idempotency-replayed") === "true" };
  }
  const rows = () => data.notes.length;
  const reset = () => { data.notes.length = 0; data.rejects.length = 0; data.idem.clear(); data.audit = 0; log.length = 0; };

  // (a) Same key, same body twice: one row created, identical replayed response.
  const first = await post({ title: "hello", key: "k-1" });
  const tx = log.find((x) => x.startsWith("tx:"));
  check("a: the record goes first in the write's transaction", tx?.startsWith("tx:framework/idempotency_record,verb/create_note,"), tx);
  const second = await post({ title: "hello", key: "k-1" });
  check("a: the first answers 200 with the created note", first.status === 200 && JSON.parse(first.body).title === "hello", first);
  check("a: the second answers the same status and body", second.status === first.status && second.body === first.body, [first, second]);
  check("a: the second is marked replayed, the first is not", second.replayed && !first.replayed, [first.replayed, second.replayed]);
  check("a: one row", rows() === 1, data.notes);
  check("a: the second ran no transaction", log.filter((x) => x.startsWith("tx:")).length === 1, log);
  const stored = JSON.parse([...data.idem.values()][0].result);
  check("a: the record holds the response's status and body only", JSON.stringify(Object.keys(stored).sort()) === '["body","status","type"]' && stored.body === first.body, stored);

  // (b) Same key, different body: 409 conflict, no new row.
  const other = await post({ title: "changed", key: "k-1" });
  check("b: same key, other body: 409 idempotency_conflict", other.status === 409 && JSON.parse(other.body).code === "idempotency_conflict", other);
  check("b: no new row", rows() === 1, data.notes);

  // (c) Without a key: unchanged behavior (two rows, no idempotency reads/writes).
  reset();
  await post({ title: "plain" });
  await post({ title: "plain" });
  check("c: without a key two posts make two rows", rows() === 2, data.notes);
  check("c: without a key nothing reads or writes the idempotency table", !log.some((x) => x.includes("idempotency")), log);

  // (d) Dropped response after commit (503): retry returns the single committed row.
  reset();
  const lost = await post({ title: "lost", key: "k-lost", db: database({ drop: true }) });
  check("d: the lost response is 503 upstream_unavailable", lost.status === 503 && JSON.parse(lost.body).code === "upstream_unavailable", lost);
  check("d: the write did commit", rows() === 1, data.notes);
  const retry = await post({ title: "lost", key: "k-lost" });
  check("d: the retry answers 200 with the committed note", retry.status === 200 && JSON.parse(retry.body).id === data.notes[0].id && retry.replayed, retry);
  check("d: still one row", rows() === 1, data.notes);

  // Two concurrent requests: hold the first transaction until the second commits; the first hits the unique constraint and replays.
  reset();
  let release;
  const held = new Promise((resolve) => { release = resolve; });
  const slow = post({ title: "race", key: "k-race", db: database({ hold: () => held }) });
  await new Promise((resolve) => setTimeout(resolve, 0));
  const fast = await post({ title: "race", key: "k-race", db: database({ after: () => release() }) });
  const late = await slow;
  const raced = log.filter((x) => x.startsWith("tx:framework/idempotency_record")).length;
  check("race: both ran their transaction, the held one fell on the unique key and read again", raced === 2 && log.at(-1) === "framework/idempotency_find", log);
  check("race: one row", rows() === 1, data.notes);
  check("race: both answer 200 with the same body", fast.status === 200 && late.status === 200 && late.body === fast.body && late.replayed, [fast, late]);

  // Scoped by party: another party sending the same key does not receive the first party's record.
  reset();
  const mine = await post({ title: "mine", key: "k-shared", party: "party-a" });
  const theirs = await post({ title: "mine", key: "k-shared", party: "party-b" });
  check("party: another party with the same key gets its own write", !theirs.replayed && theirs.status === 200 && JSON.parse(theirs.body).id !== JSON.parse(mine.body).id && rows() === 2, [mine, theirs]);

  // Business failures without a write are not recorded. Rejections (writing a reject verb) record their 422 response without duplicating rows on retry.
  reset();
  const empty = await post({ title: "", key: "k-empty" });
  check("fail: a business failure without a write answers 422 and records nothing", empty.status === 422 && data.idem.size === 0, [empty, data.idem.size]);
  const refused = await post({ title: "reject", key: "k-reject" });
  const refusedAgain = await post({ title: "reject", key: "k-reject" });
  check("reject: the refusal is recorded in its own transaction", log.some((x) => x === "tx:framework/idempotency_record,verb/reject_note,framework/audit,framework/audit,framework/audit,framework/audit,framework/audit,framework/audit"), log.filter((x) => x.startsWith("tx:")));
  check("reject: the retry answers the same 422 and writes no second refusal", refused.status === 422 && refusedAgain.body === refused.body && refusedAgain.replayed && data.rejects.length === 1, [refused, refusedAgain, data.rejects]);

  // Fields populated by DB RETURNING (e.g. `order`) are patched into the recorded body inside the same transaction.
  reset();
  await post({ title: "x" });
  const ordered = await post({ service: "note_ordered", title: "ordered", key: "k-order" });
  const orderedAgain = await post({ service: "note_ordered", title: "ordered", key: "k-order" });
  const orderedTx = log.find((x) => x.startsWith("tx:framework/idempotency_record,verb/create_ordered"));
  check("order: the answer carries the database's order", JSON.parse(ordered.body).order === 2, ordered);
  check("order: the record's order is filled in the write's transaction, after the create", orderedTx?.startsWith("tx:framework/idempotency_record,verb/create_ordered,verb/create_ordered_idempotency_order,"), orderedTx);
  check("order: the record equals the answer at commit, so nothing repairs it after", !log.includes("framework/idempotency_repair") && orderedAgain.replayed && orderedAgain.body === ordered.body, [log, orderedAgain]);
  // Response lost after commit (in-request lookup also fails): retry returns the DB-assigned order.
  reset();
  await post({ title: "x" });
  await post({ title: "y" });
  const orderLost = await post({ service: "note_ordered", title: "ordered lost", key: "k-order-lost", db: database({ drop: true }) });
  const orderRetry = await post({ service: "note_ordered", title: "ordered lost", key: "k-order-lost" });
  check("order: after a lost response the retry replays the database's order", orderLost.status === 503 && orderRetry.replayed && JSON.parse(orderRetry.body).order === 3 && data.notes.filter((x) => x.title === "ordered lost").length === 1, [orderLost, orderRetry, data.notes]);

  // Read Services ignore the key; malformed keys return 400.
  reset();
  await post({ service: "note_peek", title: "peek", key: "k-read" });
  check("read: a read Service ignores the key", !log.some((x) => x.includes("idempotency")), log);
  const bad = await post({ title: "bad", key: "x".repeat(256) });
  check("key: a malformed key is 400 on idempotency_key", bad.status === 400 && JSON.parse(bad.body).field === "idempotency_key" && rows() === 1, bad);

  // Anonymous callers (no party or browser mark) share a single bucket.
  reset();
  const anon = await post({ title: "anon", key: "k-anon", party: null });
  const anonAgain = await post({ title: "anon", key: "k-anon", party: null });
  check("anonymous: replays within the anonymous party", anonAgain.replayed && anonAgain.body === anon.body && [...data.idem.keys()][0] === "anonymous\u0000k-anon", [...data.idem.keys()]);

  // App `db_error` retry: the retried transaction records the key in place of the rolled-back first attempt.
  reset();
  flaky = 1;
  const rerun = await post({ service: "note_flaky", title: "rerun", key: "k-rerun" });
  const rerunAgain = await post({ service: "note_flaky", title: "rerun", key: "k-rerun" });
  check("rerun: the hook's second run records in its own transaction, the retry is replayed", rerun.status === 200 && data.idem.has("party-a\u0000k-rerun") && rerunAgain.replayed && rerunAgain.body === rerun.body && rows() === 1, [rerun, rerunAgain, log.filter((x) => x.startsWith("tx:"))]);

  // ── Keyed request_hash ───────────────────────────────────────────────────
  const hex = (bytes) => Array.from(new Uint8Array(bytes), (b) => b.toString(16).padStart(2, "0")).join("");
  const enc = new TextEncoder();
  const sha = async (text) => hex(await crypto.subtle.digest("SHA-256", enc.encode(text)));
  const hmac = async (secret, text) => {
    const key = await crypto.subtle.importKey("raw", enc.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
    return "h1:" + hex(await crypto.subtle.sign("HMAC", key, enc.encode(text)));
  };
  // Canonical JSON of args (identical to JSON.stringify for a single field).
  const input = (service, title) => service + "\n" + JSON.stringify({ title });
  const hashOf = (key) => data.idem.get("party-a\u0000" + key)?.request_hash;

  // (c) Stored value is HMAC prefixed with `h1:` (differs from plain SHA-256, changes with key, matches Secret Store binding).
  reset();
  await post({ title: "secret 090-1234-5678", key: "k-h1" });
  await post({ title: "secret 090-1234-5678", key: "k-h2", env: { IDEMPOTENCY_HASH_KEY: KEY_B } });
  await post({ title: "secret 090-1234-5678", key: "k-h3", env: { IDEMPOTENCY_HASH_KEY: { get: async () => KEY_A } } });
  const plainHash = await sha(input("note_create", "secret 090-1234-5678"));
  check("hmac: the record is h1: and 64 hex", /^h1:[0-9a-f]{64}$/.test(hashOf("k-h1") ?? ""), hashOf("k-h1"));
  check("hmac: the record is not sha256(name + \\n + canonical)", hashOf("k-h1") !== plainHash && !hashOf("k-h1").includes(plainHash), [hashOf("k-h1"), plainHash]);
  check("hmac: the record is HMAC-SHA256 under the env key", hashOf("k-h1") === await hmac(KEY_A, input("note_create", "secret 090-1234-5678")), hashOf("k-h1"));
  check("hmac: another key gives another value", hashOf("k-h2") && hashOf("k-h2") !== hashOf("k-h1"), [hashOf("k-h1"), hashOf("k-h2")]);
  check("hmac: a Secret Store binding (.get()) gives the same value as the plain secret", hashOf("k-h3") === hashOf("k-h1"), [hashOf("k-h1"), hashOf("k-h3")]);
  const record = JSON.stringify([...data.idem.values()]);
  check("hmac: no record holds the key or the body's value in the hash", !record.includes(KEY_A) && !record.includes(KEY_B) && ![...data.idem.values()].some((x) => x.request_hash.includes("090")), record);

  // (a)(b) Keyed hashing still replays identical bodies and rejects mismatched bodies with 409.
  reset();
  const keyedFirst = await post({ title: "same", key: "k-same" });
  const keyedAgain = await post({ title: "same", key: "k-same", env: { IDEMPOTENCY_HASH_KEY: { get: async () => KEY_A } } });
  const keyedOther = await post({ title: "other", key: "k-same" });
  check("hmac a: same key, same body replays", keyedAgain.replayed && keyedAgain.body === keyedFirst.body && rows() === 1, [keyedFirst, keyedAgain]);
  check("hmac b: same key, other body is 409", keyedOther.status === 409 && JSON.parse(keyedOther.body).code === "idempotency_conflict" && rows() === 1, keyedOther);

  // (d) Missing key: keyed writes return 503 unavailable without writing; unkeyed writes and reads still run; log names binding only.
  for (const [label, env] of [["no key", {}], ["empty", { IDEMPOTENCY_HASH_KEY: "" }], ["short", { IDEMPOTENCY_HASH_KEY: "short-key" }],
    ["store returns null", { IDEMPOTENCY_HASH_KEY: { get: async () => null } }], ["store throws", { IDEMPOTENCY_HASH_KEY: { get: async () => { throw new Error("secret not found"); } } }],
    ["only the previous key", { IDEMPOTENCY_HASH_KEY_PREVIOUS: KEY_A }]]) {
    reset();
    logged.length = 0;
    const refused = await post({ title: "unkeyed " + label, key: "k-unkeyed", env });
    check(`missing key (${label}): a keyed write is 503 unavailable`, refused.status === 503 && JSON.parse(refused.body).code === "unavailable" && !refused.replayed, refused);
    check(`missing key (${label}): nothing is read or written`, rows() === 0 && data.idem.size === 0 && data.audit === 0 && log.length === 0, [data.notes, log]);
    const line = logged.find((x) => x.includes("idempotency.key_missing"));
    check(`missing key (${label}): one log line names the binding, not a value`, logged.length === 1 && JSON.parse(line).binding === "IDEMPOTENCY_HASH_KEY" && !line.includes("unkeyed " + label) && !line.includes("short-key") && !line.includes(KEY_A), logged);
    const plain = await post({ title: "plain " + label, env });
    const peek = await post({ service: "note_peek", title: "peek " + label, key: "k-peek", env });
    check(`missing key (${label}): a write without a key and a read with one still run`, plain.status === 200 && peek.status === 200 && rows() === 2 && data.idem.size === 0, [plain, peek]);
  }

  // (e) Key rotation: records written under the previous key replay with current + PREVIOUS and conflict with 409 if PREVIOUS is absent.
  reset();
  logged.length = 0;
  const oldKeyed = await post({ title: "rotate", key: "k-rotate" });
  const rotated = { IDEMPOTENCY_HASH_KEY: KEY_B, IDEMPOTENCY_HASH_KEY_PREVIOUS: { get: async () => KEY_A } };
  const rotatedAgain = await post({ title: "rotate", key: "k-rotate", env: rotated });
  const rotatedOther = await post({ title: "rotate other", key: "k-rotate", env: rotated });
  check("rotate: a record under the previous key replays under the new key", rotatedAgain.replayed && rotatedAgain.body === oldKeyed.body && rows() === 1, [oldKeyed, rotatedAgain]);
  check("rotate: another body against the previous key's record is 409", rotatedOther.status === 409 && rows() === 1, rotatedOther);
  const fresh = await post({ title: "after rotate", key: "k-fresh", env: rotated });
  check("rotate: a new record is written under the new key", fresh.status === 200 && hashOf("k-fresh") === await hmac(KEY_B, input("note_create", "after rotate")), hashOf("k-fresh"));
  const prepared = await post({ title: "rotate", key: "k-rotate", env: { IDEMPOTENCY_HASH_KEY: KEY_A, IDEMPOTENCY_HASH_KEY_PREVIOUS: KEY_A } });
  check("rotate: step 1 (the previous key set to the current one) changes nothing", prepared.replayed && rows() === 2, prepared);
  const dropped = await post({ title: "rotate", key: "k-rotate", env: { IDEMPOTENCY_HASH_KEY: KEY_B } });
  check("rotate: without the previous key the old record is 409, not a second write", dropped.status === 409 && rows() === 2, dropped);
  const shortPrevious = await post({ title: "rotate", key: "k-rotate", env: { IDEMPOTENCY_HASH_KEY: KEY_B, IDEMPOTENCY_HASH_KEY_PREVIOUS: "short" } });
  check("rotate: a short previous key is not used and is logged by name", shortPrevious.status === 409 && rows() === 2 && logged.some((x) => x.includes('"binding":"IDEMPOTENCY_HASH_KEY_PREVIOUS"') && x.includes('"reason":"short"')), [shortPrevious, logged]);

  // (f) Legacy unprefixed SHA-256 rows replay on matching body and return 409 on mismatch without creating duplicate writes.
  reset();
  const legacyResult = { status: 200, type: "application/json", body: JSON.stringify({ id: "legacy-1", title: "legacy" }) };
  data.notes.push({ id: "legacy-1", title: "legacy" });
  data.idem.set("party-a\u0000k-legacy", { request_hash: await sha(input("note_create", "legacy")), result: JSON.stringify(legacyResult), created_at: "2026-10-12T00:00:00.000Z" });
  const legacyAgain = await post({ title: "legacy", key: "k-legacy" });
  const legacyOther = await post({ title: "legacy changed", key: "k-legacy" });
  const legacyRotated = await post({ title: "legacy", key: "k-legacy", env: { IDEMPOTENCY_HASH_KEY: KEY_B } });
  check("legacy: a 0.13.1 row with the same body replays", legacyAgain.replayed && legacyAgain.body === legacyResult.body && rows() === 1, legacyAgain);
  check("legacy: a 0.13.1 row with another body is 409", legacyOther.status === 409 && rows() === 1, legacyOther);
  check("legacy: the 0.13.1 row compares under any key", legacyRotated.replayed && rows() === 1, legacyRotated);
  check("legacy: the 0.13.1 row is left as it was (not rewritten)", hashOf("k-legacy") === await sha(input("note_create", "legacy")), hashOf("k-legacy"));
  const legacyNew = await post({ title: "legacy", key: "k-legacy-new" });
  check("legacy: a new record is never the plain SHA-256", /^h1:/.test(hashOf("k-legacy-new") ?? ""), hashOf("k-legacy-new"));
  data.idem.set("party-a\u0000k-unknown", { request_hash: "h9:" + "0".repeat(64), result: JSON.stringify(legacyResult), created_at: "2026-10-12T00:00:00.000Z" });
  const unknown = await post({ title: "legacy", key: "k-unknown" });
  check("legacy: a value of an unknown form is 409, not a second write", unknown.status === 409 && rows() === 2, unknown);

  check("log: no line holds a key", !logged.some((x) => x.includes(KEY_A) || x.includes(KEY_B)), logged);
  console.error = consoleError;
}

// ── client ────────────────────────────────────────────────────────────────
async function client() {
  globalThis.window = globalThis;
  const store = new Map();
  globalThis.sessionStorage = { getItem: (k) => store.get(k) ?? null, setItem: (k, v) => store.set(k, v), removeItem: (k) => store.delete(k) };
  globalThis.location = new URL("https://www.example/notes");
  const replies = [];
  const sent = [];
  globalThis.fetch = async (url, init) => {
    sent.push({ url, method: init?.method, key: init?.headers?.["idempotency-key"] ?? null, body: init?.body });
    const reply = replies.shift() ?? { status: 200, value: {} };
    if (reply.throws) throw new TypeError("Failed to fetch");
    return { ok: reply.status < 300, status: reply.status, json: async () => reply.value };
  };
  const defined = {};
  globalThis.customElements = { get: (tag) => defined[tag], define: (tag, constructor) => { defined[tag] = constructor; } };
  globalThis.HTMLElement = class {
    constructor() { this.attrs = {}; }
    getAttribute(name) { return this.attrs[name] ?? null; }
    setAttribute(name, value) { this.attrs[name] = value; }
    removeAttribute(name) { delete this.attrs[name]; }
    attachInternals() { return null; }
    querySelectorAll() { return []; }
    get localName() { return "probe-note"; }
  };
  globalThis.HTMLSelectElement = class {};
  globalThis.HTMLButtonElement = class {};
  globalThis.HTMLButtonElement.prototype.commandForElement = null;
  globalThis.document = { activeElement: null, addEventListener() {} };
  const { start } = await import("../build/dev/javascript/yumemi/yumemi/front/interactive.mjs");
  const went = [];
  const reload = { then: "reload", notice: null };
  start({
    components: {
      "probe-note": {
        services: {
          note_create: { method: "POST", path: "/api/notes", read: false, upload: false, accepted: false, entry: false, args: [{ name: "title", wire: "text", blob: false }], refused: [], slots: {}, ok: reload, error: reload },
          note_list: { method: "GET", path: "/api/notes", read: true, upload: false, accepted: false, entry: false, args: [{ name: "title", wire: "text", blob: false }], refused: [], slots: {}, ok: { then: "stay" }, error: { then: "stay" } },
        },
      },
    },
    go: () => {},
    reload: () => went.push("reload"),
  });
  const Component = defined["probe-note"];
  const element = new Component();
  const field = { name: "note_create.title", type: "text", value: "draft 1", disabled: false, checkValidity: () => true };
  const button = (service) => ({ name: "", type: "submit", getAttribute: (name) => (name === "data-yumemi-send" ? service : null) });
  const form = { elements: [field, button("note_create")], querySelector: () => null, contains: () => false };
  const submit = (service = "note_create") => element.yumemiSubmit({ submitter: button(service) }, form, Component.yumemiSpec);
  const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;

  replies.push({ status: 503, value: { code: "upstream_unavailable", connector: "neon" } });
  await submit();
  check("a write carries an Idempotency-Key (UUID)", uuid.test(sent[0]?.key ?? ""), sent[0]);
  check("503: the error After (reload) is not followed, the input stays", went.length === 0 && field.value === "draft 1", went);
  replies.push({ throws: true });
  await submit();
  check("network failure: the retry carries the same key", sent[1]?.key === sent[0].key, sent.map((x) => x.key));
  check("network failure: the error After is not followed", went.length === 0, went);
  replies.push({ status: 200, value: { id: "n1" } });
  await submit();
  check("the next retry of the same input still carries the same key", sent[2]?.key === sent[0].key, sent.map((x) => x.key));
  check("success: the ok After is followed", went.length === 1, went);
  await submit();
  check("after success the same input gets a new key", sent[3]?.key && sent[3].key !== sent[0].key, sent.map((x) => x.key));
  replies.push({ status: 503, value: { code: "upstream_unavailable" } });
  field.value = "draft 2";
  await submit();
  const kept = sent[4]?.key;
  field.value = "draft 3";
  await submit();
  check("a changed input after a 503 gets a new key", kept && sent[5]?.key && sent[5].key !== kept, sent.map((x) => x.key));
  replies.push({ status: 422, value: { code: "empty_title" } });
  await submit();
  replies.push({ status: 200, value: {} });
  await submit();
  check("a 4xx answer drops the key (the next send is a new key)", sent[6]?.key && sent[7]?.key && sent[7].key !== sent[6].key, sent.map((x) => x.key));
  const before = sent.length;
  form.elements = [{ ...field, name: "note_list.title" }, button("note_list")];
  await submit("note_list");
  check("a read send carries no key", sent.length === before + 1 && sent[before].key === null, sent[before]);

  // Write with a file field: retains uploaded File key so retries do not re-upload (the mock upload endpoint mints a new key per call).
  let blobs = 0;
  const upload = () => replies.push({ status: 200, value: { key: `blob/${++blobs}` } });
  Component.yumemiSpec.services.note_create.args.push({ name: "image", wire: "text", blob: true });
  const photo = new File(["photo"], "photo.png", { type: "image/png" });
  const fileField = { name: "note_create.image", type: "file", files: [photo], disabled: false, checkValidity: () => true };
  form.elements = [{ ...field, value: "with file" }, fileField, button("note_create")];
  const writes = () => sent.filter((x) => x.url === "/api/notes");
  const uploads = () => sent.filter((x) => x.url === "/api/blobs").length;
  upload();
  replies.push({ status: 503, value: { code: "upstream_unavailable" } });
  await submit();
  const lost = writes().at(-1);
  const written = writes().length;
  await submit();
  const retried = writes().at(-1);
  check("file: the retry after a 503 does not upload the File again", uploads() === 1, sent.map((x) => x.url));
  check("file: the retry carries the same Args and the same key", writes().length === written + 1 && retried.body === lost.body && retried.key === lost.key && JSON.parse(lost.body).image === "blob/1", [lost, retried]);
  upload();
  await submit();
  check("file: after an answer the File is uploaded again (new Args, new key)", uploads() === 2 && writes().at(-1).key !== lost.key && JSON.parse(writes().at(-1).body).image === "blob/2", sent.map((x) => x.url));
  upload();
  replies.push({ status: 503, value: { code: "upstream_unavailable" } });
  await submit();
  const kept2 = writes().at(-1);
  fileField.files = [new File(["other"], "other.png", { type: "image/png" })];
  upload();
  await submit();
  check("file: another File after a 503 is uploaded and gets a new key", uploads() === 4 && writes().at(-1).key !== kept2.key && JSON.parse(writes().at(-1).body).image === "blob/4", sent.map((x) => x.url));
}

// ── purge ─────────────────────────────────────────────────────────────────
async function purge() {
  const { purgeIdempotency } = await import("../build/dev/javascript/yumemi/yumemi/server/cron.mjs");
  const calls = [];
  const run = async (_db, key, params) => { calls.push([key, ...params]); return []; };
  await purgeIdempotency({ db: null, env: {}, run, at: "2026-10-13T12:00:00.000Z" });
  await purgeIdempotency({ db: null, env: { IDEMPOTENCY_RETENTION_HOURS: "1" }, run, at: "2026-10-13T12:00:00.000Z" });
  await purgeIdempotency({ db: null, env: { IDEMPOTENCY_RETENTION_HOURS: "0" }, run, at: "2026-10-13T12:00:00.000Z" });
  check("purge: the default keeps 24 hours", JSON.stringify(calls[0]) === '["framework/idempotency_sweep","2026-10-12T12:00:00.000Z"]', calls[0]);
  check("purge: IDEMPOTENCY_RETENTION_HOURS changes the window", calls[1]?.[1] === "2026-10-13T11:00:00.000Z", calls[1]);
  check("purge: a non-positive value falls back to 24 hours", calls[2]?.[1] === "2026-10-12T12:00:00.000Z", calls[2]);
}

const [which] = process.argv.slice(2);
try {
  if (which === "server") await server();
  else if (which === "client") await client();
  else if (which === "purge") await purge();
} catch (error) {
  out.push("NG threw " + (error?.stack ?? error));
}
console.log(out.join("\n"));
