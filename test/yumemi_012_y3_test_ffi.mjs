// Verify `interactive.mjs` Args encoding per wire type (one ok / NG line per check).
import path from "node:path";
import { spawnSync } from "node:child_process";
import { internals } from "../yumemi/yumemi/front/interactive.mjs";

/// File upload behavior on submit (run in a child Node process because fake DOM/fetch replace globals).
export function runtime_submit() {
  const result = spawnSync(process.execPath, [path.resolve("test/yumemi_012_y3_submit_check.mjs")], { encoding: "utf8", timeout: 60000 });
  return `${result.stdout}${result.stderr ? `\nSTDERR ${result.stderr}` : ""}`.trim();
}

export function runtime_wire() {
  const out = [];
  const check = (name, ok) => out.push((ok ? "ok " : "NG ") + name);
  const w = internals.wireValue;
  const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);
  check("bool true", w("bool", "on") === true && w("bool", "true") === true);
  check("bool false", w("bool", "") === false && w("bool", "False") === false);
  check("bool unreadable stays text", w("bool", "maybe") === "maybe");
  check("int", w("int", "42") === 42 && w("int", "4.2") === "4.2");
  check("float", w("float", "2.5") === 2.5 && w("float", "3") === 3);
  check("option empty is null", w({ option: "int" }, "") === null && w({ option: "int" }, "7") === 7);
  check("list of json strings", same(w({ list: "int" }, '["1","2"]'), [1, 2]));
  check("list of controls", same(w({ list: "text" }, ["a", "b"]), ["a", "b"]));
  check("option list", w({ option: { list: "bool" } }, "") === null);
  check("json body", same(w("json", '{"a":1}'), { a: 1 }) && w("json", "{bad") === "{bad");
  check("path holes are encoded", internals.fillPath("/api/a/:slug/x", { slug: "a b/c" }) === "/api/a/a%20b%2Fc/x");
  check("text", w("text", "x") === "x");
  return out.join("\n");
}

/// Runtime checks: keeping `out` out of controls, error-side GoTo, uncounted list reloads, and typed initial values.
export function runtime_r2() {
  const result = spawnSync(process.execPath, [path.resolve("test/yumemi_012_y3_r2_check.mjs")], { encoding: "utf8", timeout: 60000 });
  return `${result.stdout}${result.stderr ? `\nSTDERR ${result.stderr}` : ""}`.trim();
}
