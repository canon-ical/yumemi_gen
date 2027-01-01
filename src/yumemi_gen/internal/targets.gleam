//// Validation rules for `server.targets` (articles 58, 59, 61, and 62; article 60 is retired).
//// Only checked for apps that declare `targets`. Apps without `targets` (`None`, defaulting to
//// `[Workers]`) produce no diagnostics and keep unchanged output.
////
//// - Article 58 (exit 4): `targets` is empty, lists a target twice, or names a `FaceEntry` whose
////   face is not an entry. A missing `FaceEntry` module file (`<face>/<module>.mjs`, resolved from
////   the face directory outside `src/` so `.mjs` does not trigger surface rules) exits 3.
//// - Article 59 (exit 4, `Lambda` apps only): a `server.cron` Workers 5-field expression does not
////   have 5 fields, sets both day and weekday to non-`*`, or uses tokens unsupported or ambiguous in
////   EventBridge Scheduler (weekdays must use SUN–SAT names, not numbers or `L`).
//// - Article 60 is retired: Durable Objects are declared per gear in `gleam.toml` under
////   `[yumemi.targets.workers]`.
//// - Article 61 (exit 4): a route, alias, or attached path starts under `<prefix>/_yumemi`, which
////   is reserved for framework endpoints (health, live, mcp, system/..., etc.). Checked on literal
////   path prefixes only; dynamic params matching `_yumemi` are not flagged because framework routes
////   are matched first.
//// - Article 62 (exit 4): a declared env var name does not match `[A-Z][A-Z0-9_]*`. For `Lambda`
////   apps, collisions with Lambda-defined names (`lambda_defined` or `AWS_*`) are also rejected.

import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import yumemi_gen/internal/emit/blobs
import yumemi_gen/internal/emit/system
import yumemi_gen/internal/emit/verb
import yumemi_gen/internal/model.{type App}
import yumemi_gen/internal/naming
import yumemi_gen/internal/stop.{type Note, Note}

/// Environment variable names defined by AWS Lambda ("Defined runtime environment variables",
/// https://docs.aws.amazon.com/lambda/latest/dg/configuration-envvars.html#configuration-envvars-runtime).
/// Includes both Reserved and Unreserved runtime-populated variables. Names starting with `AWS_` are
/// rejected by prefix check and omitted here (leading `_` names are caught earlier by `[A-Z][A-Z0-9_]*`).
///
/// Reserved: `_HANDLER`, `_X_AMZN_TRACE_ID`, `AWS_DEFAULT_REGION`, `AWS_REGION`, `AWS_EXECUTION_ENV`,
/// `AWS_LAMBDA_FUNCTION_NAME`, `AWS_LAMBDA_FUNCTION_MEMORY_SIZE`, `AWS_LAMBDA_FUNCTION_VERSION`,
/// `AWS_LAMBDA_INITIALIZATION_TYPE`, `AWS_LAMBDA_LOG_GROUP_NAME`, `AWS_LAMBDA_LOG_STREAM_NAME`,
/// `AWS_ACCESS_KEY`, `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_SESSION_TOKEN`,
/// `AWS_LAMBDA_RUNTIME_API`, `LAMBDA_TASK_ROOT`, `LAMBDA_RUNTIME_DIR`, `AWS_LAMBDA_MAX_CONCURRENCY`,
/// `AWS_LAMBDA_METADATA_API`, `AWS_LAMBDA_METADATA_TOKEN`
/// Unreserved: `LANG`, `PATH`, `LD_LIBRARY_PATH`, `NODE_PATH`, `NODE_OPTIONS`, `PYTHONPATH`,
/// `GEM_PATH`, `AWS_XRAY_CONTEXT_MISSING`, `AWS_XRAY_DAEMON_ADDRESS`, `AWS_LAMBDA_DOTNET_PREJIT`, `TZ`
pub const lambda_defined = [
  "_HANDLER", "_X_AMZN_TRACE_ID", "LAMBDA_TASK_ROOT", "LAMBDA_RUNTIME_DIR",
  "LANG", "PATH", "LD_LIBRARY_PATH", "NODE_PATH", "NODE_OPTIONS", "PYTHONPATH",
  "GEM_PATH", "TZ",
]

/// Path prefix reserved for framework endpoints (appended after each entry's prefix).
const reserved = "/_yumemi"

/// Runs articles 58–62. `faces` maps discovered face name -> package path; `exists` checks file existence.
pub fn notes(
  app: App,
  faces: List(#(String, String)),
  exists: fn(String) -> Bool,
) -> List(Note) {
  case app.server.targets {
    None -> []
    Some(targets) ->
      list.flatten([
        declaration_notes(app, targets, faces, exists),
        cron_notes(app, targets),
        path_notes(app),
        env_notes(app, targets),
      ])
  }
}

// ── Article 58 ──────────────────────────────────────────────────────────────

fn declaration_notes(
  app: App,
  targets: List(model.Target),
  faces: List(#(String, String)),
  exists: fn(String) -> Bool,
) -> List(Note) {
  let empty = case targets {
    [] -> [
      conflict(
        58,
        "targets is empty",
        "write at least one target ([server.Workers] for Workers only; deleting the const goes back to the 0.15.0 generated files, without build.mjs and health)",
      ),
    ]
    _ -> []
  }
  let workers =
    list.count(targets, fn(target) { target == model.WorkersTarget })
  let lambdas =
    list.count(targets, fn(target) {
      case target {
        model.LambdaTarget(..) -> True
        model.WorkersTarget -> False
      }
    })
  let twice =
    [#(workers, "Workers"), #(lambdas, "Lambda")]
    |> list.filter_map(fn(row) {
      case row.0 > 1 {
        True ->
          Ok(conflict(
            58,
            "targets lists " <> row.1 <> " more than once",
            "write each target once (put the Lambda faces in one Lambda(faces: [..]))",
          ))
        False -> Error(Nil)
      }
    })
  let entry_names = list.map(app.entries, fn(entry) { entry.name })
  let face_notes =
    list.flat_map(targets, fn(target) {
      case target {
        model.LambdaTarget(faces: entries) -> entries
        model.WorkersTarget -> []
      }
    })
    |> list.filter_map(fn(face_entry) {
      let model.FaceEntry(face: face, module: module) = face_entry
      let named =
        "FaceEntry(face: \"" <> face <> "\", module: \"" <> module <> "\")"
      case list.contains(entry_names, face) {
        False ->
          Ok(conflict(
            58,
            "the face "
              <> face
              <> " of "
              <> named
              <> " in targets is not an entry",
            "write face as an entry name of src/entry.gleam ("
              <> string.join(entry_names, ", ")
              <> ")",
          ))
        True ->
          case list.key_find(faces, face) {
            Error(_) ->
              Ok(missing(
                "the face "
                  <> face
                  <> " of "
                  <> named
                  <> " has no package: "
                  <> face
                  <> "/, where the module is looked for, is not there",
                "put the face's package there, or delete the FaceEntry (the generated shell.mjs becomes the entrance)",
              ))
            Ok(path) ->
              case exists(path <> "/" <> module <> ".mjs") {
                True -> Error(Nil)
                False ->
                  Ok(missing(
                    named <> " has no file " <> face <> "/" <> module <> ".mjs",
                    "write module as a path from the face's dir (without an extension, outside src/) and put the file there",
                  ))
              }
          }
      }
    })
  list.flatten([empty, twice, face_notes])
}

// ── Article 59 ──────────────────────────────────────────────────────────────

/// Reason a Workers cron expression cannot be translated to EventBridge Scheduler.
pub type Refusal {
  /// Field count is not 5.
  NotFive(fields: Int)
  /// Both day and weekday are non-`*`. Carries both single-field alternatives for diagnostics.
  BothDays(day_only: String, weekday_only: String)
  /// Token whose meaning cannot be preserved identically across targets (e.g. numeric weekdays or `L`).
  Spelling(field: String, element: String, hint: String)
}

/// Whether `Lambda` is declared among `targets`.
pub fn has_lambda(targets: List(model.Target)) -> Bool {
  list.any(targets, fn(target) {
    case target {
      model.LambdaTarget(..) -> True
      model.WorkersTarget -> False
    }
  })
}

/// Translates a 5-field Workers cron expression (`minute hour day month weekday`, UTC) into an
/// EventBridge Scheduler expression `cron(minute hour day month weekday year)`.
/// Sets either day or weekday to `?` (defaulting weekday to `?` when both are `*`) and appends `*`
/// for year. Accepts only spellings with identical semantics on both targets: `*`, numbers, `a-b`,
/// `/n`, `,`; month names (`JAN`–`DEC`); day `L` and `<n>W`; and weekday names `SUN`–`SAT`
/// (`*`, ranges, `,`, and a single `<name>#<n>`). Numeric weekdays (`0`–`7`), weekday `L`, and
/// weekday `/` are rejected because silent semantic drift across targets would run jobs on the wrong day.
pub fn scheduler(expression: String) -> Result(String, Refusal) {
  let fields =
    expression
    |> string.replace("\t", " ")
    |> string.split(" ")
    |> list.filter(fn(field) { field != "" })
  case fields {
    [minute, hour, day, month, weekday] -> {
      let checked =
        [
          field_check("minute", minute, 0, 59, [], False),
          field_check("hour", hour, 0, 23, [], False),
          day_check(day),
          field_check("month", month, 1, 12, months, False),
          weekday_check(weekday),
        ]
        |> list.find_map(fn(result) {
          case result {
            Ok(_) -> Error(Nil)
            Error(refusal) -> Ok(refusal)
          }
        })
      case checked {
        Ok(refusal) -> Error(refusal)
        Error(_) -> {
          let form = fn(d, w) {
            "cron(" <> string.join([minute, hour, d, month, w, "*"], " ") <> ")"
          }
          case day == "*", weekday == "*" {
            True, True -> Ok(form("*", "?"))
            False, True -> Ok(form(day, "?"))
            True, False -> Ok(form("?", weekday))
            False, False ->
              Error(BothDays(
                day_only: form(day, "?"),
                weekday_only: form("?", weekday),
              ))
          }
        }
      }
    }
    _ -> Error(NotFive(fields: list.length(fields)))
  }
}

const months = [
  "JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV",
  "DEC",
]

const weekdays = ["SUN", "MON", "TUE", "WED", "THU", "FRI", "SAT"]

/// Validates a comma-separated cron field whose elements are `*`, `v`, or `v-v`, optionally with `/n`
/// (disallowed when `no_steps` is `True`).
fn field_check(
  name: String,
  field: String,
  low: Int,
  high: Int,
  names: List(String),
  no_steps: Bool,
) -> Result(Nil, Refusal) {
  let hint = range_hint(low, high, names)
  string.split(field, ",")
  |> list.try_each(fn(element) {
    case element_ok(element, low, high, names, no_steps) {
      True -> Ok(Nil)
      False -> Error(Spelling(field: name, element: element, hint: hint))
    }
  })
}

fn range_hint(low: Int, high: Int, names: List(String)) -> String {
  let numbers = int.to_string(low) <> "–" <> int.to_string(high)
  case names {
    [] -> numbers
    [first, ..] ->
      numbers
      <> " or "
      <> first
      <> "–"
      <> result.unwrap(list.last(names), first)
  }
}

fn element_ok(
  element: String,
  low: Int,
  high: Int,
  names: List(String),
  no_steps: Bool,
) -> Bool {
  let #(base, step) = case string.split(element, "/") {
    [base] -> #(base, Ok(None))
    [base, step] ->
      case no_steps, int.parse(step) {
        False, Ok(n) if n > 0 -> #(base, Ok(Some(n)))
        _, _ -> #(base, Error(Nil))
      }
    _ -> #(element, Error(Nil))
  }
  case step {
    Error(_) -> False
    Ok(_) ->
      case base, string.split(base, "-") {
        "*", _ -> True
        _, [one] -> value_ok(one, low, high, names)
        _, [from, to] ->
          value_ok(from, low, high, names) && value_ok(to, low, high, names)
        _, _ -> False
      }
  }
}

fn value_ok(value: String, low: Int, high: Int, names: List(String)) -> Bool {
  case int.parse(value) {
    Ok(n) -> n >= low && n <= high && string.length(value) <= 2
    Error(_) -> list.contains(names, string.uppercase(value))
  }
}

/// Day-of-month field: numbers 1–31 plus `L` (last day) and `<n>W` (nearest weekday).
fn day_check(field: String) -> Result(Nil, Refusal) {
  let hint = "1–31, L or <n>W"
  string.split(field, ",")
  |> list.try_each(fn(element) {
    let ok = case element, string.ends_with(element, "W") {
      "L", _ -> True
      _, True -> value_ok(string.drop_end(element, 1), 1, 31, [])
      _, False -> element_ok(element, 1, 31, [], False)
    }
    case ok {
      True -> Ok(Nil)
      False -> Error(Spelling(field: "day", element: element, hint: hint))
    }
  })
}

/// Day-of-week field: `SUN`–`SAT` names only (`*`, `name-name`, `,`, and a single `<name>#<n>` with n in 1–5).
/// Numeric weekdays, `L`, and `/` are rejected.
fn weekday_check(field: String) -> Result(Nil, Refusal) {
  let hint =
    "the names SUN–SAT (a range MON-FRI, a list MON,WED, the nth week FRI#2; not the numbers 0–7, L or /)"
  let elements = string.split(field, ",")
  let hashes =
    list.count(elements, fn(element) { string.contains(element, "#") })
  let name = fn(value) { list.contains(weekdays, string.uppercase(value)) }
  list.try_each(elements, fn(element) {
    let ok = case
      element,
      string.split(element, "#"),
      string.split(element, "-")
    {
      "*", _, _ -> True
      _, [day, nth], _ ->
        hashes == 1
        && list.length(elements) == 1
        && name(day)
        && case int.parse(nth) {
          Ok(n) -> n >= 1 && n <= 5
          Error(_) -> False
        }
      _, [_], [one] -> name(one)
      _, [_], [from, to] -> name(from) && name(to)
      _, _, _ -> False
    }
    case ok {
      True -> Ok(Nil)
      False -> Error(Spelling(field: "weekday", element: element, hint: hint))
    }
  })
}

/// Formats an article 59 refusal as `#(fact, fix)` for the given Workers cron expression.
pub fn refusal_text(expression: String, refusal: Refusal) -> #(String, String) {
  let named = "the server.cron expression \"" <> expression <> "\""
  case refusal {
    NotFive(fields: n) -> #(
      named <> " has " <> int.to_string(n) <> " fields, not 5",
      "write the 5 Workers fields (minute hour day month weekday, UTC); converted expression: none (Scheduler uses the 6 fields of cron(minute hour day month weekday year))",
    )
    BothDays(day_only: day_only, weekday_only: weekday_only) -> #(
      named
        <> " sets both day and weekday to something other than *; Scheduler sets one of them to ?, so it cannot be converted",
      "with day only it converts to "
        <> day_only
        <> ", with weekday only to "
        <> weekday_only
        <> " (rewrite the Workers expression to one of them too)",
    )
    Spelling(field: field, element: element, hint: hint) -> #(
      "the "
        <> field
        <> " field of "
        <> named
        <> " has "
        <> element
        <> ", a spelling that cannot keep its meaning across targets",
      "write the "
        <> field
        <> " field as "
        <> hint
        <> "; converted expression: none",
    )
  }
}

fn cron_notes(app: App, targets: List(model.Target)) -> List(Note) {
  case has_lambda(targets) {
    False -> []
    True ->
      app.server.cron
      |> list.map(fn(cron) { cron.schedule })
      |> list.unique
      |> list.filter_map(fn(expression) {
        case scheduler(expression) {
          Ok(_) -> Error(Nil)
          Error(refusal) -> {
            let #(fact, fix) = refusal_text(expression, refusal)
            Ok(conflict(59, fact, fix))
          }
        }
      })
  }
}

// ── Article 61 ──────────────────────────────────────────────────────────────

fn path_notes(app: App) -> List(Note) {
  let routes =
    list.flatten([
      list.filter_map(app.server.routes, fn(route) {
        case route {
          model.OverrideRoute(service: service, path: path, ..) ->
            Ok(#(service <> " in routes", path))
          model.InternalRoute(..) -> Error(Nil)
        }
      }),
      list.map(app.server.aliases, fn(alias) {
        case alias {
          model.ServiceAlias(name: name, path: path, ..) -> #(
            name <> " in aliases",
            path,
          )
          model.AttachedAlias(name: name, path: path, ..) -> #(
            name <> " in aliases",
            path,
          )
        }
      }),
      list.map(app.attached, fn(route) {
        #(naming.snake(route.name) <> " in attached", route.path)
      }),
    ])
  list.filter_map(routes, fn(row) {
    let #(what, path) = row
    case
      list.find(app.entries, fn(entry) {
        let root = entry.prefix <> reserved
        path == root || string.starts_with(path, root <> "/")
      })
    {
      Ok(entry) ->
        Ok(conflict(
          61,
          "the path "
            <> path
            <> " of "
            <> what
            <> " is under "
            <> entry.prefix
            <> reserved
            <> "/ of the entry "
            <> entry.name,
          "move the path out of it; "
            <> entry.prefix
            <> reserved
            <> "/ (health, live, mcp, system/… and others) belongs to the framework",
        ))
      Error(_) -> Error(Nil)
    }
  })
}

// ── Article 62 ──────────────────────────────────────────────────────────────

/// Env var names read by declarations, paired with their diagnostic source description.
/// Hardcoded framework names (`COOKIE_DOMAIN`, `DATABASE_URL`, etc.) are excluded.
pub fn env_names(app: App) -> List(#(String, String)) {
  declared_env_rows(app) |> list.map(fn(row) { #(row.0, row.1) })
}

/// Like `env_names`, returning `#(source, name, kind)` where `kind` is `"vars"` or `"secret"`
/// (Secrets Manager on Lambda). Used for `targets.json`. Also includes hardcoded env vars read
/// only when a feature is declared (e.g. `YUMEMI_CHALLENGE_TEST`), which are skipped by article 62.
pub fn env_rows(app: App) -> List(#(String, String, String)) {
  list.flatten([
    declared_env_rows(app),
    // Per-entry signing keys and target entry base URLs / keys for inter-system calls.
    system.env_rows(app),
    case app.server.challenge {
      Some(_) -> [
        #(
          "the challenge test flag (optional; only 1 accepts the provider's public test secret; do not set it in production)",
          "YUMEMI_CHALLENGE_TEST",
          "vars",
        ),
      ]
      None -> []
    },
    auth_env_rows(app),
  ])
}

/// App-side env rows added to `targets.json` when `auth` is declared (`OwnHost(env)`).
pub fn auth_env_rows(app: App) -> List(#(String, String, String)) {
  case app.server.auth {
    Some(auth) ->
      case auth.host {
        model.OwnHost(env: env) -> [
          #(
            "host of the IdP (auth.host); used by default face gates and MCP metadata",
            env,
            "vars",
          ),
        ]
        model.SharedHost(..) -> []
      }
    None -> []
  }
}

/// Subset of `env_rows` excluding `systems`/`SystemCall` and hardcoded framework names
/// (`YUMEMI_CHALLENGE_TEST`). Checked for collisions against derived env/binding names (article 69).
pub fn declared_env_rows(app: App) -> List(#(String, String, String)) {
  let server = app.server
  list.flatten([
    list.map(app.entries, fn(entry) {
      #(
        "the host of the entry "
          <> entry.name
          <> " (the entry name in upper case + _HOST)",
        string.uppercase(entry.name) <> "_HOST",
        "vars",
      )
    }),
    case server.browser {
      Some(browser) -> [
        #("key_binding of browser", browser.key_binding, "secret"),
      ]
      None -> []
    },
    list.map(verb.kek_bindings(app), fn(name) {
      #("the KEK of Sealed (from the key type's name)", name, "secret")
    }),
    list.flat_map(server.seals, fn(seal) {
      [
        #("kek of " <> seal.name <> " in seals", seal.kek, "secret"),
        ..case seal.previous {
          Some(previous) -> [
            #("previous of " <> seal.name <> " in seals", previous, "secret"),
          ]
          None -> []
        }
      ]
    }),
    case server.challenge {
      Some(challenge) -> [
        #("secret of challenge", challenge.secret, "secret"),
        #("provider of challenge", challenge.provider, "vars"),
      ]
      None -> []
    },
    list.filter_map(server.intake, fn(row) {
      case row {
        model.Origins(entry: entry, env: env) ->
          Ok(#("Origins(" <> entry <> ") in intake", env, "vars"))
        _ -> Error(Nil)
      }
    }),
    blobs.env_rows(app),
  ])
}

fn env_notes(app: App, targets: List(model.Target)) -> List(Note) {
  let lambda =
    list.any(targets, fn(target) {
      case target {
        model.LambdaTarget(..) -> True
        model.WorkersTarget -> False
      }
    })
  env_names(app)
  |> list.filter_map(fn(row) {
    let #(source, name) = row
    case env_name(name), lambda && lambda_name(name) {
      False, _ ->
        Ok(conflict(
          62,
          "the env name "
            <> name
            <> " of "
            <> source
            <> " is not [A-Z][A-Z0-9_]*",
          "rewrite it to start with an upper-case letter and use only upper-case letters, digits and _ (every target reads it by the same name)",
        ))
      True, True ->
        Ok(conflict(
          62,
          "the env name "
            <> name
            <> " of "
            <> source
            <> " collides with a name Lambda defines (names starting with AWS_, "
            <> string.join(lambda_defined, ", ")
            <> ")",
          "rewrite it to another name (on Lambda its value cannot be set, or the runtime's value replaces it)",
        ))
      True, False -> Error(Nil)
    }
  })
  |> list.unique
}

/// Whether `name` matches `[A-Z][A-Z0-9_]*`.
pub fn env_name(name: String) -> Bool {
  case string.to_graphemes(name) {
    [] -> False
    [first, ..rest] ->
      upper(first)
      && list.all(rest, fn(char) { upper(char) || digit(char) || char == "_" })
  }
}

/// Whether `name` is defined by Lambda (`AWS_*` prefix or in `lambda_defined`).
pub fn lambda_name(name: String) -> Bool {
  string.starts_with(name, "AWS_") || list.contains(lambda_defined, name)
}

fn upper(char: String) -> Bool {
  string.contains("ABCDEFGHIJKLMNOPQRSTUVWXYZ", char)
}

fn digit(char: String) -> Bool {
  string.contains("0123456789", char)
}

fn conflict(number: Int, fact: String, fix: String) -> Note {
  Note(class: stop.Conflict, text: clause(number, fact, fix))
}

fn missing(fact: String, fix: String) -> Note {
  Note(class: stop.Missing, text: clause(58, fact, fix))
}

/// Formats `server.gleam: <fact> (article N) — <fix>`.
fn clause(number: Int, fact: String, fix: String) -> String {
  "server.gleam: "
  <> fact
  <> " (article "
  <> string.inspect(number)
  <> ") — "
  <> fix
}
