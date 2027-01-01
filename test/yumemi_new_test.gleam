//// End-to-end test for `yumemi new <name>`: creates an app via the CLI entry point in a temp directory (`build/new-test`),
//// generates, builds, and tests it (single cached run via `yumemi_new_test_ffi.mjs`), and unit-tests `yumemi_gen/new/template`.

import gleam/list
import gleam/string
import gleeunit/should
import yumemi_gen/new
import yumemi_gen/new/template

@external(javascript, "./yumemi_new_test_ffi.mjs", "new_check")
fn new_check() -> String

fn all_ok(prefix: String, count: Int) {
  let lines =
    new_check()
    |> string.split("\n")
    |> list.filter(fn(line) {
      string.starts_with(string.drop_start(line, 3), prefix)
    })
  list.filter(lines, fn(line) { !string.starts_with(line, "ok ") })
  |> should.equal([])
  list.length(lines) |> should.equal(count)
}

pub fn no_check_threw_test() {
  new_check()
  |> string.split("\n")
  |> list.filter(fn(line) { string.starts_with(line, "NG check:") })
  |> should.equal([])
}

pub fn new_writes_the_app_test() {
  all_ok("new: ", 12)
}

pub fn new_stops_test() {
  all_ok("stop: ", 8)
}

pub fn new_usage_test() {
  all_ok("usage: ", 2)
}

/// Generator exits 0 (ignoring sibling faces and Gleam projects), root and face builds and tests succeed,
/// regenerating after the face lockfile is created succeeds, and no Gleam warnings appear for the app's own files.
pub fn new_app_runs_test() {
  all_ok("run: ", 11)
}

// ── Template helpers ─────────────────────────────────────────────────────────────

pub fn files_are_the_14_test() {
  template.files("hello", ">= 0.19.0 and < 0.20.0")
  |> list.map(fn(file) { file.0 })
  |> should.equal([
    ".gitignore", "README.md", "gleam.toml", "src/entry.gleam",
    "src/types.gleam", "www/gleam.toml", "www/package.json",
    "www/wrangler.jsonc", "www/src/shell.gleam", "www/src/style.gleam",
    "www/src/layout.gleam", "www/src/pages/page.gleam",
    "www/src/blocks/hello.gleam", "www/test/hello_www_test.gleam",
  ])
}

pub fn files_put_the_name_in_test() {
  let files = template.files("my_app", ">= 0.19.0 and < 0.20.0")
  let assert Ok(toml) = list.key_find(files, "www/gleam.toml")
  string.starts_with(toml, "name = \"my_app_www\"\n") |> should.be_true
  string.contains(toml, "\nyumemi = \">= 0.19.0 and < 0.20.0\"\n")
  |> should.be_true
  let assert Ok(wrangler) = list.key_find(files, "www/wrangler.jsonc")
  // Worker names cannot contain `_`, so underscores become `-`.
  string.contains(wrangler, "\"name\": \"my-app\",") |> should.be_true
  string.contains(
    wrangler,
    "\"main\": \"build/dev/javascript/my_app_www/gen/shell.mjs\",",
  )
  |> should.be_true
  let assert Ok(shell) = list.key_find(files, "www/src/shell.gleam")
  string.contains(shell, "pub const title: String = \"my_app\"")
  |> should.be_true
}

pub fn readme_has_the_next_steps_test() {
  let assert Ok(readme) =
    list.key_find(template.files("hello", "x"), "README.md")
  string.contains(
    readme,
    "gleam run -m yumemi_gen -- . .\ncd www && gleam test\nnpm install && npx wrangler dev\n",
  )
  |> should.be_true
}

/// Package naming rules. Reserved names (`yumemi`, `gleam`, `gleam_*`) are rejected by `yumemi new` itself.
pub fn names_test() {
  ["hello", "my_app", "a1", "yumemi", "gleam_x"]
  |> list.all(template.package_name)
  |> should.be_true
  ["", "Hello", "1a", "_a", "my-app"]
  |> list.any(template.package_name)
  |> should.be_false
}

pub fn created_text_test() {
  new.created("hello", ">= 0.19.0 and < 0.20.0")
  |> should.equal(
    "Created hello (yumemi >= 0.19.0 and < 0.20.0)\nNext:\n  cd hello\n  gleam run -m yumemi_gen -- . .\n  cd www && gleam test\n  npm install && npx wrangler dev",
  )
}

pub fn minor_requirement_test() {
  new.minor_requirement("0.19.2") |> should.equal(Ok(">= 0.19.0 and < 0.20.0"))
  new.minor_requirement("x") |> should.equal(Error(Nil))
}
