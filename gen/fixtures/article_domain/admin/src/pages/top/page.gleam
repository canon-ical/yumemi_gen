import gen/blocks
import gen/service
import gleam/option.{None}
import layout
import style
import yumemi/front.{type Page, Fixed, Flow, Session, SubjectHandle, Var}
import yumemi/front/css

pub fn page() -> Page(service.Service, blocks.Block) {
  front.page(
    layout.admin(),
    front.frame([
      front.area("page", css.Stack(gap: css.Px(0.0)))
      |> front.with_area_style(style.page),
    ])
      |> front.with_placements([
        Fixed(area: "page", block: blocks.AdminHeader, cell: Flow),
      ]),
  )
  |> front.with_vars([Var(name: "subject", from: Session(SubjectHandle))])
}
