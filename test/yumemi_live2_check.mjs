// Playwright test suite for the `Live` block client runtime (`src/yumemi/front/live_block.mjs`).
// An in-process Node HTTP server serves shell-shaped pages (`<yumemi-live name edge token>`),
// the fragment endpoint (`x-yumemi-block`), a hand-rolled WebSocket endpoint, and a write endpoint.
// Pages load `interactive.mjs` and `live_block.mjs` directly and report one ok/NG line per check.
// The generated shell's fragment endpoint is covered by `yumemi_live2_shell_check.mjs`.
import http from "node:http";
import crypto from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { createRequire } from "node:module";

const require = createRequire(import.meta.url);
const { chromium, webkit } = require("playwright-core");
const root = path.resolve(path.dirname(new URL(import.meta.url).pathname), "..");

const out = [];
const check = (name, ok, detail = "") => {
  out.push(`${ok ? "ok" : "NG"} ${name}${ok || detail === "" ? "" : ` ── ${detail}`}`);
};
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
async function until(fn, ms = 5000) {
  const end = Date.now() + ms;
  while (Date.now() < end) {
    if (await fn()) return true;
    await sleep(25);
  }
  return false;
}

// ── Test server ────────────────────────────────────────────────────────────────

const state = {
  lines: [],
  title: "最初の名前",
  gate: "pass", // pass | redirect | notfound
  ttl: 3600,
  pageLoads: 0,
  fragments: 0,
  tokens: new Set(),
  sockets: new Set(),
  opened: [],
  openedAt: [],
  fragmentLog: [],
  refusals: 0,
  closeOnOpen: null,
  banner: false,
  sibling: false,
  holdingUpgrade: false,
  heldUpgrades: [],
  holding: false,
  held: [],
};
let seq = 0;
function reset(count = 5) {
  state.lines = [];
  seq = 0;
  for (let i = 0; i < count; i += 1) addLine(`発言 ${i + 1}`);
  state.title = "最初の名前";
  state.gate = "pass";
  state.ttl = 3600;
  state.pageLoads = 0;
  state.fragments = 0;
  state.refusals = 0;
  state.opened = [];
  state.openedAt = [];
  state.fragmentLog = [];
  state.closeOnOpen = null;
  state.banner = false;
  state.sibling = false;
  state.holdingUpgrade = false;
  state.heldUpgrades = [];
  state.holding = false;
  state.held = [];
}
/// Release held fragment requests.
function release() {
  state.holding = false;
  for (const resolve of state.held.splice(0)) resolve();
}
/// Release held WebSocket upgrade requests.
function releaseUpgrades() {
  state.holdingUpgrade = false;
  for (const resolve of state.heldUpgrades.splice(0)) resolve();
}
function addLine(body, { front = false, fresh = false } = {}) {
  seq += 1;
  const line = { id: `m${seq}`, body, fresh };
  if (front) state.lines.unshift(line);
  else state.lines.push(line);
  return line;
}

const b64 = (value) => Buffer.from(value).toString("base64url");
function issue(ttl = state.ttl) {
  const token = `${b64(JSON.stringify({ to: "chat:1", party: null, exp: Math.floor(Date.now() / 1000) + ttl }))}.${crypto.randomBytes(8).toString("base64url")}`;
  state.tokens.add(token);
  return token;
}
const escapeHtml = (value) => String(value).replaceAll("&", "&amp;").replaceAll("<", "&lt;").replaceAll(">", "&gt;").replaceAll('"', "&quot;");

function blockHtml(edge, token) {
  const order = edge === "top" ? [...state.lines].reverse() : state.lines;
  const lines = order.map((line) =>
    `<li class="c-line${line.fresh ? " c-new" : ""}" data-yumemi-key="${line.id}"><p>${escapeHtml(line.body)}</p>`
    + `<details data-r="${line.id}"><summary>通報</summary><report-file data-yumemi-island data-yumemi-args="${escapeHtml(JSON.stringify({ report_file: { message: line.id } }))}"><form method="dialog"><fieldset><textarea name="report_file.reason"></textarea></fieldset></form></report-file></details></li>`).join("");
  const nameArgs = escapeHtml(JSON.stringify({ name_edit: { name: state.title } }));
  // `banner`: conditional `<p>` (with another `<p class="c-foot">` after it). `sibling`: keyless sibling sharing the same tag.
  return `<yumemi-live name="thread" token="${token}" edge="${edge}"><section class="c-shell"><h1 class="c-title">${escapeHtml(state.title)}</h1>`
    + (state.banner ? `<p class="c-banner">相手が退会しました</p>` : "")
    + `<name-edit data-yumemi-island data-yumemi-args="${nameArgs}"><form method="dialog"><fieldset><input id="name" name="name_edit.name" value="${escapeHtml(state.title)}"></fieldset></form></name-edit>`
    + `<ol class="c-lines">${lines}</ol>`
    + `<button type="button" class="c-fresh" data-yumemi-fresh hidden>新しい発言があります</button>`
    + `<yumemi-escape name="probe"></yumemi-escape>`
    + (state.sibling ? `<div class="c-x">X</div>` : "")
    + `<div class="c-note">送りの注意</div>`
    + `<div class="c-send"><chat-compose data-yumemi-island data-yumemi-args="${escapeHtml(JSON.stringify({ message_send: { chat: "1" } }))}"><form method="dialog"><fieldset><textarea id="compose" name="message_send.body"></textarea><button type="submit" data-yumemi-send="message_send">送る</button></fieldset></form></chat-compose></div>`
    + `<input id="memo" name="memo" value="">`
    + `<a href="/chat/1">新着を読み込む</a><p class="c-foot">foot</p></section></yumemi-live>`;
}

// Page `<style>` contains only classes rendered initially; `.c-new` exists only in fragments with fresh rows.
const pageCss = ".c-line{min-height:120px;margin:0}.c-fresh{position:sticky;bottom:0}yumemi-live{display:contents}[data-yumemi-fresh][hidden]{display:none!important}";
const fragmentCss = (edge) => (state.lines.some((line) => line.fresh) ? ".c-new{color:rgb(255, 0, 0)}" : "") + ".c-line{min-height:120px;margin:0}" + (edge ? "" : "");

function pageHtml(edge) {
  return `<!doctype html><html lang="ja"><head><meta charset="utf-8"><title>chat</title><script type="module" src="/_yumemi/client.mjs"></script></head>`
    + `<body><style>${pageCss}</style>${blockHtml(edge, issue(state.pageTtl ?? state.ttl))}</body></html>`;
}

const clientMjs = `import { start as startInteractive } from "/src/interactive.mjs";
import { block as liveBlock, start as startLive } from "/src/live_block.mjs";
const send = { method: "POST", path: "/api/chats/1/messages", read: false, upload: false, accepted: false, entry: false, args: [{ name: "chat", wire: "text", blob: false }, { name: "body", wire: "text", blob: false }], refused: [], requires: [], slots: {}, ok: { then: "stay" }, error: { then: "stay" } };
startInteractive({
  components: { "chat-compose": { services: { message_send: send } }, "report-file": { services: {} }, "name-edit": { services: {} } },
  escapes: { probe: (element, yumemi) => { globalThis.__yumemi = yumemi; element.dataset.mounted = "1"; } },
  yumemi: { block: liveBlock },
  go: null, reload: null,
});
startLive({ socket: "/api/_yumemi/live", reload: null });
`;

function frame(text) {
  const payload = Buffer.from(text);
  return Buffer.concat([Buffer.from([0x81, payload.length]), payload]);
}
function closeFrame(code) {
  return Buffer.from([0x88, 2, (code >> 8) & 0xff, code & 0xff]);
}
function signal() {
  for (const socket of state.sockets) socket.write(frame("1"));
}
function closeAll(code) {
  for (const socket of [...state.sockets]) {
    socket.write(closeFrame(code));
    socket.end();
    state.sockets.delete(socket);
  }
}

const server = http.createServer(async (request, response) => {
  const url = new URL(request.url, "http://localhost");
  if (url.pathname === "/_yumemi/client.mjs") {
    response.writeHead(200, { "content-type": "text/javascript" });
    return response.end(clientMjs);
  }
  if (url.pathname.startsWith("/src/")) {
    response.writeHead(200, { "content-type": "text/javascript" });
    return response.end(fs.readFileSync(path.join(root, "build/dev/javascript/yumemi/yumemi/front", path.basename(url.pathname))));
  }
  if (url.pathname === "/chat/1" && request.method === "GET") {
    const edge = url.searchParams.get("edge") ?? "bottom";
    const block = request.headers["x-yumemi-block"];
    if (block === undefined) {
      state.pageLoads += 1;
      response.writeHead(200, { "content-type": "text/html; charset=utf-8" });
      return response.end(pageHtml(edge));
    }
    state.fragments += 1;
    state.fragmentLog.push({ t: Date.now(), search: url.search });
    if (state.holding) await new Promise((resolve) => state.held.push(resolve));
    if (state.gate === "unavailable") {
      response.writeHead(503, { "content-type": "text/plain" });
      return response.end("unavailable");
    }
    if (state.gate === "drop") {
      request.socket.destroy();
      return;
    }
    if (state.gate === "redirect") {
      response.writeHead(302, { location: "/login" });
      return response.end();
    }
    if (state.gate === "notfound" || block !== "thread") {
      response.writeHead(404, { "content-type": "text/plain" });
      return response.end("not found");
    }
    response.writeHead(200, { "content-type": "text/html; charset=utf-8", "cache-control": "no-store" });
    return response.end(`<style>${fragmentCss(edge)}</style>${blockHtml(edge, issue())}`);
  }
  if (url.pathname === "/api/chats/1/messages" && request.method === "POST") {
    let body = "";
    for await (const chunk of request) body += chunk;
    addLine(JSON.parse(body).body);
    response.writeHead(200, { "content-type": "application/json" });
    response.end("{}");
    signal();
    return;
  }
  if (url.pathname === "/login") {
    response.writeHead(200, { "content-type": "text/html" });
    return response.end("<!doctype html><p>login</p>");
  }
  response.writeHead(404);
  response.end();
});
server.on("upgrade", async (request, socket) => {
  if (state.holdingUpgrade) await new Promise((resolve) => state.heldUpgrades.push(resolve));
  const url = new URL(request.url, "http://localhost");
  const token = url.searchParams.get("token");
  const origin = request.headers.origin;
  let exp = 0;
  try { exp = JSON.parse(Buffer.from(token.split(".")[0], "base64url")).exp; } catch (_error) {}
  if (url.pathname !== "/api/_yumemi/live" || !state.tokens.has(token) || exp * 1000 <= Date.now() || origin !== `http://127.0.0.1:${port}`) {
    state.refusals += 1;
    socket.end("HTTP/1.1 403 Forbidden\r\ncontent-length: 0\r\n\r\n");
    return;
  }
  const accept = crypto.createHash("sha1").update(request.headers["sec-websocket-key"] + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").digest("base64");
  socket.write(`HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: ${accept}\r\n\r\n`);
  state.opened.push(token);
  state.openedAt.push(Date.now());
  if (state.closeOnOpen !== null) {
    socket.write(closeFrame(state.closeOnOpen));
    socket.end();
    return;
  }
  state.sockets.add(socket);
  socket.on("data", (data) => {
    if ((data[0] & 0x0f) === 0x8) {
      state.sockets.delete(socket);
      socket.end(closeFrame(1000));
    }
  });
  socket.on("close", () => state.sockets.delete(socket));
  socket.on("error", () => state.sockets.delete(socket));
});
await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
const port = server.address().port;
const base = `http://127.0.0.1:${port}`;

// ── Page helpers ───────────────────────────────────────────────────────────────

/// Open the page and wait for the WebSocket and its initial post-open refresh to complete.
async function open(browser, { edge = "bottom", viewport = { width: 420, height: 520 }, js = true, init = null } = {}) {
  const context = await browser.newContext({ viewport, javaScriptEnabled: js });
  if (js) {
    await context.addInitScript(() => {
      globalThis.__appliedCount = 0;
      document.addEventListener("yumemi-live-applied", () => { globalThis.__appliedCount += 1; }, true);
    });
  }
  if (init) await context.addInitScript(init);
  const page = await context.newPage();
  const errors = [];
  page.on("pageerror", (error) => errors.push(String(error)));
  const before = state.opened.length;
  await page.goto(`${base}/chat/1?edge=${edge}`);
  if (js) {
    await until(() => state.opened.length > before);
    await until(() => page.evaluate(() => globalThis.__appliedCount > 0));
  }
  return { context, page, errors };
}
/// Arm a promise on the page resolving on the next `yumemi-live-applied` event.
async function armApplied(page) {
  await page.evaluate(() => {
    globalThis.__applied = new Promise((resolve) => {
      document.querySelector("yumemi-live").addEventListener("yumemi-live-applied", (event) => resolve(event.detail), { once: true });
    });
  });
}
async function applied(page) {
  return page.evaluate(() => Promise.race([globalThis.__applied, new Promise((resolve) => setTimeout(() => resolve("timeout"), 5000))]));
}
/// True when `<yumemi-live>` is idle: socket open with no pending jitter, fetch, retry, or refetch timers.
const quiet = (page, selector = "yumemi-live") => page.evaluate((selector) => {
  const el = document.querySelector(selector);
  return el !== null && el.yumemiWaiting === null && el.yumemiFetching === null && el.yumemiRetry === null && el.yumemiRefetch === null && el.yumemiSocket?.readyState === 1;
}, selector);
const remaining = (page) => page.evaluate(() => { const s = document.scrollingElement; return s.scrollHeight - s.scrollTop - s.clientHeight; });
const scrollTop = (page) => page.evaluate(() => document.scrollingElement.scrollTop);
const freshShown = (page) => page.evaluate(() => !document.querySelector("[data-yumemi-fresh]").hidden);
async function push(page, body, options = {}) {
  await armApplied(page);
  addLine(body, options);
  signal();
  return applied(page);
}

const chrome = await chromium.launch();
try {
  // 1. Two parties: incoming messages appear while composing with IME (via CDP).
  reset();
  {
    const a = await open(chrome);
    const b = await open(chrome);
    await a.page.evaluate(() => {
      globalThis.events = [];
      for (const type of ["compositionstart", "compositionupdate", "compositionend", "blur", "focusout"]) {
        document.addEventListener(type, (event) => globalThis.events.push(type + (event.data !== undefined && event.data !== null ? ":" + event.data : "")), true);
      }
    });
    await a.page.click("#compose");
    await a.page.keyboard.type("書きかけ");
    const cdp = await a.context.newCDPSession(a.page);
    await cdp.send("Input.imeSetComposition", { text: "にほんご", selectionStart: 4, selectionEnd: 4 });
    const composing = await a.page.$eval("#compose", (t) => t.value);
    await armApplied(a.page);
    await b.page.fill("#compose", "こんにちは、届きますか");
    await b.page.click("[data-yumemi-send]");
    const log = await applied(a.page);
    const mid = await a.page.evaluate(() => ({
      value: document.querySelector("#compose").value,
      active: document.activeElement?.id,
      last: [...document.querySelectorAll(".c-line p")].at(-1)?.textContent,
      events: [...globalThis.events],
    }));
    await cdp.send("Input.insertText", { text: "日本語" });
    const after = await a.page.evaluate(() => ({ value: document.querySelector("#compose").value, events: [...globalThis.events] }));
    check("ime: the other party's message arrives in the open page", log !== "timeout" && mid.last === "こんにちは、届きますか", JSON.stringify(mid.last));
    check("ime: composing text survives the morph", composing === "書きかけにほんご" && mid.value === "書きかけにほんご", JSON.stringify({ composing, mid: mid.value }));
    check("ime: focus stays in the compose box (no blur / focusout)", mid.active === "compose" && !mid.events.some((e) => e === "blur" || e === "focusout"), JSON.stringify(mid));
    check("ime: commit after the morph gives 書きかけ日本語", after.value === "書きかけ日本語", after.value);
    const comp = after.events.filter((e) => e.startsWith("composition"));
    check("ime: one composition from start to end", comp[0] === "compositionstart:" && comp.at(-1) === "compositionend:日本語" && comp.filter((e) => e.startsWith("compositionstart")).length === 1, JSON.stringify(comp));
    check("ime: the compose component was kept, not replaced", Array.isArray(log?.kept) && log.kept.includes("chat-compose") && !log.replaced.includes("chat-compose"), JSON.stringify(log));
    const bValue = await b.page.$eval("#compose", (t) => t.value);
    check("send: the sender's own page also applied the signal and kept its form (Stay)", bValue === "こんにちは、届きますか", bValue);
    check("no page errors (2 parties)", a.errors.length === 0 && b.errors.length === 0, JSON.stringify([...a.errors, ...b.errors]));
    await a.context.close();
    await b.context.close();
  }

  // 2. `<details>` state and report draft stay pinned to the same message even when new lines are prepended.
  reset();
  {
    const a = await open(chrome);
    await a.page.evaluate(() => { document.querySelector('details[data-r="m2"]').open = true; });
    await a.page.fill('details[data-r="m2"] textarea', "理由の書きかけ");
    await push(a.page, "新着 1");
    await push(a.page, "新着 2");
    const d1 = await a.page.evaluate(() => ({ open: document.querySelector('details[data-r="m2"]').open, reason: document.querySelector('details[data-r="m2"] textarea').value }));
    check("details: open and the report draft survive two refreshes", d1.open === true && d1.reason === "理由の書きかけ", JSON.stringify(d1));
    await armApplied(a.page);
    addLine("前に入った発言", { front: true });
    signal();
    await applied(a.page);
    const d2 = await a.page.evaluate(() => ({ openOn: [...document.querySelectorAll("details")].filter((x) => x.open).map((x) => x.dataset.r), reason: document.querySelector('details[data-r="m2"] textarea').value, first: document.querySelector(".c-line p").textContent }));
    check("details: a line inserted before keeps the open details on the same message (keyed)", JSON.stringify(d2.openOn) === '["m2"]' && d2.reason === "理由の書きかけ" && d2.first === "前に入った発言", JSON.stringify(d2));
    await a.page.focus('details[data-r="m2"] textarea');
    await push(a.page, "新着 3");
    const active = await a.page.evaluate(() => document.activeElement?.closest("details")?.dataset.r);
    check("focus: focus in a report draft stays through a refresh", active === "m2", String(active));
    await a.context.close();
  }

  // 3. `edge: bottom`: follow when at the bottom, stay and show `el.fresh` when scrolled up, jump down on click.
  reset();
  {
    const a = await open(chrome);
    await a.page.evaluate(() => window.scrollTo(0, document.scrollingElement.scrollHeight));
    await push(a.page, "下 1");
    const r1 = await remaining(a.page);
    check("bottom: at the end it follows the new line", r1 <= 8 && !(await freshShown(a.page)), String(r1));
    await a.page.evaluate(() => window.scrollTo(0, 100));
    const log2 = await push(a.page, "下 2");
    const top = await scrollTop(a.page);
    check("bottom: reading above it stays and shows el.fresh", Math.abs(top - 100) <= 1 && (await freshShown(a.page)), JSON.stringify({ top, log2 }));
    await a.page.click("[data-yumemi-fresh]", { timeout: 2000 }).catch(() => {});
    const r2 = await remaining(a.page);
    check("bottom: pressing el.fresh goes to the end and hides it", r2 <= 8 && !(await freshShown(a.page)), String(r2));
    await a.page.evaluate(() => window.scrollTo(0, 100));
    await armApplied(a.page);
    signal();
    await applied(a.page);
    check("bottom: a refresh with no change does not show el.fresh", !(await freshShown(a.page)));
    await a.context.close();
  }

  // 4. `edge: top`: new rows prepend; keep the visible row anchored when scrolled down, stay at top when at top.
  reset(8);
  {
    const a = await open(chrome, { edge: "top" });
    await a.page.evaluate(() => window.scrollTo(0, 300));
    const before = await a.page.evaluate(() => { const el = document.elementFromPoint(100, 60).closest("li"); return { key: el.dataset.yumemiKey, top: el.getBoundingClientRect().top }; });
    await push(a.page, "頭 1");
    const after = await a.page.evaluate((key) => document.querySelector(`li[data-yumemi-key="${key}"]`).getBoundingClientRect().top, before.key);
    check("top: reading below the top the visible line does not move", Math.abs(after - before.top) <= 1 && (await freshShown(a.page)), JSON.stringify({ before, after }));
    await a.page.evaluate(() => window.scrollTo(0, 0));
    await push(a.page, "頭 2");
    const first = await a.page.evaluate(() => ({ top: document.scrollingElement.scrollTop, text: document.querySelector(".c-line p").textContent }));
    check("top: at the top it stays at the top with the new line first", first.top <= 1 && first.text === "頭 2", JSON.stringify(first));
    await a.context.close();
  }

  // 5. `edge: anywhere`: hold position without showing `el.fresh`.
  reset(8);
  {
    const a = await open(chrome, { edge: "anywhere" });
    await a.page.evaluate(() => window.scrollTo(0, 400));
    const before = await a.page.evaluate(() => { const el = document.elementFromPoint(100, 60).closest("li"); return { key: el.dataset.yumemiKey, top: el.getBoundingClientRect().top }; });
    await armApplied(a.page);
    addLine("前 1", { front: true });
    signal();
    await applied(a.page);
    const after = await a.page.evaluate((key) => document.querySelector(`li[data-yumemi-key="${key}"]`).getBoundingClientRect().top, before.key);
    check("anywhere: a line inserted above keeps the visible line and shows no el.fresh", Math.abs(after - before.top) <= 1 && !(await freshShown(a.page)), JSON.stringify({ before, after }));
    // Even without browser scroll anchoring (`overflow-anchor: none`), restore the previously visible row.
    await a.page.evaluate(() => { document.documentElement.style.overflowAnchor = "none"; document.body.style.overflowAnchor = "none"; window.scrollTo(0, 400); });
    const before2 = await a.page.evaluate(() => { const el = document.elementFromPoint(100, 60).closest("li"); return { key: el.dataset.yumemiKey, top: el.getBoundingClientRect().top }; });
    await armApplied(a.page);
    addLine("前 2", { front: true });
    signal();
    await applied(a.page);
    const after2 = await a.page.evaluate((key) => document.querySelector(`li[data-yumemi-key="${key}"]`).getBoundingClientRect().top, before2.key);
    check("anywhere: without browser scroll anchoring the visible line is kept by the runtime", Math.abs(after2 - before2.top) <= 1, JSON.stringify({ before2, after2 }));
    await a.context.close();
  }

  // 6. Fragment CSS: adds missing rules and deduplicates repeated applications.
  reset();
  {
    const a = await open(chrome);
    const before = await a.page.evaluate(() => [...document.styleSheets].flatMap((s) => [...s.cssRules]).some((r) => r.cssText.includes("c-new")));
    await push(a.page, "色の付く新着", { fresh: true });
    await push(a.page, "もう 1 行", { fresh: true });
    const css = await a.page.evaluate(() => ({
      color: getComputedStyle([...document.querySelectorAll(".c-new")].at(0)).color,
      rules: document.adoptedStyleSheets.flatMap((s) => [...s.cssRules]).filter((r) => r.cssText.includes("c-new")).length,
      styleInBlock: document.querySelector("yumemi-live").querySelectorAll("style").length,
    }));
    check("css: the fragment's rule for a class the page never used is added and applies", !before && css.color === "rgb(255, 0, 0)", JSON.stringify(css));
    check("css: applying the same rule twice keeps one rule, no <style> inside the Block", css.rules === 1 && css.styleInBlock === 0, JSON.stringify(css));
    await a.context.close();
  }

  // 7. Component with changed `Args`: replace if pristine, keep and set `:state(stale)` if dirty.
  reset();
  {
    const a = await open(chrome);
    await armApplied(a.page);
    state.title = "二つ目の名前";
    signal();
    const log1 = await applied(a.page);
    const v1 = await a.page.evaluate(() => ({ value: document.querySelector("#name").value, stale: document.querySelector("name-edit").matches(":state(stale)") }));
    check("stale: a pristine component with new Args is replaced", v1.value === "二つ目の名前" && !v1.stale && log1.replaced.includes("name-edit"), JSON.stringify({ v1, log1 }));
    await a.page.fill("#name", "打ちかけの名前");
    await a.page.click("h1");
    await armApplied(a.page);
    state.title = "三つ目の名前";
    signal();
    const log2 = await applied(a.page);
    const v2 = await a.page.evaluate(() => ({ value: document.querySelector("#name").value, stale: document.querySelector("name-edit").matches(":state(stale)"), title: document.querySelector("h1").textContent }));
    check("stale: a component with a draft is kept and gets :state(stale)", v2.value === "打ちかけの名前" && v2.stale && v2.title === "三つ目の名前" && log2.stale.includes("name-edit"), JSON.stringify({ v2, log2 }));
    await a.context.close();
  }

  // 8. Reload the whole page when the gate stops returning a page (302 or 404).
  for (const gate of ["redirect", "notfound"]) {
    reset();
    const a = await open(chrome);
    const loads = state.pageLoads;
    state.gate = gate;
    signal();
    const reloaded = await until(() => state.pageLoads > loads, 4000);
    check(`gate ${gate === "redirect" ? "302" : "404"}: the client reloads the whole page`, reloaded, String(state.pageLoads - loads));
    state.gate = "pass";
    await a.context.close();
  }

  // 9. Without JS: page remains readable, `el.fresh` stays hidden, and no socket opens.
  reset();
  {
    const before = state.opened.length;
    const a = await open(chrome, { js: false });
    const lines = await a.page.locator(".c-line").count();
    const freshVisible = await a.page.locator("[data-yumemi-fresh]").isVisible();
    const link = await a.page.locator("a[href='/chat/1']").isVisible();
    // With JS disabled, no script runs to open a socket after load.
    check("no js: the page renders, el.fresh stays hidden, the reload link is there, no socket", lines === 5 && !freshVisible && link && state.opened.length === before, JSON.stringify({ lines, freshVisible, link, opened: state.opened.length - before }));
    await a.context.close();
  }

  // 10. Reconnect: reopen and refresh once on drop; on expiry (4001), refresh first to get a fresh token.
  reset();
  {
    const a = await open(chrome);
    await until(() => quiet(a.page));
    const fragments = state.fragments;
    const opened = state.opened.length;
    closeAll(1001);
    const again = await until(() => state.opened.length > opened, 4000);
    // Wait until the reopened socket's post-open refresh finishes and the element goes quiet.
    const settled = await until(() => quiet(a.page), 4000);
    check("reconnect: a dropped socket is reopened and the Block is refreshed once", again && settled && state.fragments - fragments === 1, JSON.stringify({ again, settled, fragments: state.fragments - fragments }));
    check("reconnect: a refresh with a new token does not reopen a live socket", settled && state.opened.length === opened + 1, String(state.opened.length - opened));
    const lastToken = state.opened.at(-1);
    const opened2 = state.opened.length;
    const fragments2 = state.fragments;
    closeAll(4001);
    const again2 = await until(() => state.opened.length > opened2, 8000);
    const settled2 = await until(() => quiet(a.page), 4000);
    const code = await a.page.evaluate(() => document.querySelector("yumemi-live").yumemiLastClose);
    // Close 4001: refresh once to renew the token, then refresh once more after reopening.
    check("reconnect: a 4001 close refreshes first and reopens with a new token", again2 && settled2 && state.fragments - fragments2 === 2 && state.opened.length === opened2 + 1 && state.opened.at(-1) !== lastToken && code === 4001, JSON.stringify({ again2, settled2, code, fragments: state.fragments - fragments2, opened: state.opened.length - opened2, same: state.opened.at(-1) === lastToken }));
    // Refused socket (forgotten token) triggers a refresh and reopens with the new token.
    state.tokens.clear();
    const refusals = state.refusals;
    const opened3 = state.opened.length;
    closeAll(1001);
    const again3 = await until(() => state.opened.length > opened3, 16000);
    check("reconnect: a refused socket refreshes the Block and opens with the new token", again3 && state.refusals > refusals, JSON.stringify({ again3, refusals: state.refusals - refusals }));
    // Wait until quiet, dispatch `visibilitychange`, and count only the resulting refresh.
    const settled4 = await until(() => quiet(a.page), 4000);
    const fragments4 = state.fragments;
    await a.page.evaluate(() => document.dispatchEvent(new Event("visibilitychange")));
    const visible = await until(async () => state.fragments > fragments4 && await quiet(a.page), 3000);
    check("visibilitychange: becoming visible refreshes the Block", settled4 && visible && state.fragments - fragments4 === 1, JSON.stringify({ settled4, visible, fragments: state.fragments - fragments4 }));
    // Coalescing during jitter wait: six signals in one task trigger a single fetch.
    const fragments5 = state.fragments;
    await a.page.evaluate(() => { const el = document.querySelector("yumemi-live"); for (let i = 0; i < 6; i += 1) el.signal(); });
    const settled5 = await until(async () => state.fragments > fragments5 && await quiet(a.page), 3000);
    check("coalesce: six signals while waiting for the jitter make one fetch", settled5 && state.fragments - fragments5 === 1, JSON.stringify({ settled5, fragments: state.fragments - fragments5 }));
    // Coalescing during an in-flight fetch: hold the fragment response, send six signals, wait until all six arrive,
    // then release and confirm exactly one follow-up fetch runs (two total).
    state.holding = true;
    const fragments6 = state.fragments;
    await a.page.evaluate(() => {
      const el = document.querySelector("yumemi-live");
      globalThis.__messages = 0;
      el.yumemiSocket.addEventListener("message", () => { globalThis.__messages += 1; });
      void el.refresh();
    });
    const parked = await until(() => state.fragments === fragments6 + 1 && state.held.length === 1, 3000);
    for (let i = 0; i < 6; i += 1) signal();
    const delivered = await until(() => a.page.evaluate(() => globalThis.__messages === 6), 3000);
    const again6 = await a.page.evaluate(() => document.querySelector("yumemi-live").yumemiAgain);
    release();
    const settled6 = await until(async () => state.fragments > fragments6 + 1 && await quiet(a.page), 3000);
    check("coalesce: six signals during a fetch make exactly one more fetch after it", parked && delivered && again6 === true && settled6 && state.fragments - fragments6 === 2, JSON.stringify({ parked, delivered, again6, settled6, fragments: state.fragments - fragments6 }));
    check("no page errors (reconnect)", a.errors.length === 0, JSON.stringify(a.errors));
    await a.context.close();
  }

  // 11. Near-expiry token (< 1 min left) is renewed via refresh before opening the socket.
  reset();
  {
    state.pageTtl = 30;
    const context = await chrome.newContext();
    const page = await context.newPage();
    const opened = state.opened.length;
    const fragments = state.fragments;
    await page.goto(`${base}/chat/1`);
    state.pageTtl = null;
    const ok = await until(() => state.opened.length > opened, 4000);
    const token = state.opened.at(-1);
    const exp = JSON.parse(Buffer.from(token.split(".")[0], "base64url")).exp;
    check("expiry: a token near its exp is renewed by a refresh before the socket opens", ok && state.fragments > fragments && exp * 1000 - Date.now() > 3000 * 1000, JSON.stringify({ ok, fragments: state.fragments - fragments }));
    await context.close();
  }

  // 12. Escape hatch API `yumemi.block`.
  reset();
  {
    const a = await open(chrome);
    const fragments = state.fragments;
    addLine("逃げ道から");
    const same = await a.page.evaluate(async () => {
      const element = await globalThis.__yumemi.block("thread");
      return { connected: element?.isConnected, last: [...document.querySelectorAll(".c-line p")].at(-1).textContent };
    });
    check("yumemi.block: the current URL refreshes and applies the Block in place", same.connected === true && same.last === "逃げ道から" && state.fragments === fragments + 1, JSON.stringify(same));
    const other = await a.page.evaluate(async () => {
      const element = await globalThis.__yumemi.block("thread", { href: "/chat/1?edge=anywhere" });
      return { tag: element?.localName, edge: element?.getAttribute("edge"), connected: element?.isConnected, live: document.querySelectorAll("yumemi-live").length };
    });
    check("yumemi.block: another URL returns a detached Block for the escape to place", other.tag === "yumemi-live" && other.edge === "anywhere" && other.connected === false && other.live === 1, JSON.stringify(other));
    const missing = await a.page.evaluate(async () => (await globalThis.__yumemi.block("nothing", { href: "/chat/1?x=1" })) === null);
    check("yumemi.block: a name the page does not serve gives null", missing);
    await a.context.close();
  }

  // ── Edge cases: clock skew, backoff, error retries, CSS re-insertion, morph safety, URL retention, open refresh, jitter ──

  // A client clock 2h ahead must not cause a refresh loop (tokens returned by refreshes are used without local expiry checks).
  reset();
  {
    const opened = state.opened.length;
    const a = await open(chrome, { init: () => { const real = Date.now.bind(Date); Date.now = () => real() + 2 * 3600 * 1000; } });
    // Page token appears expired -> refresh and open (1), then post-open refresh (1) = 2 total, with no renewal timer left.
    const settled = await until(() => quiet(a.page), 8000);
    const renew = await a.page.evaluate(() => document.querySelector("yumemi-live").yumemiRenew);
    check("clock ahead (P2-2): a client clock 2h ahead opens the socket and stops refreshing", settled && renew === null && state.opened.length === opened + 1 && state.fragments === 2 && state.sockets.size >= 1, JSON.stringify({ settled, renew, opened: state.opened.length - opened, fragments: state.fragments, sockets: state.sockets.size }));
    await a.context.close();
  }

  // Immediately closed 4001 sockets back off exponentially; record `yumemiDelay` bases rather than wall-clock durations.
  reset();
  {
    const a = await open(chrome);
    await until(() => quiet(a.page));
    await a.page.evaluate(() => {
      const el = document.querySelector("yumemi-live");
      const schedule = el.yumemiScheduleRetry;
      globalThis.__bases = [];
      el.yumemiScheduleRetry = function (renew) {
        globalThis.__bases.push(this.yumemiDelay);
        return schedule.call(this, renew);
      };
    });
    const opened = state.opened.length;
    state.closeOnOpen = 4001;
    closeAll(4001);
    const three = await until(() => a.page.evaluate(() => globalThis.__bases.length >= 3), 15000);
    const bases = await a.page.evaluate(() => globalThis.__bases.slice(0, 3));
    const attempts = state.opened.length - opened;
    state.closeOnOpen = null;
    check("backoff (P2-2): a socket closed right after opening is retried with doubling waits", three && JSON.stringify(bases) === "[1000,2000,4000]", JSON.stringify({ three, bases, attempts }));
    await a.context.close();
  }

  // Fragment 5xx and network drops retry with exponential backoff without reloading the page (preserving drafts).
  for (const gate of ["unavailable", "drop"]) {
    reset();
    const a = await open(chrome);
    await a.page.click("#compose");
    await a.page.keyboard.type("書きかけ");
    const loads = state.pageLoads;
    const fragments = state.fragments;
    state.gate = gate;
    addLine("落ちている間の発言");
    signal();
    await until(() => state.fragments > fragments + 1, 4000);
    state.gate = "pass";
    const healed = await until(() => a.page.evaluate(() => [...document.querySelectorAll(".c-line p")].at(-1).textContent === "落ちている間の発言"), 8000);
    const r = await a.page.evaluate(() => ({ value: document.querySelector("#compose").value, active: document.activeElement?.id }));
    const label = gate === "unavailable" ? "503" : "a network failure";
    check(`retry (P2-3): ${label} does not reload the page and retries until the Block arrives`, state.pageLoads === loads && healed && r.value === "書きかけ" && r.active === "compose", JSON.stringify({ reloads: state.pageLoads - loads, healed, r, fragments: state.fragments - fragments }));
    await a.context.close();
  }

  // Re-add fragment CSS rules if the page's `<style>` disappears during client navigation.
  reset();
  {
    const a = await open(chrome);
    await a.page.evaluate(() => document.querySelector("body > style").remove());
    await push(a.page, "遷移の後");
    const minHeight = await a.page.evaluate(() => getComputedStyle(document.querySelector(".c-line")).minHeight);
    check("css (P2-4): a rule whose page <style> went away is added again", minHeight === "120px", minHeight);
    await a.context.close();
  }

  // Forward-scanning morph matching must preserve focused and dirty nodes.
  for (const shape of ["banner", "sibling"]) {
    reset();
    const a = await open(chrome);
    await a.page.fill("#memo", "メモの書きかけ");
    await a.page.click("#compose");
    await a.page.keyboard.type("送りの書きかけ");
    const before = await a.page.evaluate(() => document.querySelector("#compose") !== null);
    await a.page.evaluate(() => { globalThis.__compose = document.querySelector("#compose"); globalThis.__memo = document.querySelector("#memo"); });
    state[shape] = true;
    await push(a.page, "前に兄弟が入った");
    const r = await a.page.evaluate((shape) => ({
      value: document.querySelector("#compose").value,
      memo: document.querySelector("#memo").value,
      active: document.activeElement?.id,
      same: document.querySelector("#compose") === globalThis.__compose && document.querySelector("#memo") === globalThis.__memo,
      inserted: Boolean(document.querySelector(shape === "banner" ? ".c-banner" : ".c-x")),
      last: [...document.querySelectorAll(".c-line p")].at(-1).textContent,
    }), shape);
    const label = shape === "banner" ? "a conditional <p> before (and a <p> after)" : "a keyless sibling <div> before";
    check(`morph (P2-5): ${label} keeps the focused draft and the plain control's draft`, before && r.value === "送りの書きかけ" && r.memo === "メモの書きかけ" && r.active === "compose" && r.same && r.inserted && r.last === "前に兄弟が入った", JSON.stringify(r));
    await a.context.close();
  }

  // Elements returned by `yumemi.block` for another URL keep refreshing from that URL after being inserted.
  reset();
  {
    const a = await open(chrome);
    await a.page.evaluate(async () => {
      const element = await globalThis.__yumemi.block("thread", { href: "/chat/1?edge=anywhere" });
      globalThis.__placed = element;
      document.querySelector("yumemi-live").replaceWith(element);
    });
    const href = await a.page.evaluate(() => globalThis.__placed.getAttribute("href"));
    // Wait for the placed element to connect, complete its post-open refresh, and go quiet.
    const placedReady = await until(async () => (await a.page.evaluate(() => globalThis.__appliedCount > 1)) && await quiet(a.page));
    const log = state.fragmentLog.length;
    addLine("別の日の発言");
    signal();
    await until(async () => state.fragmentLog.length > log && await quiet(a.page), 3000);
    const viaSignal = state.fragmentLog.slice(log).map((row) => row.search);
    const log2 = state.fragmentLog.length;
    await a.page.evaluate(() => document.dispatchEvent(new Event("visibilitychange")));
    await until(async () => state.fragmentLog.length > log2 && await quiet(a.page), 3000);
    const viaVisible = state.fragmentLog.slice(log2).map((row) => row.search);
    const again = await a.page.evaluate(async () => (await globalThis.__yumemi.block("thread", { href: "/chat/1?edge=anywhere" })) === globalThis.__placed);
    check("yumemi.block (P2-6): a Block from another URL keeps that href and refreshes from it on a signal and visibilitychange", String(href).endsWith("/chat/1?edge=anywhere") && placedReady && JSON.stringify(viaSignal) === '["?edge=anywhere"]' && JSON.stringify(viaVisible) === '["?edge=anywhere"]' && again, JSON.stringify({ href, placedReady, viaSignal, viaVisible, again }));
    await a.context.close();
  }

  // Every socket open (initial and reopen) triggers a refresh to catch writes committed before connecting.
  // Ordered deterministically by holding the upgrade request until after the write.
  reset();
  {
    state.holdingUpgrade = true;
    const context = await chrome.newContext();
    const page = await context.newPage();
    const opened = state.opened.length;
    await page.goto(`${base}/chat/1`);
    const parked = await until(() => state.heldUpgrades.length === 1 && state.fragments === 0, 3000);
    addLine("開くまでの発言");
    releaseUpgrades();
    await until(() => state.opened.length > opened);
    const first = parked && await until(() => page.evaluate(() => [...document.querySelectorAll(".c-line p")].at(-1).textContent === "開くまでの発言"), 3000);
    const fragments = state.fragments;
    const opened2 = state.opened.length;
    closeAll(4001);
    await until(() => state.opened.length > opened2, 8000);
    // After 4001: one refresh to renew the token, plus one refresh after reopening (2 total).
    const settled = await until(async () => state.fragments >= fragments + 2 && await quiet(page), 3000);
    check("open (P1-2): every open refreshes once, the first one and the reopen after 4001", first && settled && state.fragments - fragments === 2, JSON.stringify({ first, settled, fragments: state.fragments - fragments }));
    await context.close();
  }

  // Reconnect waits and post-open refreshes include jitter.
  // Verify exact `setTimeout` arguments with `Math.random` stubbed to `0` and `0.999` (no wall-clock assertions).
  reset();
  {
    // Inline the stub value because init scripts run as source strings in the page context.
    const recordTimeouts = (random) => `(() => {
      Math.random = () => ${random};
      const real = globalThis.setTimeout;
      globalThis.__timeouts = [];
      globalThis.setTimeout = (fn, ms, ...rest) => { globalThis.__timeouts.push(ms ?? 0); return real(fn, ms, ...rest); };
    })();`;
    const low = await open(chrome, { init: recordTimeouts(0) });
    const high = await open(chrome, { init: recordTimeouts(0.999) });
    const ready = (await until(() => quiet(low.page))) && (await until(() => quiet(high.page)));
    const mark = async (page) => page.evaluate(() => globalThis.__timeouts.length);
    const lowMark = await mark(low.page);
    const highMark = await mark(high.page);
    const opened = state.opened.length;
    closeAll(1001);
    const reopened = await until(() => state.opened.length >= opened + 2, 4000);
    const settled = (await until(() => quiet(low.page), 4000)) && (await until(() => quiet(high.page), 4000));
    const lowWaits = await low.page.evaluate((from) => globalThis.__timeouts.slice(from), lowMark);
    const highWaits = await high.page.evaluate((from) => globalThis.__timeouts.slice(from), highMark);
    check("jitter (P1-3): reconnect waits and the refresh after open are spread", ready && reopened && settled && JSON.stringify(lowWaits) === "[500,0]" && JSON.stringify(highWaits) === "[999.5,499.5]", JSON.stringify({ ready, reopened, settled, lowWaits, highWaits }));
    await low.context.close();
    await high.context.close();
  }
} finally {
  await chrome.close();
}

// 13. WebKit (no IME CDP): verify value, focus, and selection range survive morphing.
const wk = await webkit.launch();
try {
  reset();
  const a = await open(wk);
  await a.page.click("#compose");
  await a.page.keyboard.type("書きかけ");
  await a.page.evaluate(() => document.querySelector("#compose").setSelectionRange(1, 2));
  await push(a.page, "webkit の新着");
  const r = await a.page.evaluate(() => { const t = document.querySelector("#compose"); return { value: t.value, active: document.activeElement?.id, sel: [t.selectionStart, t.selectionEnd], last: [...document.querySelectorAll(".c-line p")].at(-1).textContent }; });
  check("webkit: value, focus and selection survive the morph", r.value === "書きかけ" && r.active === "compose" && r.sel[0] === 1 && r.sel[1] === 2 && r.last === "webkit の新着", JSON.stringify(r));
  await a.context.close();
} finally {
  await wk.close();
}

server.close();
for (const socket of state.sockets) socket.destroy();
console.log(out.join("\n"));
process.exit(0);
