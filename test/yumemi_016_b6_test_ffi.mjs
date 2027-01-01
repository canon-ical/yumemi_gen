// Runs quota and counter SQL checks (`yumemi_016_b6_check.mjs`) in a child node process.
import path from "node:path";
import { spawnSync } from "node:child_process";

/// Output of `test/yumemi_016_b6_check.mjs <which>` (one ok/NG per line).
export function check(which) {
  const result = spawnSync(process.execPath, [path.resolve("test/yumemi_016_b6_check.mjs"), which], { encoding: "utf8", timeout: 60000 });
  return `${result.stdout}${result.stderr ? `\nSTDERR ${result.stderr}` : ""}`.trim();
}
