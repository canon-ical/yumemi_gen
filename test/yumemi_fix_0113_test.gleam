//// Tests that Services with post-commit continuations treat `202 Accepted` as success in generated live modules.

import glance
import gleam/list
import gleam/string
import gleeunit/should
import simplifile
import yumemi_gen/internal/emit/accepted
import yumemi_gen/internal/emit/front as front_emit
import yumemi_gen/internal/emit/hash
import yumemi_gen/internal/face
import yumemi_gen/internal/reader
import yumemi_gen/internal/reader/front as reader_front
import yumemi_gen/internal/source

fn unit(path: String, text: String) -> source.Unit {
  let assert Ok(module) = glance.module(text)
  source.Unit(path: path, text: text, module: module)
}

fn replace(
  units: List(source.Unit),
  extra: List(source.Unit),
) -> List(source.Unit) {
  let paths = list.map(extra, fn(item) { item.path })
  list.append(
    list.filter(units, fn(item) { !list.contains(paths, item.path) }),
    extra,
  )
}

fn publish_source() -> String {
  let assert Ok(text) =
    simplifile.read("gen/fixtures/article/src/service/article_publish.gleam")
  text
}

/// Modifies fixture `article_publish` to have a post-commit continuation (runtime `commit` writes outbox
/// and returns `False`, so HTTP completes with `202 Accepted`).
fn committing_source() -> String {
  publish_source()
  |> string.replace(
    "      step.done(it.article)\n",
    "      use article <- step.commit(it.article)\n      step.done(article)\n",
  )
}

/// Modifies `like_button` (which calls `article_publish`) to reload the page after submission.
fn reloading_component() -> String {
  let assert Ok(text) =
    simplifile.read(
      "gen/fixtures/article/public/src/components/like_button.gleam",
    )
  // Reload the page after a successful write submission (`After` tuple).
  string.replace(
    text,
    "live.After(ok: live.Stay, error: live.Stay)",
    "live.After(ok: live.ReloadPage(notice: None), error: live.Stay)",
  )
  |> string.replace(
    "import gen/service\n",
    "import gen/service\nimport gleam/option.{None}\n",
  )
}

fn live_text(publish: String) -> String {
  let assert Ok(back_units) = source.load("gen/fixtures/article")
  let back_units =
    replace(back_units, [unit("service/article_publish", publish)])
  let assert Ok(app) = reader.read(back_units)
  let assert Ok(face_units) = source.load("gen/fixtures/article/public")
  let face_units =
    replace(face_units, [
      unit("components/like_button", reloading_component()),
    ])
  let assert Ok(front_model) =
    reader_front.read("public", face_units, app.services)
  let package =
    face.Package(
      name: "public",
      path: "gen/fixtures/article/public",
      pages: face.UndeclaredPages,
      units: face_units,
    )
  let files =
    front_emit.emit(app, back_units, package, front_model, hash.of(back_units))
  let assert Ok(file) =
    list.find(files, fn(file) {
      file.path == "public/src/gen/live/article_publish.gleam"
    })
  // Generated output parses as valid Gleam syntax.
  let assert Ok(_) = glance.module(file.text)
  // 202 handling lives in the runtime table (`client.mjs`), so return both live module and table.
  let assert Ok(client) =
    list.find(files, fn(file) {
      file.path == "public/priv/static/_yumemi/client.mjs"
    })
  file.text <> "\n----\n" <> client.text
}

/// Determined from the declaration: Services containing `step.commit(` return 202; others do not.
pub fn accepts_follows_commit_test() {
  let assert Ok(units) = source.load("gen/fixtures/article")
  let assert Ok(app) = reader.read(units)
  let assert Ok(publish) =
    list.find(app.services, fn(service) { service.module == "article_publish" })
  accepted.accepts(app, units, publish) |> should.be_false

  let units =
    replace(units, [unit("service/article_publish", committing_source())])
  let assert Ok(app) = reader.read(units)
  let assert Ok(publish) =
    list.find(app.services, fn(service) { service.module == "article_publish" })
  accepted.accepts(app, units, publish) |> should.be_true
  // Other Services are unchanged.
  app.services
  |> list.filter(fn(service) { accepted.accepts(app, units, service) })
  |> list.map(fn(service) { service.module })
  |> should.equal(["article_publish"])
}

/// Services with post-commit continuations treat 202 with a single-field body (`{<root>: id}`) as success
/// and proceed to `after_send` reload. The runtime table sets `"accepted": true` and skips the `GoTo`
/// parameter completeness check for accepted responses.
pub fn live_reads_accepted_as_success_test() {
  let text = live_text(committing_source())
  string.contains(text, "pub type Reply") |> should.be_false
  string.contains(
    text,
    "\"article_publish\": { \"method\": \"POST\", \"path\": \"/api/articles/:slug/publish\", \"read\": false, \"upload\": false, \"accepted\": true,",
  )
  |> should.be_true
  string.contains(
    text,
    "\"ok\": { \"then\": \"reload\" }, \"error\": { \"then\": \"stay\" }",
  )
  |> should.be_true
}

/// Services that do not return 202 keep only `Out` and its decoder,
/// with `"accepted": false` in the runtime table.
pub fn live_without_commit_keeps_out_test() {
  let text = live_text(publish_source())
  string.contains(text, "Reply") |> should.be_false
  string.contains(text, "Accepted") |> should.be_false
  string.contains(text, "import gleam/dict") |> should.be_false
  string.contains(
    text,
    "\"article_publish\": { \"method\": \"POST\", \"path\": \"/api/articles/:slug/publish\", \"read\": false, \"upload\": false, \"accepted\": false,",
  )
  |> should.be_true
}
