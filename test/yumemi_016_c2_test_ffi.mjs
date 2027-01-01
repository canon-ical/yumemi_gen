// Runs health and Workers shell checks in a child node process (isolates globals since `cloudflare:workers` is stubbed) and writes fixture files.
import fs from "node:fs";
import path from "node:path";
import { spawnSync } from "node:child_process";

/// Output of `test/yumemi_016_c2_check.mjs` (one ok/NG per line).
export function c2_check() {
  const result = spawnSync(process.execPath, [path.resolve("test/yumemi_016_c2_check.mjs")], { encoding: "utf8", timeout: 60000 });
  return `${result.stdout}${result.stderr ? `\nSTDERR ${result.stderr}` : ""}`.trim();
}

/// Writes `text` to `file` under `dir`, creating parent directories.
export function put(dir, file, text) {
  const target = path.join(dir, file);
  fs.mkdirSync(path.dirname(target), { recursive: true });
  fs.writeFileSync(target, text);
}
