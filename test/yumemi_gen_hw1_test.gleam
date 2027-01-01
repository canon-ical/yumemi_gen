//// Backend generator tests: reverse arrows, diagnostics for malformed items, `allow` clauses in SQL,
//// `manual_verbs`, and column selection (`q.Pick`). Synthesizes extra units on top of fixtures to verify
//// both the SQL and type layers from the same input.

import glance
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleeunit/should
import yumemi_gen/internal/emit/hash
import yumemi_gen/internal/emit/query
import yumemi_gen/internal/emit/reads
import yumemi_gen/internal/emit/sql
import yumemi_gen/internal/emit/verb
import yumemi_gen/internal/model
import yumemi_gen/internal/reader
import yumemi_gen/internal/source
import yumemi_gen/internal/stop

const article_fixture = "gen/fixtures/article"

const relation_fixture = "gen/fixtures/relation"

const verb_fixture = "gen/fixtures/verb_features"

// ── Helpers ─────────────────────────────────────────────────────────────────

fn unit(path: String, text: String) -> source.Unit {
  let assert Ok(module) = glance.module(text)
  source.Unit(path: path, text: text, module: module)
}

/// Add synthetic units to a fixture's units (replacing any with the same path).
fn units_with(app_dir: String, extra: List(source.Unit)) -> List(source.Unit) {
  let assert Ok(units) = source.load(app_dir)
  let paths = list.map(extra, fn(item) { item.path })
  list.append(
    list.filter(units, fn(item) { !list.contains(paths, item.path) }),
    extra,
  )
}

type Out {
  Out(
    app: model.App,
    files: List(#(String, String)),
    skipped: List(sql.Skipped),
    notes: List(stop.Note),
  )
}

fn generate(units: List(source.Unit)) -> Out {
  let assert Ok(app) = reader.read(units)
  let hashes = hash.of(units)
  let #(sql_files, skipped) = sql.build(app, hashes)
  let files =
    list.flatten([
      sql_files,
      reads.emit(app, hashes),
      query.emit(app, hashes.entities),
    ])
    |> list.map(fn(file) { #(file.path, file.text) })
  Out(
    app: app,
    files: files,
    skipped: skipped,
    notes: list.append(sql.notes(app, hashes), verb.notes(app)),
  )
}

fn file(out: Out, path: String) -> String {
  let assert Ok(#(_, text)) = list.find(out.files, fn(item) { item.0 == path })
  text
}

fn has_file(out: Out, path: String) -> Bool {
  list.any(out.files, fn(item) { item.0 == path })
}

fn note_with(out: Out, text: String) -> stop.Note {
  let assert Ok(note) =
    list.find(out.notes, fn(note) { string.contains(note.text, text) })
  note
}

fn no_note_with(out: Out, text: String) -> Nil {
  list.any(out.notes, fn(note) { string.contains(note.text, text) })
  |> should.be_false
}

/// Service unit for the relation fixture (reading Album / Photo) with the given `Select` constant body.
fn photo_service(name: String, body: String) -> source.Unit {
  unit("service/" <> name, "import entity/photo
import yumemi/effect.{type Effect, Read}
import yumemi/step.{type Start, type Step}
import gen/face.{type Face, Test}
import gen/query as q
import gen/root/" <> name <> ".{type Actor, type Root, type Service, Service}

pub const effect: Effect = Read

pub const faces: List(Face) = [Test]

pub type Args {
  Args(name: String)
}

pub type Out {
  Out
}

pub type Error

pub type P {
  Name
}

" <> body <> "

pub const service: Service(Args, Out, Error) = Service(allow: [], logic: logic)

pub fn logic(_by: Actor, _it: Root, _args: Args) -> Step(Out, Error, Start) {
  step.done(Out)
}
")
}

fn select(
  name: String,
  from: String,
  join: String,
  with: String,
  order: String,
  limit: String,
) -> String {
  "pub const "
  <> name
  <> ": q.Select(P) = "
  <> select_value(from, join, with, order, limit)
}

fn select_value(
  from: String,
  join: String,
  with: String,
  order: String,
  limit: String,
) -> String {
  "q.Select(
  from: q." <> from <> ",
  join: [" <> join <> "],
  where: [],
  group: [],
  having: [],
  agg: [],
  along: [],
  with: [" <> with <> "],
  order: [" <> order <> "],
  limit: " <> limit <> ",
)"
}

// ── 1. Reverse arrows ───────────────────────────────────────────────────────

/// Reverse arrows referenced via `with: [q.AlbumToPhotos]` also appear in the type layer (end of `Arrow` and trailing `List` in reads).
pub fn reverse_arrow_reaches_the_type_layer_test() {
  let out = generate(units_with(relation_fixture, []))
  let found = file(out, "src/gen/query.gleam")
  string.contains(found, "  PhotoToLabels\n  AlbumToPhotos\n}")
  |> should.be_true
  list.map(out.app.reverse_arrows, fn(arrow) {
    #(arrow.name, arrow.from_entity, arrow.prop, arrow.target_entity)
  })
  |> should.equal([#("AlbumToPhotos", "Album", "album", "Photo")])
  // Keep reverse arrows out of the forward `arrows` list (used by join / Has / root arrow reads).
  model.arrow_by_name(out.app.arrows, "AlbumToPhotos") |> should.equal(None)
  let reads_text = file(out, "src/gen/reads/photo_filter.gleam")
  string.contains(reads_text, "List(#(album.Album, List(photo.Photo)))")
  |> should.be_true
  // Same column order as the SQL layer (Album columns followed by photos).
  let sql_text = file(out, "db/queries/photo_filter/album_photos.sql")
  string.contains(sql_text, "SELECT a.*,COALESCE((SELECT jsonb_agg")
  |> should.be_true
}

/// A `with` arrow whose name does not follow `<Parent>To<PluralChild>` emits neither SQL nor type output and stops with exit 4.
pub fn misnamed_reverse_arrow_is_exit_four_on_both_layers_test() {
  let out =
    generate(
      units_with(relation_fixture, [
        photo_service(
          "album_pictures",
          select(
            "pictures",
            "Album",
            "",
            "q.AlbumToPictures",
            "q.Asc(q.AlbumId)",
            "q.NoLimit",
          ),
        ),
      ]),
    )
  let note = note_with(out, "album_pictures/pictures")
  note.class |> should.equal(stop.Conflict)
  string.contains(note.text, "no such reverse arrow for with: AlbumToPictures")
  |> should.be_true
  has_file(out, "db/queries/album_pictures/pictures.sql") |> should.be_false
  string.contains(file(out, "src/gen/query.gleam"), "AlbumToPictures")
  |> should.be_false
  // Previously a single candidate was accepted without checking the name.
  string.contains(
    file(out, "src/gen/reads/album_pictures.gleam"),
    "List(photo.Photo)",
  )
  |> should.be_false
}

// ── 2. Diagnostics for malformed items ──────────────────────────────────────

/// Non-constructor terms (function calls, lowercase variables) are reported with exit 4 instead of silently dropped.
pub fn unreadable_join_and_with_items_are_exit_four_test() {
  let out =
    generate(
      units_with(relation_fixture, [
        photo_service(
          "photo_odd",
          "const extra = q.PhotoToAlbum\n\n"
            <> select(
            "odd",
            "Photo",
            "extra",
            "q.AlbumToPhotos(1)",
            "q.Asc(q.PhotoId)",
            "q.NoLimit",
          ),
        ),
      ]),
    )
  let note = note_with(out, "photo_odd/odd")
  note.class |> should.equal(stop.Conflict)
  string.contains(
    note.text,
    "cannot read the item as an arrow: item 1 of join, item 1 of with",
  )
  |> should.be_true
  has_file(out, "db/queries/photo_odd/odd.sql") |> should.be_false
}

/// Passing a reverse or `Multi` arrow to `join` stops with exit 4 without extending the type-layer tuple.
pub fn join_of_reverse_or_multi_arrow_is_exit_four_test() {
  let out =
    generate(
      units_with(relation_fixture, [
        photo_service(
          "album_join",
          select(
            "reverse",
            "Album",
            "q.AlbumToPhotos",
            "",
            "q.Asc(q.AlbumId)",
            "q.NoLimit",
          )
            <> "\n\n"
            <> select(
            "multi",
            "Photo",
            "q.PhotoToLabels",
            "",
            "q.Asc(q.PhotoId)",
            "q.NoLimit",
          ),
        ),
      ]),
    )
  let reverse = note_with(out, "album_join/reverse")
  reverse.class |> should.equal(stop.Conflict)
  string.contains(
    reverse.text,
    "join cannot take a reverse arrow (use with): AlbumToPhotos",
  )
  |> should.be_true
  let multi = note_with(out, "album_join/multi")
  multi.class |> should.equal(stop.Conflict)
  string.contains(
    multi.text,
    "the join arrow is Multi (it has no column): PhotoToLabels",
  )
  |> should.be_true
  // The type layer applies the same rule and omits unresolvable joins from the tuple.
  let reads_text = file(out, "src/gen/reads/album_join.gleam")
  string.contains(reads_text, "Label") |> should.be_false
}

// ── 3. `allow` clauses ──────────────────────────────────────────────────────

/// Synthetic entity holding references to `Article` and `Staff` (keyed by `party`).
fn memo_entity() -> source.Unit {
  unit(
    "entity/memo",
    "import entity/article.{type Article}
import entity/staff.{type Staff}
import yumemi/er.{type Held}
import gen/types/title.{type Title}

pub type Memo {
  Memo(title: Title, article: Held(Article), staff: Held(Staff))
}

pub fn key(it: Memo) -> Title {
  it.title
}

pub const collection: String = \"memos\"
",
  )
}

fn memo_service(
  name: String,
  allow_module: String,
  clauses: String,
) -> source.Unit {
  from_service(
    name,
    allow_module,
    clauses,
    "Memo",
    "q.Eq(q.MemoTitle, q.Param(Title))",
  )
}

fn from_service(
  name: String,
  allow_module: String,
  clauses: String,
  from: String,
  where: String,
) -> source.Unit {
  unit("service/" <> name, "import entity/article
import entity/memo
import yumemi/effect.{type Effect, Read}
import yumemi/step.{type Start, type Step}
import gen/allow/" <> allow_module <> " as allow
import gen/face.{type Face, Public}
import gen/query as q
import gen/root/" <> name <> ".{type Actor, type Root, type Service, Service}

pub const effect: Effect = Read

pub const faces: List(Face) = [Public]

pub type Args {
  Args(title: String)
}

pub type Out {
  Out
}

pub type Error

pub type P {
  Title
}

pub const items: q.Select(P) = q.Select(
  from: q." <> from <> ",
  join: [],
  where: [" <> where <> "],
  group: [],
  having: [],
  agg: [],
  along: [],
  with: [],
  order: [],
  limit: q.NoLimit,
)

pub const service: Service(Args, Out, Error) = Service(
  allow: [" <> clauses <> "],
  logic: logic,
)

pub fn logic(_by: Actor, _it: Root, _args: Args) -> Step(Out, Error, Start) {
  step.done(Out)
}
")
}

/// For rootless read services, `allow` clauses restricting phase or owner (`Via<Entity>Party`) are emitted into `WHERE`.
/// Entities outside `from` are traversed via nested `EXISTS` over forward arrows. Parameters follow the query's own params.
pub fn allow_clause_filters_phase_and_party_test() {
  let out =
    generate(
      units_with(article_fixture, [
        memo_entity(),
        memo_service(
          "memo_list",
          "article",
          "allow.Clause(who: allow.Anyone, at: allow.Only([article.Published]), owner: allow.ViaStaffParty),
    allow.Clause(who: allow.Anyone, at: allow.AnyPhase, owner: allow.NoOwner)",
        ),
      ]),
    )
  let found = file(out, "db/queries/memo_list/items.sql")
  string.contains(found, "\n-- allow: clauses=$2 party=$3\nSELECT m.*\n")
  |> should.be_true
  string.contains(
    found,
    "WHERE m.title=$1 AND EXISTS(SELECT 1 FROM app.article a WHERE a.slug=m.article_id AND "
      <> "EXISTS(SELECT 1 FROM app.staff s WHERE s.party=m.staff_id AND "
      <> "EXISTS(SELECT 1 FROM jsonb_array_elements($2::jsonb) cl\n"
      <> " WHERE (cl->'phases'='null'::jsonb OR cl->'phases' ? a.phase)\n"
      <> " AND (cl->>'owner'='no_owner' OR (cl->>'owner'='via_staff_party' AND s.party=$3)))))",
  )
  |> should.be_true
  no_note_with(out, "memo_list/")
}

/// Rootless read in the article fixture filters only by `Only([Published])` phase (no party parameter).
pub fn allow_clause_on_the_article_fixture_is_phase_only_test() {
  let out = generate(units_with(article_fixture, []))
  let found = file(out, "db/queries/article_list/items.sql")
  string.contains(found, "-- allow: clauses=$4\n") |> should.be_true
  string.contains(
    found,
    " AND EXISTS(SELECT 1 FROM jsonb_array_elements($4::jsonb) cl\n WHERE (cl->'phases'='null'::jsonb OR cl->'phases' ? a.phase))\nORDER BY",
  )
  |> should.be_true
  string.contains(found, "party") |> should.be_false
}

/// Unrestricted allow clauses (`AnyPhase` / `NoOwner` only) emit no filter.
pub fn allow_without_restriction_adds_nothing_test() {
  let out =
    generate(
      units_with(article_fixture, [
        memo_entity(),
        memo_service(
          "memo_open",
          "article",
          "allow.Clause(who: allow.Anyone, at: allow.AnyPhase, owner: allow.NoOwner)",
        ),
      ]),
    )
  let found = file(out, "db/queries/memo_open/items.sql")
  string.contains(found, "allow") |> should.be_false
  string.contains(found, "jsonb_array_elements") |> should.be_false
}

/// Unplaceable allow clauses stop with exit 4 and emit no SQL: `Self` on a non-subject or unreachable entity,
/// `Only` on a phaseless entity, owner via an entity without a `party` column, or an unreachable entity.
pub fn allow_clause_that_cannot_be_placed_is_exit_four_test() {
  let out =
    generate(
      units_with(article_fixture, [
        memo_entity(),
        memo_service(
          "memo_self",
          "article",
          "allow.Clause(who: allow.Anyone, at: allow.AnyPhase, owner: allow.Self)",
        ),
        from_service(
          "staff_self_far",
          "memo",
          "allow.Clause(who: allow.AsArticle, at: allow.AnyPhase, owner: allow.Self)",
          "Staff",
          "",
        ),
        memo_service(
          "memo_phase",
          "staff",
          "allow.Clause(who: allow.Anyone, at: allow.Only([staff.Active]), owner: allow.NoOwner)",
        ),
        memo_service(
          "memo_party",
          "article",
          "allow.Clause(who: allow.Anyone, at: allow.AnyPhase, owner: allow.ViaCategoryParty)",
        ),
        from_service(
          "staff_far",
          "article",
          "allow.Clause(who: allow.Anyone, at: allow.Only([article.Published]), owner: allow.NoOwner)",
          "Staff",
          "",
        ),
      ]),
    )
  let self_note = note_with(out, "memo_self/items")
  self_note.class |> should.equal(stop.Conflict)
  string.contains(self_note.text, "allow clause owner Self is not a subject")
  |> should.be_true
  let self_far_note = note_with(out, "staff_self_far/items")
  self_far_note.class |> should.equal(stop.Conflict)
  string.contains(
    self_far_note.text,
    "Article of the allow clause cannot be reached from from / join",
  )
  |> should.be_true
  let phase_note = note_with(out, "memo_phase/items")
  phase_note.class |> should.equal(stop.Conflict)
  string.contains(phase_note.text, "but Staff has no phase") |> should.be_true
  let party_note = note_with(out, "memo_party/items")
  party_note.class |> should.equal(stop.Conflict)
  string.contains(party_note.text, "Category has no party column")
  |> should.be_true
  let far_note = note_with(out, "staff_far/items")
  far_note.class |> should.equal(stop.Conflict)
  string.contains(
    far_note.text,
    "Article of the allow clause cannot be reached from from / join",
  )
  |> should.be_true
  ["memo_self", "staff_self_far", "memo_phase", "memo_party", "staff_far"]
  |> list.each(fn(name) {
    has_file(out, "db/queries/" <> name <> "/items.sql") |> should.be_false
  })
}

/// Rooted services (e.g. `article_read`) are skipped because their clauses belong to the root query.
pub fn allow_clause_skips_rooted_services_test() {
  let out =
    generate(
      units_with(article_fixture, [
        memo_entity(),
        unit(
          "service/memo_rooted",
          "import entity/article
import entity/memo
import yumemi/effect.{type Effect, Read}
import yumemi/step.{type Start, type Step}
import gen/allow/article as allow
import gen/face.{type Face, Public}
import gen/query as q
import gen/root/memo_rooted.{type Actor, type Root, type Service, Service}
import gen/types/slug.{type Slug}

pub const effect: Effect = Read

pub const faces: List(Face) = [Public]

pub type Args {
  Args(slug: Slug)
}

pub type Out {
  Out
}

pub type Error

pub type P {
  Title
}

pub const items: q.Select(P) = q.Select(
  from: q.Memo,
  join: [],
  where: [q.Eq(q.MemoTitle, q.Param(Title))],
  group: [],
  having: [],
  agg: [],
  along: [],
  with: [],
  order: [],
  limit: q.NoLimit,
)

pub const service: Service(Args, Out, Error) = Service(
  allow: [allow.Clause(who: allow.Anyone, at: allow.Only([article.Published]), owner: allow.Self)],
  logic: logic,
)

pub fn logic(_by: Actor, _it: Root, _args: Args) -> Step(Out, Error, Start) {
  step.done(Out)
}
",
        ),
      ]),
    )
  let found = file(out, "db/queries/memo_rooted/items.sql")
  string.contains(found, "allow") |> should.be_false
  no_note_with(out, "memo_rooted/items")
}

// ── 4. `manual_verbs` ───────────────────────────────────────────────────────

fn with_entity_constant(
  app_dir: String,
  path: String,
  constant: String,
) -> List(source.Unit) {
  let assert Ok(units) = source.load(app_dir)
  let assert Ok(found) = list.find(units, fn(item) { item.path == path })
  units_with(app_dir, [unit(path, found.text <> "\n" <> constant <> "\n")])
}

/// Hand-written verbs without a generated candidate are silenced via `manual_verbs` and listed in the generated header.
pub fn manual_verbs_are_quiet_and_listed_in_the_header_test() {
  let units =
    with_entity_constant(
      article_fixture,
      "entity/article",
      "pub const manual_verbs: List(String) = [\"rebuild_article_index\"]",
    )
  let assert Ok(app) = reader.read(units)
  let assert Some(article) = model.entity_by_name(app.entities, "Article")
  article.manual_verbs |> should.equal(["rebuild_article_index"])
  verb.notes(app)
  |> list.filter(fn(note) {
    string.contains(note.text, "rebuild_article_index")
  })
  |> should.equal([])
  let assert [generated] = verb.emit(app, hash.of(units))
  string.contains(generated.text, "//// manual: rebuild_article_index\n")
  |> should.be_true
}

/// `manual_verbs` on non-entity modules behaves the same (listed in header, no warning).
pub fn external_manual_verbs_are_quiet_test() {
  let units =
    with_entity_constant(
      verb_fixture,
      "ledger",
      "pub const manual_verbs: List(String) = [\"rollup_ledger\"]",
    )
  let assert Ok(app) = reader.read(units)
  app.manual_verbs |> should.equal([#("ledger", ["rollup_ledger"])])
  verb.notes(app)
  |> list.any(fn(note) { string.contains(note.text, "rollup_ledger") })
  |> should.be_false
  let assert [generated] = verb.emit(app, hash.of(units))
  string.contains(generated.text, "rollup_ledger") |> should.be_true
}

/// A `manual_verbs` entry matching a generated verb stops with exit 4 to catch typos.
pub fn manual_verb_matching_a_candidate_is_exit_four_test() {
  let units =
    with_entity_constant(
      article_fixture,
      "entity/article",
      "pub const manual_verbs: List(String) = [\"pin_article\"]",
    )
  let assert Ok(app) = reader.read(units)
  let assert [note] =
    verb.notes(app)
    |> list.filter(fn(note) { string.contains(note.text, "pin_article") })
  note.class |> should.equal(stop.Conflict)
  string.contains(
    note.text,
    "article: a name in manual_verbs matches a generated verb: pin_article",
  )
  |> should.be_true
}

/// Unmatched entries in `handwritten_verbs` still warn and direct the user to `manual_verbs`.
pub fn handwritten_mismatch_warning_names_manual_verbs_test() {
  let units =
    with_entity_constant(
      article_fixture,
      "entity/article",
      "pub const handwritten_verbs: List(String) = [\"rebuild_article_index\"]",
    )
  let assert Ok(app) = reader.read(units)
  let assert [note] =
    verb.notes(app)
    |> list.filter(fn(note) {
      string.contains(note.text, "rebuild_article_index")
    })
  note.class |> should.equal(stop.Warning)
  string.contains(
    note.text,
    "a name in handwritten_verbs is not a generated verb",
  )
  |> should.be_true
  string.contains(note.text, "in manual_verbs") |> should.be_true
}

// ── 5. Column selection (`q.Pick`) ──────────────────────────────────────────

fn pick(name: String, columns: String, inner: String) -> String {
  "pub const "
  <> name
  <> ": q.Select(P) = q.Pick(columns: ["
  <> columns
  <> "], select: "
  <> inner
  <> ")"
}

/// Returns only the selected columns; the generated `reads` record fields match the SQL `AS` aliases.
pub fn pick_returns_only_the_chosen_columns_test() {
  let out =
    generate(
      units_with(relation_fixture, [
        photo_service(
          "photo_pick",
          pick(
            "captions",
            "q.PhotoId, q.PhotoCaption, q.PhotoOrder, q.AlbumTitle",
            select_value(
              "Photo",
              "q.PhotoToAlbum",
              "",
              "q.Asc(q.PhotoOrder)",
              "q.NoLimit",
            ),
          ),
        ),
      ]),
    )
  let found = file(out, "db/queries/photo_pick/captions.sql")
  string.contains(
    found,
    "SELECT p.id AS id,p.caption AS caption,p.\"order\" AS \"order\",a.title AS album_title\nFROM app.photo p\nJOIN app.album a ON a.id=p.album_id\n",
  )
  |> should.be_true
  string.contains(found, "p.*") |> should.be_false
  string.contains(found, "to_jsonb") |> should.be_false
  let reads_text = file(out, "src/gen/reads/photo_pick.gleam")
  string.contains(
    reads_text,
    "pub type CaptionsRow {\n  CaptionsRow(\n    id: PhotoId,\n    caption: PhotoCaption,\n    order: PhotoOrder,\n    album_title: AlbumTitle,\n  )\n}",
  )
  |> should.be_true
  string.contains(reads_text, "then then: fn(List(CaptionsRow))")
  |> should.be_true
  no_note_with(out, "photo_pick/")
}

/// `Pick` with `with`: child lists become trailing fields matching the SQL `AS` alias; `from`'s key column is required.
pub fn pick_keeps_with_children_as_a_field_test() {
  let out =
    generate(
      units_with(relation_fixture, [
        photo_service(
          "album_pick",
          pick(
            "listed",
            "q.AlbumId, q.AlbumTitle",
            select_value(
              "Album",
              "",
              "q.AlbumToPhotos",
              "q.Asc(q.AlbumTitle)",
              "q.NoLimit",
            ),
          ),
        ),
      ]),
    )
  let found = file(out, "db/queries/album_pick/listed.sql")
  string.contains(
    found,
    "SELECT a.id AS id,a.title AS title,COALESCE((SELECT jsonb_agg(to_jsonb(p) ORDER BY p.\"order\",p.id)",
  )
  |> should.be_true
  string.contains(found, "),'[]'::jsonb) AS photos\n") |> should.be_true
  let reads_text = file(out, "src/gen/reads/album_pick.gleam")
  string.contains(
    reads_text,
    "  ListedRow(\n    id: AlbumId,\n    title: AlbumTitle,\n    photos: List(photo.Photo),\n  )",
  )
  |> should.be_true
}

/// Invalid `Pick` selections stop with exit 4 and emit no SQL.
pub fn pick_that_cannot_be_chosen_is_exit_four_test() {
  let out =
    generate(
      units_with(relation_fixture, [
        photo_service(
          "photo_bad",
          string.join(
            [
              pick("empty", "", select_value("Photo", "", "", "", "q.NoLimit")),
              pick(
                "outside",
                "q.PhotoId, q.AlbumTitle",
                select_value("Photo", "", "", "", "q.NoLimit"),
              ),
              pick(
                "unordered",
                "q.PhotoId",
                select_value(
                  "Photo",
                  "",
                  "",
                  "q.Asc(q.PhotoCaption)",
                  "q.NoLimit",
                ),
              ),
              pick(
                "paged",
                "q.PhotoCaption",
                select_value(
                  "Photo",
                  "",
                  "",
                  "q.Asc(q.PhotoCaption)",
                  "q.Paged(size: q.Num(20), after: q.Param(Name))",
                ),
              ),
              pick(
                "children",
                "q.AlbumTitle",
                select_value("Album", "", "q.AlbumToPhotos", "", "q.NoLimit"),
              ),
              pick(
                "twice",
                "q.PhotoId, q.PhotoId",
                select_value("Photo", "", "", "", "q.NoLimit"),
              ),
            ],
            "\n\n",
          ),
        ),
      ]),
    )
  [
    #("photo_bad/empty", "the column pick is empty"),
    #(
      "photo_bad/outside",
      "the Entity of the column AlbumTitle is in neither from nor join",
    ),
    #(
      "photo_bad/unordered",
      "the column pick drops a column order needs: PhotoCaption",
    ),
    #("photo_bad/paged", "the column pick drops a column keyset needs: PhotoId"),
    #(
      "photo_bad/children",
      "the column pick drops a column with needs: AlbumId",
    ),
    #("photo_bad/twice", "the column pick repeats: PhotoId"),
  ]
  |> list.each(fn(entry) {
    let #(where, text) = entry
    let note = note_with(out, where <> ":")
    note.class |> should.equal(stop.Conflict)
    string.contains(note.text, text) |> should.be_true
  })
  list.filter(out.files, fn(item) {
    string.starts_with(item.0, "db/queries/photo_bad/")
  })
  |> should.equal([])
}

/// Non-breaking: plain `q.Select` queries keep unchanged SQL and `reads` output; `Select` simply gains the `Pick` variant.
pub fn pick_is_non_destructive_for_plain_selects_test() {
  let out = generate(units_with(relation_fixture, []))
  string.contains(
    file(out, "src/gen/query.gleam"),
    "    limit: Limit(p),\n  )\n  Pick(columns: List(Field), select: Select(p))\n}\n",
  )
  |> should.be_true
  out.app.services
  |> list.flat_map(fn(service) { service.queries })
  |> list.all(fn(query) { query.select.columns == None })
  |> should.be_true
  string.contains(
    file(out, "db/queries/photo_filter/related.sql"),
    "SELECT p.*\n",
  )
  |> should.be_true
}

// ── `allow` clauses wrapped in constants or spreads ─────────────────────────

/// Insert a constant declaration immediately before `pub const service`.
fn with_prelude(found: source.Unit, prelude: String) -> source.Unit {
  unit(
    found.path,
    string.replace(
      found.text,
      "pub const service",
      prelude <> "\n\npub const service",
    ),
  )
}

const published_only =
  "allow.Clause(who: allow.Anyone, at: allow.Only([article.Published]), owner: allow.NoOwner)"

/// Wrapping a clause in a module constant must stop with exit 4 and emit no SQL
/// instead of being silently misread as an unrestricted clause.
pub fn allow_clause_wrapped_in_a_constant_is_exit_four_test() {
  let out =
    generate(
      units_with(article_fixture, [
        memo_entity(),
        memo_service("memo_const", "article", "published_only")
          |> with_prelude("const published_only = " <> published_only),
        memo_service("memo_foreign", "article", "shared.published_only"),
        memo_service(
          "memo_call",
          "article",
          "allow.clause_of(article.Published)",
        ),
      ]),
    )
  let note = note_with(out, "memo_const/items")
  note.class |> should.equal(stop.Conflict)
  string.contains(
    note.text,
    "cannot read the allow clause: the allow clause published_only",
  )
  |> should.be_true
  string.contains(
    note_with(out, "memo_foreign/items").text,
    "cannot read the allow clause: the allow clause published_only",
  )
  |> should.be_true
  string.contains(
    note_with(out, "memo_call/items").text,
    "cannot read the allow clause: the allow clause clause_of",
  )
  |> should.be_true
  ["memo_const", "memo_foreign", "memo_call"]
  |> list.each(fn(name) {
    has_file(out, "db/queries/" <> name <> "/items.sql") |> should.be_false
  })
}

/// Spreads in `allow` (`[allow.staff, ..public_clauses]`) or `Only([..])` stop with exit 4 and emit no SQL.
pub fn allow_clause_spread_is_exit_four_test() {
  let out =
    generate(
      units_with(article_fixture, [
        memo_entity(),
        memo_service("memo_spread", "article", "allow.staff, ..public_clauses")
          |> with_prelude("const public_clauses = [" <> published_only <> "]"),
        memo_service(
          "memo_phases",
          "article",
          "allow.Clause(who: allow.Anyone, at: allow.Only([article.Published, ..more]), owner: allow.NoOwner)",
        ),
      ]),
    )
  let note = note_with(out, "memo_spread/items")
  note.class |> should.equal(stop.Conflict)
  string.contains(
    note.text,
    "cannot read the allow clause: a spread (..) in allow",
  )
  |> should.be_true
  string.contains(
    note_with(out, "memo_phases/items").text,
    "cannot read the at of allow: the argument of Only",
  )
  |> should.be_true
  has_file(out, "db/queries/memo_spread/items.sql") |> should.be_false
  has_file(out, "db/queries/memo_phases/items.sql") |> should.be_false
}

/// Shorthand allow forms (uppercase constructors, imported allow constants) continue to be accepted.
pub fn allow_shorthand_is_still_read_test() {
  let out =
    generate(
      units_with(article_fixture, [
        memo_entity(),
        memo_service(
          "memo_short",
          "article",
          "allow.staff, allow.Anyone, Anyone, " <> published_only,
        ),
      ]),
    )
  no_note_with(out, "memo_short/")
  string.contains(
    file(out, "db/queries/memo_short/items.sql"),
    "-- allow: clauses=$2\n",
  )
  |> should.be_true
}

// ── Non-literal `join` / `with` / `where` lists ─────────────────────────────

fn photo_select(name: String, join: String, where: String, with: String) {
  "pub const " <> name <> ": q.Select(P) = q.Select(
  from: q.Album,
  join: " <> join <> ",
  where: " <> where <> ",
  group: [],
  having: [],
  agg: [],
  along: [],
  with: " <> with <> ",
  order: [q.Asc(q.AlbumId)],
  limit: q.NoLimit,
)"
}

/// Constant references, spreads, and unreadable conditions in select lists stop with exit 4 and emit no SQL
/// rather than silently dropping filters or fields.
pub fn non_literal_select_lists_are_exit_four_test() {
  let named = "q.Eq(q.AlbumTitle, q.Param(Name))"
  let out =
    generate(
      units_with(relation_fixture, [
        photo_service(
          "album_loose",
          "const narrow = [q.Eq(q.AlbumTitle, q.Param(Name))]\n\n"
            <> "const one = q.Eq(q.AlbumTitle, q.Param(Name))\n\n"
            <> photo_select("by_const", "[]", "narrow", "[]")
            <> "\n\n"
            <> photo_select(
            "by_spread",
            "[]",
            "[" <> named <> ", ..narrow]",
            "[]",
          )
            <> "\n\n"
            <> photo_select("by_item", "[]", "[one]", "[]")
            <> "\n\n"
            <> photo_select(
            "by_has",
            "[]",
            "[q.Has(q.PhotoToAlbum, narrow)]",
            "[]",
          )
            <> "\n\n"
            <> photo_select("with_const", "[]", "[]", "children")
            <> "\n\n"
            <> photo_select("with_spread", "[]", "[]", "[..children]")
            <> "\n\n"
            <> photo_select("join_const", "joins", "[]", "[]"),
        ),
      ]),
    )
  [
    #("by_const", "cannot read the item: where is not a List literal"),
    #("by_spread", "cannot read the item: a spread (..) in where"),
    #(
      "by_item",
      "cannot read the item: item 1 of where (cannot be read as a condition)",
    ),
    #(
      "by_has",
      "cannot read the item: the conditions of item 1 of where are not a List literal",
    ),
    #("with_const", "cannot read the item: with is not a List literal"),
    #("with_spread", "cannot read the item: a spread (..) in with"),
    #("join_const", "cannot read the item: join is not a List literal"),
  ]
  |> list.each(fn(pair) {
    let note = note_with(out, "album_loose/" <> pair.0)
    note.class |> should.equal(stop.Conflict)
    string.contains(note.text, pair.1) |> should.be_true
    has_file(out, "db/queries/album_loose/" <> pair.0 <> ".sql")
    |> should.be_false
  })
}

// ── 1-to-1 parity between framework `Select` and generated `Select` ─────────

/// Return variant names and field labels (using `"_"` for unlabelled fields).
fn variants_of(
  module: glance.Module,
  name: String,
) -> List(#(String, List(String))) {
  let assert Ok(found) =
    list.find(module.custom_types, fn(definition) {
      definition.definition.name == name
    })
  list.map(found.definition.variants, fn(variant) {
    #(
      variant.name,
      list.map(variant.fields, fn(field) {
        case field {
          glance.LabelledVariantField(label: label, ..) -> label
          glance.UnlabelledVariantField(..) -> "_"
        }
      }),
    )
  })
}

@external(javascript, "./yumemi_fixture_deps.mjs", "yumemiSource")
fn yumemi_source(file: String) -> String

/// Variant names and labels in `yumemi/query.gleam` match `src/gen/query.gleam` 1-to-1
/// (for `Operand`, the generated module is a superset adding `PhaseOf` / `KeyOf`).
pub fn framework_query_is_one_to_one_with_the_generated_query_test() {
  let framework_text = yumemi_source("src/yumemi/query.gleam")
  let assert Ok(framework) = glance.module(framework_text)
  let out = generate(units_with(relation_fixture, []))
  let assert Ok(generated) = glance.module(file(out, "src/gen/query.gleam"))
  [
    "Cond", "Agg", "CondAgg", "Unit", "Group", "Order", "Along", "Limit",
    "Select",
  ]
  |> list.each(fn(name) {
    variants_of(generated, name) |> should.equal(variants_of(framework, name))
  })
  variants_of(framework, "Select")
  |> should.equal([
    #("Select", [
      "from", "join", "where", "group", "having", "agg", "along", "with",
      "order", "limit",
    ]),
    #("Pick", ["columns", "select"]),
  ])
  let generated_operands = variants_of(generated, "Operand")
  variants_of(framework, "Operand")
  |> list.all(fn(variant) { list.contains(generated_operands, variant) })
  |> should.be_true
}

// ── Applying `Pick` to `with` children ──────────────────────────────────────

/// Selecting columns from a `with` child emits `jsonb_build_object` for just those columns and a child row record in `reads`;
/// omitting child columns keeps `to_jsonb` (all columns).
pub fn pick_reaches_with_children_test() {
  let out =
    generate(
      units_with(relation_fixture, [
        photo_service(
          "album_thin",
          pick(
            "listed",
            "q.AlbumId, q.AlbumTitle, q.PhotoCaption, q.PhotoOrder",
            select_value(
              "Album",
              "",
              "q.AlbumToPhotos",
              "q.Asc(q.AlbumTitle)",
              "q.NoLimit",
            ),
          ),
        ),
      ]),
    )
  let found = file(out, "db/queries/album_thin/listed.sql")
  string.contains(
    found,
    "SELECT a.id AS id,a.title AS title,COALESCE((SELECT jsonb_agg(jsonb_build_object('caption',p.caption,'order',p.\"order\") ORDER BY p.\"order\",p.id)\nFROM app.photo p\nWHERE p.album_id=a.id),'[]'::jsonb) AS photos\n",
  )
  |> should.be_true
  string.contains(found, "to_jsonb") |> should.be_false
  let reads_text = file(out, "src/gen/reads/album_thin.gleam")
  string.contains(
    reads_text,
    "  ListedRow(\n    id: AlbumId,\n    title: AlbumTitle,\n    photos: List(ListedPhotosRow),\n  )",
  )
  |> should.be_true
  string.contains(
    reads_text,
    "pub type ListedPhotosRow {\n  ListedPhotosRow(\n    caption: PhotoCaption,\n    order: PhotoOrder,\n  )\n}",
  )
  |> should.be_true
  no_note_with(out, "album_thin/")
}

/// Invalid child column picks stop with exit 4 and emit no SQL (ambiguous ownership or column absent from from/join/with).
pub fn pick_of_child_columns_that_cannot_be_chosen_is_exit_four_test() {
  let out =
    generate(
      units_with(relation_fixture, [
        photo_service(
          "album_odd",
          string.join(
            [
              pick(
                "twice",
                "q.AlbumId, q.PhotoCaption",
                select_value(
                  "Album",
                  "",
                  "q.AlbumToPhotos, q.AlbumToPhotos",
                  "",
                  "q.NoLimit",
                ),
              ),
              pick(
                "stray",
                "q.AlbumId, q.ShelfName",
                select_value("Album", "", "q.AlbumToPhotos", "", "q.NoLimit"),
              ),
            ],
            "\n\n",
          ),
        ),
      ]),
    )
  string.contains(
    note_with(out, "album_odd/stray:").text,
    "the Entity of the column ShelfName is in neither from nor join (not in a with child either)",
  )
  |> should.be_true
  string.contains(
    note_with(out, "album_odd/twice:").text,
    "the Entity of the picked column PhotoCaption is both in from / join and a with child (or in two with children)",
  )
  |> should.be_true
  has_file(out, "db/queries/album_odd/stray.sql") |> should.be_false
  has_file(out, "db/queries/album_odd/twice.sql") |> should.be_false
}

/// When owner is `Self` and `As<X>` differs from the allow entity, add a `subject=$K` parameter
/// and compare it against `X`'s key column. Covers both same-entity allow modules and other-entity allow modules.
pub fn allow_clause_self_on_another_entity_uses_the_subject_key_hole_test() {
  let out =
    generate(
      units_with(article_fixture, [
        memo_entity(),
        memo_service(
          "memo_self",
          "memo",
          "allow.Clause(who: allow.AsStaff, at: allow.AnyPhase, owner: allow.Self)",
        ),
        memo_service(
          "memo_self_article",
          "article",
          "allow.Clause(who: allow.AsStaff, at: allow.AnyPhase, owner: allow.Self)",
        ),
      ]),
    )
  ["memo_self", "memo_self_article"]
  |> list.each(fn(name) {
    let found = file(out, "db/queries/" <> name <> "/items.sql")
    string.contains(found, "-- allow: clauses=$2 subject=$3") |> should.be_true
    string.contains(found, "->>'owner'='self' AND ") |> should.be_true
    string.contains(found, "=$3)") |> should.be_true
    no_note_with(out, name <> "/items")
  })
}

/// When owner is `Self` and `As<X>` matches the allow entity itself, `Self` restricts the actor rather than rows,
/// so no row filter or parameter contract is added.
pub fn allow_clause_self_on_the_subject_entity_leaves_rows_open_test() {
  let out =
    generate(
      units_with(article_fixture, [
        memo_entity(),
        memo_service(
          "memo_self",
          "staff",
          "allow.Clause(who: allow.AsStaff, at: allow.AnyPhase, owner: allow.Self)",
        ),
      ]),
    )
  let found = file(out, "db/queries/memo_self/items.sql")
  string.contains(found, "-- allow:") |> should.be_false
  string.contains(found, "->>'owner'") |> should.be_false
  no_note_with(out, "memo_self/items")
}
