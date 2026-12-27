// ★ src/server.gleam ── 行の写しを生成器が書く読み(B1a、0.16.0)。returns の 3 つの形(List・Option・1 行)を 1 つずつ。
// 本文の列は `body_text`(`Column`)で、写しは codec の Entity の decoder が列の名で引く。`one` は `SELECT n.*` で、
// 列の揃いは runtime が見る。hook `encode_note_id` は `List(NoteId)` の要素にも通る。`imports` は returns の Entity の
// module だけ ── args の型と `Option` の import は生成器が入れる
import yumemi/server

pub fn reads() -> List(server.ManualRead) {
  [
    server.read("note_list", "recent", "List(note.Note)")
      |> server.with_read_args([#("title", "Option(NoteTitle)")])
      |> server.with_read_imports(["entity/note"]),
    server.read("note_list", "latest", "Option(note.Note)")
      |> server.with_read_args([
        #("ids", "List(NoteId)"),
        #("after", "yumemi.Datetime"),
      ])
      |> server.with_read_imports(["entity/note"]),
    server.read("note_list", "one", "note.Note")
      |> server.with_read_args([#("note", "Key(Note)")])
      |> server.with_read_imports(["entity/note"]),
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

// Args の id は鍵の 1 件の読みに渡すだけで、root の行は持たない
pub const roots: List(server.RootShape) = [server.Rootless(service: "note_list")]
