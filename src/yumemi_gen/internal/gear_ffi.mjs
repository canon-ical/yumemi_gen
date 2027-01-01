// Gear manifest reading and JS static scanning.
//
// - Reading: loads locked packages via `gen_ffi.mjs`'s `locked_packages` (or `unlocked_packages`
//   when no lockfile is present), reusing `[yumemi] gear` and `targets` from those results.
//   Only per-target tables not included there (`[yumemi.targets.<target>]` `module = "…"` and
//   Workers `durable_objects`) are re-read from the gear's `gleam.toml` via `readTomlTables`.
//   For `yumemi gear check`, the gear itself is loaded through `unlocked_packages` using a
//   temporary one-line wrapper package so both paths share the same reader.
// - Scanning: blanks out comments and string contents while preserving line numbers, then extracts
//   import specifiers, Workers runtime primitives, `x.env` / `process.env` reads, bare `env.<name>`
//   reads, whole-`env` bindings (destructuring/aliasing), and literal `x.secret("…")` / `x.vars("…")`
//   names. This is a best-effort lexical check, not a sandbox: aliasing (`const b = env.X; b.get()`),
//   computed keys (`x["secret"]("A")`), or passing `x.env` to a function are not caught.
// - `scan_js` and `workers_parts` are also used to warn about Workers primitives in app-owned code.

import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { Result$Error, Result$Ok } from "../../gleam.mjs";
import { listOf } from "./list_ffi.mjs";
import { locked_packages, package_info, readTomlTables, TomlUnreadable, unlocked_packages } from "../gen_ffi.mjs";

// ── Scanning ───────────────────────────────────────────────────────────────

// Keywords after which `/` begins a regex literal (after other identifiers, numbers, `)`, or `]`, `/` is division).
const REGEX_AFTER_WORDS = new Set(["return", "typeof", "instanceof", "in", "of", "new", "delete", "void", "throw", "case", "do", "else", "yield", "await"]);

/**
 * Code-only view of JS source: replaces comments, string/template text segments, and regex bodies
 * with spaces while preserving newlines (so lengths and line numbers match the original source).
 * Quotes and template `${ ... }` interpolation expressions are preserved.
 */
export function js_code_view(source) {
  const out = source.split("");
  const n = source.length;
  const blank = (from, to) => {
    for (let k = from; k < to && k < n; k += 1) if (out[k] !== "\n") out[k] = " ";
  };
  const templates = []; // `{` brace depth when each `${` interpolation was opened
  let depth = 0;
  let last = ""; // previous significant token (full word for identifiers/keywords)
  let i = 0;
  // Scan a template literal text segment from `start`, returning the index after closing `` ` `` or `${`.
  const template = (start) => {
    let j = start;
    while (j < n) {
      if (source[j] === "\\") { j += 2; continue; }
      if (source[j] === "`") { blank(start, j); last = "\""; return j + 1; }
      if (source[j] === "$" && source[j + 1] === "{") {
        blank(start, j);
        templates.push(depth);
        depth += 1;
        last = "{";
        return j + 2;
      }
      j += 1;
    }
    blank(start, n);
    return n;
  };
  while (i < n) {
    const char = source[i];
    const next = source[i + 1];
    if (char === "/" && next === "/") {
      let j = source.indexOf("\n", i);
      if (j < 0) j = n;
      blank(i, j);
      i = j;
      continue;
    }
    if (char === "/" && next === "*") {
      const close = source.indexOf("*/", i + 2);
      const end = close < 0 ? n : close + 2;
      blank(i, end);
      i = end;
      continue;
    }
    if (char === "\"" || char === "'") {
      let j = i + 1;
      while (j < n && source[j] !== char && source[j] !== "\n") j += source[j] === "\\" ? 2 : 1;
      blank(i + 1, j);
      i = j + 1;
      last = "\"";
      continue;
    }
    if (char === "`") {
      i = template(i + 1);
      continue;
    }
    if (char === "{") { depth += 1; last = "{"; i += 1; continue; }
    if (char === "}") {
      depth -= 1;
      if (templates.length > 0 && templates[templates.length - 1] === depth) {
        templates.pop();
        i = template(i + 1);
        continue;
      }
      last = "}";
      i += 1;
      continue;
    }
    if (char === "/") {
      const regex = last === "" || (/^[A-Za-z_$]/.test(last) ? REGEX_AFTER_WORDS.has(last) : !/^[0-9)\]"]/.test(last));
      if (regex) {
        let j = i + 1;
        let inClass = false;
        while (j < n && source[j] !== "\n") {
          if (source[j] === "\\") { j += 2; continue; }
          if (source[j] === "[") inClass = true;
          else if (source[j] === "]") inClass = false;
          else if (source[j] === "/" && !inClass) break;
          j += 1;
        }
        blank(i + 1, j);
        i = j + 1;
        while (i < n && /[a-z]/.test(source[i])) i += 1;
        last = "\"";
        continue;
      }
      last = "/";
      i += 1;
      continue;
    }
    if (/[A-Za-z_$0-9]/.test(char)) {
      let j = i + 1;
      while (j < n && /[A-Za-z_$0-9]/.test(source[j])) j += 1;
      last = source.slice(i, j);
      i = j;
      continue;
    }
    if (!/\s/.test(char)) last = char;
    i += 1;
  }
  return out.join("");
}

/** 1-based line number of character offset `index`. */
function lineAt(source, index) {
  let line = 1;
  for (let k = 0; k < index && k < source.length; k += 1) if (source[k] === "\n") line += 1;
  return line;
}

/** Original text inside a literal starting at `quote` in `view`. Returns `"?"` for interpolated templates unless `raw` is true. */
function literalAt(source, view, quote, raw = false) {
  const mark = view[quote];
  const close = view.indexOf(mark, quote + 1);
  const text = source.slice(quote + 1, close < 0 ? source.length : close);
  return mark === "`" && text.includes("${") && !raw ? "?" : text;
}

// Workers binding method names (KV, R2, D1, Queues, DO, Rate Limiting, Workflows, Service bindings, Analytics Engine).
const WORKERS_METHODS = "get|put|delete|list|send|sendBatch|limit|idFromName|idFromString|fetch|run|input|prepare|batch|head|getWithMetadata|newUniqueId|writeDataPoint";
const MEMBER = String.raw`\s*(?:\?\.|\.)\s*`;

/**
 * Scan JS source and return `[line, kind, text]` tuples in source order. Kinds:
 * - "import": static/dynamic import and require specifiers ("?" for non-literal targets)
 * - "workers": Workers runtime primitives (binding method calls on `env`, global `caches.default` /
 *   `caches.open(`, `new WebSocketPair`, `new HTMLRewriter`, `request.cf`)
 * - "env": `x.env.<name>`, `x.env[...]`, bare `env.<name>`, and `process.env` reads (calls matching a
 *   Workers binding method like `x.env.X.get(` are reported once under "workers" instead)
 * - "env_whole": assigning `env` directly to a binding/default (e.g. `const { A } = x.env`, `const e = x.env`, `= env`)
 * - "name": literal string argument passed to `x.secret("…")` or `x.vars("…")`
 */
export function scan_js(source) {
  return listOf(scan(source).map((found) => [found.line, found.kind, found.text]));
}

/** Return only Workers primitives (including `cloudflare:*` imports) as `[line, text]` tuples. */
export function workers_parts(source) {
  return listOf(
    scan(source)
      .filter((found) => found.kind === "workers" || (found.kind === "import" && found.text.startsWith("cloudflare:")))
      .map((found) => [found.line, found.kind === "import" ? `import "${found.text}"` : found.text]),
  );
}

function scan(source) {
  const view = js_code_view(source);
  const found = [];
  const add = (index, kind, text) => found.push({ index, line: lineAt(source, index), kind, text });
  // Imports: `import ... from "x"`, `export ... from "x"`, `import "x"`, `import("x")`, `require("x")`.
  // Line number is anchored at the specifier quote so semicolon-less code like `export const a = 1\n... from "x"`
  // does not get attributed to the earlier `export` line.
  for (const match of view.matchAll(/(?<![\w$.])(?:import|export)\s+[^'"`;()]*?(?<![\w$])from\s*(['"`])/g)) {
    add(match.index + match[0].length - 1, "import", literalAt(source, view, match.index + match[0].length - 1));
  }
  for (const match of view.matchAll(/(?<![\w$.])import\s*(['"`])/g)) {
    add(match.index, "import", literalAt(source, view, match.index + match[0].length - 1));
  }
  for (const match of view.matchAll(/(?<![\w$.])(?:import|require)\s*\(\s*/g)) {
    const at = match.index + match[0].length;
    // Only extract single-literal specifiers (`import("x")`); mark dynamic forms (`import("x" + y)`, `import(y)`) as "?".
    const close = /['"`]/.test(view[at] ?? "") ? view.indexOf(view[at], at + 1) : -1;
    const whole = close >= 0 && /^\s*[,)]/.test(view.slice(close + 1));
    add(match.index, "import", whole ? literalAt(source, view, at) : "?");
  }
  // Workers bindings: `env.X.get(`, `env["X"].get(`, `env.X.get?.(` (including `x.env.X...` and `this.env.X...`).
  const bindings = new Set(); // offsets of `env` already matched as bindings (avoid double-reporting as `env` reads)
  for (const match of view.matchAll(new RegExp(String.raw`(?<![\w$])env(?:${MEMBER}[A-Za-z_$][\w$]*|\s*(?:\?\.)?\s*\[[^\]\n]*\])${MEMBER}(?:${WORKERS_METHODS})\s*(?:\?\.)?\s*\(`, "g"))) {
    bindings.add(match.index);
    add(match.index, "workers", source.slice(match.index, match.index + match[0].length).replace(/\s+/g, ""));
  }
  // Global `caches.default`, `caches.open(`, `new WebSocketPair`, `new HTMLRewriter`, and `request.cf`.
  // Avoid matching plain variable/parameter/property names like `const caches = new Map()` or `x.caches.default`;
  // allow explicit `globalThis.` / `self.` prefixes.
  for (const match of view.matchAll(new RegExp(String.raw`(?<![\w$])(?:(?:globalThis|self)${MEMBER})?caches${MEMBER}(default(?![\w$])|open\s*\()`, "g"))) {
    if (/\.\s*$/.test(view.slice(0, match.index))) continue;
    add(match.index, "workers", match[1] === "default" ? "caches.default" : "caches.open(");
  }
  for (const match of view.matchAll(/(?<![\w$.])new\s+(?:(?:globalThis|self)\s*\.\s*)?(WebSocketPair|HTMLRewriter)(?![\w$])/g)) {
    add(match.index, "workers", `new ${match[1]}`);
  }
  for (const match of view.matchAll(new RegExp(String.raw`(?<![\w$])(?:request|req)${MEMBER}cf(?![\w$])`, "g"))) {
    if (/\.\s*$/.test(view.slice(0, match.index))) continue;
    add(match.index, "workers", source.slice(match.index, match.index + match[0].length).replace(/\s+/g, ""));
  }
  // Environment reads: `x.env.<name>`, `x.env[...]`, bare `env.<name>`, and `process.env`.
  // Gears should read secrets/config through `x.secret` / `x.vars`; `gear.gleam` decides which files allow Workers env access.
  for (const match of view.matchAll(new RegExp(String.raw`(?<![\w$])process${MEMBER}env(?![\w$])`, "g"))) {
    add(match.index, "env", "process.env");
  }
  for (const match of view.matchAll(new RegExp(String.raw`(?<=[\w$\])]\s*)(?:\?\.|\.)\s*(env)(?:${MEMBER}[A-Za-z_$][\w$]*|\s*(?:\?\.)?\s*\[[^\]\n]*\])`, "g"))) {
    const at = match.index + match[0].indexOf("env", 1);
    if (bindings.has(at)) continue;
    const head = view.slice(0, match.index).match(/([A-Za-z_$][\w$]*)\s*$/);
    if (head?.[1] === "process") continue;
    const start = chainStart(view, match.index);
    add(start, "env", source.slice(start, match.index + match[0].length).replace(/\s+/g, ""));
  }
  for (const match of view.matchAll(new RegExp(String.raw`(?<![\w$.])env(?:${MEMBER}[A-Za-z_$][\w$]*|\s*(?:\?\.)?\s*\[[^\]\n]*\])`, "g"))) {
    if (bindings.has(match.index)) continue;
    add(match.index, "env", source.slice(match.index, match.index + match[0].length).replace(/\s+/g, ""));
  }
  // Whole-env bindings: RHS ends at `<expr>.env` or `env` with no further member access or call (destructuring/aliasing/defaults).
  for (const match of view.matchAll(/(?<![=!<>])=(?![=>])\s*/g)) {
    const at = match.index + match[0].length;
    const whole = view.slice(at).match(/^(?:[A-Za-z_$][\w$]*\s*(?:\?\.|\.)\s*)*env(?![\w$])/);
    if (!whole || /^\s*(?:\?\.|\.|\[|\(|`)/.test(view.slice(at + whole[0].length))) continue;
    const text = source.slice(at, at + whole[0].length).replace(/\s+/g, "");
    if (text === "process.env" || text === "process?.env") continue;
    add(at, "env_whole", text);
  }
  // App config/secret names: `.secret("…")` and `.vars("…")` (including optional chaining). Keep raw text for template literals.
  for (const match of view.matchAll(new RegExp(String.raw`(?:\?\.|\.)\s*(secret|vars)\s*(?:\?\.)?\s*\(\s*(['"\`])`, "g"))) {
    const quote = match.index + match[0].length - 1;
    const literal = literalAt(source, view, quote, true);
    add(match.index, "name", `${match[1]}(${view[quote]}${literal}${view[quote]})`);
  }
  return found.sort((left, right) => left.index - right.index);
}

/**
 * Find the start offset of the member/call chain ending at `end` (the `.` of `.env`),
 * walking back through `a.b`, `a?.b`, `f()`, `a[0]`, and `import.meta` so expressions like
 * `foo().env.A` and `import.meta.env.X` are not truncated.
 */
function chainStart(view, end) {
  const skip = (at) => {
    while (at > 0 && /\s/.test(view[at - 1])) at -= 1;
    return at;
  };
  let start = end;
  for (;;) {
    let at = skip(start);
    const last = view[at - 1];
    if (last === ")" || last === "]") {
      const open = last === ")" ? "(" : "[";
      let depth = 0;
      let k = at - 1;
      for (; k >= 0; k -= 1) {
        if (view[k] === last) depth += 1;
        else if (view[k] === open && --depth === 0) break;
      }
      if (k < 0) return start;
      start = k;
      continue;
    }
    if (last === undefined || !/[\w$]/.test(last)) return start;
    while (at > 0 && /[\w$]/.test(view[at - 1])) at -= 1;
    start = at;
    const dot = skip(start);
    if (view[dot - 1] !== ".") return start;
    start = view[dot - 2] === "?" ? dot - 2 : dot - 1;
  }
}

/** Code-only view of Gleam source: replaces `//` comments and string contents with spaces while preserving line numbers. */
function gleamCodeView(source) {
  const out = source.split("");
  const n = source.length;
  let i = 0;
  while (i < n) {
    if (source[i] === "/" && source[i + 1] === "/") {
      while (i < n && source[i] !== "\n") { out[i] = " "; i += 1; }
      continue;
    }
    if (source[i] === "\"") {
      let j = i + 1;
      while (j < n && source[j] !== "\"") j += source[j] === "\\" ? 2 : 1;
      for (let k = i + 1; k < j && k < n; k += 1) if (out[k] !== "\n") out[k] = " ";
      i = j + 1;
      continue;
    }
    i += 1;
  }
  return out.join("");
}

/** Return `@external(javascript, "<module>", ...)` targets as `[line, module]` tuples, ignoring comments. */
export function gleam_externals(source) {
  const view = gleamCodeView(source);
  const found = [];
  for (const match of view.matchAll(/@external\s*\(\s*javascript\s*,\s*"/g)) {
    const quote = match.index + match[0].length - 1;
    const close = view.indexOf("\"", quote + 1);
    found.push([lineAt(source, match.index), source.slice(quote + 1, close < 0 ? source.length : close)]);
  }
  return listOf(found);
}

/** 1-based line number for a UTF-8 byte offset (e.g. a glance Span). */
export function line_of_byte(text, offset) {
  return lineAt(Buffer.from(text, "utf8").subarray(0, offset).toString("utf8"), Number.MAX_SAFE_INTEGER);
}

// ── Reading ────────────────────────────────────────────────────────────────

const JS_EXTENSIONS = [".mjs", ".js", ".cjs", ".ts", ".mts", ".cts", ".jsx", ".tsx"];

/** Sorted JS/TS file paths under `<dir>/src` (relative to `src`), covering all extensions Gleam bundles. */
export function js_files(dir) {
  const found = [];
  const walk = (current, prefix) => {
    let entries;
    try { entries = fs.readdirSync(current, { withFileTypes: true }); } catch (_error) { return; }
    for (const entry of entries) {
      if (entry.isDirectory()) walk(path.join(current, entry.name), prefix + entry.name + "/");
      else if (JS_EXTENSIONS.some((extension) => entry.name.endsWith(extension))) found.push(prefix + entry.name);
    }
  };
  walk(path.join(dir, "src"), "");
  return listOf(found.sort());
}

/** Read a UTF-8 text file, returning `[contents, true]` or `["", false]` on error. */
export function read_text(file) {
  try { return [fs.readFileSync(file, "utf8"), true]; } catch (_error) { return ["", false]; }
}

/** Return true if `file` exists and is a regular file. */
export function is_file(file) {
  try { return fs.statSync(file).isFile(); } catch (_error) { return false; }
}

const TARGET_NAMES = ["workers", "lambda"];

const JS_IDENTIFIER = /^[A-Za-z_$][A-Za-z0-9_$]*$/;

// Identifiers disallowed in shell `import { <adapter> }` / `export const <class>=` (ES reserved and strict-mode words).
const JS_RESERVED = new Set([
  "await", "break", "case", "catch", "class", "const", "continue", "debugger", "default", "delete", "do", "else", "enum",
  "export", "extends", "false", "finally", "for", "function", "if", "implements", "import", "in", "instanceof", "interface",
  "let", "new", "null", "package", "private", "protected", "public", "return", "static", "super", "switch", "this", "throw",
  "true", "try", "typeof", "var", "void", "while", "with", "yield", "arguments", "eval", "undefined", "NaN", "Infinity",
]);

const OBJECT_KEYS = ["class", "adapter", "methods"];

// Top-level shell names (`handlers`, `appSystem`, `durableObject`, `database`, `run`, etc.) are all lowercase;
// restricting class and adapter names to uppercase prevents collisions.
const OBJECT_NAME = /^[A-Z][A-Za-z0-9_$]*$/;

/** Return true if `value` is a valid non-reserved JS identifier for generated shell code. */
function jsName(value) {
  return typeof value === "string" && JS_IDENTIFIER.test(value) && !JS_RESERVED.has(value);
}

/**
 * Validate and extract `[yumemi.targets.workers]` `durable_objects` entries as `{ objects: [[class, adapter, methods]], problems }`.
 * Any validation error is appended to `problems`; if non-empty, `objects` is returned empty so invalid entries are not emitted.
 */
function gearObjects(items) {
  const problems = [];
  const objects = [];
  const where = (index) => `item ${index + 1} of [yumemi.targets.workers] durable_objects`;
  items.forEach((item, index) => {
    if (item === null || typeof item !== "object" || Array.isArray(item)) {
      problems.push(`${where(index)} is not an inline table (write { class = "…", adapter = "…", methods = ["…"] })`);
      return;
    }
    const before = problems.length;
    for (const key of Object.keys(item)) {
      if (!OBJECT_KEYS.includes(key)) problems.push(`${where(index)} has an unknown key ${key} (the keys are class, adapter and methods)`);
    }
    for (const key of OBJECT_KEYS) {
      if (!Object.hasOwn(item, key)) problems.push(`${where(index)} has no ${key} (class, adapter and methods are all needed)`);
    }
    for (const key of ["class", "adapter"]) {
      if (!Object.hasOwn(item, key)) continue;
      if (!jsName(item[key])) problems.push(`the ${key} ${JSON.stringify(item[key])} of ${where(index)} is not a JS identifier`);
      else if (!OBJECT_NAME.test(item[key])) problems.push(`the ${key} ${JSON.stringify(item[key])} of ${where(index)} does not start with an upper-case letter (class and adapter names start with an upper-case letter so they do not collide with the shell's own names)`);
    }
    if (Object.hasOwn(item, "methods")) {
      const methods = item.methods;
      if (!Array.isArray(methods) || !methods.every((name) => typeof name === "string")) {
        problems.push(`the methods of ${where(index)} are not a list of strings`);
      } else if (methods.length === 0) {
        problems.push(`the methods of ${where(index)} are empty (write at least one method to expose over RPC)`);
      } else {
        for (const name of methods.filter((name) => !JS_IDENTIFIER.test(name))) problems.push(`${JSON.stringify(name)} in the methods of ${where(index)} is not a JS identifier`);
        if (methods.includes("constructor")) problems.push(`the methods of ${where(index)} include constructor (constructor cannot be exposed over RPC)`);
        const seen = new Set();
        for (const name of methods) {
          if (seen.has(name)) problems.push(`the methods of ${where(index)} list ${JSON.stringify(name)} twice`);
          seen.add(name);
        }
      }
    }
    if (problems.length === before) objects.push([item.class, item.adapter, item.methods]);
  });
  const classes = new Set();
  for (const [name] of objects) {
    if (classes.has(name)) problems.push(`[yumemi.targets.workers] durable_objects lists the class ${JSON.stringify(name)} twice`);
    classes.add(name);
  }
  for (const [name] of objects) {
    if (objects.some(([, adapter]) => adapter === name)) problems.push(`[yumemi.targets.workers] durable_objects has ${JSON.stringify(name)} as both a class and an adapter (the shell imports adapters and exports classes, so they cannot share a name)`);
  }
  return { objects: problems.length === 0 ? objects : [], problems };
}

/**
 * Read per-target tables (`[yumemi.targets.<target>]`) from a gear's `gleam.toml` via `readTomlTables`
 * (supporting multi-line arrays and inline tables). Recognizes `module = "<path>"` in both target
 * tables and `durable_objects` (array of inline tables) in `[yumemi.targets.workers]` only.
 * Unknown `yumemi.*` tables, `[[yumemi...]]` arrays of tables, unknown keys, or `durable_objects`
 * outside `[yumemi.targets.workers]` return `{ unreadable }`.
 * Otherwise returns `{ modules, objects, problems }`.
 */
function targetModules(tomlFile) {
  const empty = { modules: [], objects: [], problems: [] };
  let tables;
  try {
    tables = readTomlTables(fs.readFileSync(tomlFile, "utf8"));
  } catch (error) {
    if (error instanceof TomlUnreadable) return { unreadable: error.message };
    return empty;
  }
  if (Object.hasOwn(tables.yumemi ?? {}, "durable_objects")) {
    return { unreadable: "durable_objects cannot be written in [yumemi] (only inside [yumemi.targets.workers])" };
  }
  const modules = [];
  let objects = { objects: [], problems: [] };
  for (const [name, table] of Object.entries(tables)) {
    if (name.startsWith("[[yumemi.") || name === "[[yumemi]]") {
      return { unreadable: `${name} is a heading that cannot be read (write durable_objects inside [yumemi.targets.workers] as an array of inline tables)` };
    }
    if (!name.startsWith("yumemi.")) continue;
    const target = name.match(/^yumemi\.targets\.([a-z]+)$/)?.[1];
    if (target === undefined || !TARGET_NAMES.includes(target)) return { unreadable: `[${name}] is a heading that cannot be read (the headings are [yumemi.targets.workers] and [yumemi.targets.lambda])` };
    for (const key of Object.keys(table)) {
      if (key === "module") continue;
      if (key === "durable_objects" && target === "lambda") {
        return { unreadable: "durable_objects cannot be written in [yumemi.targets.lambda] (only the Workers shell exports Durable Objects; write them inside [yumemi.targets.workers] only)" };
      }
      if (key === "durable_objects") continue;
      return { unreadable: `cannot read a line of [yumemi.targets.${target}] (write only module = "<path>" and, in the Workers table, durable_objects): ${key}` };
    }
    if (!Object.hasOwn(table, "module")) return { unreadable: `[yumemi.targets.${target}] has no module` };
    if (typeof table.module !== "string") return { unreadable: `cannot read a line of [yumemi.targets.${target}] (module is a string "<path>"): module` };
    modules.push([target, table.module]);
    if (Object.hasOwn(table, "durable_objects")) {
      if (!Array.isArray(table.durable_objects)) {
        return { unreadable: "durable_objects in [yumemi.targets.workers] is not an array (durable_objects = [{ class = \"…\", adapter = \"…\", methods = [\"…\"] }])" };
      }
      objects = gearObjects(table.durable_objects);
    }
  }
  return { modules, objects: objects.objects, problems: objects.problems };
}

/**
 * Return names explicitly exported by JS source (`export class X`, `export const X`, `export { a, b as X }`,
 * `export { X } from '...'`). Does not follow `export *`, and ignores comments/strings via `js_code_view`.
 * Best-effort lexical check only.
 */
export function exported_names(source) {
  const view = js_code_view(source);
  const found = [];
  for (const match of view.matchAll(/(?<![\w$.])export\s+(?:class|const)\s+([A-Za-z_$][\w$]*)/g)) found.push(match[1]);
  for (const match of view.matchAll(/(?<![\w$.])export\s*\{([^}]*)\}/g)) {
    for (const part of match[1].split(",")) {
      const names = part.trim().split(/\s+as\s+/);
      const name = names[names.length - 1].trim();
      if (name !== "") found.push(name);
    }
  }
  return listOf([...new Set(found)]);
}

/**
 * Convert a package entry into the tuple passed to Gleam:
 * `#(name, source, dir, gear, hasTargets, targets, targetModules, unreadable, tomlMissing, requirements, targetsUnreadable, durableObjects, objectProblems)`.
 * Errors inside `[yumemi.targets.*]` are reported in `targetsUnreadable` separately from top-level `unreadable`.
 */
function entryTuple(entry, dir) {
  const packageDir = entry.path ?? path.join(dir, "build/packages", entry.name);
  const gear = entry.yumemi?.gear === true;
  const unreadable = entry.unreadable ?? "";
  let modules = [];
  let objects = [];
  let problems = [];
  let targetsUnreadable = "";
  if (gear && unreadable === "") {
    const read = targetModules(path.join(packageDir, "gleam.toml"));
    if (read.unreadable !== undefined) targetsUnreadable = read.unreadable;
    else {
      modules = read.modules;
      objects = read.objects.map(([name, adapter, methods]) => [name, adapter, listOf(methods)]);
      problems = read.problems;
    }
  }
  const targets = entry.yumemi?.targets;
  return [
    entry.name,
    entry.source,
    packageDir,
    gear,
    Array.isArray(targets),
    listOf(Array.isArray(targets) ? targets : []),
    listOf(modules),
    unreadable,
    entry.missingToml === true,
    listOf(entry.requirements ?? []),
    targetsUnreadable,
    listOf(objects),
    listOf(problems),
  ];
}

/**
 * Return app dependencies (from `manifest.toml` if present, otherwise the transitive path closure
 * from `gleam.toml`, or empty if neither exists) as `#(hasLockfile, entries)`.
 */
export function gear_entries(dir) {
  const present = fs.existsSync(path.join(dir, "manifest.toml"));
  const entries = present
    ? locked_packages(dir)
    : fs.existsSync(path.join(dir, "gleam.toml"))
      ? unlocked_packages(dir)
      : [];
  return [present, listOf(entries.map((entry) => entryTuple(entry, dir)))];
}

/**
 * Load the gear at `dir` as an `entryTuple` for `yumemi gear check`.
 * Writes a temporary one-dependency `gleam.toml` so `unlocked_packages` reuses the standard `[yumemi]` parser.
 * Returns `Error(reason)` if creating the temp directory fails.
 */
export function gear_self(dir) {
  const root = path.resolve(dir);
  const [name, , , , , unreadable] = package_info(root);
  if (unreadable !== "") {
    return Result$Ok(entryTuple({ name, source: "local", path: root, unreadable, missingToml: !fs.existsSync(path.join(root, "gleam.toml")) }, root));
  }
  let temp;
  try {
    temp = fs.mkdtempSync(path.join(os.tmpdir(), "yumemi-gear-check-"));
  } catch (error) {
    return Result$Error(`${os.tmpdir()}: ${error?.code ?? error?.message ?? String(error)}`);
  }
  try {
    fs.writeFileSync(
      path.join(temp, "gleam.toml"),
      `name = "yumemi_gear_check"\nversion = "0.0.0"\n\n[dependencies]\n${JSON.stringify(name)} = { path = ${JSON.stringify(root)} }\n`,
    );
    return Result$Ok(entryTuple(unlocked_packages(temp)[0], root));
  } finally {
    fs.rmSync(temp, { recursive: true, force: true });
  }
}
