//// Generated row decoders for tuple-returning reads (`Read` in `server.reads`, returning `#(...)`),
//// article 68 validation, non-NULL enforcement on required columns, diagnostics for app types sharing an Entity name,
//// and SELECT column-name parsing. Generation, build, and fake requests run in `yumemi_016_b1c_check.mjs` (one ok/NG per line).
//// Rejection cases copy `gen/fixtures/typed_tuple` to `build/b1c/<case>/`, tweak one declaration or SQL query,
//// and assert the generator notes.

import gleam/list
import gleam/string
import gleeunit/should
import simplifile
import yumemi_gen
import yumemi_gen/internal/emit/typed_read.{Named, Unnamed}
import yumemi_gen/internal/stop.{type Note}

@external(javascript, "./yumemi_016_b1c_test_ffi.mjs", "b1c_check")
fn b1c_check() -> String

fn lines_with(prefix: String) -> List(String) {
  b1c_check()
  |> string.split("\n")
  |> list.filter(fn(line) {
    string.starts_with(string.drop_start(line, 3), prefix)
    || string.starts_with(line, "NG exit")
  })
}

fn all_ok(lines: List(String), count: Int) {
  list.filter(lines, fn(line) { !string.starts_with(line, "ok ") })
  |> should.equal([])
  list.length(lines) |> should.equal(count)
}

pub fn generated_mouths_and_rows_test() {
  all_ok(lines_with("generate: ") |> list.append(lines_with("build: ")), 5)
}

pub fn requests_copy_tuples_by_position_test() {
  all_ok(lines_with("request: "), 7)
}

pub fn none_single_and_columns_test() {
  all_ok(
    lines_with("none: ")
      |> list.append(lines_with("single: "))
      |> list.append(lines_with("columns: ")),
    3,
  )
}

/// NULL in a non-Option tuple field or list element returns 503 naming its position; NULL in an Option field becomes None.
pub fn nulls_fail_naming_the_position_test() {
  all_ok(lines_with("null: "), 6)
}

// -- Article 68 ----------------------------------------------------------------

const base = "build/b1c"

const server_head =
  "import yumemi/server\n\npub const reads: List(server.ManualRead) = [\n"

const server_tail =
  "\n]\n\npub const storage: List(server.Storage) = [server.Column(entity: \"note\", property: \"body\", column: \"body_text\")]\n\npub const hooks: List(server.Hook) = [server.Hook(name: \"encode_note_id\", module: \"hooks\")]\n\npub const roots: List(server.RootShape) = [server.Rootless(service: \"note_pairs\")]\n"

fn put(path: String, text: String) -> Nil {
  let parts = string.split(path, "/")
  let dir = list.take(parts, list.length(parts) - 1) |> string.join("/")
  let assert Ok(_) = simplifile.create_directory_all(dir)
  let assert Ok(_) = simplifile.write(path, text)
  Nil
}

/// Copies `gen/fixtures/typed_tuple`, writes `files` (path, content), runs codegen, and returns notes.
fn generate(name: String, files: List(#(String, String))) -> List(Note) {
  let dir = base <> "/" <> name
  let _ = simplifile.delete(dir)
  let assert Ok(_) = simplifile.create_directory_all(base)
  let assert Ok(_) = simplifile.copy_directory("gen/fixtures/typed_tuple", dir)
  list.each(files, fn(file) { put(dir <> "/" <> file.0, file.1) })
  let assert Ok(#(_, notes)) = yumemi_gen.generate(dir)
  notes
}

fn reads(rows: List(String)) -> #(String, String) {
  #("src/server.gleam", server_head <> string.join(rows, ",\n") <> server_tail)
}

fn row(query: String, returns: String, imports: String) -> String {
  "  server.Read(service: \"note_pairs\", query: \""
  <> query
  <> "\", args: [], returns: \""
  <> returns
  <> "\", imports: ["
  <> imports
  <> "])"
}

fn sql(query: String, text: String) -> #(String, String) {
  #("db/queries/note_pairs/" <> query <> ".sql", text)
}

fn clause(notes: List(Note), number: String) -> List(String) {
  notes
  |> list.filter(fn(note) { string.contains(note.text, article(number)) })
  |> list.map(fn(note) { stop.line(note) })
}

fn waiting(notes: List(Note)) -> List(String) {
  notes
  |> list.filter(fn(note) { string.contains(note.text, "0.16.0 flight B1") })
  |> list.map(fn(note) { stop.line(note) })
}

const c68 = "[exit 4 contradiction] server.gleam: "

fn label(query: String) -> String {
  "reads Read(service: \"note_pairs\", query: \"" <> query <> "\")"
}

fn back(query: String, returns: String, imports: String) -> String {
  "move the mapping to ★ with a one-line rewrite: server.ManualRead(service: \"note_pairs\", query: \""
  <> query
  <> "\", args: [], returns: \""
  <> returns
  <> "\", imports: ["
  <> imports
  <> "], hook: \"read_note_pairs_"
  <> query
  <> "\") (add Hook(name: \"read_note_pairs_"
  <> query
  <> "\", …) to hooks and write it in ★)"
}

pub fn fixture_passes_test() {
  let notes = generate("pass", [])
  clause(notes, "68") |> should.equal([])
  waiting(notes) |> should.equal([])
  stop.worst(notes) |> should.equal(0)
}

const odd_module =
  "//// 写せない欄の組
import gen/types/note_id.{type NoteId}

pub type Inner {
  Inner(a: Int)
}

pub type Kind {
  Small
  Big
}

pub type Rows =
  List(#(Int, Int))

pub type Nested =
  #(Int, #(Int, Int))
"

/// Nested tuples, records, sums, Entities, or doubly wrapped fields exit 4 naming the position/reason and suggest `ManualRead`.
pub fn unwritable_elements_test() {
  let returns =
    "List(#(Int, #(Int, Int), odd.Inner, odd.Kind, Note, List(List(Int)), gone.Thing))"
  let imports = "\"odd\", \"entity/note.{type Note}\""
  let notes =
    generate("elements", [
      #("src/odd.gleam", odd_module),
      reads([row("bad", returns, imports)]),
      sql("bad", "SELECT 1 AS a, 2 AS b;\n"),
    ])
  let element = fn(at, type_, reason) {
    c68
    <> label("bad")
    <> ": in returns, the type "
    <> type_
    <> " of tuple field "
    <> at
    <> " cannot be mapped: "
    <> reason
    <> " (mapped are value types, yumemi time and party, Key(<Entity>), and their Option(…), List(…) and Option(List(…)); nested tuples, records, sums and Entities are not) (article 68) — "
    <> back("bad", returns, "\"odd\", \"entity/note.{type Note}\"")
  }
  clause(notes, "68")
  |> should.equal([
    element("2", "#(Int, Int)", "a nested tuple"),
    element("3", "odd.Inner", "a nested record"),
    element("4", "odd.Kind", "Kind is a sum with 2 or more constructors"),
    element(
      "5",
      "Note",
      "an alias or field that wraps Entity Note cannot be mapped (write an Entity as e.E in returns)",
    ),
    element(
      "6",
      "List(List(Int))",
      "wrappers go up to Option(…), List(…) and Option(List(…))",
    ),
    element(
      "7",
      "gone.Thing",
      "the module of type gone.Thing is not in imports",
    ),
  ])
  stop.worst(notes) |> should.equal(4)
}

/// Aliased tuples that are wrapped (`Rows = List(#(...))`) or nested (`Nested`) exit 4.
pub fn aliased_tuples_test() {
  let notes =
    generate("aliased", [
      #("src/odd.gleam", odd_module),
      reads([
        row("rows", "odd.Rows", "\"odd\""),
        row("nested", "Option(odd.Nested)", "\"odd\""),
      ]),
      sql("rows", "SELECT 1 AS a, 2 AS b;\n"),
      sql("nested", "SELECT 1 AS a, 2 AS b;\n"),
    ])
  clause(notes, "68")
  |> should.equal([
    c68
      <> label("rows")
      <> ": returns \"odd.Rows\" cannot be mapped from its type: tuple #(Int, Int) inside a wrapper cannot be mapped (a tuple goes only inside an outer List(…) or Option(…)) (article 68) — "
      <> back("rows", "odd.Rows", "\"odd\""),
    c68
      <> label("nested")
      <> ": in returns, the type #(Int, Int) of tuple field 2 cannot be mapped: a nested tuple (mapped are value types, yumemi time and party, Key(<Entity>), and their Option(…), List(…) and Option(List(…)); nested tuples, records, sums and Entities are not) (article 68) — "
      <> back(
      "nested",
      "Option(odd.Nested)",
      "\"odd\", \"gleam/option.{type Option}\"",
    ),
  ])
}

/// When the SELECT column count is statically known, it is checked against the tuple arity (`*` and `t.*` are checked at runtime).
pub fn column_count_test() {
  let notes =
    generate("count", [
      sql(
        "counts",
        "SELECT n.id, n.title FROM app.note n WHERE $1::text IS NULL;\n",
      ),
      sql("summary", "SELECT n.* FROM app.note n;\n"),
    ])
  clause(notes, "68")
  |> should.equal([
    c68
    <> label("counts")
    <> ": db/queries/note_pairs/counts.sql SELECTs 2 columns (article 68) — tuple returns \"List(#(NoteId, NoteTitle, Int))\" maps 3 fields by column position; match the number of columns, or "
    <> "move the mapping to ★ with a one-line rewrite: server.ManualRead(service: \"note_pairs\", query: \"counts\", args: [#(\"title\", \"Option(NoteTitle)\")], returns: \"List(#(NoteId, NoteTitle, Int))\", imports: [\"gen/types/note_id.{type NoteId}\", \"gen/types/note_title.{type NoteTitle}\", \"gleam/option.{type Option}\"], hook: \"read_note_pairs_counts\") (add Hook(name: \"read_note_pairs_counts\", …) to hooks and write it in ★)",
  ])
}

/// Duplicate column names in a tuple read (which collapse in the row object) exit 4. Unnamed literals/numbers become `?column?`,
/// functions use the function name. Expressions with `::type` casts or subqueries are skipped since their names are not static.
pub fn duplicate_column_names_test() {
  let notes =
    generate("twice", [
      reads([
        row("same", "List(#(String, String))", ""),
        row("literals", "List(#(String, Int))", ""),
        row("calls", "List(#(Int, Int))", ""),
        row("distinct", "List(#(Int, Int, Int))", ""),
      ]),
      sql("same", "SELECT a.id, b.id FROM app.note a, app.note b;\n"),
      sql("literals", "SELECT 'a', 1;\n"),
      sql("calls", "SELECT coalesce(a, 0), coalesce(b, 0) FROM t;\n"),
      sql("distinct", "SELECT count(*), sum(x)::int, (SELECT 1) FROM t;\n"),
    ])
  let twice = fn(query, names, returns) {
    c68
    <> label(query)
    <> ": column names "
    <> names
    <> " in the SELECT of db/queries/note_pairs/"
    <> query
    <> ".sql overlap (article 68) — rows are looked up by column name, so columns with the same name collapse into one; add `AS <another name>`, or "
    <> back(query, returns, "")
  }
  clause(notes, "68")
  |> should.equal([
    twice("same", "id", "List(#(String, String))"),
    twice("literals", "?column?", "List(#(String, Int))"),
    twice("calls", "coalesce", "List(#(Int, Int))"),
  ])
}

/// Expressions whose names are not statically known (operator after function, `CAST`, `EXISTS (...)`, `AT TIME ZONE`, `COLLATE`, `x[1]`)
/// skip duplicate checks — PostgreSQL names them `?column?`, `exists`, `int4`, `timezone`, `x`, etc. (runtime `width` catches mismatches).
/// A function followed only by `FILTER (...)` keeps its function name; operator expressions stay `?column?`.
pub fn unknown_names_are_not_compared_test() {
  let notes =
    generate("unknown", [
      reads([
        row("arith", "List(#(Int, Int))", ""),
        row("exists", "List(#(Bool, Int))", ""),
        row("casts", "List(#(Int, String))", ""),
        row("zone", "List(#(String, Int))", ""),
        row("collate", "List(#(String, Int))", ""),
        row("subscript", "List(#(String, Int))", ""),
        row("filtered", "List(#(Int, Int))", ""),
        row("operators", "List(#(Int, Int))", ""),
      ]),
      sql("arith", "SELECT count(*) - 1, count(x) FROM t;\n"),
      sql("exists", "SELECT EXISTS (SELECT 1), 1;\n"),
      sql("casts", "SELECT CAST(1 AS int), CAST(2 AS text);\n"),
      sql("zone", "SELECT t.created_at AT TIME ZONE 'UTC', 1 FROM t;\n"),
      sql("collate", "SELECT t.name COLLATE \"C\", 1 FROM t;\n"),
      sql("subscript", "SELECT t.tags[1], 1 FROM t;\n"),
      sql(
        "filtered",
        "SELECT count(*) FILTER (WHERE a), count(*) FILTER (WHERE b) FROM t;\n",
      ),
      sql("operators", "SELECT a + b, c - d FROM t;\n"),
    ])
  let twice = fn(query, names, returns) {
    c68
    <> label(query)
    <> ": column names "
    <> names
    <> " in the SELECT of db/queries/note_pairs/"
    <> query
    <> ".sql overlap (article 68) — rows are looked up by column name, so columns with the same name collapse into one; add `AS <another name>`, or "
    <> back(query, returns, "")
  }
  clause(notes, "68")
  |> should.equal([
    twice("filtered", "count", "List(#(Int, Int))"),
    twice("operators", "?column?", "List(#(Int, Int))"),
  ])
}

/// Purely numeric column names (`AS "2"`) exit 4 because JS objects reorder integer-index keys, swapping fields of the same type.
/// Names that merely end in digits are allowed.
pub fn digit_column_names_test() {
  let notes =
    generate("digits", [
      reads([
        row("digits", "List(#(Int, Int))", ""),
        row("words", "List(#(Int, Int))", ""),
      ]),
      sql("digits", "SELECT 1 AS \"2\", 2 AS \"1\";\n"),
      sql("words", "SELECT 1 AS \"a2\", 2 AS b1;\n"),
    ])
  clause(notes, "68")
  |> should.equal([
    c68
    <> label("digits")
    <> ": column names 2, 1 in the SELECT of db/queries/note_pairs/digits.sql are only digits (article 68) — a row object reorders digit keys by number, so mapping by column position shifts the fields; add `AS <a name starting with a letter>`, or "
    <> back("digits", "List(#(Int, Int))", ""),
  ])
}

// -- App record sharing an Entity name -----------------------------------------

const digest_module =
  "//// Entity と同じ名の app の record
import gen/types/note_title.{type NoteTitle}

pub type Note {
  Note(title: NoteTitle, words: Int)
}
"

const entity_module =
  "import gen/types/note_body.{type NoteBody}
import gen/types/note_id.{type NoteId}
import gen/types/note_title.{type NoteTitle}
import yumemi/time.{type Datetime}
import yumemi/verbs

pub type Note {
  Note(id: NoteId, title: NoteTitle, body: NoteBody, created_at: Datetime)
}

pub type Brief {
  Brief(id: NoteId, title: NoteTitle)
}

pub type Mood {
  Calm
  Busy
}

pub fn key(it: Note) -> NoteId {
  it.id
}

pub const collection: String = \"notes\"

pub const auto_key: List(String) = [\"id\"]

pub const verbs: List(verbs.Rule(Nil)) = []
"

/// An app record sharing an Entity name (`digest.Note`) decodes as a record. Non-Entity types under `entity/` are resolved
/// like app types (records decode, sums report sum) without suggesting `entity/note` imports or Entity wrapping.
pub fn entity_named_record_and_entity_module_types_test() {
  let notes =
    generate("named", [
      #("src/digest.gleam", digest_module),
      #("src/entity/note.gleam", entity_module),
      reads([
        row("digest", "List(digest.Note)", "\"digest\""),
        row("brief", "Option(note.Brief)", "\"entity/note\""),
        row("mood", "note.Mood", "\"entity/note\""),
      ]),
      sql("digest", "SELECT n.title, 1 AS words FROM app.note n;\n"),
      sql("brief", "SELECT n.id, n.title FROM app.note n;\n"),
      sql("mood", "SELECT 'calm' AS mood;\n"),
    ])
  clause(notes, "68")
  |> should.equal([
    c68
    <> label("mood")
    <> ": returns \"note.Mood\" cannot be mapped from its type: Mood is a sum with 2 or more constructors (article 68) — "
    <> back("mood", "note.Mood", "\"entity/note\""),
  ])
}

// -- NULL handling for List properties -----------------------------------------

const listed_entity_module =
  "import gen/types/note_body.{type NoteBody}
import gen/types/note_id.{type NoteId}
import gen/types/note_title.{type NoteTitle}
import yumemi/time.{type Datetime}
import yumemi/verbs

pub type Note {
  Note(id: NoteId, title: NoteTitle, body: NoteBody, created_at: Datetime, tags: List(NoteTitle))
}

pub fn key(it: Note) -> NoteId {
  it.id
}

pub const collection: String = \"notes\"

pub const auto_key: List(String) = [\"id\"]

pub const verbs: List(verbs.Rule(Nil)) = []
"

/// Entity `List` properties (jsonb arrays) are not marked `nonnull`: the codec decodes NULL as `[]`, so declared reads
/// also return 200 rather than 503. Other non-Option properties remain non-null.
pub fn entity_list_column_is_not_nonnull_test() {
  let dir = base <> "/listed"
  let _ = simplifile.delete(dir)
  let assert Ok(_) = simplifile.create_directory_all(base)
  let assert Ok(_) = simplifile.copy_directory("gen/fixtures/typed_tuple", dir)
  put(dir <> "/src/entity/note.gleam", listed_entity_module)
  put(
    dir <> "/src/server.gleam",
    server_head
      <> row("all", "List(note.Note)", "\"entity/note\"")
      <> server_tail,
  )
  put(
    dir <> "/db/queries/note_pairs/all.sql",
    "SELECT n.id, n.title, n.body_text, n.created_at, n.tags FROM app.note n;\n",
  )
  let assert Ok(#(files, _)) = yumemi_gen.generate(dir)
  list.any(files, fn(file) {
    string.contains(
      file.text,
      "out:['list',['entity','note']],columns:['id','title','body_text','created_at','tags'],nonnull:['id','title','body_text','created_at']},",
    )
  })
  |> should.be_true
}

// -- SELECT column-name parsing ------------------------------------------------

fn names(sql: String) -> List(typed_read.Column) {
  let assert Ok(columns) = typed_read.select_columns(sql)
  columns
}

/// Multi-word type casts (`::char varying`, `::national character varying`, `::interval second`, `::interval day to second`) parse as one type.
pub fn spaced_casts_more_test() {
  names(
    "SELECT n.a::char varying, n.b::char varying(20), n.c::national character varying, n.d::interval second, n.e::interval second(3), n.f::interval day to second, n.g::interval FROM t",
  )
  |> should.equal([
    Named("a"),
    Named("b"),
    Named("c"),
    Named("d"),
    Named("e"),
    Named("f"),
    Named("g"),
  ])
}

/// `NOTNULL` and `ISNULL` are not implicit aliases (expression name is unknown); explicit `AS` supplies the name.
pub fn notnull_isnull_test() {
  names(
    "SELECT a NOTNULL, b ISNULL, c NOTNULL AS has_c, d IS NOT NULL is_d FROM t",
  )
  |> should.equal([
    Unnamed("a NOTNULL"),
    Unnamed("b ISNULL"),
    Named("has_c"),
    Named("is_d"),
  ])
}

/// `\'` inside an `E'...'` escape string does not close the string literal, so following columns are counted properly.
pub fn escaped_literal_test() {
  names(
    "SELECT E'it\\'s, here' AS text, n.id, e'x\\\\' AS slash, 'a', 1, 'b' label FROM t",
  )
  |> should.equal([
    Named("text"),
    Named("id"),
    Named("slash"),
    Unnamed("''"),
    Unnamed("1"),
    Named("label"),
  ])
}

fn article(n: String) -> String {
  "(article " <> n <> ")"
}
