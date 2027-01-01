// Bundles generated JS with esbuild (fails on duplicate declarations just like wrangler build).
// Runs in a child Node process because esbuild's build is async. Relative imports within the app are resolved;
// external imports (framework / Gleam build output) are left external.
import path from "node:path";
import { spawnSync } from "node:child_process";
import { pathToFileURL } from "node:url";

/// Bundles each newline-separated entry under `dir`, returning one `ok <path>` / `NG <path> ── <error>` per line.
export function bundle(dir, entries) {
  const esbuild = pathToFileURL(path.resolve("node_modules/esbuild/lib/main.js")).href;
  const code = `
import fs from "node:fs";
import path from "node:path";
const esbuild = await import(${JSON.stringify(esbuild)});
const dir = ${JSON.stringify(dir)};
const outside = {
  name: "outside",
  setup(build) {
    build.onResolve({ filter: /.*/ }, (args) => {
      if (args.kind === "entry-point") return undefined;
      if (args.path.startsWith(".")) {
        const target = path.resolve(args.resolveDir, args.path);
        if (fs.existsSync(target)) return { path: target };
      }
      return { path: args.path, external: true };
    });
  },
};
for (const entry of ${JSON.stringify(entries.split("\n"))}) {
  try {
    await esbuild.build({ entryPoints: [path.join(dir, entry)], bundle: true, format: "esm", platform: "neutral", write: false, logLevel: "silent", plugins: [outside] });
    console.log("ok " + entry);
  } catch (error) {
    console.log("NG " + entry + " ── " + (error.errors ?? []).map((item) => item.text).join(" / "));
  }
}
`;
  const result = spawnSync(process.execPath, ["--input-type=module", "-e", code], { encoding: "utf8", timeout: 120000 });
  return `${result.stdout}${result.stderr ? `\nSTDERR ${result.stderr}` : ""}`.trim();
}
