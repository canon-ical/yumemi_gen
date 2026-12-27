// ★ src/server.gleam ── 手書きの SQL の verb の口の lock・checks・Key・List(B2b、0.16.0)。
// `hold` は transaction の先頭に置く lock の文で、確かめ `note_gone` を後ろに積む。`tag` は Key と jsonb の並びを渡し、
// 確かめ `tag_missing` を積む。note_create は note_edit の口 `tag` を import して呼ぶ(口は 1 つの Service に宣言する)。
// hook `encode_note_id` は単独の NoteId にも `List(NoteId)` の要素にも通る
import yumemi/server

pub fn verbs() -> List(server.ManualVerb) {
  [
    server.manual_verb("note_edit", "tag", "tag")
      |> server.with_verb_args([
        #("note", "Key(Note)"),
        #("tags", "List(String)"),
        #("ids", "Option(List(NoteId))"),
        #("at", "yumemi.At"),
      ])
      |> server.with_verb_checks(["tag_missing"]),
    server.manual_verb("note_edit", "hold", "hold")
      |> server.with_verb_args([#("note", "Key(Note)")])
      |> server.with_verb_lock(True)
      |> server.with_verb_checks(["note_gone"]),
  ]
}

pub fn hooks() -> List(server.Hook) {
  [
    server.hook("encode_note_id", "hooks"),
  ]
}
