// Run two framework runtime checks in a child Node process.
// `auto`: staging a create verb for an `auto_key` Entity (one runtime verb table entry passed via argv)
// allocates a key, passes it to the INSERT parameter, and sets the created value's key to the same value.
// `size`: `Paged(size: Param(..))` with size < 1 returns 400 `invalid_argument` (field = param name) before executing SQL.
// Invoked as `node test/yumemi_0122b_check.mjs <auto|size> <verb>` by `yumemi_0122b_test_ffi.mjs` (one ok / NG line per check).
import { arrayOf } from "../build/dev/javascript/yumemi/yumemi/server/codec.mjs";
import { Page$Page$items, Page$Page$next } from "../build/dev/javascript/yumemi/yumemi/page.mjs";
import { runtime } from "../build/dev/javascript/yumemi/yumemi/server/runtime.mjs";

const out = [];
const check = (name, ok, got) => out.push((ok ? "ok " : "NG ") + name + (ok ? "" : " " + JSON.stringify(got)));
const invalid = (field) => Object.assign(new Error("invalid_argument"), { status: 400, field });
const base = {
  roots: {}, actors: {}, verbs: {}, manualVerbs: { names: new Set() }, connectors: {}, connectorNames: {},
  folds: {}, enqueues: {}, boundaries: new Set(), relationDecoders: {}, phaseModules: {}, drafts: {}, subjects: [],
  encoders: {}, carried: {}, SQL: {}, reads: {},
};
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;

async function auto(line) {
  // ` create_note:{key:..},` -> { create_note: {..} }
  const verbs = new Function(`return ({${line.trim().replace(/,$/, "")}});`)();
  const [name] = Object.keys(verbs);
  const NoteCreated$NoteCreated = (...fields) => ({ fields });
  // Match generated codec `parse`: a missing key returns 400 with the scalar name as field
  const c = { parse: (scalar, value) => { if (value == null) throw invalid(scalar); return value; }, text: (v) => v, encode: (v) => v };
  const spec = { ...base, c, verbs, drafts: { note: { NoteCreated$NoteCreated } } };
  const { makeContext } = runtime(spec);
  const ctx = makeContext({ record: { name: "note_create" }, db: {}, root: null, at: "2026-10-13T00:00:00.000Z", seed: "seed-1" });
  let created, error;
  try { created = await ctx.stage(name, { title: "t", body: "b", created_at: "2026-10-13T00:00:00.000Z" }); }
  catch (cause) { error = { message: cause.message, status: cause.status, field: cause.field }; }
  check("an auto_key create stages without invalid_argument", error === undefined, error);
  const [statement] = ctx.pending;
  const id = statement?.params?.[0];
  check("the key reaches the INSERT's first hole", typeof id === "string" && uuid.test(id), statement?.params);
  check("the created value carries the same key", id != null && created?.fields?.[0] === id, created?.fields);
  check("the rest of the created value is the draft", JSON.stringify(created?.fields?.slice(1)) === JSON.stringify(["t", "b", "2026-10-13T00:00:00.000Z"]), created?.fields);
  // Same seed produces the same key (allocation depends only on seed and request order; Queue retry re-draws the seed,
  // so idempotency across retries comes from `outbox_done` in the same transaction, not this check)
  const again = makeContext({ record: { name: "note_create" }, db: {}, root: null, at: "2026-10-13T00:00:00.000Z", seed: "seed-1" });
  await again.stage(name, { title: "t", body: "b", created_at: "2026-10-13T00:00:00.000Z" }).catch(() => {});
  check("the same seed gives the same key", id != null && again.pending[0]?.params?.[0] === id, again.pending[0]?.params?.[0]);
}

async function size() {
  const c = {
    toList: (items) => items, option: (value, f = (x) => x) => (value == null ? null : f(value)),
    unwrap: (value) => value, text: (value) => value, encode: (value) => value, checked: (value) => value,
    page: { cursor: (raw) => raw },
  };
  const spec = {
    ...base, c,
    SQL: { "notes/sized": "-- LIMIT $1 + 1" },
    reads: {
      "notes/sized": { key: "notes/sized", args: [["enc"], ["cursor"]], allow: [], out: ["page", ["int", "n"]], keyset: { size: 20, sizeArg: 0, sizeField: "limit", uniform: true, columns: [["n", "value"]] } },
    },
  };
  const rows = Array.from({ length: 50 }, (_, i) => ({ n: i + 1 }));
  let queried = 0;
  const db = { async query(text, params) { queried++; return rows.slice(0, Math.max(params[0] + 1, 0)); } };
  const { makeContext } = runtime(spec);
  const ctx = makeContext({ record: { name: "notes" }, db, root: null, at: 0, seed: "s" });
  for (const size of [0, -1]) {
    let error;
    try { await ctx.read("sized", [size, null]); } catch (cause) { error = { message: cause.message, status: cause.status, field: cause.field }; }
    check(`size ${size}: 400 invalid_argument on the size's name`, error?.status === 400 && error?.message === "invalid_argument" && error?.field === "limit", error);
  }
  check("a size below 1 does not reach SQL", queried === 0, queried);
  const one = await ctx.read("sized", [1, null]);
  check("size 1: 1 item and next", arrayOf(Page$Page$items(one)).length === 1 && Page$Page$next(one) != null, [arrayOf(Page$Page$items(one)).length, Page$Page$next(one)]);
  // Generated keysets without a field name default the error field to `size`
  delete spec.reads["notes/sized"].keyset.sizeField;
  let error;
  try { await ctx.read("sized", [0, null]); } catch (cause) { error = { status: cause.status, field: cause.field }; }
  check("without sizeField the field is size", error?.status === 400 && error?.field === "size", error);
}

const [which, verb] = process.argv.slice(2);
if (which === "auto") await auto(verb);
else if (which === "size") await size();
else out.push("NG unknown check " + which);
console.log(out.join("\n"));
