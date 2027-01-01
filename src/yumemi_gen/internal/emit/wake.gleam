//// Per-row scheduled wake emission (`server.wakes`).
////
//// Each `Wake(service:, query:)` maps to an `EachDue` job on the fixed per-minute schedule `* * * * *`.
//// Postgres rows and timestamps are the source of truth at 1-minute granularity.
//// The synthesized entry is merged into `server.cron` so it flows through the same shell, job,
//// and deploy-target (`targets.json`) pipeline: Workers Cron Triggers and Scheduler
//// `cron(* * * * ? *)` each get the rule, and the cron lease (`framework/cron_lease`) ensures
//// a single execution even when both targets fire. If `server.cron` already has `* * * * *`,
//// the jobs are appended to that row instead of duplicating the schedule.
////
//// Article 79 (exit 4): `service` does not exist, or the same `(service, query)` is listed twice.
//// An `EachDue` in `server.cron` with the same read as a wake emits a warning (exit 0) because
//// the per-minute wake already picks up the same rows.
//// Article 80 (exit 3): missing SQL -- neither an app query `db/queries/<service>/<query>.sql`
//// nor a `pub const <query>: q.Select` in the service module exists.

import gleam/list
import yumemi_gen/internal/model.{type App}
import yumemi_gen/internal/stop.{type Note, Note}

/// Fixed per-minute cron expression (5-field Workers syntax, UTC); not user-configurable.
pub const schedule = "* * * * *"

/// Returns `server.cron` merged with `wakes` (unchanged when `wakes` is empty).
pub fn cron(app: App) -> List(model.Cron) {
  case jobs(app) {
    [] -> app.server.cron
    woken -> {
      let has_minute =
        list.any(app.server.cron, fn(row) { row.schedule == schedule })
      case has_minute {
        True ->
          list.map(app.server.cron, fn(row) {
            case row.schedule == schedule {
              True ->
                model.Cron(
                  schedule: schedule,
                  jobs: list.append(
                    row.jobs,
                    list.filter(woken, fn(job) { !list.contains(row.jobs, job) }),
                  ),
                )
              False -> row
            }
          })
        False ->
          list.append(app.server.cron, [
            model.Cron(schedule: schedule, jobs: woken),
          ])
      }
    }
  }
}

fn jobs(app: App) -> List(model.CronJob) {
  app.server.wakes
  |> list.map(fn(wake) {
    model.EachDue(service: wake.service, query: wake.query)
  })
  |> list.unique
}

// ── Articles 79 & 80 ─────────────────────────────────────────────────────────

/// Validates articles 79 and 80. `app_queries` holds the app's `db/queries/**` entries
/// (keys without `.sql`). Returns nothing for apps without `wakes`.
pub fn notes(app: App, app_queries: List(#(String, String))) -> List(Note) {
  let wakes = app.server.wakes
  let services = list.map(app.services, fn(service) { service.module })
  let declared = fn(wake: model.Wake) {
    list.any(app.services, fn(service) {
      service.module == wake.service
      && list.any(service.queries, fn(named) { named.name == wake.query })
    })
  }
  let doubled =
    list.filter(list.unique(wakes), fn(wake) {
      list.length(list.filter(wakes, fn(other) { other == wake })) > 1
    })
    |> list.map(fn(wake) {
      Note(
        class: stop.Conflict,
        text: "server.gleam: wakes lists "
          <> label(wake)
          <> " twice (article 79) — a read is run once",
      )
    })
  let per_wake =
    list.unique(wakes)
    |> list.flat_map(fn(wake) {
      case list.contains(services, wake.service) {
        False -> [
          Note(
            class: stop.Conflict,
            text: "server.gleam: wakes "
              <> label(wake)
              <> " names no Service: "
              <> wake.service
              <> " (article 79)",
          ),
        ]
        True ->
          case
            declared(wake)
            || list.any(app_queries, fn(pair) {
              pair.0 == wake.service <> "/" <> wake.query
            })
          {
            True -> []
            False -> [
              Note(
                class: stop.Missing,
                text: "server.gleam: wakes "
                  <> label(wake)
                  <> " has no SQL: db/queries/"
                  <> wake.service
                  <> "/"
                  <> wake.query
                  <> ".sql (or pub const "
                  <> wake.query
                  <> ": q.Select in the Service's module) (article 80) — hole $1 is the wake's scheduled time; return the id column for each row",
              ),
            ]
          }
      }
    })
  let absorbed =
    list.flat_map(app.server.cron, fn(row) {
      list.filter_map(row.jobs, fn(job) {
        case job {
          model.EachDue(service: service, query: query) ->
            case
              row.schedule != schedule
              && list.contains(
                wakes,
                model.Wake(service: service, query: query),
              )
            {
              True ->
                Ok(Note(
                  class: stop.Warning,
                  text: "server.gleam: cron \""
                    <> row.schedule
                    <> "\" EachDue(service: \""
                    <> service
                    <> "\", query: \""
                    <> query
                    <> "\") is the same read as wakes (article 79) — the per-minute wake picks up the same rows; remove that row",
                ))
              False -> Error(Nil)
            }
          _ -> Error(Nil)
        }
      })
    })
  list.flatten([doubled, per_wake, absorbed])
}

fn label(wake: model.Wake) -> String {
  "Wake(service: \"" <> wake.service <> "\", query: \"" <> wake.query <> "\")"
}
