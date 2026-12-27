//// app を引かない頁。

import gen/blocks
import gen/service
import gleam/option.{None}
import layout
import style
import yumemi/front.{type Page, Fixed, Flow}
import yumemi/front/css

pub fn page() -> Page(service.Service, blocks.Block) {
  front.page(
    layout.public(),
    front.frame([
      front.area("page", css.Stack(gap: css.Px(0.0)))
      |> front.with_area_style(style.page),
    ])
      |> front.with_placements([
        Fixed(area: "page", block: blocks.Status, cell: Flow),
      ]),
  )
}
