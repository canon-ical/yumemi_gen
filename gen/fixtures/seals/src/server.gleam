// ★ src/server.gleam ── back の宣言(yumemi/server)。Service でない HTTP の口と、導出規則を上書きする口。
// seals(yumemi-016-b12a):lambda_target(article の back に指し先 [Workers, Lambda] と cron の式 2 つ)に、持ち主ごとの鍵 `seals` と
// Entity Chat(持ち主)・Message(本文を Chat の DEK で封じる)を足した app(面は持たない)。
import gleam/option.{None, Some}
import yumemi/server.{Anyone, Get, Party, Post, ReadSession, ScaleDown}

// 持ち主ごとの鍵(0.16.0 B12a)。KEK は秘密 KEK_A、替えの間だけ KEK_A_PREV でも開く
pub fn seals() -> List(server.Seal) {
  [
    server.seal("chat", "KEK_A", server.PerOwner(entity: "chat"))
    |> server.with_previous_kek("KEK_A_PREV"),
  ]
}

// 指し先(0.16.0)。Lambda の殻 shell.lambda.mjs と deploy の表 targets.json が出る
pub const targets: List(server.Target) = [
  server.Workers,
  server.Lambda(faces: []),
]

// cron の式は Workers の 5 欄。Lambda には EventBridge Scheduler の cron(…) に写る(第 59 条)
pub fn cron() -> List(server.Cron) {
  [
    server.cron("0 16 * * *", [
      server.Hooked(service: "article_list", hook: "list_args"),
    ]),
    server.cron("*/15 * * * MON-FRI", [
      server.Hooked(service: "article_list", hook: "list_args"),
    ]),
  ]
}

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
    server.hook("list_args", "hooks"),
  ]
}

// 画像の variant(0.12 段 C)── 頁の色の地の画像の URL は生成物 gen/media の theme_background で組む
pub fn media() -> server.Media {
  server.media("/media", [
    server.image_variant("w1600", 1600),
  ])
  |> server.with_theme_background("w1600")
}
