// Run cron Args window checks (`yumemi_016_b14_check.mjs`) in a child Node process
// (isolates mocked `cloudflare:workers`, driver, `awslambda`, `console`, and `Date` globals).
import path from "node:path";
import { spawnSync } from "node:child_process";

/// Output of `test/yumemi_016_b14_check.mjs` (one ok / NG line per check).
export function b14_check() {
  const result = spawnSync(process.execPath, [path.resolve("test/yumemi_016_b14_check.mjs")], { encoding: "utf8", timeout: 120000 });
  return `${result.stdout}${result.stderr ? `\nSTDERR ${result.stderr}` : ""}`.trim();
}
