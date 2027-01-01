// Runs cron lease, scheduled time, and deterministic seed checks (`yumemi_016_c5_check.mjs`) in a child node process
// (isolates globals because it stubs `cloudflare:workers`, driver, `awslambda`, and `console`).
import path from "node:path";
import { spawnSync } from "node:child_process";

/// Output of `test/yumemi_016_c5_check.mjs` (one ok/NG per line).
export function c5_check() {
  const result = spawnSync(process.execPath, [path.resolve("test/yumemi_016_c5_check.mjs")], { encoding: "utf8", timeout: 120000 });
  return `${result.stdout}${result.stderr ? `\nSTDERR ${result.stderr}` : ""}`.trim();
}
