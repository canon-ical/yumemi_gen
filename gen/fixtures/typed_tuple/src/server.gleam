// ★ src/server.gleam ── 行の写しを生成器が書く読み(B1c、0.16.0)。returns が組 `#(…)`(字のままと、別名
// `pair.Labelled`)。組は列の位置で写し、欄の型は record の欄と同じ写しの表(値型・Option・List・Key・時刻・party)。
// 組の欄の `Option` の import は生成器が入れる
import yumemi/server

pub fn reads() -> List(server.ManualRead) {
  [
    server.read("note_pairs", "counts", "List(#(NoteId, NoteTitle, Int))")
      |> server.with_read_args([#("title", "Option(NoteTitle)")])
      |> server.with_read_imports([
        "gen/types/note_id.{type NoteId}",
        "gen/types/note_title.{type NoteTitle}",
      ]),
    server.read("note_pairs", "labelled", "Option(pair.Labelled)")
      |> server.with_read_imports(["pair"]),
    server.read(
      "note_pairs",
      "summary",
      "#(Int, Option(Datetime), Bool, Float)",
    )
      |> server.with_read_imports(["yumemi/time.{type Datetime}"]),
    server.read(
      "note_pairs",
      "owners",
      "List(#(Key(Note), Date, Option(PartyId), NoteRank))",
    )
      |> server.with_read_imports([
        "entity/note.{type Note}",
        "gen/types/note_rank.{type NoteRank}",
        "yumemi/er.{type Key}",
        "yumemi/party.{type PartyId}",
        "yumemi/time.{type Date}",
      ]),
    server.read("note_pairs", "everything", "List(#(String, Int))"),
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
  server.Rootless(service: "note_pairs"),
]
