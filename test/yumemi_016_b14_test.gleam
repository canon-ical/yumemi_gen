//// 0.16.0 cron Args windows (`Windowed`): computed by the runtime from the scheduled wakeup time `at`.
//// Tests generated output and rules 81-82 here; boundary dates, cross-target parity, and late-wakeup behavior
//// run in `yumemi_016_b14_check.mjs` (child Node). Full baseline fixture diff is verified separately.
////

import gleam/list
import gleam/string
import gleeunit/should
import simplifile
import yumemi_gen
import yumemi_gen/internal/stop

const fixture = "gen/fixtures/lambda_target"

@external(javascript, "./yumemi_s1_test_ffi.mjs", "copy_app")
fn copy_app(from: String) -> String

@external(javascript, "./yumemi_s1_test_ffi.mjs", "remove_app")
fn remove_app(dir: String) -> Nil

@external(javascript, "./yumemi_s1_test_ffi.mjs", "edit")
fn edit(dir: String, path: String, from: String, to: String) -> Bool

@external(javascript, "./yumemi_016_b14_test_ffi.mjs", "b14_check")
fn b14_check() -> String

/// Replace `article_title` Args with window fields (previous day, previous month, retention, purge, scheduled time).
const time_args = #(
  "Args(slug: Slug)",
  "Args(day: Date, month: Option(Date), purge_before: Datetime, swept_before: Datetime, now: Datetime)",
)

const time_imports = #(
  "import gen/types/title.{type Title}\n",
  "import gen/types/title.{type Title}\nimport gleam/option.{type Option}\nimport yumemi/time.{type Date, type Datetime}\n",
)

const all_windows =
  "server.PreviousDay(arg: \"day\", zone: \"Asia/Tokyo\"), server.PreviousMonth(arg: \"month\", zone: \"Asia/Tokyo\"), server.MonthsBefore(arg: \"purge_before\", months: 13, zone: \"Asia/Tokyo\"), server.HoursBefore(arg: \"swept_before\", hours: 24), server.ScheduledAt(arg: \"now\")"

/// Copy `lambda_target`, give `article_title` window Args, add `jobs` to `0 16 * * *`, and return `(files, notes)`.
fn generated(
  service: List(#(String, String)),
  jobs: String,
) -> #(List(#(String, String)), List(String)) {
  let dir = copy_app(fixture)
  list.each(service, fn(item) {
    edit(dir, "src/service/article_title.gleam", item.0, item.1)
    |> should.be_true
  })
  edit(
    dir,
    "src/server.gleam",
    "  server.Cron(schedule: \"0 16 * * *\", jobs: [\n",
    "  server.Cron(schedule: \"0 16 * * *\", jobs: [\n" <> jobs,
  )
  |> should.be_true
  let assert Ok(#(files, notes)) = yumemi_gen.generate(dir)
  remove_app(dir)
  #(
    list.map(files, fn(file) { #(file.path, file.text) }),
    list.map(notes, stop.line),
  )
}

fn windowed(windows: String) -> String {
  "    server.Windowed(service: \"article_title\", windows: ["
  <> windows
  <> "]),\n"
}

fn text_of(files: List(#(String, String)), path: String) -> String {
  let assert Ok(#(_, text)) = list.find(files, fn(file) { file.0 == path })
  text
}

/// Filter to rule 81/82 and pending-window diagnostics.
fn clause(notes: List(String)) -> List(String) {
  list.filter(notes, fn(line) {
    string.contains(line, "(article 81)")
    || string.contains(line, "(article 82)")
    || string.contains(line, "B14")
  })
}

/// All 13 checks (window values, generation, both shells, late wakeup, retry, single-run, untargeted app, report) pass.
pub fn windows_on_both_shells_test() {
  let out = b14_check()
  string.split(out, "\n")
  |> list.filter(fn(line) { !string.starts_with(line, "ok ") })
  |> should.equal([])
  string.split(out, "\n") |> list.length |> should.equal(13)
}

/// `Windowed` emits `titleArticle` calling `cron.windowed` with windows in Args field order (not declaration order)
/// and registers it under `0 16 * * *` in both shells, with no exit-1 pending diagnostic.
pub fn windowed_emits_the_job_test() {
  let #(files, notes) =
    generated(
      [time_args, time_imports],
      windowed(
        "server.ScheduledAt(arg: \"now\"), server.PreviousMonth(arg: \"month\", zone: \"Asia/Tokyo\"), server.PreviousDay(arg: \"day\", zone: \"Asia/Tokyo\"), server.MonthsBefore(arg: \"purge_before\", months: 13, zone: \"Asia/Tokyo\"), server.HoursBefore(arg: \"swept_before\", hours: 24)",
      ),
    )
  clause(notes) |> should.equal([])
  string.contains(
    text_of(files, "src/gen/cron_runtime.mjs"),
    "export async function titleArticle(db,env,at=new Date().toISOString(),invokeImpl=invoke,schedule=null) {\n return cron.windowed({record:byName.article_title,windows:[['day','previous_day','Asia/Tokyo',null],['month','previous_month','Asia/Tokyo',null],['purge_before','months_before','Asia/Tokyo',13],['swept_before','hours_before',null,24],['now','scheduled_at',null,null]],db,env,at,invoke:invokeImpl,schedule,job:'titleArticle'});\n}\n",
  )
  |> should.be_true
  string.contains(
    text_of(files, "src/gen/shell.mjs"),
    "  if(controller.cron==='0 16 * * *') execution.waitUntil(Promise.all([titleArticle(db,t,at,undefined,controller.cron),listArticle(db,t,at,undefined,controller.cron)]));\n",
  )
  |> should.be_true
  string.contains(
    text_of(files, "src/gen/shell.lambda.mjs"),
    "  if(cron==='0 16 * * *') work.push(titleArticle(db,t,at,undefined,cron),listArticle(db,t,at,undefined,cron));\n",
  )
  |> should.be_true
}

/// Rule 81 (exit 4): Args/window mismatch, incompatible types, `months`/`hours` < 1, or overlap with `Hooked`.
pub fn windowed_fields_clause_test() {
  let head =
    "[exit 4 contradiction] server.gleam: Windowed(service: \"article_title\") "
  // Missing field, duplicate field, and unmapped field
  let #(_, notes) =
    generated(
      [time_args, time_imports],
      windowed(
        "server.PreviousDay(arg: \"day\", zone: \"Asia/Tokyo\"), server.PreviousDay(arg: \"day\", zone: \"Asia/Tokyo\"), server.PreviousMonth(arg: \"month\", zone: \"Asia/Tokyo\"), server.MonthsBefore(arg: \"purge_before\", months: 13, zone: \"Asia/Tokyo\"), server.HoursBefore(arg: \"swept_before\", hours: 24), server.ScheduledAt(arg: \"later\")",
      ),
    )
  clause(notes)
  |> should.equal([
    head <> "field day has 2 windows (article 81)",
    head <> "window field later is not in the Service's Args (article 81)",
    head
      <> "Args field now has no window (Windowed fills every Args field with a window) (article 81) — keep Hooked if a field cannot be made from a window",
  ])
  // Incompatible types (Datetime window on Date field, PreviousMonth on Datetime field) and zero months/hours
  let #(_, notes) =
    generated(
      [time_args, time_imports],
      windowed(
        "server.ScheduledAt(arg: \"day\"), server.PreviousMonth(arg: \"month\", zone: \"Asia/Tokyo\"), server.MonthsBefore(arg: \"purge_before\", months: 0, zone: \"Asia/Tokyo\"), server.HoursBefore(arg: \"swept_before\", hours: 0), server.PreviousMonth(arg: \"now\", zone: \"Asia/Tokyo\")",
      ),
    )
  let typed =
    " does not fit the window's type (PreviousDay is Date, PreviousMonth is Option(Date), and MonthsBefore, HoursBefore and ScheduledAt are Datetime, all from yumemi/time) (article 81)"
  clause(notes)
  |> should.equal([
    head <> "field day" <> typed,
    head <> "field now" <> typed,
    head
      <> "field purge_before: months of MonthsBefore is less than 1: 0 (article 81)",
    head
      <> "field swept_before: hours of HoursBefore is less than 1: 0 (article 81)",
  ])
  // Overlapping the same Service with `Hooked` (JS job name collision)
  let #(_, notes) =
    generated(
      [time_args, time_imports],
      windowed(all_windows)
        <> "    server.Hooked(service: \"article_title\", hook: \"list_args\"),\n",
    )
  clause(notes)
  |> should.equal([
    head
    <> "overlaps a Windowed with a different window or a Hooked (a Service has one window) (article 81) — for the same window, list it the same way for each wake expression",
  ])
}

/// Rule 82 (exit 4): `zone` must be a valid IANA timezone name (rejects offsets, abbreviations, unknown names; suggests casing).
pub fn windowed_zone_clause_test() {
  let #(_, notes) =
    generated(
      [time_args, time_imports],
      windowed(
        "server.PreviousDay(arg: \"day\", zone: \"+09:00\"), server.PreviousMonth(arg: \"month\", zone: \"asia/tokyo\"), server.MonthsBefore(arg: \"purge_before\", months: 13, zone: \"Nowhere/Land\"), server.HoursBefore(arg: \"swept_before\", hours: 24), server.ScheduledAt(arg: \"now\")",
      ),
    )
  let head =
    "[exit 4 contradiction] server.gleam: Windowed(service: \"article_title\") field "
  let not_iana =
    "is not an IANA time zone name (article 82) — write it like \"Asia/Tokyo\"; offsets and abbreviations are not accepted"
  clause(notes)
  |> should.equal([
    head <> "day zone \"+09:00\" " <> not_iana,
    head
      <> "month zone \"asia/tokyo\" is not the canonical IANA time zone name (article 82) — write \"Asia/Tokyo\"",
    head <> "purge_before zone \"Nowhere/Land\" " <> not_iana,
  ])
  // DST-observing zones and UTC pass
  let #(_, notes) =
    generated(
      [time_args, time_imports],
      windowed(
        "server.PreviousDay(arg: \"day\", zone: \"America/New_York\"), server.PreviousMonth(arg: \"month\", zone: \"Europe/London\"), server.MonthsBefore(arg: \"purge_before\", months: 1, zone: \"UTC\"), server.HoursBefore(arg: \"swept_before\", hours: 1), server.ScheduledAt(arg: \"now\")",
      ),
    )
  clause(notes) |> should.equal([])
}

/// In apps without declared targets, the Workers shell passes scheduled time and imports `scheduledAt` only for windowed jobs;
/// non-windowed job calls remain unchanged.
pub fn windowed_without_targets_test() {
  let dir = copy_app(fixture)
  edit(dir, "src/service/article_title.gleam", time_args.0, time_args.1)
  |> should.be_true
  edit(dir, "src/service/article_title.gleam", time_imports.0, time_imports.1)
  |> should.be_true
  edit(
    dir,
    "src/server.gleam",
    "pub const targets: List(server.Target) = [\n  server.Workers,\n  server.Lambda(faces: []),\n]\n",
    "",
  )
  |> should.be_true
  edit(
    dir,
    "src/server.gleam",
    "  server.Cron(schedule: \"0 16 * * *\", jobs: [\n",
    "  server.Cron(schedule: \"0 16 * * *\", jobs: [\n" <> windowed(all_windows),
  )
  |> should.be_true
  let assert Ok(#(files, notes)) = yumemi_gen.generate(dir)
  remove_app(dir)
  let files = list.map(files, fn(file) { #(file.path, file.text) })
  clause(list.map(notes, stop.line)) |> should.equal([])
  let shell = text_of(files, "src/gen/shell.mjs")
  string.contains(
    shell,
    "import { scheduledAt } from '../../yumemi/yumemi/server/seed.mjs';\n",
  )
  |> should.be_true
  string.contains(
    shell,
    "  if(controller.cron==='0 16 * * *') execution.waitUntil(Promise.all([titleArticle(db,t,scheduledAt(controller.scheduledTime)),listArticle(db,t)]));\n",
  )
  |> should.be_true
  string.contains(shell, "const at=scheduledAt") |> should.be_false
  string.contains(
    text_of(files, "src/gen/cron_runtime.mjs"),
    "export async function titleArticle(db,env,at=new Date().toISOString(),invokeImpl=invoke) {\n return cron.windowed({record:byName.article_title,windows:[",
  )
  |> should.be_true
}

/// Apps without `Windowed` (unmodified `lambda_target`) match the committed fixture byte-for-byte.
pub fn undeclared_app_keeps_the_fixture_test() {
  let dir = copy_app(fixture)
  let assert Ok(#(files, notes)) = yumemi_gen.generate(dir)
  remove_app(dir)
  let files = list.map(files, fn(file) { #(file.path, file.text) })
  clause(list.map(notes, stop.line)) |> should.equal([])
  [
    "src/gen/shell.mjs", "src/gen/shell.lambda.mjs", "src/gen/cron_runtime.mjs",
    "src/gen/targets.json",
  ]
  |> list.each(fn(path) {
    let assert Ok(committed) = simplifile.read(fixture <> "/" <> path)
    #(path, text_of(files, path) == committed) |> should.equal(#(path, True))
  })
}
