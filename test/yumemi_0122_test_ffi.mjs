// Run runtime checks in child Node processes (avoiding global pollution) and verify generated import targets.
import fs from "node:fs";
import path from "node:path";
import { spawnSync } from "node:child_process";
import { arrayOf } from "./yumemi_gen/internal/list_ffi.mjs";

/// Output of `test/yumemi_0122_check.mjs <which>` (one ok / NG line per check).
export function runtime_check(which) {
  const result = spawnSync(process.execPath, [path.resolve("test/yumemi_0122_check.mjs"), which], { encoding: "utf8", timeout: 60000 });
  return `${result.stdout}${result.stderr ? `\nSTDERR ${result.stderr}` : ""}`.trim();
}

/// Return relative imports (`.mjs` `from '..'`, `.gleam` `@external(javascript, "..", ..)`) in generated files
/// whose targets exist in neither generated output nor app code, formatted as `<file>: <target>`.
/// Targets leaving `src/` (yumemi runtime, `../gleam.mjs` prelude) resolve in the build tree and are skipped.
export function unresolved_imports(dir, paths, texts) {
  const files = arrayOf(paths);
  const bodies = arrayOf(texts);
  const generated = new Set(files);
  const exists = (target) => {
    const gleam = target.replace(/\.mjs$/, ".gleam");
    return generated.has(target) || generated.has(gleam) || fs.existsSync(path.join(dir, target)) || fs.existsSync(path.join(dir, gleam));
  };
  const missing = [];
  files.forEach((file, index) => {
    const text = bodies[index];
    const specifiers = file.endsWith(".gleam")
      ? [...text.matchAll(/@external\(javascript,\s*"([^"]+)"/g)].map((m) => m[1])
      : file.endsWith(".mjs")
        ? [...text.matchAll(/\b(?:from|import)\s*['"]([^'"]+)['"]/g)].map((m) => m[1])
        : [];
    for (const specifier of specifiers) {
      if (!specifier.startsWith(".")) continue;
      const target = path.posix.normalize(path.posix.join(path.posix.dirname(file), specifier));
      if (!target.startsWith("src/") || target === "src/gleam.mjs") continue;
      if (!exists(target)) missing.push(`${file}: ${specifier}`);
    }
  });
  return missing.join("\n");
}
