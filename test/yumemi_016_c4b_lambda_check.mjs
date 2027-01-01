// Tests the Lambda shell (`server/target/lambda.mjs`) with a fake `awslambda` matching observed runtime behavior.
// Run by `yumemi_016_c4b_test_ffi.mjs` in a child node process, printing one ok/NG per line.
// If `C4B_LAMBDA_MJS` is set, loads that file as the shell instead (useful for confirming regressions against an older shell).
//
// Two runtime behaviors simulated by the fake `awslambda`:
// - Closing after `HttpResponseStream.from` without writing any chunk discards status/headers and returns an empty 200 octet-stream.
// - Throwing inside a streamified handler resolves as a successful Invoke (no FunctionError, empty payload).
// Also tracks backpressure violations (writing before `drain` after `write` returns false).
import path from "node:path";
import { EventEmitter } from "node:events";
import { Writable } from "node:stream";
import { pathToFileURL } from "node:url";

const root = path.resolve(path.dirname(new URL(import.meta.url).pathname), "..");
const built = path.join(root, "build/dev/javascript/yumemi/yumemi/server");
const shellFile = process.env.C4B_LAMBDA_MJS || path.join(built, "target/lambda.mjs");
const { lambda } = await import(pathToFileURL(shellFile).href);
const { TargetError } = await import(pathToFileURL(path.join(path.dirname(shellFile), "../target.mjs")).href);
const out = [];
const check = (name, ok, detail = "") => out.push(`${ok ? "ok" : "NG"} ${name}${ok || detail === "" ? "" : ` ── ${typeof detail === "string" ? detail : JSON.stringify(detail)}`}`);
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

// -- Fake awslambda -------------------------------------------------------------
// Returns false from `write` every `highWater` bytes and emits `drain` on the next tick. `overrun` counts writes that did not wait for `drain`.
class FakeStream extends EventEmitter {
  constructor(highWater) {
    super();
    this.chunks = [];
    this.meta = null;
    this.ended = false;
    this.highWater = highWater;
    this.pending = 0;
    this.blocked = false;
    this.overrun = 0;
  }
  write(chunk) {
    if (this.ended) throw new Error("write after end");
    if (this.blocked) this.overrun += 1;
    const bytes = typeof chunk === "string" ? Buffer.from(chunk) : Buffer.from(chunk);
    this.chunks.push(bytes);
    this.pending += bytes.length;
    if (this.highWater && this.pending >= this.highWater) {
      this.pending = 0;
      this.blocked = true;
      setTimeout(() => {
        this.blocked = false;
        this.emit("drain");
      }, 1);
      return false;
    }
    return true;
  }
  end(chunk) {
    if (chunk !== undefined && chunk !== "") this.write(chunk);
    this.ended = true;
  }
}
const fakeAws = (highWater = 0) => {
  const invokes = [];
  return {
    invokes,
    HttpResponseStream: {
      from(stream, meta) {
        stream.meta = meta;
        return stream;
      },
    },
    streamifyResponse(fn) {
      return async (event, context = {}) => {
        const stream = new FakeStream(highWater);
        let thrown = null;
        try {
          await fn(event, stream, context);
        } catch (error) {
          // Runtime behavior: throwing does not set FunctionError; bytes written so far become the payload.
          thrown = error;
        }
        const body = Buffer.concat(stream.chunks);
        // Runtime behavior: closing without writing a chunk discards prelude and returns empty 200.
        const wrote = stream.chunks.length > 0;
        const http = stream.meta
          ? wrote
            ? { status: stream.meta.statusCode, headers: stream.meta.headers ?? {}, cookies: stream.meta.cookies ?? [], body }
            : { status: 200, headers: { "content-type": "application/octet-stream" }, cookies: [], body }
          : null;
        const result = { functionError: null, payload: body.toString(), http, thrown, overrun: stream.overrun };
        invokes.push(result);
        return result;
      };
    },
  };
};

// -- Fake handlers --------------------------------------------------------------
const SECRET = "origin-secret-0123456789";
const baseEnv = { AWS_REGION: "ap-northeast-1", YUMEMI_ORIGIN_SECRET: SECRET, API_HOST: "www.example.com" };
const httpEvent = (over = {}) => ({
  version: "2.0",
  rawPath: "/api/notes",
  rawQueryString: "",
  headers: { host: "abc.lambda-url.ap-northeast-1.on.aws", "x-forwarded-host": "www.example.com", "x-yumemi-origin-secret": SECRET },
  requestContext: { http: { method: "GET", path: "/api/notes" } },
  isBase64Encoded: false,
  ...over,
});
const record = (messageId, body) => ({ messageId, body, eventSource: "aws:sqs" });
const app = (impl = {}) => ({
  fetch: impl.fetch ?? (() => new Response("{}", { headers: { "content-type": "application/json" } })),
  deliver: impl.deliver ?? (async () => ({ retry: [] })),
  scheduled: impl.scheduled ?? (async () => {}),
});
const shell = (impl, extra = {}) => {
  const logs = [];
  const aws = fakeAws(extra.highWater ?? 0);
  const handler = lambda(app(impl), { env: baseEnv, awslambda: aws, log: (line) => logs.push(line), ...(extra.options ?? {}) });
  return { handler, logs, aws };
};
const SECRETISH = "値を含む message 0123";

// -- 1: SQS handler throws -> all messages returned in batchItemFailures ---------
{
  const after = [];
  const { handler, logs } = shell({
    deliver: async (_m, t) => {
      t.after(sleep(5).then(() => after.push("after")));
      throw new Error(SECRETISH);
    },
  });
  const r = await handler({ Records: [record("m1", '{"id":"a"}'), record("m2", '{"id":"b"}'), record("m3", "not json")] });
  const payload = JSON.parse(r.payload || "null");
  const ids = (payload?.batchItemFailures ?? []).map((x) => x.itemIdentifier).sort();
  check("SQS(streamify):deliver が投げたら、バッチの全件を batchItemFailures に返す(消えずに Queue が配り直す)", r.thrown === null && JSON.stringify(ids) === JSON.stringify(["m1", "m2", "m3"]), { payload: r.payload, thrown: r.thrown?.message });
  check("SQS(streamify):投げは値を含まない 1 行の log にし、after も待つ", logs.length === 1 && !logs[0].includes(SECRETISH) && JSON.parse(logs[0]).yumemi === "lambda.failed" && JSON.parse(logs[0]).entry === "sqs" && JSON.stringify(after) === JSON.stringify(["after"]), { logs, after });
}

// -- 2: Scheduler throws and unknown events log one line and return normally -----
{
  const { handler, logs } = shell({ scheduled: async () => { throw Object.assign(new Error(SECRETISH), { code: "boom_code" }); } });
  const r = await handler({ yumemi: "cron", cron: "0 16 * * *", at: "2026-11-12T16:00:00Z" });
  const line = logs[0] ? JSON.parse(logs[0]) : null;
  check("Scheduler(streamify):scheduled の投げを捕まえて正常に返し、値を含まない 1 行の log(code は載せる)", r.thrown === null && r.payload === "" && logs.length === 1 && line?.entry === "cron" && line?.code === "boom_code" && !logs[0].includes(SECRETISH), { thrown: r.thrown?.message, logs });
  const u = shell({});
  const r2 = await u.handler({ hello: 1 });
  check("知らない event(streamify):投げずに log の 1 行(実機では投げても成功に化けるので、見える所に残す)", r2.thrown === null && u.logs.length === 1 && JSON.parse(u.logs[0]).entry === "unknown", { thrown: r2.thrown?.message, logs: u.logs });
}

// -- 3: status and headers for empty-body responses ------------------------------
{
  const cases = [
    [403, {}],
    [302, { location: "https://www.example.com/next" }],
    [204, {}],
    [304, { etag: '"v1"' }],
  ];
  for (const [status, headers] of cases) {
    const { handler } = shell({ fetch: () => new Response(null, { status, headers }) });
    const r = await handler(httpEvent());
    const keep = Object.entries(headers).every(([k, v]) => r.http?.headers?.[k] === v);
    check(`Function URL(streamify):本文の無い ${status} が status と header(${Object.keys(headers).join("・") || "無し"})ごと届く`, r.http?.status === status && keep && r.http.body.length === 0, r.http && { status: r.http.status, headers: r.http.headers });
  }
  const { handler } = shell({});
  const r = await handler(httpEvent({ headers: { "x-forwarded-host": "www.example.com", "x-yumemi-origin-secret": "wrong" } }));
  check("Function URL(streamify):秘密が合わない殻自身の 403 が届く", r.http?.status === 403, r.http && { status: r.http.status });
  const c = shell({ fetch: () => { const h = new Headers(); h.append("set-cookie", "a=1"); return new Response(null, { status: 302, headers: { location: "/x", "set-cookie": "a=1" } }); } });
  const rc = await c.handler(httpEvent());
  check("Function URL(streamify):本文の無い 302 の set-cookie も届く", rc.http?.status === 302 && JSON.stringify(rc.http.cookies) === JSON.stringify(["a=1"]), rc.http);
}

// -- 4: app throw in Function URL returns 500 (never masked as 200) --------------
{
  const { handler, logs } = shell({ fetch: () => { throw new Error(SECRETISH); } });
  const r = await handler(httpEvent());
  check("Function URL(streamify):app.fetch が投げたら 500 を返し、値を含まない 1 行の log", r.http?.status === 500 && logs.length === 1 && JSON.parse(logs[0]).entry === "http" && !logs[0].includes(SECRETISH), { status: r.http?.status, logs });
}

// ── 5:backpressure ──────────────────────────────────────────────────────────
{
  const chunk = new Uint8Array(64 * 1024).fill(97);
  const body = new ReadableStream({
    start(controller) {
      for (let i = 0; i < 16; i++) controller.enqueue(chunk);
      controller.close();
    },
  });
  const { handler } = shell({ fetch: () => new Response(body, { headers: { "content-type": "text/plain" } }) }, { highWater: 128 * 1024 });
  const r = await handler(httpEvent());
  check("streaming:write が false を返したら drain を待ってから次を書く(1 MiB を 64 KiB ずつ、水位 128 KiB)", r.http?.status === 200 && r.http.body.length === 16 * 64 * 1024 && r.overrun === 0, { status: r.http?.status, length: r.http?.body.length, overrun: r.overrun });
}

// -- 6: shell does not truncate response bodies (enforced by Lambda itself) ------
{
  const size = 21 * 1024 * 1024;
  const declared = shell({ fetch: () => new Response("x".repeat(size), { headers: { "content-type": "text/plain", "content-length": String(size) } }) });
  const r = await declared.handler(httpEvent());
  check("上限:content-length が 21 MiB の本文を殻で 413 にせず、全部届ける", r.http?.status === 200 && r.http.body.length === size && declared.logs.length === 0, { status: r.http?.status, length: r.http?.body.length, logs: declared.logs });
  const chunk = new Uint8Array(64 * 1024).fill(98);
  const body = new ReadableStream({ start(c) { for (let i = 0; i < 400; i++) c.enqueue(chunk); c.close(); } });
  const run = shell({ fetch: () => new Response(body, { headers: { "content-type": "text/plain" } }) });
  const r2 = await run.handler(httpEvent());
  check("上限:長さの分からない本文(25 MiB)を途中で止めて閉じず、全部届ける", r2.http?.status === 200 && r2.http.body.length === 400 * 64 * 1024 && run.logs.length === 0, { length: r2.http?.body.length, logs: run.logs });
}

// -- 6b: resolves if stream closes or errors while waiting for drain -------------
for (const mode of ["destroy", "error"]) {
  let stream;
  const aws = {
    HttpResponseStream: { from(s) { return s; } },
    streamifyResponse(fn) {
      return async (event) => {
        stream = new Writable({ highWaterMark: 16, write(_chunk, _enc, cb) { setTimeout(cb, 5); } });
        stream.on("error", () => {}); // runtime error listener
        let n = 0;
        const write = stream.write.bind(stream);
        stream.write = (c) => { n++; const r = write(c); if (n === 3) setTimeout(() => (mode === "error" ? stream.destroy(new Error("x")) : stream.destroy()), 1); return r; };
        await fn(event, stream, {});
        return "returned";
      };
    },
  };
  const after = [];
  const chunk = new Uint8Array(64).fill(97);
  const handler = lambda(app({ fetch: (_r, t) => { t.after(sleep(1).then(() => after.push("after"))); return new Response(new ReadableStream({ start(c) { for (let i = 0; i < 50; i++) c.enqueue(chunk); c.close(); } }), { headers: { "content-type": "text/plain" } }); } }), { env: baseEnv, awslambda: aws, log: () => {} });
  const r = await Promise.race([handler(httpEvent()), sleep(2000).then(() => "HANG(2s)")]);
  check(`streaming:drain を待つ間に stream が ${mode} されたら、本文の残りを捨てて返り after も待つ`, r === "returned" && JSON.stringify(after) === JSON.stringify(["after"]), { result: r, after });
}

// -- 6c: TargetError in Function URL returns its status (503) --------------------
{
  const { handler, logs } = shell({ fetch: () => { throw new TargetError("secret_unreadable"); } });
  const r = await handler(httpEvent());
  check("Function URL(streamify):TargetError は error.status(503)、log の code は secret_unreadable", r.http?.status === 503 && logs.length === 1 && JSON.parse(logs[0]).code === "secret_unreadable", { status: r.http?.status, logs });
}

// -- 6d: failure log includes `name` only when string, `reason` only `unknown_cron` --
{
  const { handler, logs } = shell({ scheduled: async () => { throw Object.assign(new Error("x"), { name: { value: SECRETISH }, reason: SECRETISH }); } });
  await handler({ yumemi: "cron", cron: "0 16 * * *", at: "2026-11-12T16:00:00Z" });
  const line = logs[0] ? JSON.parse(logs[0]) : null;
  check("log:仕事が投げたものの name(字でない)と reason は載せない", logs.length === 1 && line?.name === null && !("reason" in line) && !logs[0].includes(SECRETISH), logs);
}

// -- 7: Scheduler event with cron expression not in table ------------------------
{
  const seen = [];
  const { handler, logs } = shell({ scheduled: async (e) => { seen.push(e.cron); } }, { options: { crons: [{ workers: "0 16 * * *", scheduler: "cron(0 16 * * ? *)" }] } });
  await handler({ yumemi: "cron", cron: "0 16 * * *", at: "2026-11-12T16:00:00Z" });
  await handler({ yumemi: "cron", cron: "*/5 * * * *", at: "2026-11-12T16:05:00Z" });
  check("crons:表の式は scheduled へ、表に無い式(古い版の予定の残り)は呼ばずに log の 1 行", JSON.stringify(seen) === JSON.stringify(["0 16 * * *"]) && logs.length === 1 && JSON.parse(logs[0]).entry === "cron" && JSON.parse(logs[0]).reason === "unknown_cron", { seen, logs });
}

// -- 8: build stamp included in log entries --------------------------------------
{
  const { handler, logs } = shell({}, { options: { build: { yumemi: "0.16.0", input: "abc123def456", targets: ["workers", "lambda"] } } });
  await handler({ hello: 1 });
  check("log:失敗の行に build の input を載せる(どの版の殻が落ちたかを log から引く)", logs.length === 1 && JSON.parse(logs[0]).input === "abc123def456", logs);
}

console.log(out.join("\n"));
process.exit(0);
