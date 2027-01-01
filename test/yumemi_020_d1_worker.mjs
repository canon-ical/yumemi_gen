// Worker exercising `postgres.mjs` on workerd (bundled by `yumemi_020_d1_check.mjs` with esbuild).
// `fetch`/`queue` use `worker.mjs` `handlers`, `health` uses `health.mjs`, `AppSystem` uses `appSystem`,
// and `cron` matches the generated shell's `scheduled` handler (`database(env)` created inside and passed to `waitUntil`).
// Uses `postgres('HYPERDRIVE')`, backed by the Hyperdrive binding configured in workerd.
import { handlers, appSystem } from '../build/dev/javascript/yumemi/yumemi/server/worker.mjs';
import { health } from '../build/dev/javascript/yumemi/yumemi/server/health.mjs';
import { postgres } from '../build/dev/javascript/yumemi/yumemi/server/postgres.mjs';

const database = postgres('HYPERDRIVE');
const observe = () => {};
const json = (value, status = 200) => new Response(JSON.stringify(value), { status, headers: { 'content-type': 'application/json' } });
const failed = error => json({ status: error.status ?? null, connector: error.connector ?? null, code: error.code ?? null, constraint: error.constraint ?? null }, 599);
const after = (db, tag) => db.query('insert into d1_after(tag) values ($1)', [tag], 'd1/after');

async function dispatch({ request, db }) {
 const url = new URL(request.url);
 const tag = url.searchParams.get('tag') ?? '';
 try {
  switch (url.pathname) {
   case '/rows': return json(await db.query(`select '2024-02-29'::date as d, '{"a":[1,{"b":null}]}'::jsonb as j, array[1,2,3]::int[] as a, 9007199254740993::bigint as b, '2024-01-02T03:04:05.678Z'::timestamptz as t, null::text as n, 1.50::numeric as num, $1::int[] as pa, $2::text as pn, $3::jsonb as pj, $4::text as pv`, [[4, 5], null, JSON.stringify({ x: [1, 'y'] }), '[0.5,1,-2]'], 'd1/rows'));
   // Write: inserts an outbox row (`recording` triggers the post-response sweep) and a regular row in one transaction.
   case '/tx': return json(await db.transaction([
    { sql: 'insert into framework.outbox(id) values ($1)', params: [tag], key: 'd1/outbox' },
    { sql: 'insert into d1_rows(tag) values ($1) returning tag', params: [tag], key: 'd1/rows' },
   ]));
   case '/tx-unique': return json(await db.transaction([
    { sql: 'insert into d1_rows(tag) values ($1)', params: [tag], key: 'd1/rows' },
    { sql: 'insert into d1_unique(name) values ($1)', params: ['taken'], key: 'd1/unique' },
   ]));
   case '/tx-cut': return json(await db.transaction([
    { sql: 'insert into d1_rows(tag) values ($1)', params: [tag], key: 'd1/rows' },
    { sql: 'insert into d1_rows(tag) values ($1) /* d1_cut_tx_worker */', params: [tag + '-2'], key: 'd1/rows' },
   ]));
   case '/read-cut': return json(await db.query('select count(*)::int as n from d1_rows where tag = $1 /* d1_cut_read_worker */', [tag], 'd1/read'));
   case '/parallel': return json(await Promise.all(Array.from({ length: 8 }, (_, i) => db.query('select $1::int as i', [i], 'd1/parallel'))));
   default: return json({ path: url.pathname }, 404);
  }
 } catch (error) { return failed(error); }
}

const h = health({ build: { yumemi: 'd1', input: 'd1' }, target: 'workers', prefixes: [''] });
const worker = handlers({
 dispatch, database, observe, health: h,
 // Post-response work (`t.after` = `waitUntil`) executes one write using the request's `db`.
 sweep: db => after(db, 'after'),
 consume: (body, db) => after(db, body.tag),
});

export const AppSystem = appSystem({
 database, observe, run: () => {}, resolveSession: async () => null, revokeParty: async () => 0,
 issueSession: async (db, party) => { await after(db, 'system:' + party); return { id: party }; },
});

export default {
 fetch: worker.fetch,
 queue: worker.queue,
 async scheduled(controller, env, execution) {
  const db = database(env, observe);
  execution.waitUntil(after(db, 'cron'));
 },
};
