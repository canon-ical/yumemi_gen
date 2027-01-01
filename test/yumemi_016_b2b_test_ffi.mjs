import path from "node:path";
import { spawnSync } from "node:child_process";

let output = null;

/// Captures output of `test/yumemi_016_b2b_check.mjs` (one ok/NG per line) so tests share a single run (codegen, build, and bundling are slow).
export function b2b_check() {
  if (output !== null) return output;
  const result = spawnSync(process.execPath, [path.resolve("test/yumemi_016_b2b_check.mjs")], { encoding: "utf8", timeout: 600000 });
  output = `${result.stdout}`.trim() + (result.status === 0 ? "" : `\nNG exit ${result.status} ${result.stderr.slice(-600)}`);
  return output;
}
