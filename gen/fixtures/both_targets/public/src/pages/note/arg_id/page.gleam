//// 覚え書きの頁。面の生成の shell が app の note_read を `env.APP.fetch` で引き、block Note に描く。

import gen/blocks
import gen/service
import gleam/option.{None, Some}
import layout
import style
import yumemi/front.{type Page, Fixed, Flow, Path, Var}
import yumemi/front/css

pub fn page() -> Page(service.Service, blocks.Block) {
  front.page(
    layout.public(),
    front.frame([
      front.area("page", css.Stack(gap: css.Px(0.0)))
      |> front.with_area_style(style.page),
    ])
      |> front.with_placements([
        Fixed(area: "page", block: blocks.Note, cell: Flow),
      ]),
  )
  |> front.with_of(service.NoteRead)
  |> front.with_vars([Var("id", from: Path("id"))])
}
