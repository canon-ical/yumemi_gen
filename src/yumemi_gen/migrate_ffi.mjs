import { readdirSync, statSync } from "node:fs";
import { spawnSync } from "node:child_process";
import { join } from "node:path";
import { toList } from "../gleam.mjs";

/** glance の位置は JS の文字列の添字(UTF-16)。`start`..`end` の部分。 */
export function slice(text, start, end) {
  return text.slice(start, end);
}

/** UTF-16 の長さ(glance の位置と同じ数え方)。 */
export function utf16_length(text) {
  return text.length;
}

/** `dir` の下の `.gleam` を再帰で集める(`build`・`node_modules`・`.git` と、生成物の `src/gen` は除く)。 */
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
  return toList(found);
}

/** `gleam format <files>`。成功なら true。 */
export function format_files(files) {
  const list = files.toArray();
  if (list.length === 0) return true;
  const out = spawnSync("gleam", ["format", ...list], { encoding: "utf8" });
  if (out.status !== 0) {
    console.error(out.stderr);
    return false;
  }
  return true;
}
