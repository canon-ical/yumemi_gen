//// `yumemi gear` CLI commands, standalone `gear check` entrypoint, and gear scan/diagnostic fixes.
//// CLI tests count ok/NG lines from `yumemi_016_g2_check.mjs` (`file://` git, real gear check, app `gleam build`).
//// Standalone check and scanner tests create gears and apps (hand-written `manifest.toml`) under `build/g2/<case>/`
//// and run `gear.gear_check`, `gear.check`, and `gear.scan` offline.

import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleeunit/should
import simplifile
import yumemi_gen/internal/gear
import yumemi_gen/internal/stop.{type Note}
import yumemi_gen/kit

@external(javascript, "./yumemi_016_g2_test_ffi.mjs", "g2_check")
fn g2_check() -> String

fn lines_with(prefix: String) -> List(String) {
  g2_check()
  |> string.split("\n")
  |> list.filter(fn(line) {
    string.starts_with(string.drop_start(line, 3), prefix)
  })
}

fn all_ok(prefix: String, count: Int) {
  let lines = lines_with(prefix)
  list.filter(lines, fn(line) { !string.starts_with(line, "ok ") })
  |> should.equal([])
  list.length(lines) |> should.equal(count)
}

// -- CLI commands (passing and failing cases) ----------------------------------

pub fn gear_command_home_and_usage_test() {
  all_ok("init: ", 1)
  all_ok("usage: ", 2)
}

pub fn gear_new_test() {
  all_ok("new: ", 7)
}

pub fn gear_check_and_list_test() {
  all_ok("check: ", 8)
  all_ok("list: ", 3)
}

pub fn gear_and_kit_stay_apart_test() {
  all_ok("kit/gear: ", 3)
}

pub fn gear_add_path_test() {
  all_ok("add: ", 11)
}

pub fn gear_publish_test() {
  all_ok("publish: ", 5)
}

pub fn gear_add_git_and_update_test() {
  all_ok("add --git: ", 4)
  all_ok("update: ", 6)
}

pub fn gear_remove_test() {
  all_ok("remove: ", 5)
}

pub fn gear_add_url_test() {
  all_ok("add <url>: ", 9)
}

// -- Scaffolding and markers ---------------------------------------------------

pub fn gear_scaffold_and_mark_test() {
  let toml = kit.gear_toml("gear_a", ">= 0.16.0 and < 0.17.0")
  toml
  |> should.equal(
    "name = \"gear_a\"\nversion = \"0.1.0\"\ntarget = \"javascript\"\n\n[dependencies]\ngleam_stdlib = \">= 0.44.0 and < 2.0.0\"\nyumemi = \">= 0.16.0 and < 0.17.0\"\n\n[yumemi]\ngear = true\n",
  )
  kit.is_marked(kit.Gear, toml) |> should.be_true
  kit.is_marked(kit.Kit, toml) |> should.be_false
  kit.is_kit(toml) |> should.be_false
  kit.is_marked(kit.Gear, kit.kit_toml("kit_a", ">= 0.16.0 and < 0.17.0"))
  |> should.be_false
}

pub fn usage_names_both_kinds_test() {
  let text = kit.usage()
  string.contains(
    text,
    "  kit new <name>              scaffold a kit in your place\n",
  )
  |> should.be_true
  string.contains(
    text,
    "  gear add <name> [--git]     in an app: add the gear (absolute path, or your origin pinned to a commit sha)\n",
  )
  |> should.be_true
}

// -- Workspace -----------------------------------------------------------------

const base = "build/g2"

fn put(path: String, text: String) -> Nil {
  let parts = string.split(path, "/")
  let dir = list.take(parts, list.length(parts) - 1) |> string.join("/")
  let assert Ok(_) = simplifile.create_directory_all(dir)
  let assert Ok(_) = simplifile.write(path, text)
  Nil
}

fn gear_toml(name: String, dependencies: String, yumemi: String) -> String {
  "name = \""
  <> name
  <> "\"\nversion = \"0.1.0\"\ntarget = \"javascript\"\n\n[dependencies]\ngleam_stdlib = \">= 0.44.0 and < 2.0.0\"\n"
  <> dependencies
  <> "\n[yumemi]\ngear = true\n"
  <> yumemi
}

fn plain_toml(name: String, dependencies: String) -> String {
  "name = \""
  <> name
  <> "\"\nversion = \"0.1.0\"\ntarget = \"javascript\"\n\n[dependencies]\ngleam_stdlib = \">= 0.44.0 and < 2.0.0\"\n"
  <> dependencies
}

fn local_row(name: String, requirements: List(String)) -> String {
  "  { name = \""
  <> name
  <> "\", version = \"0.1.0\", build_tools = [\"gleam\"], requirements = ["
  <> string.join(list.map(requirements, fn(r) { "\"" <> r <> "\"" }), ", ")
  <> "], source = \"local\", path = \"../pkgs/"
  <> name
  <> "\" },"
}

fn hex_row(name: String) -> String {
  "  { name = \""
  <> name
  <> "\", version = \"1.0.0\", build_tools = [\"gleam\"], requirements = [], otp_app = \""
  <> name
  <> "\", source = \"hex\", outer_checksum = \"AA\" },"
}

/// Clears `build/g2/<case>/` and writes `files` relative to the case directory.
fn fresh(case_: String, files: List(#(String, String))) -> String {
  let dir = base <> "/" <> case_
  let _ = simplifile.delete(dir)
  list.each(files, fn(file) { put(dir <> "/" <> file.0, file.1) })
  dir
}

/// Creates a single gear `g` at `build/g2/<case>/g` without a lockfile; returns gear dir.
fn lone_gear(case_: String, yumemi: String, files: List(#(String, String))) {
  fresh(case_, [
    #("g/gleam.toml", gear_toml("g", "", yumemi)),
    #("g/src/g.gleam", "pub fn hello() -> Int {\n  1\n}\n"),
    ..list.map(files, fn(file) { #("g/" <> file.0, file.1) })
  ])
  <> "/g"
}

/// Creates an app (`build/g2/<case>/app`, hand-written lockfile) with lockfile `rows` and packages under `pkgs/<name>/`.
fn app_with(case_: String, rows: List(String), files: List(#(String, String))) {
  fresh(case_, [
    #("app/gleam.toml", plain_toml("app_x", "")),
    #(
      "app/manifest.toml",
      "packages = [\n"
        <> hex_row("gleam_stdlib")
        <> "\n"
        <> string.join(rows, "\n")
        <> "\n]\n",
    ),
    #(
      "app/build/packages/gleam_stdlib/gleam.toml",
      "name = \"gleam_stdlib\"\nversion = \"1.0.0\"\n",
    ),
    ..files
  ])
  <> "/app"
}

fn texts(notes: List(Note)) -> List(String) {
  list.map(notes, fn(note) { note.text })
}

fn expect(notes: List(Note), parts: List(String)) -> Nil {
  case
    list.any(notes, fn(note) {
      list.all(parts, fn(part) { string.contains(note.text, part) })
    })
  {
    True -> Nil
    False -> {
      should.equal(texts(notes), parts)
      Nil
    }
  }
}

// -- Standalone `gear check` entrypoint ----------------------------------------

pub fn gear_check_passes_a_clean_gear_test() {
  let dir =
    lone_gear("entry_pass", "", [
      #(
        "src/g/clock.mjs",
        "import { a } from \"./lib.mjs\";\nexport const zone = (x, names) => x.vars(names.zone) + a;\n",
      ),
      #("src/g/lib.mjs", "export const a = 1;\n"),
    ])
  gear.gear_check(dir) |> texts |> should.equal([])
  stop.worst(gear.gear_check(dir)) |> should.equal(0)
}

pub fn gear_check_applies_articles_54_to_57_without_an_app_test() {
  let dir =
    lone_gear("entry_stop", "", [
      #("src/g/decl.gleam", "pub const service = 1\n"),
      #(
        "src/g/io.mjs",
        "import fs from \"node:fs\";\nexport const get = (x) => x.env.MEDIA.get(\"k\") + x.secret(\"API_KEY\");\n",
      ),
    ])
  let notes = gear.gear_check(dir)
  expect(notes, [
    "g/src/g/decl.gleam:1: the gear has pub const service",
    "(article 54)",
  ])
  expect(notes, [
    "g/src/g/io.mjs:2: env.MEDIA.get( is a Workers part", "(article 55)",
    "write targets = [\"workers\"]",
  ])
  expect(notes, [
    "g/src/g/io.mjs:1: import \"node:fs\": a Lambda part",
    "(article 56)",
  ])
  expect(notes, [
    "the name in secret(\"API_KEY\") is a string literal", "(article 57)",
  ])
  list.length(notes) |> should.equal(4)
  stop.worst(notes) |> should.equal(4)
}

pub fn gear_check_does_not_look_at_app_targets_test() {
  // Article 55 target coverage runs during app codegen; standalone `gear check` allows Workers-only gears.
  let dir =
    lone_gear("entry_workers", "targets = [\"workers\"]\n", [
      #(
        "src/g/kv.mjs",
        "export const get = (x, k) => x.env.KV.getWithMetadata(k);\n",
      ),
    ])
  gear.gear_check(dir) |> texts |> should.equal([])
}

pub fn gear_check_stops_a_dir_that_is_not_a_gear_test() {
  let dir = fresh("entry_plain", [#("p/gleam.toml", plain_toml("p", ""))])
  let notes = gear.gear_check(dir <> "/p")
  expect(notes, ["has no [yumemi] gear = true"])
  stop.worst(notes) |> should.equal(3)
  let notes = gear.gear_check(dir <> "/nowhere")
  expect(notes, ["no gleam.toml"])
  stop.worst(notes) |> should.equal(3)
}

pub fn gear_check_reads_the_gears_own_lock_test() {
  // Hex gears and unreadable local packages trigger article 53 (same as app codegen).
  let dir =
    fresh("entry_lock", [
      #("g/gleam.toml", gear_toml("g", "hexgear = \"1.0.0\"\n", "")),
      #("g/src/g.gleam", "pub fn hello() -> Int {\n  1\n}\n"),
      #(
        "g/manifest.toml",
        "packages = [\n"
          <> hex_row("gleam_stdlib")
          <> "\n"
          <> hex_row("hexgear")
          <> "\n"
          <> local_row("ghost", [])
          <> "\n]\n",
      ),
      #("g/build/packages/hexgear/gleam.toml", gear_toml("hexgear", "", "")),
    ])
  let notes = gear.gear_check(dir <> "/g")
  expect(notes, ["manifest.toml: gear hexgear comes from hex", "(article 53)"])
  expect(notes, ["manifest.toml: ghost: cannot read it", "(article 53)"])
}

// -- Non-gear packages imported by a gear in Gleam -----------------------------

pub fn p1_3_scans_local_packages_a_gear_imports_in_the_app_test() {
  let dir =
    app_with(
      "p13_app",
      [
        local_row("g", ["gleam_stdlib", "helper"]),
        local_row("helper", ["deep", "gleam_stdlib"]),
        local_row("deep", []),
        local_row("unused", []),
      ],
      [
        #(
          "pkgs/g/gleam.toml",
          gear_toml("g", "helper = { path = \"../helper\" }\n", ""),
        ),
        #(
          "pkgs/g/src/g.gleam",
          "import helper\n\npub fn go() -> Int {\n  helper.go()\n}\n",
        ),
        #("pkgs/helper/gleam.toml", plain_toml("helper", "")),
        #(
          "pkgs/helper/src/helper_ffi.mjs",
          "import { env } from \"cloudflare:workers\";\nexport const go = () => process.env.TOKEN;\n",
        ),
        #("pkgs/deep/gleam.toml", plain_toml("deep", "")),
        #(
          "pkgs/deep/src/deep.mjs",
          "export const r = (env) => env.R2.head(\"k\");\n",
        ),
        // Packages not imported by the gear are ignored.
        #("pkgs/unused/gleam.toml", plain_toml("unused", "")),
        #("pkgs/unused/src/unused.mjs", "import fs from \"node:fs\";\n"),
        // Hex packages are ignored.
        #(
          "app/build/packages/gleam_stdlib/src/x.mjs",
          "import { env } from \"cloudflare:workers\";\n",
        ),
      ],
    )
  let notes = gear.check(dir, ["workers", "lambda"])
  expect(notes, [
    "helper/src/helper_ffi.mjs:1: in a package gear g imports, import \"cloudflare:workers\" is a Workers part",
    "(article 56)",
  ])
  expect(notes, [
    "helper/src/helper_ffi.mjs:2: in a package gear g imports, process.env reads env",
    "(article 56)",
  ])
  expect(notes, [
    "deep/src/deep.mjs:1: in a package gear g imports, env.R2.head( is a Workers part",
    "(article 56)",
  ])
  list.length(notes) |> should.equal(3)
}

pub fn p1_3_allows_the_parts_of_a_one_target_gear_in_its_imports_test() {
  // Dependencies of Workers-only gears may use Workers APIs; gear dependencies are left to their own checks.
  let dir =
    app_with(
      "p13_workers",
      [
        local_row("g", ["helper", "g2"]),
        local_row("helper", []),
        local_row("g2", []),
      ],
      [
        #("pkgs/g/gleam.toml", gear_toml("g", "", "targets = [\"workers\"]\n")),
        #("pkgs/g/src/g.gleam", "pub fn go() -> Int {\n  1\n}\n"),
        #("pkgs/helper/gleam.toml", plain_toml("helper", "")),
        #(
          "pkgs/helper/src/helper.mjs",
          "export const go = (env) => env.KV.get(\"k\");\n",
        ),
        #(
          "pkgs/g2/gleam.toml",
          gear_toml("g2", "", "targets = [\"workers\"]\n"),
        ),
        #(
          "pkgs/g2/src/g2.mjs",
          "export const go = (env) => env.KV.put(\"k\", 1);\n",
        ),
      ],
    )
  gear.check(dir, ["workers"]) |> texts |> should.equal([])
}

pub fn p1_3_scans_imports_in_gear_check_too_test() {
  let dir =
    fresh("p13_lone", [
      #(
        "g/gleam.toml",
        gear_toml("g", "helper = { path = \"../helper\" }\n", ""),
      ),
      #("g/src/g.gleam", "pub fn hello() -> Int {\n  1\n}\n"),
      #("helper/gleam.toml", plain_toml("helper", "")),
      #(
        "helper/src/helper/io.gleam",
        "@external(javascript, \"node:fs\", \"readFileSync\")\npub fn read(path: String) -> String\n",
      ),
    ])
  expect(gear.gear_check(dir <> "/g"), [
    "helper/src/helper/io.gleam:1: in a package gear g imports, import \"node:fs\": a Lambda part",
    "(article 56)",
  ])
}

// -- Scanning edge cases -------------------------------------------------------

fn found(text: String) -> List(#(Int, String, String)) {
  gear.scan(text)
  |> list.map(fn(row) { #(row.line, row.kind, row.text) })
}

pub fn p1_1_names_alone_are_not_workers_parts_test() {
  found(
    "const caches = new Map();\nexport function f(caches) { return caches.get(\"a\"); }\nconst t = { HTMLRewriter: 1, WebSocketPair: 2 };\nconst o = x.caches.default;\nconst p = WebSocketPair;\n",
  )
  |> should.equal([])
}

pub fn p1_1_global_workers_parts_are_found_test() {
  found(
    "const a = caches.default;\nconst b = await caches.open(\"v1\");\nconst [c, s] = Object.values(new WebSocketPair());\nconst r = new HTMLRewriter();\nconst g = globalThis.caches.open(\"v2\");\nconst h = caches?.default;\n",
  )
  |> should.equal([
    #(1, "workers", "caches.default"),
    #(2, "workers", "caches.open("),
    #(3, "workers", "new WebSocketPair"),
    #(4, "workers", "new HTMLRewriter"),
    #(5, "workers", "caches.open("),
    #(6, "workers", "caches.default"),
  ])
}

pub fn p1_4_env_reads_are_found_test() {
  found(
    "const a = x.env.HEAVEN_KEY;\nconst b = x.env[\"HOST\"];\nconst c = process.env.TOKEN;\nconst d = this.env?.REGION;\nconst e = process.env;\nconst f = x.env.KV.get(\"k\");\nthis.env = env;\nconst g = f(x.env);\n",
  )
  |> should.equal([
    #(1, "env", "x.env.HEAVEN_KEY"),
    #(2, "env", "x.env[\"HOST\"]"),
    #(3, "env", "process.env"),
    #(4, "env", "this.env?.REGION"),
    #(5, "env", "process.env"),
    #(6, "workers", "env.KV.get("),
    // Passing `env` as a whole argument (`f(x.env)`) is not caught.
    #(7, "env_whole", "env"),
  ])
}

/// Workers-only gears are allowed to access `x.env.<name>`.
pub fn p1_4_env_reads_pass_in_a_workers_only_gear_test() {
  let dir =
    lone_gear("p14_workers", "targets = [\"workers\"]\n", [
      #(
        "src/g/kv.mjs",
        "export const get = (x) => x.env.KV.get(\"k\");\nexport const key = (x) => x.env.API_KEY;\n",
      ),
    ])
  gear.gear_check(dir) |> should.equal([])
}

pub fn p1_5_more_workers_methods_are_found_test() {
  found(
    "env.DB.prepare(\"select 1\");\nenv.DB.batch([]);\nenv.MEDIA.head(\"k\");\nenv.KV.getWithMetadata(\"k\");\nenv.DO.newUniqueId();\nx.env.AE.writeDataPoint({});\n",
  )
  |> should.equal([
    #(1, "workers", "env.DB.prepare("),
    #(2, "workers", "env.DB.batch("),
    #(3, "workers", "env.MEDIA.head("),
    #(4, "workers", "env.KV.getWithMetadata("),
    #(5, "workers", "env.DO.newUniqueId("),
    #(6, "workers", "env.AE.writeDataPoint("),
  ])
}

pub fn p2_1_import_line_is_the_specifiers_line_test() {
  found("export const a = 1\n\nimport fs from \"node:fs\"\n")
  |> should.equal([#(3, "import", "node:fs")])
}

pub fn p2_2_optional_call_on_a_binding_is_found_test() {
  found("const v = await env.KV.get?.(\"k\");\n")
  |> should.equal([#(1, "workers", "env.KV.get?.(")])
}

pub fn p2_6_a_template_name_is_shown_as_written_test() {
  let dir =
    lone_gear("p26", "", [
      #("src/g/k.mjs", "export const k = (x, p) => x.secret(`${p}_KEY`);\n"),
    ])
  expect(gear.gear_check(dir), [
    "g/src/g/k.mjs:1: the name in secret(`${p}_KEY`) is a string literal",
    "(article 57)",
  ])
}

// -- Article 55 formatting and messages ----------------------------------------

pub fn p2_3_both_forms_give_one_consistent_fix_test() {
  let dir =
    lone_gear(
      "p23",
      "targets = [\"workers\", \"lambda\"]\n\n[yumemi.targets.workers]\nmodule = \"w\"\n\n[yumemi.targets.lambda]\nmodule = \"l\"\n",
      [
        #("src/w.mjs", "export const get = (env) => env.KV.get(\"k\");\n"),
        #("src/l.mjs", "export const get = (k) => k;\n"),
        #(
          "src/other.mjs",
          "export const put = (env) => env.KV.put(\"k\", 1);\n",
        ),
      ],
    )
  let notes = gear.gear_check(dir)
  expect(notes, [
    "g/gleam.toml: both [yumemi] targets and [yumemi.targets.<target>] are written",
    "delete targets from [yumemi]",
  ])
  // Diagnostic guidance points to per-target modules rather than suggesting `targets`.
  expect(notes, [
    "g/src/other.mjs:1: env.KV.put( is a Workers part, and this file is not the Workers module",
    "(article 56)",
  ])
  list.any(notes, fn(note) {
    string.contains(note.text, "write targets = [\"workers\"]")
  })
  |> should.be_false
  list.length(notes) |> should.equal(2)
}

fn one_gear_app(case_: String, yumemi: String, files: List(#(String, String))) {
  app_with(case_, [local_row("g", [])], [
    #("pkgs/g/gleam.toml", gear_toml("g", "", yumemi)),
    #("pkgs/g/src/g.gleam", "pub fn hello() -> Int {\n  1\n}\n"),
    ..list.map(files, fn(file) { #("pkgs/g/" <> file.0, file.1) })
  ])
}

pub fn p2_4_fix_follows_the_gears_form_test() {
  // Per-target module gears suggest adding a module.
  let dir =
    one_gear_app("p24_module", "\n[yumemi.targets.workers]\nmodule = \"w\"\n", [
      #("src/w.mjs", "export const a = 1;\n"),
    ])
  let notes = gear.check(dir, ["workers", "lambda"])
  expect(notes, [
    "gear g runs only on Workers, and the app declares Workers and Lambda",
    "add a Lambda module to the gear with [yumemi.targets.lambda] module = \"…\"",
    "drop Lambda from targets in the app's server.gleam",
  ])
}

pub fn p2_4_app_without_targets_is_not_said_to_declare_test() {
  let dir = one_gear_app("p24_undeclared", "targets = [\"lambda\"]\n", [])
  let notes = gear.check_targets(dir, None)
  expect(notes, [
    "gear g runs only on Lambda, and the app writes no targets (read as Workers)",
    "add \"workers\" to the gear's [yumemi] targets",
    "write Lambda in targets in the app's server.gleam",
  ])
  list.any(notes, fn(note) { string.contains(note.text, "the app declares") })
  |> should.be_false
  gear.check_targets(dir, Some(["lambda"])) |> texts |> should.equal([])
}

pub fn p2_5_unreadable_target_table_is_article_55_at_the_gear_test() {
  let dir =
    lone_gear(
      "p25",
      "\n[yumemi.targets.lambda]\nmodule = \"l\"\nmemory = 128\n",
      [
        #("src/l.mjs", "export const a = 1;\n"),
      ],
    )
  let notes = gear.gear_check(dir)
  expect(notes, [
    "g/gleam.toml: cannot read a line of [yumemi.targets.lambda]",
    "(article 55)", "write only the line module = \"<path>\"",
  ])
  list.any(notes, fn(note) { string.contains(note.text, "(article 53)") })
  |> should.be_false
}
