import path from "node:path";
import { spawnSync } from "node:child_process";

let output = null;

/// Output of `test/yumemi_016_g2_check.mjs` (one ok/NG per line) so CLI tests share one run (avoiding Hex rate limits).
export function g2_check() {
  if (output !== null) return output;
  const result = spawnSync(process.execPath, [path.resolve("test/yumemi_016_g2_check.mjs")], { encoding: "utf8", timeout: 600000 });
  output = `${result.stdout}`.trim() + (result.status === 0 ? "" : `\nNG exit ${result.status} ${result.stderr.slice(-600)}`);
  return output;
}
