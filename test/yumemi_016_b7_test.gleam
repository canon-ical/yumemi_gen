//// Pre-dispatch hooks (`before`) and target-specific shell exports.
//// Tests generated output and articles 74/75 here; hook ordering, short-circuiting, request rewriting,
//// and export lists across both shells run in `yumemi_016_b7_check.mjs` (child node).

import gleam/list
import gleam/string
import gleeunit/should
import simplifile
import yumemi_gen
import yumemi_gen/internal/stop

const fixture = "gen/fixtures/lambda_target"

@external(javascript, "./yumemi_s1_test_ffi.mjs", "copy_app")
fn copy_app(from: String) -> String

@external(javascript, "./yumemi_s1_test_ffi.mjs", "remove_app")
fn remove_app(dir: String) -> Nil

@external(javascript, "./yumemi_s1_test_ffi.mjs", "edit")
fn edit(dir: String, path: String, from: String, to: String) -> Bool

@external(javascript, "./yumemi_016_b7_test_ffi.mjs", "b7_check")
fn b7_check() -> String

const hooks_anchor = "  Hook(name: \"list_args\", module: \"hooks\"),\n"

/// Copies `lambda_target`, writes `stars` files, adds `hooks` lines and `server.gleam` snippet, and runs codegen.
fn generated(
  stars: List(#(String, String)),
  hooks: String,
  extra: String,
) -> #(List(#(String, String)), List(String)) {
  let dir = copy_app(fixture)
  list.each(stars, fn(star) {
    let assert Ok(_) = simplifile.write(dir <> "/" <> star.0, star.1)
  })
  edit(dir, "src/server.gleam", hooks_anchor, hooks_anchor <> hooks)
  |> should.be_true
  let assert Ok(_) = simplifile.append(dir <> "/src/server.gleam", extra)
  let assert Ok(#(files, notes)) = yumemi_gen.generate(dir)
  remove_app(dir)
  #(
    list.map(files, fn(file) { #(file.path, file.text) }),
    list.map(notes, stop.line),
  )
}

fn text_of(files: List(#(String, String)), path: String) -> String {
  let assert Ok(#(_, text)) = list.find(files, fn(file) { file.0 == path })
  text
}

fn hook(name: String, module: String) -> String {
  "  Hook(name: \"" <> name <> "\", module: \"" <> module <> "\"),\n"
}

fn before(names: List(String)) -> String {
  "\npub const before: List(server.Before) = [\n"
  <> string.concat(
    list.map(names, fn(name) { "  server.Before(hook: \"" <> name <> "\"),\n" }),
  )
  <> "]\n"
}

const front =
  "export async function guardTurnstile(request, x) { return request; }\nexport const mediaFront = async (request) => request;\n"

/// Filters notes to articles 74 and 75 only.
fn clause(notes: List(String)) -> List(String) {
  list.filter(notes, fn(line) {
    string.contains(line, "(article 74)")
    || string.contains(line, "(article 75)")
  })
}

// -- Behavior across both shells (child node) ----------------------------------

pub fn b7_check_test() {
  let out = b7_check()
  string.split(out, "\n")
  |> list.filter(fn(line) { !string.starts_with(line, "ok ") })
  |> should.equal([])
  string.split(out, "\n") |> list.length |> should.equal(19)
}

// -- Generated shape ------------------------------------------------------------

/// When declared, both shells import hook functions in declaration order with aliases and pass `front([[name, fn], ..])` to `before`,
/// with no article errors or pending notes.
pub fn declared_app_wires_both_shells_test() {
  let #(files, notes) =
    generated(
      [#("src/front.mjs", front)],
      hook("guard_turnstile", "front") <> hook("media_front", "front"),
      before(["media_front", "guard_turnstile"]),
    )
  clause(notes) |> should.equal([])
  list.filter(notes, string.contains(_, "B7")) |> should.equal([])
  let imports =
    "import { front } from '../../yumemi/yumemi/server/before.mjs';\n"
    <> "import { mediaFront as before0 } from '../front.mjs';\n"
    <> "import { guardTurnstile as before1 } from '../front.mjs';\n"
  let option =
    "before:front([['media_front',before0],['guard_turnstile',before1]])"
  let workers = text_of(files, "src/gen/shell.mjs")
  let lambda = text_of(files, "src/gen/shell.lambda.mjs")
  string.contains(workers, imports) |> should.be_true
  string.contains(lambda, imports) |> should.be_true
  string.contains(workers, ",system," <> option <> "});\n") |> should.be_true
  string.contains(lambda, "consume,system," <> option <> ",health:")
  |> should.be_true
}

/// When omitted, shells contain no hook imports or wiring and do not require `front.mjs`.
pub fn undeclared_app_has_no_before_test() {
  let #(files, notes) = generated([], "", "")
  clause(notes) |> should.equal([])
  string.contains(text_of(files, "src/gen/shell.mjs"), "before")
  |> should.be_false
  string.contains(text_of(files, "src/gen/shell.lambda.mjs"), "before")
  |> should.be_false
}

// -- Article 74 ----------------------------------------------------------------

pub fn hook_not_in_hooks_stops_test() {
  let #(_, notes) =
    generated([#("src/front.mjs", front)], "", before(["guard_turnstile"]))
  clause(notes)
  |> should.equal([
    "[exit 4 contradiction] server.gleam: before \"guard_turnstile\" is not in hooks (article 74) — declare the ★ function in hooks with Hook(name:, module:)",
  ])
}

pub fn doubled_hook_stops_test() {
  let #(_, notes) =
    generated(
      [#("src/front.mjs", front)],
      hook("guard_turnstile", "front"),
      before(["guard_turnstile", "guard_turnstile"]),
    )
  clause(notes)
  |> should.equal([
    "[exit 4 contradiction] server.gleam: before lists \"guard_turnstile\" twice (article 74) — a step is called once",
  ])
}

// -- Article 75 ----------------------------------------------------------------

/// Missing hand-written module file exits 3.
pub fn missing_module_stops_test() {
  let #(_, notes) =
    generated([], hook("guard_turnstile", "front"), before(["guard_turnstile"]))
  let lines = clause(notes)
  lines
  |> should.equal([
    "[exit 3 missing declaration] server.gleam: before \"guard_turnstile\": the module file src/front.mjs does not exist (article 75)",
  ])
}

/// Missing exported camelCase hook function exits 4 and lists available exports.
pub fn unexported_name_stops_test() {
  let #(_, notes) =
    generated(
      [
        #(
          "src/front.mjs",
          "// export function guardTurnstile() {} は注釈の中\nexport function guard_turnstile(request) { return request; }\nexport const other = 1;\n",
        ),
      ],
      hook("guard_turnstile", "front"),
      before(["guard_turnstile"]),
    )
  clause(notes)
  |> should.equal([
    "[exit 4 contradiction] server.gleam: before \"guard_turnstile\": src/front.mjs does not export the function guardTurnstile (article 75) — it exports guard_turnstile, other",
  ])
}

/// `export { a as name }` and relative `export * from` re-exports are accepted; non-relative `export * from` is not rejected.
pub fn reexported_names_pass_test() {
  let #(_, notes) =
    generated(
      [
        #(
          "src/front.mjs",
          "const g = async (r) => r;\nexport { g as guardTurnstile };\nexport * from './front_more.mjs';\n",
        ),
        #(
          "src/front_more.mjs",
          "export async function mediaFront(r) { return r; }\n",
        ),
        #("src/opaque.mjs", "export * from 'some-package';\n"),
      ],
      hook("guard_turnstile", "front")
        <> hook("media_front", "front")
        <> hook("opaque_front", "opaque"),
      before(["guard_turnstile", "media_front", "opaque_front"]),
    )
  clause(notes) |> should.equal([])
}
