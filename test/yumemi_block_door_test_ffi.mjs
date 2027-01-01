// Runs the client runtime check (Playwright) and generated shell fragment check (Node) in child Node processes.
import path from "node:path";
import { spawnSync } from "node:child_process";

function child(file, timeout) {
  const result = spawnSync(process.execPath, [path.resolve(file)], { encoding: "utf8", timeout });
  return `${result.stdout}${result.stderr ? `\nSTDERR ${result.stderr}` : ""}`.trim();
}

/// Output lines of `test/yumemi_block_door_check.mjs` (one ok / NG per line).
export function browser_check() {
  return child("test/yumemi_block_door_check.mjs", 300000);
}

/// Output lines of `test/yumemi_block_door_shell_check.mjs`.
export function shell_check() {
  return child("test/yumemi_block_door_shell_check.mjs", 600000);
}
