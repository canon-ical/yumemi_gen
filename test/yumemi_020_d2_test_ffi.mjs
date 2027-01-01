// Runs `yumemi_020_d2_check.mjs` (connection reuse with PostgreSQL) in a child Node process and reads
// the generated `targets.json` env table. No timing thresholds; `timeout` is only a hang guard.
// Pass/fail is determined by the check output lines.
import path from "node:path";
import { spawnSync } from "node:child_process";
import { listOf } from "./yumemi_gen/internal/list_ffi.mjs";

/// Output lines of `test/yumemi_020_d2_check.mjs` (one ok / NG per line).
export function d2_check() {
  const result = spawnSync(process.execPath, [path.resolve("test/yumemi_020_d2_check.mjs")], { encoding: "utf8", maxBuffer: 64 * 1024 * 1024, timeout: 600000 });
  return `${result.stdout}${result.stderr ? `\nSTDERR ${result.stderr}` : ""}${result.error ? `\nERROR ${result.error.message}` : ""}`.trim();
}

/// List of env var names in `targets.json`.
export function env_names(text) {
  return listOf(JSON.parse(text).env.map((row) => row.name));
}

/// Single env entry from `targets.json` as a JSON string, or "" if absent.
export function env_row(text, name) {
  const row = JSON.parse(text).env.find((item) => item.name === name);
  return row ? JSON.stringify(row) : "";
}

/// Output lines of `test/yumemi_020_d2r2_check.mjs` (Hyperdrive cache guard and post-connect auth/system errors).
export function d2r2_check() {
  const result = spawnSync(process.execPath, [path.resolve("test/yumemi_020_d2r2_check.mjs")], { encoding: "utf8", maxBuffer: 64 * 1024 * 1024, timeout: 600000 });
  return `${result.stdout}${result.stderr ? `\nSTDERR ${result.stderr}` : ""}${result.error ? `\nERROR ${result.error.message}` : ""}`.trim();
}
