// Exercises two framework runtime behaviors in a child Node process:
// `host`: resolves the entry host using the generated `hosts` map (entry name -> `<NAME>_HOST`), not the Host variant name.
// `page`: slices `Paged(size: Param(..))` pages using the same value passed to SQL `LIMIT $n + 1`. Constant-size pages use the keyset size.
// Invoked by `yumemi_0122_test_ffi.mjs` as `node test/yumemi_0122_check.mjs <host|page>`, printing one ok / NG line per check.
import { Result$isOk, Result$Ok$0, Result$Error$0 } from "../build/dev/javascript/yumemi/gleam.mjs";
import { arrayOf } from "../build/dev/javascript/yumemi/yumemi/server/codec.mjs";
import { Page$Page$items, Page$Page$next } from "../build/dev/javascript/yumemi/yumemi/page.mjs";
import { http } from "../build/dev/javascript/yumemi/yumemi/server/http.mjs";
import { runtime } from "../build/dev/javascript/yumemi/yumemi/server/runtime.mjs";

const out = [];
const check = (name, ok, got) => out.push((ok ? "ok " : "NG ") + name + (ok ? "" : " " + JSON.stringify(got)));

async function host() {
  // Host variants (from the app's `entry.gleam`). Variant names are derived from the constructor name via `c.tag`.
  class ApiHost {}
  class Www {}
  const tag = (value) => value.constructor.name.replace(/([a-z0-9])([A-Z])/g, "$1_$2").toLowerCase();
  const c = { tag };
  // Same shape as generated `http_runtime.mjs` `hosts`: entry name -> env variable name.
  const h = http({ c, registry: [], attached: [], hosts: { api: "API_HOST", www: "WWW_HOST" }, runtime: {}, roles: {} });
  const entries = [
    { name: "api", hosts: [new ApiHost()] },
    { name: "www", hosts: [new Www()] },
  ];
  const env = { API_HOST: "api.test", WWW_HOST: "www.test" };
  const run = async (url) => {
    const result = await h.host({ request: new Request(url), env }, entries);
    return Result$isOk(result) ? { entry: Result$Ok$0(result).entry.name, hosts: Result$Ok$0(result).hosts } : { status: Result$Error$0(result)?.status };
  };
  let got = await run("https://api.test/api/notes");
  check("a Host variant named apart from its entry finds the entry", got.entry === "api", got);
  check("the origin hosts list every entry's host", JSON.stringify(got.hosts) === JSON.stringify(["api.test", "www.test"]), got);
  got = await run("https://www.test/api/x");
  check("a Host variant named like its entry still finds the entry", got.entry === "www", got);
  got = await run("https://other.test/api/notes");
  check("an unknown host is 404", got.status === 404, got);
  // An entry with no Host variants is unreachable and excluded from Origin hosts even if `<NAME>_HOST` is set in env.
  const bare = [{ name: "api", hosts: [] }, { name: "www", hosts: [new Www()] }];
  const none = await h.host({ request: new Request("https://api.test/api/notes"), env }, bare);
  check("an entry without hosts is not reached", !Result$isOk(none) && Result$Error$0(none)?.status === 404, Result$Error$0(none)?.status);
  const other = await h.host({ request: new Request("https://www.test/api/x"), env }, bare);
  check("an entry without hosts is left out of the origin hosts", Result$isOk(other) && JSON.stringify(Result$Ok$0(other).hosts) === JSON.stringify(["www.test"]), Result$isOk(other) ? Result$Ok$0(other).hosts : null);
}

async function page() {
  const c = {
    toList: (items) => items,
    option: (value, f = (x) => x) => (value == null ? null : f(value)),
    unwrap: (value) => value,
    text: (value) => value,
    encode: (value) => value,
    checked: (value) => value,
    page: { cursor: (raw) => raw },
  };
  const keyset = { uniform: true, columns: [["n", "value"]] };
  const spec = {
    c, roots: {}, actors: {}, verbs: {}, manualVerbs: { names: new Set() }, connectors: {}, connectorNames: {},
    folds: {}, enqueues: {}, boundaries: new Set(), relationDecoders: {}, phaseModules: {}, drafts: {}, subjects: [],
    encoders: {}, carried: {},
    SQL: { "notes/sized": "-- LIMIT $1 + 1", "notes/fixed": "-- LIMIT 4", "notes/later": "-- LIMIT $2 + 1" },
    reads: {
      // `Paged(size: Param(Limit), after: Param(Cursor))`: size hole is args[0].
      "notes/sized": { key: "notes/sized", args: [["enc"], ["cursor"]], allow: [], out: ["page", ["int", "n"]], keyset: { size: 20, sizeArg: 0, ...keyset } },
      // Size hole is the second parameter (preceded by a filter parameter).
      "notes/later": { key: "notes/later", args: [["enc"], ["enc"], ["cursor"]], allow: [], out: ["page", ["int", "n"]], keyset: { size: 20, sizeArg: 1, ...keyset } },
      // `Paged(size: Num(3), ..)`: constant size still slices at the keyset size.
      "notes/fixed": { key: "notes/fixed", args: [["cursor"]], allow: [], out: ["page", ["int", "n"]], keyset: { size: 3, ...keyset } },
    },
  };
  // Mock DB mimicking SQL `LIMIT <size> + 1`: returns size + 1 rows (4 rows for the fixed-size query).
  const rows = Array.from({ length: 50 }, (_, i) => ({ n: i + 1 }));
  const seen = [];
  const db = {
    async query(text, params, key) {
      seen.push([key, params]);
      if (key === "notes/fixed") return rows.slice(0, 4);
      const size = key === "notes/later" ? params[1] : params[0];
      return rows.slice(0, size + 1);
    },
  };
  const { makeContext } = runtime(spec);
  const ctx = makeContext({ record: { name: "notes" }, db, root: null, at: 0, seed: "s" });
  for (const size of [1, 5, 20]) {
    const got = await ctx.read("sized", [size, null]);
    const items = arrayOf(Page$Page$items(got));
    check(`size ${size}: ${size} items`, items.length === size, items.length);
    check(`size ${size}: next is set`, Page$Page$next(got) != null, Page$Page$next(got));
  }
  // Last page: fewer rows than size means no next cursor.
  const short = await ctx.read("sized", [100, null]);
  check("size above the rows: every row, no next", arrayOf(Page$Page$items(short)).length === 50 && Page$Page$next(short) == null, [arrayOf(Page$Page$items(short)).length, Page$Page$next(short)]);
  const later = await ctx.read("later", ["x", 5, null]);
  check("size hole after another hole: 5 items and next", arrayOf(Page$Page$items(later)).length === 5 && Page$Page$next(later) != null, [arrayOf(Page$Page$items(later)).length, Page$Page$next(later)]);
  const fixed = await ctx.read("fixed", null);
  check("a constant size still cuts at the keyset size", arrayOf(Page$Page$items(fixed)).length === 3 && Page$Page$next(fixed) != null, [arrayOf(Page$Page$items(fixed)).length, Page$Page$next(fixed)]);
  check("the size hole reaches SQL as given", JSON.stringify(seen[0]) === JSON.stringify(["notes/sized", [1, null]]), seen[0]);
}

const which = process.argv[2];
if (which === "host") await host();
else if (which === "page") await page();
else out.push("NG unknown check " + which);
console.log(out.join("\n"));
