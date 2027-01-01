// Runs `yumemi_020_d1_check.mjs` (PostgreSQL and workerd) in a child Node process.
// No timing thresholds; `timeout` is only a hang guard, pass/fail comes from check output lines.
import path from "node:path";
import { spawnSync } from "node:child_process";

/// Output lines of `test/yumemi_020_d1_check.mjs` (one ok / NG per line).
export function d1_check() {
  const result = spawnSync(process.execPath, [path.resolve("test/yumemi_020_d1_check.mjs")], { encoding: "utf8", maxBuffer: 64 * 1024 * 1024, timeout: 600000 });
  return `${result.stdout}${result.stderr ? `\nSTDERR ${result.stderr}` : ""}${result.error ? `\nERROR ${result.error.message}` : ""}`.trim();
}
