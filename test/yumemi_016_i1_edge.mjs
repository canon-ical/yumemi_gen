// Edge Worker placed in front of workerd (simulating Cloudflare edge routing). Receives `routes` from
// the two fixture `wrangler.jsonc` files via `ROUTES` (`[{pattern, worker}]`) and forwards to `APP` or `FACE`.
// GET/HEAD hits to the face Worker first check static assets (`ASSETS`, disk service), matching wrangler `assets` precedence.
// Requests matching no route return 404 `no route`.
// Requests to host `edge.test` at `/__i1/scheduled?cron=<expr>&at=<ms>` invoke the app Worker's `scheduled()` binding.
import { pickRoute } from './yumemi_016_i1_routes.mjs';

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (url.host === 'edge.test' && url.pathname === '/__i1/scheduled') {
      const result = await env.APP.scheduled({ cron: url.searchParams.get('cron'), scheduledTime: new Date(Number(url.searchParams.get('at'))) });
      return Response.json(result);
    }
    const worker = pickRoute(JSON.parse(env.ROUTES), url.host, url.pathname);
    if (worker === 'app') return env.APP.fetch(request);
    if (worker === 'face') {
      if (request.method === 'GET' || request.method === 'HEAD') {
        const asset = await env.ASSETS.fetch(new Request(new URL(url.pathname, 'http://assets.test'), { method: request.method }));
        if (asset.status === 200) return asset;
        await asset.body?.cancel();
      }
      return env.FACE.fetch(request);
    }
    return new Response('no route', { status: 404 });
  },
};
