import gen/blocks
import gen/service
import gleam/option.{None}
import style
import yumemi/front.{type Layout}
import yumemi/front/css

pub fn public() -> Layout(service.Service, blocks.Block) {
  front.layout(
    front.frame([
      front.area("page", css.Stack(gap: css.Px(0.0)))
      |> front.with_area_style(style.page),
    ]),
  )
}
