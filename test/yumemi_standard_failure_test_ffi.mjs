// Runs standard failure page runtime checks (`yumemi/front/standard_failure.mjs`), fixture regeneration,
// and Node/Chromium serving checks in child Node processes. Each returns one ok/NG line per check.
import path from "node:path";
import { spawnSync } from "node:child_process";
import { standardFailurePage } from "../yumemi/yumemi/front/standard_failure.mjs";

function child(file) {
  const result = spawnSync(process.execPath, [path.resolve(file)], { encoding: "utf8", timeout: 600000 });
  return `${result.stdout}`.trim() + (result.status === 0 ? "" : `\nNG exit ${result.status} ${`${result.stderr}`.slice(-600)}`);
}

/// Runs `test/yumemi_standard_failure_check.mjs` (fixture regeneration and `plain_area` check).
export function regenerate_check() {
  return child("test/yumemi_standard_failure_check.mjs");
}

/// Runs `test/yumemi_standard_failure_serve_check.mjs` (serves the generated face in Node and Chromium).
export function serve_check() {
  return child("test/yumemi_standard_failure_serve_check.mjs");
}

const messages = {
  forbidden: "You do not have access to this page.",
  unavailable: "This page is not available right now. Please try again later.",
  not_found: "This page could not be found.",
};

/// Verifies status, headers, title, heading, message, logo, and absence of external resources for each status code.
/// Returns a Promise (since `Response.text()` is async) that rejects on any NG line or count mismatch.
export async function page_check() {
  const out = [];
  const check = (name, ok, detail = "") => out.push(`${ok ? "ok" : "NG"} ${name}${ok || detail === "" ? "" : ` ── ${detail}`}`);
  const rows = [
    [401, "Unauthorized", "forbidden"],
    [403, "Forbidden", "forbidden"],
    [404, "Not Found", "not_found"],
    [405, "Method Not Allowed", "not_found"],
    [410, "Gone", "not_found"],
    [418, "Client Error", "not_found"],
    [500, "Internal Server Error", "unavailable"],
    [502, "Bad Gateway", "unavailable"],
    [503, "Service Unavailable", "unavailable"],
    [504, "Gateway Timeout", "unavailable"],
    [599, "Server Error", "unavailable"],
  ];
  for (const [status, reason, kind] of rows) {
    const response = standardFailurePage(status);
    const html = await response.text();
    const headers = Object.fromEntries(response.headers);
    const others = Object.entries(messages).filter(([other]) => other !== kind).map(([, text]) => text);
    check(
      `${status}: status, headers, title "${status} ${reason}", the ${kind} message, the yumemi logo`,
      response.status === status
        && headers["content-type"] === "text/html; charset=utf-8"
        && headers["cache-control"] === "no-store"
        && headers["content-security-policy"] === "default-src 'none'; style-src 'unsafe-inline'"
        && Object.keys(headers).length === 3
        && html.startsWith("<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\">")
        && html.includes(`<title>${status} ${reason}</title>`)
        && html.includes(`<h1>${status}</h1><p class="reason">${reason}</p>`)
        && html.includes(messages[kind])
        && others.every((text) => !html.includes(text))
        && html.includes('<meta name="robots" content="noindex">')
        && html.includes('role="img" aria-label="yumemi"'),
      `${response.status} ${JSON.stringify(headers)} ${html.slice(0, 200)}`,
    );
  }
  // Strip the SVG namespace declaration (`xmlns="http://www.w3.org/2000/svg"`) since it is not a network fetch.
  const html = (await standardFailurePage(404).text()).replaceAll('xmlns="http://www.w3.org/2000/svg"', "");
  const external = ["<link", "<script", "src=", "href=", "@import", "http:", "https:", "//"].filter((part) => html.includes(part));
  const urls = html.match(/url\([^)]*\)/g) ?? [];
  check("no external resource: no <link, <script, src=, href=, @import, http:, https:, //, and url( only for in-document #fragments", external.length === 0 && urls.every((url) => /^url\(#[A-Za-z]+\)$/.test(url)), JSON.stringify({ external, urls }));
  check("no yumemi.dev link, no path, no env name", !html.includes("yumemi.dev") && !html.includes("<a") && !html.includes("PUBLIC_"));
  const ng = out.filter((line) => !line.startsWith("ok "));
  if (ng.length > 0 || out.length !== 13) throw new Error(`standard page: ${out.length} lines\n${ng.join("\n")}`);
}
