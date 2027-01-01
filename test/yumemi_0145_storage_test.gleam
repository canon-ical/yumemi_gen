//// `server.storage` declarations: `InSchema` (place an Entity table in a non-`app` schema) and
//// `Derived` (a Property with no table column). Apps without declarations have unchanged output
//// (full fixture diff against 0.14.4 is verified separately). These tests cover declared apps and validation rules.

import glance
import gleam/list
import gleam/result
import gleam/string
import gleeunit/should
import yumemi_gen/internal/emit/draft
import yumemi_gen/internal/emit/hash
import yumemi_gen/internal/emit/sql
import yumemi_gen/internal/emit/verb
import yumemi_gen/internal/reader
import yumemi_gen/internal/reader/server as server_reader
import yumemi_gen/internal/source

const article_fixture = "gen/fixtures/article"

fn unit(path: String, text: String) -> source.Unit {
  let assert Ok(module) = glance.module(text)
  source.Unit(path: path, text: text, module: module)
}

/// Replace the article fixture's `server` storage declarations (`[]` means none).
fn storage_units(storage: String) -> List(source.Unit) {
  let assert Ok(units) = source.load(article_fixture)
  list.append(list.filter(units, fn(item) { item.path != "server" }), [
    unit(
      "server",
      "import yumemi/server.{Array, Column, Derived, InSchema, Split, Text}\n\n"
        <> "pub const storage: List(server.Storage) = "
        <> storage
        <> "\n",
    ),
  ])
}

/// All verb SQL and generated read SQL as `(path, body)` pairs.
fn sql_files(units: List(source.Unit)) -> List(#(String, String)) {
  let assert Ok(app) = reader.read(units)
  list.append(verb.sql(app, hash.of(units)), sql.emit(app, hash.of(units)))
  |> list.map(fn(file) { #(file.path, file.text) })
}

fn file(files: List(#(String, String)), path: String) -> String {
  let assert Ok(#(_, text)) = list.find(files, fn(item) { item.0 == path })
  text
}

fn notes_of(units: List(source.Unit)) -> List(String) {
  let assert Ok(app) = reader.read(units)
  server_reader.notes(app) |> list.map(fn(note) { note.text })
}

fn has_note(notes: List(String), text: String) -> Bool {
  list.any(notes, fn(note) { string.contains(note, text) })
}

// ── InSchema ────────────────────────────────────────────────────────────────

/// `InSchema` emits the Entity table as `<schema>.<table>`. The only SQL diff is `app.category` -> `public.category`;
/// all other Entity SQL and the set of emitted files are unchanged.
pub fn in_schema_moves_only_the_table_name_test() {
  let plain = sql_files(storage_units("[]"))
  let moved =
    sql_files(storage_units(
      "[InSchema(entity: \"category\", schema: \"public\")]",
    ))
  notes_of(storage_units("[InSchema(entity: \"category\", schema: \"public\")]"))
  |> should.equal([])
  list.map(moved, fn(item) { item.0 })
  |> should.equal(list.map(plain, fn(item) { item.0 }))
  list.each(plain, fn(item) {
    file(moved, item.0)
    |> should.equal(string.replace(item.1, "app.category", "public.category"))
  })
  // Confirm the diff is non-empty (category verbs reference the table name)
  let create = file(moved, "db/queries/verb/create_category.sql")
  string.contains(create, "INSERT INTO public.category(") |> should.be_true
  list.any(moved, fn(item) { string.contains(item.1, "app.category") })
  |> should.be_false
}

/// Apps without declarations keep `app` (whether storage is empty or holds other mappings).
pub fn without_in_schema_the_table_stays_in_app_test() {
  let files =
    sql_files(storage_units(
      "[Column(entity: \"article\", property: \"title\", column: \"headline\")]",
    ))
  file(files, "db/queries/verb/create_article.sql")
  |> string.contains("INSERT INTO app.article(")
  |> should.be_true
  file(files, "db/queries/verb/create_category.sql")
  |> string.contains("INSERT INTO app.category(")
  |> should.be_true
}

/// Schema names must be plain SQL identifiers; reject `framework` and duplicate entries on the same Entity (`InObject` may combine).
pub fn in_schema_stops_test() {
  let notes =
    notes_of(storage_units(
      "[InSchema(entity: \"article\", schema: \"Public\"), InSchema(entity: \"category\", schema: \"framework\"), InSchema(entity: \"staff\", schema: \"a\"), InSchema(entity: \"staff\", schema: \"b\"), InSchema(entity: \"tag\", schema: \"public\"), InSchema(entity: \"ghost\", schema: \"public\")]",
    ))
  [
    "storage article: the InSchema schema is not a plain SQL identifier: Public",
    "storage category: InSchema schema framework belongs to the framework",
    "storage staff has more than one InSchema",
    "storage: no such Entity: ghost",
  ]
  |> list.each(fn(text) { has_note(notes, text) |> should.be_true })
  list.length(notes) |> should.equal(4)
}

// ── Derived ─────────────────────────────────────────────────────────────────

/// A `Derived` Property is omitted from create columns/values, RETURNING, update verbs, Draft/Created, and the runtime table.
/// Parameter count decreases by one; all other columns are unchanged.
pub fn derived_leaves_the_verbs_test() {
  let declared =
    storage_units("[Derived(entity: \"article\", property: \"body\")]")
  notes_of(declared) |> should.equal([])
  let plain = sql_files(storage_units("[]"))
  let derived = sql_files(declared)
  let before = file(plain, "db/queries/verb/create_article.sql")
  let create = file(derived, "db/queries/verb/create_article.sql")
  string.contains(before, "body") |> should.be_true
  string.contains(create, "body") |> should.be_false
  string.split(create, "$")
  |> list.length
  |> should.equal(list.length(string.split(before, "$")) - 1)
  list.any(plain, fn(item) {
    item.0 == "db/queries/verb/update_article_body.sql"
  })
  |> should.be_true
  list.any(derived, fn(item) { string.contains(item.0, "article_body") })
  |> should.be_false
  // No `body` column remains in other verb SQL (put, create_many, etc.). `'{body}'` in the idempotency log
  // is the recorded response body (not a column) and is ignored.
  list.filter(derived, fn(item) {
    string.starts_with(item.0, "db/queries/verb/")
    && !string.ends_with(item.0, "_idempotency_order.sql")
  })
  |> list.any(fn(item) { string.contains(item.1, "body") })
  |> should.be_false
  let assert Ok(app) = reader.read(declared)
  let assert Ok(article) =
    draft.emit(app, hash.of(declared))
    |> list.find(fn(file) { file.path == "src/gen/draft/article.gleam" })
  string.contains(article.text, "body") |> should.be_false
  string.contains(article.text, "title:") |> should.be_true
  let runtime =
    verb.runtime_table(app)
    |> list.map(fn(row) { row.1 })
    |> string.join("\n")
  string.contains(runtime, "'body'") |> should.be_false
  let assert Ok(code) =
    list.find(verb.emit(app, hash.of(declared)), fn(file) {
      file.path == "src/gen/verb.gleam"
    })
  string.contains(code.text, "update_article_body") |> should.be_false
}

/// Generated reads that return a whole row (`t.*`) of a `Derived` Entity fail with exit 4 naming the property instead of emitting SQL.
/// Apps without declarations emit the read as usual.
pub fn derived_stops_whole_row_reads_test() {
  let plain = storage_units("[]")
  let declared =
    storage_units("[Derived(entity: \"article\", property: \"body\")]")
  let assert Ok(plain_app) = reader.read(plain)
  let assert Ok(app) = reader.read(declared)
  let plain_paths = sql_files(plain) |> list.map(fn(item) { item.0 })
  list.contains(plain_paths, "db/queries/article_list/items.sql")
  |> should.be_true
  sql.notes(plain_app, hash.of(plain))
  |> list.any(fn(note) { string.contains(note.text, "Derived") })
  |> should.be_false
  let paths = sql_files(declared) |> list.map(fn(item) { item.0 })
  list.contains(paths, "db/queries/article_list/items.sql") |> should.be_false
  // Aggregates that do not return whole rows (`counts`) still emit
  list.contains(paths, "db/queries/article_list/counts.sql") |> should.be_true
  sql.notes(app, hash.of(declared))
  |> list.any(fn(note) {
    string.contains(note.text, "article_list/items")
    && string.contains(
      note.text,
      "Article: a generated read cannot hand its rows — the Derived Properties (body) are not table columns",
    )
  })
  |> should.be_true
}

/// Properties written by verbs, required as table columns, or mapped with column rules cannot be `Derived`.
pub fn derived_stops_test() {
  let notes =
    notes_of(storage_units(
      "[Derived(entity: \"article\", property: \"title\"), Derived(entity: \"article\", property: \"slug\"), Derived(entity: \"article\", property: \"category\"), Derived(entity: \"article\", property: \"order\"), Derived(entity: \"article\", property: \"version\"), Derived(entity: \"article\", property: \"body\"), Column(entity: \"article\", property: \"body\", column: \"b\"), Derived(entity: \"tag\", property: \"name\"), Derived(entity: \"article\", property: \"nope\")]",
    ))
  [
    "storage article Derived title is written by verb Update pin",
    "storage article Derived title is written by verb DeleteWhere",
    "storage article Derived slug is a key",
    "storage article Derived category is a relation Property",
    "storage article Derived category is a put key",
    "storage article Derived category is an ordering (OrderedBy) column",
    "storage article Derived order is a put key",
    "storage article Derived order is an ordering (OrderedBy) column",
    "storage article Derived version is a column the verb writes",
    "storage article Derived body overlaps Column / Text / Split / Array / Derived",
    "storage tag Derived name is a key",
    "storage article: no such Property: nope",
  ]
  |> list.each(fn(text) { has_note(notes, text) |> should.be_true })
  list.length(notes) |> should.equal(12)
}

/// Check two places that write column names without going through `column`: `party` in allow owners and `order` in `with` children.
/// Under `Derived`, fail with exit 4 without emitting SQL; without declarations, keep existing SQL.
fn read_service(
  name: String,
  face: String,
  allow: String,
  select: String,
) -> source.Unit {
  let allow_import = case allow {
    "" -> ""
    _ -> "import gen/allow/article as allow\n"
  }
  unit("service/" <> name, "import yumemi/effect.{type Effect, Read}
import yumemi/step.{type Start, type Step}
" <> allow_import <> "import gen/face.{type Face, " <> face <> "}
import gen/query as q
import gen/root/" <> name <> ".{type Actor, type Root, type Service, Service}

pub const effect: Effect = Read

pub const faces: List(Face) = [" <> face <> "]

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

pub const items: q.Select(P) = " <> select <> "

pub const service: Service(Args, Out, Error) = Service(allow: [" <> allow <> "], logic: logic)

pub fn logic(_by: Actor, _it: Root, _args: Args) -> Step(Out, Error, Start) {
  step.done(Out)
}
")
}

fn with_storage(
  app_dir: String,
  extra: List(source.Unit),
  storage: String,
) -> List(source.Unit) {
  let assert Ok(units) = source.load(app_dir)
  let paths = ["server", ..list.map(extra, fn(item) { item.path })]
  list.flatten([
    list.filter(units, fn(item) { !list.contains(paths, item.path) }),
    extra,
    [
      unit(
        "server",
        "import yumemi/server.{Derived}\n\npub const storage: List(server.Storage) = "
          <> storage
          <> "\n",
      ),
    ],
  ])
}

fn read_sql(units: List(source.Unit), path: String) -> Result(String, Nil) {
  let assert Ok(app) = reader.read(units)
  sql.emit(app, hash.of(units))
  |> list.find(fn(file) { file.path == path })
  |> result.map(fn(file) { file.text })
}

fn sql_note(units: List(source.Unit), text: String) -> Bool {
  let assert Ok(app) = reader.read(units)
  sql.notes(app, hash.of(units))
  |> list.any(fn(note) { string.contains(note.text, text) })
}

pub fn derived_party_stops_the_allow_owner_test() {
  let memo =
    unit(
      "entity/memo",
      "import yumemi/party.{type PartyId}
import gen/types/title.{type Title}

pub type Memo {
  Memo(title: Title, party: PartyId)
}

pub fn key(it: Memo) -> Title {
  it.title
}

pub const collection: String = \"memos\"
",
    )
  // Allow clause of an aggregate (which does not go through `whole_rows`) references `m.party`
  let service =
    read_service(
      "memo_count",
      "Public",
      "allow.Clause(who: allow.Anyone, at: allow.AnyPhase, owner: allow.ViaMemoParty)",
      "q.Select(from: q.Memo, join: [], where: [], group: [], having: [], agg: [q.Count], along: [], with: [], order: [], limit: q.NoLimit)",
    )
  let plain = with_storage(article_fixture, [memo, service], "[]")
  let assert Ok(text) = read_sql(plain, "db/queries/memo_count/items.sql")
  string.contains(text, "m.party=$") |> should.be_true
  let declared =
    with_storage(
      article_fixture,
      [memo, service],
      "[Derived(entity: \"memo\", property: \"party\")]",
    )
  notes_of(declared) |> should.equal([])
  read_sql(declared, "db/queries/memo_count/items.sql") |> should.be_error
  sql_note(
    declared,
    "the party of Memo for the allow clause owner ViaMemoParty is Derived (a Property without a table column)",
  )
  |> should.be_true
}

pub fn derived_order_stops_the_with_child_order_test() {
  let assert Ok(units) = source.load("gen/fixtures/relation")
  let assert Ok(photo) =
    list.find(units, fn(item) { item.path == "entity/photo" })
  // Photo without `OrderedBy(order)` because ordering columns cannot be `Derived`
  let assert [head, ..] = string.split(photo.text, "\n/// 順序列は値域つき")
  let photo = unit("entity/photo", head <> "\n")
  // `with` selecting child columns (`jsonb_build_object` instead of `to_jsonb(p)`), bypassing `whole_rows`
  let service =
    read_service(
      "album_pick",
      "Test",
      "",
      "q.Pick(columns: [q.AlbumId, q.AlbumTitle, q.PhotoCaption], select: q.Select(from: q.Album, join: [], where: [], group: [], having: [], agg: [], along: [], with: [q.AlbumToPhotos], order: [q.Asc(q.AlbumTitle)], limit: q.NoLimit))",
    )
  let plain = with_storage("gen/fixtures/relation", [photo, service], "[]")
  let assert Ok(text) = read_sql(plain, "db/queries/album_pick/items.sql")
  string.contains(
    text,
    "jsonb_build_object('caption',p.caption) ORDER BY p.\"order\",p.id",
  )
  |> should.be_true
  let declared =
    with_storage(
      "gen/fixtures/relation",
      [photo, service],
      "[Derived(entity: \"photo\", property: \"order\")]",
    )
  notes_of(declared) |> should.equal([])
  read_sql(declared, "db/queries/album_pick/items.sql") |> should.be_error
  sql_note(
    declared,
    "the order of the with child Photo is Derived (a Property without a table column)",
  )
  |> should.be_true
}

/// Reject combining `Derived` with `Split` / `Text` / `Array`, and reject duplicate `Derived` entries.
pub fn derived_overlaps_stop_test() {
  let notes =
    notes_of(storage_units(
      "[Derived(entity: \"article\", property: \"body\"), Text(entity: \"article\", property: \"body\", values: []), Derived(entity: \"staff\", property: \"name\"), Derived(entity: \"staff\", property: \"name\")]",
    ))
  has_note(
    notes,
    "storage article Derived body overlaps Column / Text / Split / Array / Derived",
  )
  |> should.be_true
  has_note(
    notes,
    "storage staff Derived name overlaps Column / Text / Split / Array / Derived",
  )
  |> should.be_true
}
