//// Emitter for cron `Args` time windows (`server.Windowed`).
////
//// For each `Windowed(service:, windows:)` job, the generator passes a table of windows
//// ordered by the service's `Args` fields to the framework's `cron.windowed`.
//// The runtime computes windows from the scheduled time `at` using calendar arithmetic
//// (`yumemi/server/window.mjs`) so late wakes, retries, and secondary targets produce identical windows.
//// Nothing is emitted for apps that do not declare `Windowed`.
////
//// Article 81 (exit 4): `Args` fields and windows must be 1-to-1 (no missing, unknown, or duplicate fields),
//// field types must match the window (`PreviousDay`: `Date`, `PreviousMonth`: `Option(Date)`, others: `Datetime`),
//// `months` and `hours` must be >= 1, and a service cannot combine conflicting `Windowed` or `Hooked` entries.
//// Article 82 (exit 4): `zone` must be a canonical IANA time zone name (no offsets like `+09:00`, abbreviations like `JST`, or wrong casing).

import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import yumemi_gen/internal/model.{type App}
import yumemi_gen/internal/stop.{type Note, Note}

@external(javascript, "./window_ffi.mjs", "zone_read")
fn zone_read(name: String) -> String

/// Orders windows by the service's `Args` field order. Unmatched fields are dropped (article 81 rejects them).
pub fn ordered(app: App, service: String, windows: List(model.Window)) {
  case list.find(app.services, fn(item) { item.module == service }) {
    Ok(found) ->
      list.filter_map(found.args, fn(field) {
        list.find(windows, fn(window) { arg(window) == field.name })
      })
    Error(_) -> windows
  }
}

/// JS literal passed as `windows` to `cron.windowed`: `[[arg, kind, zone, n], ...]`.
pub fn literal(windows: List(model.Window)) -> String {
  "["
  <> string.join(
    list.map(windows, fn(window) {
      let #(kind, zone, n) = case window {
        model.PreviousDay(zone: zone, ..) -> #("previous_day", Some(zone), None)
        model.PreviousMonth(zone: zone, ..) -> #(
          "previous_month",
          Some(zone),
          None,
        )
        model.MonthsBefore(months: months, zone: zone, ..) -> #(
          "months_before",
          Some(zone),
          Some(months),
        )
        model.HoursBefore(hours: hours, ..) -> #(
          "hours_before",
          None,
          Some(hours),
        )
        model.ScheduledAt(..) -> #("scheduled_at", None, None)
      }
      "["
      <> quoted(arg(window))
      <> ","
      <> quoted(kind)
      <> ","
      <> option.map(zone, quoted) |> option.unwrap("null")
      <> ","
      <> option.map(n, int.to_string) |> option.unwrap("null")
      <> "]"
    }),
    ",",
  )
  <> "]"
}

fn arg(window: model.Window) -> String {
  case window {
    model.PreviousDay(arg: arg, ..)
    | model.PreviousMonth(arg: arg, ..)
    | model.MonthsBefore(arg: arg, ..)
    | model.HoursBefore(arg: arg, ..)
    | model.ScheduledAt(arg: arg) -> arg
  }
}

fn quoted(text: String) -> String {
  "'" <> text <> "'"
}

// ── Articles 81 & 82 ─────────────────────────────────────────────────────────

/// Validates articles 81 and 82. Returns nothing for apps without `Windowed`.
/// Missing services are reported by the reader, so only existing services are checked here.
pub fn notes(app: App) -> List(Note) {
  let jobs =
    list.flat_map(app.server.cron, fn(row) { row.jobs })
    |> list.unique
  list.flat_map(jobs, fn(job) {
    case job {
      model.WindowedJob(service: service, windows: windows) ->
        case list.find(app.services, fn(item) { item.module == service }) {
          Ok(found) ->
            list.flatten([
              doubled_notes(jobs, job, service),
              field_notes(found, windows),
              list.flat_map(windows, fn(window) {
                window_notes(service, window)
              }),
            ])
          Error(_) -> []
        }
      _ -> []
    }
  })
  |> list.unique
}

fn conflict(service: String, text: String) -> Note {
  Note(
    class: stop.Conflict,
    text: "server.gleam: Windowed(service: \""
      <> service
      <> "\") "
      <> cite(text, "81"),
  )
}

/// Inserts `(article N)` after the reason and before the fix suggestion (` — `).
fn cite(text: String, article: String) -> String {
  case string.split_once(text, " — ") {
    Ok(#(why, fix)) -> why <> " (article " <> article <> ") — " <> fix
    Error(_) -> text <> " (article " <> article <> ")"
  }
}

/// Checks whether a service mixes conflicting `Windowed` entries or overlaps with `Hooked` (one JS job name per service).
fn doubled_notes(
  jobs: List(model.CronJob),
  job: model.CronJob,
  service: String,
) -> List(Note) {
  let others =
    list.filter(jobs, fn(other) {
      other != job
      && case other {
        model.WindowedJob(service: name, ..)
        | model.HookedJob(service: name, ..) -> name == service
        _ -> False
      }
    })
  case others {
    [] -> []
    _ -> [
      conflict(
        service,
        "overlaps a Windowed with a different window or a Hooked (a Service has one window) — for the same window, list it the same way for each wake expression",
      ),
    ]
  }
}

/// Checks that `Args` fields and windows are 1-to-1 and that each field's type matches its window.
fn field_notes(
  service: model.Service,
  windows: List(model.Window),
) -> List(Note) {
  let name = service.module
  let names = list.map(windows, arg)
  let doubled =
    list.unique(names)
    |> list.filter(fn(field) {
      list.length(list.filter(names, fn(other) { other == field })) > 1
    })
    |> list.map(fn(field) {
      conflict(name, "field " <> field <> " has 2 windows")
    })
  let unknown =
    list.unique(names)
    |> list.filter(fn(field) {
      !list.any(service.args, fn(declared) { declared.name == field })
    })
    |> list.map(fn(field) {
      conflict(
        name,
        "window field " <> field <> " is not in the Service's Args",
      )
    })
  let missing =
    list.filter(service.args, fn(declared) {
      !list.contains(names, declared.name)
    })
    |> list.map(fn(declared) {
      conflict(
        name,
        "Args field "
          <> declared.name
          <> " has no window (Windowed fills every Args field with a window) — keep Hooked if a field cannot be made from a window",
      )
    })
  let typed =
    list.unique(windows)
    |> list.filter_map(fn(window) {
      case
        list.find(service.args, fn(declared) { declared.name == arg(window) })
      {
        Ok(declared) ->
          case shape_fits(window, declared.type_) {
            True -> Error(Nil)
            False ->
              Ok(conflict(
                name,
                "field "
                  <> declared.name
                  <> " does not fit the window's type (PreviousDay is Date, PreviousMonth is Option(Date), and MonthsBefore, HoursBefore and ScheduledAt are Datetime, all from yumemi/time)",
              ))
          }
        Error(_) -> Error(Nil)
      }
    })
  list.flatten([doubled, unknown, missing, typed])
}

fn time_shape(shape: model.TypeShape, name: String) -> Bool {
  case shape {
    model.NamedShape(module: Some("yumemi/time"), name: found, parameters: []) ->
      found == name
    _ -> False
  }
}

fn shape_fits(window: model.Window, shape: model.TypeShape) -> Bool {
  case window, shape {
    model.PreviousDay(..), _ -> time_shape(shape, "Date")
    model.PreviousMonth(..),
      model.NamedShape(
        module: Some("gleam/option"),
        name: "Option",
        parameters: [inner],
      )
    -> time_shape(inner, "Date")
    model.PreviousMonth(..), _ -> False
    _, _ -> time_shape(shape, "Datetime")
  }
}

/// Validates lower bounds for `months`/`hours` (article 81) and IANA time zone names (article 82).
fn window_notes(service: String, window: model.Window) -> List(Note) {
  let count = case window {
    model.MonthsBefore(arg: field, months: months, ..) if months < 1 -> [
      conflict(
        service,
        "field "
          <> field
          <> ": months of MonthsBefore is less than 1: "
          <> int.to_string(months),
      ),
    ]
    model.HoursBefore(arg: field, hours: hours) if hours < 1 -> [
      conflict(
        service,
        "field "
          <> field
          <> ": hours of HoursBefore is less than 1: "
          <> int.to_string(hours),
      ),
    ]
    _ -> []
  }
  let zone = case window {
    model.PreviousDay(arg: field, zone: zone)
    | model.PreviousMonth(arg: field, zone: zone)
    | model.MonthsBefore(arg: field, zone: zone, ..) ->
      zone_notes(service, field, zone)
    model.HoursBefore(..) | model.ScheduledAt(..) -> []
  }
  list.append(count, zone)
}

fn zone_notes(service: String, field: String, zone: String) -> List(Note) {
  let head =
    "server.gleam: Windowed(service: \""
    <> service
    <> "\") field "
    <> field
    <> " zone \""
    <> zone
    <> "\" "
  case zone_read(zone) {
    read if read == zone -> []
    "" -> [
      Note(
        class: stop.Conflict,
        text: head
          <> "is not an IANA time zone name (article 82) — write it like \"Asia/Tokyo\"; offsets and abbreviations are not accepted",
      ),
    ]
    read -> [
      Note(
        class: stop.Conflict,
        text: head
          <> "is not the canonical IANA time zone name (article 82) — write \""
          <> read
          <> "\"",
      ),
    ]
  }
}
