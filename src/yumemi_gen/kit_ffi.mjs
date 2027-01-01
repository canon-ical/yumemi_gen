import fs from "node:fs";
import path from "node:path";
import { spawnSync } from "node:child_process";
import { arrayOf, listOf } from "./internal/list_ffi.mjs";

/** Canonical path resolving symlinks; falls back to `path.resolve` if the path does not exist. */
export function real(dir) {
  try {
    return fs.realpathSync(dir);
  } catch {
    return path.resolve(dir);
  }
}

/** Absolute path of `target` resolved relative to `base`. */
export function resolve(base, target) {
  return path.resolve(base, target);
}

/** Run command inheriting stdio and return its exit code (127 if spawning fails). */
export function run_shown(command, args, cwd) {
  const result = spawnSync(command, arrayOf(args), { cwd, stdio: "inherit" });
  if (result.error) return 127;
  return result.status ?? 1;
}

/** Run command capturing output, returning `#(exit, stdout, stderr)` with stdout/stderr trimmed. */
export function run_quiet(command, args, cwd) {
  const result = spawnSync(command, arrayOf(args), { cwd, encoding: "utf8" });
  if (result.error) return [127, "", `${result.error.message}`];
  return [result.status ?? 1, `${result.stdout ?? ""}`.trim(), `${result.stderr ?? ""}`.trim()];
}

export function rename(from, to) {
  try {
    fs.renameSync(from, to);
    return true;
  } catch {
    return false;
  }
}

/** Sorted names of immediate child directories under `dir`, excluding dotfiles. */
export function child_dirs(dir) {
  let entries;
  try { entries = fs.readdirSync(dir, { withFileTypes: true }); } catch { return listOf([]); }
  return listOf(entries.filter((entry) => entry.isDirectory() && !entry.name.startsWith(".")).map((entry) => entry.name).sort());
}

export function absolute(dir) {
  return path.resolve(dir);
}
