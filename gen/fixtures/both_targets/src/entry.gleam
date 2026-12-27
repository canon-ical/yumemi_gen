// ★ src/entry.gleam ── 人が来る入口の群。public は面 public(頁)を持ち、ops は面を持たない(同じ prefix の API だけ)。
import yumemi/entry.{type Entry, All, AllPages, Anonymous, AnySubject, NoPages}

pub type Subject {
  Guest
}

pub type Host {
  PublicHost
  OpsHost
}

pub fn entries() -> List(Entry(Subject, Host)) {
  [
    entry.http("public", [PublicHost], "/api")
      |> entry.with_admit(Anonymous)
      |> entry.with_services(All),
    entry.http("ops", [OpsHost], "/api")
      |> entry.with_admit(Anonymous)
      |> entry.with_services(All)
      |> entry.with_pages(NoPages),
  ]
}
