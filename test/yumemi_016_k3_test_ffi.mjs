// Runs `test/yumemi_016_k3_check.mjs` (Playwright and generator) once in a child Node process.
import fs from "node:fs";
import path from "node:path";
import { spawnSync } from "node:child_process";

let output = null;

/// Output lines of `test/yumemi_016_k3_check.mjs` (one ok / NG per line), cached across tests to avoid Hex rate limits.
/// If the child exits non-zero, writes full stdout/stderr to `build/k3-fx/check-child.txt` and includes that path plus
/// the key stderr lines (`...Error: ...` and `at file:///...:line`) in the NG line.
export function k3_check() {
  if (output !== null) return output;
  const result = spawnSync(process.execPath, [path.resolve("test/yumemi_016_k3_check.mjs")], { encoding: "utf8", timeout: 600000 });
  const stdout = `${result.stdout ?? ""}`;
  const stderr = `${result.stderr ?? ""}`;
  if (result.status === 0) return (output = stdout.trim());
  const log = path.join("build", "k3-fx", "check-child.txt");
  fs.mkdirSync(path.dirname(log), { recursive: true });
  fs.writeFileSync(log, `exit ${result.status} signal ${result.signal} error ${result.error ?? "-"}\n── stdout ──\n${stdout}\n── stderr ──\n${stderr}`);
  const lines = stderr.split("\n");
  const at = lines.find((line) => /^\s+at .*file:\/\//.test(line))?.trim() ?? lines.find((line) => /^(file:\/\/|\/).*:\d+$/.test(line)) ?? "";
  const error = lines.find((line) => /^\w*(Error|Exception)\b/.test(line)) ?? lines.filter((line) => line.trim() !== "").slice(-1)[0] ?? "";
  output = `${stdout.trim()}\nNG exit ${result.status} signal ${result.signal} (${log}) ${error} ${at} ${result.error ?? ""}`.trim();
  return output;
}
