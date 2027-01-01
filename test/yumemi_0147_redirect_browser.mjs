// Manual script to count how many times a GET returning a redirect hits the server in a real browser.
// Kept outside `gleam test` (to avoid failing without Chromium). Fake fetch lacks `mode`/`redirect` semantics.
//
//   node test/yumemi_0147_redirect_browser.mjs [navigate.mjs path] [playwright-core path] [chromium path]
//
// Defaults to `src/yumemi/front/navigate.mjs`, root `node_modules/playwright-core`, and Chromium under `~/.cache/ms-playwright`.
// To compare against a prior version, pass `git show <base>:src/yumemi/front/navigate.mjs > /tmp/old.mjs` as arg 1.
// Starts two small Node servers (`/` -> 200 page, `/go` -> 302 to `/`, `/out` -> 302 to another origin),
// clicks links on a page loading `navigate.mjs`, and prints hit counts for `/go`, `/`, and the other origin.
import http from "node:http";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { createRequire } from "node:module";

const navigatePath = path.resolve(process.argv[2] ?? new URL("../build/dev/javascript/yumemi/yumemi/front/navigate.mjs", import.meta.url).pathname);
const require = createRequire(import.meta.url);
const playwrightPath = process.argv[3] ?? "playwright-core";
const { chromium } = require(playwrightPath);
const cacheDir = path.join(os.homedir(), ".cache/ms-playwright");
const chromiumPath = process.argv[4] ?? path.join(cacheDir, fs.readdirSync(cacheDir).filter((d) => /^chromium-\d+$/.test(d)).sort().pop(), "chrome-linux64/chrome");

const counts = {};
const hit = (key) => { counts[key] = (counts[key] ?? 0) + 1; };
const page = (links) => `<!doctype html><html><head><meta charset="utf-8"><title>t</title></head><body>${links}
<script type="module">import { start } from "/nav.mjs"; start({ routes: ["/", "/go", "/out"] });</script></body></html>`;
const links = '<a id="go" href="/go">go</a> <a id="out" href="/out">out</a>';

const other = http.createServer((req, res) => {
  hit(`other ${req.url}`);
  res.writeHead(200, { "content-type": "text/html" }).end(page(links));
});
await new Promise((resolve) => other.listen(0, "127.0.0.1", resolve));
const otherOrigin = `http://127.0.0.1:${other.address().port}`;
const main = http.createServer((req, res) => {
  const url = new URL(req.url, "http://x");
  if (url.pathname === "/nav.mjs") return res.writeHead(200, { "content-type": "text/javascript" }).end(fs.readFileSync(navigatePath));
  if (url.pathname === "/favicon.ico") return res.writeHead(404).end();
  hit(`main ${url.pathname}${req.headers["x-yumemi-navigate"] ? " (fetch)" : ""}`);
  if (url.pathname === "/go") return res.writeHead(302, { location: "/" }).end();
  if (url.pathname === "/out") return res.writeHead(302, { location: otherOrigin + "/" }).end();
  res.writeHead(200, { "content-type": "text/html" }).end(page(links));
});
await new Promise((resolve) => main.listen(0, "127.0.0.1", resolve));
const origin = `http://127.0.0.1:${main.address().port}`;

const browser = await chromium.launch({ executablePath: chromiumPath, args: ["--no-sandbox"] });
const run = async (name, selector, expectUrl) => {
  for (const key of Object.keys(counts)) delete counts[key];
  const tab = await browser.newPage();
  await tab.goto(origin + "/");
  await tab.waitForFunction(() => globalThis.navigation !== undefined);
  for (const key of Object.keys(counts)) delete counts[key];
  // Both before and after end in a page load, so wait for `load` (URL matching could trigger early on `/` or `/go`)
  const loaded = tab.waitForEvent("load", { timeout: 5000 });
  await tab.click(selector);
  await loaded;
  await new Promise((resolve) => setTimeout(resolve, 300));
  const final = tab.url();
  console.log(`${name}: final=${final}${final === expectUrl ? "" : ` NG (expected ${expectUrl})`} requests=${JSON.stringify(counts)}`);
  await tab.close();
};
console.log(`navigate.mjs: ${navigatePath}`);
await run("same-origin 302 (/go -> /)", "#go", origin + "/");
await run("cross-origin 302 (/out -> other)", "#out", otherOrigin + "/");
await browser.close();
main.close();
other.close();
