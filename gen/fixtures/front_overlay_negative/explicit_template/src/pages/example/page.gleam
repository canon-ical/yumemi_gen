import gleam/option.{None}
import yumemi/front.{type Page}
import yumemi/front/css

pub fn page() -> Page(Nil, Nil) {
  front.page(
    None,
    front.frame([
      front.area("article-dialog", css.Stack(gap: css.Px(0.0)))
      |> front.with_pin(css.Overlay),
    ])
      |> front.with_template([["article-dialog"]]),
  )
}
