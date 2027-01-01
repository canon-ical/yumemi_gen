// Test API Worker run under workerd for live signals (bundled by `yumemi_live_check.mjs` with esbuild).
// Uses the real HTTP entry checks, runtime, and Cloudflare adapter (`handlers` and `YumemiLive` DO), with in-memory Map stubs
// for the app registry, roots, verbs, and DB.
// Notes fixture: `n1` is accessible to party-a and party-c; `n2` to party-a only; `n3` is public (`note_public`).
// Session cookies are `session=sa|sb|sc`; signed browser cookies come from `GET /_test/browser?id=...`.
// Entries: `www` (session, `/api`) and `ops` (API key, same prefix, host `OPS_HOST`, `Bearer yk_good` -> party-a).
// Test switches: `x-test-env` (`nobinding` / `nokey` / `shortkey` / `broken` / `slow` / `throws` / `sockthrows` / `rotated` /
// `newonly` / `shortprevious`), `x-test-host`, and `x-test-origin-hook`.
// Clock helpers: `GET /_test/expire?to=<dest>&now=<ms>` calls `expire(now)` directly; `x-test-now` on `noalarm` passes `now` to `publish(now)`.
import { Result$isOk, Result$Ok$0, Result$Error$0 } from '../build/dev/javascript/yumemi/gleam.mjs';
import { http } from '../build/dev/javascript/yumemi/yumemi/server/http.mjs';
import { runtime } from '../build/dev/javascript/yumemi/yumemi/server/runtime.mjs';
import { handlers, YumemiLive } from '../build/dev/javascript/yumemi/yumemi/server/worker.mjs';
import * as step from '../build/dev/javascript/yumemi/yumemi/step.mjs';
import * as verb from '../build/dev/javascript/yumemi/yumemi/verb.mjs';

export { YumemiLive };
// Variant without alarms (tests that `publish()` skips expired sockets before any alarm fires).
export class YumemiLiveNoAlarm extends YumemiLive { async schedule() {} }

const notes = new Map([
  ['n1', { id: 'n1', title: 'secret-title-1', owners: ['party-a', 'party-c'] }],
  ['n2', { id: 'n2', title: 'secret-title-2', owners: ['party-a'] }],
  ['n3', { id: 'n3', title: 'public-title-3', owners: [], public: true }],
]);
// Rows written by `step.reject`.
const rejects = [];
const sessions = { sa: 'party-a', sb: 'party-b', sc: 'party-c' };
// Call counters used by fake bindings (`slow` / `broken` / `throws` / `sockthrows`).
const calls = { slow: 0, slowDone: 0, broken: 0, throws: 0, sockthrows: 0, dbErrorLive: 0 };
// Current key for key rotation tests.
const NEW_KEY = 'test-live-key-new-fedcba9876543210fedcba9876543210';

function exec(key, params) {
  switch (key) {
    case 'note/root': {
      const note = notes.get(params[0]);
      return note && note.owners.includes(params[1]) ? [{ id: note.id, title: note.title }] : [];
    }
    case 'note/public_root': {
      const note = notes.get(params[0]);
      return note?.public ? [{ id: note.id, title: note.title }] : [];
    }
    case 'verb/edit_note': { const note = notes.get(params[0]); if (note) note.title = params[1]; return []; }
    case 'verb/reject_note': rejects.push(params[0]); return [];
    case 'framework/audit': return [];
  }
  throw new Error('unknown key ' + key);
}
const database = () => ({
  async query(_text, params, key) { return exec(key, params); },
  async transaction(operations) { return operations.map((x) => exec(x.key, x.params)); },
});

const tagged = (tag) => ({ tag });
const c = {
  tag: (value) => value?.tag,
  encode: (value) => (value && typeof value === 'object' ? JSON.parse(JSON.stringify(value)) : value ?? null),
  parse: (_scalar, value) => value, text: (value) => value, checked: (value) => value, unwrap: (value) => value,
  time: { datetime: (value) => value }, party: { parse: (value) => value },
  scalar: {}, er: {}, toList: (x) => x,
};
const Root$Root = (at, seed) => ({ at, seed });
const readArgs = (id) => ({ id });
const editArgs = (id, title) => ({ id, title });
const allow = [{ who: tagged('party'), at: tagged('any_phase'), owner: tagged('no_owner') }];
const anyone = [{ who: tagged('anyone'), at: tagged('any_phase'), owner: tagged('no_owner') }];
const service = (effect, Args$Args, logic, rule = allow) => ({ effect: tagged(effect), service: { allow: rule }, Args$Args, logic, requires: [] });
const registry = [
  { name: 'note_read', module: service('read', readArgs, (_a, _r, args) => step.done({ id: args.id })), root: { Root$Root }, method: 'GET', path: '/api/notes/:id', fields: ['id'], args: [['id', ['text']]] },
  { name: 'note_edit', module: service('write', editArgs, (_a, _r, args) => {
    if (args.title === 'refuse') return step.fail(tagged('refused'));
    // Writes only the reject verb (commits the transaction while returning a business failure).
    if (args.title === 'reject') return step.reject(verb.staged((ctx) => ctx.stage('reject_note', { id: args.id })), tagged('rejected'));
    // Throws after commit (while serializing the response body).
    if (args.title === 'throw-after') return step.apply(verb.staged((ctx) => ctx.stage('edit_note', { id: args.id, title: args.title })), () => step.done({ id: args.id, toJSON() { throw new Error('after commit'); } }));
    return step.apply(verb.staged((ctx) => ctx.stage('edit_note', { id: args.id, title: args.title })), () => step.done({ id: args.id }));
  }), root: { Root$Root }, method: 'PUT', path: '/api/notes/:id', fields: ['id', 'title'], args: [['id', ['text']], ['title', ['text']]] },
  { name: 'note_read_ops', credential: 'api_key', module: service('read', readArgs, (_a, _r, args) => step.done({ id: args.id })), root: { Root$Root }, method: 'GET', path: '/api/ops/notes/:id', fields: ['id'], args: [['id', ['text']]] },
  { name: 'note_public', module: service('read', readArgs, (_a, _r, args) => step.done({ id: args.id }), anyone), root: { Root$Root }, method: 'GET', path: '/api/public/:id', fields: ['id'], args: [['id', ['text']]] },
  // Reads not listed in the `live` map (no live token issued).
  { name: 'note_peek', module: service('read', readArgs, (_a, _r, args) => step.done({ id: args.id })), root: { Root$Root }, method: 'GET', path: '/api/peek/:id', fields: ['id'], args: [['id', ['text']]] },
  { name: 'note_open', module: service('read', readArgs, (_a, _r, args) => step.done({ id: args.id }), anyone), root: { Root$Root }, method: 'GET', path: '/api/open/:id', fields: ['id'], args: [['id', ['text']]] },
];
// Matches generated registry `live` shape (`note_peek` and `note_open` are intentionally omitted).
const live = { note_read: ['note', 'id'], note_edit: ['note', 'id'], note_public: ['note', 'id'], note_read_ops: ['note', 'id'] };
const roots = { note_read: { sql: 'note/root', params: ['arg:id', 'party'], values: [] }, note_edit: { sql: 'note/root', params: ['arg:id', 'party'], values: [] }, note_public: { sql: 'note/public_root', params: ['arg:id'], values: [] }, note_read_ops: { sql: 'note/root', params: ['arg:id', 'party'], values: [] }, note_peek: { sql: 'note/root', params: ['arg:id', 'party'], values: [] }, note_open: { sql: 'note/public_root', params: ['arg:id'], values: [] } };
const SQL = { 'note/root': '-- root', 'note/public_root': '-- public root', 'verb/edit_note': '-- edit', 'verb/reject_note': '-- reject', 'framework/audit': '-- audit' };
const rt = runtime({
  SQL, c, roots, actors: {}, manualVerbs: { names: new Set() }, connectors: {}, connectorNames: {}, folds: {}, enqueues: {},
  boundaries: new Set(), relationDecoders: {}, phaseModules: {}, encoders: {}, carried: {}, reads: {}, subjects: [],
  verbs: { edit_note: { key: 'verb/edit_note', params: [['f', 'id', null], ['f', 'title', null]] }, reject_note: { key: 'verb/reject_note', params: [['f', 'id', null]] } }, drafts: {},
});
rt.resolveSession = async (_db, id) => (sessions[id] ? { id, party: sessions[id] } : null);
rt.apiKeyHmac = async (_env, plain) => 'digest:' + plain;
rt.resolveApiKey = async (_db, digest) => (digest === 'digest:yk_good' ? { party: 'party-a' } : null);
const hooks = {
  origin: (s) => s.request.headers.get('x-test-origin-hook') ?? undefined,
  db_error: (s) => { if (s.live) calls.dbErrorLive++; return undefined; },
};
const h = http({ c, registry, live, attached: [], hosts: { www: 'WWW_HOST', ops: 'OPS_HOST' }, runtime: rt, roles: {}, ports: {}, accepted: {},
  args: {}, hooks, phaseGates: {}, apiKeyPattern: 'yk_[a-z]+',
  browserCookie: { cookie: 'yb', binding: 'BROWSER_KEY', maxAgeDays: 30, declarations: [] },
  entryCredential: (entry) => tagged(entry.name === 'ops' ? 'api_key' : 'session') });
const entries = [
  { name: 'www', hosts: ['WwwHost'], prefix: '/api', admit: tagged('anyone'), subject: tagged('any_subject'), services: tagged('all') },
  { name: 'ops', hosts: ['OpsHost'], prefix: '/api', admit: tagged('anyone'), subject: tagged('any_subject'), services: tagged('all') },
];

async function dispatch(input) {
  let result = await h.host(input, entries);
  for (const stage of [h.route, h.origin, h.browser, h.admit, h.resolve, h.subject, h.decode, h.judge]) {
    if (!Result$isOk(result)) return Result$Error$0(result);
    result = await stage(Result$Ok$0(result));
  }
  if (!Result$isOk(result)) return Result$Error$0(result);
  return h.execute(Result$Ok$0(result));
}
const worker = handlers({ dispatch, database, observe: () => {}, sweep: async () => 0, consume: async () => {} });

// Test env overrides; fake bindings count invocations.
function testEnv(base, mode, now) {
  const fake = (publish, fetch = () => new Response(null, { status: 500 })) => ({ idFromName: (name) => name, get: () => ({ publish, fetch }) });
  // Browser signing key shaped like a Secret Store binding (`.get()`).
  const env = { ...base, BROWSER_KEY: { get: async () => 'test-browser-key-0123456789abcdef0123456789' }, OPS_HOST: 'ops.test' };
  switch (mode) {
    case 'nobinding': { const { YUMEMI_LIVE, ...rest } = env; return rest; }
    case 'nokey': { const { YUMEMI_LIVE_KEY, ...rest } = env; return rest; }
    case 'shortkey': return { ...env, YUMEMI_LIVE_KEY: 'short' };
    // DO publish throws.
    case 'broken': return { ...env, YUMEMI_LIVE: fake(async () => { calls.broken++; throw new Error('do down'); }) };
    // DO publish sleeps 60s (verifies response returns before `slowDone` increments).
    case 'slow': return { ...env, YUMEMI_LIVE: fake(async () => { calls.slow++; await new Promise((resolve) => setTimeout(resolve, 60000)); calls.slowDone++; return 0; }) };
    // Namespace `idFromName` throws.
    case 'throws': return { ...env, YUMEMI_LIVE: { idFromName: () => { calls.throws++; throw new Error('namespace down'); }, get: () => { throw new Error('x'); } } };
    // DO fetch (socket accept) throws.
    case 'sockthrows': return { ...env, YUMEMI_LIVE: fake(async () => 0, async () => { calls.sockthrows++; throw new Error('do fetch down'); }) };
    // Key rotation: mid-rotation (`rotated`), rotated (`newonly`), and short previous key (`shortprevious`).
    case 'rotated': return { ...env, YUMEMI_LIVE_KEY: NEW_KEY, YUMEMI_LIVE_KEY_PREVIOUS: env.YUMEMI_LIVE_KEY };
    case 'newonly': return { ...env, YUMEMI_LIVE_KEY: NEW_KEY };
    // No-alarm DO variant; passes `now` to `publish(now)` when header is set.
    case 'noalarm': {
      const ns = env.YUMEMI_LIVE_NOALARM;
      if (now === null) return { ...env, YUMEMI_LIVE: ns };
      return { ...env, YUMEMI_LIVE: { idFromName: (name) => ns.idFromName(name), get: (id) => { const stub = ns.get(id); return { publish: () => stub.publish(now), fetch: (request) => stub.fetch(request) }; } } };
    }
    case 'shortprevious': return { ...env, YUMEMI_LIVE_KEY: NEW_KEY, YUMEMI_LIVE_KEY_PREVIOUS: 'short' };
  }
  return env;
}

export default {
  async fetch(request, env, execution) {
    const url = new URL(request.url);
    const clock = request.headers.get('x-test-now');
    const current = testEnv(env, request.headers.get('x-test-env'), clock === null ? null : Number(clock));
    if (url.pathname === '/_test/state') return Response.json({ notes: [...notes.values()], calls, rejects });
    // Calls the DO directly, bypassing the entrypoint (checks missing/expired internal expiry header rejection).
    if (url.pathname === '/_test/do') {
      const headers = new Headers(url.searchParams.has('upgrade') ? { upgrade: 'websocket' } : {});
      if (url.searchParams.has('exp')) headers.set('x-yumemi-live-exp', url.searchParams.get('exp'));
      const answer = await env.YUMEMI_LIVE.get(env.YUMEMI_LIVE.idFromName('note:direct')).fetch(new Request('https://yumemi-live.internal/socket', { headers }));
      return new Response(String(answer.status));
    }
    if (url.pathname === '/_test/expire') {
      const stub = env.YUMEMI_LIVE.get(env.YUMEMI_LIVE.idFromName(url.searchParams.get('to')));
      return Response.json(await stub.expire(Number(url.searchParams.get('now'))));
    }
    if (url.pathname === '/_test/browser') return new Response(await h.signBrowser(current, url.searchParams.get('id'), {}));
    const host = request.headers.get('x-test-host');
    if (host) { url.host = host; url.port = ''; request = new Request(url, request); }
    return worker.fetch(request, current, execution);
  },
};
