//// 0.16.0 per-owner `Sealed` keys (`seals`, `Seal(dek: PerOwner(entity:))`), AAD binding, and allow-gated decryption.
//// Generator tests copy `gen/fixtures/seals` (`lambda_target` with `seals`, Chat, and Message).
//// DEK table, sealing/opening, allow gate, previous key, Lambda target, and fixed ciphertext checks run in `yumemi_016_b12a_check.mjs`.

import gleam/list
import gleam/string
import gleeunit/should
import simplifile
import yumemi_gen
import yumemi_gen/internal/stop

const fixture = "gen/fixtures/seals"

@external(javascript, "./yumemi_s1_test_ffi.mjs", "copy_app")
fn copy_app(from: String) -> String

@external(javascript, "./yumemi_s1_test_ffi.mjs", "remove_app")
fn remove_app(dir: String) -> Nil

@external(javascript, "./yumemi_s1_test_ffi.mjs", "edit")
fn edit(dir: String, path: String, from: String, to: String) -> Bool

@external(javascript, "./yumemi_016_b12a_test_ffi.mjs", "check")
fn check(which: String) -> String

/// Copy `from`, apply `edits`, and generate. Returns (exit_code, diagnostics, written (path, content) pairs).
fn generated(
  from: String,
  edits: List(#(String, String, String)),
) -> #(Int, List(String), List(#(String, String))) {
  let dir = copy_app(from)
  list.each(edits, fn(item) {
    let #(path, old, new) = item
    edit(dir, path, old, new) |> should.be_true
  })
  let assert Ok(#(files, found)) = yumemi_gen.generate(dir)
  remove_app(dir)
  #(
    stop.worst(found),
    list.map(found, stop.line),
    list.map(files, fn(file) { #(file.path, file.text) }),
  )
}

fn text_of(files: List(#(String, String)), path: String) -> String {
  case list.find(files, fn(file) { file.0 == path }) {
    Ok(file) -> file.1
    Error(_) -> ""
  }
}

fn clauses(lines: List(String)) -> List(String) {
  list.filter(lines, fn(line) {
    string.contains(line, "(article 76)")
    || string.contains(line, "(article 77)")
  })
}

/// Assert child Node output has at least one `ok` and no `NG` lines.
fn all_ok(which: String) {
  let text = check(which)
  #(which, string.contains(text, "ok ")) |> should.equal(#(which, True))
  string.split(text, "\n")
  |> list.filter(fn(line) { !string.starts_with(line, "ok ") })
  |> should.equal([])
}

// ── Generation ───────────────────────────────────────────────────────────────

/// App declaring `seals`: emits DEK table DDL, 2 default SQL queries, runtime `seals` table, verb parameter
/// `owner_sealed`, decoder `sealedOwner` (AAD from Entity name, owner column, row key column), and KEK/previous env entries.
pub fn seals_are_generated_test() {
  let #(code, lines, files) = generated(fixture, [])
  code |> should.equal(0)
  list.filter(lines, fn(line) {
    string.contains(line, "B12a") || string.contains(line, "(article 7")
  })
  |> should.equal([])
  let ddl = text_of(files, "db/framework/seal_chat.sql")
  string.contains(ddl, "CREATE TABLE IF NOT EXISTS framework.chat_key (")
  |> should.be_true
  string.contains(ddl, "chat_id text NOT NULL") |> should.be_true
  let sql = text_of(files, "src/gen/sql.mjs")
  string.contains(
    sql,
    "SELECT encode(dek,'hex') AS dek, key_id FROM framework.chat_key WHERE chat_id=$1;",
  )
  |> should.be_true
  string.contains(
    sql,
    "INSERT INTO framework.chat_key(chat_id,dek,key_id) VALUES($1,decode($2,'hex'),$3) ON CONFLICT (chat_id) DO NOTHING RETURNING chat_id;",
  )
  |> should.be_true
  string.contains(sql, "VALUES($1::uuid,$2::uuid,decode($3,'hex'))")
  |> should.be_true
  let runtime = text_of(files, "src/gen/runtime.mjs")
  string.contains(
    runtime,
    "const seals={chat:{name:'chat',kek:'KEK_A',previous:'KEK_A_PREV'}};",
  )
  |> should.be_true
  string.contains(runtime, "...labels,seals});") |> should.be_true
  string.contains(
    runtime,
    "params:[['id'],['f','chat',null],['owner_sealed','body',['chat','message','chat','uuid','uuid']]]",
  )
  |> should.be_true
  let codec = text_of(files, "src/gen/codec.mjs")
  string.contains(
    codec,
    "import { sealedOwner } from '../../yumemi/yumemi/server/seal.mjs';",
  )
  |> should.be_true
  string.contains(codec, "sealedOwner(r.body,'chat','message',r.chat_id,r.id)")
  |> should.be_true
  // Per-owner fields do not add a `<prop>_key_id` column (key_id lives on the DEK row)
  string.contains(sql, "body_key_id") |> should.be_false
  let targets = text_of(files, "src/gen/targets.json")
  string.contains(targets, "\"KEK_A\"") |> should.be_true
  string.contains(targets, "\"KEK_A_PREV\"") |> should.be_true
  // Do not mix per-owner fields into the `for_staff` KEK name (derived from key type)
  string.contains(targets, "\"KEK\"") |> should.be_false
}

/// Parameter tokens carry column types from the Entity key so the runtime canonicalizes to DB format (non-uuid stays verbatim).
pub fn owner_kind_follows_key_type_test() {
  let #(code, _, files) =
    generated(fixture, [
      #(
        "src/types.gleam",
        "Pattern, Text, Uuid}",
        "Pattern, Range, Text, Uuid}",
      ),
      #(
        "src/types.gleam",
        "pub const chat_id: Spec = Uuid",
        "pub const chat_id: Spec = Range(1, 1000000)",
      ),
      #(
        "src/types.gleam",
        "pub const message_id: Spec = Uuid",
        "pub const message_id: Spec = Pattern(1, 40, \"^[A-Za-z0-9-]+$\")",
      ),
    ])
  code |> should.equal(0)
  text_of(files, "src/gen/runtime.mjs")
  |> string.contains(
    "['owner_sealed','body',['chat','message','chat','integer','text']]",
  )
  |> should.be_true
}

/// Committed fixture output matches freshly regenerated output byte-for-byte.
pub fn regenerated_fixture_matches_test() {
  let #(_, _, files) = generated(fixture, [])
  list.each(
    [
      "src/gen/runtime.mjs", "src/gen/sql.mjs", "src/gen/codec.mjs",
      "src/gen/targets.json", "db/framework/seal_chat.sql",
    ],
    fn(path) {
      let assert Ok(committed) = simplifile.read(fixture <> "/" <> path)
      #(path, text_of(files, path)) |> should.equal(#(path, committed))
    },
  )
}

/// App without declarations (`lambda_target`): non-`.gleam` output matches committed files; no DEK table, SQL, or `seals`.
/// (Full fixture baseline comparison is recorded separately.)
pub fn undeclared_app_is_unchanged_test() {
  list.each(["gen/fixtures/lambda_target"], fn(dir) {
    let #(_, _, files) = generated(dir, [])
    list.any(files, fn(file) {
      string.starts_with(file.0, "db/framework/seal_")
    })
    |> should.be_false
    string.contains(text_of(files, "src/gen/runtime.mjs"), "seals")
    |> should.be_false
    string.contains(text_of(files, "src/gen/codec.mjs"), "seal.mjs")
    |> should.be_false
    // `.gleam` files are formatted by `gleam format` after generation, so compare JS, SQL, JSON, and diagnostic output.
    // Skip files not committed in the fixture (some read SQL files).
    let compared =
      list.filter(files, fn(file) { !string.ends_with(file.0, ".gleam") })
      |> list.filter_map(fn(file) {
        case simplifile.read(dir <> "/" <> file.0) {
          Ok(committed) -> Ok(#(file.0, file.1, committed))
          Error(_) -> Error(Nil)
        }
      })
    { list.length(compared) > 10 } |> should.be_true
    list.each(compared, fn(item) {
      let #(path, made, committed) = item
      #(dir, path, made) |> should.equal(#(dir, path, committed))
    })
  })
}

// ── Rules 76 & 77 ────────────────────────────────────────────────────────────

const declaration =
  "    name: \"chat\",\n    kek: \"KEK_A\",\n    previous: Some(\"KEK_A_PREV\"),\n    dek: server.PerOwner(entity: \"chat\"),"

fn with_declaration(text: String) -> List(String) {
  let #(code, lines, _) =
    generated(fixture, [#("src/server.gleam", declaration, text)])
  code |> should.equal(4)
  clauses(lines)
}

/// Declaration name, KEK, and owner Entity errors all fail rule 76 with exit 4.
pub fn clause_76_test() {
  with_declaration(
    "    name: \"Chat\",\n    kek: \"KEK_A\",\n    previous: Some(\"KEK_A_PREV\"),\n    dek: server.PerOwner(entity: \"chat\"),",
  )
  |> list.any(fn(line) {
    string.contains(line, "server.gleam: seals: name \"Chat\" is not")
  })
  |> should.be_true
  with_declaration(
    "    name: \"chat\",\n    kek: \"KEK_A\",\n    previous: Some(\"KEK_A\"),\n    dek: server.PerOwner(entity: \"chat\"),",
  )
  |> list.any(fn(line) {
    string.contains(
      line,
      "chat has previous equal to kek \"KEK_A\" (article 76)",
    )
  })
  |> should.be_true
  let missing =
    with_declaration(
      "    name: \"chat\",\n    kek: \"KEK_A\",\n    previous: Some(\"KEK_A_PREV\"),\n    dek: server.PerOwner(entity: \"room\"),",
    )
  missing
  |> list.any(fn(line) {
    string.contains(
      line,
      "chat: PerOwner(entity: \"room\") is not an Entity (article 76)",
    )
  })
  |> should.be_true
  // Removing the owner leaves Message's field without a matching seal (rule 77)
  missing
  |> list.any(fn(line) {
    string.contains(
      line,
      "entity/message.gleam: does not match exactly one seal (a seal matches",
    )
    && string.contains(line, "(article 77)")
  })
  |> should.be_true
  let twice =
    with_declaration(declaration <> "\n  ),\n  server.Seal(\n" <> declaration)
  twice
  |> list.any(fn(line) {
    string.contains(line, "name \"chat\" appears more than once")
  })
  |> should.be_true
}

/// Field shape and seal matching errors all fail rule 77 with exit 4.
pub fn clause_77_test() {
  let field =
    "Message(id: MessageId, chat: Held(Chat), body: Sealed(String, OwnerKey))"
  let edit = fn(to: String) {
    let #(code, lines, _) =
      generated(fixture, [#("src/entity/message.gleam", field, to)])
    code |> should.equal(4)
    clauses(lines)
  }
  edit(
    "Message(id: MessageId, chat: Held(Chat), body: Sealed(String, OwnerKey), note: Sealed(String, OwnerKey))",
  )
  |> list.any(fn(line) {
    string.contains(line, "more than one Sealed(String, OwnerKey) field")
  })
  |> should.be_true
  edit(
    "Message(id: MessageId, chat: Held(Chat), body: Option(Sealed(String, OwnerKey)))",
  )
  |> list.any(fn(line) { string.contains(line, "body is an Option or a List") })
  |> should.be_true
  // Entity with no relation to the owner
  let #(code, lines, _) =
    generated(fixture, [
      #(
        "src/entity/message.gleam",
        field,
        "Message(id: MessageId, body: Sealed(String, OwnerKey))",
      ),
    ])
  code |> should.equal(4)
  clauses(lines)
  |> list.any(fn(line) {
    string.contains(
      line,
      "entity/message.gleam: does not match exactly one seal (a seal matches",
    )
    && string.contains(line, "(article 77)")
  })
  |> should.be_true
  // Per-owner field in an app that does not declare `seals`
  let #(code, lines, _) =
    generated(fixture, [
      #(
        "src/server.gleam",
        "pub const seals: List(server.Seal)",
        "const unused_seals: List(server.Seal)",
      ),
    ])
  code |> should.equal(4)
  clauses(lines)
  |> list.any(fn(line) { string.contains(line, "seals is not declared") })
  |> should.be_true
}

// ── Runtime (child Node) ─────────────────────────────────────────────────────

pub fn owner_test() {
  all_ok("owner")
}

pub fn aad_test() {
  all_ok("aad")
}

pub fn allow_test() {
  all_ok("allow")
}

pub fn stage_test() {
  all_ok("stage")
}

pub fn previous_test() {
  all_ok("previous")
}

pub fn lambda_test() {
  all_ok("lambda")
}

pub fn fixed_test() {
  all_ok("fixed")
}

pub fn kek_test() {
  all_ok("kek")
}

pub fn canonical_test() {
  all_ok("canonical")
}
