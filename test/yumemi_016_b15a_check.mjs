// Tests request argument decoding (`decodeArg` in `http.mjs`) in a child Node process.
// Invoked by `yumemi_016_b15a_test_ffi.mjs` as `node test/yumemi_016_b15a_check.mjs <which>`, printing one ok / NG line per check.
// `empty`: `EmptyIsNone` toggles whether `''` decodes to None (undeclared Services keep Some('')).
// `live`: `front/interactive.mjs` sends record fields as JSON in POST bodies.
// `record`: nested records (with `Option`, `List`, and nested records) decode and report dotted field paths on error for both POST and GET.
const out = [];
const check = (name, ok, detail) => out.push((ok ? "ok " : "NG ") + name + (ok ? "" : " " + JSON.stringify(detail)));

const { Result$isOk, Result$Error$0 } = await import("../build/dev/javascript/yumemi/gleam.mjs");
const { Option$isNone, Option$isSome, Option$Some$0 } = await import("../build/dev/javascript/gleam_stdlib/gleam/option.mjs");
const { arrayOf } = await import("../build/dev/javascript/yumemi/yumemi/server/codec.mjs");
const { http } = await import("../build/dev/javascript/yumemi/yumemi/server/http.mjs");

const Args$Args = (...fields) => ({ fields });
class Meta { constructor(tags, memo, inner, size) { this.tags = tags; this.memo = memo; this.inner = inner; this.size = size; } }
class Inner { constructor(on, note, label) { this.on = on; this.note = note; this.label = label; } }
const c = {
  tag: (value) => value?.tag, toList: (items) => items,
  // Like generated codecs, a failing value-type parser throws with the value-type name in `field`.
  checked: (value) => value, scalar: {},
  parse: (scalar, value) => {
    if (value === "bad") throw Object.assign(new Error("invalid_argument"), { status: 400, field: scalar });
    return value;
  },
  encode: (value) => value ?? null,
};

const path = "service/note_create";
const inner = ["record", path, "Inner", [["on", ["bool"]], ["note", ["option", ["text"]]], ["label", ["option", ["scalar", "label"]]]]];
const meta = ["record", path, "Meta", [["tags", ["list", ["text"]]], ["memo", ["option", ["text"]]], ["inner", inner], ["size", ["integer"]]]];
const args = {
  note_create: [["note", ["option", ["text"]]], ["meta", meta], ["extra", ["option", meta]], ["many", ["list", inner]]],
  note_plain: [["note", ["option", ["text"]]], ["meta", meta], ["extra", ["option", meta]], ["many", ["list", inner]]],
};
const modules = { [path]: { Meta$Meta: (...a) => new Meta(...a), Inner$Inner: (...a) => new Inner(...a) } };

const build = (emptyIsNone) => http({
  c, registry: [], attached: [], hosts: {}, runtime: {}, roles: {}, ports: {}, accepted: {}, args, modules,
  ...(emptyIsNone ? { emptyIsNone } : {}),
});

async function run(h, name, request) {
  const s = { request, url: new URL(request.url), env: {}, trace: [], setCookies: [], pathArgs: {},
    record: { name, module: { Args$Args } } };
  const outcome = await h.decode(s);
  if (Result$isOk(outcome)) return { status: 200, args: s.args.fields };
  const response = Result$Error$0(outcome);
  return { status: response.status, body: JSON.parse(await response.text()) };
}
const post = (h, name, body) => run(h, name, new Request("https://api.test/api/notes", {
  method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body) }));
const get = (h, name, query) => run(h, name, new Request("https://api.test/api/notes?" + new URLSearchParams(query)));

const good = { tags: ["a", "b"], memo: "m", inner: { on: true, note: "n" }, size: 3 };
const isNone = (value) => Option$isNone(value);
const isSome = (value, inside) => Option$isSome(value) && Option$Some$0(value) === inside;

async function empty() {
  const h = build(["note_create"]);
  const blank = { tags: [], memo: "", inner: { on: false, note: "" }, size: 0 };
  let got = await post(h, "note_create", { note: "", meta: blank, extra: "", many: [] });
  check("declared: '' in a top-level Option is None", got.status === 200 && isNone(got.args[0]), got);
  check("declared: '' in an Option field of a record is None", got.status === 200 && isNone(got.args[1].memo), got);
  check("declared: '' in an Option field of a nested record is None", got.status === 200 && isNone(got.args[1].inner.note), got);
  check("declared: '' in Option(record) is None", got.status === 200 && isNone(got.args[2]), got);
  got = await post(h, "note_create", { note: "x", meta: good, many: [] });
  check("declared: a non-empty string is still Some", got.status === 200 && isSome(got.args[0], "x") && isSome(got.args[1].memo, "m"), got);
  check("declared: an absent Option is None", got.status === 200 && isNone(got.args[2]), got);
  got = await get(h, "note_create", { note: "", meta: JSON.stringify(good), many: "[]" });
  check("declared: '' in a GET query is None", got.status === 200 && isNone(got.args[0]), got);
  got = await post(h, "note_plain", { note: "", meta: { ...blank }, extra: null, many: [] });
  check("undeclared Service in the same app keeps '' as Some('')", got.status === 200 && isSome(got.args[0], "") && isSome(got.args[1].memo, ""), got);
  const bare = build(null);
  got = await post(bare, "note_create", { note: "", meta: { ...blank }, many: [] });
  check("no declaration at all: '' stays Some('')", got.status === 200 && isSome(got.args[0], "") && isSome(got.args[1].inner.note, ""), got);
  got = await post(bare, "note_create", { note: "", meta: good, extra: "", many: [] });
  check("no declaration: '' for Option(record) is still invalid_argument", got.status === 400 && got.body.code === "invalid_argument" && got.body.field === "extra", got);
}

async function record() {
  const h = build(null);
  let got = await post(h, "note_create", { note: "x", meta: good, extra: { ...good, memo: null }, many: [{ on: true, note: "k" }, { on: false }] });
  const [note, built, extra, many] = got.args ?? [];
  const tags = arrayOf(built?.tags);
  const manyArr = arrayOf(many);
  check("POST: a nested record is built", got.status === 200 && built instanceof Meta && built.inner instanceof Inner && built.size === 3, got);
  check("POST: List and Option inside the record are read", got.status === 200 && tags.length === 2 && tags[1] === "b" && isSome(built.memo, "m") && isSome(built.inner.note, "n") && built.inner.on === true, got);
  check("POST: Option(record) is Some(record) and null inside is None", got.status === 200 && Option$isSome(extra) && Option$Some$0(extra) instanceof Meta && isNone(Option$Some$0(extra).memo), got);
  check("POST: List(record) is a list of records", got.status === 200 && manyArr.length === 2 && manyArr[0] instanceof Inner && isSome(manyArr[0].note, "k") && isNone(manyArr[1].note), got);
  const bad = async (label, body, field) => {
    const result = await post(h, "note_create", { note: "x", meta: good, many: [], ...body });
    check(label, result.status === 400 && result.body.code === "invalid_argument" && result.body.field === field, result);
  };
  await bad("POST: a field of the wrong type names the field path", { meta: { ...good, size: "x" } }, "meta.size");
  await bad("POST: a missing required field names the field path", { meta: { memo: null, inner: { on: true }, size: 1 } }, "meta.tags");
  await bad("POST: a field of a nested record names the whole path", { meta: { ...good, inner: { on: "yes", note: null } } }, "meta.inner.on");
  await bad("POST: an Option field that holds the wrong type is invalid", { meta: { ...good, memo: 5 } }, "meta.memo");
  await bad("POST: a string for a record is invalid at the field", { meta: "oops" }, "meta");
  await bad("POST: an array for a record is invalid at the field", { meta: [] }, "meta");
  await bad("POST: null for a required record is invalid at the field", { meta: null }, "meta");
  await bad("POST: a bad item of List(record) is invalid at the field path", { many: [{ on: 1 }] }, "many.on");
  await bad("POST: a value type whose parse fails inside a record names the field path", { meta: { ...good, inner: { on: true, label: "bad" } } }, "meta.inner.label");
  await bad("POST: a value type whose parse fails in List(record) names the field path", { many: [{ on: true, label: "bad" }] }, "many.label");
  // GET queries carry a record as a JSON string in a single parameter.
  got = await get(h, "note_create", { note: "x", meta: JSON.stringify(good), extra: JSON.stringify(good), many: JSON.stringify([{ on: true, note: "k" }]) });
  const gotMany = arrayOf(got.args?.[3]);
  check("GET: a record in the query is read from JSON", got.status === 200 && got.args[1] instanceof Meta && got.args[1].inner.on === true && Option$isSome(got.args[2]) && gotMany.length === 1 && gotMany[0] instanceof Inner, got);
  got = await get(h, "note_create", { note: "x", meta: "oops", many: "[]" });
  check("GET: a query that is not JSON is invalid at the field", got.status === 400 && got.body.code === "invalid_argument" && got.body.field === "meta", got);
  got = await get(h, "note_create", { note: "x", meta: JSON.stringify({ ...good, size: "x" }), many: "[]" });
  check("GET: a bad field inside the query JSON names the field path", got.status === 400 && got.body.field === "meta.size", got);
  // Existing behavior unchanged: top-level field failures still report the field name.
  got = await post(h, "note_create", { note: 1, meta: good, many: [] });
  check("a top-level field still reports its own name", got.status === 400 && got.body.field === "note", got);
}

async function live() {
  const { internals } = await import("../build/dev/javascript/yumemi/yumemi/front/interactive.mjs");
  const sent = [];
  globalThis.fetch = async (url, init) => { sent.push({ url, init }); return new Response("{}", { status: 200 }); };
  const wire = { json: "json", option: { option: "json" } };
  // Form field string -> wire value.
  const object = internals.wireValue(wire.json, '{"tags":["a"],"inner":{"on":true}}');
  check("live: a record field (JSON text) is sent as an object", typeof object === "object" && object.inner.on === true && object.tags[0] === "a", object);
  check("live: an empty Option(record) field is null", internals.wireValue(wire.option, "") === null, null);
  check("live: List(record) field is sent as an array", Array.isArray(internals.wireValue(wire.json, '[{"on":true}]')), null);
  check("live: text that is not JSON is sent as a string (the back answers invalid_argument)", internals.wireValue(wire.json, "oops") === "oops", null);
  await internals.call({ method: "POST", path: "/api/notes", args: [{ name: "meta" }] }, { meta: { tags: ["a"] } }, undefined, undefined);
  check("live POST: a record is in the JSON body as an object", sent[0].init.body === '{"meta":{"tags":["a"]}}', sent[0].init.body);
}

const which = process.argv[2];
if (which === "empty") await empty();
else if (which === "record") await record();
else if (which === "live") await live();
else check("known case", false, which);
console.log(out.join("\n"));
