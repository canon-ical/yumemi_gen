import path from "node:path";
import { spawnSync } from "node:child_process";

let output = null;

/// Output of `test/yumemi_016_f4_check.mjs` (one ok/NG per line) so tests share a single run.
export function f4_check() {
  if (output !== null) return output;
  const result = spawnSync(process.execPath, [path.resolve("test/yumemi_016_f4_check.mjs")], { encoding: "utf8", timeout: 180000 });
  output = `${result.stdout}`.trim() + (result.status === 0 ? "" : `\nNG exit ${result.status} ${result.stderr.slice(-600)}`);
  return output;
}
