//// Interactive component declarations and validation rules (rules 4-6, 9-22, 26, 28-31, 41, and 43),
//// escape-hatch counting edge cases, lock verification, queue consumer base, and runtime Args encoding.

import glance
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleeunit/should
import simplifile
import yumemi/front/attr
import yumemi/front/el
import yumemi/front/html
import yumemi/front/live as front_live
import yumemi_gen
import yumemi_gen/internal/emit/back
import yumemi_gen/internal/emit/front as front_emit
import yumemi_gen/internal/emit/hash
import yumemi_gen/internal/face
import yumemi_gen/internal/raw_css
import yumemi_gen/internal/reader
import yumemi_gen/internal/reader/front
import yumemi_gen/internal/source
import yumemi_gen/internal/stop

const fixture = "gen/fixtures/article"

const public = "gen/fixtures/article/public"

fn unit(path: String, text: String) -> source.Unit {
  let assert Ok(module) = glance.module(text)
  source.Unit(path: path, text: text, module: module)
}

fn replace(
  units: List(source.Unit),
  extra: List(source.Unit),
) -> List(source.Unit) {
  let paths = list.map(extra, fn(item) { item.path })
  units
  |> list.filter(fn(item) { !list.contains(paths, item.path) })
  |> list.append(extra)
}

/// Add `extra` to the fixture's public surface and return all reader, interactive, and surface diagnostics.
fn notes_at(package_path: String, extra: List(source.Unit)) -> List(stop.Note) {
  let assert Ok(back_units) = source.load(fixture)
  let assert Ok(app) = reader.read(back_units)
  let assert Ok(units) = source.load(public)
  let units = replace(units, extra)
  let assert Ok(model) = front.read("public", units, app.services)
  let package =
    face.Package(
      name: "public",
      path: package_path,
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

fn notes_with(extra: List(source.Unit)) -> List(stop.Note) {
  notes_at(public, extra)
}

fn with(notes: List(stop.Note), text: String) -> List(stop.Note) {
  list.filter(notes, fn(note) { string.contains(note.text, text) })
}

/// Assert at least one diagnostic carries the rule marker and the exit code equals `code`.
fn stops(notes: List(stop.Note), clause: String, code: Int) -> Nil {
  let found = with(notes, clause)
  { found != [] } |> should.be_true
  stop.worst(found) |> should.equal(code)
}

/// Import only live aliases referenced in `body` (unused live imports trigger rule 19).
fn live_imports(body: String) -> String {
  [
    #("publish", "article_publish"),
    #("create", "article_create"),
    #("title", "article_title"),
    #("read", "article_read"),
    #("save", "article_blob_save"),
  ]
  |> list.filter(fn(pair) { string.contains(body, pair.0 <> ".") })
  |> list.map(fn(pair) {
    "import gen/live/" <> pair.1 <> " as " <> pair.0 <> "\n"
  })
  |> string.concat
}

const imports =
  "import gen/route
import gen/service
import gleam/option.{None, Some}
import yumemi/front/attr
import yumemi/front/css
import yumemi/front/el
import yumemi/front/html
import yumemi/front/live
"

fn component(name: String, body: String) -> source.Unit {
  unit("components/" <> name, live_imports(body) <> imports <> body)
}

const publish_calls =
  "pub const calls: List(service.Service) = [service.ArticlePublish]\n"

const publish_after =
  "pub const after_send: List(#(service.Service, live.After(route.Route))) = [#(service.ArticlePublish, live.After(ok: live.Stay, error: live.Stay))]\n"

const publish_view =
  "pub fn view(_p: publish.Args) -> el.Element { publish.send(css.class([]), [el.text(\"x\")]) }\n"

// ── Baseline: valid components pass ──────────────────────────────────────────

pub fn a_well_formed_component_does_not_stop_test() {
  let notes =
    notes_with([
      component("probe_one", publish_calls <> publish_after <> publish_view),
    ])
  with(notes, "probe_one") |> should.equal([])
  // All 7 fixture components also pass
  list.filter(notes, fn(note) {
    note.class != stop.Warning && string.contains(note.text, "components/")
  })
  |> should.equal([])
}

// ── Interactive components (rules 9-18) ──────────────────────────────────────

pub fn article_9_pub_fn_app_stops_test() {
  notes_with([
    component(
      "probe_one",
      publish_calls <> publish_after <> publish_view <> "pub fn app() { Nil }\n",
    ),
  ])
  |> stops("(article 9)", 4)
}

pub fn article_10_calls_literal_and_unique_test() {
  notes_with([
    component(
      "probe_one",
      "pub const calls: List(service.Service) = [service.ArticlePublish, service.ArticlePublish]\n"
        <> publish_after
        <> "pub fn view(_p: publish.Args, _q: publish.Args) -> el.Element { publish.send(css.class([]), []) }\n",
    ),
  ])
  |> stops("(article 10)", 4)
  notes_with([
    component(
      "probe_one",
      "pub const calls: List(service.Service) = []\n" <> publish_view,
    ),
  ])
  |> stops("(article 10)", 4)
}

pub fn article_11_view_takes_calls_args_in_order_test() {
  notes_with([
    component(
      "probe_one",
      publish_calls
        <> publish_after
        <> "pub fn view(_c: create.Args) -> el.Element { el.none() }\n",
    ),
  ])
  |> stops("(article 11)", 4)
  // Trailing `with` has type `With` and field name `with`
  notes_with([
    component(
      "probe_one",
      publish_calls
        <> publish_after
        <> "pub type With { With(label: String) }\n"
        <> "pub fn view(_p: publish.Args, other: With) -> el.Element { publish.send(css.class([]), [el.text(other.label)]) }\n",
    ),
  ])
  |> stops("(article 11)", 4)
}

pub fn article_12_after_send_rows_test() {
  // Missing write Service pair (3)
  notes_with([component("probe_one", publish_calls <> publish_view)])
  |> stops("(article 12)", 3)
  // Read Service pair (4)
  notes_with([
    component(
      "probe_one",
      "pub const calls: List(service.Service) = [service.ArticlePublish, service.ArticleTitle]\n"
        <> "pub const after_send: List(#(service.Service, live.After(route.Route))) = [#(service.ArticlePublish, live.After(ok: live.Stay, error: live.Stay)), #(service.ArticleTitle, live.After(ok: live.Stay, error: live.Stay))]\n"
        <> "pub fn view(_p: publish.Args, _t: title.Args) -> el.Element { el.fragment([publish.send(css.class([]), []), title.send(css.class([]), [])]) }\n",
    ),
  ])
  |> stops("(article 12)", 4)
}

pub fn article_13_bind_literal_and_one_per_element_test() {
  notes_with([
    component(
      "probe_one",
      publish_calls
        <> publish_after
        <> "pub fn view(p: publish.Args) -> el.Element { html.input_([publish.bind(publish.Slug, p.slug), publish.bind(publish.Slug, p.slug)]) |> fn(x) { el.fragment([x, publish.send(css.class([]), [])]) } }\n",
    ),
  ])
  |> stops("(article 13)", 4)
  notes_with([
    component(
      "probe_one",
      publish_calls
        <> publish_after
        <> "pub fn view(p: publish.Args) -> el.Element { let f = publish.Slug\n el.fragment([html.input_([publish.bind(f, p.slug)]), publish.send(css.class([]), [])]) }\n",
    ),
  ])
  |> stops("(article 13)", 4)
}

pub fn article_14_non_list_field_bound_twice_test() {
  notes_with([
    component(
      "probe_one",
      publish_calls
        <> publish_after
        <> "pub fn view(p: publish.Args) -> el.Element { el.fragment([html.input_([publish.bind(publish.Slug, p.slug)]), html.input_([publish.bind(publish.Slug, p.slug)]), publish.send(css.class([]), [])]) }\n",
    ),
  ])
  |> stops("(article 14)", 4)
}

pub fn article_15_goto_holes_come_from_out_test() {
  // `article_blob_save`'s Out(saved) has no `slug`
  notes_with([
    component(
      "probe_one",
      "pub const calls: List(service.Service) = [service.ArticleBlobSave]\n"
        <> "pub const after_send: List(#(service.Service, live.After(route.Route))) = [#(service.ArticleBlobSave, live.After(ok: live.GoTo(route.ArticleArgSlug, notice: None), error: live.Stay))]\n"
        <> "pub fn view(_s: save.Args) -> el.Element { save.send(css.class([]), []) }\n",
    ),
  ])
  |> stops("(article 15)", 4)
  // `article_publish`'s Out(Article) has `slug`
  notes_with([
    component(
      "probe_one",
      publish_calls
        <> "pub const after_send: List(#(service.Service, live.After(route.Route))) = [#(service.ArticlePublish, live.After(ok: live.GoTo(route.ArticleArgSlug, notice: None), error: live.Stay))]\n"
        <> publish_view,
    ),
  ])
  |> with("(article 15)")
  |> should.equal([])
}

pub fn article_16_notice_needs_el_notice_in_layout_test() {
  notes_with([
    unit(
      "blocks/site_header",
      "import yumemi/front/css\nimport yumemi/front/el\nimport yumemi/front/html\npub type In = Nil\n"
        <> "pub fn view(_it: In) -> el.Element { html.header(css.class([]), [], [el.text(\"x\")]) }\n",
    ),
  ])
  |> stops("(article 16)", 3)
}

pub fn article_17_reloads_test() {
  // `read` is not in `calls`
  notes_with([
    component(
      "probe_one",
      publish_calls
        <> publish_after
        <> "pub const reloads: live.Reloads(service.Service, title.Field) = live.Reloads(read: service.ArticleTitle, on: [title.Slug])\n"
        <> publish_view,
    ),
  ])
  |> stops("(article 17)", 4)
  // `read` is a write Service
  notes_with([
    component(
      "probe_one",
      publish_calls
        <> publish_after
        <> "pub const reloads: live.Reloads(service.Service, publish.Field) = live.Reloads(read: service.ArticlePublish, on: [publish.Slug])\n"
        <> publish_view,
    ),
  ])
  |> stops("(article 17)", 4)
  // `on` is empty
  notes_with([
    component(
      "probe_one",
      "pub const calls: List(service.Service) = [service.ArticleTitle]\n"
        <> "pub const reloads: live.Reloads(service.Service, title.Field) = live.Reloads(read: service.ArticleTitle, on: [])\n"
        <> "pub fn view(_t: title.Args) -> el.Element { el.none() }\n",
    ),
  ])
  |> stops("(article 17)", 4)
}

pub fn article_17_list_reloads_need_the_query_var_test() {
  // Change fixture `tag_filter` (list widget in Layout Feed) so `on` points to `slug`.
  // Page `slug` is a Path param, so there is no Query Var
  let assert Ok(text) =
    simplifile.read(public <> "/src/components/tag_filter.gleam")
  let notes =
    notes_with([
      unit(
        "components/tag_filter",
        string.replace(text, "on: [widget.Widget]", "on: [widget.Slug]"),
      ),
    ])
  stops(notes, "(article 17)", 4)
  { with(notes, "has no Var(\"slug\", Query(\"slug\"))") != [] }
  |> should.be_true
  // Unmodified fixture (Page has `Var("widget", Query("widget"))`) passes
  notes_with([]) |> with("(article 17)") |> should.equal([])
}

pub fn article_18_tag_name_and_collision_test() {
  // A module name without `_` is not a valid custom element name
  notes_with([
    component("probe", publish_calls <> publish_after <> publish_view),
  ])
  |> stops("(article 18)", 4)
}

// ── Chaining checks (rules 19-22) ────────────────────────────────────────────

pub fn article_19_live_of_a_service_not_in_calls_test() {
  notes_with([
    component(
      "probe_one",
      // `calls` lists only publish, while importing and binding create's live module
      publish_calls
        <> publish_after
        <> "pub fn view(p: publish.Args) -> el.Element { el.fragment([html.input_([create.bind(create.Slug, p.slug)]), publish.send(css.class([]), [])]) }\n",
    ),
  ])
  |> stops("(article 19)", 4)
}

pub fn article_20_every_call_is_sendable_test() {
  // Write has no `send` (3)
  notes_with([
    component(
      "probe_one",
      publish_calls
        <> publish_after
        <> "pub fn view(_p: publish.Args) -> el.Element { el.none() }\n",
    ),
  ])
  |> stops("(article 20)", 3)
  // `send` on a list read (`article_read` returns List) (4)
  notes_with([
    component(
      "probe_one",
      "pub const calls: List(service.Service) = [service.ArticleRead]\n"
        <> "pub fn view(_r: read.Args) -> el.Element { read.send(css.class([]), []) }\n",
    ),
  ])
  |> stops("(article 20)", 4)
}

pub fn article_21_out_inside_a_form_control_test() {
  notes_with([
    component(
      "probe_one",
      publish_calls
        <> publish_after
        <> "pub fn view(_p: publish.Args) -> el.Element { el.fragment([html.textarea_([], [publish.out(publish.OutSlug)]), publish.send(css.class([]), [])]) }\n",
    ),
  ])
  |> stops("(article 21)", 4)
}

pub fn article_22_with_cannot_carry_elements_or_live_types_test() {
  notes_with([
    component(
      "probe_one",
      publish_calls
        <> publish_after
        <> "pub type With { With(inner: el.Element) }\n"
        <> "pub fn view(_p: publish.Args, with: With) -> el.Element { el.fragment([with.inner, publish.send(css.class([]), [])]) }\n",
    ),
  ])
  |> stops("(article 22)", 4)
  notes_with([
    component(
      "probe_one",
      publish_calls
        <> publish_after
        <> "pub type With { With(next: List(create.Args)) }\n"
        <> "pub fn view(_p: publish.Args, with: With) -> el.Element { let _ = with\n publish.send(css.class([]), []) }\n",
    ),
  ])
  |> stops("(article 22)", 4)
}

// ── Surface rules (rules 4-6) and manual files in src/gen ────────────────────

pub fn article_4_external_stops_test() {
  notes_with([
    unit(
      "blocks/probe",
      "pub type In = Nil\n@external(javascript, \"./x.mjs\", \"y\")\nfn y() -> Nil\n",
    ),
  ])
  |> stops("(article 4)", 4)
}

/// Copy of the fixture's public directory (where escape-hatch JS and `.mjs` files can be added).
fn copied_face(name: String, edit: fn(String) -> Nil) -> String {
  let dir = "build/012-y3-face/" <> name
  let _ = simplifile.delete(dir)
  let assert Ok(_) = simplifile.create_directory_all(dir <> "/src/escapes")
  let assert Ok(_) =
    simplifile.copy_directory(public <> "/priv", dir <> "/priv")
  let assert Ok(_) =
    simplifile.copy_file(public <> "/gleam.toml", dir <> "/gleam.toml")
  let assert Ok(_) =
    simplifile.copy_file(
      public <> "/src/escapes/clock.mjs",
      dir <> "/src/escapes/clock.mjs",
    )
  edit(dir)
  dir
}

pub fn article_5_and_6_escape_files_test() {
  let dir =
    copied_face("escapes", fn(dir) {
      let assert Ok(_) =
        simplifile.write(dir <> "/src/helper.mjs", "export const x = 1;\n")
      let assert Ok(_) =
        simplifile.write(
          dir <> "/src/escapes/Bad-Name.mjs",
          "export function mount() {}\n",
        )
      let assert Ok(_) =
        simplifile.write(
          dir <> "/src/escapes/no_mount.mjs",
          "export function other() {}\n",
        )
      Nil
    })
  let notes = notes_at(dir, [])
  stops(notes, "(article 5)", 4)
  let sixth = with(notes, "(article 6)")
  with(sixth, "Bad-Name.mjs") |> stop.worst |> should.equal(4)
  with(sixth, "no_mount.mjs") |> stop.worst |> should.equal(3)
}

pub fn hand_placed_file_in_src_gen_is_checked_as_star_test() {
  let dir = "build/012-y3-face/hand"
  let _ = simplifile.delete(dir)
  let assert Ok(_) = simplifile.create_directory_all(dir <> "/src/gen")
  let assert Ok(_) =
    simplifile.write(
      dir <> "/src/gen/hand.gleam",
      "import lustre/element\npub fn x() { Nil }\n",
    )
  let assert Ok(_) =
    simplifile.write(
      dir <> "/src/gen/made.gleam",
      "//// GENERATED from x [sha256:0] — do not edit\nimport lustre/element\n",
    )
  let assert Ok(units) = source.load(dir)
  list.map(units, fn(item) { item.path }) |> should.equal(["gen/hand"])
  notes_with(units) |> stops("gen/hand: ★ imports lustre: ", 4)
}

/// Calling an aliased unqualified import (`el.{raw_text as rt}`) still fails rule 3
/// (matching against the alias name alone would otherwise bypass the check).
pub fn article_3_aliased_unqualified_import_stops_test() {
  let notes =
    notes_with([
      unit(
        "blocks/probe_alias",
        "import yumemi/front/el.{attribute as at, raw_text as rt}\nimport yumemi/front/html\n"
          <> "pub type In = Nil\n"
          <> "pub fn view(_it: In) -> el.Element {\n  html.div_([at(\"onclick\", \"x\")], [rt(\"script\", [], \"x\")])\n}\n",
      ),
    ])
  let found = with(notes, "(article 3)")
  list.length(found) |> should.equal(2)
  with(found, "el.raw_text") |> list.length |> should.equal(1)
  with(found, "el.attribute") |> list.length |> should.equal(1)
  stop.worst(found) |> should.equal(4)
}

// ── CSS and raw CSS (rules 26, 28-31, 43) and escape-hatch counts ────────────

pub fn article_26_non_literal_shell_color_is_exit_four_test() {
  notes_with([
    unit(
      "shell",
      "import gleam/option.{None}\nimport yumemi/front/theme\n"
        <> "const red = \"#ff0000\"\n"
        <> "pub const lang: String = \"ja\"\npub const title: String = \"t\"\n"
        <> "pub const theme: theme.Defaults = theme.Defaults(background: red, text: \"#3D2419\", accent: \"#A93632\", background_image: None)\n",
    ),
  ])
  |> stops("(article 26)", 4)
}

pub fn article_29_four_ways_to_name_generated_things_test() {
  [
    "[ data-yumemi-area ] { color: red }",
    "[data\\2d yumemi-area] { color: red }",
    "@scope ([data-yumemi-area=\"page\"]) { p { color: red } }",
    "[class*=\"css-\"] { color: red }",
    "a[class ^= css] { color: red }",
    ".css-0a1b2c3d { color: red }",
    "yumemi-escape { color: red }",
  ]
  |> list.each(fn(css) {
    { raw_css.scan(css).generated != [] } |> should.be_true
  })
  // Values that are not flagged
  [
    "main [data-area] { color: red }",
    ".card { color: red }",
    "fan-edit-name { }",
  ]
  |> list.each(fn(css) { raw_css.scan(css).generated |> should.equal([]) })
}

pub fn article_31_pipe_and_function_reference_static_sheet_test() {
  let block = fn(body) {
    unit(
      "blocks/probe",
      "import gleam/list\nimport yumemi/front/el\npub type In = Nil\npub fn view(_it: In) -> el.Element {\n"
        <> body
        <> "\n}\n",
    )
  }
  // Literals passed via pipe are parsed and counted the same as direct literals
  let assert Ok(units) = source.load(public)
  let probe = block("\"fixture.css\" |> el.static_sheet |> el.stylesheet")
  let assert Ok(model) = front.read("public", replace(units, [probe]), [])
  list.contains(model.static_sheets, #("blocks/probe", "fixture.css"))
  |> should.be_true
  notes_with([probe]) |> with("(article 31)") |> should.equal([])
  // Variables and function references passed via pipe are not literals
  notes_with([
    block("let path = \"x.css\"\npath |> el.static_sheet |> el.stylesheet"),
  ])
  |> stops("(article 31)", 4)
  notes_with([
    block(
      "el.fragment(list.map(list.map([\"a.css\"], el.static_sheet), el.stylesheet))",
    ),
  ])
  |> stops("(article 31)", 4)
}

pub fn same_sheet_read_twice_counts_once_test() {
  // `fixture.css` is also in `shell.stylesheets`; referencing it from Block still counts 1 file
  let notes =
    notes_with([
      unit(
        "blocks/probe",
        "import yumemi/front/el\npub type In = Nil\npub fn view(_it: In) -> el.Element { el.stylesheet(el.static_sheet(\"/fixture.css\")) }\n",
      ),
    ])
  let assert [line] = with(notes, ": escape hatches — ")
  string.contains(line.text, "raw CSS in 2 files with 4 rules")
  |> should.be_true
}

pub fn escape_line_counts_calls_inside_components_test() {
  let assert [line] = with(notes_with([]), ": escape hatches — ")
  line.text
  |> should.equal(
    "public: escape hatches — 1 escape kinds at 2 places (1 inside interactive Components), raw CSS in 2 files with 4 rules, 0 ToService counting sinks",
  )
  line.class |> should.equal(stop.Warning)
}

pub fn article_43_static_src_test() {
  let block = fn(body) {
    unit(
      "blocks/probe",
      "import yumemi/front/css\nimport yumemi/front/el\npub type In = Nil\npub fn view(_it: In) -> el.Element {\n"
        <> body
        <> "\n}\n",
    )
  }
  notes_with([
    block(
      "let p = \"a.png\"\nel.img(css.class([]), el.static_src(p), \"a\", [])",
    ),
  ])
  |> stops("(article 43)", 4)
  notes_with([
    block("el.img(css.class([]), el.static_src(\"missing.png\"), \"a\", [])"),
  ])
  |> stops("(article 43)", 3)
}

// ── Rule 41 (lock verification) and queue consumer base ──────────────────────

pub fn article_41_lock_mismatch_stops_test() {
  let dir = "build/012-y3-lock"
  let _ = simplifile.delete(dir)
  let assert Ok(_) = simplifile.create_directory_all(dir <> "/api")
  let assert Ok(_) = simplifile.create_directory_all(dir <> "/www")
  let assert Ok(_) = simplifile.create_directory_all(dir <> "/fresh")
  let assert Ok(_) =
    simplifile.write(
      dir <> "/api/manifest.toml",
      "packages = [\n  { name = \"yumemi\", version = \"1.0.0\", build_tools = [\"gleam\"], requirements = [], otp_app = \"yumemi\", source = \"hex\", outer_checksum = \"x\" },\n]\n",
    )
  let assert Ok(_) =
    simplifile.write(
      dir <> "/www/manifest.toml",
      "packages = [\n  { name = \"yumemi\", version = \"1.0.1\", build_tools = [\"gleam\"], requirements = [], otp_app = \"yumemi\", source = \"hex\", outer_checksum = \"x\" },\n]\n",
    )
  let notes =
    yumemi_gen.lock_notes("1.0.0", [
      dir <> "/api",
      dir <> "/www",
      dir <> "/fresh",
    ])
  let assert [note] = notes
  string.contains(note.text, dir <> "/www/manifest.toml") |> should.be_true
  string.contains(note.text, "(article 41)") |> should.be_true
  stop.worst(notes) |> should.equal(4)
  // Packages outside verification (such as auth packages not emitted by the generator) are ignored
  yumemi_gen.lock_notes("1.0.1", [dir <> "/www"]) |> should.equal([])
}

pub fn queue_consumer_base_does_not_change_silently_test() {
  back.consumer_roots_conflict("article_retract", [
    #("aaa_reserve", "reservation"),
    #("article_publish", "article"),
  ])
  |> option.is_some
  |> should.be_true
  back.consumer_roots_conflict("article_retract", [
    #("article_create", "article"),
    #("article_publish", "article"),
  ])
  |> should.equal(None)
}

// ── Runtime Args encoding (interactive.mjs) ──────────────────────────────────

@external(javascript, "./yumemi_012_y3_test_ffi.mjs", "runtime_wire")
fn runtime_wire() -> String

/// The runtime preserves wire-type encoding for Bool, Int, Float, Option, List, and JSON.
pub fn runtime_wire_encodes_args_by_type_test() {
  let out = runtime_wire()
  string.contains(out, "NG ") |> should.be_false
  string.split(out, "\n") |> list.length |> should.equal(12)
}

@external(javascript, "./yumemi_012_y3_test_ffi.mjs", "runtime_submit")
fn runtime_submit() -> String

/// Attached upload endpoints (`BlobCopy`) upload files once in the submit body, while Service Blob fields
/// upload first and pass the returned key in Args (preventing duplicate uploads to /api/blobs).
pub fn runtime_uploads_a_chosen_file_once_test() {
  let out = runtime_submit()
  string.contains(out, "NG ") |> should.be_false
  string.contains(out, "STDERR") |> should.be_false
  string.split(out, "\n") |> list.length |> should.equal(4)
}

pub fn generated_live_module_has_no_update_or_state_test() {
  let assert Ok(text) =
    simplifile.read(public <> "/src/gen/live/article_publish.gleam")
  ["pub fn update", "pub type State", "pub type Event", "lustre", "json."]
  |> list.each(fn(word) { string.contains(text, word) |> should.be_false })
  [
    "pub type When {",
    "pub fn bind(field: Field, value: String) -> el.Attribute",
    "pub fn send(class: css.Class, children: List(el.Element)) -> el.Element",
    "pub fn out(slot: Slot) -> el.Element",
  ]
  |> list.each(fn(word) { string.contains(text, word) |> should.be_true })
  let _ = Some(Nil)
}

/// Spec regex escapes are copied once: `"^\\d+(\\.[a-z]+)?$"` emits `pattern` as `\d+(\.[a-z]+)?`
/// (avoiding double-escaping into `\\d`, which breaks constraint validation on valid inputs).
pub fn bind_pattern_keeps_the_spec_regex_escapes_test() {
  let assert Ok(back_units) = source.load(fixture)
  let back_units =
    list.map(back_units, fn(item) {
      case item.path {
        "types" ->
          unit(
            "types",
            string.replace(
              item.text,
              "regex: \"^[a-z0-9]+(-[a-z0-9]+)*$\"",
              "regex: \"^\\\\d+(\\\\.[a-z]+)?$\"",
            ),
          )
        _ -> item
      }
    })
  let assert Ok(app) = reader.read(back_units)
  let assert Ok(units) = source.load(public)
  let assert Ok(model) = front.read("public", units, app.services)
  let package =
    face.Package(
      name: "public",
      path: public,
      pages: face.UndeclaredPages,
      units: units,
    )
  let files =
    front_emit.emit(app, back_units, package, model, hash.of(back_units))
  let assert Ok(live) =
    list.find(files, fn(file) {
      file.path == "public/src/gen/live/article_publish.gleam"
    })
  string.contains(live.text, "live.Pattern(\"\\\\d+(\\\\.[a-z]+)?\")")
  |> should.be_true
  string.contains(live.text, "\\\\\\\\d") |> should.be_false
}

/// Textarea `bind` renders the initial value as text content (browsers ignore the `value` attribute,
/// so submitting an empty textarea would overwrite the initial value with ""). Explicit children win.
pub fn textarea_bind_renders_the_value_as_content_test() {
  html.textarea_(
    [front_live.bind("edit", "body", "\na<b", [front_live.Required])],
    [],
  )
  |> el.to_string
  |> should.equal("<textarea name=\"edit.body\" required>\n\na&lt;b</textarea>")
  html.textarea_([attr.value("x")], [el.text("中身")])
  |> el.to_string
  |> should.equal("<textarea>中身</textarea>")
  html.input_([attr.value("x")])
  |> el.to_string
  |> should.equal("<input value=\"x\">")
}

// ── Edge cases for rules 18, 21, 22, and runtime Args ────────────────────────

/// Rule 21 also rejects `out` passed via pipes, variables, or same-module helpers; `out` outside controls is allowed.
pub fn article_21_out_through_pipe_variable_and_function_test() {
  [
    "pub fn view(_p: publish.Args) -> el.Element { el.fragment([html.select_([], [html.option_([], [publish.OutSlug |> publish.out])]), publish.send(css.class([]), [])]) }\n",
    "pub fn view(_p: publish.Args) -> el.Element { let o = publish.out(publish.OutSlug)\n let p = o\n el.fragment([html.select_([], [html.option_([], [p])]), publish.send(css.class([]), [])]) }\n",
    "fn slot() -> el.Element { publish.out(publish.OutSlug) }\npub fn view(_p: publish.Args) -> el.Element { el.fragment([html.textarea_([], [slot()]), publish.send(css.class([]), [])]) }\n",
    "pub fn view(_p: publish.Args) -> el.Element { let o = publish.out(publish.OutSlug)\n el.fragment([[o] |> html.option_([], _), publish.send(css.class([]), [])]) }\n",
  ]
  |> list.each(fn(view) {
    notes_with([component("probe_one", publish_calls <> publish_after <> view)])
    |> stops("(article 21)", 4)
  })
  // `out` outside a control, and placing a variable without `out` inside an option, are allowed
  notes_with([
    component(
      "probe_one",
      publish_calls
        <> publish_after
        <> "pub fn view(_p: publish.Args) -> el.Element { let o = publish.out(publish.OutSlug)\n let label = el.text(\"x\")\n el.fragment([o, html.select_([], [html.option_([], [label])]), publish.send(css.class([]), [])]) }\n",
    ),
  ])
  |> with("(article 21)")
  |> should.equal([])
}

/// Rule 22 also rejects unqualified imports, fields of same-module records, and type aliases.
pub fn article_22_unqualified_record_and_alias_test() {
  [
    "import yumemi/front/el.{type Element as Node}\npub type With { With(inner: Node) }\n",
    "pub type Item { Item(label: String, icon: el.Element) }\npub type With { With(items: List(Item)) }\n",
    "pub type Icon = el.Element\npub type With { With(icon: Icon) }\n",
    "pub type Next = List(create.Args)\npub type With { With(next: Next) }\n",
  ]
  |> list.each(fn(types) {
    notes_with([
      component(
        "probe_one",
        types
          <> publish_calls
          <> publish_after
          <> "pub fn view(_p: publish.Args, with: With) -> el.Element { let _ = with\n publish.send(css.class([]), []) }\n",
      ),
    ])
    |> stops("(article 22)", 4)
  })
  // String values, lists of strings, and same-module string-only records are allowed
  notes_with([
    component(
      "probe_one",
      "pub type Item { Item(label: String) }\npub type Label = String\npub type With { With(items: List(Item), label: Label) }\n"
        <> publish_calls
        <> publish_after
        <> "pub fn view(_p: publish.Args, with: With) -> el.Element { let _ = with\n publish.send(css.class([]), []) }\n",
    ),
  ])
  |> with("(article 22)")
  |> should.equal([])
}

/// Error-side `GoTo` is restricted to parameterless routes (never fills placeholders from failure bodies).
pub fn article_15_error_goto_needs_a_route_without_holes_test() {
  notes_with([
    component(
      "probe_one",
      publish_calls
        <> "pub const after_send: List(#(service.Service, live.After(route.Route))) = [#(service.ArticlePublish, live.After(ok: live.Stay, error: live.GoTo(route.ArticleArgSlug, notice: None)))]\n"
        <> publish_view,
    ),
  ])
  |> stops("(article 15)", 4)
  notes_with([
    component(
      "probe_one",
      publish_calls
        <> "pub const after_send: List(#(service.Service, live.After(route.Route))) = [#(service.ArticlePublish, live.After(ok: live.Stay, error: live.GoTo(route.Status, notice: None)))]\n"
        <> publish_view,
    ),
  ])
  |> with("(article 15)")
  |> should.equal([])
}

/// Rule 18 rejects tags starting with `yumemi-` (which would shadow the runtime's `yumemi-escape` element).
pub fn article_18_yumemi_prefixed_tag_stops_test() {
  notes_with([
    component("yumemi_escape", publish_calls <> publish_after <> publish_view),
  ])
  |> stops("(article 18)", 4)
}

/// Live `Args` use the Service's typed fields (List, Option), and Block writes typed initial values.
/// Serialization to strings is handled by the generated `args_json`.
pub fn live_args_are_typed_and_blocks_write_values_test() {
  let assert Ok(create) =
    simplifile.read(public <> "/src/gen/live/article_create.gleam")
  string.contains(create, "tags: List(String)") |> should.be_true
  string.contains(create, "live.json_list(args.tags, live.json_string)")
  |> should.be_true
  let assert Ok(save) =
    simplifile.read(public <> "/src/gen/live/article_blob_save.gleam")
  string.contains(save, "existing: Option(String)") |> should.be_true
  let assert Ok(block) = simplifile.read(public <> "/src/blocks/article.gleam")
  string.contains(block, "tags: [\"fixture\"]") |> should.be_true
  string.contains(block, "\\\"") |> should.be_false
  front_live.json_object([
    #("a", front_live.json_list(["x", "y"], front_live.json_string)),
    #("b", front_live.json_option(None, front_live.json_int)),
    #("c", front_live.json_option(Some(3), front_live.json_int)),
    #("d", front_live.json_bool(True)),
    #("e", front_live.json_float(2.5)),
  ])
  |> should.equal(
    "{\"a\":[\"x\",\"y\"],\"b\":null,\"c\":3,\"d\":true,\"e\":2.5}",
  )
}

/// `when` wraps with `span` (so the HTML parser does not implicitly close `<p>`).
pub fn when_wraps_with_a_span_test() {
  html.p_([], [front_live.when("s", "idle", [el.text("x")])])
  |> el.to_document_string
  |> string.contains("<p><span data-yumemi-when=\"s.idle\">x</span></p>")
  |> should.be_true
}

@external(javascript, "./yumemi_012_y3_test_ffi.mjs", "runtime_r2")
fn runtime_r2() -> String

/// Runtime side of the checks above (fake DOM).
pub fn runtime_r2_closes_the_kashiwagi_p1_test() {
  let out = runtime_r2()
  string.contains(out, "NG ") |> should.be_false
  string.contains(out, "STDERR") |> should.be_false
  string.split(out, "\n") |> list.length |> should.equal(9)
}
