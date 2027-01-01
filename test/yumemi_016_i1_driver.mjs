// Shared fake DB driver for both targets. Substituted for `yumemi/server/driver.mjs` via esbuild alias
// in the Workers bundle and via Node `registerHooks` in the Lambda shell. Instead of SQL text, it POSTs
// keys (`<service>/<query>`, `framework/*`, `verb/*`) and params to `DATABASE_URL` (the HTTP server in `yumemi_016_i1_check.mjs`).
// Non-DB failures throw `connector: 'neon', status: 503` like `driver.mjs`; DB errors (5-char `code`) are rethrown as-is.
const send = async (env, body) => {
  let reply;
  try {
    reply = await fetch(String(env.DATABASE_URL), { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(body) });
  } catch (error) {
    throw Object.assign(new Error(String(error?.message ?? error)), { connector: 'neon', status: 503 });
  }
  const answer = await reply.json();
  if (answer.error) throw Object.assign(new Error(answer.error.message), { code: answer.error.code });
  return answer.result;
};
// Keyless statements such as `SELECT 1` (health check) use the leading text as the key.
const keyOf = (text, key) => key ?? `text:${String(text).trim().slice(0, 40)}`;

export function useSqlEndpoint() {}
export function database(env, observe = () => {}) {
  if (!env.DATABASE_URL) throw new Error('DATABASE_URL is missing');
  return {
    async query(text, params, key) {
      const rows = await send(env, { op: 'query', key: keyOf(text, key), params: params ?? [] });
      observe({ kind: 'query', key: keyOf(text, key) });
      return rows;
    },
    async transaction(operations) {
      if (!operations.length) return [];
      const result = await send(env, { op: 'transaction', ops: operations.map((x) => ({ key: keyOf(x.sql, x.key), params: x.params ?? [] })) });
      observe({ kind: 'transaction', statements: operations.length });
      return result;
    },
  };
}
