// Runs Lambda shell (`yumemi_016_c4b_lambda_check.mjs`) and generated shell (`yumemi_016_c4b_shell_check.mjs`) checks
// in child node processes (isolates globals since `awslambda`, `registerHooks`, and `process.env` are stubbed).
import path from "node:path";
import { spawnSync } from "node:child_process";

const child = (file, timeout) => {
  const result = spawnSync(process.execPath, [path.resolve(file)], { encoding: "utf8", timeout });
  return `${result.stdout}${result.stderr ? `\nSTDERR ${result.stderr}` : ""}`.trim();
};

/// Output of `test/yumemi_016_c4b_lambda_check.mjs` (one ok/NG per line).
export function lambda_check() {
  return child("test/yumemi_016_c4b_lambda_check.mjs", 60000);
}

/// Output of `test/yumemi_016_c4b_shell_check.mjs` (one ok/NG per line).
export function shell_check() {
  return child("test/yumemi_016_c4b_shell_check.mjs", 120000);
}
