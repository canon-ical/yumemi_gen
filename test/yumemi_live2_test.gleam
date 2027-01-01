//// Live block refreshing and morphing (face and client side).
//// Users declare `Live(area:, block:, cell:, edge:)` in a page's placements; the generator emits fragment loaders,
//// the shell's fragment endpoint (`x-yumemi-block`), `<yumemi-live>` wrappers, gate pageview skips, and client boot wiring.
//// The client runtime (`yumemi/front/live_block.mjs`) is tested in Playwright via `yumemi_live2_check.mjs`.

import glance
import gleam/list
import gleam/string
import gleeunit/should
import simplifile
import yumemi/front/css
import yumemi/front/el
import yumemi/front/html
import yumemi_gen/internal/emit/front as front_emit
import yumemi_gen/internal/emit/hash
import yumemi_gen/internal/face
import yumemi_gen/internal/model
import yumemi_gen/internal/reader
import yumemi_gen/internal/reader/clauses
import yumemi_gen/internal/reader/front as reader_front
import yumemi_gen/internal/source
import yumemi_gen/internal/stop

@external(javascript, "./yumemi_live2_test_ffi.mjs", "browser_check")
fn browser_check() -> String

@external(javascript, "./yumemi_live2_test_ffi.mjs", "shell_check")
fn shell_check() -> String

@external(javascript, "./yumemi_s1_test_ffi.mjs", "legacy_fixture")
fn legacy_fixture(name: String) -> String

/// The article fixture in the constructor form these tests patch as text (`test/fixtures_legacy/`); the generator reads
/// both that form and the builder form of `yumemi` 1.0.
fn article_fixture() -> String {
  legacy_fixture("article")
}

const page_path = "pages/article/arg_slug/page"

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

fn fixture_text(path: String) -> String {
  let assert Ok(text) =
    simplifile.read(article_fixture() <> "/public/src/" <> path <> ".gleam")
  text
}

/// Page with `Fixed(area: "page", block: blocks.Article, ..)` replaced by `Live`.
fn live_page(edge: String) -> source.Unit {
  let text =
    fixture_text(page_path)
    |> string.replace(
      "Fixed(area: \"page\", block: blocks.Article, cell: Flow)",
      "Live(area: \"page\", block: blocks.Article, cell: Flow, edge: "
        <> edge
        <> ")",
    )
    |> string.replace(
      "SubjectHandle, Var, Widget,",
      "SubjectHandle, Var, Widget, Live, Bottom, Top,",
    )
  unit(page_path, text)
}

const public_clause =
  "    allow.Clause(
      who: allow.Anyone,
      at: allow.Only([article.Published]),
      owner: allow.NoOwner,
    ),
"

/// Copy of `article_read` with the `Anyone` clause removed (Staff-only read).
/// Public reads cannot be placed in `Live` (exit 4), so `Live` tests use this variant.
fn private_read() -> source.Unit {
  let assert Ok(text) =
    simplifile.read(article_fixture() <> "/src/service/article_read.gleam")
  string.contains(text, public_clause) |> should.be_true
  unit("service/article_read", string.replace(text, public_clause, ""))
}

fn emitted(
  face_extra: List(source.Unit),
) -> #(List(#(String, String)), List(stop.Note)) {
  let assert Ok(back_units) = source.load(article_fixture())
  emitted_with(replace(back_units, [private_read()]), face_extra)
}

fn emitted_with(
  back_units: List(source.Unit),
  face_extra: List(source.Unit),
) -> #(List(#(String, String)), List(stop.Note)) {
  let assert Ok(app) = reader.read(back_units)
  let assert Ok(face_units) = source.load(article_fixture() <> "/public")
  let face_units = replace(face_units, face_extra)
  let assert Ok(front_model) =
    reader_front.read("public", face_units, app.services)
  let package =
    face.Package(
      name: "public",
      path: article_fixture() <> "/public",
      pages: face.UndeclaredPages,
      units: face_units,
    )
  let files =
    front_emit.emit(app, back_units, package, front_model, hash.of(back_units))
    |> list.map(fn(file) { #(file.path, file.text) })
  #(files, front_emit.live_notes(app, package, front_model))
}

fn text_of(files: List(#(String, String)), path: String) -> String {
  let assert Ok(#(_, text)) = list.find(files, fn(file) { file.0 == path })
  text
}

fn has(text: String, part: String) -> Nil {
  case string.contains(text, part) {
    True -> Nil
    False -> {
      let _ = should.equal(part, "(not found in the emitted text)")
      Nil
    }
  }
}

fn texts(notes: List(stop.Note)) -> List(String) {
  list.map(notes, stop.line)
}

fn page_with(placement: String) -> source.Unit {
  let text =
    fixture_text(page_path)
    |> string.replace(
      "Fixed(area: \"page\", block: blocks.Article, cell: Flow)",
      placement,
    )
    |> string.replace(
      "SubjectHandle, Var, Widget,",
      "SubjectHandle, Var, Widget, Live, Bottom, Top, Anywhere,",
    )
  unit(page_path, text)
}

fn article_block_with(extra: String) -> source.Unit {
  unit("blocks/article", fixture_text("blocks/article") <> extra)
}

const fresh_fn =
  "\npub fn mark() -> el.Element {\n  el.fresh(css.class([]), [el.text(\"新着\")])\n}\n"

/// `Live` block emits fragment loader, `<yumemi-live name edge>` wrapper, `lives` table and fragment endpoint in `shell.mjs`,
/// pageview skip in `gate.mjs`, and runtime boot / `yumemi.block` wiring in `client.mjs`.
pub fn live_emits_the_fragment_and_the_wrapper_test() {
  let #(files, notes) = emitted([live_page("Bottom")])
  let loader = text_of(files, "public/src/gen/load/article/arg_slug/page.gleam")
  has(
    loader,
    "pub fn live_article(vars: Vars, article_read: article_read.Out) -> el.Element {",
  )
  has(loader, "LiveArticle(vars: Vars, article_read: article_read.Out)")
  has(
    loader,
    "[el.attribute(\"name\", \"article\"), el.attribute(\"edge\", \"bottom\")]",
  )
  // Same wrapper appears in both the page helper and the fragment function.
  string.split(loader, "\"yumemi-live\"") |> list.length |> should.equal(3)
  // Generated Gleam compilation is verified by `yumemi_live2_shell_check.mjs`.
  let shell = text_of(files, "public/src/gen/shell.mjs")
  has(
    shell,
    "\"article\": { edge: \"bottom\", service: service.Service$ArticleRead(), render: pageLoader",
  )
  has(shell, ".live_article },\n    },\n")
  has(
    shell,
    "async function renderBlock(request, env, matched, gateSession, name) {",
  )
  has(shell, "const block = request.headers.get(\"x-yumemi-block\");")
  has(shell, "if (token) tokens.set(source.service, token);")
  has(shell, "to_string as to_fragment_string")
  has(shell, "yumemi-live { display: contents; }")
  // Pages without `Live` (`/status`) omit the `lives` table.
  string.split(shell, "lives: {") |> list.length |> should.equal(2)
  let gate = text_of(files, "public/src/gen/gate.mjs")
  has(gate, "const blockHeader = \"x-yumemi-block\";")
  has(gate, "if (request.headers.has(blockHeader) || !tracksPageview(context)")
  let client = text_of(files, "public/priv/static/_yumemi/client.mjs")
  has(
    client,
    "import { block as liveBlock, start as startLive } from \"__YUMEMI_BUILD__/yumemi/yumemi/front/live_block.mjs\";",
  )
  // Faces with escapes that use the clock also receive `upload`.
  has(client, "  yumemi: { block: liveBlock, upload: yumemiUpload },\n")
  has(
    client,
    "startLive({ socket: \"/api/_yumemi/live\", reload: reloadPage });",
  )
  // No blocking errors (only the missing `el.fresh` warning).
  list.filter(notes, fn(note) { note.class != stop.Warning })
  |> should.equal([])
}

/// Edge names are lowercased in generated output (`top`, `anywhere`).
pub fn live_edges_test() {
  let #(top, _) = emitted([live_page("Top")])
  has(
    text_of(top, "public/src/gen/load/article/arg_slug/page.gleam"),
    "el.attribute(\"edge\", \"top\")",
  )
  let #(anywhere, _) = emitted([live_page("Anywhere")])
  has(
    text_of(anywhere, "public/src/gen/shell.mjs"),
    "\"article\": { edge: \"anywhere\",",
  )
}

/// Fragments preserve the placement cell wrapper so `Span` / `At` `Live` blocks match full-page HTML structure.
pub fn live_fragment_keeps_the_cell_test() {
  let text =
    fixture_text(page_path)
    |> string.replace(
      "Fixed(area: \"page\", block: blocks.Article, cell: Flow)",
      "Live(area: \"page\", block: blocks.Article, cell: Span(cols: 2, rows: 1), edge: Bottom)",
    )
    |> string.replace(
      "SubjectHandle, Var, Widget,",
      "SubjectHandle, Var, Widget, Live, Bottom, Span,",
    )
  let #(files, _) = emitted([unit(page_path, text)])
  let loader = text_of(files, "public/src/gen/load/article/arg_slug/page.gleam")
  // Same wrapper appears in both the page helper and the fragment function.
  string.split(loader, "\"grid-column: span 2; grid-row: span 1;\"")
  |> list.length
  |> should.equal(3)
  let assert [_, fragment] = string.split(loader, "fn live_article_view(")
  has(fragment, "\"grid-column: span 2; grid-row: span 1;\"")
}

/// Faces without `Live` omit tokens, sockets, and `<yumemi-live>`.
/// Fragment doors for `Fixed` blocks and pageview skips are tested separately in `yumemi_block_door_test.gleam`.
/// Everything after the first line (the input hash differs with the way the sources were loaded).
fn body_after_hash(text: String) -> String {
  case string.split_once(text, "\n") {
    Ok(#(_, rest)) -> rest
    Error(_) -> text
  }
}

pub fn faces_without_live_have_no_live_machinery_test() {
  let assert Ok(back_units) = source.load("gen/fixtures/article")
  let #(files, notes) = emitted_with(back_units, [])
  let shell = text_of(files, "public/src/gen/shell.mjs")
  string.contains(shell, "yumemi-live") |> should.be_false
  string.contains(shell, "withLiveToken") |> should.be_false
  string.contains(shell, "lives: {") |> should.be_false
  string.contains(
    text_of(files, "public/priv/static/_yumemi/client.mjs"),
    "live_block",
  )
  |> should.be_false
  notes |> should.equal([])
  // Generated shell and gate match the committed fixture.
  let assert Ok(fixture_shell) =
    simplifile.read("gen/fixtures/article/public/src/gen/shell.mjs")
  body_after_hash(shell) |> should.equal(body_after_hash(fixture_shell))
  let assert Ok(fixture_gate) =
    simplifile.read("gen/fixtures/article/public/src/gen/gate.mjs")
  body_after_hash(text_of(files, "public/src/gen/gate.mjs"))
  |> should.equal(body_after_hash(fixture_gate))
}

/// Exit 4 contradictions: `Live` in a layout, block not accepting a service `Out`, write service,
/// service without a root entity, or the same block placed `Live` twice.
pub fn live_contradictions_stop_test() {
  let conflicts = fn(units) {
    let #(_, notes) = emitted(units)
    list.filter(notes, fn(note) { note.class == stop.Conflict }) |> texts
  }
  // Block does not take a service `Out` (`Notice` takes `Nil`).
  let notice =
    conflicts([
      page_with(
        "Fixed(area: \"page\", block: blocks.Article, cell: Flow),\n      Live(area: \"page\", block: blocks.Notice, cell: Flow, edge: Top)",
      ),
    ])
  list.any(notice, fn(line) {
    string.contains(
      line,
      "Live(block: Notice): the Block does not take the Out of a read Service",
    )
  })
  |> should.be_true
  // Service without a root entity (`Feed` uses `widget_list`).
  let feed =
    conflicts([
      page_with(
        "Fixed(area: \"page\", block: blocks.Article, cell: Flow),\n      Live(area: \"page\", block: blocks.Feed, cell: Flow, edge: Anywhere)",
      ),
    ])
  list.any(feed, fn(line) {
    string.contains(
      line,
      "Live(block: Feed): the allow of the Block's Service widget_list has no Entity",
    )
  })
  |> should.be_true
  // Block taking the `Out` of a write service.
  let created =
    unit(
      "blocks/created",
      "import gen/out/article_create\nimport yumemi/front/el\n\npub type In =\n  article_create.Out\n\npub fn view(_it: In) -> el.Element {\n  el.none()\n}\n",
    )
  let write =
    conflicts([
      created,
      page_with(
        "Fixed(area: \"page\", block: blocks.Article, cell: Flow),\n      Live(area: \"page\", block: blocks.Created, cell: Flow, edge: Bottom)",
      ),
    ])
  list.any(write, fn(line) {
    string.contains(
      line,
      "Live(block: Created): the Block's Service article_create is a write",
    )
  })
  |> should.be_true
  // Same block placed `Live` twice.
  let twice =
    conflicts([
      page_with(
        "Live(area: \"page\", block: blocks.Article, cell: Flow, edge: Bottom),\n      Live(area: \"rail\", block: blocks.Article, cell: Flow, edge: Top)",
      ),
    ])
  list.any(twice, fn(line) {
    string.contains(line, "the same Block Article is Live twice")
  })
  |> should.be_true
  // `Live` placed inside a layout.
  let assert Ok(layout_text) =
    simplifile.read(article_fixture() <> "/public/src/layout.gleam")
  let layout =
    unit(
      "layout",
      layout_text
        |> string.replace("Fixed(", "Live(edge: Top, ")
        |> string.replace(
          "import yumemi/front.{",
          "import yumemi/front.{Live, Top, ",
        ),
    )
  let in_layout = conflicts([layout])
  list.any(in_layout, fn(line) {
    string.contains(line, "cannot go in the Layout")
  })
  |> should.be_true
}

/// Public reads (allowing `Anyone`) cannot be `Live` (exit 4) because tokens would leak write timing
/// on the root to unauthenticated users.
pub fn live_on_a_public_read_stops_test() {
  let assert Ok(back_units) = source.load(article_fixture())
  let #(_, notes) = emitted_with(back_units, [live_page("Bottom")])
  list.filter(notes, fn(note) { note.class == stop.Conflict })
  |> texts
  |> should.equal([
    "[exit 4 contradiction] public pages/article/arg_slug/page: Live(block: Article): the allow of the Block's Service article_read has Anyone — its token would let anyone, signed in or not, hear when the root is written, including writes the public may not see; make the read of a Live Block one only the root's parties pass",
  ])
  // Excluded from the `live` table as well.
  live_reads_of(back_units, [live_page("Bottom")]) |> should.equal([])
}

/// Registry `live` read rows include only reads for `Live` blocks on a page's `sp` frame (excluding `Fixed` blocks and rootless services).
pub fn live_reads_are_the_live_blocks_reads_test() {
  let assert Ok(back_units) = source.load(article_fixture())
  let private = replace(back_units, [private_read()])
  live_reads_of(private, []) |> should.equal([])
  live_reads_of(private, [live_page("Bottom")])
  |> should.equal(["article_read"])
  live_reads_of(private, [
    page_with(
      "Live(area: \"page\", block: blocks.Article, cell: Flow, edge: Bottom),\n      Live(area: \"rail\", block: blocks.Feed, cell: Flow, edge: Anywhere)",
    ),
  ])
  |> should.equal(["article_read"])
  // Reads backing `Fixed` blocks are excluded.
  live_reads_of(private, [
    page_with("Fixed(area: \"page\", block: blocks.Article, cell: Flow)"),
  ])
  |> should.equal([])
}

/// `Party` with `NoOwner` on a `Live` block also stops with exit 4 because any authenticated user could observe write timing.
pub fn live_on_any_party_read_stops_test() {
  let assert Ok(back_units) = source.load(article_fixture())
  let assert Ok(text) =
    simplifile.read(article_fixture() <> "/src/service/article_read.gleam")
  let party =
    unit(
      "service/article_read",
      string.replace(
        text,
        public_clause,
        string.replace(public_clause, "allow.Anyone", "allow.Party"),
      ),
    )
  let units = replace(back_units, [party])
  let #(_, notes) = emitted_with(units, [live_page("Bottom")])
  list.filter(notes, fn(note) { note.class == stop.Conflict })
  |> texts
  |> should.equal([
    "[exit 4 contradiction] public pages/article/arg_slug/page: Live(block: Article): the allow of the Block's Service article_read has the clause Party(owner: NoOwner): anyone with a session passes on any row of the root, so a signed-in third party could hear the root's writes — make the owner Self or Via<Entity>Party",
  ])
  live_reads_of(units, [live_page("Bottom")]) |> should.equal([])
}

/// Replace `article_read`'s allow list with `allow` and return conflicts, warnings, and `live_reads`.
/// Parses clauses with `reader/clauses` and swaps only `app.clauses` so arbitrary entity subjects can be tested.
fn allow_notes(allow: String) -> #(List(String), List(String), List(String)) {
  let assert Ok(back_units) = source.load(article_fixture())
  let assert Ok(app) = reader.read(replace(back_units, [private_read()]))
  let read =
    clauses.read([
      unit(
        "service/article_read",
        "pub const service = Service(allow: " <> allow <> ")\n",
      ),
    ])
  let app =
    model.App(
      ..app,
      clauses: list.append(
        list.filter(app.clauses, fn(row) { row.0 != "article_read" }),
        read,
      ),
    )
  let assert Ok(face_units) = source.load(article_fixture() <> "/public")
  let face_units = replace(face_units, [live_page("Top")])
  let assert Ok(front_model) =
    reader_front.read("public", face_units, app.services)
  let package =
    face.Package(
      name: "public",
      path: article_fixture() <> "/public",
      pages: face.UndeclaredPages,
      units: face_units,
    )
  let notes = front_emit.live_notes(app, package, front_model)
  let of = fn(class) {
    list.filter(notes, fn(note) { note.class == class }) |> texts
  }
  #(
    of(stop.Conflict),
    of(stop.Warning),
    front_emit.live_reads(app, front_model),
  )
}

const at =
  "public pages/article/arg_slug/page: Live(block: Article): the allow of the Block's Service article_read"

/// Party-scoped clauses (`owner: Self` or `Via<Entity>Party`) pass cleanly and appear in `live_reads`.
pub fn live_allow_of_parties_passes_test() {
  let sample_chat_read =
    "[
    allow.Clause(
      who: allow.AsMuse,
      at: allow.AnyPhase,
      owner: allow.ViaMuseParty,
    ),
    allow.Clause(who: allow.AsFan, at: allow.AnyPhase, owner: allow.ViaFanParty),
  ]"
  allow_notes(sample_chat_read)
  |> should.equal(#([], [], ["article_read"]))
  allow_notes(
    "[allow.Clause(who: allow.Party, at: allow.AnyPhase, owner: allow.Self)]",
  )
  |> should.equal(#([], [], ["article_read"]))
  allow_notes(
    "[allow.Clause(who: allow.Staff, at: allow.Only([article.Published]), owner: allow.ViaStaffParty)]",
  )
  |> should.equal(#([], [], ["article_read"]))
  // `System` with `NoOwner` cannot be invoked from a browser, so it is allowed.
  allow_notes("[allow.System]") |> should.equal(#([], [], ["article_read"]))
}

/// `Party` with `NoOwner` stops in shorthand, full `Clause`, or phase-filtered forms; `Anyone` stops similarly.
pub fn live_allow_of_anyone_in_the_session_stops_test() {
  let party =
    "[exit 4 contradiction] "
    <> at
    <> " has the clause Party(owner: NoOwner): anyone with a session passes on any row of the root, so a signed-in third party could hear the root's writes — make the owner Self or Via<Entity>Party"
  let anyone =
    "[exit 4 contradiction] "
    <> at
    <> " has Anyone — its token would let anyone, signed in or not, hear when the root is written, including writes the public may not see; make the read of a Live Block one only the root's parties pass"
  allow_notes("[allow.Party]") |> should.equal(#([party], [], []))
  allow_notes("[allow.party]") |> should.equal(#([party], [], []))
  allow_notes(
    "[allow.Clause(who: allow.Party, at: allow.Only([article.Published]), owner: allow.NoOwner)]",
  )
  |> should.equal(#([party], [], []))
  // Even alongside party-scoped clauses, any single `Party` + `NoOwner` clause stops generation.
  allow_notes(
    "[allow.Clause(who: allow.AsFan, at: allow.AnyPhase, owner: allow.ViaFanParty), allow.Party]",
  )
  |> should.equal(#([party], [], []))
  allow_notes("[allow.anyone]") |> should.equal(#([anyone], [], []))
}

/// Unreadable allow clauses (constant refs, spreads, non-list expressions) stop because party restriction cannot be verified.
pub fn live_allow_unread_stops_test() {
  let unread = fn(text) {
    "[exit 4 contradiction] "
    <> at
    <> " has a clause the generator cannot read: "
    <> text
    <> " — it cannot judge whether only the root's parties pass; write the clauses of a Live Block's read allow as literals"
  }
  allow_notes("[party_only]")
  |> should.equal(#([unread("the allow clause party_only")], [], []))
  allow_notes(
    "[allow.Clause(who: allow.AsFan, at: allow.AnyPhase, owner: allow.ViaFanParty), ..other.clauses]",
  )
  |> should.equal(#([unread("a spread (..) in allow")], [], []))
  allow_notes("other.clauses")
  |> should.equal(#([unread("allow is not a List literal")], [], []))
}

/// Entity subject with `NoOwner` emits a warning (exit 0) and remains in `live_reads`, since the generator cannot know whether signup is restricted.
pub fn live_allow_warns_test() {
  let warned = fn(who) {
    "[exit 0 warning] "
    <> at
    <> " has the clause "
    <> who
    <> "(owner: NoOwner): any "
    <> who
    <> " passes on any row of the root; if anyone can sign up as "
    <> who
    <> ", they could hear the root's writes — to limit it to the parties, make the owner Self or Via<Entity>Party"
  }
  allow_notes("[allow.staff]")
  |> should.equal(#([], [warned("Staff")], ["article_read"]))
  allow_notes(
    "[allow.Clause(who: allow.AsFan, at: allow.AnyPhase, owner: allow.NoOwner), allow.Clause(who: allow.AsMuse, at: allow.AnyPhase, owner: allow.ViaMuseParty)]",
  )
  |> should.equal(#([], [warned("AsFan")], ["article_read"]))
}

fn live_reads_of(
  back_units: List(source.Unit),
  face_extra: List(source.Unit),
) -> List(String) {
  let assert Ok(app) = reader.read(back_units)
  let assert Ok(face_units) = source.load(article_fixture() <> "/public")
  let assert Ok(front_model) =
    reader_front.read("public", replace(face_units, face_extra), app.services)
  front_emit.live_reads(app, front_model)
}

/// Warnings (exit 0): keyless list items (`el.each`, `list.map`) containing interactive components or bare `details`,
/// and `edge: Bottom` without `el.fresh`. Silenced when using `el.each_keyed` and `el.fresh`.
pub fn live_warnings_test() {
  // Exclude the `allow.staff` warning tested by `live_allow_warns_test`; check block warnings only.
  let warnings = fn(units) {
    let #(_, notes) = emitted(units)
    list.filter(notes, fn(note) { note.class == stop.Warning })
    |> texts
    |> list.filter(fn(line) { !string.contains(line, " has the clause ") })
  }
  let unkeyed =
    warnings([
      live_page("Bottom"),
      article_block_with(
        fresh_fn
        <> "\npub fn likes(slugs: List(String)) -> el.Element {\n  el.each(slugs, like_row)\n}\n\nfn like_row(slug: String) -> el.Element {\n  like(slug)\n}\n\nfn like(slug: String) -> el.Element {\n  interactive.like_button(article_publish.Args(slug: slug))\n}\n",
      ),
    ])
  list.any(unkeyed, fn(line) {
    string.contains(
      line,
      "Live(block: Article): rows of a keyless list (el.each, list.map) in the Block hold an interactive Component or details",
    )
  })
  |> should.be_true
  // Also checks `list.map` lists and bare `details` without interactive components.
  let state_warning = fn(lines) {
    list.any(lines, fn(line) {
      string.contains(line, "Live(block: Article): rows of a keyless list")
    })
  }
  warnings([
    live_page("Bottom"),
    article_block_with(
      fresh_fn
      <> "\npub fn likes(slugs: List(String)) -> el.Element {\n  el.fragment(list.map(slugs, fn(slug) {\n    interactive.like_button(article_publish.Args(slug: slug))\n  }))\n}\n",
    ),
  ])
  |> state_warning
  |> should.be_true
  warnings([
    live_page("Bottom"),
    article_block_with(
      fresh_fn
      <> "\npub fn reports(slugs: List(String)) -> el.Element {\n  el.each(slugs, report)\n}\n\nfn report(slug: String) -> el.Element {\n  html.details_([], [el.text(slug)])\n}\n",
    ),
  ])
  |> state_warning
  |> should.be_true
  warnings([
    live_page("Bottom"),
    article_block_with(
      fresh_fn
      <> "\npub fn names(slugs: List(String)) -> el.Element {\n  el.fragment(list.map(slugs, fn(slug) { el.text(slug) }))\n}\n",
    ),
  ])
  |> state_warning
  |> should.be_false
  list.any(unkeyed, fn(line) {
    string.contains(line, "but the Block has no el.fresh")
  })
  |> should.be_false
  let keyed =
    warnings([
      live_page("Bottom"),
      article_block_with(
        fresh_fn
        <> "\npub fn likes(slugs: List(String)) -> el.Element {\n  el.each_keyed(slugs, fn(slug) { slug }, fn(slug) {\n    interactive.like_button(article_publish.Args(slug: slug))\n  })\n}\n\npub fn names(slugs: List(String)) -> el.Element {\n  el.each(slugs, fn(slug) { el.text(slug) })\n}\n",
      ),
    ])
  list.any(keyed, fn(line) { string.contains(line, "Live(block: Article)") })
  |> should.be_false
  let no_fresh = warnings([live_page("Bottom")])
  list.any(no_fresh, fn(line) {
    string.contains(
      line,
      "Live(block: Article) has edge: Bottom but the Block has no el.fresh",
    )
  })
  |> should.be_true
  // `edge: Top` does not warn without `el.fresh`.
  warnings([live_page("Top")])
  |> list.any(fn(line) { string.contains(line, "Live(block: Article)") })
  |> should.be_false
}

/// `el.each_keyed` attaches `data-yumemi-key` to element roots (skipping non-elements); `el.fresh` emits a hidden button.
pub fn each_keyed_and_fresh_render_test() {
  el.each_keyed(["a", "b"], fn(item) { "k-" <> item }, fn(item) {
    html.li_([], [el.text(item)])
  })
  |> el.to_string
  |> should.equal(
    "<li data-yumemi-key=\"k-a\">a</li><li data-yumemi-key=\"k-b\">b</li>",
  )
  el.each_keyed(["a"], fn(item) { item }, fn(item) { el.text(item) })
  |> el.to_string
  |> should.equal("a")
  let fresh = el.to_string(el.fresh(css.class([]), [el.text("新着")]))
  string.contains(fresh, " data-yumemi-fresh") |> should.be_true
  string.contains(fresh, " hidden") |> should.be_true
  string.contains(fresh, "type=\"button\"") |> should.be_true
  string.starts_with(fresh, "<button") |> should.be_true
}

/// Playwright browser suite (Chromium and WebKit): two-party IME, `details`, edges, fragment CSS, stale state,
/// gate handling, no-JS fallback, reconnect/expiry/coalescing, `yumemi.block`, clock skew, backoff, error retries,
/// CSS re-insertion, morph safety, URL retention, refresh on open, and jitter.
pub fn live_runtime_in_browsers_test() {
  let out = browser_check()
  string.split(out, "\n")
  |> list.filter(fn(line) { !string.starts_with(line, "ok ") })
  |> should.equal([])
  string.contains(out, "STDERR") |> should.be_false
  string.split(out, "\n")
  |> list.filter(fn(line) { string.starts_with(line, "ok ") })
  |> list.length
  |> should.equal(49)
}

/// Exercises the generated shell's fragment endpoint for a `Live` page in Node.
pub fn generated_shell_serves_the_fragment_test() {
  let out = shell_check()
  string.split(out, "\n")
  |> list.filter(fn(line) { !string.starts_with(line, "ok ") })
  |> should.equal([])
  string.contains(out, "STDERR") |> should.be_false
  string.split(out, "\n")
  |> list.filter(fn(line) { string.starts_with(line, "ok ") })
  |> list.length
  |> should.equal(25)
}
