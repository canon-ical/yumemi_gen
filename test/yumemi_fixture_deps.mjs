// The fixtures list `yumemi` as a Hex dependency (`>= 1.0.0 and < 2.0.0`), like an app does. The tests build copies of
// the fixtures offline, so they point the copy at a local checkout of `yumemi` instead: `$YUMEMI_DIR`, or the copy
// Gleam downloaded into `build/packages/yumemi`.
import fs from "node:fs";
import path from "node:path";
import { spawnSync } from "node:child_process";

export function yumemiDir(root) {
  const dir = process.env.YUMEMI_DIR ?? path.join(root, "build/packages/yumemi");
  if (!fs.existsSync(path.join(dir, "gleam.toml"))) {
    throw new Error(`no yumemi sources at ${dir}: run gleam deps download, or set YUMEMI_DIR`);
  }
  return dir;
}

function yumemiVersion(dir) {
  const toml = fs.readFileSync(path.join(dir, "gleam.toml"), "utf8");
  const match = toml.match(/^version\s*=\s*"([^"]+)"/m);
  if (!match) throw new Error(`no version in ${path.join(dir, "gleam.toml")}`);
  return match[1];
}

/** `gleam.toml` and `manifest.toml` text of a fixture copy, with `yumemi` pointing at the local checkout. */
export function localizeYumemi(text, root) {
  const rawDir = yumemiDir(root);
  const dir = JSON.stringify(rawDir);
  const version = JSON.stringify(yumemiVersion(rawDir));
  return text
    .replaceAll('yumemi = ">= 1.0.0 and < 2.0.0"', `yumemi = { path = ${dir} }`)
    .replaceAll('yumemi = { version = ">= 1.0.0 and < 2.0.0" }', `yumemi = { path = ${dir} }`)
    .replace(
      /^  \{ name = "yumemi", version = "[^"]+", build_tools = \["gleam"\], requirements = \[[^\]]*\], otp_app = "yumemi", source = "hex", outer_checksum = "[0-9A-F]+" \},$/m,
      `  { name = "yumemi", version = ${version}, build_tools = ["gleam"], requirements = ["gleam_stdlib", "sketch"], source = "local", path = ${dir} },`,
    );
}

/** A source file of the `yumemi` package, by its path inside that package (`src/yumemi/query.gleam`). */
export function yumemiSource(file) {
  return fs.readFileSync(path.join(yumemiDir(process.cwd()), file), "utf8");
}

/** The directory of the local `yumemi` checkout the tests point their copies at. */
export function yumemiDirectory() {
  return yumemiDir(process.cwd());
}

/**
 * Rewrites the constructor-form declarations of a face or app copy to the builder form of `yumemi` 1.0 with the
 * generator's own migrator (`yumemi_gen/migrate`), the way a user moving an app would.
 */
export function migrateApp(dir) {
  const root = path.resolve(path.dirname(new URL(import.meta.url).pathname), "..");
  const runner = path.join(root, "build/log/migrate-run.mjs");
  fs.mkdirSync(path.dirname(runner), { recursive: true });
  const url = new URL(`file://${path.join(root, "build/dev/javascript/yumemi_gen/yumemi_gen/migrate.mjs")}`).href;
  fs.writeFileSync(runner, `import { main } from ${JSON.stringify(url)};\nmain();\n`);
  const result = spawnSync(process.execPath, [runner, dir], { cwd: root, encoding: "utf8" });
  if (result.status !== 0) throw new Error(`migrate ${dir}: ${result.stdout}${result.stderr}`);
}
