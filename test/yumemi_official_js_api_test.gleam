//// Static regression guard ensuring both handwritten FFI modules (`src/**/*.mjs`)
//// and generated `.mjs` files emitted by `yumemi_gen.generate` use only Gleam's
//// official JavaScript externals API (Gleam 1.13+).
//// Checking logic lives in `yumemi_official_js_api_check.mjs`.

import gleam/list
import gleam/string
import gleeunit/should
import yumemi_gen

@external(javascript, "./yumemi_official_js_api_check.mjs", "detector_self_check")
fn detector_self_check() -> String

@external(javascript, "./yumemi_official_js_api_check.mjs", "official_js_api_src_violations")
fn official_js_api_src_violations() -> String

@external(javascript, "./yumemi_official_js_api_check.mjs", "scan_generated_js")
fn scan_generated_js(label: String, source: String) -> String

@external(javascript, "./yumemi_official_js_api_check.mjs", "prepare_sum_payload_fixture")
fn prepare_sum_payload_fixture() -> String

@external(javascript, "./yumemi_official_js_api_check.mjs", "cleanup_temp_dir")
fn cleanup_temp_dir(dir: String) -> Nil

/// Self-check: verifies all 8 rules catch forbidden patterns while ignoring comments,
/// string literals, built-ins, explicitly allowlisted JS classes, and generated `c.toList(`.
pub fn official_js_api_detector_self_check_test() {
  detector_self_check() |> should.equal("")
}

/// Asserts all 11 handwritten `.mjs` files under `src/` use only the official Gleam JavaScript API.
pub fn src_ffi_uses_only_official_js_api_test() {
  official_js_api_src_violations() |> should.equal("")
}

/// Asserts every `.mjs` file emitted by `yumemi_gen.generate` across representative fixtures
/// (and a payload-bearing sum type fixture) uses only the official Gleam JavaScript API.
pub fn generated_js_uses_only_official_js_api_test() {
  let js_fixtures = [
    "article",
    "article_failure",
    "both_targets",
    "cms",
    "seals",
    "blobs",
    "typed_read",
    "typed_record",
    "typed_tuple",
  ]
  let extra_fixtures = ["verb_features"]
  let scan_fixture = fn(name, require_mjs) {
    let assert Ok(#(files, _notes)) =
      yumemi_gen.generate("gen/fixtures/" <> name)
    let mjs_files =
      list.filter(files, fn(file) { string.ends_with(file.path, ".mjs") })
    case require_mjs {
      True -> { mjs_files != [] } |> should.be_true
      False -> Nil
    }
    list.filter_map(mjs_files, fn(file) {
      case scan_generated_js(name <> "/" <> file.path, file.text) {
        "" -> Error(Nil)
        found -> Ok(found)
      }
    })
  }
  let fixture_violations =
    list.append(
      list.flat_map(js_fixtures, fn(name) { scan_fixture(name, True) }),
      list.flat_map(extra_fixtures, fn(name) { scan_fixture(name, False) }),
    )

  // Cover `emit/back.gleam` `sum_text` with a payload-bearing sum type (`src/gen/target.mjs`).
  let sum_dir = prepare_sum_payload_fixture()
  let assert Ok(#(sum_files, _notes)) = yumemi_gen.generate(sum_dir)
  cleanup_temp_dir(sum_dir)
  let sum_mjs =
    list.filter(sum_files, fn(file) { string.ends_with(file.path, ".mjs") })
  list.any(sum_mjs, fn(file) { file.path == "src/gen/target.mjs" })
  |> should.be_true
  let sum_violations =
    list.filter_map(sum_mjs, fn(file) {
      case scan_generated_js("sum_payload/" <> file.path, file.text) {
        "" -> Error(Nil)
        found -> Ok(found)
      }
    })

  list.append(fixture_violations, sum_violations)
  |> string.join("\n")
  |> should.equal("")
}
