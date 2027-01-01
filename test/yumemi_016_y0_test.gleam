//// Tests two generator fixes (do not copy `.git` of git dependencies into cache; absolutize path
//// dependencies in temp builds) and `locked_packages` lockfile/TOML parsing shared by kit and gear checks.
//// Runs `yumemi/gen` on copies of the `article` fixture via `yumemi_016_y0_check.mjs` and tallies ok / NG lines.

import gleam/list
import gleam/string
import gleeunit/should

@external(javascript, "./yumemi_016_y0_test_ffi.mjs", "y0_check")
fn y0_check() -> String

fn lines_with(prefix: String) -> List(String) {
  y0_check()
  |> string.split("\n")
  |> list.filter(fn(line) {
    string.starts_with(string.drop_start(line, 3), prefix)
  })
}

fn all_ok(lines: List(String), count: Int) {
  list.length(lines) |> should.equal(count)
  list.filter(lines, fn(line) { !string.starts_with(line, "ok ") })
  |> should.equal([])
}

pub fn git_dependency_face_generates_and_reads_as_git_test() {
  all_ok(lines_with("(a) "), 8)
}

pub fn path_dependency_faces_generate_test() {
  all_ok(lines_with("(b) ") |> list.append(lines_with("(c) ")), 6)
}

pub fn temporary_package_makes_local_paths_absolute_test() {
  all_ok(lines_with("temp build: "), 3)
}

pub fn locked_packages_reads_lock_and_yumemi_table_test() {
  all_ok(lines_with("locked_packages: "), 2)
}
