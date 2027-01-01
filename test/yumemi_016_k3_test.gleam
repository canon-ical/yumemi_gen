//// Tests for `yumemi.upload`, `attr.sandbox`, and Style `Hide`.
//// Browser and generator checks live in `yumemi_016_k3_check.mjs` (a single run shared across tests).
//// Also covers `css.SentOk` (generated `succeeded` on `gen/live/<service>`) and upload error `status`.

import glance
import gleam/list
import gleam/string
import gleeunit/should
import simplifile
import yumemi/front/attr
import yumemi/front/css
import yumemi/front/el
import yumemi/front/html
import yumemi/front/sketch_css
import yumemi_gen/internal/emit/front as front_emit
import yumemi_gen/internal/emit/hash
import yumemi_gen/internal/face
import yumemi_gen/internal/reader
import yumemi_gen/internal/reader/front
import yumemi_gen/internal/source
import yumemi_gen/internal/stop

@external(javascript, "./yumemi_016_k3_test_ffi.mjs", "k3_check")
fn k3_check() -> String

/// True if at least one line prefixed with `prefix` exists and all such lines are ok.
fn checked(prefix: String) -> Nil {
  let lines =
    k3_check()
    |> string.split("\n")
    |> list.filter(fn(line) {
      string.starts_with(line, "ok " <> prefix)
      || string.starts_with(line, "NG " <> prefix)
      || string.starts_with(line, "NG exit")
    })
  case lines != [] && list.all(lines, string.starts_with(_, "ok ")) {
    True -> Nil
    False -> {
      let _ =
        should.equal(string.join(lines, "\n"), "(all ok: " <> prefix <> ")")
      Nil
    }
  }
}

fn frame(allows: List(attr.Sandbox)) -> String {
  el.to_string(html.iframe_([attr.sandbox(allows)], []))
}

// ── attr.sandbox ─────────────────────────────────────────────────────────────

/// The 4 tokens for `heaven_frame` are joined by spaces in declaration order.
pub fn sandbox_heaven_frame_allows_test() {
  frame([
    attr.AllowScripts,
    attr.AllowSameOrigin,
    attr.AllowPopups,
    attr.AllowPopupsToEscapeSandbox,
  ])
  |> should.equal(
    "<iframe sandbox=\"allow-scripts allow-same-origin allow-popups allow-popups-to-escape-sandbox\"></iframe>",
  )
}

/// An empty list emits a bare `sandbox` attribute (forbids everything) rather than omitting it.
pub fn sandbox_empty_forbids_all_test() {
  frame([]) |> should.equal("<iframe sandbox></iframe>")
}

/// Duplicate tokens are deduplicated and values are escaped (typed tokens prevent raw strings).
pub fn sandbox_repeated_allow_once_test() {
  frame([attr.AllowForms, attr.AllowForms, attr.AllowModals])
  |> should.equal("<iframe sandbox=\"allow-forms allow-modals\"></iframe>")
}

/// SSR output matches the client output after `morph`; all 12 tokens are recognized by the browser.
pub fn sandbox_ssr_and_client_in_browser_test() {
  checked("sandbox:")
}

// ── Hide ─────────────────────────────────────────────────────────────────────

/// `Hide` emits `display: none`. `State(Succeeded, [Hide])` emits both `:state(ok)` and `data-yumemi-state`.
pub fn hide_in_succeeded_state_css_test() {
  let #(text, name) =
    sketch_css.collect(fn() {
      sketch_css.class_name(
        css.class([
          css.Flow(css.Stack(css.Px(8.0))),
          css.State(css.Succeeded, [css.Hide]),
        ]),
      )
    })
  string.contains(
    text,
    "." <> name <> ":is(:state(ok) *) {\n      display: none;",
  )
  |> should.be_true
  string.contains(
    text,
    "." <> name <> ":is([data-yumemi-state~=\"ok\"] *) {\n      display: none;",
  )
  |> should.be_true
  string.contains(text, "display: flex;") |> should.be_true
}

/// `State(Succeeded, [Hide])` inside `Responsive` also emits both selector forms.
pub fn hide_in_responsive_state_css_test() {
  let #(text, _) =
    sketch_css.collect(fn() {
      sketch_css.class_name(
        css.class([
          css.Responsive(css.SP, [css.State(css.Succeeded, [css.Hide])]),
        ]),
      )
    })
  string.contains(text, ":is(:state(ok) *)") |> should.be_true
  string.contains(text, ":is([data-yumemi-state~=\"ok\"] *)") |> should.be_true
  string.contains(text, "display: none;") |> should.be_true
}

/// In a real browser, the state rule overrides `Flow` (`flex`/`grid`) on the same class and reverts when state changes.
pub fn hide_beats_generated_display_in_browser_test() {
  checked("Hide:")
}

// ── yumemi.upload ────────────────────────────────────────────────────────────

/// Both face escapes and kit escapes (`<kit>.<name>`) receive `upload` and `block`; `upload(file)` returns the key.
pub fn upload_reaches_face_and_kit_escapes_test() {
  checked("upload:")
  checked("page:")
}

/// Bundled `client.mjs` for a face with escapes (`article` public) passes `upload`; a face without escapes
/// (`cms` public) has no `yumemi:` line.
pub fn upload_only_on_faces_with_escapes_test() {
  let assert Ok(article) =
    simplifile.read(
      "gen/fixtures/article/public/priv/static/_yumemi/client.mjs",
    )
  string.contains(article, "yumemi:{block,upload}") |> should.be_true
  let assert Ok(cms) =
    simplifile.read("gen/fixtures/cms/public/priv/static/_yumemi/client.mjs")
  string.contains(cms, "yumemi:{") |> should.be_false
  // The upload endpoint path lives in one place inside the runtime (not exposed on the escape handle).
  let assert Ok(runtime) =
    simplifile.read("build/dev/javascript/yumemi/yumemi/front/interactive.mjs")
  string.split(runtime, "\"/api/blobs\"") |> list.length |> should.equal(2)
}

// ── New vocabulary leaves existing diagnostics unchanged ─────────────────────

/// Adding the new vocabulary to a copied `article` Block leaves exit code, diagnostics, and bundled `client.mjs` unchanged.
pub fn new_words_keep_generator_verdicts_test() {
  checked("gen:")
}

// ── SentOk ───────────────────────────────────────────────────────────────────

/// `State(SentOk(service), [Hide])` matches only when both `ok` and `sent-<service>` are active (`:state()` and mirror).
pub fn sent_ok_names_the_service_css_test() {
  let #(text, name) =
    sketch_css.collect(fn() {
      sketch_css.class_name(
        css.class([
          css.Flow(css.Stack(css.Px(8.0))),
          css.State(css.SentOk("article_publish"), [css.Hide]),
        ]),
      )
    })
  string.contains(
    text,
    "."
      <> name
      <> ":is(:state(ok):state(sent-article_publish) *) {\n      display: none;",
  )
  |> should.be_true
  string.contains(
    text,
    "."
      <> name
      <> ":is([data-yumemi-state~=\"ok\"][data-yumemi-state~=\"sent-article_publish\"] *) {\n      display: none;",
  )
  |> should.be_true
  // No bare `ok`-only rule is emitted.
  string.contains(text, ":is(:state(ok) *)") |> should.be_false
}

/// Inside `Responsive`, both selector forms are emitted. Non-service names emit no rules.
pub fn sent_ok_in_responsive_and_bad_name_test() {
  let #(text, _) =
    sketch_css.collect(fn() {
      sketch_css.class_name(
        css.class([
          css.Responsive(css.SP, [
            css.State(css.SentOk("article_create"), [css.Hide]),
          ]),
        ]),
      )
    })
  string.contains(text, ":is(:state(ok):state(sent-article_create) *)")
  |> should.be_true
  string.contains(
    text,
    ":is([data-yumemi-state~=\"ok\"][data-yumemi-state~=\"sent-article_create\"] *)",
  )
  |> should.be_true
  let #(bad, _) =
    sketch_css.collect(fn() {
      sketch_css.class_name(
        css.class([css.State(css.SentOk("x) *, body :is(y"), [css.Hide])]),
      )
    })
  string.contains(bad, "body") |> should.be_false
  string.contains(bad, "display: none") |> should.be_false
}

/// Inside `Responsive`, invalid service names emit no rules (`component_state_in_media` guard).
pub fn sent_ok_bad_name_in_responsive_no_rule_test() {
  let #(bad, _) =
    sketch_css.collect(fn() {
      sketch_css.class_name(
        css.class([
          css.Responsive(css.SP, [
            css.State(css.SentOk("x) *, body :is(y"), [css.Hide]),
          ]),
        ]),
      )
    })
  string.contains(bad, "body") |> should.be_false
  string.contains(bad, "display: none") |> should.be_false
  string.contains(bad, "sent-") |> should.be_false
}

/// Generated live modules emit `succeeded` as `css.SentOk("<service>")` (committed fixture output).
pub fn live_module_carries_succeeded_test() {
  let assert Ok(text) =
    simplifile.read(
      "gen/fixtures/article/public/src/gen/live/article_publish.gleam",
    )
  string.contains(
    text,
    "pub const succeeded: css.Interaction = css.SentOk(\"article_publish\")\n",
  )
  |> should.be_true
}

/// In a two-submission Component, hiding applies only while the named Service succeeds (verified in real Chromium
/// with real runtime requests), and the generated face type-checks with `publish.succeeded`.
pub fn sent_ok_two_sends_in_browser_test() {
  checked("SentOk:")
  checked("gen: the worded copy")
  checked("gen: the live module")
  checked("gen: the worded face")
}

// ── Restriction: `SentOk` cannot be constructed directly by faces or kits ────

const fixture = "gen/fixtures/article"

const public = "gen/fixtures/article/public"

fn unit(path: String, text: String) -> source.Unit {
  let assert Ok(module) = glance.module(text)
  source.Unit(path: path, text: text, module: module)
}

/// Face diagnostics after adding `extra` to the `article` fixture's public face (replacing matching paths).
fn notes_with(extra: List(source.Unit)) -> List(stop.Note) {
  let assert Ok(back_units) = source.load(fixture)
  let assert Ok(app) = reader.read(back_units)
  let assert Ok(units) = source.load(public)
  let paths = list.map(extra, fn(item) { item.path })
  let units =
    units
    |> list.filter(fn(item) { !list.contains(paths, item.path) })
    |> list.append(extra)
  let assert Ok(model) = front.read("public", units, app.services)
  let package =
    face.Package(
      name: "public",
      path: public,
      pages: face.UndeclaredPages,
      units: units,
    )
  list.flatten([
    front.notes(model, app.services),
    front_emit.interactive_notes(
      app,
      back_units,
      package,
      model,
      hash.of(back_units),
    ),
    front_emit.surface_notes(app, back_units, package, model),
  ])
}

fn with(notes: List(stop.Note), text: String) -> List(stop.Note) {
  list.filter(notes, fn(note) { string.contains(note.text, text) })
}

const two_sends =
  "import gen/live/article_publish as publish
import gen/live/article_create as create
import gen/route
import gen/service
import gleam/option.{None}
import yumemi/front/css
import yumemi/front/el
import yumemi/front/html
import yumemi/front/live

pub const calls: List(service.Service) = [service.ArticlePublish, service.ArticleCreate]

pub const after_send: List(#(service.Service, live.After(route.Route))) = [
  #(service.ArticlePublish, live.After(ok: live.Stay, error: live.Stay)),
  #(service.ArticleCreate, live.After(ok: live.ReloadPage(notice: None), error: live.Stay)),
]

"

/// Allowed: referencing `succeeded` from the generated live module (const class).
pub fn sent_ok_through_live_module_does_not_stop_test() {
  let notes =
    notes_with([
      unit(
        "components/probe_fold",
        two_sends
          <> "const folded = css.class([css.Flow(css.Stack(css.Px(4.0))), css.State(publish.succeeded, [css.Hide])])\n"
          <> "pub fn view(p: publish.Args, c: create.Args) -> el.Element {\n"
          <> "  html.div_([], [html.p(folded, [], [el.text(\"x\")]), publish.send(css.class([]), [el.text(\"a\")]), create.send(css.class([]), [el.text(\"b\")])])\n}\n",
      ),
    ])
  with(notes, "probe_fold") |> should.equal([])
  with(notes, "(article 3)") |> should.equal([])
}

/// Asserts a single restriction diagnostic naming `css.SentOk` and the probe path.
fn star_stops_once(imports_css: String, body: String) -> Nil {
  let notes =
    notes_with([
      unit(
        "components/probe_fold",
        string.replace(two_sends, "import yumemi/front/css\n", imports_css)
          <> body
          <> "pub fn view(p: publish.Args, c: create.Args) -> el.Element {\n"
          <> "  html.div_([], [html.p(folded, [], [el.text(\"x\")]), publish.send(css.class([]), [el.text(\"a\")]), create.send(css.class([]), [el.text(\"b\")])])\n}\n",
      ),
    ])
  let found = with(notes, "(article 3)")
  found |> list.length |> should.equal(1)
  with(found, "css.SentOk") |> list.length |> should.equal(1)
  with(found, "probe_fold") |> list.length |> should.equal(1)
  stop.worst(found) |> should.equal(4)
}

/// Rejected: face writes `css.SentOk("…")` directly in a const.
pub fn sent_ok_written_by_hand_stops_test() {
  star_stops_once(
    "import yumemi/front/css\n",
    "const folded = css.class([css.State(css.SentOk(\"article_publish\"), [css.Hide])])\n",
  )
}

/// Rejected: unqualified alias (`{SentOk as Ok2}`); aliases are resolved back to the original name.
pub fn sent_ok_aliased_stops_test() {
  star_stops_once(
    "import yumemi/front/css.{SentOk as Ok2}\n",
    "const folded = css.class([css.State(Ok2(\"article_create\"), [css.Hide])])\n",
  )
}

/// Rejected: record update (`css.SentOk(..i, service: "…")`) overwriting the generated `succeeded` name.
pub fn sent_ok_record_update_stops_test() {
  star_stops_once(
    "import yumemi/front/css\n",
    "fn rename(i: css.Interaction) -> css.Interaction {\n"
      <> "  case i { css.SentOk(..) -> css.SentOk(..i, service: \"article_create\")  _ -> i }\n}\n"
      <> "const folded = css.class([css.State(publish.succeeded, [css.Hide])])\n"
      <> "pub fn other() -> css.Class { css.class([css.State(rename(publish.succeeded), [css.Hide])]) }\n",
  )
}

/// Rejected: kit module writing `css.SentOk("…")` directly.
pub fn sent_ok_in_kit_stops_test() {
  let notes =
    front.kit_unit_notes(
      "kit_k3",
      unit(
        "fold",
        "import yumemi/front/css\n"
          <> "pub const folded: css.Style = css.State(css.SentOk(\"article_publish\"), [css.Hide])\n",
      ),
    )
  let found = with(notes, "(article 3)")
  found |> list.length |> should.equal(1)
  with(found, "css.SentOk") |> list.length |> should.equal(1)
  stop.worst(found) |> should.equal(4)
}

/// Rejected: kit module constructing `SentOk` via record update (qualified and unqualified).
pub fn sent_ok_record_update_in_kit_stops_test() {
  [
    "import yumemi/front/css\n"
      <> "pub fn rename(i: css.Interaction) -> css.Interaction {\n"
      <> "  case i { css.SentOk(..) -> css.SentOk(..i, service: \"article_create\")  _ -> i }\n}\n",
    "import yumemi/front/css.{type Interaction, SentOk}\n"
      <> "pub fn rename(i: Interaction) -> Interaction {\n"
      <> "  case i { SentOk(..) -> SentOk(..i, service: \"article_create\")  _ -> i }\n}\n",
  ]
  |> list.each(fn(text) {
    let found =
      with(front.kit_unit_notes("kit_k3", unit("fold", text)), "(article 3)")
    found |> list.length |> should.equal(1)
    with(found, "css.SentOk") |> list.length |> should.equal(1)
    stop.worst(found) |> should.equal(4)
  })
}
