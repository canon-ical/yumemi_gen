// Run HTTP/MCP parity, generation, and endpoint checks in a child Node process to avoid polluting globals.
import path from "node:path";
import { spawnSync } from "node:child_process";

/// Returns the line-by-line ok/NG output of `test/yumemi_mcp_check.mjs`.
export function mcp_check() {
  const result = spawnSync(process.execPath, [path.resolve("test/yumemi_mcp_check.mjs")], { encoding: "utf8", timeout: 300000 });
  return `${result.stdout}${result.stderr ? `\nSTDERR ${result.stderr}` : ""}`.trim();
}

/// Returns the line-by-line ok/NG output of `test/yumemi_mcp_fail_closed_check.mjs` (missing grant columns, `route_skip`, `_idempotency_key`).
export function fail_closed_check() {
  const result = spawnSync(process.execPath, [path.resolve("test/yumemi_mcp_fail_closed_check.mjs")], { encoding: "utf8", timeout: 60000 });
  return `${result.stdout}${result.stderr ? `\nSTDERR ${result.stderr}` : ""}`.trim();
}
