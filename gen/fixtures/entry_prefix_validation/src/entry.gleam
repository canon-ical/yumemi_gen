import yumemi/entry.{type Entry, All, Anonymous, AnySubject, NoPages}

pub type Subject {
  Guest
}

pub type Host {
  ValidHost
  MissingHost
  InvalidHost
  SpacedHost
}

pub fn entries() -> List(Entry(Subject, Host)) {
  [
    entry.http("valid", [ValidHost], "/api/admin")
      |> entry.with_admit(Anonymous)
      |> entry.with_services(All)
      |> entry.with_pages(NoPages),
    entry.http("missing", [MissingHost], "")
      |> entry.with_admit(Anonymous)
      |> entry.with_services(All)
      |> entry.with_pages(NoPages),
    entry.http("invalid", [InvalidHost], "api")
      |> entry.with_admit(Anonymous)
      |> entry.with_services(All)
      |> entry.with_pages(NoPages),
    entry.http("spaced", [SpacedHost], "/api admin")
      |> entry.with_admit(Anonymous)
      |> entry.with_services(All)
      |> entry.with_pages(NoPages),
  ]
}
