// Tests two Hyperdrive / PostgreSQL fixes against a real local PostgreSQL.
// Emits one `ok <name>` / `NG <name> ── <reason>` per line; run in a child Node process by `yumemi_020_d2_test.gleam`.
// Entry point: `hyperdrive_guard_and_auth_failures_test`.
//
// 1. Read-cache guard (`postgres.mjs` `uncached`): prepends an unused CTE `_yumemi_fresh as (select random())` only
//    for reads sent over a Hyperdrive binding (`connectionString` object). URL strings (`postgres`) and Lambda
//    (`postgresPool`) are unchanged, as are writes, `BEGIN`, and `COMMIT`. Recorded via the TCP relay.
// 2. Rewritten queries return identical rows and columns (names and types) across leading comments/whitespace,
//    uppercase, `WITH`, `WITH RECURSIVE`, data-modifying CTEs, `VALUES`, `TABLE`, params, and `FOR UPDATE`.
//    All rewritten queries from `gen/fixtures/*/src/gen/sql.mjs` produce the same `PREPARE` outcome (ok or same SQLSTATE).
// 3. Post-connect ErrorResponse `28P01`, `28000`, `3D000` (as returned by Hyperdrive) are connection failures: 503,
//    `connector: "postgres"`. Simulated by letting startup reach real PostgreSQL and injecting ErrorResponse afterward.
// 4. Post-connect `58000` (Hyperdrive origin/DNS failure) is a connection failure. Statement `08P01` (wrong param count
//    from real PostgreSQL) remains a DB error without read retry. Startup `08P01` remains a connection failure.
//    Other class 58 (e.g. `58P01`) and class 08 codes keep existing behavior.
// - Starts PostgreSQL 18 (or the newest installed version) on a free port under `build/` and stops it by PID on exit.
// - Assertions check boolean/value properties only (sent SQL, rows, code, status, connector).
import fs from "node:fs";
import os from "node:os";
import net from "node:net";
import path from "node:path";
import { spawn, spawnSync } from "node:child_process";
import { fileURLToPath, pathToFileURL } from "node:url";
import { isDeepStrictEqual } from "node:util";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const load = (relative) => import(pathToFileURL(path.join(root, relative)).href);
const pg = (await load("node_modules/pg/lib/index.js")).default;
const postgresModule = await load("build/dev/javascript/yumemi/yumemi/server/postgres.mjs");
const { postgres, postgresPool, statementError, dropping } = postgresModule;
const uncached = postgresModule.uncached ?? ((text) => text);

const lines = [];
const check = (name, pass, why = "") => lines.push(pass ? `ok ${name}` : `NG ${name} ── ${why}`);
const show = (value) => { try { return JSON.stringify(value); } catch { return String(value); } };

// ── Stop child process (PostgreSQL) by PID ───────────────────────────────────
const children = [];
process.on("exit", () => { for (const child of children) { try { process.kill(child.pid, "SIGKILL"); } catch {} } });
for (const signal of ["SIGTERM", "SIGINT", "SIGHUP"]) process.on(signal, () => process.exit(1));
const freePort = () => new Promise((resolve) => { const s = net.createServer(); s.listen(0, "127.0.0.1", () => { const { port } = s.address(); s.close(() => resolve(port)); }); });

const versions = fs.readdirSync("/usr/lib/postgresql").map(Number).filter(Number.isInteger).sort((a, b) => a - b);
const version = versions.includes(18) ? 18 : versions.at(-1);
const bin = (name) => `/usr/lib/postgresql/${version}/bin/${name}`;
fs.mkdirSync(path.join(root, "build"), { recursive: true });
const work = fs.mkdtempSync(path.join(os.tmpdir(), "ym-pg-"));
process.on("exit", () => { try { fs.rmSync(work, { recursive: true, force: true }); } catch {} });
const data = path.join(work, "data");
const init = spawnSync(bin("initdb"), ["-D", data, "-U", "postgres", "--auth=trust", "--no-sync", "-E", "UTF8", "--locale=C"], { encoding: "utf8" });
if (init.status !== 0) { console.log(`NG initdb ── ${init.stderr}`); process.exit(0); }
const pgPort = await freePort();
const server = spawn(bin("postgres"), ["-D", data, "-p", String(pgPort), "-k", work, "-c", "listen_addresses=127.0.0.1", "-c", "fsync=off"], { stdio: ["ignore", "pipe", "pipe"] });
children.push(server);
await new Promise((resolve, reject) => {
  let log = "";
  const seen = (chunk) => { log += chunk; if (log.includes("ready to accept connections")) resolve(); };
  server.stdout.on("data", seen); server.stderr.on("data", seen);
  server.on("exit", (code) => reject(new Error(`postgres exited ${code}: ${log}`)));
});
const direct = `postgresql://postgres@127.0.0.1:${pgPort}/postgres`;
const admin = new pg.Client({ connectionString: direct });
await admin.connect();
await admin.query(`
  create table d2r2_t(n int not null);
  insert into d2r2_t values (3), (1), (2);
  create table d2r2_w(v text not null);
`);
const count = async (sql, params = []) => (await admin.query(sql, params)).rows[0].n;

// ── TCP relay ────────────────────────────────────────────────────────────────
// Parses client frames (first frame is untyped startup). Without `fail`, records Parse ('P') and Query ('Q') text
// in `sent` and forwards to DB. With `fail`, forwards startup to DB for real auth, then replies to subsequent
// Parse/Query with the `fail` SQLSTATE ErrorResponse and ReadyForQuery (simulating post-connect Hyperdrive errors).
// With `startup`, rejects startup directly with that SQLSTATE ErrorResponse and closes.
const message = (type, body) => { const head = Buffer.alloc(5); head.write(type, 0, "latin1"); head.writeInt32BE(body.length + 4, 1); return Buffer.concat([head, body]); };
const errorResponse = (code) => message("E", Buffer.concat([...["SERROR", "VERROR", `C${code}`, `M${code} from the relay`].map((field) => Buffer.from(field + "\0", "utf8")), Buffer.from([0])]));
const ready = message("Z", Buffer.from("I", "latin1"));
async function relayOn({ fail = null, startup = null } = {}) {
  const sent = [];
  const relayServer = net.createServer((client) => {
    const upstream = net.connect(pgPort, "127.0.0.1");
    const state = { buffer: Buffer.alloc(0), started: false };
    client.on("error", () => {}); upstream.on("error", () => {});
    client.on("close", () => upstream.destroy());
    upstream.on("close", () => client.destroy());
    upstream.on("data", (chunk) => client.write(chunk));
    client.on("data", (chunk) => {
      state.buffer = Buffer.concat([state.buffer, chunk]);
      for (;;) {
        if (!state.started) {
          if (state.buffer.length < 4) return;
          const length = state.buffer.readInt32BE(0);
          if (state.buffer.length < length) return;
          // With `startup`, reply to startup with ErrorResponse and close (server rejecting connection during connect).
          if (startup) { client.end(errorResponse(startup)); return; }
          upstream.write(state.buffer.subarray(0, length));
          state.buffer = state.buffer.subarray(length); state.started = true; continue;
        }
        if (state.buffer.length < 5) return;
        const type = String.fromCharCode(state.buffer[0]);
        const length = state.buffer.readInt32BE(1);
        if (state.buffer.length < 1 + length) return;
        const frame = state.buffer.subarray(0, 1 + length);
        const body = frame.subarray(5);
        state.buffer = state.buffer.subarray(1 + length);
        if (type === "P") { const name = body.indexOf(0); sent.push(body.subarray(name + 1, body.indexOf(0, name + 1)).toString("utf8")); }
        if (type === "Q") sent.push(body.subarray(0, body.indexOf(0)).toString("utf8"));
        if (!fail) { upstream.write(frame); continue; }
        if (type === "X") { client.destroy(); return; }
        if (type === "P" || type === "Q") client.write(errorResponse(fail));
        if (type === "S" || type === "Q") client.write(ready);
      }
    });
  });
  await new Promise((resolve) => relayServer.listen(0, "127.0.0.1", resolve));
  return { sent, server: relayServer, url: `postgresql://postgres@127.0.0.1:${relayServer.address().port}/postgres` };
}
const relays = [];
const relay = async (options) => { const made = await relayOn(options); relays.push(made.server); return made; };

const logs = [];
const quiet = async (work) => { const original = console.error; console.error = (line) => logs.push(String(line)); try { return await work(); } finally { console.error = original; } };
const caught = async (work) => { try { return { value: await quiet(work) }; } catch (error) { return { error }; } };
const sentWith = (sent, mark) => sent.filter((text) => text.includes(mark));
const fresh = "with _yumemi_fresh as (select random()) ";

check("postgres.mjs exports uncached", typeof postgresModule.uncached === "function", Object.keys(postgresModule).join(","));

// ── 1. Which connectors rewrite queries ──────────────────────────────────────
{
  const rec = await relay();
  const binding = postgres("HYPERDRIVE")({ HYPERDRIVE: { connectionString: rec.url } });
  const read = await caught(() => binding.query("select n from d2r2_t where n = $1 /* d2r2m_bind_read */", [2], "r2/read"));
  const [readText] = sentWith(rec.sent, "d2r2m_bind_read");
  check("binding: a read reaches the database with the volatile call in front (with _yumemi_fresh as (select random()) select …)", readText?.startsWith(fresh + "select n from d2r2_t") === true, show(readText));
  check("binding: the read answers its rows", isDeepStrictEqual(read.value, [{ n: 2 }]), show(read));
  const write = await caught(() => binding.query("insert into d2r2_w(v) values ($1) /* d2r2m_bind_write */", ["b1"], "r2/write"));
  check("binding: a write goes out unchanged", write.error === undefined && isDeepStrictEqual(sentWith(rec.sent, "d2r2m_bind_write"), ["insert into d2r2_w(v) values ($1) /* d2r2m_bind_write */"]), show({ error: write.error?.message, sent: sentWith(rec.sent, "d2r2m_bind_write") }));
  const before = rec.sent.length;
  const tx = await caught(() => binding.transaction([
    { sql: "insert into d2r2_w(v) values ($1) /* d2r2m_tx_write */", params: ["b2"], key: "r2/tx_write" },
    { sql: "select count(*)::int as c from d2r2_w where v = $1 /* d2r2m_tx_read */", params: ["b2"], key: "r2/tx_read" },
  ]));
  const txSent = rec.sent.slice(before);
  check("binding: in a transaction, BEGIN, COMMIT and the write go out unchanged and the read carries the call", isDeepStrictEqual(txSent, ["BEGIN", "insert into d2r2_w(v) values ($1) /* d2r2m_tx_write */", fresh + "select count(*)::int as c from d2r2_w where v = $1 /* d2r2m_tx_read */", "COMMIT"]), show(txSent));
  check("binding: the transaction's read sees its own write", isDeepStrictEqual(tx.value, [[], [{ c: 1 }]]), show(tx));

  const plain = postgres("DATABASE_URL")({ DATABASE_URL: rec.url });
  const plainRead = await caught(() => plain.query("select n from d2r2_t where n = $1 /* d2r2m_text_read */", [1], "r2/text"));
  check("connection string (Workers secret, node): a read goes out unchanged", isDeepStrictEqual(sentWith(rec.sent, "d2r2m_text_read"), ["select n from d2r2_t where n = $1 /* d2r2m_text_read */"]) && isDeepStrictEqual(plainRead.value, [{ n: 1 }]), show({ sent: sentWith(rec.sent, "d2r2m_text_read"), plainRead }));

  const pool = postgresPool("DATABASE_URL");
  const lambdaDb = pool({ DATABASE_URL: rec.url });
  const poolRead = await caught(() => lambdaDb.query("select n from d2r2_t where n = $1 /* d2r2m_pool_read */", [3], "r2/pool"));
  const poolTx = await caught(() => lambdaDb.transaction([{ sql: "select 1 as one /* d2r2m_pool_tx */", params: [], key: "r2/pool_tx" }]));
  check("Lambda (postgresPool): reads and transactions go out unchanged", isDeepStrictEqual(sentWith(rec.sent, "d2r2m_pool_read"), ["select n from d2r2_t where n = $1 /* d2r2m_pool_read */"]) && isDeepStrictEqual(sentWith(rec.sent, "d2r2m_pool_tx"), ["select 1 as one /* d2r2m_pool_tx */"]) && isDeepStrictEqual(poolRead.value, [{ n: 3 }]) && isDeepStrictEqual(poolTx.value, [[{ one: 1 }]]), show({ read: sentWith(rec.sent, "d2r2m_pool_read"), tx: sentWith(rec.sent, "d2r2m_pool_tx") }));
  check("no statement anywhere carries the old comment mark", !rec.sent.some((text) => text.includes("yumemi: random()")), show(rec.sent.filter((text) => text.includes("yumemi: random()"))));
}

// ── 2. Rewritten queries return identical rows and columns (real PostgreSQL) ─
{
  const shapes = [
    ["plain select", "select 1 as a, 'x'::text as b", []],
    ["leading comments and blanks", "/* lead */ -- a line\n  \t SELECT n FROM d2r2_t ORDER BY n", []],
    ["a nested comment in front", "/* outer /* nested */ still outer */ select count(*)::int as c from d2r2_t", []],
    ["upper-case WITH", "WITH a AS (SELECT n FROM d2r2_t) SELECT sum(n)::int AS s FROM a", []],
    ["WITH RECURSIVE", "with recursive t(n) as (values (1) union all select n + 1 from t where n < 5) select n from t", []],
    ["mixed case WITH, a comment, RECURSIVE and two CTEs", "With /* c */ Recursive t(n) as (select 1 union all select n + 1 from t where n < 3), u as (select 10 as m) select n, m from t, u order by n", []],
    ["VALUES", "values (1, 'a'), (2, 'b')", []],
    ["TABLE", "table d2r2_t", []],
    ["holes", "select $1::int + 1 as v, $2::text as s", [41, "x"]],
    ["a trailing semicolon", "select 2 as two;", []],
    ["a string with a comment-like body first in the select list", "select '/* x */ with' as s, n from d2r2_t order by n", []],
  ];
  for (const [name, text, params] of shapes) {
    const a = await caught(() => admin.query({ text, values: params, queryMode: "extended" }));
    const b = await caught(() => admin.query({ text: uncached(text), values: params, queryMode: "extended" }));
    const fields = (result) => result?.fields?.map((field) => [field.name, field.dataTypeID]);
    check(`PG ${version}: ${name} returns the same rows and columns after the call is added`, uncached(text) !== text && a.error === undefined && b.error === undefined && isDeepStrictEqual(a.value.rows, b.value.rows) && isDeepStrictEqual(fields(a.value), fields(b.value)), show({ text: uncached(text), a: a.error?.message ?? a.value?.rows, b: b.error?.message ?? b.value?.rows }));
  }
  // Data-modifying CTE: run in a transaction and roll back. Write executes once and returns identical rows.
  const writing = "with ins as (insert into d2r2_w(v) values ($1) returning v) select v from ins";
  const once = async (text) => {
    await admin.query("begin");
    try {
      const rows = (await admin.query({ text, values: ["cte"], queryMode: "extended" })).rows;
      return { rows, written: await count("select count(*)::int as n from d2r2_w where v = 'cte'") };
    } finally { await admin.query("rollback"); }
  };
  const a = await caught(() => once(writing));
  const b = await caught(() => once(uncached(writing)));
  check(`PG ${version}: a data-modifying CTE writes once and returns the same rows after the call is added`, uncached(writing).startsWith("with _yumemi_fresh as (select random()), ins as") && isDeepStrictEqual(a.value, { rows: [{ v: "cte" }], written: 1 }) && isDeepStrictEqual(a.value, b.value), show({ a, b }));
  await admin.query("begin");
  const locked = await caught(() => admin.query(uncached("select n from d2r2_t where n = 1 for update")));
  await admin.query("rollback");
  check(`PG ${version}: SELECT … FOR UPDATE keeps working`, isDeepStrictEqual(locked.value?.rows, [{ n: 1 }]), show(locked.error?.message));
  const untouched = ["insert into d2r2_w(v) values ($1)", "update d2r2_w set v = $1", "delete from d2r2_w", "BEGIN", "COMMIT", "(select 1)", "/* c */ insert into d2r2_w(v) values ('x')", "withdraw()", "selection()"];
  check("statements that do not start with SELECT, WITH, VALUES or TABLE are not changed", untouched.every((text) => uncached(text) === text), show(untouched.map((text) => uncached(text))));

  // Fixture reads: every rewritten statement produces the same `PREPARE` outcome as the original.
  const fixtures = fs.readdirSync(path.join(root, "gen/fixtures")).map((name) => path.join(root, "gen/fixtures", name, "src/gen/sql.mjs")).filter((file) => fs.existsSync(file));
  const outcome = async (text) => { try { await admin.query(`prepare d2r2_p as ${text}`); await admin.query("deallocate d2r2_p"); return "ok"; } catch (error) { return error.code ?? String(error.message); } };
  const differs = [];
  let changed = 0;
  for (const file of fixtures) {
    const { SQL } = await import(pathToFileURL(file).href);
    for (const [key, text] of Object.entries(SQL)) {
      if (uncached(text) === text) continue;
      changed++;
      const before = await outcome(text);
      const after = await outcome(uncached(text));
      if (before !== after || after === "42601") differs.push({ file: path.relative(root, file), key, before, after });
    }
  }
  check("every generated fixture statement the guard changes parses on PostgreSQL as before (PREPARE gives the same result)", fixtures.length > 0 && changed > 0 && differs.length === 0, show({ fixtures: fixtures.length, changed, differs: differs.slice(0, 5) }));
}

// ── 3. Post-connect `28P01`, `28000`, `3D000` are connection failures ──────────
{
  check("28P01, 28000 and 3D000 are connection failures (dropping)", ["28P01", "28000", "3D000"].every((code) => dropping(code)), show(["28P01", "28000", "3D000"].map((code) => dropping(code))));
  for (const code of ["28P01", "28000", "3D000"]) {
    const bad = await relay({ fail: code });
    const binding = postgres("HYPERDRIVE")({ HYPERDRIVE: { connectionString: bad.url } });
    const read = await caught(() => binding.query("select 1 as one", [], "r2/bad_read"));
    const write = await caught(() => binding.query("insert into d2r2_w(v) values ($1)", ["bad"], "r2/bad_write"));
    const tx = await caught(() => binding.transaction([{ sql: "insert into d2r2_w(v) values ($1)", params: ["bad"], key: "r2/bad_tx" }]));
    const shape = (error) => ({ status: error?.status, connector: error?.connector, code: error?.code, statement: statementError(error) });
    const want = { status: 503, connector: "postgres", code, statement: false };
    check(`binding: ${code} answered after connecting fails a read, a write and a transaction with 503 and connector postgres`, [read, write, tx].every((result) => isDeepStrictEqual(shape(result.error), want)), show([read, write, tx].map((result) => shape(result.error))));
    const lambdaDb = postgresPool("DATABASE_URL")({ DATABASE_URL: bad.url });
    const lambdaWrite = await caught(() => lambdaDb.query("insert into d2r2_w(v) values ($1)", ["bad"], "r2/bad_lambda"));
    check(`Lambda: ${code} answered after connecting is 503 with connector postgres`, isDeepStrictEqual(shape(lambdaWrite.error), want), show(shape(lambdaWrite.error)));
  }
  check("nothing reached the table through the failing relays", await count("select count(*)::int as n from d2r2_w where v = 'bad'") === 0);
}

// ── 4. `58000` is a connection failure; statement `08P01` is a DB error ────────
{
  const shape = (error) => ({ status: error?.status, connector: error?.connector, code: error?.code, statement: statementError(error) });
  check("58000 is a connection failure, 58P01 is not (dropping)", dropping("58000") === true && dropping("58P01") === false, show({ "58000": dropping("58000"), "58P01": dropping("58P01") }));
  check("08P01 is not dropping; the rest of class 08 still is", dropping("08P01") === false && ["08000", "08003", "08006", "08001", "08004"].every((code) => dropping(code)), show(["08P01", "08000", "08003", "08006", "08001", "08004"].map((code) => [code, dropping(code)])));
  {
    const bad = await relay({ fail: "58000" });
    const binding = postgres("HYPERDRIVE")({ HYPERDRIVE: { connectionString: bad.url } });
    const read = await caught(() => binding.query("select 1 as one", [], "r3/58_read"));
    const write = await caught(() => binding.query("insert into d2r2_w(v) values ($1)", ["bad58"], "r3/58_write"));
    const tx = await caught(() => binding.transaction([{ sql: "insert into d2r2_w(v) values ($1)", params: ["bad58"], key: "r3/58_tx" }]));
    const want = { status: 503, connector: "postgres", code: "58000", statement: false };
    check("binding: 58000 answered after connecting fails a read, a write and a transaction with 503 and connector postgres", [read, write, tx].every((result) => isDeepStrictEqual(shape(result.error), want)), show([read, write, tx].map((result) => shape(result.error))));
    const lambdaWrite = await caught(() => postgresPool("DATABASE_URL")({ DATABASE_URL: bad.url }).query("insert into d2r2_w(v) values ($1)", ["bad58"], "r3/58_lambda"));
    check("Lambda: 58000 answered after connecting is 503 with connector postgres", isDeepStrictEqual(shape(lambdaWrite.error), want), show(shape(lambdaWrite.error)));
  }
  {
    // Real PostgreSQL: send 1 param to a 0-param query -> Bind returns `08P01`. Relay forwards and records SQL.
    const rec = await relay();
    const want = { status: undefined, connector: undefined, code: "08P01", statement: true };
    const binding = postgres("HYPERDRIVE")({ HYPERDRIVE: { connectionString: rec.url } });
    const read = await caught(() => binding.query("select 1 as one /* d2r3m_bind_08p01 */", ["extra"], "r3/08p01_read"));
    check("binding: a read whose holes do not match gets PostgreSQL's 08P01 as a database error (no 503, no connector)", isDeepStrictEqual(shape(read.error), want), show(shape(read.error)));
    check("binding: that read is not tried again (sent once)", sentWith(rec.sent, "d2r3m_bind_08p01").length === 1, show(sentWith(rec.sent, "d2r3m_bind_08p01")));
    const plain = postgres("DATABASE_URL")({ DATABASE_URL: rec.url });
    const write = await caught(() => plain.query("insert into d2r2_w(v) values ('x08') /* d2r3m_text_08p01 */", ["extra"], "r3/08p01_write"));
    const tx = await caught(() => plain.transaction([{ sql: "insert into d2r2_w(v) values ('x08') /* d2r3m_tx_08p01 */", params: ["extra"], key: "r3/08p01_tx" }]));
    check("connection string: a write and a transaction whose holes do not match throw 08P01 as a database error", [write, tx].every((result) => isDeepStrictEqual(shape(result.error), want)), show([write, tx].map((result) => shape(result.error))));
    const lambdaDb = postgresPool("DATABASE_URL")({ DATABASE_URL: rec.url });
    const lambdaRead = await caught(() => lambdaDb.query("select 1 as one /* d2r3m_pool_08p01 */", ["extra"], "r3/08p01_pool"));
    check("Lambda: a read whose holes do not match throws 08P01 as a database error, sent once", isDeepStrictEqual(shape(lambdaRead.error), want) && sentWith(rec.sent, "d2r3m_pool_08p01").length === 1, show({ error: shape(lambdaRead.error), sent: sentWith(rec.sent, "d2r3m_pool_08p01") }));
    const after = await caught(() => lambdaDb.query("select 2 as two", [], "r3/08p01_after"));
    check("Lambda: the next statement after that 08P01 answers on a new connection", isDeepStrictEqual(after.value, [{ two: 2 }]), show(after.error?.message));
  }
  {
    // Startup `08P01` (rejected during connect) remains a connection failure.
    const refusing = await relay({ startup: "08P01" });
    const read = await caught(() => postgres("DATABASE_URL")({ DATABASE_URL: refusing.url }).query("select 1 as one", [], "r3/08p01_startup"));
    check("08P01 while connecting is still a connection failure (503, connector postgres)", isDeepStrictEqual(shape(read.error), { status: 503, connector: "postgres", code: "08P01", statement: false }), show(shape(read.error)));
  }
  check("nothing reached the table through r3's failing statements", await count("select count(*)::int as n from d2r2_w where v in ('bad58', 'x08')") === 0);
}

await admin.end();
for (const relayServer of relays) relayServer.close();
process.kill(server.pid, "SIGINT");
await new Promise((resolve) => server.on("exit", resolve));
console.log(lines.join("\n"));
process.exit(0);
