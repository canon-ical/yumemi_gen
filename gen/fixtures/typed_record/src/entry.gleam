// ★ src/entry.gleam ── 入口は 1 つ。Host の variant の名(`ApiHost`)は入口の名(`api`)と違う。
import yumemi/entry.{type Entry, All, Anonymous, AnySubject, NoPages}

pub type Subject {
  Guest
}

pub type Host {
  ApiHost
}

pub fn entries() -> List(Entry(Subject, Host)) {
  [
    entry.http("api", [ApiHost], "/api")
    |> entry.with_admit(Anonymous)
    |> entry.with_services(All)
    |> entry.with_pages(NoPages),
  ]
}
