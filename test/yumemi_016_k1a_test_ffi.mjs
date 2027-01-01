import path from "node:path";
import { spawnSync } from "node:child_process";

let output = null;

/// Output lines of `test/yumemi_016_k1a_check.mjs` (one ok / NG per line), cached across tests to avoid Hex rate limits.
export function k1a_check() {
  if (output !== null) return output;
  const result = spawnSync(process.execPath, [path.resolve("test/yumemi_016_k1a_check.mjs")], { encoding: "utf8", timeout: 600000 });
  output = `${result.stdout}`.trim() + (result.status === 0 ? "" : `\nNG exit ${result.status} ${result.stderr.slice(-600)}`);
  return output;
}
