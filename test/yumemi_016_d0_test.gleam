//// Declaration types in `yumemi/server` for targets and backend extensions, parsed by the reader into the
//// `gen/model` representation. Checks that supported constructs parse and generate without pending-feature
//// errors, and that legacy declarations continue to work unchanged.

import glance
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleeunit/should
import simplifile
import yumemi_gen/internal/model
import yumemi_gen/internal/reader
import yumemi_gen/internal/reader/cms
import yumemi_gen/internal/reader/server as server_reader
import yumemi_gen/internal/source
import yumemi_gen/internal/stop

const fixture = "gen/fixtures/notes"

const decl = "test/yumemi_016_d0_decl.gleam"

fn unit(path: String, text: String) -> source.Unit {
  let assert Ok(module) = glance.module(text)
  source.Unit(path: path, text: text, module: module)
}

/// Replaces the server file in the `notes` fixture copy with `text`.
fn with_server(text: String) -> List(source.Unit) {
  let assert Ok(units) = source.load(fixture)
  list.append(list.filter(units, fn(item) { item.path != "server" }), [
    unit("server", text),
  ])
}

fn server_of(units: List(source.Unit)) -> model.Server {
  let assert Ok(app) = reader.read(units)
  app.server
}

fn pending(units: List(source.Unit)) -> List(String) {
  let assert Ok(app) = reader.read(units)
  server_reader.pending_notes(app) |> list.map(stop.line)
}

// -- All constructs in one declaration -----------------------------------------

/// Reader parses the full type-checked declaration (`yumemi_016_d0_decl`) into the model.
pub fn declaration_reads_into_model_test() {
  let assert Ok(text) = simplifile.read(decl)
  let server = server_of(with_server(text))
  server.targets
  |> should.equal(
    Some([
      model.WorkersTarget,
      model.LambdaTarget(faces: [
        model.FaceEntry(face: "www", module: "worker/entry"),
      ]),
    ]),
  )
  list.map(server.reads, fn(read) { read.query }) |> should.equal(["by_tag"])
  server.generated_reads
  |> should.equal([
    model.Read(
      service: "note_list",
      query: "recent",
      args: [],
      returns: "List(note.Note)",
      imports: ["entity/note"],
    ),
  ])
  server.verbs
  |> should.equal([
    model.ManualVerb(
      service: "note_edit",
      name: "touch",
      query: "touch",
      args: [#("id", "String"), #("at", "yumemi.At")],
      lock: True,
      checks: ["note_exists"],
    ),
  ])
  server.wakes |> should.equal([model.Wake(service: "note_edit", query: "due")])
  server.quotas
  |> should.equal([
    model.Quota(
      name: "search",
      services: ["note_list"],
      party: 500,
      browser: 100,
      zone: "Asia/Tokyo",
    ),
  ])
  server.before |> should.equal(["early"])
  server.challenge
  |> should.equal(
    Some(model.Challenge(
      field: "cf_token",
      secret: "TURNSTILE_SECRET",
      provider: "CHALLENGE_PROVIDER",
    )),
  )
  server.systems
  |> should.equal([
    model.System(name: "crm", methods: [
      model.SystemMethod(name: "note", service: "note_read", fields: [
        "id",
        "title",
      ]),
    ]),
  ])
  server.connectors
  |> should.equal([
    model.Connector(name: "crm", ports: [
      model.FetchPort(name: "lookup", module: "crm", js: "lookup", arity: 1),
      model.SystemPort(name: "note", system: "crm", method: "note"),
    ]),
  ])
  server.blobs
  |> should.equal(
    Some(
      model.Blobs(
        store: "MEDIA",
        record_party: True,
        orphan_hours: 24,
        reclaim: False,
        access: [
          model.BlobAccess(kind: "note", service: "note_read", fields: [
            "images",
          ]),
        ],
      ),
    ),
  )
  server.seals
  |> should.equal([
    model.Seal(
      name: "chat",
      kek: "KEK_A",
      previous: Some("KEK_A_PREV"),
      dek: model.PerOwner(entity: "note"),
    ),
    model.Seal(
      name: "memo",
      kek: "KEK_B",
      previous: None,
      dek: model.PerOwner(entity: "note"),
    ),
  ])
  server.failures
  |> should.equal([
    model.StatusFailure(code: "quota_exceeded", status: 429),
    model.ConstraintFailure(name: "note_title_key", code: "title_taken"),
  ])
  server.cron
  |> should.equal([
    model.Cron(schedule: "0 16 * * *", jobs: [
      model.HookedJob(service: "note_edit", hook: "early"),
      model.WindowedJob(service: "note_edit", windows: [
        model.PreviousDay(arg: "day", zone: "Asia/Tokyo"),
        model.PreviousMonth(arg: "month", zone: "Asia/Tokyo"),
        model.MonthsBefore(arg: "purge", months: 13, zone: "Asia/Tokyo"),
        model.HoursBefore(arg: "before", hours: 24),
        model.ScheduledAt(arg: "now"),
      ]),
      model.RekeyJob(seal: "chat"),
    ]),
  ])
  server.intake
  |> should.equal([
    model.EmptyIsNone(service: "note_create"),
    model.Idempotent(service: "note_create", enabled: False),
    model.Origins(entry: "api", env: "API_ORIGINS"),
  ])
  let assert Some(browser) = server.browser
  browser.declarations
  |> should.equal([
    model.Declaration(
      kind: "adult",
      claim: "a",
      max_age_days: 30,
      consent: None,
    ),
    model.Declaration(
      kind: "terms",
      claim: "t",
      max_age_days: 30,
      consent: Some("terms_v1"),
    ),
  ])
}

/// Every construct in the full declaration is now implemented, so no pending exit-1 notes remain.
pub fn declaration_stops_every_word_test() {
  let assert Ok(text) = simplifile.read(decl)
  let units = with_server(text)
  pending(units)
  |> should.equal([])
  // Included in `reader.notes` (exit code 1 when no other errors exist).
  let assert Ok(app) = reader.read(units)
  let notes = server_reader.notes(app)
  // All previously pending constructs (lock/checks, ConsentDeclaration, Read, challenge, systems/SystemCall, quotas, blobs, before, seals, wakes, Windowed, FaceEntry, Rekey) are implemented (14 -> 0).
  list.length(notes) |> should.equal(0)
  stop.worst(notes) |> should.equal(0)
}

// -- One construct at a time ---------------------------------------------------

/// Servers containing a single new const parse into the model without pending-feature stops.
pub fn each_word_alone_test() {
  [
    // `targets` parsing is implemented; `[Workers]` and `Lambda` both succeed.
    #("pub const targets: List(server.Target) = [server.Workers]", []),
    #("pub const targets: List(server.Target) = [server.Lambda(faces: [])]", []),
    #(
      "pub const reads: List(server.ManualRead) = [server.Read(service: \"note_list\", query: \"recent\", args: [], returns: \"List(note.Note)\", imports: [])]",
      // Entity-returning reads generate cleanly (non-Entity reads are validated in generator notes by article 68).
      [],
    ),
    #(
      "pub const verbs: List(server.ManualVerb) = [server.ManualVerb(service: \"note_edit\", name: \"touch\", query: \"touch\", args: [], lock: False, checks: [])]",
      // ManualVerb without lock/checks generates cleanly (declaration checks run in generator notes via article 63).
      [],
    ),
    #(
      "pub const wakes: List(server.Wake) = [server.Wake(service: \"note_edit\", query: \"due\")]",
      // Per-row `Wake` generates every-minute `EachDue` cleanly (Service/SQL checks run via articles 79/80).
      [],
    ),
    #(
      "pub const quotas: List(server.Quota) = [server.Quota(name: \"q\", services: [], party: 1, browser: 0, zone: \"UTC\")]",
      // Quotas generate cleanly (empty `services` is checked via article 71).
      [],
    ),
    #(
      "pub const before: List(server.Before) = [server.Before(hook: \"early\")]",
      // Pre-dispatch hooks (`before`) generate cleanly (hook/file checks run via articles 74/75).
      [],
    ),
    #(
      "pub const challenge: server.Challenge = server.Challenge(field: \"t\", secret: \"S\", provider: \"P\")",
      // Human verification (`challenge`) generates cleanly.
      [],
    ),
    #(
      "pub const browser: server.BrowserCookie = server.BrowserCookie(cookie: \"b\", key_binding: \"K\", max_age_days: 30, declarations: [server.ConsentDeclaration(kind: \"adult\", claim: \"a\", max_age_days: 30, consent: \"adult\")])",
      // Consent-backed declarations and cookie re-baking generate cleanly.
      [],
    ),
    // `systems` and `SystemCall` generate cleanly (declaration checks run via article 69).
    #(
      "pub const systems: List(server.System) = [server.System(name: \"crm\", methods: [])]",
      [],
    ),
    #(
      "pub const connectors: List(server.Connector) = [server.Connector(name: \"crm\", ports: [server.SystemCall(name: \"n\", system: \"crm\", method: \"n\")])]",
      [],
    ),
    #(
      "pub const blobs: server.Blobs = server.Blobs(store: \"MEDIA\", record_party: False, orphan_hours: 1, reclaim: False, access: [])",
      // Blob storage and authorization generate cleanly (declaration checks run via article 73).
      [],
    ),
    #(
      "pub const seals: List(server.Seal) = [server.Seal(name: \"chat\", kek: \"K\", previous: None, dek: server.PerOwner(entity: \"note\"))]",
      // Per-owner encryption (`seals`) generates cleanly (checks run via articles 76/77).
      [],
    ),
    #(
      "pub const cron: List(server.Cron) = [server.Cron(schedule: \"* * * * *\", jobs: [server.Rekey(seal: \"chat\")])]",
      // Key rotation (`Rekey`) generates cleanly (checked against `seals` via article 84).
      [],
    ),
    #(
      "pub const failures: List(server.Failure) = [server.Status(code: \"x\", status: 409)]",
      [],
    ),
    #(
      "pub const cron: List(server.Cron) = [server.Cron(schedule: \"0 16 * * *\", jobs: [server.Windowed(service: \"note_edit\", windows: [server.ScheduledAt(arg: \"now\")])])]",
      // `Windowed` generates cleanly.
      [],
    ),
    #(
      "pub const intake: List(server.Intake) = [server.EmptyIsNone(service: \"note_create\")]",
      [],
    ),
    #(
      "pub const intake: List(server.Intake) = [server.Origins(entry: \"api\", env: \"O\")]",
      [],
    ),
  ]
  |> list.each(fn(row) {
    let #(constant, expected) = row
    let text =
      "import gleam/option.{None}\nimport yumemi/server\n\npub const hooks: List(server.Hook) = [server.Hook(name: \"early\", module: \"hooks\")]\n"
      <> constant
      <> "\n"
    #(constant, pending(with_server(text)))
    |> should.equal(#(constant, expected))
  })
}

/// Apps using only legacy declarations produce empty new model fields and no pending notes.
pub fn without_new_words_nothing_stops_test() {
  let assert Ok(units) = source.load(fixture)
  pending(units) |> should.equal([])
  let server = server_of(units)
  #(
    server.targets,
    server.generated_reads,
    server.verbs,
    server.wakes,
    server.quotas,
    server.before,
    server.challenge,
    server.systems,
    server.blobs,
    server.seals,
    server.failures,
    server.intake,
  )
  |> should.equal(#(None, [], [], [], [], [], None, [], None, [], [], []))
}

/// Legacy `Declaration` defaults to `consent: None` without errors.
pub fn plain_declaration_is_not_pending_test() {
  let text =
    "import yumemi/server\n\npub const browser: server.BrowserCookie = server.BrowserCookie(cookie: \"b\", key_binding: \"K\", max_age_days: 30, declarations: [server.Declaration(kind: \"adult\", claim: \"a\", max_age_days: 30)])\n"
  let units = with_server(text)
  pending(units) |> should.equal([])
  let assert Some(browser) = server_of(units).browser
  browser.declarations
  |> should.equal([
    model.Declaration(
      kind: "adult",
      claim: "a",
      max_age_days: 30,
      consent: None,
    ),
  ])
}

/// Unparseable shapes fail with a reader Error (exit 4) naming the construct.
pub fn unreadable_new_word_is_named_test() {
  reader.read(with_server(
    "import yumemi/server\n\npub const targets: List(server.Target) = [server.Fargate]\n",
  ))
  |> should.equal(
    Error(reader.Unsupported(
      "server",
      "targets: an item that is not Workers / Lambda",
    )),
  )
  reader.read(with_server(
    "import yumemi/server\n\npub const cron: List(server.Cron) = [server.Cron(schedule: \"* * * * *\", jobs: [server.Windowed(service: \"note_edit\", windows: [server.Yesterday(arg: \"d\")])])]\n",
  ))
  |> should.equal(
    Error(reader.Unsupported(
      "server",
      "cron: a window that is not PreviousDay / PreviousMonth / MonthsBefore / HoursBefore / ScheduledAt",
    )),
  )
}

// -- `Challenged` requirement ---------------------------------------------------

/// Service `requires` `Challenged(action)` is implemented; missing `challenge` provider exits 4 (article 70).
pub fn challenged_requirement_needs_a_challenge_test() {
  let assert Ok(units) = source.load(fixture)
  let units =
    list.map(units, fn(item) {
      case item.path {
        "service/note_create" ->
          unit(
            item.path,
            "import yumemi/require\n"
              <> item.text
              <> "\npub const requires = [require.Challenged(action: \"signup\")]\n",
          )
        _ -> item
      }
    })
  let assert Ok(app) = reader.read(units)
  cms.notes(app, units)
  |> list.map(stop.line)
  |> list.filter(fn(text) { string.contains(text, "Challenged") })
  |> should.equal([
    "[exit 4 contradiction] service.note_create requires Challenged: no provider is declared (article 70) — write pub const challenge: server.Challenge in src/server.gleam",
  ])
}
