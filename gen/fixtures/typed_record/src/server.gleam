// ★ src/server.gleam ── 行の写しを生成器が書く読み(B1b、0.16.0)。returns がアプリの record(`digest.Digest`、別名
// `digest.Row` も)と値型(素の型・Option(値型)・List(値型))。record は欄の名で列を引き、値型は 1 列を写す。
// `imports` は returns の綴りが要る import だけ ── args の型と `Option` の import は生成器が入れる
import yumemi/server

pub fn reads() -> List(server.ManualRead) {
  [
    server.read("note_stats", "digests", "List(digest.Row)")
      |> server.with_read_args([#("title", "Option(NoteTitle)")])
      |> server.with_read_imports(["digest"]),
    server.read("note_stats", "latest_digest", "Option(Digest)")
      |> server.with_read_imports(["digest.{type Digest}"]),
    server.read("note_stats", "count", "Int"),
    server.read("note_stats", "titles", "List(NoteTitle)")
      |> server.with_read_args([#("ids", "List(NoteId)")])
      |> server.with_read_imports(["gen/types/note_title.{type NoteTitle}"]),
    server.read("note_stats", "first_title", "Option(note_title.NoteTitle)")
      |> server.with_read_imports(["gen/types/note_title"]),
    server.read("note_stats", "newest", "Datetime")
      |> server.with_read_imports(["yumemi/time.{type Datetime}"]),
  ]
}

pub const storage: List(server.Storage) = [
  server.Column(entity: "note", property: "body", column: "body_text"),
]

pub fn hooks() -> List(server.Hook) {
  [
    server.hook("encode_note_id", "hooks"),
  ]
}

pub const roots: List(server.RootShape) = [
  server.Rootless(service: "note_stats"),
]
