// Run entry Args decoding checks in a child Node process (without polluting globals).
import path from "node:path";
import { spawnSync } from "node:child_process";

/// Output of `test/yumemi_016_b15a_check.mjs <which>` (one ok / NG line per check).
export function check(which) {
  const result = spawnSync(process.execPath, [path.resolve("test/yumemi_016_b15a_check.mjs"), which], { encoding: "utf8", timeout: 60000 });
  return `${result.stdout}${result.stderr ? `\nSTDERR ${result.stderr}` : ""}`.trim();
}
