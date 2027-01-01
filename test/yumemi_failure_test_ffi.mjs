// Runs generated failure-page checks (Node and Chromium) in a child Node process.
import path from "node:path";
import { spawnSync } from "node:child_process";

/// Output lines of `test/yumemi_failure_check.mjs` (one ok / NG per line), silencing shell `console.error`.
export function failure_check() {
  const result = spawnSync(process.execPath, [path.resolve("test/yumemi_failure_check.mjs")], { encoding: "utf8", timeout: 600000 });
  return `${result.stdout}`.trim() + (result.status === 0 ? "" : `\nNG exit ${result.status} ${result.stderr.slice(-600)}`);
}
