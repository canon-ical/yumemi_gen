import yumemi/entry.{type Entry, All, Anonymous, AnySubject, NoPages}

pub type Subject {
  Guest
}

pub type Host {
  TestHost
}

pub fn entries() -> List(Entry(Subject, Host)) {
  [
    entry.http("test", [TestHost], "/test")
    |> entry.with_admit(Anonymous)
    |> entry.with_services(All)
    |> entry.with_pages(NoPages),
  ]
}
