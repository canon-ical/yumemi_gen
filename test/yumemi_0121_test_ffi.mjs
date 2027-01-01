// Run runtime checks in child Node processes (without polluting globals). One ok / NG line per check.
import path from "node:path";
import { spawnSync } from "node:child_process";

function child(file) {
  const result = spawnSync(process.execPath, [path.resolve(file)], { encoding: "utf8", timeout: 60000 });
  return `${result.stdout}${result.stderr ? `\nSTDERR ${result.stderr}` : ""}`.trim();
}

/// Test `ctx.read` when a Service imports two same-named reads (`runtime.mjs`).
export function runtime_read() {
  return child("test/yumemi_0121_read_check.mjs");
}

/// Test refusal and failure state transitions (`interactive.mjs`).
export function runtime_states() {
  return child("test/yumemi_0121_state_check.mjs");
}

/// Test `[hidden]` CSS rules in Chromium (`css` is the full generated `style.css` passed on stdin).
export function hidden_in_chromium(css) {
  const result = spawnSync(process.execPath, [path.resolve("test/yumemi_0142_hidden_check.mjs")], { input: css, encoding: "utf8", timeout: 120000 });
  return `${result.stdout}${result.stderr ? `\nSTDERR ${result.stderr}` : ""}`.trim();
}
