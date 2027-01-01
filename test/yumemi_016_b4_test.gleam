//// Rejects unresolvable relative imports inside gears via article 86.
//// Tests for `InObject` and article 60 (`durable_objects`) were removed along with those constructs (article 60 is unused).
//// Fixtures that do not declare gears produce unchanged generated output.

import gleam/list
import gleam/string
import gleeunit/should
import simplifile
import yumemi_gen
import yumemi_gen/internal/gear
import yumemi_gen/internal/stop.{type Note}

@external(javascript, "./yumemi_s1_test_ffi.mjs", "copy_app")
fn copy_app(from: String) -> String

@external(javascript, "./yumemi_s1_test_ffi.mjs", "remove_app")
fn remove_app(dir: String) -> Nil

@external(javascript, "./yumemi_s1_test_ffi.mjs", "edit")
fn edit(dir: String, path: String, from: String, to: String) -> Bool

const article = "gen/fixtures/article"

const anchor = "pub const attached"

// ── storage ──────────────────────────────────────────────────────────────────

/// Copies `fixture`, appends `decl` to `src/server.gleam`, and runs codegen.
fn generated_with(
  fixture: String,
  decl: String,
) -> Result(#(List(String), List(String)), String) {
  let dir = copy_app(fixture)
  edit(dir, "src/server.gleam", anchor, decl <> "\n\n" <> anchor)
  |> should.be_true
  let made = yumemi_gen.generate(dir)
  remove_app(dir)
  case made {
    Ok(#(files, notes)) ->
      Ok(#(list.map(files, fn(file) { file.path }), list.map(notes, stop.line)))
    Error(note) -> Error(stop.line(note))
  }
}

/// `storage` continues to parse as before; verb SQL for `InSchema` entities is emitted.
pub fn storage_without_in_object_still_generates_test() {
  let assert Ok(#(files, notes)) =
    generated_with(
      article,
      "pub const storage: List(server.Storage) = [server.InSchema(entity: \"tag\", schema: \"public\")]",
    )
  list.filter(notes, fn(line) { string.starts_with(line, "[exit 4") })
  |> should.equal([])
  list.contains(files, "db/queries/verb/create_tag.sql") |> should.be_true
}

// -- Article 86: unresolvable relative imports ---------------------------------

const base = "build/b4"

fn put(path: String, text: String) -> Nil {
  let parts = string.split(path, "/")
  let dir = list.take(parts, list.length(parts) - 1) |> string.join("/")
  let assert Ok(_) = simplifile.create_directory_all(dir)
  let assert Ok(_) = simplifile.write(path, text)
  Nil
}

/// Creates a single gear `g` at `build/b4/<case>/g` without a lock file and returns its directory.
fn lone_gear(case_: String, yumemi: String, files: List(#(String, String))) {
  let dir = base <> "/" <> case_
  let _ = simplifile.delete(dir)
  put(
    dir <> "/g/gleam.toml",
    "name = \"g\"\nversion = \"0.1.0\"\ntarget = \"javascript\"\n\n[dependencies]\ngleam_stdlib = \">= 0.44.0 and < 2.0.0\"\n\n[yumemi]\ngear = true\n"
      <> yumemi,
  )
  put(dir <> "/g/src/g.gleam", "pub fn hello() -> Int {\n  1\n}\n")
  list.each(files, fn(file) { put(dir <> "/g/" <> file.0, file.1) })
  dir <> "/g"
}

const two_modules =
  "\n[yumemi.targets.workers]\nmodule = \"w\"\n\n[yumemi.targets.lambda]\nmodule = \"l\"\n"

fn lines(notes: List(Note)) -> List(String) {
  list.map(notes, stop.line)
}

const unresolved_tail =
  "does not resolve to a file in the gear (a path with ? or #, a path without an extension, or a file that is not there) (article 86) — an import that does not resolve cannot be traced, so it cannot be told whether it leaves the per-target module; import a file in the gear by its path with the extension and without ? or # (a Gleam module is <path>.mjs)"

/// Paths with `?`/`#` queries, missing extensions, or nonexistent files all trigger article 86.
pub fn unresolvable_relative_imports_stop_test() {
  let dir =
    lone_gear("unresolved", two_modules, [
      #(
        "src/w.mjs",
        "import { DurableObject } from \"cloudflare:workers\";\nexport const get = (x) => x.env.KV.get(\"k\");\n",
      ),
      #(
        "src/l.mjs",
        "import * as a from \"./w.mjs?v=1\";\nimport * as b from \"./w.mjs#a\";\nimport * as c from \"./w\";\nimport * as d from \"./nothere.mjs\";\nexport const get = a.get;\n",
      ),
    ])
  gear.gear_check(dir)
  |> lines
  |> should.equal([
    "[exit 4 contradiction] g/src/l.mjs:1: import \"./w.mjs?v=1\" "
      <> unresolved_tail,
    "[exit 4 contradiction] g/src/l.mjs:2: import \"./w.mjs#a\" "
      <> unresolved_tail,
    "[exit 4 contradiction] g/src/l.mjs:3: import \"./w\" " <> unresolved_tail,
    "[exit 4 contradiction] g/src/l.mjs:4: import \"./nothere.mjs\" "
      <> unresolved_tail,
  ])
}

/// Target-independent imports, Gleam `@external` paths, and literal dynamic imports are checked the same way.
pub fn unresolvable_imports_in_shared_files_and_externals_stop_test() {
  let dir =
    lone_gear("unresolved_shared", two_modules, [
      #("src/w.mjs", "export const get = (x) => x.env.KV.get(\"k\");\n"),
      #("src/l.mjs", "export const get = () => null;\n"),
      #(
        "src/helper.mjs",
        "export const load = () => import(\"./w.mjs?fresh\");\n",
      ),
      #(
        "src/shared.gleam",
        "@external(javascript, \"./shared_ffi\", \"read\")\npub fn read() -> Int\n",
      ),
    ])
  let found = lines(gear.gear_check(dir))
  found
  |> should.equal([
    "[exit 4 contradiction] g/src/helper.mjs:1: import \"./w.mjs?fresh\" "
      <> unresolved_tail,
    "[exit 4 contradiction] g/src/shared.gleam:1: import \"./shared_ffi\" "
      <> unresolved_tail,
  ])
}

/// Resolvable paths (files inside the gear, Gleam `.mjs` modules, gear build `gleam.mjs`) and paths outside the gear
/// are not flagged by article 86 (external imports are covered by article 56).
pub fn resolvable_imports_pass_test() {
  let dir =
    lone_gear("resolved", two_modules, [
      #("src/w.mjs", "export const get = (x) => x.env.KV.get(\"k\");\n"),
      #(
        "src/l.mjs",
        "import { Ok } from \"./gleam.mjs\";\nimport { hello } from \"./g.mjs\";\nimport { pick } from \"./lib/pick.mjs\";\nimport * as list from \"../gleam_stdlib/gleam/list.mjs\";\nexport const get = () => pick(hello());\n",
      ),
      #(
        "src/lib/pick.mjs",
        "import { Error } from \"../gleam.mjs\";\nexport const pick = (x) => x;\n",
      ),
    ])
  gear.gear_check(dir) |> lines |> should.equal([])
}

/// Gears with only a single target-specific module are not traversed (every file only enters that target's shell).
pub fn one_target_module_gear_is_not_traced_test() {
  let dir =
    lone_gear("unresolved_one", "\n[yumemi.targets.workers]\nmodule = \"w\"\n", [
      #(
        "src/w.mjs",
        "import { get } from \"./read.mjs?v=1\";\nexport { get };\n",
      ),
      #("src/read.mjs", "export const get = (x) => x.env.KV.get(\"k\");\n"),
    ])
  gear.gear_check(dir)
  |> lines
  |> list.filter(fn(line) { string.contains(line, "(article 86)") })
  |> should.equal([])
}
