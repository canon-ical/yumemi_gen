//// GENERATED from public/src/blocks/row_summary.gleam [sha256:465fe750dab8] — do not edit

import gen/out/widget_list
import gleam/string
import yumemi/front/el
import yumemi/front/html

pub type In =
  widget_list.Out

pub fn view(it: In) -> el.Element {
  html.div_([], [
    el.text("rows" <> ": " <> string.inspect(it.rows)),
  ])
}
