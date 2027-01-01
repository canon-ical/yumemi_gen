//// Validation and emitter helpers for the `server.database` declaration (article 91).
//// Apps without `server.database` emit no diagnostics and keep default Neon HTTP behavior.
////
//// - Article 91 (exit 4): `Postgres(env)` must match `[A-Z][A-Z0-9_]*`, must not collide with
////   framework-read or reserved names/prefixes (`system.framework_name`: `SECRET_HMAC`, `OUTBOX`, etc.,
////   or `YUMEMI_`, `AWS_`, `LAMBDA_` -- except `DATABASE_URL`, which is allowed because the Neon driver
////   is not used when `Postgres` is declared), must not collide with Lambda-defined names
////   (`targets.lambda_defined`) when `Lambda` is declared, and must not collide with other declared
////   env or binding names (`targets.declared_env_rows` and `SystemCall` names).
////
//// Also selects the database import line for generated shells:
//// `NeonHttp` / undeclared -> `driver.mjs` `database`;
//// `Postgres(env)` -> `postgres.mjs` `postgres(env)` on Workers (one connection per statement)
//// and `postgresPool(env)` on Lambda (reusing connections across invocations).

import gleam/list
import gleam/option.{None, Some}
import gleam/string
import yumemi_gen/internal/emit/system
import yumemi_gen/internal/model.{type App}
import yumemi_gen/internal/stop.{type Note, Note}
import yumemi_gen/internal/targets

/// Framework-reserved name explicitly permitted for `Postgres(env)` (the standard connection string variable on Lambda).
const allowed = "DATABASE_URL"

/// Validates article 91.
pub fn notes(app: App) -> List(Note) {
  case app.server.database {
    Some(model.PostgresDatabase(env: env)) -> {
      let what = "the env name " <> env <> " of database Postgres(env:)"
      case targets.env_name(env) {
        False -> [
          conflict(
            what <> " is not [A-Z][A-Z0-9_]*",
            "rewrite it to the name of the Hyperdrive binding or the connection string secret, with upper-case letters, digits and _ (for example HYPERDRIVE)",
          ),
        ]
        True -> overlaps(app, env, what)
      }
    }
    Some(model.NeonHttpDatabase) | None -> []
  }
}

/// Checks collisions against framework names/prefixes, Lambda-defined names, and other app-declared env/binding names.
fn overlaps(app: App, env: String, what: String) -> List(Note) {
  let framework = case env != allowed && system.framework_name(env) {
    True -> [
      conflict(
        what
          <> " is a name the framework reads or reserves (SECRET_HMAC, OUTBOX, ASSETS and the rest, or a name starting with YUMEMI_, AWS_ or LAMBDA_)",
        "rename it (DATABASE_URL may be used)",
      ),
    ]
    False -> []
  }
  let lambda = case
    lambda_declared(app)
    && !system.framework_name(env)
    && targets.lambda_name(env)
  {
    True -> [
      conflict(
        what
          <> " collides with a name Lambda defines ("
          <> string.join(targets.lambda_defined, ", ")
          <> ")",
        "rename it (on Lambda its value cannot be set, or the runtime's value replaces it)",
      ),
    ]
    False -> []
  }
  let declared =
    list.append(
      targets.declared_env_rows(app) |> list.map(fn(row) { #(row.1, row.0) }),
      system.owners(app),
    )
    |> list.filter(fn(row) { row.0 == env })
    |> list.map(fn(row) { row.1 })
    |> list.unique
    |> list.map(fn(source) {
      conflict(
        what <> " is also the env or binding name of " <> source,
        "rename one of them",
      )
    })
  list.flatten([framework, lambda, declared])
}

fn lambda_declared(app: App) -> Bool {
  case app.server.targets {
    Some(targets) ->
      list.any(targets, fn(target) {
        case target {
          model.LambdaTarget(..) -> True
          model.WorkersTarget -> False
        }
      })
    None -> False
  }
}

/// Import line that provides `database` in the Workers shell (`framework` is the server runtime path prefix).
pub fn import_line(app: App, framework: String) -> String {
  case app.server.database {
    Some(model.PostgresDatabase(env: env)) ->
      "import { postgres } from '"
      <> framework
      <> "postgres.mjs';\nconst database=postgres("
      <> string.inspect(env)
      <> ");\n"
    Some(model.NeonHttpDatabase) | None ->
      "import { database } from '" <> framework <> "driver.mjs';\n"
  }
}

/// Import line that provides `database` in the Lambda shell (`shell.lambda.mjs`).
/// Uses `postgresPool(env)` for `Postgres(env)` to reuse connections across invocations; otherwise matches the Workers shell.
pub fn lambda_import_line(app: App, framework: String) -> String {
  case app.server.database {
    Some(model.PostgresDatabase(env: env)) ->
      "import { postgresPool } from '"
      <> framework
      <> "postgres.mjs';\nconst database=postgresPool("
      <> string.inspect(env)
      <> ");\n"
    Some(model.NeonHttpDatabase) | None -> import_line(app, framework)
  }
}

fn conflict(fact: String, fix: String) -> Note {
  Note(
    class: stop.Conflict,
    text: "server.gleam: " <> fact <> " (article 91) — " <> fix,
  )
}
