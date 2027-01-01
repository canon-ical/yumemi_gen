//// Lambda shell and deployment manifest — emitted after backend artifacts only for apps declaring
//// `Lambda` in `server.targets` (output for apps without it is completely unchanged).
////
//// | File | Contents |
//// |---|---|
//// | `src/gen/shell.lambda.mjs` | `export const handler = lambda(app, {build, crons, secrets, count, sockets})` (`back.lambda_shell`), plus `faces` and `statics` when frontends are included |
//// | `db/framework/live_socket.sql` | WebSocket connection table DDL (`emit/live_socket`; default SQL lives in `sql.mjs`) |
//// | `src/gen/targets.json` | Deployment manifest: function entry, env vars/secrets (framework vs app), cron expressions, SQS consumer, frontend entry modules & static dirs, CloudFront routing |
//// | `src/gen/build.mjs` | Rewrites the build stamp `input` hash to `deploy_hash` covering generated output and app source |
////
//// Build stamp `input` hash: hashing only declaration text (`back.back_hash`) cannot distinguish
//// standby builds when Service code or app JS changes. `deploy_hash` takes the first 12 hex chars
//// of SHA-256 over `release`, app sources (`src/**/*.gleam`, ungenerated files under `src/` of any
//// extension, `db/queries/**/*.sql`), `manifest.toml`, and generated files under `src/` (excluding
//// `build.mjs` and `targets.json`), sorted by path. `back_hash` stays untouched for file headers;
//// `deploy_hash` is used solely for health, `build.mjs`, and `targets.json`.
////
//// Frontends: bundles the app and all frontends into a single Lambda function. The shell routes
//// paths starting with `<prefix>` or `media.path` to the app, and everything else to the frontend
//// matching the request host (`target/faces.mjs`). Each frontend enters at generated
//// `<face>/src/gen/shell.mjs` (or app-provided `<face>/<module>.mjs` via `FaceEntry`). The shell
//// imports frontend build outputs via relative paths so each frontend's dependencies resolve from
//// its own `gleam build`. Static files from `<face>/priv/static` are copied to `static/<face>/`
//// (`targets.json`'s `statics`) and served from a manifest table of path -> content-type & hash.
//// `_yumemi/client.mjs` is rebundled post-emit, so its hash is left empty for runtime computation.
////
//// App JS warning (non-fatal, exit 0): emits a one-line warning if app-provided JS references
//// Workers-only APIs (`gear.workers_parts`). User-owned code is not blocked.

import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/order
import gleam/string
import yumemi_gen/internal/digest
import yumemi_gen/internal/emit/back
import yumemi_gen/internal/emit/hash
import yumemi_gen/internal/emit/live_socket
import yumemi_gen/internal/emit/pageview
import yumemi_gen/internal/emit/system
import yumemi_gen/internal/emit/types.{type File, File}
import yumemi_gen/internal/emit/wake
import yumemi_gen/internal/gear
import yumemi_gen/internal/model.{type App}
import yumemi_gen/internal/source.{type Unit}
import yumemi_gen/internal/stop.{type Note, Note}
import yumemi_gen/internal/targets

/// App source files as `(relative_path, content)`: ungenerated files under `src/` (excluding
/// `.gleam`; text for JS, `sha256:<hex>` for others) and `manifest.toml`.
@external(javascript, "./lambda_ffi.mjs", "star_scripts")
pub fn star_scripts(app_dir: String) -> List(#(String, String))

/// Short app label used as the prefix in warning messages (basename of resolved path).
@external(javascript, "./lambda_ffi.mjs", "app_label")
pub fn app_label(dir: String) -> String

@external(javascript, "../../gen_ffi.mjs", "json_string")
fn json_string(text: String) -> String

/// Release version string; keep in sync with `yumemi` in `build.mjs`.
const release = "0.16.0"

/// Secret header injected by CloudFront toward the origin and its secret env name (matches `target/lambda.mjs`).
const origin_header = "x-yumemi-origin-secret"

const origin_secret = "YUMEMI_ORIGIN_SECRET"

const queue_url = "YUMEMI_OUTBOX_QUEUE_URL"

/// Static files under `<face_dir>/priv/static` as `(leading_slash_path, sha256_prefix_12)`.
@external(javascript, "./lambda_ffi.mjs", "static_files")
pub fn static_files(face_dir: String) -> List(#(String, String))

/// A frontend bundled into the Lambda function: `name` is the entry/frontend name, `dir` is the
/// relative path from the app dir, `package` is its `gleam.toml` name, and `statics` lists its
/// `priv/static` files.
pub type Face {
  Face(
    name: String,
    dir: String,
    package: String,
    statics: List(#(String, String)),
  )
}

/// Generated static file rebundled by esbuild after emit; its hash in the table is left empty.
const rebundled = "/_yumemi/client.mjs"

/// CloudFront Function (`cloudfront-js-2.0`) for viewer-request: unconditionally overwrites
/// `x-forwarded-host` with the viewer's `Host` header (discarding any client-supplied value).
pub const viewer_request =
  "function handler(event) {
  var request = event.request;
  var host = request.headers.host;
  if (host) request.headers['x-forwarded-host'] = { value: host.value };
  else delete request.headers['x-forwarded-host'];
  return request;
}
"

/// Appends Lambda shell artifacts to `back_files` (returns `back_files` unchanged when `Lambda` is
/// undeclared). `generated` holds other emitted files for this run (only paths under `src/` are
/// hashed), `stars` holds app source files (`star_scripts`), and `label` prefixes warnings.
pub fn emit(
  app: App,
  units: List(Unit),
  hashes: hash.Hashes,
  app_queries: List(#(String, String)),
  generated: List(File),
  back_files: List(File),
  stars: List(#(String, String)),
  label: String,
  faces: List(Face),
) -> #(List(File), List(Note)) {
  case app.server.targets {
    Some(declared) ->
      case targets.has_lambda(declared) {
        True -> {
          let header = back.back_hash(units, hashes)
          let crons = crons(app)
          let faces = face_statics(faces, generated)
          let shell =
            File(
              path: "src/gen/shell.lambda.mjs",
              text: back.lambda_shell(
                app,
                header,
                list.map(crons, fn(cron) { #(cron.0, cron.1) }),
                secrets(app),
              )
                |> with_faces(app, declared, faces),
            )
          let others =
            list.filter(back_files, fn(file) {
              file.path != "src/gen/build.mjs"
            })
            |> list.append(live_socket.files())
          let input =
            deploy_hash(units, stars, app_queries, [
              shell,
              ..list.append(generated, others)
            ])
          let files =
            list.flatten([
              others,
              [
                back.build_file(declared, header, input),
                shell,
                File(
                  path: "src/gen/targets.json",
                  text: targets_json(app, units, declared, input, crons, faces),
                ),
              ],
            ])
          #(files, star_notes(stars, label))
        }
        False -> #(back_files, [])
      }
    None -> #(back_files, [])
  }
}

// ── Frontends ────────────────────────────────────────────────────────────────

/// Overlays newly generated files under `<face>/priv/static/` onto each frontend's static list.
/// Uses the first 12 hex chars of SHA-256 (empty for `_yumemi/client.mjs`), sorted by path.
fn face_statics(faces: List(Face), generated: List(File)) -> List(Face) {
  list.map(faces, fn(face) {
    let head = face.name <> "/priv/static"
    let made =
      list.filter_map(generated, fn(file) {
        case string.split_once(file.path, head) {
          Ok(#("", rest)) ->
            case string.starts_with(rest, "/") {
              True ->
                Ok(
                  #(rest, case rest == rebundled {
                    True -> ""
                    False -> digest.short(file.text)
                  }),
                )
              False -> Error(Nil)
            }
          _ -> Error(Nil)
        }
      })
    let on_disk =
      list.filter_map(face.statics, fn(row) {
        case list.key_find(made, row.0), row.0 == rebundled {
          Ok(_), _ -> Error(Nil)
          Error(_), True -> Ok(#(row.0, ""))
          Error(_), False -> Ok(row)
        }
      })
    Face(
      ..face,
      statics: list.append(on_disk, made)
        |> list.sort(fn(a, b) { string.compare(a.0, b.0) }),
    )
  })
}

/// Path from the app dir to a frontend's entry module (used as `faces[].module` in `targets.json`):
/// `<face>/<module>.mjs` when `FaceEntry` is declared (outside `src/` so Gleam does not copy it to
/// `build`), otherwise the frontend's generated shell under `build`.
fn face_build_path(declared: List(model.Target), face: Face) -> String {
  let entry =
    list.flat_map(declared, fn(target) {
      case target {
        model.LambdaTarget(faces: entries) -> entries
        model.WorkersTarget -> []
      }
    })
    |> list.find(fn(entry) { entry.face == face.name })
  case entry {
    Ok(model.FaceEntry(module: module, ..)) ->
      face.dir <> "/" <> module <> ".mjs"
    Error(_) ->
      face.dir <> "/build/dev/javascript/" <> face.package <> "/gen/shell.mjs"
  }
}

/// Relative import path from `shell.lambda.mjs` in app build output to the frontend's entry module.
fn face_import(declared: List(model.Target), face: Face) -> String {
  "../../../../../" <> face_build_path(declared, face)
}

fn face_binding(face: Face) -> String {
  "face_" <> string.replace(face.name, "-", "_")
}

/// Adds frontend imports, dispatch routes (`faces`), and static file manifests (`statics`) to the
/// Lambda shell. Leaves shells without frontends unchanged.
fn with_faces(
  shell: String,
  app: App,
  declared: List(model.Target),
  faces: List(Face),
) -> String {
  case faces {
    [] -> shell
    _ -> {
      let imports =
        list.map(faces, fn(face) {
          "import * as "
          <> face_binding(face)
          <> " from "
          <> quoted(face_import(declared, face))
          <> ";\n"
        })
        |> string.concat
      let names = list.map(faces, fn(face) { face.name })
      // Entry declaration order (first match wins, matching host lookup in `http.mjs`)
      let routes =
        list.map(app.entries, fn(entry) {
          "{host:"
          <> quoted(string.uppercase(entry.name) <> "_HOST")
          <> ",prefix:"
          <> quoted(entry.prefix)
          <> ",face:"
          <> case list.contains(names, entry.name) {
            True -> quoted(entry.name)
            False -> "null"
          }
          <> "}"
        })
      let media = case app.server.media {
        Some(media) -> quoted(trim_slash(media.path))
        None -> "null"
      }
      let modules =
        list.map(faces, fn(face) {
          quoted(face.name) <> ":" <> face_binding(face)
        })
      let statics =
        list.map(faces, fn(face) {
          quoted(face.name)
          <> ":["
          <> string.join(
            list.map(face.statics, fn(row) {
              "["
              <> quoted(row.0)
              <> ","
              <> quoted(content_type(row.0))
              <> ","
              <> case row.1 {
                "" -> "null"
                hash -> quoted(hash)
              }
              <> "]"
            }),
            ",",
          )
          <> "]"
        })
      let assert Ok(#(head, rest)) = string.split_once(shell, "const observe=")
      let assert Ok(#(body, _)) =
        string.split_once(
          rest,
          "export const handler=lambda(app,{build,crons,secrets,count,sockets});\n",
        )
      head
      <> imports
      <> "const observe="
      <> body
      <> "const faces={routes:["
      <> string.join(routes, ",")
      <> "],media:"
      <> media
      <> ",modules:{"
      <> string.join(modules, ",")
      <> "}};\n"
      <> "const statics={"
      <> string.join(statics, ",")
      <> "};\n"
      <> "export const handler=lambda(app,{build,crons,secrets,count,sockets,faces,statics});\n"
    }
  }
}

fn quoted(text: String) -> String {
  "'"
  <> text
  |> string.replace("\\", "\\\\")
  |> string.replace("'", "\\'")
  <> "'"
}

/// Infers `content-type` from file extension (defaults to `application/octet-stream`); adds `charset=utf-8` for text types.
pub fn content_type(path: String) -> String {
  let name = case list.last(string.split(path, "/")) {
    Ok(name) -> name
    Error(_) -> path
  }
  let extension = case string.split(name, ".") {
    [_, _, ..] as parts ->
      case list.last(parts) {
        Ok(last) -> string.lowercase(last)
        Error(_) -> ""
      }
    _ -> ""
  }
  case extension {
    "html" | "htm" -> "text/html; charset=utf-8"
    "css" -> "text/css; charset=utf-8"
    "js" | "mjs" | "cjs" -> "text/javascript; charset=utf-8"
    "json" | "map" -> "application/json; charset=utf-8"
    "webmanifest" -> "application/manifest+json; charset=utf-8"
    "txt" -> "text/plain; charset=utf-8"
    "md" -> "text/markdown; charset=utf-8"
    "csv" -> "text/csv; charset=utf-8"
    "xml" -> "application/xml; charset=utf-8"
    "svg" -> "image/svg+xml"
    "png" -> "image/png"
    "jpg" | "jpeg" -> "image/jpeg"
    "gif" -> "image/gif"
    "webp" -> "image/webp"
    "avif" -> "image/avif"
    "ico" -> "image/x-icon"
    "woff" -> "font/woff"
    "woff2" -> "font/woff2"
    "ttf" -> "font/ttf"
    "otf" -> "font/otf"
    "pdf" -> "application/pdf"
    "wasm" -> "application/wasm"
    "mp4" -> "video/mp4"
    "webm" -> "video/webm"
    "mp3" -> "audio/mpeg"
    "wav" -> "audio/wav"
    _ -> "application/octet-stream"
  }
}

// ── Build stamp hash ─────────────────────────────────────────────────────────

/// Computes the `input` hash for health, `build.mjs`, and `targets.json`: first 12 hex chars of
/// SHA-256 over `release`, app sources (Gleam, ungenerated files under `src/`, SQL), `manifest.toml`,
/// and generated files under `src/` (excluding `build.mjs` and `targets.json`), ordered by path as
/// `"<tag> <path>\n<content>"`. Paths written by the generator in this run are counted as generated
/// even if they lack a header marker.
pub fn deploy_hash(
  units: List(Unit),
  stars: List(#(String, String)),
  app_queries: List(#(String, String)),
  generated: List(File),
) -> String {
  let star_gleam =
    list.map(units, fn(unit) { #("src/" <> unit.path <> ".gleam", unit.text) })
  let written =
    list.map(generated, fn(file) { file.path })
    |> list.append(["src/gen/build.mjs", "src/gen/targets.json"])
  let star_files =
    list.filter(stars, fn(star) { !list.contains(written, star.0) })
  let star_sql =
    list.map(app_queries, fn(query) {
      #("db/queries/" <> query.0 <> ".sql", query.1)
    })
  let made =
    generated
    |> list.filter(fn(file) {
      string.starts_with(file.path, "src/")
      && file.path != "src/gen/build.mjs"
      && file.path != "src/gen/targets.json"
    })
    |> list.map(fn(file) { #(file.path, file.text) })
  let section = fn(mark, rows: List(#(String, String))) {
    rows
    |> list.sort(fn(a, b) { string.compare(a.0, b.0) })
    |> list.map(fn(row) { mark <> " " <> row.0 <> "\n" <> row.1 })
  }
  list.flatten([
    ["yumemi " <> release],
    section("★", list.flatten([star_gleam, star_files, star_sql])),
    section("gen", made),
  ])
  |> string.join("\n\u{0}\n")
  |> digest.short
}

// ── cron ─────────────────────────────────────────────────────────────────────

/// Returns `(workers_expr, scheduler_expr, source)` entries combining `server.cron` (skipping invalid
/// expressions rejected by Article 59), the per-minute wake schedule when `wakes` is declared
/// (`* * * * *`), and the daily pageview rollup cron when a frontend declares `Store` (`0 1 * * *`).
/// Deduplicates identical expressions keeping the first entry.
pub fn crons(app: App) -> List(#(String, String, String)) {
  let declared =
    app.server.cron
    |> list.map(fn(cron) { #(cron.schedule, "server.cron") })
  let woken = case app.server.wakes {
    [] -> []
    _ -> [#(wake.schedule, "server.wakes")]
  }
  let framework = case pageview.stored(app) {
    True -> [#(pageview.rollup_schedule, "framework: counting sink rollup")]
    False -> []
  }
  let base =
    list.flatten([declared, woken, framework])
    |> list.fold([], fn(rows, row) {
      case
        list.any(rows, fn(seen: #(String, String, String)) { seen.0 == row.0 })
      {
        True -> rows
        False ->
          case targets.scheduler(row.0) {
            Ok(scheduler) -> list.append(rows, [#(row.0, scheduler, row.1)])
            Error(_) -> rows
          }
      }
    })
  case app.server.auth {
    Some(_) ->
      case
        list.any(base, fn(row: #(String, String, String)) {
          row.0 == "* * * * *"
        })
      {
        True -> base
        False ->
          list.append(base, [
            #("* * * * *", "cron(* * * * ? *)", "framework: auth_task retry"),
          ])
      }
    None -> base
  }
}

// ── Env table ────────────────────────────────────────────────────────────────

/// Single env manifest row: name, kind (`"vars"` for env var, `"secret"` for Secrets Manager),
/// owner (`"framework"` or `"app"`), source description, and optional note (`""` if none).
pub type EnvRow {
  EnvRow(name: String, kind: String, by: String, source: String, note: String)
}

/// Hardcoded env vars read by framework runtime (`server/*.mjs`). Always listed regardless of app
/// declarations. Excludes Workers-only bindings (`YUMEMI_LIVE`, `OUTBOX`, `MEDIA`, etc.) and
/// Lambda-provided vars (`AWS_REGION`, etc.).
fn framework_env() -> List(EnvRow) {
  let row = fn(name, kind, source) {
    EnvRow(name, kind, "framework", source, "")
  }
  [
    EnvRow(
      "DATABASE_URL",
      "vars",
      "framework",
      "the Postgres connection string (driver.mjs reads it from env directly; without it every request fails)",
      "the connection string holds the password and sits in the Lambda env in the clear (moving it to Secrets Manager is later work)",
    ),
    row(
      "DATABASE_READ_TIMEOUT_MS",
      "vars",
      "the read timeout in ms (optional; the driver's default without it)",
    ),
    row(
      "DLEAM_SQL_ENDPOINT",
      "vars",
      "where SQL over HTTP is sent (optional; the host of the connection string without it)",
    ),
    row(
      "SECRET_HMAC",
      "secret",
      "the HMAC key for the token digests of API keys, claims and grants",
    ),
    row(
      "COOKIE_DOMAIN",
      "vars",
      "the Domain of the session and browser cookies",
    ),
    row(
      "IDEMPOTENCY_HASH_KEY",
      "secret",
      "the key for the idempotency key's request_hash (32 characters or more; needed for keyed writes)",
    ),
    row(
      "IDEMPOTENCY_HASH_KEY_PREVIOUS",
      "secret",
      "the previous idempotency key (optional; only while rotating)",
    ),
    row(
      "IDEMPOTENCY_RETENTION_HOURS",
      "vars",
      "how long idempotency keys are kept (optional; a positive number; 24 by default)",
    ),
    row(
      "YUMEMI_LIVE_KEY",
      "secret",
      "the HMAC key for live tokens (32 characters or more)",
    ),
    row(
      "YUMEMI_LIVE_KEY_PREVIOUS",
      "secret",
      "the previous key for live tokens (optional; only while rotating)",
    ),
    EnvRow(
      "YUMEMI_LIVE_ENDPOINT",
      "vars",
      "framework",
      "the @connections endpoint of the live API Gateway WebSocket (https://<api-id>.execute-api.<region>.amazonaws.com/<stage>; optional; without it there is no token and no signal)",
      "the execution role needs execute-api:ManageConnections",
    ),
    row(
      "MCP_AUTHORIZATION_SERVER",
      "vars",
      "the URL of the authorization server the MCP endpoint's metadata names (optional; empty without an IdP)",
    ),
    row(
      "ISOLATE_MARKER",
      "vars",
      "the test marker (optional; works only at 1; do not set it in production)",
    ),
    row(
      queue_url,
      "vars",
      "the URL of the SQS queue the outbox is sent to (without it the outbox is not sent and stays for the cron sweep)",
    ),
    row(
      origin_secret,
      "secret",
      "the value of "
        <> origin_header
        <> " that CloudFront adds toward the origin",
    ),
    EnvRow(
      system.app_key,
      "secret",
      "framework",
      "the HMAC key for signing AppSystem HTTP (<prefix>/_yumemi/system/app/…, called by the IdP) (32 characters or more)",
      system.app_key_note,
    ),
    EnvRow(
      system.app_key <> "_PREVIOUS",
      "secret",
      "framework",
      "the previous key for the signature above (optional; accepted only while rotating)",
      system.app_key_note,
    ),
  ]
}

/// For `database: Postgres(env)`, adds the declared connection-string env var and removes Neon
/// HTTP-only vars (`DATABASE_URL`, `DLEAM_SQL_ENDPOINT`) from framework rows (if the app declares
/// `DATABASE_URL` itself, it appears as an app row). Undeclared or `NeonHttp` apps are unchanged.
fn database_env(app: App) -> #(List(EnvRow), List(String)) {
  case app.server.database {
    Some(model.PostgresDatabase(env: env)) -> #(
      [
        EnvRow(
          env,
          "vars",
          "app",
          "the Postgres connection string of database Postgres(env:) (postgres.mjs reads it and keeps its connections within the execution environment; without it every request fails)",
          "the connection string holds the password and sits in the Lambda env in the clear (moving it to Secrets Manager is later work)",
        ),
      ],
      ["DATABASE_URL", "DLEAM_SQL_ENDPOINT"],
    )
    Some(model.NeonHttpDatabase) | None -> #([], [])
  }
}

/// Framework env rows added to app-side `targets.json` when `auth` is declared.
fn auth_framework_env(app: App) -> List(EnvRow) {
  case app.server.auth {
    None -> []
    Some(_) -> [
      EnvRow(
        "AUTH_URL",
        "vars",
        "framework",
        "https origin of the IdP (used when service binding AUTH is absent, e.g. on Lambda)",
        "",
      ),
      EnvRow(
        "YUMEMI_AUTH_SYSTEM_KEY",
        "secret",
        "framework",
        "HMAC key for signing AuthSystem HTTP requests to the IdP (32 characters or more; must differ from YUMEMI_APP_SYSTEM_KEY)",
        "",
      ),
    ]
  }
}

/// Combines app-declared env vars (same table as Article 62) with framework env vars, keeping the
/// app row on duplicates.
pub fn env_table(app: App) -> List(EnvRow) {
  let #(database_rows, unused) = database_env(app)
  list.flatten([
    targets.env_rows(app)
      |> list.map(fn(row) {
        EnvRow(
          row.1,
          row.2,
          "app",
          row.0,
          case list.contains(system.key_names(app), row.1) {
            True -> system.key_note
            False -> ""
          },
        )
      }),
    database_rows,
    auth_framework_env(app),
    framework_env()
      |> list.filter(fn(row) { !list.contains(unused, row.name) }),
  ])
  |> list.fold([], fn(rows, row: EnvRow) {
    case list.any(rows, fn(seen: EnvRow) { seen.name == row.name }) {
      True -> rows
      False -> list.append(rows, [row])
    }
  })
}

/// Names read from Secrets Manager (secret rows in `env_table`).
pub fn secrets(app: App) -> List(String) {
  env_table(app)
  |> list.filter(fn(row) { row.kind == "secret" })
  |> list.map(fn(row) { row.name })
}

// ── targets.json ──────────────────────────────────────────────────────────────

type Json {
  Text(String)
  Flag(Bool)
  Number(Int)
  Items(List(Json))
  Fields(List(#(String, Json)))
}

fn targets_json(
  app: App,
  units: List(Unit),
  declared: List(model.Target),
  input: String,
  crons: List(#(String, String, String)),
  faces: List(Face),
) -> String {
  // Longest prefixes first (match `/api/admin` before `/api`)
  let prefixes =
    list.map(app.entries, fn(entry) { entry.prefix })
    |> list.unique
    |> list.sort(fn(a, b) {
      case int.compare(string.length(b), string.length(a)) {
        order.Eq -> string.compare(a, b)
        other -> other
      }
    })
  let receives = back.queue_kinds(app, units) != []
  // CloudFront behaviors match top-to-bottom, narrowest first: auth (SharedHost) -> live -> media -> longest prefix -> *
  let auth_paths = case app.server.auth {
    Some(auth) ->
      case auth.host {
        model.SharedHost(..) ->
          list.flatten([
            [
              Fields([#("pattern", Text("/auth/*")), #("origin", Text("auth"))]),
              Fields([#("pattern", Text("/oauth/*")), #("origin", Text("auth"))]),
              Fields([
                #("pattern", Text("/.well-known/oauth-authorization-server")),
                #("origin", Text("auth")),
              ]),
            ],
            case auth.short_tokens {
              Some(_) -> [
                Fields([
                  #("pattern", Text("/.well-known/jwks.json")),
                  #("origin", Text("auth")),
                ]),
              ]
              None -> []
            },
            case auth.security_txt {
              Some(_) -> [
                Fields([
                  #("pattern", Text("/.well-known/security.txt")),
                  #("origin", Text("auth")),
                ]),
              ]
              None -> []
            },
          ])
        model.OwnHost(..) -> []
      }
    None -> []
  }
  let paths =
    list.flatten([
      auth_paths,
      list.map(prefixes, fn(prefix) {
        Fields([
          #("pattern", Text(prefix <> "/_yumemi/live")),
          #("origin", Text("live")),
        ])
      }),
      case app.server.media {
        Some(media) -> [
          Fields([
            #("pattern", Text(trim_slash(media.path) <> "/*")),
            #("origin", Text("media")),
          ]),
        ]
        None -> []
      },
      list.map(prefixes, fn(prefix) {
        Fields([
          #("pattern", Text(prefix <> "/*")),
          #("origin", Text("lambda")),
        ])
      }),
      // Apps with frontends route all remaining requests (pages and static files) to the same Lambda function (default behavior)
      case faces {
        [] -> []
        _ -> [
          Fields([#("pattern", Text("*")), #("origin", Text("lambda"))]),
        ]
      },
    ])
  Fields([
    #("yumemi", Text(release)),
    #("input", Text(input)),
    #(
      "targets",
      Items(
        list.map(declared, fn(target) {
          case target {
            model.WorkersTarget -> Text("workers")
            model.LambdaTarget(..) -> Text("lambda")
          }
        }),
      ),
    ),
    #(
      "function",
      Fields([
        #("module", Text("src/gen/shell.lambda.mjs")),
        #("export", Text("handler")),
        #("runtime", Text("nodejs24.x")),
        #("invokeMode", Text("RESPONSE_STREAM")),
        #("authType", Text("NONE")),
      ]),
    ),
    #(
      "env",
      Items(
        list.map(env_table(app), fn(row) {
          Fields(
            list.append(
              [
                #("name", Text(row.name)),
                #("kind", Text(row.kind)),
                #("by", Text(row.by)),
                #("source", Text(row.source)),
              ],
              case row.note {
                "" -> []
                note -> [#("note", Text(note))]
              },
            ),
          )
        }),
      ),
    ),
    #(
      "crons",
      Items(
        list.map(crons, fn(cron) {
          Fields([
            #("workers", Text(cron.0)),
            #("scheduler", Text(cron.1)),
            #("timezone", Text("UTC")),
            #("source", Text(cron.2)),
            #(
              "input",
              Fields([
                #("yumemi", Text("cron")),
                #("cron", Text(cron.0)),
                #("at", Text("<aws.scheduler.scheduled-time>")),
              ]),
            ),
          ])
        }),
      ),
    ),
    #(
      "queue",
      Fields([
        #("receives", Flag(receives)),
        #("env", Text(queue_url)),
        #("reportBatchItemFailures", Flag(True)),
        #("maximumConcurrency", Number(2)),
      ]),
    ),
    #(
      "faces",
      Items(
        list.map(faces, fn(face) {
          Fields([
            #("face", Text(face.name)),
            #("dir", Text(face.dir)),
            #("module", Text(face_build_path(declared, face))),
          ])
        }),
      ),
    ),
    #(
      "statics",
      Items(
        list.map(faces, fn(face) {
          Fields([
            #("face", Text(face.name)),
            #("from", Text(face.dir <> "/priv/static")),
            #("to", Text("static/" <> face.name)),
            #("files", Number(list.length(face.statics))),
          ])
        }),
      ),
    ),
    #(
      "cloudfront",
      Fields([
        #("paths", Items(paths)),
        #(
          "originHeader",
          Fields([
            #("name", Text(origin_header)),
            #("secret", Text(origin_secret)),
          ]),
        ),
        #("originRequestPolicy", Text("AllViewerExceptHostHeader")),
        #(
          "viewerRequest",
          Fields([
            #("runtime", Text("cloudfront-js-2.0")),
            #("code", Text(viewer_request)),
          ]),
        ),
        #(
          "notes",
          Items(
            list.append(
              [
                Text(
                  "paths match from the top (they are listed narrowest first); create the behaviors in this order",
                ),
                Text(
                  "attach the viewerRequest Function to viewer-request of every behavior; it overwrites x-forwarded-host from the viewer's Host every time. If the viewer's x-forwarded-host reached the origin as is, a user could claim any <NAME>_HOST of the app",
                ),
              ],
              case faces {
                [] -> []
                _ -> [
                  Text(
                    "the module of faces is the face's entrance after gleam build in the face's dir (the shell imports it by a relative path); put the from of statics at to in the function bundle (the shell reads from to under LAMBDA_TASK_ROOT)",
                  ),
                ]
              },
            ),
          ),
        ),
      ]),
    ),
  ])
  |> render("")
  <> "\n"
}

fn trim_slash(path: String) -> String {
  case string.ends_with(path, "/") {
    True -> trim_slash(string.drop_end(path, 1))
    False -> path
  }
}

fn render(value: Json, indent: String) -> String {
  let inner = indent <> "  "
  case value {
    Text(text) -> json_string(text)
    Flag(True) -> "true"
    Flag(False) -> "false"
    Number(n) -> int.to_string(n)
    Items([]) -> "[]"
    Items(items) ->
      "[\n"
      <> string.join(
        list.map(items, fn(item) { inner <> render(item, inner) }),
        ",\n",
      )
      <> "\n"
      <> indent
      <> "]"
    Fields([]) -> "{}"
    Fields(fields) ->
      "{\n"
      <> string.join(
        list.map(fields, fn(field) {
          inner <> json_string(field.0) <> ": " <> render(field.1, inner)
        }),
        ",\n",
      )
      <> "\n"
      <> indent
      <> "}"
  }
}

// ── App JS warnings ──────────────────────────────────────────────────────────

/// Emits one warning line (exit 0) if app-provided JS (`src/**/*.{mjs,js,cjs}`) references
/// Workers-only APIs, pointing to the first match (`<path>:<line>`) and counting the rest.
pub fn star_notes(stars: List(#(String, String)), label: String) -> List(Note) {
  let found =
    stars
    |> list.filter_map(fn(star) {
      case string.split_once(star.0, "src/") {
        Ok(#("", rest)) ->
          case list.any([".mjs", ".js", ".cjs"], string.ends_with(rest, _)) {
            True -> Ok(#(rest, star.1))
            False -> Error(Nil)
          }
        _ -> Error(Nil)
      }
    })
    |> list.flat_map(fn(star) {
      gear.workers_parts(star.1)
      |> list.map(fn(part) {
        let place = star.0 <> ":" <> int.to_string(part.0) <> ")"
        // Strip trailing `(` on call matches (e.g. `env.MEDIA.get(`) before appending the location in parentheses
        case string.ends_with(part.1, "(") {
          True -> string.drop_end(part.1, 1) <> " (" <> place
          False -> part.1 <> " (" <> place
        }
      })
    })
  case found {
    [] -> []
    [first, ..rest] -> [
      Note(
        class: stop.Warning,
        text: label
          <> ": ★ touches Workers parts: "
          <> first
          <> case rest {
          [] -> ""
          _ -> " and " <> int.to_string(list.length(rest)) <> " more places"
        }
          <> " — this does not run on Lambda",
      ),
    ]
  }
}
