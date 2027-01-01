//// Gear marker detection, articles 53..57, and gear JS scanning. Places an app (`gleam.toml`, hand-written
//// `manifest.toml`) and gear (`gears/<name>/`) under `build/g1/<case>/` and runs `gear.check` offline.
//// Covers both rejecting and passing cases for each rule, locks down known static-scan limitations (aliased calls),
//// and checks that apps without gears emit no gear notes (`fixtures_have_no_gear_notes_test`).

import gleam/list
import gleam/string
import gleeunit/should
import simplifile
import yumemi_gen
import yumemi_gen/internal/gear
import yumemi_gen/internal/stop.{type Note}

const base = "build/g1"

fn put(path: String, text: String) -> Nil {
  let parts = string.split(path, "/")
  let dir = list.take(parts, list.length(parts) - 1) |> string.join("/")
  let assert Ok(_) = simplifile.create_directory_all(dir)
  let assert Ok(_) = simplifile.write(path, text)
  Nil
}

fn local_row(name: String) -> String {
  "  { name = \""
  <> name
  <> "\", version = \"0.1.0\", build_tools = [\"gleam\"], requirements = [], source = \"local\", path = \"../gears/"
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

fn gear_toml(name: String, yumemi: String) -> String {
  "name = \""
  <> name
  <> "\"\nversion = \"0.1.0\"\ntarget = \"javascript\"\n\n[dependencies]\ngleam_stdlib = \">= 0.44.0 and < 2.0.0\"\n\n[yumemi]\ngear = true\n"
  <> yumemi
}

/// Creates an app at `build/g1/<case>/app` with lockfile `rows` and `files` relative to the case dir; returns app dir.
fn app_at(
  case_: String,
  rows: List(String),
  files: List(#(String, String)),
) -> String {
  let dir = base <> "/" <> case_
  let _ = simplifile.delete(dir)
  put(
    dir <> "/app/gleam.toml",
    "name = \"app_x\"\nversion = \"0.1.0\"\ntarget = \"javascript\"\n\n[dependencies]\ngleam_stdlib = \">= 0.44.0 and < 2.0.0\"\n",
  )
  put(
    dir <> "/app/manifest.toml",
    "packages = [\n"
      <> hex_row("gleam_stdlib")
      <> "\n"
      <> string.join(rows, "\n")
      <> "\n]\n",
  )
  put(
    dir <> "/app/build/packages/gleam_stdlib/gleam.toml",
    "name = \"gleam_stdlib\"\nversion = \"1.0.0\"\n",
  )
  list.each(files, fn(file) { put(dir <> "/" <> file.0, file.1) })
  dir <> "/app"
}

/// Creates an app with one gear `g`, appending `yumemi` lines to the gear's `[yumemi]` table and writing `files` inside the gear.
fn one_gear(
  case_: String,
  yumemi: String,
  files: List(#(String, String)),
) -> String {
  app_at(case_, [local_row("g")], [
    #("gears/g/gleam.toml", gear_toml("g", yumemi)),
    #("gears/g/src/g.gleam", "pub fn hello() -> Int {\n  1\n}\n"),
    ..list.map(files, fn(file) { #("gears/g/" <> file.0, file.1) })
  ])
}

fn texts(notes: List(Note)) -> List(String) {
  list.map(notes, fn(note) { note.text })
}

fn has(notes: List(Note), parts: List(String)) -> Bool {
  list.any(notes, fn(note) {
    list.all(parts, fn(part) { string.contains(note.text, part) })
  })
}

fn expect(notes: List(Note), parts: List(String)) -> Nil {
  case has(notes, parts) {
    True -> Nil
    False -> {
      should.equal(texts(notes), parts)
      Nil
    }
  }
}

fn clean(notes: List(Note)) -> Nil {
  should.equal(texts(notes), [])
}

// -- Gear marker ----------------------------------------------------------------

pub fn gear_mark_reads_gear_true_from_the_lock_test() {
  let dir =
    app_at("mark", [local_row("g"), local_row("plain")], [
      #("gears/g/gleam.toml", gear_toml("g", "")),
      #("gears/g/src/g.gleam", "pub fn hello() -> Int {\n  1\n}\n"),
      #(
        "gears/plain/gleam.toml",
        "name = \"plain\"\nversion = \"0.1.0\"\ntarget = \"javascript\"\n",
      ),
    ])
  gear.gears(dir)
  |> list.map(fn(found) { found.name })
  |> should.equal(["g"])
}

// -- Article 53 ----------------------------------------------------------------

pub fn article_53_stops_a_gear_from_hex_test() {
  let dir =
    app_at("a53_hex", [hex_row("hexgear")], [
      #("app/build/packages/hexgear/gleam.toml", gear_toml("hexgear", "")),
    ])
  expect(gear.check(dir, ["workers"]), [
    "manifest.toml: gear hexgear comes from hex", "(article 53)",
    "add it by path or by your own git",
  ])
}

pub fn article_53_stops_an_unreadable_lock_row_test() {
  let dir =
    app_at(
      "a53_unreadable",
      [
        "  { name = \"weird\", version = \"0.1.0\", build_tools = [\"gleam\"], requirements = [], source = \"ftp\" },",
      ],
      [],
    )
  expect(gear.check(dir, ["workers"]), [
    "manifest.toml: weird: cannot read it", "unknown source", "(article 53)",
  ])
}

pub fn article_53_stops_a_local_package_without_gleam_toml_test() {
  // Without `gleam.toml`, a local package cannot be distinguished from a gear (unlike Hex packages, not filtered by name).
  let dir = app_at("a53_missing", [local_row("ghost")], [])
  expect(gear.check(dir, ["workers"]), [
    "manifest.toml: ghost: cannot read it", "(article 53)",
    "gleam deps download",
  ])
}

/// Moved to article 55 (formatting/configuration error after identifying a package as a gear).
pub fn article_55_stops_an_unreadable_target_table_test() {
  let dir =
    one_gear(
      "a53_table",
      "\n[yumemi.targets.workers]\nmodule = \"a\"\nfoo = 1\n",
      [
        #("src/a.mjs", "export const a = 1;\n"),
      ],
    )
  expect(gear.check(dir, ["workers"]), [
    "g/gleam.toml: cannot read a line of [yumemi.targets.workers]",
    "(article 55)",
  ])
}

pub fn article_53_passes_a_gear_by_path_and_hex_without_toml_test() {
  // Hex packages without `gleam.toml` before `gleam deps download` are not rejected.
  let dir = one_gear("a53_pass", "", [])
  let assert Ok(_) =
    simplifile.delete(base <> "/a53_pass/app/build/packages/gleam_stdlib")
  clean(gear.check(dir, ["workers", "lambda"]))
}

// -- Article 54 ----------------------------------------------------------------

pub fn article_54_stops_service_collection_allow_in_a_gear_test() {
  let dir =
    one_gear("a54_stop", "", [
      #(
        "src/g/decl.gleam",
        "import gleam/list\n\npub const service = 1\n\npub const collection = 2\n\n// pub const allow = 0\npub const allow = 3\n",
      ),
    ])
  let notes = gear.check(dir, ["workers"])
  expect(notes, [
    "g/src/g/decl.gleam:3: the gear has pub const service", "(article 54)",
    "to the app's src/",
  ])
  expect(notes, ["g/src/g/decl.gleam:5: the gear has pub const collection"])
  expect(notes, ["g/src/g/decl.gleam:8: the gear has pub const allow"])
}

pub fn article_54_passes_private_consts_and_functions_test() {
  let dir =
    one_gear("a54_pass", "", [
      #(
        "src/g/decl.gleam",
        "const service = 1\n\npub const services = 2\n\npub fn allow() -> Int {\n  service\n}\n",
      ),
    ])
  clean(gear.check(dir, ["workers"]))
}

// -- Article 55 ----------------------------------------------------------------

pub fn article_55_stops_a_workers_gear_in_a_lambda_app_test() {
  let dir = one_gear("a55_cover", "targets = [\"workers\"]\n", [])
  expect(gear.check(dir, ["workers", "lambda"]), [
    "g/gleam.toml: gear g runs only on Workers, and the app declares Workers and Lambda",
    "(article 55)", "add \"lambda\" to the gear's [yumemi] targets",
    "drop Lambda from targets in the app's server.gleam",
  ])
}

pub fn article_55_passes_a_workers_gear_in_a_workers_app_test() {
  // Workers-only gears may use Workers APIs in any file.
  let dir =
    one_gear("a55_cover_pass", "targets = [\"workers\"]\n", [
      #(
        "src/g_ffi.mjs",
        "import { DurableObject } from \"cloudflare:workers\";\nexport const get = (x) => x.env.MEDIA.get(\"k\");\n",
      ),
    ])
  clean(gear.check(dir, ["workers"]))
}

pub fn article_55_stops_workers_parts_in_an_untargeted_gear_test() {
  let dir =
    one_gear("a55_untargeted", "", [
      #(
        "src/g_ffi.mjs",
        "// env.NOT.get( は注釈\nexport async function read(x, key) {\n  return await x.env.MEDIA.get(key);\n}\n",
      ),
    ])
  let notes = gear.check(dir, ["workers"])
  expect(notes, [
    "g/src/g_ffi.mjs:3: env.MEDIA.get( is a Workers part", "(article 55)",
    "write targets = [\"workers\"]",
  ])
  should.equal(list.length(notes), 1)
}

pub fn article_55_passes_per_target_modules_test() {
  let dir =
    one_gear(
      "a55_modules",
      "\n[yumemi.targets.workers]\nmodule = \"egress_do\"\n\n[yumemi.targets.lambda]\nmodule = \"egress_direct\"\n",
      [
        #(
          "src/egress_do.mjs",
          "import { DurableObject } from \"cloudflare:workers\";\nexport class Egress extends DurableObject {\n  f(env) { return env.EGRESS.idFromName(\"apac\"); }\n}\n",
        ),
        #(
          "src/egress_direct.mjs",
          "import { createHash } from \"node:crypto\";\nexport const h = (s) => createHash(\"sha256\").update(s).digest(\"hex\");\n",
        ),
      ],
    )
  clean(gear.check(dir, ["workers", "lambda"]))
}

pub fn article_55_stops_a_missing_target_module_and_bad_names_test() {
  let dir =
    one_gear(
      "a55_module_missing",
      "\n[yumemi.targets.workers]\nmodule = \"nope\"\n",
      [],
    )
  let notes = gear.check(dir, ["workers"])
  should.equal(
    list.any(notes, fn(note) {
      note.class == stop.Missing
      && string.contains(
        note.text,
        "[yumemi.targets.workers] module = \"nope\": no file",
      )
    }),
    True,
  )
  let dir = one_gear("a55_names", "targets = [\"workers\", \"azure\"]\n", [])
  expect(gear.check(dir, ["workers"]), [
    "[yumemi] targets has an unknown target: \"azure\"", "(article 55)",
  ])
  let dir = one_gear("a55_empty", "targets = []\n", [])
  expect(gear.check(dir, ["workers"]), [
    "[yumemi] targets is empty", "(article 55)",
  ])
}

// -- Article 56 ----------------------------------------------------------------

pub fn article_56_stops_imports_outside_the_contract_test() {
  let dir =
    one_gear("a56_stop", "", [
      #(
        "src/g/io.mjs",
        "import fs from \"node:fs\";\nimport x from \"left-pad\";\nimport y from \"../../other/x.mjs\";\nconst m = await import(name);\nimport * as h from \"../../yumemi/yumemi/server/http.mjs\";\n",
      ),
      #(
        "src/g/door.gleam",
        "@external(javascript, \"cloudflare:workers\", \"DurableObject\")\npub fn door() -> Int\n",
      ),
    ])
  let notes = gear.check(dir, ["workers"])
  expect(notes, [
    "g/src/g/io.mjs:1: import \"node:fs\": a Lambda part, and this file is not the Lambda module",
    "(article 56)",
  ])
  expect(notes, [
    "g/src/g/io.mjs:2: import \"left-pad\": a bare name",
    "(article 56)",
  ])
  expect(notes, [
    "g/src/g/io.mjs:3: import \"../../other/x.mjs\": points at the build of other",
    "(article 56)",
  ])
  expect(notes, [
    "g/src/g/io.mjs:4: import \"(not a string literal)\"",
    "(article 56)",
  ])
  expect(notes, [
    "g/src/g/io.mjs:5:", "points at the build of yumemi", "(article 56)",
  ])
  // Gleam `@external` declarations are scanned as imports (`cloudflare:*` in gears without `targets` triggers article 55).
  expect(notes, [
    "g/src/g/door.gleam:1: import \"cloudflare:workers\" is a Workers part",
    "(article 55)",
  ])
}

pub fn article_56_stops_workers_parts_outside_the_workers_module_test() {
  let dir =
    one_gear("a56_both", "targets = [\"workers\", \"lambda\"]\n", [
      #(
        "src/g/kv.mjs",
        "export const put = (env) => env.KV.put(\"a\", \"b\");\n",
      ),
    ])
  expect(gear.check(dir, ["workers", "lambda"]), [
    "g/src/g/kv.mjs:1: env.KV.put( is a Workers part, and this file is not the Workers module",
    "(article 56)",
  ])
}

pub fn article_56_passes_the_contract_imports_test() {
  let dir =
    one_gear("a56_pass", "", [
      #(
        "src/g/ok.mjs",
        "import { a } from \"./lib/a.mjs\";\nimport { Ok } from \"../gleam.mjs\";\nimport * as list from \"../../gleam_stdlib/gleam/list.mjs\";\nimport { target } from \"../../yumemi/yumemi/server/target.mjs\";\n// import \"node:fs\" は注釈\nconst s = \"import 'node:fs'\";\nexport const go = (x, name) => x.secret(name);\n",
      ),
      #("src/g/lib/a.mjs", "export const a = 1;\n"),
      #(
        "src/g/door.gleam",
        "@external(javascript, \"./ok.mjs\", \"go\")\npub fn go() -> Int\n",
      ),
    ])
  clean(gear.check(dir, ["workers", "lambda"]))
}

// -- Article 57 ----------------------------------------------------------------

pub fn article_57_stops_literal_names_test() {
  let dir =
    one_gear("a57_stop", "", [
      #(
        "src/g/keys.mjs",
        "export async function key(x) {\n  const a = await x.secret(\"HEAVEN_KEY\");\n  return a + x.vars?.('HOST') + x?.vars(`REGION`);\n}\n",
      ),
    ])
  let notes = gear.check(dir, ["workers"])
  expect(notes, [
    "g/src/g/keys.mjs:2: the name in secret(\"HEAVEN_KEY\") is a string literal",
    "(article 57)", "write x.secret(name)",
  ])
  expect(notes, [
    "g/src/g/keys.mjs:3: the name in vars(`REGION`)", "write x.vars(name)",
  ])
  expect(notes, ["g/src/g/keys.mjs:3: the name in vars('HOST')", "(article 57)"])
  should.equal(list.length(notes), 3)
}

pub fn article_57_passes_names_from_the_app_test() {
  let dir =
    one_gear("a57_pass", "", [
      #(
        "src/g/keys.mjs",
        "export const key = (x, names) => x.secret(names.key).then((k) => k + x.vars(names.host));\n",
      ),
    ])
  clean(gear.check(dir, ["workers"]))
}

// -- Static scan limitations ----------------------------------------------------

/// Because the scan is syntactic, aliased calls, destructuring, and bracket lookups can slip past
/// (the Lambda shell test catches those at runtime). This test pins the current boundary; update if detection expands.
pub fn scan_misses_aliases_by_design_test() {
  let text =
    "export async function f(env, x) {\n  const b = env.X;\n  await b.get(\"k\");\n  const { Y } = env;\n  await Y.put(\"k\", 1);\n  const s = x[\"secret\"];\n  return s(\"API_KEY\");\n}\n"
  // Direct `env.X` reads and `env` destructuring are detected;
  // aliased `b.get(`, `Y.put(`, and `x["secret"]` are not.
  gear.scan(text)
  |> should.equal([
    gear.Finding(line: 2, kind: "env", text: "env.X"),
    gear.Finding(line: 4, kind: "env_whole", text: "env"),
  ])
  gear.workers_parts(text)
  |> should.equal([])
}

pub fn scan_reads_code_not_comments_or_strings_test() {
  let text =
    "/* env.A.get( */\nconst s = \"env.B.put(\";\nconst r = /env.C.get(/g;\nconst t = `${env.D.get(\"k\")}`;\nimport \"cloudflare:workers\";\nconst c = caches.default;\nconst o = this.caches;\nrequest.cf.country;\n"
  gear.workers_parts(text)
  |> should.equal([
    #(4, "env.D.get("),
    #(5, "import \"cloudflare:workers\""),
    #(6, "caches.default"),
    #(8, "request.cf"),
  ])
}

// -- Apps without gears or declarations ----------------------------------------

pub fn fixtures_have_no_gear_notes_test() {
  let assert Ok(entries) = simplifile.read_directory("gen/fixtures")
  entries
  |> list.filter(fn(name) { name != "docs" && name != "front_overlay_negative" })
  |> list.each(fn(name) {
    let dir = "gen/fixtures/" <> name
    gear.check(dir, ["workers"]) |> texts |> should.equal([])
    case yumemi_gen.generate(dir) {
      Ok(#(_, notes)) ->
        notes
        |> list.filter(fn(note) {
          list.any(
            [
              "(article 53)",
              "(article 54)",
              "(article 55)",
              "(article 56)",
              "(article 57)",
            ],
            fn(part) { string.contains(note.text, part) },
          )
        })
        |> texts
        |> should.equal([])
      Error(_) -> Nil
    }
  })
}

/// Integration test: gear errors surface in generator notes when running `gen.gleam`.
pub fn generate_reports_gear_notes_test() {
  let dir = base <> "/generate"
  let _ = simplifile.delete(dir)
  let assert Ok(_) = simplifile.create_directory_all(dir)
  let assert Ok(_) =
    simplifile.copy_directory("gen/fixtures/article", dir <> "/app")
  put(
    dir <> "/app/manifest.toml",
    "packages = [\n" <> local_row("g") <> "\n]\n",
  )
  put(dir <> "/gears/g/gleam.toml", gear_toml("g", ""))
  put(
    dir <> "/gears/g/src/g_ffi.mjs",
    "export const k = (x) => x.secret(\"API_KEY\");\n",
  )
  let assert Ok(#(_, notes)) = yumemi_gen.generate(dir <> "/app")
  expect(notes, [
    "g/src/g_ffi.mjs:1: the name in secret(\"API_KEY\")",
    "(article 57)",
  ])
  should.equal(
    list.any(notes, fn(note) {
      note.class == stop.Conflict && string.contains(note.text, "(article 57)")
    }),
    True,
  )
}
