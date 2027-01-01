// Verify runtime (`ctx.read`) disambiguates two imports of other Services' reads sharing the same name.
// Generated reads carry both owner and name via `read_of(ctx, owner, name, input)`.
// Run in a child Node process by `yumemi_0121_test_ffi.mjs`, emitting one ok / NG line per check (reads runtime.mjs from gleam build output).
import { runtime } from "../build/dev/javascript/yumemi/yumemi/server/runtime.mjs";
import { read, read_of } from "../build/dev/javascript/yumemi/yumemi/server/operations.mjs";

const out = [];
const check = (name, ok) => out.push((ok ? "ok " : "NG ") + name);
const hook = (label) => ({ hook: async (input) => ({ label, input }) });
const spec = {
  SQL: {}, c: {}, roots: {}, actors: {}, verbs: {}, manualVerbs: { names: new Set() }, connectors: {}, connectorNames: {},
  folds: {}, enqueues: {}, boundaries: new Set(), relationDecoders: {}, phaseModules: {}, drafts: {}, subjects: [],
  encoders: {}, carried: {},
  reads: { "feed_a/rows": hook("feed_a"), "feed_b/rows": hook("feed_b"), "timeline/own": hook("timeline") },
  // Regression: when timeline imports feed_b before feed_a, a name-only `rows` lookup used to hit feed_b first
  readAliases: { timeline: ["feed_b", "feed_a"] },
};
const { makeContext } = runtime(spec);
const ctx = makeContext({ record: { name: "timeline" }, db: null, root: null, at: 0, seed: "s" });

const a = await read_of(ctx, "feed_a", "rows", 1);
const b = await read_of(ctx, "feed_b", "rows", 2);
check("read_of runs the owner's query (a)", a.label === "feed_a" && a.input === 1);
check("read_of runs the owner's query (b)", b.label === "feed_b" && b.input === 2);
const own = await read_of(ctx, "timeline", "own", 3);
check("read_of of the record's own query", own.label === "timeline");
// Calls without an owner (older generated output or hand-written FFI) keep existing behavior
check("bare read still reads the record's own table", (await read(ctx, "own", 4)).label === "timeline");
check("bare read still follows readAliases", (await read(ctx, "rows", 5)).label === "feed_b");
let missing = null;
try { await read_of(ctx, "feed_c", "nothing", 6); } catch (error) { missing = String(error?.message); }
check("unknown read names the owner", missing === "unregistered read: feed_c/nothing");
// A missing name in the owner's table does not fall back to `readAliases` or a unique name match
let fallen = null;
try { fallen = await read_of(ctx, "feed_c", "rows", 8); } catch (error) { fallen = String(error?.message); }
check("an owner without the name does not fall back to readAliases", fallen === "unregistered read: feed_c/rows");
let unique = null;
try { unique = await read_of(ctx, "feed_a", "own", 9); } catch (error) { unique = String(error?.message); }
check("an owner without the name does not fall back to the only read of that name", unique === "unregistered read: feed_a/own");
// A ctx that resolves by name alone (e.g. app Durable Object or fake test ctx) receives the raw name unchanged
const seen = [];
await read_of({ read: (name, input) => { seen.push([name, input]); return null; } }, "feed_a", "rows", 7);
check("a name-only ctx gets the bare name", JSON.stringify(seen) === JSON.stringify([["rows", 7]]));

console.log(out.join("\n"));
