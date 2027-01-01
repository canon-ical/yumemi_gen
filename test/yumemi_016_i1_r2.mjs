// Fake R2 binding for workerd (internal module of a wrapped binding). Maps `get`, `put`, `delete`, and `list`
// to the same path-style HTTP mock store used by Lambda S3 (`yumemi_016_i1_check.mjs`).
export default function (env) {
  const at = (key) => `${env.URL}/${key.split('/').map(encodeURIComponent).join('/')}`;
  return {
    async get(key) {
      const reply = await fetch(at(key));
      if (reply.status === 404) return null;
      if (!reply.ok) throw new Error(`r2 get ${reply.status}`);
      const bytes = new Uint8Array(await reply.arrayBuffer());
      const etag = reply.headers.get('etag')?.replaceAll('"', '') ?? null;
      return { key, size: bytes.byteLength, etag, httpEtag: etag ? `"${etag}"` : null, httpMetadata: { contentType: reply.headers.get('content-type') ?? undefined }, arrayBuffer: async () => bytes.buffer };
    },
    async put(key, body, options) {
      const reply = await fetch(at(key), { method: 'PUT', body, headers: options?.httpMetadata?.contentType ? { 'content-type': options.httpMetadata.contentType } : {} });
      if (!reply.ok) throw new Error(`r2 put ${reply.status}`);
      return { key };
    },
    async delete(key) { await fetch(at(key), { method: 'DELETE' }); },
    async list({ prefix } = {}) {
      const reply = await fetch(`${env.URL}?list-type=2&prefix=${encodeURIComponent(prefix ?? '')}&format=json`);
      const listed = await reply.json();
      return { objects: listed.keys.map((key) => ({ key, size: 0, uploaded: new Date(0) })), truncated: false };
    },
  };
}
