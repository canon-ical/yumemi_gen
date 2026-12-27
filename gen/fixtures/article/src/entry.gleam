// ★ src/entry.gleam ── 人が来る入口の群。prefix 以外の URL は Service と Entity から生成する。
import yumemi/entry.{
  type Entry, All, Anonymous, AnySubject, Authenticated, ReadOnly, Subjects,
}

pub type Subject {
  Staff
}

pub type Host {
  PublicHost
  AdminHost
}

pub fn entries() -> List(Entry(Subject, Host)) {
  [
    entry.http("public", [PublicHost], "/api")
      |> entry.with_admit(Anonymous)
      |> entry.with_services(All),
    entry.http("admin", [AdminHost], "/api/admin")
      |> entry.with_subjects(Subjects([Staff]))
      |> entry.with_services(All),
  ]
}
