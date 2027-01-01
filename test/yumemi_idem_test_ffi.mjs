// Run idempotency runtime, entry, client, and cron checks in a child Node process to avoid polluting globals.
import fs from "node:fs";
import path from "node:path";
import { spawnSync } from "node:child_process";

/// Runs `test/yumemi_idem_check.mjs <which>` and returns its line-by-line ok/NG output (`which`: server | client | purge).
export function idem_check(which) {
  const result = spawnSync(process.execPath, [path.resolve("test/yumemi_idem_check.mjs"), which], { encoding: "utf8", timeout: 60000 });
  return `${result.stdout}${result.stderr ? `\nSTDERR ${result.stderr}` : ""}`.trim();
}

/// Writes a single file into a copied fixture directory (used to verify custom SQL overrides generated defaults).
export function write(dir, file, text) {
  const target = path.join(dir, file);
  fs.mkdirSync(path.dirname(target), { recursive: true });
  fs.writeFileSync(target, text);
}
