// Runs gate cookie-forwarding checks in a child node process (isolates globals).
import fs from "node:fs";
import path from "node:path";
import { spawnSync } from "node:child_process";

/// Output of `test/yumemi_016_f2_check.mjs <which>` (one ok/NG per line).
export function check(which) {
  const result = spawnSync(process.execPath, [path.resolve("test/yumemi_016_f2_check.mjs"), which], { encoding: "utf8", timeout: 60000 });
  return `${result.stdout}${result.stderr ? `\nSTDERR ${result.stderr}` : ""}`.trim();
}

/// Writes generated gate source to `build/f2-gate/<variant>/gate.mjs` (`route.mjs` is written by the check script).
export function write_gate(variant, text) {
  const dir = path.resolve("build/f2-gate", variant);
  fs.mkdirSync(dir, { recursive: true });
  fs.writeFileSync(path.join(dir, "gate.mjs"), text);
}
