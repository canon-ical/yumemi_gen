//// SiteHeader Block ── 入力無しの静的ヘッダ。

import style
import yumemi/front/css
import yumemi/front/el
import yumemi/front/html

pub type In =
  Nil

pub fn view(_it: In) -> el.Element {
  html.header(css.class([style.heading]), [], [
    el.text("記事"),
    el.notice(css.class([])),
  ])
}
