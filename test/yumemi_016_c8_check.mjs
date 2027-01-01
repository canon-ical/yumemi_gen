// Imports generated `shell.lambda.mjs` with bundled frontend faces and feeds fake Function URL events.
// Generates a copy of `gen/fixtures/article` (faces: public, admin) with `[Workers, Lambda]` using compiled
// `build/dev/javascript/yumemi_gen/yumemi_gen.mjs`, placing the shell in a mock build tree
// (`<work>/app/build/dev/javascript/app/gen/`, `yumemi` symlinked to yumemi build). Face entrypoints are stubbed at
// `<work>/app/<face>/build/dev/javascript/<face>/gen/shell.mjs` and static files under `LAMBDA_TASK_ROOT/static/<face>/`.
// App modules and DB are stubbed. A second tree tests `FaceEntry` (hand-written `admin/worker/entry.mjs` wrapping the generated shell).
// Prints one ok/NG per line.
import fs from "node:fs";
import path from "node:path";
import crypto from "node:crypto";
import { registerHooks } from "node:module";
import { pathToFileURL } from "node:url";

const root = path.resolve(path.dirname(new URL(import.meta.url).pathname), "..");
const work = path.join(root, "build", "c8-shell");
const out = [];
const check = (name, ok, detail = "") => out.push(`${ok ? "ok" : "NG"} ${name}${ok || detail === "" ? "" : ` ── ${typeof detail === "string" ? detail : JSON.stringify(detail)}`}`);

const gen = await import(pathToFileURL(path.join(root, "build/dev/javascript/yumemi_gen/yumemi_gen.mjs")).href);
const { Result$isOk, Result$Ok$0, Result$Error$0 } = await import(pathToFileURL(path.join(root, "build/dev/javascript/yumemi/gleam.mjs")).href);
const { arrayOf } = await import(pathToFileURL(path.join(root, "build/dev/javascript/yumemi/yumemi/server/codec.mjs")).href);
const { isTarget, envOf } = await import(pathToFileURL(path.join(root, "build/dev/javascript/yumemi/yumemi/server/target.mjs")).href);

fs.rmSync(work, { recursive: true, force: true });
fs.mkdirSync(work, { recursive: true });

// Generates a copy of `article` with target declaration (and optional hand-written files) and returns (shell_path, generated_files).
function tree(name, decl, extra = {}) {
  const src = path.join(work, `src-${name}`, "article");
  fs.cpSync(path.join(root, "gen/fixtures/article"), src, { recursive: true, filter: (s) => !/[\\/](build|node_modules)$/.test(s) });
  const server = path.join(src, "src/server.gleam");
  fs.writeFileSync(server, fs.readFileSync(server, "utf8").replace("pub const attached", `pub const targets: List(server.Target) = ${decl}\n\npub const attached`));
  for (const [p, t] of Object.entries(extra)) {
    fs.mkdirSync(path.dirname(path.join(src, p)), { recursive: true });
    fs.writeFileSync(path.join(src, p), t);
  }
  const made = gen.generate(src);
  const files = Result$isOk(made) ? arrayOf(Result$Ok$0(made)[0]) : [];
  const text = (p) => files.find((f) => f.path === p)?.text;
  const app = path.join(work, name);
  const javascript = path.join(app, "build/dev/javascript");
  const gendir = path.join(javascript, "app", "gen");
  fs.mkdirSync(path.join(gendir, "entry"), { recursive: true });
  fs.symlinkSync(path.join(root, "build/dev/javascript/yumemi"), path.join(javascript, "yumemi"));
  fs.writeFileSync(path.join(gendir, "shell.lambda.mjs"), text("src/gen/shell.lambda.mjs") ?? "");
  fs.writeFileSync(path.join(gendir, "build.mjs"), text("src/gen/build.mjs") ?? "");
  fs.writeFileSync(path.join(gendir, "entry/http.mjs"), `export async function dispatch(s){const c=globalThis.c8;c.dispatch.push({url:s.request.url,method:s.request.method,target:s.target});
 if(new URL(s.request.url).pathname==='/api/session'){c.order.push('app');return new Response('{"party":"p-1"}',{status:200,headers:{'content-type':'application/json'}});}
 return new Response('{"app":true}',{status:200,headers:{'content-type':'application/json'}});}\n`);
  fs.writeFileSync(path.join(gendir, "runtime.mjs"), `export async function run(){return [];}\nexport async function issueSession(){}\nexport async function resolveSession(){}\nexport async function revokeParty(){}\n`);
  fs.writeFileSync(path.join(gendir, "queue_runtime.mjs"), `export async function sweep(){return 0;}\nexport async function consume(){}\n`);
  // Stub generated face shell placed where the Lambda shell imports the face build.
  for (const face of ["public", "admin"]) {
    const dir = path.join(app, face, "build/dev/javascript", face, "gen");
    fs.mkdirSync(dir, { recursive: true });
    fs.writeFileSync(path.join(dir, "shell.mjs"), `export default {async fetch(request,env,ctx){const c=globalThis.c8;const u=new URL(request.url);c.face.push({face:${JSON.stringify(face)},url:request.url,method:request.method,env});
 if(u.pathname==='/through-app'){c.order.push('face:start');const r=await env.APP.fetch(new Request(new URL('/api/session',request.url),request));const body=await r.text();c.order.push('face:end');return new Response('face got '+body,{status:200,headers:{'content-type':'text/plain'}});}
 if(u.pathname==='/after'){ctx.waitUntil((async()=>{for(let i=0;i<50;i++)await new Promise(r=>setImmediate(r));c.order.push('after:done');})());}
 return new Response(${JSON.stringify(face)}+' face',{status:200,headers:{'content-type':'text/plain; charset=utf-8'}});}};\n`);
  }
  for (const [p, t] of Object.entries(extra)) {
    fs.mkdirSync(path.dirname(path.join(app, p)), { recursive: true });
    fs.writeFileSync(path.join(app, p), t);
  }
  return { gendir, made, files, text };
}

// -- Fake DB, Secrets Manager, and env ------------------------------------------
registerHooks({
  resolve(specifier, context, next) {
    const result = next(specifier, context);
    if (result.url.endsWith("/yumemi/server/driver.mjs")) {
      const fake = "export function database(){return {async query(){return [];},async transaction(ops){return ops.map(()=>[]);}};}";
      return { url: `data:text/javascript,${encodeURIComponent(fake)}`, shortCircuit: true };
    }
    return result;
  },
});
const SECRET = "origin-secret-for-the-c8-shell";
const bundle = path.join(work, "bundle");
Object.assign(process.env, { PUBLIC_HOST: "www.example.com", ADMIN_HOST: "admin.example.com", DATABASE_URL: "postgres://fake", AWS_ACCESS_KEY_ID: "ASIAEXAMPLE", AWS_SECRET_ACCESS_KEY: "aws-secret-example", AWS_SESSION_TOKEN: "token-example", AWS_REGION: "ap-northeast-1", LAMBDA_TASK_ROOT: bundle });
// Only Secrets Manager requests are expected on fetch; any face-to-app call hitting the network is recorded in `network`.
const network = [];
globalThis.fetch = async (url, init) => {
  const target = init?.headers?.["x-amz-target"];
  const body = JSON.parse(init?.body ?? "{}");
  if (target === "secretsmanager.GetSecretValue") {
    if (body.SecretId === "YUMEMI_ORIGIN_SECRET") return new Response(JSON.stringify({ SecretString: SECRET }), { status: 200, headers: { "content-type": "application/x-amz-json-1.1" } });
    return new Response(JSON.stringify({ __type: "ResourceNotFoundException" }), { status: 400, headers: { "content-type": "application/x-amz-json-1.1" } });
  }
  network.push(String(url?.url ?? url));
  return new Response("{}", { status: 500 });
};
const logs = [];
const error = console.error;
console.error = (line) => { logs.push(String(line)); if (process.env.C8_DEBUG) error(line); };
const reset = () => (globalThis.c8 = { dispatch: [], face: [], order: [] });

const event = (method, rawPath, host = "www.example.com", over = {}) => ({
  version: "2.0",
  rawPath,
  rawQueryString: "",
  headers: { host: "x.lambda-url.ap-northeast-1.on.aws", "x-forwarded-host": host, "x-yumemi-origin-secret": SECRET, ...(over.headers ?? {}) },
  requestContext: { http: { method, path: rawPath } },
  isBase64Encoded: false,
  ...(over.body ? { body: over.body } : {}),
});

// -- Tree 1: generated shell as face entrypoint --------------------------------
const first = tree("app1", "[server.Workers, server.Lambda(faces: [])]");
const shellText = first.text("src/gen/shell.lambda.mjs") ?? "";
check("生成:殻が 2 つの面を import し faces・statics を lambda に渡す", Result$isOk(first.made) && shellText.includes("import * as face_public from '../../../../../public/build/dev/javascript/public/gen/shell.mjs';") && shellText.endsWith("export const handler=lambda(app,{build,crons,secrets,count,sockets,faces,statics});\n"), Result$isOk(first.made) ? shellText.slice(-400) : JSON.stringify(Result$Error$0(first.made)));
// Place static files in the bundle directory (omits `article_font.css` to test missing-bundle behavior).
const statics = JSON.parse(first.text("src/gen/targets.json") ?? "{}").statics ?? [];
const fixtureCss = fs.readFileSync(path.join(root, "gen/fixtures/article/public/priv/static/fixture.css"));
const clientMjs = Buffer.from("export const client = 1;\n");
fs.mkdirSync(path.join(bundle, "static/public/_yumemi"), { recursive: true });
fs.writeFileSync(path.join(bundle, "static/public/fixture.css"), fixtureCss);
fs.writeFileSync(path.join(bundle, "static/public/_yumemi/client.mjs"), clientMjs);
const tableHash = /\['\/fixture\.css','text\/css; charset=utf-8','([0-9a-f]{12})'\]/.exec(shellText)?.[1];

reset();
const shell = await import(pathToFileURL(path.join(first.gendir, "shell.lambda.mjs")).href);
const send = (...args) => shell.handler(event(...args), {});
{
  reset();
  const api = await send("GET", "/api/articles");
  const media = await send("GET", "/media/a/b.png");
  check("振り分け:入口の prefix と media.path で始まる path は app(面を呼ばない)", api.statusCode === 200 && media.statusCode === 200 && globalThis.c8.dispatch.map((d) => d.url).join(",") === "https://www.example.com/api/articles,https://www.example.com/media/a/b.png" && globalThis.c8.face.length === 0, globalThis.c8);
  reset();
  const page = await send("GET", "/article/hello");
  check("振り分け:prefix の外の path は host の入口の面(public)、app は呼ばない", page.statusCode === 200 && page.body === "public face" && globalThis.c8.face.length === 1 && globalThis.c8.face[0].url === "https://www.example.com/article/hello" && globalThis.c8.dispatch.length === 0, { page, c8: globalThis.c8 });
  reset();
  const admin = await send("GET", "/", "admin.example.com");
  const adminApi = await send("GET", "/api/admin/articles", "admin.example.com");
  check("振り分け:admin の host は admin の面、admin の prefix は app", admin.body === "admin face" && globalThis.c8.face.map((f) => f.face).join(",") === "admin" && globalThis.c8.dispatch.map((d) => d.url).join(",") === "https://admin.example.com/api/admin/articles", { admin, c8: globalThis.c8 });
  reset();
  const unknown = await send("GET", "/article/hello", "evil.example.com");
  check("振り分け:知らない host は面を呼ばず app へ(app が今までどおり答える)", unknown.statusCode === 200 && globalThis.c8.face.length === 0 && globalThis.c8.dispatch.length === 1 && globalThis.c8.dispatch[0].url === "https://evil.example.com/article/hello", globalThis.c8);
  reset();
  const forged = await shell.handler(event("GET", "/article/hello", "www.example.com", { headers: { "x-yumemi-origin-secret": "wrong" } }), {});
  check("振り分け:origin の秘密が合わない要求は面にも app にも届かず 403", forged.statusCode === 403 && globalThis.c8.face.length === 0 && globalThis.c8.dispatch.length === 0, forged);
}
// -- Static files --------------------------------------------------------------
{
  reset();
  const css = await send("GET", "/fixture.css");
  check("静的な file:表の道は束の file を返す(content-type は表の text/css、ETag は表の hash、面も app も呼ばない)", css.statusCode === 200 && css.headers["content-type"] === "text/css; charset=utf-8" && css.headers.etag === `"${tableHash}"` && css.body === fixtureCss.toString("utf8") && css.headers["cache-control"] === "public, max-age=0, must-revalidate" && globalThis.c8.face.length === 0 && globalThis.c8.dispatch.length === 0, { headers: css.headers, tableHash, c8: globalThis.c8 });
  const again = await shell.handler(event("GET", "/fixture.css", "www.example.com", { headers: { "if-none-match": `W/"x", "${tableHash}"` } }), {});
  check("静的な file:If-None-Match が ETag と合えば 304(本文無し)", again.statusCode === 304 && again.body === "" && again.headers.etag === `"${tableHash}"`, again);
  const head = await send("HEAD", "/fixture.css");
  check("静的な file:HEAD は本文無しで content-length", head.statusCode === 200 && head.body === "" && head.headers["content-length"] === String(fixtureCss.length), head);
  const client = await send("GET", "/_yumemi/client.mjs");
  const digest = crypto.createHash("sha256").update(clientMjs).digest("hex").slice(0, 12);
  check("静的な file:hash の無い行(束ねた後に替わる client.mjs)は byte の sha256 を ETag に、content-type は text/javascript", client.statusCode === 200 && client.headers.etag === `"${digest}"` && client.headers["content-type"] === "text/javascript; charset=utf-8" && client.body === clientMjs.toString(), client.headers);
  reset();
  const post = await send("POST", "/fixture.css", "www.example.com", { body: "x" });
  const elsewhere = await send("GET", "/fixture.css", "admin.example.com");
  check("静的な file:GET・HEAD の外は面へ、表は面ごと(admin の host の /fixture.css は admin の面)", post.body === "public face" && elsewhere.body === "admin face" && globalThis.c8.face.map((f) => `${f.face}:${f.method}`).join(",") === "public:POST,admin:GET", globalThis.c8.face);
  reset();
  logs.length = 0;
  const missing = await send("GET", "/article_font.css");
  const line = logs.map((l) => { try { return JSON.parse(l); } catch { return null; } }).find((l) => l?.yumemi === "static.missing");
  check("静的な file:表にあって束に無い file は面へ渡し、値を含まない log の 1 行", missing.body === "public face" && line?.face === "public" && line?.path === "/article_font.css", { missing, logs });
  check("targets.json:statics は面ごとの dir と関数の束の置き場", statics.some((s) => s.face === "public" && s.from === "public/priv/static" && s.to === "static/public" && s.files === 4), statics);
}
// -- Face -> app ---------------------------------------------------------------
{
  reset();
  network.length = 0;
  const page = await send("GET", "/through-app");
  const c = globalThis.c8;
  const inner = c.dispatch[0];
  const env = c.face[0]?.env;
  check("面 → app:env.APP.fetch は同じ process の app.fetch(順は face:start → app → face:end、網へ出ない、Lambda の Target)", page.body === 'face got {"party":"p-1"}' && JSON.stringify(c.order) === JSON.stringify(["face:start", "app", "face:end"]) && network.length === 0 && c.dispatch.length === 1 && inner.url === "https://www.example.com/api/session" && isTarget(inner.target), { page, order: c.order, network, inner: inner?.url });
  check("面 → app:面の env は x.env と同じ字の写しに APP を差したもの(一時の鍵・Target の印を持たない)", typeof env?.APP?.fetch === "function" && env.PUBLIC_HOST === "www.example.com" && !("AWS_SESSION_TOKEN" in env) && env[envOf] === undefined && Object.entries(env).every(([k, v]) => k === "APP" || typeof v === "string"), env && Object.keys(env));
  reset();
  const after = await send("GET", "/after");
  check("面 → after:面の ctx.waitUntil の仕事は handler が返る前に済む(t.after)", after.body === "public face" && globalThis.c8.order.includes("after:done"), globalThis.c8.order);
}
// -- Tree 2: hand-written FaceEntry wrapper ------------------------------------
{
  const star = `import shell from "../build/dev/javascript/admin/gen/shell.mjs";\nexport default {async fetch(request, env, ctx) { globalThis.c8.order.push("star"); const response = await shell.fetch(request, env, ctx); const headers = new Headers(response.headers); headers.set("x-star", "1"); return new Response(response.body, {status: response.status, headers}); }};\n`;
  const second = tree("app2", '[server.Workers, server.Lambda(faces: [server.FaceEntry(face: "admin", module: "worker/entry")])]', { "admin/worker/entry.mjs": star });
  const starShell = await import(pathToFileURL(path.join(second.gendir, "shell.lambda.mjs")).href);
  reset();
  const wrapped = await starShell.handler(event("GET", "/", "admin.example.com"), {});
  const plain = await starShell.handler(event("GET", "/", "www.example.com"), {});
  check("FaceEntry:★ の入口が生成の shell を包む(admin は ★ を通り、public は生成の shell のまま)", Result$isOk(second.made) && wrapped.body === "admin face" && wrapped.headers["x-star"] === "1" && plain.body === "public face" && plain.headers["x-star"] === undefined && JSON.stringify(globalThis.c8.order) === JSON.stringify(["star"]) && globalThis.c8.face.map((f) => f.face).join(",") === "admin,public", { wrapped, order: globalThis.c8.order });
}

console.error = error;
console.log(out.join("\n"));
process.exit(0);
