// Run large upload, presigned PUT recording, and detached blob cleanup checks in a child Node process (`yumemi_016_b11b_check.mjs`).
import path from "node:path";
import { spawnSync } from "node:child_process";

/// Output of `test/yumemi_016_b11b_check.mjs <which>` (one ok / NG line per check).
export function check(which) {
  const result = spawnSync(process.execPath, [path.resolve("test/yumemi_016_b11b_check.mjs"), which], { encoding: "utf8", timeout: 60000 });
  return `${result.stdout}${result.stderr ? `\nSTDERR ${result.stderr}` : ""}`.trim();
}
