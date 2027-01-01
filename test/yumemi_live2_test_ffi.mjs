// Runs the client runtime Playwright checks and generated shell fragment checks in child Node processes.
import path from "node:path";
import { spawnSync } from "node:child_process";

function child(file, timeout) {
  const result = spawnSync(process.execPath, [path.resolve(file)], { encoding: "utf8", timeout });
  return `${result.stdout}${result.stderr ? `\nSTDERR ${result.stderr}` : ""}`.trim();
}

/// Returns the line-by-line ok/NG output of `test/yumemi_live2_check.mjs`.
export function browser_check() {
  return child("test/yumemi_live2_check.mjs", 300000);
}

/// Returns the output of `test/yumemi_live2_shell_check.mjs`.
export function shell_check() {
  return child("test/yumemi_live2_shell_check.mjs", 600000);
}
