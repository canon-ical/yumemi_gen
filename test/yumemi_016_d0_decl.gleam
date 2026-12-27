//// The subject of the yumemi-016-d0 test: a copy of `src/server.gleam` that uses every declaration type. The module is
//// type-checked by `gleam test`, and `yumemi_016_d0_test` feeds the text of the same file to the reader. Every opaque
//// type is declared with its `pub fn` builder (the 1.0 form).

import yumemi/server

pub fn targets() -> List(server.Target) {
  [
    server.Workers,
    server.Lambda(faces: [server.face_entry("www", "worker/entry")]),
  ]
}

pub fn reads() -> List(server.ManualRead) {
  [
    server.read("note_list", "by_tag", "List(note.Note)")
      |> server.with_read_args([#("tag", "String")])
      |> server.with_read_imports(["entity/note"])
      |> server.with_read_hook("decode_notes"),
    server.read("note_list", "recent", "List(note.Note)")
      |> server.with_read_imports(["entity/note"]),
  ]
}

pub fn verbs() -> List(server.ManualVerb) {
  [
    server.manual_verb("note_edit", "touch", "touch")
    |> server.with_verb_args([#("id", "String"), #("at", "yumemi.At")])
    |> server.with_verb_lock(True)
    |> server.with_verb_checks(["note_exists"]),
  ]
}

pub fn wakes() -> List(server.Wake) {
  [server.wake("note_edit", "due")]
}

pub fn quotas() -> List(server.Quota) {
  [
    server.quota("search", ["note_list"], "Asia/Tokyo")
    |> server.with_party_limit(500)
    |> server.with_browser_limit(100),
  ]
}

pub const before: List(server.Before) = [server.Before(hook: "early")]

pub fn challenge() -> server.Challenge {
  server.challenge("cf_token", "TURNSTILE_SECRET", "CHALLENGE_PROVIDER")
}

pub fn systems() -> List(server.System) {
  [
    server.system("crm", [
      server.system_method("note", "note_read", ["id", "title"]),
    ]),
  ]
}

pub fn connectors() -> List(server.Connector) {
  [
    server.connector("crm", [
      server.Fetch(name: "lookup", module: "crm", js: "lookup", arity: 1),
      server.SystemCall(name: "note", system: "crm", method: "note"),
    ]),
  ]
}

pub fn blobs() -> server.Blobs {
  server.blobs("MEDIA")
  |> server.with_record_party(True)
  |> server.with_blob_access([
    server.blob_access("note", "note_read", ["images"]),
  ])
}

pub fn seals() -> List(server.Seal) {
  [
    server.seal("chat", "KEK_A", server.PerOwner(entity: "note"))
      |> server.with_previous_kek("KEK_A_PREV"),
    server.seal("memo", "KEK_B", server.PerOwner(entity: "note")),
  ]
}

pub const failures: List(server.Failure) = [
  server.Status(code: "quota_exceeded", status: 429),
  server.Constraint(name: "note_title_key", code: "title_taken"),
]

pub fn cron() -> List(server.Cron) {
  [
    server.cron("0 16 * * *", [
      server.Hooked(service: "note_edit", hook: "early"),
      server.Windowed(service: "note_edit", windows: [
        server.PreviousDay(arg: "day", zone: "Asia/Tokyo"),
        server.PreviousMonth(arg: "month", zone: "Asia/Tokyo"),
        server.MonthsBefore(arg: "purge", months: 13, zone: "Asia/Tokyo"),
        server.HoursBefore(arg: "before", hours: 24),
        server.ScheduledAt(arg: "now"),
      ]),
      server.Rekey(seal: "chat"),
    ]),
  ]
}

pub const intake: List(server.Intake) = [
  server.EmptyIsNone(service: "note_create"),
  server.Idempotent(service: "note_create", enabled: False),
  server.Origins(entry: "api", env: "API_ORIGINS"),
]

pub fn hooks() -> List(server.Hook) {
  [server.hook("early", "hooks"), server.hook("decode_notes", "hooks")]
}

pub fn browser() -> server.BrowserCookie {
  server.browser_cookie("b", "BROWSER_KEY", 365)
  |> server.with_declarations([
    server.declaration("adult", "a", 30),
    server.declaration("terms", "t", 30) |> server.with_consent("terms_v1"),
  ])
}

pub const consents: List(String) = ["terms_v1"]
