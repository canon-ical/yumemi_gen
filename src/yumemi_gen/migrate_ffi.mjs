import { readdirSync, statSync } from "node:fs";
import { spawnSync } from "node:child_process";
import { join } from "node:path";
import { arrayOf, listOf } from "./internal/list_ffi.mjs";

/** Slice `text` using JS UTF-16 code unit indices (`start`..`end`), matching glance spans. */
export function slice(text, start, end) {
  return text.slice(start, end);
}

/** Length in UTF-16 code units, matching glance span offsets. */
export function utf16_length(text) {
  return text.length;
}

/** Recursively collect `.gleam` files under `dir`, excluding `build`, `node_modules`, `.git`, and generated `src/gen`. */
export function gleam_files(dir) {
  const found = [];
  const walk = (current) => {
    let entries = [];
    try {
      entries = readdirSync(current);
    } catch {
      return;
    }
    entries.sort();
    for (const entry of entries) {
      if (entry === "build" || entry === "node_modules" || entry === ".git") continue;
      const full = join(current, entry);
      let stat;
      try {
        stat = statSync(full);
      } catch {
        continue;
      }
      if (stat.isDirectory()) {
        if (entry === "gen" && current.endsWith("/src")) continue;
        walk(full);
      } else if (entry.endsWith(".gleam")) {
        found.push(full);
      }
    }
  };
  walk(dir);
  return listOf(found);
}

/** Run `gleam format <files>`; returns true on success. */
export function format_files(files) {
  const list = arrayOf(files);
  if (list.length === 0) return true;
  const out = spawnSync("gleam", ["format", ...list], { encoding: "utf8" });
  if (out.status !== 0) {
    console.error(out.stderr);
    return false;
  }
  return true;
}
