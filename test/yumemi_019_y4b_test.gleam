//// Prevents duplicate declarations/exports during bundling (wrangler/esbuild) by renaming colliding identifiers.
//// - `codec.mjs`: an Entity named `tag` collided with `export const { ..., tag, ... } = base`; colliding modules
////   get a `module_` prefix (matched by `phaseModules` in `runtime.mjs`).
//// - `cron_runtime.mjs`: a hook import matching a job name (e.g. `Hooked(article_list, list_article)` -> `listArticle`)
////   is aliased with a `hook_` prefix.
//// - Shell: a job name matching a shell import (e.g. `Hooked(idempotency_purge, ..)` -> `purgeIdempotency`)
////   is aliased with a `job_` prefix.
//// - Entities named after JS reserved words (`package`, `class`, ...) also get a `module_` prefix in `codec.mjs`.
//// Non-colliding apps are unchanged.
//// 

import gleam/list
import gleam/string
import gleeunit/should
import simplifile
import yumemi_gen
import yumemi_gen/internal/emit/back
import yumemi_gen/internal/emit/codec
import yumemi_gen/internal/model
import yumemi_gen/internal/reader
import yumemi_gen/internal/source
import yumemi_gen/internal/stop

/// App with Entity `tag` (plus `article`, `category`, `staff`) and cron `Hooked(article_list, list_args)`.
const fixture = "gen/fixtures/lambda_target"

@external(javascript, "./yumemi_s1_test_ffi.mjs", "copy_app")
fn copy_app(from: String) -> String

@external(javascript, "./yumemi_s1_test_ffi.mjs", "remove_app")
fn remove_app(dir: String) -> Nil

@external(javascript, "./yumemi_s1_test_ffi.mjs", "edit")
fn edit(dir: String, path: String, from: String, to: String) -> Bool

@external(javascript, "./yumemi_019_y4_test_ffi.mjs", "bundle")
fn bundle(dir: String, entries: String) -> String

const bundled = [
  "src/gen/codec.mjs", "src/gen/runtime.mjs", "src/gen/cron_runtime.mjs",
  "src/gen/shell.mjs", "src/gen/shell.lambda.mjs",
]

fn text_of(files: List(#(String, String)), path: String) -> String {
  let assert Ok(#(_, text)) = list.find(files, fn(file) { file.0 == path })
  text
}

fn write(dir: String, path: String, text: String) -> Nil {
  let full = dir <> "/" <> path
  let parent =
    string.split(full, "/")
    |> list.reverse
    |> list.drop(1)
    |> list.reverse
    |> string.join("/")
  let assert Ok(_) = simplifile.create_directory_all(parent)
  let assert Ok(_) = simplifile.write(full, text)
  Nil
}

/// Copies `lambda_target`, applies `change`, generates, writes outputs, and bundles `bundled` with esbuild.
/// Returns `(generated_files, non_zero_notes, bundle_output)`.
fn generated_and_bundled(
  change: fn(String) -> Nil,
) -> #(List(#(String, String)), List(String), String) {
  let dir = copy_app(fixture)
  change(dir)
  let assert Ok(#(files, notes)) = yumemi_gen.generate(dir)
  let files = list.map(files, fn(file) { #(file.path, file.text) })
  list.each(files, fn(file) { write(dir, file.0, file.1) })
  let out = bundle(dir, string.join(bundled, "\n"))
  remove_app(dir)
  #(
    files,
    list.map(notes, stop.line)
      |> list.filter(fn(line) { !string.starts_with(line, "[exit 0 ") }),
    out,
  )
}

fn all_bundled(out: String) -> Nil {
  string.split(out, "\n")
  |> should.equal(list.map(bundled, fn(path) { "ok " <> path }))
}

/// Entity `tag`: `codec.mjs` imports/exports it as `module_tag`, and `runtime.mjs` references `c.module_tag`.
/// Bundles cleanly with esbuild and matches the committed fixture byte-for-byte.
pub fn tag_entity_codec_bundles_test() {
  let #(files, notes, out) = generated_and_bundled(fn(_) { Nil })
  notes |> should.equal([])
  // Check bundling before text assertions so a broken generator is caught by esbuild's duplicate export error.
  all_bundled(out)
  let codec = text_of(files, "src/gen/codec.mjs")
  string.contains(codec, "import * as module_tag from '../entity/tag.mjs';\n")
  |> should.be_true
  string.contains(
    codec,
    "export { article, category, staff, module_tag, widget, party, time, page, er, blob };\n",
  )
  |> should.be_true
  string.contains(codec, " return module_tag.Tag$Tag(\n") |> should.be_true
  string.contains(
    text_of(files, "src/gen/runtime.mjs"),
    "const phaseModules={article:c.article,category:c.category,staff:c.staff,tag:c.module_tag};\n",
  )
  |> should.be_true
  bundled
  |> list.each(fn(path) {
    let assert Ok(committed) = simplifile.read(fixture <> "/" <> path)
    #(path, text_of(files, path) == committed) |> should.equal(#(path, True))
  })
}

/// Hook matching job name (`Hooked(article_list, list_article)` -> both `listArticle`): hook is aliased as
/// `hook_listArticle`, while the job export name (used by shells and seed `job`) stays `listArticle`.
pub fn hook_named_like_its_job_bundles_test() {
  let #(files, notes, out) =
    generated_and_bundled(fn(dir) {
      edit(
        dir,
        "src/server.gleam",
        "hook: \"list_args\"",
        "hook: \"list_article\"",
      )
      |> should.be_true
      edit(
        dir,
        "src/server.gleam",
        "hook: \"list_args\"",
        "hook: \"list_article\"",
      )
      |> should.be_true
      edit(
        dir,
        "src/server.gleam",
        "Hook(name: \"list_args\"",
        "Hook(name: \"list_article\"",
      )
      |> should.be_true
      edit(
        dir,
        "src/hooks.mjs",
        "export function listArgs(",
        "export function listArticle(",
      )
      |> should.be_true
    })
  notes |> should.equal([])
  all_bundled(out)
  let cron = text_of(files, "src/gen/cron_runtime.mjs")
  string.contains(
    cron,
    "import { listArticle as hook_listArticle } from '../hooks.mjs';\n",
  )
  |> should.be_true
  string.contains(
    cron,
    " const {args,report}=hook_listArticle(at,record.module,c);\n",
  )
  |> should.be_true
  string.contains(cron, "export async function listArticle(") |> should.be_true
  string.contains(cron, "job:'listArticle'") |> should.be_true
  string.contains(
    text_of(files, "src/gen/shell.mjs"),
    "import { listArticle } from './cron_runtime.mjs';\n",
  )
  |> should.be_true
}

/// Job matching shell import (`Hooked(idempotency_purge, list_args)` -> `purgeIdempotency`): shell aliases the
/// job as `job_purgeIdempotency`, leaving the cron export name unchanged.
pub fn job_named_like_the_shell_bundles_test() {
  let #(files, notes, out) =
    generated_and_bundled(fn(dir) {
      let assert Ok(module) =
        simplifile.read(fixture <> "/src/service/article_list.gleam")
      write(dir, "src/service/idempotency_purge.gleam", module)
      edit(
        dir,
        "src/server.gleam",
        "    server.Hooked(service: \"article_list\", hook: \"list_args\"),\n",
        "    server.Hooked(service: \"article_list\", hook: \"list_args\"),\n    server.Hooked(service: \"idempotency_purge\", hook: \"list_args\"),\n",
      )
      |> should.be_true
    })
  notes |> should.equal([])
  all_bundled(out)
  string.contains(
    text_of(files, "src/gen/cron_runtime.mjs"),
    "export async function purgeIdempotency(",
  )
  |> should.be_true
  let import_line =
    "import { listArticle, purgeIdempotency as job_purgeIdempotency } from './cron_runtime.mjs';\n"
  let shell = text_of(files, "src/gen/shell.mjs")
  string.contains(shell, import_line) |> should.be_true
  string.contains(
    shell,
    "job_purgeIdempotency(db,t,at,undefined,controller.cron)",
  )
  |> should.be_true
  let lambda = text_of(files, "src/gen/shell.lambda.mjs")
  string.contains(lambda, import_line) |> should.be_true
  string.contains(lambda, "job_purgeIdempotency(db,t,at,undefined,cron)")
  |> should.be_true
}

/// A job matching `cron_runtime.mjs`'s own import (`byName`) stops with exit 4 (aliasing would break shell/seed names).
pub fn job_named_like_cron_runtime_stops_test() {
  back.job_name_notes([model.EachDue(service: "x_by", query: "name")])
  |> list.map(stop.line)
  |> should.equal([
    "[exit 4 contradiction] server.gleam: cron: a job gets the function name byName, which src/gen/cron_runtime.mjs already uses — rename its Service",
  ])
  back.job_name_notes([model.EachDue(service: "x_by", query: "names")])
  |> should.equal([])
}

/// Entity named after a JS reserved word (`staff` named `package`): `codec.mjs` imports it as `module_package`
/// (`import * as package` is a syntax error in strict mode). Non-colliding names (`article`) are unchanged.
pub fn entity_named_like_a_js_word_test() {
  let assert Ok(units) = source.load(fixture)
  let assert Ok(app) = reader.read(units)
  let renamed =
    model.App(
      ..app,
      entities: list.map(app.entities, fn(entity) {
        case entity.module == "staff" {
          True -> model.Entity(..entity, module: "package")
          False -> entity
        }
      }),
    )
  codec.module_alias(renamed, "package") |> should.equal("module_package")
  codec.module_alias(renamed, "tag") |> should.equal("module_tag")
  codec.module_alias(renamed, "article") |> should.equal("article")
  let text = codec.text(renamed, units, "x")
  string.contains(
    text,
    "import * as module_package from '../entity/package.mjs';\n",
  )
  |> should.be_true
  string.contains(text, "import * as package ") |> should.be_false
}
