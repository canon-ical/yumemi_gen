// Statically scan the export names of an app-owned pre-entry module (`src/<module>.mjs`).
// Matches `export (async) function(*) name`, `export const|let|var|class name`, and
// `export { a, b as name }` (including `from` re-exports).
// Follows relative `export * from './x.mjs'` targets (each file visited at most once).
// Non-relative `export * from '<package>'` cannot be followed, so `open` is set to true
// (missing names will not fail validation). Comments (`/* */` and `//`) are stripped before
// scanning; regex-based rather than full JS parsing, so `export` inside string literals may match.
import fs from "node:fs";
import path from "node:path";
import { listOf } from "../list_ffi.mjs";

const strip = (text) =>
  text
    .replace(/\/\*[\s\S]*?\*\//g, "")
    .split("\n")
    .map((line) => line.replace(/(^|[^:'"`\\])\/\/.*$/, "$1"))
    .join("\n");

const named = (spec) => {
  const parts = spec.trim().split(/\s+as\s+/);
  return parts[parts.length - 1].trim();
};

/// Returns [fileExists, sortedExportNames, hasUnfollowedStarExport].
export function module_exports(appDir, module) {
  const first = path.join(appDir, "src", `${module}.mjs`);
  if (!fs.existsSync(first) || !fs.statSync(first).isFile()) return [false, listOf([]), false];
  const names = new Set();
  const seen = new Set();
  let open = false;
  const visit = (file) => {
    if (seen.has(file)) return;
    seen.add(file);
    let text;
    try {
      text = strip(fs.readFileSync(file, "utf8"));
    } catch {
      open = true;
      return;
    }
    for (const m of text.matchAll(/\bexport\s+(?:async\s+)?function\s*\*?\s*([A-Za-z_$][\w$]*)/g)) names.add(m[1]);
    for (const m of text.matchAll(/\bexport\s+(?:const|let|var|class)\s+([A-Za-z_$][\w$]*)/g)) names.add(m[1]);
    for (const m of text.matchAll(/\bexport\s*\{([^}]*)\}/g))
      for (const spec of m[1].split(",")) if (spec.trim() !== "") names.add(named(spec));
    for (const m of text.matchAll(/\bexport\s*\*\s*from\s*(['"])([^'"]+)\1/g)) {
      const target = m[2];
      if (target.startsWith("./") || target.startsWith("../")) {
        const next = path.resolve(path.dirname(file), target);
        if (fs.existsSync(next)) visit(next);
        else open = true;
      } else open = true;
    }
  };
  visit(first);
  return [true, listOf([...names].sort()), open];
}
