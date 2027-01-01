// Run the live-signal Durable Object, token, and WebSocket checks under workerd in a child Node process.
import path from "node:path";
import { spawnSync } from "node:child_process";

/// Returns the line-by-line ok/NG output of `test/yumemi_live_check.mjs`.
export function live_check() {
  const result = spawnSync(process.execPath, [path.resolve("test/yumemi_live_check.mjs")], { encoding: "utf8", timeout: 300000 });
  return `${result.stdout}${result.stderr ? `\nSTDERR ${result.stderr}` : ""}`.trim();
}
