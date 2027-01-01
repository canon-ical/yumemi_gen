// Runs Lambda live-signal checks (`yumemi_016_c7_check.mjs`) in a child node process (isolates globals since `console` is stubbed).
import path from "node:path";
import { spawnSync } from "node:child_process";

/// Output of `test/yumemi_016_c7_check.mjs <which>` (one ok/NG per line).
export function c7_check(which) {
  const result = spawnSync(process.execPath, [path.resolve("test/yumemi_016_c7_check.mjs"), which], { encoding: "utf8", timeout: 120000 });
  return `${result.stdout}${result.stderr ? `\nSTDERR ${result.stderr}` : ""}`.trim();
}
