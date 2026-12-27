// ★ src/server.gleam ── back の宣言(yumemi/server)。Service でない HTTP の口と、導出規則を上書きする口。
import gleam/option.{None}
import yumemi/server.{Anyone, Get, Party, Post, ReadSession, ScaleDown}

pub fn attached() -> List(server.Attached) {
  [
    server.attached("fixture_browser", Get, "/fixture/browser"),
    server.attached("fixture_sync", Post, "/fixture/sync")
      |> server.with_who(Party),
    server.attached("blob_copy", Post, "/api/blobs") |> server.with_who(Party),
    server.attached("fixture_session", Get, "/fixture/session"),
  ]
}

// 機関を framework が持つ口の役。面の門(`gen/gate.mjs`)は `ReadSession` の口で session を読む
pub const attached_roles: List(server.AttachedRole) = [
  ReadSession(attached: "fixture_session"),
]

// attached の口の実装(★ の hooks.mjs、生成の http_runtime.mjs が名で引く)
pub fn hooks() -> List(server.Hook) {
  [
    server.hook("attached_fixture_browser", "hooks"),
    server.hook("attached_fixture_sync", "hooks"),
    server.hook("attached_blob_copy", "hooks"),
  ]
}

// 画像の variant(0.12 段 C)── 頁の色の地の画像の URL は生成物 gen/media の theme_background で組む
pub fn media() -> server.Media {
  server.media("/media", [
    server.image_variant("w1600", 1600),
  ])
  |> server.with_theme_background("w1600")
}
