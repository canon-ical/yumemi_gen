// Runs cross-app entrypoint and consumer domain-error checks (`yumemi_016_c9_check.mjs`) in a child node process
// (isolates globals because it stubs `cloudflare:workers`, driver, `console`, and `fetch`).
import path from "node:path";
import { spawnSync } from "node:child_process";

/// Output of `test/yumemi_016_c9_check.mjs` (one ok/NG per line).
export function c9_check() {
  const result = spawnSync(process.execPath, [path.resolve("test/yumemi_016_c9_check.mjs")], { encoding: "utf8", timeout: 120000 });
  return `${result.stdout}${result.stderr ? `\nSTDERR ${result.stderr}` : ""}`.trim();
}
