// Run two runtime checks in child Node processes (without polluting globals).
import path from "node:path";
import { spawnSync } from "node:child_process";

/// Output of `test/yumemi_0122b_check.mjs <which> <verb>` (one ok / NG line per check). `verb` is one runtime verb table entry.
export function runtime_check(which, verb) {
  const result = spawnSync(process.execPath, [path.resolve("test/yumemi_0122b_check.mjs"), which, verb], { encoding: "utf8", timeout: 60000 });
  return `${result.stdout}${result.stderr ? `\nSTDERR ${result.stderr}` : ""}`.trim();
}
