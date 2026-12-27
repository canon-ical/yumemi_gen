// ★ public/src/gate.gleam ── 面の門(0.12)。申告・同意・CSP・数える口を全部宣言する
import gleam/option.{Some}
import yumemi/gate.{
  ClientAt, ConnectSrc, Consented, Declared, Exact, FrameSrc, FromQuery, ImgSrc,
  MediaSrc, NavKind, Path, Prefix, Previous, RedirectBack, Referrer, SafeParam,
  Slug, Store, ToSignIn, WhenDeclared,
}

pub fn gate() -> gate.Gate {
  gate.new(
    gate.sign_in("/auth/sign-in")
    |> gate.with_fallback_origin("https://auth.example"),
  )
  |> gate.with_rules([
    gate.rule([Exact("/status")], [
      Declared(kind: "adult", fail: RedirectBack(location: "/", param: "next")),
    ]),
    gate.rule([Prefix("/article")], [
      Consented(kind: "use", fail: ToSignIn(status: 302, back: True)),
    ]),
  ])
  |> gate.with_redirects([
    gate.redirect(
      [Exact("/status")],
      WhenDeclared("region"),
      SafeParam(param: "returnTo", fallback: "/status"),
    ),
  ])
  |> gate.with_csp([
    gate.csp([Prefix("/article")], [
      FrameSrc(["frames.example", "*.video.example"]),
      ImgSrc(["img.example"]),
    ]),
    gate.csp([Exact("/status")], [
      ConnectSrc(["api.example"]),
      MediaSrc(["media.example"]),
    ]),
  ])
  |> gate.with_pageview(
    gate.pageview(
      [Prefix("/article"), Exact("/status")],
      [
        NavKind,
        ClientAt,
        Path,
        Previous,
        Referrer,
        FromQuery(name: "source_key", param: "r", pattern: Slug(max: 16)),
      ],
      Store(
        resolve: Some("page_resolve"),
        rollup_by: ["section"],
        exclude_when: ["own"],
      ),
    )
    |> gate.with_only([WhenDeclared("adult")]),
  )
}
