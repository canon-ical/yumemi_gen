import gen/blocks
import gen/service
import gleam/option.{None, Some}
import style
import yumemi/front.{
  type Layout, AuthOrigin, Fixed, Flow, One, Origin, Var, Widget,
}
import yumemi/front/css

pub fn public() -> Layout(service.Service, blocks.Block) {
  front.layout(
    front.frame([
      front.area("header", css.Stack(gap: style.s0))
        |> front.with_pin(css.Top)
        |> front.with_area_style(style.bar),
      front.area("page", css.Stack(gap: style.s2))
        |> front.with_area_style(style.page),
      front.area("footer", css.Row(gap: style.s0, wrap: False))
        |> front.with_pin(css.Bottom)
        |> front.with_area_style(style.bar),
    ])
    |> front.with_placements([
      Fixed(area: "header", block: blocks.SiteHeader, cell: Flow),
      Widget(area: "page", of: service.WidgetList, render: One(blocks.Feed)),
    ]),
  )
  |> front.with_layout_vars([
    Var("www_origin", Origin("public")),
    Var(name: "auth_origin", from: AuthOrigin),
  ])
  |> front.with_layout_pc(
    front.frame([
      front.area("header", css.Stack(gap: style.s0))
        |> front.with_pin(css.Top)
        |> front.with_area_style(style.bar),
      front.area("page", css.Stack(gap: style.s2))
        |> front.with_area_style(style.page),
      front.area("aside", css.Stack(gap: style.s1)),
      front.area("footer", css.Row(gap: style.s0, wrap: False))
        |> front.with_pin(css.Bottom)
        |> front.with_area_style(style.bar),
    ]),
  )
}
