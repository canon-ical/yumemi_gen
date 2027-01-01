// Verifies internal failure logging in a child Node process. Invoked by `yumemi_0131_test_ffi.mjs` as
// `node test/yumemi_0131_check.mjs <which>`, printing one ok / NG line per check.
// `unavailable`: runs http execute and runtime with a mock DB; checks that a unique-constraint failure (23505) in a write transaction
// logs one line with the constraint name while returning 503 unavailable, and that cases handled by the app's db_error hook,
// business errors, or non-DB failures do not emit that log line.
const out = [];
const check = (name, ok, detail) => out.push((ok ? "ok " : "NG ") + name + (ok ? "" : " " + JSON.stringify(detail)));

async function unavailable() {
  const { http } = await import("../build/dev/javascript/yumemi/yumemi/server/http.mjs");
  const { runtime } = await import("../build/dev/javascript/yumemi/yumemi/server/runtime.mjs");
  const step = await import("../build/dev/javascript/yumemi/yumemi/step.mjs");
  const verb = await import("../build/dev/javascript/yumemi/yumemi/verb.mjs");

  // Error factory thrown by the write transaction (swapped per request).
  let failure = null;
  const database = () => ({
    async query() { return []; },
    async transaction(operations) {
      if (failure) throw failure();
      return operations.map((x) => (x.key === "verb/create_note" ? [{ id: x.params[0], title: x.params[1] }] : []));
    },
  });
  const unique = () => Object.assign(new Error('duplicate key value violates unique constraint "note_title_key"'),
    { code: "23505", constraint: "note_title_key", table: "note", detail: "Key (title)=(秘密の題) already exists." });
  const raised = () => Object.assign(new Error("title_taken"), { code: "P0001" });
  const outage = () => Object.assign(new Error("fetch failed"), { connector: "neon", status: 503 });
  const thrown = () => new TypeError("cannot read properties of undefined");

  const NoteCreated$NoteCreated = (id, title) => ({ id, title });
  const Root$Root = (at, seed) => ({ at, seed });
  const Args$Args = (title) => ({ title });
  const tagged = (tag) => ({ tag });
  const c = {
    tag: (value) => value?.tag,
    encode: (value) => (value && typeof value === "object" ? JSON.parse(JSON.stringify(value)) : value ?? null),
    parse: (_scalar, value) => value, text: (value) => value, checked: (value) => value,
    time: { datetime: (value) => value }, party: { parse: (value) => value },
  };
  const SQL = Object.fromEntries(["verb/create_note", "framework/audit"].map((key) => [key, "-- " + key]));
  const logic = (_actor, _root, args) =>
    step.apply(verb.staged((ctx) => ctx.stage("create_note", { title: args.title })), (created) => step.done(created));
  const record = { name: "note_create", module: { effect: tagged("write"), service: { allow: [] }, Args$Args, logic }, root: { Root$Root } };
  const rt = runtime({
    SQL, c, roots: {}, actors: {}, manualVerbs: { names: new Set() }, connectors: {}, connectorNames: {}, folds: {}, enqueues: {},
    boundaries: new Set(), relationDecoders: {}, phaseModules: {}, encoders: {}, carried: {}, reads: {}, subjects: [],
    verbs: { create_note: { key: "verb/create_note", params: [["id"], ["f", "title", null]], created: ["note", "NoteCreated", ["id", "title"], "note_id"] } },
    drafts: { note: { NoteCreated$NoteCreated } },
  });
  // The app's db_error hook only intercepts the `picked` constraint.
  const hooks = {
    db_error(s, error, x) {
      if (error.constraint !== "picked") return undefined;
      return x.response(s, { code: "conflict" }, 409);
    },
  };
  const h = http({ c, registry: [], attached: [], hosts: {}, runtime: rt, roles: {}, ports: {}, accepted: {}, args: {}, hooks });

  let seeds = 0;
  async function post(make) {
    failure = make;
    const lines = [];
    const original = console.error;
    console.error = (...args) => lines.push(args.map(String).join(" "));
    try {
      const request = new Request("https://api.test/api/notes", { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ title: "t" }) });
      const s = { request, env: {}, db: database(), trace: [], setCookies: [], record, args: Args$Args("t"), rawArgs: { title: "t" },
        resolved: { party: "party-a" }, clauses: [], at: "2026-10-13T00:00:00.000Z", seed: "seed-" + ++seeds };
      const response = await h.execute(s);
      return { status: response.status, body: await response.text(), lines };
    } finally {
      console.error = original;
    }
  }

  const ok = await post(null);
  check("ok: a write without failure answers 200 and logs nothing", ok.status === 200 && ok.lines.length === 0, ok);

  const dup = await post(unique);
  check("unique: the response stays 503 unavailable", dup.status === 503 && JSON.parse(dup.body).code === "unavailable", dup);
  const line = dup.lines.map((x) => { try { return JSON.parse(x); } catch { return null; } }).find((x) => x?.yumemi === "request.unavailable");
  check("unique: one log line names the constraint, the table and the SQLSTATE", dup.lines.length === 1 && line?.constraint === "note_title_key" && line?.table === "note" && line?.code === "23505" && line?.service === "note_create", dup.lines);
  check("unique: the log line leaves out the detail (the key's value)", !dup.lines.join("\n").includes("秘密の題"), dup.lines);

  check("unique: the message of a constraint (no value in it) stays in the log", line?.message === 'duplicate key value violates unique constraint "note_title_key"', dup.lines);

  const odd = await post(thrown);
  const oddLine = odd.lines.map((x) => { try { return JSON.parse(x); } catch { return null; } }).find((x) => x?.yumemi === "request.unavailable");
  check("thrown: a plain exception is 503 with its name and no message in the log", odd.status === 503 && oddLine?.name === "TypeError" && oddLine?.message === null && oddLine?.code === null, odd);

  // Class 22 SQLSTATE messages can embed input values, and JS exceptions (e.g. JSON.parse) may include fragments of the input.
  const malformed = await post(() => Object.assign(new Error('invalid input syntax for type uuid: "秘密の鍵"'), { code: "22P02", name: "error" }));
  const malformedLine = malformed.lines.map((x) => { try { return JSON.parse(x); } catch { return null; } }).find((x) => x?.yumemi === "request.unavailable");
  check("data: a 22 class error logs its SQLSTATE but not the message with the value", malformed.status === 503 && malformedLine?.code === "22P02" && malformedLine?.message === null && !malformed.lines.join("\n").includes("秘密の鍵"), malformed.lines);
  const parsed = await post(() => { try { JSON.parse("秘密の本文"); } catch (error) { return error; } });
  check("thrown: a JSON.parse error does not carry the input into the log", parsed.status === 503 && !parsed.lines.join("\n").includes("秘密の本文") && parsed.lines.length === 1, parsed.lines);

  const business = await post(raised);
  check("business: a RAISE (P0001) keeps its name and 422, no log", business.status === 422 && JSON.parse(business.body).code === "title_taken" && business.lines.length === 0, business);

  const down = await post(outage);
  check("connector: a failure outside the DB stays upstream_unavailable, no unavailable line", down.status === 503 && JSON.parse(down.body).code === "upstream_unavailable" && !down.lines.some((x) => x.includes("request.unavailable")), down);

  const picked = await post(() => Object.assign(new Error("dup"), { code: "23505", constraint: "picked" }));
  check("hook: the db_error hook's answer wins and logs nothing", picked.status === 409 && picked.lines.length === 0, picked);
}

const [which] = process.argv.slice(2);
try {
  if (which === "unavailable") await unavailable();
} catch (error) {
  out.push("NG threw " + (error?.stack ?? error));
}
console.log(out.join("\n"));
