// Runs consent declaration checks in a child node process (isolates globals).
import fs from "node:fs";
import path from "node:path";
import { spawnSync } from "node:child_process";

/// Output of `test/yumemi_016_b9_check.mjs <which>` (one ok/NG per line).
export function check(which) {
  const result = spawnSync(process.execPath, [path.resolve("test/yumemi_016_b9_check.mjs"), which], { encoding: "utf8", timeout: 60000 });
  return `${result.stdout}${result.stderr ? `\nSTDERR ${result.stderr}` : ""}`.trim();
}

/// Writes `text` to `file` inside fixture copy `dir`, creating parent directories.
export function write_file(dir, file, text) {
  const target = path.join(dir, file);
  fs.mkdirSync(path.dirname(target), { recursive: true });
  fs.writeFileSync(target, text);
}
