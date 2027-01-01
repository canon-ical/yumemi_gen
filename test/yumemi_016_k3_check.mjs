// Checks the escape upload helper (`yumemi.upload`), `attr.sandbox`, and Style `Hide` with Playwright and the generator.
// - Upload: loads `src/interactive.mjs` in the shape of generated `client.mjs` (face and kit escapes `<kit>.<name>`),
//   verifying both `mount` calls receive `upload` and `block`, and `upload(file)` POSTs once to `/api/blobs` and returns the key.
// - sandbox: verifies an SSR iframe rendered with Gleam `el.to_string` and a fragment applied via `block.mjs` `morph`
//   produce identical attribute text, and all 12 tokens pass `sandbox.supports` in the browser.
// - Hide: verifies `State(Succeeded, [Hide])` overrides `Flow` (`flex`/`grid`) on the same class (`:state(ok)` and `data-yumemi-state`).
//   Without `SentOk`, combining `ok` and `sent-<Service>` cannot be expressed with `Hide` alone.
// - Generator: adding the new vocabulary to a copied `article` fixture Block leaves exit code, escapes, and raw CSS diagnostics unchanged.
//   Work dir: `build/k3-fx`.
import http from "node:http";
import fs from "node:fs";
import path from "node:path";
import { spawnSync } from "node:child_process";
import { createRequire } from "node:module";
import { pathToFileURL } from "node:url";
import { primeFingerprint } from "./yumemi_hex_quiet.mjs";
import { localizeYumemi } from "./yumemi_fixture_deps.mjs";

const require = createRequire(import.meta.url);
const { chromium } = require("playwright-core");
const root = path.resolve(path.dirname(new URL(import.meta.url).pathname), "..");
const gleamBuild = path.join(root, "build/dev/javascript");
const front = (name) => import(pathToFileURL(path.join(gleamBuild, "yumemi/yumemi/front", name)).href);

const out = [];
const check = (name, ok, detail = "") => out.push(`${ok ? "ok" : "NG"} ${name}${ok || detail === "" ? "" : ` ── ${detail}`}`);
// Flush any ok / NG lines already printed even if a later step throws.
process.on("exit", (code) => { if (code !== 0) console.log(out.join("\n")); });

// ── Gleam HTML output (generated via the same SSR function) ──────────────────

const { listOf } = await import(pathToFileURL(path.join(gleamBuild, "yumemi/yumemi/server/codec.mjs")).href);
const attr = await front("attr.mjs");
const el = await front("el.mjs");
const html = await front("html.mjs");
const css = await front("css.mjs");
const sketch = await front("sketch_css.mjs");
const live = await front("live.mjs");

const heaven = [new attr.AllowScripts(), new attr.AllowSameOrigin(), new attr.AllowPopups(), new attr.AllowPopupsToEscapeSandbox()];
const all = [
  attr.AllowDownloads, attr.AllowForms, attr.AllowModals, attr.AllowOrientationLock, attr.AllowPointerLock, attr.AllowPopups,
  attr.AllowPopupsToEscapeSandbox, attr.AllowPresentation, attr.AllowSameOrigin, attr.AllowScripts, attr.AllowTopNavigation,
  attr.AllowTopNavigationByUserActivation,
].map((Allow) => new Allow());
const frame = (allows, id) => el.to_string(html.iframe_(listOf([attr.sandbox(listOf(allows)), attr.data("k3", id)]), listOf([])));
const heavenHtml = frame(heaven, "heaven");
const allHtml = frame(all, "all");
const noneHtml = frame([], "none");
// `el.to_string` emits empty attributes as bare names (`sandbox` is equivalent to `sandbox=""`).
const sandboxOf = (text) => text.match(/ sandbox(?:="([^"]*)")?[ >]/)?.slice(1).map((value) => value ?? "")[0];
const allTokens = sandboxOf(allHtml).split(" ");

// `Hide` rules (same class has both `Flow` and `State(Succeeded, [Hide])`, in both orders).
const px = (n) => new css.Px(n);
const classes = {
  stack: [new css.Flow(new css.Stack(px(8))), new css.State(new css.Succeeded(), listOf([new css.Hide()]))],
  grid: [new css.State(new css.Succeeded(), listOf([new css.Hide()])), new css.Flow(new css.Grid(2, px(4)))],
  failed: [new css.Flow(new css.Row(px(2), false)), new css.State(new css.Failed(), listOf([new css.Hide()]))],
  bare: [new css.Hide()],
  // Inside the two-submission Component: hide only while the named Service succeeds (`succeeded` from `gen/live/<service>`).
  sentA: [new css.Flow(new css.Stack(px(8))), new css.State(new css.SentOk("k3_a"), listOf([new css.Hide()]))],
  sentB: [new css.State(new css.SentOk("k3_b"), listOf([new css.Hide()])), new css.Flow(new css.Grid(2, px(4)))],
  sentBad: [new css.State(new css.SentOk("k3_a) *, body :is(x"), listOf([new css.Hide()]))],
};
const names = {};
const [hideCss] = sketch.collect(() => {
  for (const [key, styles] of Object.entries(classes)) names[key] = sketch.class_name(css.class$(listOf(styles)));
  return null;
});
// The `data-yumemi-state` fallback rule lives inside `@supports not selector(:state(ok))` (for browsers without `:state()`).
// Real browsers exercise the `:state()` branch; the fallback branch is verified textually.
const fallbackBlock = hideCss.split("@supports not selector(:state(ok)) {")[1]?.split("\n}\n")[0] ?? "";
const fallbackRule = new RegExp(`\\.${names.stack}:is\\(\\[data-yumemi-state~="ok"\\] \\*\\) \\{\\s*display: none;`);
const sentFallback = new RegExp(`\\.${names.sentA}:is\\(\\[data-yumemi-state~="ok"\\]\\[data-yumemi-state~="sent-k3_a"\\] \\*\\) \\{\\s*display: none;`);
// The nearest enclosing `@supports` around the fallback rule must be the `not` branch.
const sentFallbackAt = hideCss.search(sentFallback);
const sentFallbackInNot = sentFallbackAt > 0 && hideCss.slice(hideCss.lastIndexOf("@supports", sentFallbackAt)).startsWith("@supports not selector(:state(ok))");
check("SentOk: the rule needs both ok and sent-<service> (:state and the data-yumemi-state copy)", hideCss.includes(`.${names.sentA}:is(:state(ok):state(sent-k3_a) *)`) && sentFallbackInNot && !hideCss.includes(`.${names.sentA}:is(:state(ok) *)`), hideCss.slice(0, 1600));
check("SentOk: a name that is not a service name writes no rule", !hideCss.includes(`.${names.sentBad}:`) && !hideCss.includes("body :is(x"), hideCss);
check("Hide: the rule is display:none under :state(ok), and under data-yumemi-state=ok inside @supports not", hideCss.includes(`.${names.stack}:is(:state(ok) *)`) && fallbackRule.test(fallbackBlock), hideCss.slice(0, 800));

// ── Test server ──────────────────────────────────────────────────────────────

const state = { uploads: [], fail: false, status: 500, sends: [], sendFail: false };
const sendSpec = (name) => ({ method: "POST", path: `/api/k3/${name}`, read: false, upload: false, accepted: false, entry: false, args: [], refused: [], requires: [], slots: {}, ok: { then: "stay" }, error: { then: "stay" } });
// Shape of generated `client.mjs` (face with escapes, no `Live`). Escapes are face `probe` and kit `kit_k3.pick`.
const clientMjs = `import { start as startInteractive } from "/src/interactive.mjs";
import { upload as yumemiUpload } from "/src/interactive.mjs";
import { block as yumemiBlock, start as startBlock } from "/src/block.mjs";
const seen = (key) => (element, yumemi) => { (globalThis.__seen ??= {})[key] = yumemi; element.dataset.mounted = "1"; };
startInteractive({
  components: { "k3-two": { services: { k3_a: ${JSON.stringify(sendSpec("a"))}, k3_b: ${JSON.stringify(sendSpec("b"))} }, reloads: null } },
  escapes: { probe: seen("probe"), "kit_k3.pick": seen("kit_k3.pick") },
  yumemi: { block: yumemiBlock, upload: yumemiUpload },
  go: null, reload: null,
});
startBlock();
`;
const plainClass = css.class$(listOf([]));
const twoSends = el.to_string(live.component("k3-two", '{"k3_a":{},"k3_b":{}}', html.div_(listOf([]), listOf([
  live.send("k3_a", plainClass, listOf([el.text("A")])),
  live.send("k3_b", plainClass, listOf([el.text("B")])),
  html.div_(listOf([attr.id("sent-a"), el.class_attribute(css.class$(listOf(classes.sentA)))]), listOf([el.text("a")])),
  html.div_(listOf([attr.id("sent-b"), el.class_attribute(css.class$(listOf(classes.sentB)))]), listOf([el.text("b")])),
]))));
const pageHtml = `<!doctype html><html lang="ja"><head><meta charset="utf-8"><title>k3</title>
<script type="module" src="/_yumemi/client.mjs"></script><style>${hideCss}</style></head><body>
<yumemi-escape name="probe"></yumemi-escape><yumemi-escape name="kit_k3.pick"></yumemi-escape>
<div id="ssr">${heavenHtml}${allHtml}${noneHtml}</div><div id="client"><iframe data-k3="heaven"></iframe></div>
<k3-host id="host"><div id="stack" class="${names.stack}">a</div><div id="grid" class="${names.grid}">b</div><div id="failed" class="${names.failed}">c</div></k3-host>
<div id="bare" class="${names.bare}">e</div>
${twoSends}
</body></html>`;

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
  if (url.pathname === "/api/blobs" && request.method === "POST") {
    const chunks = [];
    for await (const chunk of request) chunks.push(chunk);
    state.uploads.push({ type: request.headers["content-type"], body: Buffer.concat(chunks).toString("utf8") });
    if (state.fail) {
      response.writeHead(state.status, { "content-type": "application/json" });
      return response.end("{}");
    }
    response.writeHead(200, { "content-type": "application/json" });
    return response.end(JSON.stringify({ key: `blob-${state.uploads.length}` }));
  }
  if (url.pathname.startsWith("/api/k3/") && request.method === "POST") {
    for await (const _chunk of request);
    state.sends.push(url.pathname.slice("/api/k3/".length));
    response.writeHead(state.sendFail ? 400 : 200, { "content-type": "application/json" });
    return response.end(state.sendFail ? '{"code":"bad"}' : "{}");
  }
  if (url.pathname === "/") {
    response.writeHead(200, { "content-type": "text/html; charset=utf-8" });
    return response.end(pageHtml);
  }
  response.writeHead(404);
  response.end();
});
await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
const base = `http://127.0.0.1:${server.address().port}`;

const chrome = await chromium.launch();
try {
  const context = await chrome.newContext();
  const page = await context.newPage();
  const errors = [];
  page.on("pageerror", (error) => errors.push(String(error)));
  await page.goto(base + "/");
  await page.waitForFunction(() => globalThis.__seen?.probe !== undefined && globalThis.__seen?.["kit_k3.pick"] !== undefined, null, { timeout: 5000 });

  // ── Upload helper ────────────────────────────────────────────────────────────
  const api = await page.evaluate(() => Object.fromEntries(Object.entries(globalThis.__seen).map(([key, yumemi]) => [key, { upload: typeof yumemi.upload, block: typeof yumemi.block, same: yumemi.upload === globalThis.__seen.probe.upload }])));
  check("upload: the face escape gets yumemi.upload and keeps yumemi.block", api.probe.upload === "function" && api.probe.block === "function", JSON.stringify(api));
  check("upload: the kit escape (<kit>.<name>) gets the same yumemi.upload and yumemi.block", api["kit_k3.pick"].upload === "function" && api["kit_k3.pick"].block === "function" && api["kit_k3.pick"].same, JSON.stringify(api));
  const keys = await page.evaluate(async () => {
    const file = new File(["K3_UPLOAD_BODY"], "a.png", { type: "image/png" });
    return [await globalThis.__seen.probe.upload(file), await globalThis.__seen["kit_k3.pick"].upload(file)];
  });
  check("upload: upload(file) posts the file to the runtime's upload route and resolves to the key", JSON.stringify(keys) === '["blob-1","blob-2"]' && state.uploads.length === 2 && state.uploads.every((item) => item.type === "image/png" && item.body === "K3_UPLOAD_BODY"), JSON.stringify({ keys, uploads: state.uploads }));
  state.fail = true;
  const rejected = await page.evaluate(async () => {
    try { await globalThis.__seen.probe.upload(new File(["x"], "b.png", { type: "image/png" })); return "resolved"; } catch (error) { return String(error?.message); }
  });
  check("upload: a failed upload rejects (the escape decides what to show)", rejected === "blob upload failed", rejected);
  // Upload errors carry the HTTP status (e.g. 415 distinguishes content-type rejection).
  const statusOf = (status) => {
    state.status = status;
    return page.evaluate(async () => {
      try { await globalThis.__seen["kit_k3.pick"].upload(new File(["x"], "c.gif", { type: "image/gif" })); return "resolved"; } catch (error) { return { message: error?.message, status: error?.status, isError: error instanceof Error }; }
    });
  };
  const refused415 = await statusOf(415);
  const failed500 = await statusOf(500);
  state.fail = false;
  check("upload: a failed upload's Error carries the response status (415 tells the image-type refusal from 500)", refused415.status === 415 && refused415.isError && refused415.message === "blob upload failed" && failed500.status === 500, JSON.stringify({ refused415, failed500 }));

  // ── sandbox ──
  const frames = await page.evaluate((tokens) => {
    const ssr = [...document.querySelectorAll("#ssr iframe")].map((frame) => ({ id: frame.dataset.k3, sandbox: frame.getAttribute("sandbox") }));
    const supported = tokens.filter((token) => document.createElement("iframe").sandbox.supports(token));
    return { ssr, supported };
  }, allTokens);
  const ssrOf = (id) => frames.ssr.find((frame) => frame.id === id)?.sandbox;
  check("sandbox: the heaven_frame 4 allows come out as written, in order", sandboxOf(heavenHtml) === "allow-scripts allow-same-origin allow-popups allow-popups-to-escape-sandbox" && ssrOf("heaven") === sandboxOf(heavenHtml), JSON.stringify({ heavenHtml, frames }));
  check("sandbox: [] is an empty sandbox (all forbidden), not a missing attribute", sandboxOf(noneHtml) === "" && ssrOf("none") === "", noneHtml);
  check("sandbox: all 12 allows are distinct tokens the browser supports", allTokens.length === 12 && new Set(allTokens).size === 12 && frames.supported.length === 12 && ssrOf("all") === sandboxOf(allHtml), JSON.stringify(frames.supported));
  const doubled = frame([new attr.AllowScripts(), new attr.AllowScripts(), new attr.AllowForms()], "doubled");
  check("sandbox: a repeated allow is written once", sandboxOf(doubled) === "allow-scripts allow-forms", doubled);
  const morphed = await page.evaluate(async (fragment) => {
    const { morph } = await import("/src/block.mjs");
    const incoming = document.createElement("div");
    incoming.innerHTML = fragment;
    const current = document.querySelector("#client");
    morph(current, incoming);
    return current.querySelector("iframe").getAttribute("sandbox");
  }, heavenHtml);
  check("sandbox: a Block fragment applied by morph (client) carries the same characters as SSR", morphed === sandboxOf(heavenHtml), String(morphed));

  // ── Hide ──
  const display = () => page.evaluate(() => Object.fromEntries(["stack", "grid", "failed", "bare"].map((id) => [id, getComputedStyle(document.getElementById(id)).display])));
  const before = await display();
  check("Hide: before the send the generated display of Flow stays (flex / grid) and bare Hide is none", before.stack === "flex" && before.grid === "grid" && before.failed === "flex" && before.bare === "none", JSON.stringify(before));
  await page.evaluate(() => {
    customElements.define("k3-host", class extends HTMLElement {
      constructor() { super(); this.k3 = this.attachInternals(); }
    });
    const host = document.getElementById("host");
    host.k3.states.add("ok");
  });
  const ok = await display();
  check("Hide: :state(ok) hides over the class's flex and grid, whichever order the Styles were written; Failed stays", ok.stack === "none" && ok.grid === "none" && ok.failed === "flex", JSON.stringify(ok));
  await page.evaluate(() => {
    const host = document.getElementById("host");
    host.k3.states.delete("ok");
    host.k3.states.add("error");
  });
  const error = await display();
  check("Hide: when the state changes the place comes back, and Failed hides", error.stack === "flex" && error.grid === "grid" && error.failed === "none", JSON.stringify(error));

  // ── SentOk (two-submission Component with real runtime requests) ─────────────
  const sent = () => page.evaluate(() => {
    const host = document.querySelector("k3-two");
    return { a: getComputedStyle(document.getElementById("sent-a")).display, b: getComputedStyle(document.getElementById("sent-b")).display, states: [...host.yumemiInternals?.states ?? []].join(" ") || host.getAttribute("data-yumemi-state") || "" };
  });
  const press = async (name, expected) => {
    await page.click(`k3-two [data-yumemi-send="${name}"]`);
    await page.waitForFunction((want) => {
      const host = document.querySelector("k3-two");
      return host.getAttribute("aria-busy") === null && state(host).includes(want);
      function state(element) { return element.matches(`:state(${want.split(" ")[0]})`) && element.matches(`:state(sent-${want.split(" ")[1]})`) ? want : ""; }
    }, expected, { timeout: 5000 });
    return sent();
  };
  const sentBefore = await sent();
  check("SentOk: before any send both places keep the class's display (flex / grid)", sentBefore.a === "flex" && sentBefore.b === "grid", JSON.stringify(sentBefore));
  const afterA = await press("k3_a", "ok k3_a");
  check("SentOk: the named service's success hides its place only (k3_a ok: a none, b grid)", afterA.a === "none" && afterA.b === "grid", JSON.stringify(afterA));
  const afterB = await press("k3_b", "ok k3_b");
  check("SentOk: the other service's success does not hide it, and the first comes back (k3_b ok: a flex, b none)", afterB.a === "flex" && afterB.b === "none", JSON.stringify(afterB));
  state.sendFail = true;
  const failB = await press("k3_b", "error k3_b");
  state.sendFail = false;
  check("SentOk: a failed send of the named service does not hide (k3_b error: a flex, b grid)", failB.a === "flex" && failB.b === "grid" && JSON.stringify(state.sends) === '["a","b","b"]', JSON.stringify({ failB, sends: state.sends }));
  check("page: no page errors", errors.length === 0, errors.join(" | "));
  await context.close();
} finally {
  await chrome.close();
  server.close();
}

// ── Generator: new Block vocabulary leaves exit code and diagnostics unchanged ─

const work = path.join(root, "build", "k3-fx");
fs.rmSync(work, { recursive: true, force: true });
fs.mkdirSync(work, { recursive: true });
const copy = (name) => {
  const dir = path.join(work, name, "article");
  fs.cpSync(path.join(root, "gen/fixtures/article"), dir, { recursive: true, filter: (source) => !/[/\\](build|node_modules)$/.test(source) });
  for (const face of ["public", "admin"]) {
    const bin = path.join(dir, face, "node_modules/.bin");
    fs.mkdirSync(bin, { recursive: true });
    fs.symlinkSync(path.join(root, "node_modules/.bin/esbuild"), path.join(bin, "esbuild"));
    // Rewrite `yumemi`'s path to the same relative path in both `gleam.toml` and `manifest.toml`
    // so Gleam does not re-resolve versions against the Hex API and hit rate limits.
    const up = path.relative(path.join(dir, face), root);
    for (const file of ["gleam.toml", "manifest.toml"]) {
      const toml = path.join(dir, face, file);
      fs.writeFileSync(toml, localizeYumemi(fs.readFileSync(toml, "utf8"), root));
    }
  }
  return dir;
};
const plain = copy("plain");
const worded = copy("worded");
const block = path.join(worded, "public/src/blocks/article.gleam");
fs.writeFileSync(block, fs.readFileSync(block, "utf8") + `
/// K3:新しい語(attr.sandbox・css.Hide)
pub fn k3_words() -> el.Element {
  html.div(css.class([css.Flow(css.Stack(css.Px(8.0))), css.State(css.Succeeded, [css.Hide])]), [], [
    html.iframe_([attr.sandbox([attr.AllowScripts, attr.AllowPopups]), attr.title("k3")], []),
  ])
}
`);
// Two-submission Component (`article_manage`) hides only while the Service named by `succeeded` succeeds.
const manage = path.join(worded, "public/src/components/article_manage.gleam");
const manageText = fs.readFileSync(manage, "utf8");
const sendLine = `    publish.send(css.class([]), [el.text("公開する")]),\n`;
fs.writeFileSync(manage, manageText.replace(sendLine, `${sendLine}    html.p(css.class([css.Flow(css.Stack(css.Px(4.0))), css.State(publish.succeeded, [css.Hide])]), [], [el.text("公開の前")]),
    html.p(css.class([css.State(create.succeeded, [css.Hide])]), [], [el.text("写しの前")]),
`));
// Run the prebuilt generator JS directly instead of `gleam run` so it does not overwrite
// the root build while the parent `gleam test` holds it.
const genMain = path.join(work, "gen-main.mjs");
fs.writeFileSync(genMain, `import { main } from ${JSON.stringify(pathToFileURL(path.join(root, "build/dev/javascript/yumemi_gen/yumemi_gen.mjs")).href)};\nmain();\n`);
const generate = (dir, log) => {
  const result = spawnSync(process.execPath, [genMain, dir, dir], { cwd: root, encoding: "utf8", timeout: 300000 });
  const text = `${result.stdout ?? ""}${result.stderr ?? ""}`;
  fs.writeFileSync(path.join(work, log), text);
  return { status: result.status, lines: text.split("\n").filter((line) => /^\[exit|escape hatches|raw CSS|Exit code|\(article \d+\)/.test(line)).map((line) => line.trim()) };
};
const plainRun = generate(plain, "plain.txt");
const wordedRun = generate(worded, "worded.txt");
check("gen: the face with the new words exits as the plain copy (0)", plainRun.status === 0 && wordedRun.status === 0, `plain ${plainRun.status} worded ${wordedRun.status} (build/k3-fx/*.txt)`);
check("gen: the escape / raw CSS / stop lines do not change (第 29〜31 条 and the escape count)", plainRun.lines.length > 0 && JSON.stringify(plainRun.lines) === JSON.stringify(wordedRun.lines), JSON.stringify({ plain: plainRun.lines, worded: wordedRun.lines }));
check("gen: the worded copy really uses publish.succeeded / create.succeeded in the two-send Component", manageText.includes(sendLine) && fs.readFileSync(manage, "utf8").includes("css.State(publish.succeeded, [css.Hide])"));
const liveText = fs.readFileSync(path.join(worded, "public/src/gen/live/article_publish.gleam"), "utf8");
check("gen: the live module carries `succeeded` as css.SentOk of its service", liveText.includes('pub const succeeded: css.Interaction = css.SentOk("article_publish")\n'), liveText.slice(0, 400));
// Type-check the generated face (confirming `publish.succeeded` resolves from the generated live module).
// Without `build/packages/yumemi.config_fingerprint`, Gleam treats the manifest as stale and hits Hex.
// Generate the fingerprint beforehand via an offline proxy run of `gleam deps download` (expected to fail
// resolution) so the real build stays pinned to the manifest.
const face = path.join(worded, "public");
// Shared offline-fingerprint helper moved to `yumemi_hex_quiet.mjs`.
const { status: primedStatus, fingerprint, text: primedText } = primeFingerprint(face);
const built = spawnSync("gleam", ["build"], { cwd: face, encoding: "utf8", timeout: 300000 });
fs.writeFileSync(path.join(work, "worded-build.txt"), `── gleam deps download(Hex に届かない proxy、指紋だけ書かせる)exit ${primedStatus} 指紋 ${fingerprint}\n${primedText}\n── gleam build\n${built.stdout ?? ""}${built.stderr ?? ""}`);
check("gen: the worded face type-checks with publish.succeeded (gleam build)", built.status === 0, `exit ${built.status} (build/k3-fx/worded-build.txt) ${`${built.stderr ?? ""}`.slice(-400)}`);
// Report NG cleanly if the generator failed and `client.mjs` is missing instead of throwing ENOENT.
const client = (dir) => { const file = path.join(dir, "public/priv/static/_yumemi/client.mjs"); return fs.existsSync(file) ? fs.readFileSync(file, "utf8") : null; };
// Line 1 is the Component source hash (differs because the Component was updated); compare from line 2 onward.
const body = (text) => text.slice(text.indexOf("\n") + 1);
const [plainClient, wordedClient] = [client(plain), client(worded)];
check("gen: the bundled client.mjs of the two copies is the same below the source-hash line (the words are server-side)", plainClient !== null && wordedClient !== null && body(plainClient) === body(wordedClient), `client.mjs plain ${plainClient !== null} worded ${wordedClient !== null} (build/k3-fx/*.txt)`);

console.log(out.join("\n"));
