// ★ src/server.gleam ── 手書きの SQL の verb の口(B2a、0.16.0)。SQL は db/queries/<service>/<query>.sql。
// `yumemi.At` は要求の at、`yumemi.NewKey` は新しい id で、口の引数に出ない。同じ名は Service ごとに別の口
import yumemi/server

pub fn verbs() -> List(server.ManualVerb) {
  [
    server.manual_verb("note_edit", "touch", "touch")
      |> server.with_verb_args([
        #("id", "NoteId"),
        #("at", "yumemi.At"),
        #("title", "NoteTitle"),
        #("mark", "yumemi.NewKey"),
        #("memo", "Option(String)"),
        #("count", "Int"),
      ]),
    server.manual_verb("note_edit", "stamp", "stamp")
      |> server.with_verb_args([
        #("entry", "yumemi.NewKey"),
        #("id", "NoteId"),
        #("at", "yumemi.At"),
      ]),
    server.manual_verb("note_create", "stamp", "stamp")
      |> server.with_verb_args([
        #("at", "yumemi.At"),
        #("entry", "yumemi.NewKey"),
      ]),
  ]
}
