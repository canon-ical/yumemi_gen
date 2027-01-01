//// 0.16.0 large uploads (multipart and presign), presigned PUT recording, and detached blob cleanup.
//// Generator tests copy `gen/fixtures/blobs` (where Tag has `Blob`, `List(Blob)`, and `Option(Blob)` fields).
//// Multipart, part endpoints, presigned PUT, and sweep order run in `yumemi_016_b11b_check.mjs` (fake S3 HTTP / R2 binding).
//// `sweep_pg` runs the generated sweep SQL against real PostgreSQL (manual run). Part URLs are verified against botocore
//// in `yumemi_aws_test`.

import gleam/list
import gleam/string
import gleeunit/should
import yumemi_gen
import yumemi_gen/internal/stop

const fixture = "gen/fixtures/blobs"

@external(javascript, "./yumemi_s1_test_ffi.mjs", "copy_app")
fn copy_app(from: String) -> String

@external(javascript, "./yumemi_s1_test_ffi.mjs", "remove_app")
fn remove_app(dir: String) -> Nil

@external(javascript, "./yumemi_s1_test_ffi.mjs", "edit")
fn edit(dir: String, path: String, from: String, to: String) -> Bool

@external(javascript, "./yumemi_016_b11b_test_ffi.mjs", "check")
fn check(which: String) -> String

/// Copy `from`, apply `edits`, and generate. Returns (exit_code, written (path, content) pairs).
fn generated(
  from: String,
  edits: List(#(String, String, String)),
) -> #(Int, List(#(String, String))) {
  let dir = copy_app(from)
  list.each(edits, fn(item) {
    let #(path, old, new) = item
    edit(dir, path, old, new) |> should.be_true
  })
  let assert Ok(#(files, found)) = yumemi_gen.generate(dir)
  remove_app(dir)
  #(stop.worst(found), list.map(files, fn(file) { #(file.path, file.text) }))
}

fn text_of(files: List(#(String, String)), path: String) -> String {
  case list.find(files, fn(file) { file.0 == path }) {
    Ok(file) -> file.1
    Error(_) -> ""
  }
}

/// Assert child Node output has exactly `count` `ok` lines and no `NG` lines.
fn all_ok(which: String, count: Int) {
  let lines = string.split(check(which), "\n")
  list.filter(lines, fn(line) { !string.starts_with(line, "ok ") })
  |> should.equal([])
  #(which, list.length(lines)) |> should.equal(#(which, count))
}

/// Record fields (same-module records stored as JSON text), `List(record)` (jsonb), and aliases (text) also contribute to the predicate.
const live =
  "EXISTS(SELECT 1 FROM app.tag t WHERE t.\\\"icon\\\"=b.key) OR EXISTS(SELECT 1 FROM app.tag t WHERE t.\\\"gallery\\\" @> jsonb_build_array(b.key)) OR EXISTS(SELECT 1 FROM app.tag t WHERE t.\\\"thumb\\\"=b.key) OR EXISTS(SELECT 1 FROM app.tag t WHERE t.\\\"cover\\\"::jsonb @> jsonb_build_object('image',b.key)) OR EXISTS(SELECT 1 FROM app.tag t WHERE t.\\\"covers\\\" @> jsonb_build_array(jsonb_build_object('image',b.key))) OR EXISTS(SELECT 1 FROM app.tag t WHERE t.\\\"banner\\\"=b.key)"

const tag_fields =
  "  Tag(
    name: TagName,
    icon: Blob,
    gallery: List(Blob),
    thumb: Option(Blob),
    cover: Cover,
    covers: List(Cover),
    banner: Option(Banner),
  )
}"

const tag_types =
  "
/// 表紙(record の欄の `Blob`、jsonb の `{\"image\": key, \"alt\": …}`)
pub type Cover {
  Cover(image: Blob, alt: String)
}

pub type Banner =
  Blob
"

// ── Generation ───────────────────────────────────────────────────────────────

/// Build the live-reference predicate from Entity `Blob` (text `=`), `List(Blob)` (jsonb `@>`), and `Option(Blob)` fields
/// for detaching and sweeping unreferenced blobs. Declaration table sets `detach:true`; `blob_pending` SQL is also emitted.
pub fn live_references_come_from_entity_blob_fields_test() {
  let #(code, files) = generated(fixture, [])
  code |> should.equal(0)
  let sql = text_of(files, "src/gen/sql.mjs")
  string.contains(
    sql,
    "UPDATE framework.blob SET attached_at=NULL, created_at=$1::timestamptz WHERE key IN (SELECT key FROM framework.blob b WHERE attached_at IS NOT NULL AND NOT ("
      <> live
      <> ") ORDER BY attached_at LIMIT $2::int FOR UPDATE SKIP LOCKED) RETURNING key;\\n",
  )
  |> should.be_true
  string.contains(
    sql,
    "DELETE FROM framework.blob WHERE key IN (SELECT key FROM framework.blob b WHERE attached_at IS NULL AND created_at<$1::timestamptz AND NOT ("
      <> live
      <> ") ORDER BY created_at LIMIT $2::int) AND attached_at IS NULL RETURNING key;\\n",
  )
  |> should.be_true
  string.contains(
    sql,
    "SELECT key FROM framework.blob WHERE key=$1 AND attached_at IS NULL AND created_at>$2::timestamptz AND party=$3::text;\\n",
  )
  |> should.be_true
  string.contains(
    text_of(files, "src/gen/http_runtime.mjs"),
    "orphanHours:24,detach:true,access:[",
  )
  |> should.be_true
}

/// Apps without `Blob` fields emit neither the predicate nor detach SQL, keeping the simpler sweep SQL (preserving non-Entity app references).
pub fn without_entity_blob_fields_the_sweep_is_unchanged_test() {
  let #(code, files) =
    generated(fixture, [
      #("src/entity/tag.gleam", tag_fields, "  Tag(name: TagName)\n}"),
      #("src/entity/tag.gleam", tag_types, ""),
      #(
        "src/entity/tag.gleam",
        "import gleam/option.{type Option}\nimport yumemi/blob.{type Blob}\n",
        "",
      ),
    ])
  code |> should.equal(0)
  let sql = text_of(files, "src/gen/sql.mjs")
  string.contains(sql, "framework/blob_detach") |> should.be_false
  string.contains(
    sql,
    "DELETE FROM framework.blob WHERE key IN (SELECT key FROM framework.blob WHERE attached_at IS NULL AND created_at<$1::timestamptz ORDER BY created_at LIMIT $2::int) AND attached_at IS NULL RETURNING key;\\n",
  )
  |> should.be_true
  let http = text_of(files, "src/gen/http_runtime.mjs")
  string.contains(http, "detach") |> should.be_false
  string.contains(
    http,
    "const blobs={store:'MEDIA',recordParty:true,orphanHours:24,access:[",
  )
  |> should.be_true
}

/// Apps with `reclaim: False` emit neither the predicate nor detach SQL even when `Blob` fields exist;
/// sweep never detaches or deletes attached blobs (protecting blobs referenced only by app tables), and `detach` is omitted.
pub fn without_reclaim_attached_media_are_not_detached_test() {
  let #(code, files) =
    generated(fixture, [
      #("src/server.gleam", "reclaim: True", "reclaim: False"),
    ])
  code |> should.equal(0)
  let sql = text_of(files, "src/gen/sql.mjs")
  string.contains(sql, "framework/blob_detach") |> should.be_false
  string.contains(sql, "b.key") |> should.be_false
  string.contains(
    sql,
    "DELETE FROM framework.blob WHERE key IN (SELECT key FROM framework.blob WHERE attached_at IS NULL AND created_at<$1::timestamptz ORDER BY created_at LIMIT $2::int) AND attached_at IS NULL RETURNING key;\\n",
  )
  |> should.be_true
  string.contains(text_of(files, "src/gen/http_runtime.mjs"), "detach")
  |> should.be_false
}

/// Nested cases: records from another module, `List(record)`/`Option`/aliases inside records, single-field `key` records
/// (unwrapped by codec), and field names escaped with `$` in JS.
pub fn nested_records_build_json_templates_test() {
  let #(code, files) =
    generated(fixture, [
      #(
        "src/entity/tag.gleam",
        "    banner: Option(Banner),\n",
        "    banner: Option(Banner),\n    shelf: Shelf,\n    pins: List(Pin),\n",
      ),
      #(
        "src/entity/tag.gleam",
        "pub type Banner =\n  Blob\n",
        "pub type Banner =\n  Blob\n\npub type Shelf {\n  Shelf(title: String, then: Option(Banner), rows: List(Row))\n}\n\npub type Row {\n  Row(images: List(Blob), extra: widget.Extra)\n}\n\npub type Pin {\n  Pin(key: Blob)\n}\n",
      ),
      #(
        "src/entity/tag.gleam",
        "import gleam/option.{type Option}\n",
        "import gleam/option.{type Option}\nimport widget\n",
      ),
      #(
        "src/widget.gleam",
        "\npub const collection",
        "\nimport yumemi/blob.{type Blob}\n\npub type Extra {\n  Extra(poster: Blob, note: String)\n}\n\npub const collection",
      ),
    ])
  code |> should.equal(0)
  let sql = text_of(files, "src/gen/sql.mjs")
  list.each(
    [
      "EXISTS(SELECT 1 FROM app.tag t WHERE t.\\\"shelf\\\"::jsonb @> jsonb_build_object('then$',b.key))",
      "EXISTS(SELECT 1 FROM app.tag t WHERE t.\\\"shelf\\\"::jsonb @> jsonb_build_object('rows',jsonb_build_array(jsonb_build_object('images',jsonb_build_array(b.key)))))",
      "EXISTS(SELECT 1 FROM app.tag t WHERE t.\\\"shelf\\\"::jsonb @> jsonb_build_object('rows',jsonb_build_array(jsonb_build_object('extra',jsonb_build_object('poster',b.key)))))",
      "EXISTS(SELECT 1 FROM app.tag t WHERE t.\\\"pins\\\" @> jsonb_build_array(b.key))",
    ],
    fn(part) {
      #(part, string.contains(sql, part)) |> should.equal(#(part, True))
    },
  )
}

/// Rule 78: shapes that cannot form a live-reference predicate fail generation. Ignored when reclamation is disabled.
pub fn unreadable_blob_places_stop_generation_test() {
  let stops = fn(edits, needle) {
    let dir = copy_app(fixture)
    list.each(edits, fn(item) {
      let #(path, old, new) = item
      edit(dir, path, old, new) |> should.be_true
    })
    let assert Ok(#(_, found)) = yumemi_gen.generate(dir)
    remove_app(dir)
    let texts = list.map(found, fn(note) { note.text })
    #(
      needle,
      stop.worst(found),
      list.any(texts, fn(text) {
        string.contains(text, "(article 78)") && string.contains(text, needle)
      }),
    )
    |> should.equal(#(needle, 4, True))
  }
  // Aliased `List(Blob)` stored as a SQL array literal in a text column
  stops(
    [
      #(
        "src/entity/tag.gleam",
        "pub type Banner =\n  Blob\n",
        "pub type Banner =\n  List(Blob)\n",
      ),
    ],
    "entity/tag field banner: a Blob that goes into a text column as neither a key string nor a JSON object",
  )
  // Inside a type with two or more constructors
  stops(
    [
      #(
        "src/entity/tag.gleam",
        "pub type Cover {\n  Cover(image: Blob, alt: String)\n}",
        "pub type Cover {\n  Cover(image: Blob, alt: String)\n  NoCover(reason: String)\n}",
      ),
    ],
    "entity/tag field cover",
  )
  // Inside a tuple
  stops(
    [
      #(
        "src/entity/tag.gleam",
        "Cover(image: Blob, alt: String)",
        "Cover(image: #(Blob, String), alt: String)",
      ),
    ],
    "entity/tag field cover: a Blob inside a tuple",
  )
  // Allowed when reclamation is disabled (no predicate needed because blobs are not detached)
  let #(code, _) =
    generated(fixture, [
      #("src/server.gleam", "reclaim: True", "reclaim: False"),
      #(
        "src/entity/tag.gleam",
        "pub type Banner =\n  Blob\n",
        "pub type Banner =\n  List(Blob)\n",
      ),
    ])
  code |> should.equal(0)
}

/// With `record_party: False`, pending upload lookups omit the party filter.
pub fn without_record_party_pending_has_no_party_test() {
  let #(code, files) =
    generated(fixture, [
      #("src/server.gleam", "record_party: True", "record_party: False"),
    ])
  code |> should.equal(0)
  string.contains(
    text_of(files, "src/gen/sql.mjs"),
    "SELECT key FROM framework.blob WHERE key=$1 AND attached_at IS NULL AND created_at>$2::timestamptz;\\n",
  )
  |> should.be_true
}

// ── Runtime (child Node) ─────────────────────────────────────────────────────

/// Lambda (S3): parts go straight to presigned URLs; mismatched size/key/number fail; complete/abort allow only own unattached rows.
pub fn s3_multipart_test() {
  all_ok("s3", 15)
}

/// Workers (R2): parts hit the entry endpoint with a signed token matching exact size; tampered/expired/wrong-size requests fail.
pub fn r2_multipart_test() {
  all_ok("r2", 9)
}

/// Presigned PUT creates and records the key before returning the URL; mismatched key, size, or content type fail.
pub fn presign_put_records_its_key_test() {
  all_ok("presign", 7)
}

pub fn sweep_detaches_before_delete_test() {
  all_ok("sweep", 2)
}
