// Read app-owned files for version hashing (in `emit/lambda`) and warnings about direct
// references to Workers runtime primitives.
// Reads files under `src/` that do not start with `//// GENERATED` (excluding `.gleam`, which
// the reader unit handles, as well as `node_modules` and `build`) plus `manifest.toml` for
// dependency versions. Paths are relative to `appDir` (e.g. `src/hooks.mjs`, `manifest.toml`)
// and sorted lexicographically. JS files (`.mjs`, `.js`, `.cjs`) and `manifest.toml` are returned
// as UTF-8 text; other files are returned as `sha256:<hex>`.
import crypto from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { listOf } from "../list_ffi.mjs";

const scripts = /\.(mjs|js|cjs)$/;

export function star_scripts(appDir) {
  const src = path.join(appDir, "src");
  const found = [];
  const walk = (dir) => {
    let entries;
    try {
      entries = fs.readdirSync(dir, { withFileTypes: true });
    } catch {
      return;
    }
    for (const entry of entries) {
      const full = path.join(dir, entry.name);
      if (entry.isDirectory()) {
        if (entry.name !== "node_modules" && entry.name !== "build") walk(full);
      } else if (entry.isFile() && !entry.name.endsWith(".gleam")) {
        const bytes = fs.readFileSync(full);
        if (bytes.subarray(0, 14).toString("utf8") === "//// GENERATED") continue;
        const text = scripts.test(entry.name) ? bytes.toString("utf8") : `sha256:${crypto.createHash("sha256").update(bytes).digest("hex")}`;
        found.push([path.relative(appDir, full).split(path.sep).join("/"), text]);
      }
    }
  };
  walk(src);
  try {
    found.push(["manifest.toml", fs.readFileSync(path.join(appDir, "manifest.toml"), "utf8")]);
  } catch {}
  found.sort((a, b) => (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0));
  return listOf(found);
}

// Display label for warnings: last path segment after resolving (e.g. `.` inside `api/` becomes `api`).
export function app_label(dir) {
  return path.basename(path.resolve(dir)) || "app";
}

// Static assets for a face: lists files under `<faceDir>/priv/static` as [leadingSlashPath, sha256Prefix12]
// sorted by path. Excludes Workers asset config files (`/_headers`, `/_redirects`, `/.assetsignore`).
// Returns an empty list if the directory does not exist.
const assetConfig = new Set(["/_headers", "/_redirects", "/.assetsignore"]);

export function static_files(faceDir) {
  const base = path.join(faceDir, "priv", "static");
  const found = [];
  const walk = (dir) => {
    let entries;
    try {
      entries = fs.readdirSync(dir, { withFileTypes: true });
    } catch {
      return;
    }
    for (const entry of entries) {
      const full = path.join(dir, entry.name);
      if (entry.isDirectory()) walk(full);
      else if (entry.isFile()) {
        const at = "/" + path.relative(base, full).split(path.sep).join("/");
        if (assetConfig.has(at)) continue;
        found.push([at, crypto.createHash("sha256").update(fs.readFileSync(full)).digest("hex").slice(0, 12)]);
      }
    }
  };
  walk(base);
  found.sort((a, b) => (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0));
  return listOf(found);
}
