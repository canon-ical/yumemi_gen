//// Element tree edge cases and guards, CSS vocabulary, page themes, and generator validation rules
//// (rules 1-3, 7-8, and 23-31).

import glance
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleeunit/should
import simplifile
import yumemi/blob
import yumemi/front/attr
import yumemi/front/color
import yumemi/front/css
import yumemi/front/el
import yumemi/front/html
import yumemi/front/sketch_css
import yumemi/front/theme
import yumemi_gen/internal/emit/front as front_emit
import yumemi_gen/internal/face
import yumemi_gen/internal/raw_css
import yumemi_gen/internal/reader
import yumemi_gen/internal/reader/front
import yumemi_gen/internal/source
import yumemi_gen/internal/stop

const fixture = "gen/fixtures/article"

const public = "gen/fixtures/article/public"

// ── Element tree edge cases and URL guards ───────────────────────────────────

pub fn invalid_attribute_names_are_dropped_not_panicked_test() {
  html.div_(
    [
      attr.data("Bad Name", "x"),
      attr.data("x\" onfocus=\"alert(1)", "y"),
      attr.aria("", "z"),
      attr.data("ok-name2", "kept"),
    ],
    [],
  )
  |> el.to_string
  |> should.equal("<div data-ok-name2=\"kept\"></div>")
}

pub fn raw_text_cannot_leave_the_style_element_test() {
  // `</style><script>` inside generated `<style>` content (`el.styled` CSS) cannot break out of the element
  let rendered =
    el.styled(
      fn() { el.text("body") },
      "a{}</style><script>alert(1)</script><!--",
    )
    |> el.to_string
  string.contains(rendered, "</style><script>") |> should.be_false
  string.contains(rendered, "<\\/style><script>alert(1)<\\/script><\\!--")
  |> should.be_true
}

pub fn same_attribute_name_keeps_the_last_one_test() {
  html.input_([attr.type_("text"), attr.name("n"), attr.type_("number")])
  |> el.to_string
  |> should.equal("<input name=\"n\" type=\"number\">")
}

pub fn unsafe_url_schemes_are_not_rendered_test() {
  [
    "javascript:alert(1)", "JaVaScript:alert(1)", " javascript:alert(1)",
    "java\tscript:alert(1)", "data:text/html,x", "vbscript:x",
  ]
  |> list.each(fn(url) {
    html.a_([attr.href(url)], [el.text("x")])
    |> el.to_string
    |> should.equal("<a>x</a>")
  })
  [
    "https://example.com/a?b=c", "http://x", "mailto:a@example.com", "tel:+81-3",
    "/relative", "page.html", "#top", "?q=a:b", "./a:b",
  ]
  |> list.each(fn(url) {
    html.a_([attr.href(url)], [])
    |> el.to_string
    |> string.contains("href=")
    |> should.be_true
  })
  // img src is only produced by Src (`el.static_src` / `gen/media.src`) and overrides any `attr.src`.
  // External URLs passed to static_src collapse to an inert `/`.
  el.img(css.class([]), el.static_src("javascript:x"), "a", [
    attr.src("https://evil.example/x.png"),
  ])
  |> el.to_string
  |> should.equal("<img alt=\"a\" src=\"/\">")
}

pub fn element_tree_renders_like_lustre_where_it_should_test() {
  // Void elements, escaping, booleans, Fragment having no wrapper, leading newline in textarea, and SVG namespaces
  el.fragment([
    html.br_([]),
    html.p_([attr.title("\"<&>'")], [el.text("<b>&")]),
    html.input_([attr.disabled(False), attr.required(True)]),
    el.each([1, 2], fn(_) { html.span_([], []) }),
    html.textarea_([], [el.text("\nfirst")]),
    html.svg_([attr.view_box("0 0 1 1")], [html.path("M0 0")]),
  ])
  |> el.to_string
  |> should.equal(
    "<br><p title=\"&quot;&lt;&amp;&gt;&#39;\">&lt;b&gt;&amp;</p><input required>"
    <> "<span></span><span></span><textarea>\n\nfirst</textarea>"
    <> "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 1 1\"><path d=\"M0 0\"></path></svg>",
  )
}

/// `el.legacy_island` was removed; verify the runtime guard on `static_sheet` instead.
pub fn static_sheet_refuses_outside_paths_test() {
  ["//host/x.css", "\\\\host\\x.css", "a:b.css", "/../x.css", "https://h/x.css"]
  |> list.each(fn(path) {
    el.stylesheet(el.static_sheet(path))
    |> el.to_string
    |> should.equal("<link href=\"/\" rel=\"stylesheet\">")
  })
}

pub fn stylesheet_escape_renders_a_link_test() {
  el.stylesheet(el.static_sheet("fonts/mincho.css"))
  |> el.to_string
  |> should.equal("<link href=\"/fonts/mincho.css\" rel=\"stylesheet\">")
}

// ── Color types and page themes ──────────────────────────────────────────────

pub fn color_parses_only_six_hex_digits_test() {
  color.parse("#fff;}</style>") |> should.equal(Error(Nil))
  color.parse("#fff") |> should.equal(Error(Nil))
  color.parse("red") |> should.equal(Error(Nil))
  color.parse("#12345g") |> should.equal(Error(Nil))
  color.parse(" #123456") |> should.equal(Error(Nil))
  let assert Ok(value) = color.parse("#ABCDEF")
  color.to_css(value) |> should.equal("#abcdef")
}

pub fn page_theme_renders_four_custom_properties_test() {
  let assert Ok(background) = color.parse("#112233")
  let assert Ok(image) = blob.parse("k")
  let rule =
    theme.body_rule(
      Some(theme.PageTheme(
        background: Some(background),
        background_image: Some(image),
        text: None,
        accent: None,
      )),
      theme.defaults("#FAF7F0", "#3D2419", "#A93632"),
      fn(value) { "/media/" <> blob.to_string(value) },
    )
  rule
  |> should.equal(
    "body {\n  --yumemi-theme-bg: #112233;\n  --yumemi-theme-bg-image: url(\"/media/k\");\n"
    <> "  --yumemi-theme-text: #3d2419;\n  --yumemi-theme-accent: #a93632;\n}",
  )
  theme.has_image(
    Some(theme.PageTheme(None, Some(image), None, None)),
    theme.defaults("#000000", "#000000", "#000000"),
  )
  |> should.be_true
  theme.has_image(None, theme.defaults("#000000", "#000000", "#000000"))
  |> should.be_false
  // Shell default background images without a leading `/` are not treated as relative to the page URL
  theme.body_rule(
    None,
    theme.defaults("#000000", "#000000", "#000000")
      |> theme.with_background_image("bg/paper.png"),
    blob.to_string,
  )
  |> string.contains("--yumemi-theme-bg-image: url(\"/bg/paper.png\");")
  |> should.be_true
}

// ── CSS vocabulary ───────────────────────────────────────────────────────────

fn css_of(styles: List(css.Style)) -> String {
  let #(text, _) =
    sketch_css.collect(fn() { sketch_css.class_name(css.class(styles)) })
  text
}

pub fn paint_renders_only_framework_built_colors_test() {
  let text =
    css_of([
      css.Color(css.Hex("#A1B2C3")),
      css.Background(css.Mix(
        css.Theme(css.ThemeAccent),
        css.Token("ma-color-paper"),
        12,
      )),
      css.Border(css.TopEdge, css.Px(1.0), css.Solid, css.Transparent),
      css.Outline(css.Px(1.0), css.Px(0.0), css.CurrentColor),
      css.TextAlign(css.TextCenter),
    ])
  string.contains(text, "color: #a1b2c3;") |> should.be_true
  string.contains(
    text,
    "background-color: color-mix(in oklab, var(--yumemi-theme-accent) 12%, var(--ma-color-paper));",
  )
  |> should.be_true
  string.contains(text, "border-top: 1.0px solid transparent;")
  |> should.be_true
  string.contains(text, "outline-color: currentcolor;") |> should.be_true
  string.contains(text, "text-align: center;") |> should.be_true
  // Malformed Hex and Token values never emit outbound CSS values
  let bad = css_of([css.Color(css.Hex("#fff;}x")), css.Color(css.Token("a;b"))])
  string.contains(bad, "}x") |> should.be_false
  string.contains(bad, "a;b") |> should.be_false
  string.contains(bad, "color: unset;") |> should.be_true
}

pub fn component_states_render_two_ways_test() {
  let text = css_of([css.State(css.Waiting, [css.Color(css.Hex("#ff0000"))])])
  string.contains(text, "@supports selector(:state(waiting)) {")
  |> should.be_true
  string.contains(text, ":is(:state(waiting) *)") |> should.be_true
  string.contains(text, "@supports not selector(:state(waiting)) {")
  |> should.be_true
  string.contains(text, ":is([data-yumemi-state~=\"waiting\"] *)")
  |> should.be_true
  let ok = css_of([css.State(css.Succeeded, [css.Color(css.Hex("#00ff00"))])])
  string.contains(ok, ":state(ok)") |> should.be_true
  let error = css_of([css.State(css.Failed, [css.Color(css.Hex("#00ff00"))])])
  string.contains(error, ":state(error)") |> should.be_true
  let image =
    css_of([css.State(css.ThemeImage, [css.Background(css.Transparent)])])
  string.contains(image, ":is([data-yumemi-theme-image] *)") |> should.be_true
  // Inside breakpoints, emit both selectors instead of wrapping in @supports (sketch drops at-rules inside media queries)
  let inside =
    css_of([
      css.Responsive(css.PC, [
        css.State(css.Failed, [css.Color(css.Hex("#0000ff"))]),
      ]),
    ])
  string.contains(inside, ":is(:state(error) *)") |> should.be_true
  string.contains(inside, ":is([data-yumemi-state~=\"error\"] *)")
  |> should.be_true
}

// ── Generator rules (reader checks) ──────────────────────────────────────────

fn unit(path: String, text: String) -> source.Unit {
  let assert Ok(module) = glance.module(text)
  source.Unit(path: path, text: text, module: module)
}

/// Add or replace `extra` units in the fixture's public surface and return reader diagnostics.
fn notes_with(extra: List(source.Unit)) -> List(stop.Note) {
  let assert Ok(units) = source.load(public)
  let paths = list.map(extra, fn(item) { item.path })
  let units =
    units
    |> list.filter(fn(item) { !list.contains(paths, item.path) })
    |> list.append(extra)
  let assert Ok(model) = front.read("public", units, [])
  front.notes(model, [])
}

fn conflicts_with(notes: List(stop.Note), text: String) -> List(stop.Note) {
  list.filter(notes, fn(note) {
    note.class == stop.Conflict && string.contains(note.text, text)
  })
}

fn block(body: String) -> source.Unit {
  unit(
    "blocks/probe",
    "import yumemi/front/attr\nimport yumemi/front/css\nimport yumemi/front/el\n"
      <> "import yumemi/front/html\npub type In = Nil\n"
      <> "pub fn view(_it: In) -> el.Element {\n"
      <> body
      <> "\n}\n",
  )
}

pub fn article_1_lustre_import_stops_outside_legacy_components_test() {
  let notes =
    notes_with([
      unit(
        "blocks/probe",
        "import lustre/attribute\nimport sketch/lustre/element/html\npub type In = Nil\n",
      ),
    ])
  let found = conflicts_with(notes, "(article 1)")
  list.length(found) |> should.equal(2)
  stop.worst(found) |> should.equal(4)
  // The legacy Lustre interactive component exemption for rules 1 and 2 has been removed. Fixture components
  // do not import Lustre and pass cleanly. Instead of checking for the old exemption-count warning string,
  // assert that no diagnostic of any class names a component.
  conflicts_with(notes, "components/") |> should.equal([])
  list.filter(notes, fn(note) { string.contains(note.text, "components/") })
  |> should.equal([])
}

pub fn article_3_internal_calls_stop_test() {
  let notes =
    notes_with([block("  html.div_([el.attribute(\"onclick\", \"x\")], [])")])
  let assert [note] = conflicts_with(notes, "(article 3)")
  string.contains(note.text, "el.attribute") |> should.be_true
  stop.code(note.class) |> should.equal(4)
}

pub fn article_7_literal_data_name_stops_test() {
  let notes =
    notes_with([block("  html.div_([attr.data(\"Bad_Name\", \"x\")], [])")])
  let assert [note] = conflicts_with(notes, "(article 7)")
  stop.code(note.class) |> should.equal(4)
  notes_with([block("  html.div_([attr.data(\"good-name\", \"x\")], [])")])
  |> conflicts_with("(article 7)")
  |> should.equal([])
}

pub fn article_8_static_duplicate_attribute_stops_test() {
  let notes =
    notes_with([
      block(
        "  html.div_([attr.id(\"a\"), attr.data(\"k\", \"1\"), attr.id(\"b\"), attr.data(\"k\", \"2\")], [])",
      ),
    ])
  let assert [note] = conflicts_with(notes, "(article 8)")
  string.contains(note.text, "id") |> should.be_true
  string.contains(note.text, "data-k") |> should.be_true
  stop.code(note.class) |> should.equal(4)
  notes_with([
    block("  html.div_([attr.data(\"a\", \"1\"), attr.data(\"b\", \"2\")], [])"),
  ])
  |> conflicts_with("(article 8)")
  |> should.equal([])
}

pub fn article_23_to_25_css_literals_stop_test() {
  let notes =
    notes_with([
      unit(
        "blocks/probe",
        "import yumemi/front/css\npub type In = Nil\n"
          <> "const a = [css.Color(css.Hex(\"#fff\"))]\n"
          <> "const b = [css.Color(css.Token(\"Bad_Token\"))]\n"
          <> "const c = [css.Color(css.Mix(css.Transparent, css.CurrentColor, 120))]\n"
          <> "const d = [css.Color(css.Hex(\"#a1b2c3\")), css.Color(css.Token(\"ma-color-1\")), css.Color(css.Mix(css.Transparent, css.CurrentColor, 100))]\n",
      ),
    ])
  list.length(conflicts_with(notes, "(article 23)")) |> should.equal(1)
  list.length(conflicts_with(notes, "(article 24)")) |> should.equal(1)
  list.length(conflicts_with(notes, "(article 25)")) |> should.equal(1)
  ["(article 23)", "(article 24)", "(article 25)"]
  |> list.flat_map(conflicts_with(notes, _))
  |> stop.worst
  |> should.equal(4)
}

pub fn article_31_static_sheet_path_must_be_literal_test() {
  let notes =
    notes_with([
      unit(
        "blocks/probe",
        "import yumemi/front/el\npub type In = String\n"
          <> "pub fn view(it: In) -> el.Element { el.stylesheet(el.static_sheet(it)) }\n",
      ),
    ])
  let assert [note] = conflicts_with(notes, "(article 31)")
  stop.code(note.class) |> should.equal(4)
}

// ── Generator rules (surface file checks) ────────────────────────────────────

/// Copy the fixture's public surface to a temp directory, apply `edit`, and return `surface_notes`.
fn surface_notes_with(
  name: String,
  edit: fn(String) -> Nil,
  extra: List(source.Unit),
) -> List(stop.Note) {
  let dir = "build/012-y2-surface/" <> name
  let _ = simplifile.delete(dir)
  let assert Ok(_) = simplifile.create_directory_all(dir <> "/priv/static")
  let assert Ok(toml) = simplifile.read(public <> "/gleam.toml")
  let assert Ok(_) = simplifile.write(dir <> "/gleam.toml", toml)
  let assert Ok(_) =
    simplifile.copy_file(
      public <> "/priv/static/fixture.css",
      dir <> "/priv/static/fixture.css",
    )
  let assert Ok(_) =
    simplifile.copy_file(
      public <> "/priv/static/article_font.css",
      dir <> "/priv/static/article_font.css",
    )
  // Also copy the escape-hatch JS file (counted in the escape summary line)
  let assert Ok(_) = simplifile.create_directory_all(dir <> "/src/escapes")
  let assert Ok(_) =
    simplifile.copy_file(
      public <> "/src/escapes/clock.mjs",
      dir <> "/src/escapes/clock.mjs",
    )
  edit(dir)
  let assert Ok(back_units) = source.load(fixture)
  let assert Ok(app) = reader.read(back_units)
  let assert Ok(units) = source.load(public)
  let paths = list.map(extra, fn(item) { item.path })
  let units =
    units
    |> list.filter(fn(item) { !list.contains(paths, item.path) })
    |> list.append(extra)
  let assert Ok(model) = front.read("public", units, app.services)
  front_emit.surface_notes(
    app,
    back_units,
    face.Package(
      name: "public",
      path: dir,
      pages: face.UndeclaredPages,
      units: units,
    ),
    model,
  )
}

fn write(path: String, text: String) -> Nil {
  let assert Ok(_) = simplifile.write(path, text)
  Nil
}

fn shell(extra: String, theme_body: String) -> source.Unit {
  unit(
    "shell",
    "import gleam/option.{None, Some}\nimport yumemi/front/theme\n"
      <> "pub const lang: String = \"ja\"\npub const title: String = \"t\"\n"
      <> "pub const theme: theme.Defaults = theme.Defaults("
      <> theme_body
      <> ")\n"
      <> extra,
  )
}

pub fn fixture_surface_counts_rules_once_per_face_test() {
  let notes = surface_notes_with("clean", fn(_) { Nil }, [])
  let assert [count] = notes
  count.class |> should.equal(stop.Warning)
  // Escape-hatch counts are reported as one line per surface (escapes, raw CSS, ToService)
  count.text
  |> should.equal(
    "public: escape hatches — 1 escape kinds at 2 places (1 inside interactive Components), raw CSS in 2 files with 4 rules, 0 ToService counting sinks",
  )
}

pub fn raw_css_rules_are_counted_by_top_level_block_test() {
  let scan =
    raw_css.scan(
      "/* c { } */ a { b: c } @media (min-width: 1px) { d { e: f } g { h: i } }\n"
      <> "x, y { z: \"}\" }",
    )
  scan.rules |> should.equal(3)
  scan.generated |> should.equal([])
  scan.imports |> should.be_false
}

/// The legacy Lustre interactive component exemption for rules 1 and 2 has been removed. The fixture surface
/// has no Lustre dependency, and adding it to `gleam.toml` stops generation.
pub fn article_2_lustre_dependency_stops_without_legacy_components_test() {
  surface_notes_with("article-2-clean", fn(_) { Nil }, [])
  |> conflicts_with("(article 2)")
  |> should.equal([])
  let notes =
    surface_notes_with(
      "article-2",
      fn(dir) {
        let assert Ok(toml) = simplifile.read(dir <> "/gleam.toml")
        let assert Ok(_) =
          simplifile.write(
            dir <> "/gleam.toml",
            string.replace(
              toml,
              "[dependencies]\n",
              "[dependencies]\nlustre = \">= 5.7.1 and < 6.0.0\"\n",
            ),
          )
        Nil
      },
      [],
    )
  let assert [note] = conflicts_with(notes, "(article 2)")
  string.contains(note.text, "lustre") |> should.be_true
  stop.code(note.class) |> should.equal(4)
}

pub fn article_26_shell_theme_literals_test() {
  let notes =
    surface_notes_with("article-26", fn(_) { Nil }, [
      shell(
        "",
        "background: \"red\", text: \"#3D2419\", accent: \"#A93632\", background_image: Some(\"bg/missing.png\")",
      ),
    ])
  let assert [color_note] = conflicts_with(notes, "(article 26)")
  string.contains(color_note.text, "theme.background \"red\"") |> should.be_true
  let assert [image_note] =
    list.filter(notes, fn(note) {
      note.class == stop.Missing && string.contains(note.text, "(article 26)")
    })
  stop.code(image_note.class) |> should.equal(3)
  // Existing paths are allowed
  surface_notes_with(
    "article-26-ok",
    fn(dir) { write(dir <> "/priv/static/bg.png", "x") },
    [
      shell(
        "",
        "background: \"#000000\", text: \"#3D2419\", accent: \"#A93632\", background_image: Some(\"bg.png\")",
      ),
    ],
  )
  |> list.filter(fn(note) { string.contains(note.text, "(article 26)") })
  |> should.equal([])
}

pub fn article_27_page_theme_must_be_the_framework_type_test() {
  // Using an app type named PageTheme in Out is rejected instead of accepted
  let assert Ok(back_units) = source.load(fixture)
  let back_units =
    list.map(back_units, fn(item) {
      case item.path == "service/article_read" {
        True ->
          unit(
            item.path,
            item.text
            |> string.replace(
              "    theme: Option(theme.PageTheme),\n",
              "    theme: Option(PageTheme),\n",
            )
              <> "\npub type PageTheme {\n  PageTheme(background: Option(String))\n}\n",
          )
        False -> item
      }
    })
  let assert Ok(app) = reader.read(back_units)
  let assert Ok(units) = source.load(public)
  let assert Ok(model) = front.read("public", units, app.services)
  let notes =
    front_emit.surface_notes(
      app,
      back_units,
      face.Package(
        name: "public",
        path: public,
        pages: face.UndeclaredPages,
        units: units,
      ),
      model,
    )
  let assert [note] = conflicts_with(notes, "(article 27)")
  string.contains(note.text, "pages/article/arg_slug/page") |> should.be_true
  stop.code(note.class) |> should.equal(4)
}

pub fn article_28_to_30_raw_css_files_test() {
  let notes =
    surface_notes_with(
      "article-28",
      fn(dir) {
        write(
          dir <> "/priv/static/bad.css",
          "@import url(\"x.css\");\n"
            <> "[data-yumemi-area=\"page\"] { color: red }\n"
            <> "@media (min-width: 1px) { .css-1A2B3C4D { color: red } }\n"
            <> "main > yumemi-escape { display: none }\n"
            <> "fan-edit-name:state(ok) .x { color: var(--yumemi-theme-bg) }\n",
        )
      },
      [
        shell(
          "pub const stylesheets: List(String) = [\"/bad.css\", \"/missing.css\"]\n",
          "background: \"#000000\", text: \"#000000\", accent: \"#000000\", background_image: None",
        ),
      ],
    )
  let assert [missing] =
    list.filter(notes, fn(note) { string.contains(note.text, "(article 28)") })
  stop.code(missing.class) |> should.equal(3)
  string.contains(missing.text, "/missing.css") |> should.be_true
  list.length(conflicts_with(notes, "(article 29)")) |> should.equal(3)
  list.length(conflicts_with(notes, "(article 30)")) |> should.equal(1)
  // Island tag names, `:state()`, and custom property values may be referenced
  conflicts_with(notes, "fan-edit-name") |> should.equal([])
  stop.worst(notes) |> should.equal(4)
}
