import gen/blocks
import gen/service
import gleam/option.{None, Some}
import layout
import style
import yumemi/front.{
  type Page, ByKind, Fixed, Flow, Path, Query, Session, SubjectHandle, Var,
  Widget,
}
import yumemi/front/css

pub fn page() -> Page(service.Service, blocks.Block) {
  front.page(
    layout.public(),
    front.frame([
      front.area("page", css.Stack(gap: style.s2))
        |> front.with_area_style(style.page),
      front.area("rail", css.Stack(gap: style.s1)),
      front.area("article-dialog", css.Stack(gap: style.s1))
        |> front.with_pin(css.Overlay),
    ])
      |> front.with_placements([
        Fixed(area: "page", block: blocks.Article, cell: Flow),
        Fixed(area: "article-dialog", block: blocks.Summary, cell: Flow),
        Fixed(area: "page", block: blocks.Notice, cell: Flow),
        Widget(
          area: "rail",
          of: service.WidgetList,
          render: ByKind(by: "kind", table: [
            #("Article", blocks.RowArticle),
            #("Summary", blocks.RowSummary),
          ]),
        ),
      ])
      |> front.with_template([["page"], ["rail"]]),
  )
  |> front.with_of(service.ArticleRead)
  |> front.with_theme("theme")
  |> front.with_vars([
    Var("widget", Query("widget")),
    Var("slug", from: Path("slug")),
    Var("view_only", from: Path("slug")),
    Var(name: "term", from: Query("term")),
    Var("subject_handle", Session(SubjectHandle)),
  ])
  |> front.with_pc(
    front.frame([
      front.area("page", css.Stack(gap: style.s2))
        |> front.with_area_style(style.page),
      front.area("rail", css.Stack(gap: style.s1)),
      front.area("aside", css.Stack(gap: style.s1)),
      front.area("article-dialog", css.Stack(gap: style.s1))
        |> front.with_pin(css.Overlay),
    ]),
  )
}
