// Fixture regeneration check for standard failure pages: regenerates copies of the fixtures with the compiled generator
// (`build/dev/javascript/yumemi_gen/yumemi_gen.mjs`) and verifies:
//
// - Every fixture matches its committed copy byte-for-byte.
// - Faces declaring a failure page (`article_failure/public`) use it and do not import the standard failure page.
// - Faces without a declared failure page import the standard failure page.
// - Faces whose layout areas (including `page`) use `style: []` generate a `plain_area` helper and pass `gleam build`.
//
// Excludes `src/gen/reads/*.gleam`, rewritten `gleam.toml`/`manifest.toml`, `build`, and `node_modules`.
// Outputs one ok/NG line per check under `build/standard-failure` (with esbuild symlinked per copied face).
import fs from "node:fs";
import path from "node:path";
import { spawnSync } from "node:child_process";
import { pathToFileURL } from "node:url";
import { primeFingerprint } from "./yumemi_hex_quiet.mjs";
import { localizeYumemi } from "./yumemi_fixture_deps.mjs";

const root = path.resolve(path.dirname(new URL(import.meta.url).pathname), "..");
const work = path.join(root, "build", "standard-failure");
const out = [];
const check = (name, ok, detail = "") => out.push(`${ok ? "ok" : "NG"} ${name}${ok || detail === "" ? "" : ` ── ${detail}`}`);

const skip = (relative) => /(^|\/)(build|node_modules)(\/|$)/.test(relative) || relative.endsWith("gleam.toml") || relative.endsWith("manifest.toml") || relative.startsWith("src/gen/reads/");
function files(dir, base = dir) {
  return fs.readdirSync(dir, { withFileTypes: true }).flatMap((entry) => {
    const full = path.join(dir, entry.name);
    const relative = path.relative(base, full);
    if (skip(relative) || /(^|\/)src\/gen\/reads\//.test(relative)) return [];
    return entry.isDirectory() ? files(full, base) : [relative];
  });
}

fs.rmSync(work, { recursive: true, force: true });
fs.mkdirSync(work, { recursive: true });
const runner = path.join(work, "gen-run.mjs");
fs.writeFileSync(runner, `import { main } from ${JSON.stringify(pathToFileURL(path.join(root, "build/dev/javascript/yumemi_gen/yumemi_gen.mjs")).href)};\nmain();\n`);

// [fixture name, faces, faces with a declared failure page]
const table = [
  ["article", ["public", "admin"], []],
  ["cms", ["public", "admin"], []],
  ["article_domain", ["public", "admin"], []],
  ["both_targets", ["public"], []],
  ["article_failure", ["public", "admin"], ["public"]],
];
for (const [name, faces, declared] of table) {
  const fixture = path.join(root, "gen/fixtures", name);
  const app = path.join(work, name);
  fs.cpSync(fixture, app, { recursive: true });
  for (const face of faces) {
    fs.rmSync(path.join(app, face, "build"), { recursive: true, force: true });
    fs.rmSync(path.join(app, face, "node_modules"), { recursive: true, force: true });
    fs.mkdirSync(path.join(app, face, "node_modules/.bin"), { recursive: true });
    fs.symlinkSync(path.join(root, "node_modules/.bin/esbuild"), path.join(app, face, "node_modules/.bin/esbuild"));
    fs.symlinkSync(path.join(root, "node_modules/esbuild"), path.join(app, face, "node_modules/esbuild"));
    const toml = path.join(app, face, "gleam.toml");
    fs.writeFileSync(toml, localizeYumemi(fs.readFileSync(toml, "utf8"), root));
  }
  const result = spawnSync(process.execPath, [runner, app, app], { cwd: root, encoding: "utf8", timeout: 300000 });
  const log = `${result.stdout ?? ""}${result.stderr ?? ""}`;
  fs.writeFileSync(path.join(work, `gen-${name}.txt`), log);
  check(`${name}: the generator runs with exit 0`, result.status === 0, log.slice(-400));
  const before = files(fixture).sort();
  const after = files(app).sort();
  const differ = after.filter((file) => !before.includes(file) || !fs.readFileSync(path.join(fixture, file)).equals(fs.readFileSync(path.join(app, file))));
  const missing = before.filter((file) => !after.includes(file));
  check(`${name}: every generated file is byte-identical to the committed fixture (${after.length} files)`, differ.length === 0 && missing.length === 0 && after.length > 20, JSON.stringify({ differ, missing }));
  for (const face of faces) {
    const shell = fs.readFileSync(path.join(app, face, "src/gen/shell.mjs"), "utf8");
    const gate = fs.readFileSync(path.join(app, face, "src/gen/gate.mjs"), "utf8");
    if (declared.includes(face)) {
      check(`${name}/${face} (failure page declared): the shell and the gate use the declared failure page and import no standard page`, shell.includes("}, gateFailurePage);\n") && !shell.includes("standard_failure") && !shell.includes("standardPage") && gate.includes("rules.some(coversEvery)") && gate.includes("const cspUnmatched = "), "");
    } else {
      check(`${name}/${face} (no failure page declared): the shell imports the standard failure page`, shell.includes("front/standard_failure.mjs") && !shell.includes("}, gateFailurePage);\n"), "");
    }
  }
}

// ── Layout areas with `style: []` (`plain_area` generation) ─────────────────────────
const plainRows = [
  ["the Layout's page Area", 'front.area("page", css.Stack(gap: style.s2))\n        |> front.with_area_style(style.page)', 'front.area("page", css.Stack(gap: style.s2))\n        |> front.with_area_style([])'],
  ["the Layout's bars (header, footer)", "front.with_area_style(style.bar)", "front.with_area_style([])"],
];
for (const [index, [name, from, to]] of plainRows.entries()) {
  const app = path.join(work, `plain-area-${index}`);
  fs.cpSync(path.join(root, "gen/fixtures/article"), app, { recursive: true });
  const layout = path.join(app, "public/src/layout.gleam");
  const text = fs.readFileSync(layout, "utf8");
  fs.writeFileSync(layout, text.replaceAll(from, to));
  for (const face of ["public", "admin"]) {
    fs.mkdirSync(path.join(app, face, "node_modules/.bin"), { recursive: true });
    fs.symlinkSync(path.join(root, "node_modules/.bin/esbuild"), path.join(app, face, "node_modules/.bin/esbuild"));
    fs.symlinkSync(path.join(root, "node_modules/esbuild"), path.join(app, face, "node_modules/esbuild"));
    const toml = path.join(app, face, "gleam.toml");
    fs.writeFileSync(toml, localizeYumemi(fs.readFileSync(toml, "utf8"), root));
  }
  const gen = spawnSync(process.execPath, [runner, app, app], { cwd: root, encoding: "utf8", timeout: 300000 });
  const genLog = `${gen.stdout ?? ""}${gen.stderr ?? ""}`;
  primeFingerprint(path.join(app, "public"));
  const build = spawnSync("gleam", ["build", "--target", "javascript"], { cwd: path.join(app, "public"), encoding: "utf8", timeout: 300000 });
  const buildLog = `${build.stdout ?? ""}${build.stderr ?? ""}`;
  fs.writeFileSync(path.join(work, `plain-area-${index}.txt`), genLog + buildLog);
  const loader = fs.readFileSync(path.join(app, "public/src/gen/load/status/page.gleam"), "utf8");
  check(`T4 plain_area: ${name} with style: [] generates (stop code 0), defines plain_area and the face builds`, text !== text.replaceAll(from, to) && gen.status === 0 && genLog.includes("Exit code: 0") && loader.includes("fn plain_area(") && build.status === 0, `${genLog.slice(-300)} ${buildLog.slice(-500)}`);
}

console.log(out.join("\n"));
process.exit(0);
