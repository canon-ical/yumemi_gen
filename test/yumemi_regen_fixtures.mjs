// Regenerates every fixture that commits generated output (`src/gen`, `priv/static`, `db`, `_diagnostics.txt`) in a
// scratch copy under `build/regen`, and compares the copy with the committed tree. With `--write` the regenerated files
// replace the committed ones (everything except `gleam.toml`, `manifest.toml`, `build` and `node_modules`).
//
//   node test/yumemi_regen_fixtures.mjs [--write] [fixture ...]
import fs from "node:fs";
import path from "node:path";
import { spawnSync } from "node:child_process";
import { localizeYumemi } from "./yumemi_fixture_deps.mjs";

const root = path.resolve(path.dirname(new URL(import.meta.url).pathname), "..");
const fixtures = path.join(root, "gen/fixtures");
const scratch = path.join(root, "build/regen");
const skipped = new Set(["build", "node_modules", ".git"]);
const own = new Set(["gleam.toml", "manifest.toml"]);

const args = process.argv.slice(2);
const write = args.includes("--write");
const wanted = args.filter((arg) => !arg.startsWith("--"));

/** Fixtures that commit generated output: their own `src/gen` exists. */
export function generated() {
  return fs
    .readdirSync(fixtures)
    .filter((name) => fs.existsSync(path.join(fixtures, name, "src/gen")))
    .sort();
}

function files(dir, base = dir, out = []) {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    if (skipped.has(entry.name)) continue;
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) files(full, base, out);
    else out.push(path.relative(base, full));
  }
  return out.sort();
}

function localize(dir) {
  for (const sub of ["", "admin", "public"]) {
    for (const file of own) {
      const target = path.join(dir, sub, file);
      if (fs.existsSync(target)) fs.writeFileSync(target, localizeYumemi(fs.readFileSync(target, "utf8"), root));
    }
    const face = path.join(dir, sub);
    if (sub !== "" && fs.existsSync(path.join(face, "gleam.toml"))) {
      const bin = path.join(face, "node_modules/.bin");
      fs.mkdirSync(bin, { recursive: true });
      fs.symlinkSync(path.join(root, "node_modules/.bin/esbuild"), path.join(bin, "esbuild"));
    }
  }
}

/** Regenerates one fixture in the scratch copy. Returns the files that differ from the committed tree. */
export function regenerate(name) {
  const source = path.join(fixtures, name);
  const copy = path.join(scratch, name);
  fs.rmSync(copy, { recursive: true, force: true });
  fs.mkdirSync(path.dirname(copy), { recursive: true });
  fs.cpSync(source, copy, { recursive: true, filter: (from) => !skipped.has(path.basename(from)) });
  localize(copy);
  const run = spawnSync("gleam", ["run", "-m", "yumemi_gen", "--", copy, copy], { cwd: root, encoding: "utf8" });
  const log = path.join(root, "build/log");
  fs.mkdirSync(log, { recursive: true });
  fs.writeFileSync(path.join(log, `regen_${name}.txt`), (run.stdout ?? "") + (run.stderr ?? ""));
  const diff = [];
  const before = new Set(files(source).filter((file) => !own.has(path.basename(file))));
  const after = new Set(files(copy).filter((file) => !own.has(path.basename(file))));
  for (const file of [...before, ...after]) {
    const a = path.join(source, file);
    const b = path.join(copy, file);
    if (!fs.existsSync(a) || !fs.existsSync(b) || !fs.readFileSync(a).equals(fs.readFileSync(b))) {
      if (!diff.includes(file)) diff.push(file);
    }
  }
  if (write) {
    for (const file of diff) {
      const a = path.join(source, file);
      const b = path.join(copy, file);
      if (fs.existsSync(b)) {
        fs.mkdirSync(path.dirname(a), { recursive: true });
        fs.copyFileSync(b, a);
      } else fs.rmSync(a, { force: true });
    }
  }
  return { diff, status: run.status };
}

if (process.argv[1] === new URL(import.meta.url).pathname) {
  let bad = 0;
  for (const name of wanted.length > 0 ? wanted : generated()) {
    const { diff, status } = regenerate(name);
    console.log(`${name}: generator exit ${status}, ${diff.length} file(s) differ${diff.length > 0 ? ": " + diff.slice(0, 6).join(", ") : ""}`);
    if (diff.length > 0 && !write) bad += 1;
  }
  process.exit(bad === 0 ? 0 : 1);
}
