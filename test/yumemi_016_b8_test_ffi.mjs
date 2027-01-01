// Runs challenge verification checks in a child node process (isolates globals since siteverify mocks replace global fetch).
import path from "node:path";
import { spawnSync } from "node:child_process";

/// Output of `test/yumemi_016_b8_check.mjs <which>` (one ok/NG per line).
export function check(which) {
  const result = spawnSync(process.execPath, [path.resolve("test/yumemi_016_b8_check.mjs"), which], { encoding: "utf8", timeout: 60000 });
  return `${result.stdout}${result.stderr ? `\nSTDERR ${result.stderr}` : ""}`.trim();
}
