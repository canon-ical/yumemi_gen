// ★ src/server.gleam ── back の宣言(yumemi/server)。
// quota(yumemi-016-b6):notes に回数の天井を足した app。読みの note_list・note_read を 1 つの天井 `search` で、session の
// party ごとに 1 日 3 回、browser の印ごとに 1 日 2 回(暦日は Asia/Tokyo の 0 時で区切る)。書きの note_create は天井 `post`
// で party ごとに 1 日 1 回、browser の印には使わせない(0)。指し先は [Workers, Lambda](Lambda の limit も数えの表を使う)。
// browser の上限が 0 より大きい天井は browser の印の宣言を要する(第 71 条)ので、申告の種類の無い印を宣言する
import yumemi/server

pub const targets: List(server.Target) = [
  server.Workers,
  server.Lambda(faces: []),
]

pub fn browser() -> server.BrowserCookie {
  server.browser_cookie("_qb", "QUOTA_BROWSER_KEY", 400)
}

pub fn quotas() -> List(server.Quota) {
  [
    server.quota("search", ["note_list", "note_read"], "Asia/Tokyo")
      |> server.with_party_limit(3)
      |> server.with_browser_limit(2),
    server.quota("post", ["note_create"], "Asia/Tokyo")
      |> server.with_party_limit(1),
  ]
}
