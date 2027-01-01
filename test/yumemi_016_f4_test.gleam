//// Generator dependency cache safety: builds where gleam had to re-resolve a stale lockfile are not cached
//// (so repeat runs succeed), and `[dev-dependencies]` of transitive kits are excluded from the cache key.
//// Failed builds and failed re-resolutions are also never cached.
//// `yumemi_016_f4_check.mjs` runs real gleam with local dependencies only and reports one ok/NG per line.

import gleam/list
import gleam/string
import gleeunit/should

@external(javascript, "./yumemi_016_f4_test_ffi.mjs", "f4_check")
fn f4_check() -> String

fn lines_with(prefix: String) -> List(String) {
  f4_check()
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

pub fn a_resolved_build_is_not_kept_and_the_second_generation_passes_test() {
  all_ok(lines_with("seed: ") |> list.append(lines_with("stale: ")), 4)
}

pub fn a_build_on_a_current_lock_is_kept_and_reused_test() {
  all_ok(lines_with("fresh: "), 2)
}

pub fn a_failed_resolution_is_not_kept_and_the_next_generation_passes_test() {
  all_ok(lines_with("broken: "), 4)
}

pub fn a_failed_build_is_not_kept_test() {
  all_ok(lines_with("failing: "), 2)
}

pub fn dev_dependencies_of_the_kit_are_not_followed_test() {
  all_ok(lines_with("dev: "), 4)
}
