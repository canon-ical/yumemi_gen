//// Verifies that codec and authorization do not rely on `constructor.name` for type names.
//// Copies the `notes` fixture (adding a System Service), generates and builds it, bundles the entry
//// with esbuild `--bundle --minify` (no `--keep-names`), and runs fake requests in `yumemi_016_r0_check.mjs`.

import gleam/list
import gleam/string
import gleeunit/should

@external(javascript, "./yumemi_016_r0_test_ffi.mjs", "r0_check")
fn r0_check() -> String

fn lines_with(prefix: String) -> List(String) {
  r0_check()
  |> string.split("\n")
  |> list.filter(fn(line) {
    string.starts_with(string.drop_start(line, 3), prefix)
    || string.starts_with(line, "NG exit")
  })
}

fn all_ok(lines: List(String), count: Int) {
  list.filter(lines, fn(line) { !string.starts_with(line, "ok ") })
  |> should.equal([])
  list.length(lines) |> should.equal(count)
}

pub fn notes_copy_generates_and_builds_test() {
  all_ok(lines_with("generate: ") |> list.append(lines_with("build: ")), 3)
}

pub fn minified_bundle_reads_and_routes_without_names_test() {
  all_ok(lines_with("bundle: "), 5)
}

pub fn type_names_come_from_the_table_test() {
  all_ok(
    lines_with("typeName: ") |> list.append(lines_with("validateWho: ")),
    8,
  )
}

/// Even with `"sideEffects": false`, `names.mjs`'s `modules` table is retained because `registry` uses it
/// (a bare side-effect import `import './names.mjs'` would be tree-shaken and fail with `unnamed_type`).
pub fn names_survive_a_side_effects_false_bundle_test() {
  all_ok(lines_with("bundle(sideEffects false): "), 3)
}
