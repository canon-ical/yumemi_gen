// ★ src/server.gleam ── back の宣言(yumemi/server)。Service でない HTTP の口と、導出規則を上書きする口。
import gleam/option.{None, Some}
import yumemi/server.{
  Anyone, Contain, Cover, Declare, Get, NeedsDeclared, Party, Post, ReadSession,
  ScaleDown,
}

pub fn attached() -> List(server.Attached) {
  [
    server.attached("fixture_browser", Get, "/fixture/browser"),
    server.attached("fixture_sync", Post, "/fixture/sync")
      |> server.with_who(Party),
    server.attached("blob_copy", Post, "/api/blobs") |> server.with_who(Party),
    server.attached("fixture_session", Get, "/fixture/session"),
    server.attached("fixture_declare", Post, "/fixture/declare"),
    server.attached("fixture_media", Get, "/media/:key"),
  ]
}

// 機関を framework が持つ口の役。面の門(`gen/gate.mjs`)は `ReadSession` の口で session を読む
pub const attached_roles: List(server.AttachedRole) = [
  ReadSession(attached: "fixture_session"),
  Declare(attached: "fixture_declare", kind: "adult"),
  NeedsDeclared(attached: "fixture_media", kind: "adult"),
]

// browser の署名 cookie(0.12)── payload の id がユニークの印、申告は種類ごとの欄
pub fn browser() -> server.BrowserCookie {
  server.browser_cookie("_fx", "FIXTURE_BROWSER_KEY", 400)
  |> server.with_declarations([
    server.declaration("adult", "adult_declared_at", 395),
    server.declaration("region", "region_declared_at", 30),
  ])
}

// 同意の種類(0.12)── 要件と門の Consented / ConsentedFor の綴りを生成器が止める
pub const consents: List(String) = ["use", "handling", "identity"]

// 画像の variant(0.12)── 生成器が面ごとに src/gen/media.gleam を書く
pub fn media() -> server.Media {
  server.media("/media", [
    server.image_variant("thumb", 400)
      |> server.with_height(400)
      |> server.with_fit(Cover),
    server.image_variant("w800", 800),
    server.image_variant("w1600", 1600) |> server.with_fit(Contain),
  ])
  |> server.with_theme_background("w1600")
}

// attached の口の実装(★ の hooks.mjs、生成の http_runtime.mjs が名で引く)
pub fn hooks() -> List(server.Hook) {
  [
    server.hook("attached_fixture_browser", "hooks"),
    server.hook("attached_fixture_sync", "hooks"),
    server.hook("attached_blob_copy", "hooks"),
    server.hook("attached_fixture_media", "hooks"),
  ]
}
