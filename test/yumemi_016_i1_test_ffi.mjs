// Runs the dual-target parity check (`yumemi_016_i1_check.mjs`) in a child Node process so `registerHooks`,
// `process.env`, `fetch`, and workerd globals stay isolated. Waits on workerd's control fd listen event (no fixed timeout).
import path from "node:path";
import { spawnSync } from "node:child_process";

/// Output lines of `test/yumemi_016_i1_check.mjs` (one ok / NG per line).
export function i1_check() {
  const result = spawnSync(process.execPath, [path.resolve("test/yumemi_016_i1_check.mjs")], { encoding: "utf8", maxBuffer: 64 * 1024 * 1024 });
  return `${result.stdout}${result.stderr ? `\nSTDERR ${result.stderr}` : ""}`.trim();
}
