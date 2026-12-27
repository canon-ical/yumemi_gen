import gen/blocks
import gen/service
import gleam/option.{None}
import layout
import style
import yumemi/front.{type Page, CurrentRoute, Failure, Fixed, Flow, Var}
import yumemi/front/css

pub fn page() -> Page(service.Service, blocks.Block) {
  front.page(
    layout.public(),
    front.frame([
      front.area("page", css.Stack(gap: style.s2))
      |> front.with_area_style(style.page),
    ])
      |> front.with_placements([
        Fixed(area: "page", block: blocks.FailureNote, cell: Flow),
      ]),
  )
  |> front.with_vars([Var("failure", Failure), Var("route", CurrentRoute)])
}
