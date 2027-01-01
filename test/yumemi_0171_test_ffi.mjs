// Checks that bundled `client.mjs` contains no comments.
// Searching literally for `//` or `/*` triggers false positives on URLs inside strings, so re-run esbuild
// with `--minify-whitespace --legal-comments=none` (same as bundling). Any comment changes the output; strings do not.
import fs from "node:fs";
import path from "node:path";
import { spawnSync } from "node:child_process";

const esbuild = path.resolve("node_modules/.bin/esbuild");
const reprint = (text) => {
  const result = spawnSync(esbuild, ["--format=esm", "--minify-whitespace", "--legal-comments=none"], { input: text, encoding: "utf8", maxBuffer: 1 << 28 });
  if (result.status !== 0) throw new Error(`esbuild ${result.status}: ${result.stderr}`);
  return result.stdout;
};

/// Returns "" if `client.mjs` in the face dir has no comments, or a reason string otherwise.
export function client_comment_free(file) {
  const text = fs.readFileSync(path.resolve(file), "utf8");
  if (text.startsWith("//") || text.includes("\n//")) return "行頭が注釈(GENERATED の行か道の印)";
  return reprint(text) === text ? "" : "esbuild の再出力が入力と違う(注釈が残っている)";
}

/// Self-check: ignores `//` inside strings and catches added line or block comments.
export function detector_self_check() {
  const clean = 'var url="https://example.com/a";var re=/a\\/\\/b/;console.log(url,re);\n';
  if (reprint(clean) !== clean) return "文字列の `//` を注釈と誤検知した";
  if (reprint(`// memo\n${clean}`) === `// memo\n${clean}`) return "行の注釈を見逃した";
  if (reprint(`/* memo */${clean}`) === `/* memo */${clean}`) return "ブロックの注釈を見逃した";
  return "";
}
