//// Harden gate, analytics endpoint, Store, and runtime guards prior to publishing.
//// Checks added for rules 35-37 copy `gen/fixtures/cms`, break one spot each, and assert exit codes.
//// Runtime checks invoke `yumemi/server/http.mjs` with a fake spec; gate checks invoke the cms fixture's generated `gate.mjs`.

import gleam/list
import gleam/string
import gleeunit/should
import yumemi/front/attr
import yumemi/front/css
import yumemi/front/el
import yumemi/front/html
import yumemi/front/sketch_css
import yumemi_gen
import yumemi_gen/internal/stop

const fixture = "gen/fixtures/cms"

@external(javascript, "./yumemi_s1_test_ffi.mjs", "copy_app")
fn copy_app(from: String) -> String

@external(javascript, "./yumemi_s1_test_ffi.mjs", "remove_app")
fn remove_app(dir: String) -> Nil

@external(javascript, "./yumemi_s1_test_ffi.mjs", "edit")
fn edit(dir: String, path: String, from: String, to: String) -> Bool

/// Copy the fixture, replace `from` with `to` in `path`, generate, and return (exit_code, diagnostic_lines, written_files).
fn generated(
  edits: List(#(String, String, String)),
) -> #(Int, List(String), List(#(String, String))) {
  let dir = copy_app(fixture)
  list.each(edits, fn(item) {
    let #(path, from, to) = item
    edit(dir, path, from, to) |> should.be_true
  })
  let assert Ok(#(files, notes)) = yumemi_gen.generate(dir)
  remove_app(dir)
  #(
    stop.worst(notes),
    list.map(notes, fn(note) { stop.line(note) }),
    list.map(files, fn(file) { #(file.path, file.text) }),
  )
}

fn broken(edits: List(#(String, String, String))) -> #(Int, List(String)) {
  let #(code, lines, _) = generated(edits)
  #(code, lines)
}

fn names(lines: List(String), text: String) -> Bool {
  list.any(lines, fn(line) { string.contains(line, text) })
}

const gate = "public/src/gate.gleam"

const store_sink =
  "sink: Store(
      resolve: Some(\"page_resolve\"),
      rollup_by: [\"section\"],
      exclude_when: [\"own\"],
    ),"

const resolve = "src/service/page_resolve.gleam"

/// Switch the pageview endpoint to `ToService("page_resolve")` and set `page_resolve`'s Args to `args`.
fn to_service(args: String) -> List(#(String, String, String)) {
  [
    #(gate, store_sink, "sink: ToService(\"page_resolve\"),"),
    #(gate, "Slug, Store,", "Slug, ToService,"),
    #(resolve, "Args(path: String)", args),
    #(
      resolve,
      "import gleam/string",
      "import gleam/option\nimport gleam/string\nimport gen/types/title\nimport yumemi/time\n\npub type NavKind {\n  Initial\n  Reload\n  Spa\n}",
    ),
  ]
}

// ── Rule 35: FromQuery.name cannot collide with sink event field names ───────

pub fn from_query_name_must_not_be_an_event_field_test() {
  // Remove the same-named field from `fields` so only `FromQuery` carries that name (bypassing the duplicate check)
  [
    #("NavKind,\n", "kind"),
    #("ClientAt,\n", "client_at"),
    #("Previous,\n", "prev"),
    #("Referrer,\n", "referrer_host"),
  ]
  |> list.each(fn(pair) {
    let #(field, name) = pair
    let #(code, lines) =
      broken([
        #(gate, "      " <> field, ""),
        #(gate, "name: \"source_key\"", "name: \"" <> name <> "\""),
      ])
    code |> should.equal(4)
    names(
      lines,
      "the name `"
        <> name
        <> "` of FromQuery must be [a-z][a-z0-9_]* and not a field name of the receiver's event",
    )
    |> should.be_true
    names(lines, "appears twice") |> should.be_false
  })
}

// ── Rule 36: ToService Args ids and types ────────────────────────────────────

pub fn to_service_args_need_id_test() {
  let #(code, lines) =
    broken(to_service(
      "Args(path: String, kind: String, source_key: option.Option(String))",
    ))
  code |> should.equal(3)
  names(lines, "ToService(\"page_resolve\"): Args has no field `id`")
  |> should.be_true
}

pub fn to_service_needs_anyone_or_party_clause_test() {
  let args = "Args(id: String, path: String)"
  let #(code, lines) =
    broken(
      list.append(to_service(args), [
        #(resolve, "who: allow.Anyone,", "who: allow.Staff,"),
      ]),
    )
  code |> should.equal(3)
  names(
    lines,
    "ToService(\"page_resolve\"): the Service's allow has no `Anyone` or `Party` clause",
  )
  |> should.be_true
  // A `Party` allow clause passes (the test above already covers `Anyone`)
  let #(code, lines) =
    broken(
      list.append(to_service(args), [
        #(resolve, "who: allow.Anyone,", "who: allow.Party,"),
      ]),
    )
  code |> should.equal(0)
  names(lines, "has no `Anyone` or `Party` clause") |> should.be_false
}

pub fn to_service_args_take_app_types_test() {
  // Same shape as `pageview_record`: value type, Datetime, 3-variant enum, and Option value type
  let #(code, lines) =
    broken(to_service(
      "Args(id: title.Title, client_at: time.Datetime, kind: NavKind, path: title.Title, prev: option.Option(title.Title), referrer_path: option.Option(String), referrer_host: option.Option(title.Title), source_key: option.Option(title.Title))",
    ))
  code |> should.equal(0)
  lines
  // `ToService` is reported in the per-surface escape-hatch count line rather than as a standalone warning
  |> list.filter(fn(line) { !string.contains(line, "ToService counting sinks") })
  |> should.equal([])
}

pub fn to_service_args_type_must_decode_from_event_test() {
  [
    #("kind: Int", "kind"),
    #("kind: Bool", "kind"),
    #("client_at: time.Date", "client_at"),
    #("path: Int", "path"),
    #("source_key: option.Option(Int)", "source_key"),
  ]
  |> list.each(fn(pair) {
    let #(field, name) = pair
    let base = [
      #("id", "id: String"),
      #("kind", "kind: NavKind"),
      #("client_at", "client_at: time.Datetime"),
      #("path", "path: String"),
      #("source_key", "source_key: option.Option(String)"),
    ]
    let args =
      base
      |> list.map(fn(row) {
        case row.0 == name {
          True -> field
          False -> row.1
        }
      })
      |> string.join(", ")
    let #(code, lines) = broken(to_service("Args(" <> args <> ")"))
    code |> should.equal(4)
    names(
      lines,
      "the type of the Args field `"
        <> name
        <> "` cannot be decoded from the event's value",
    )
    |> should.be_true
  })
  // An enum missing any of the three variants cannot accept `kind`
  let #(code, lines) =
    broken(
      list.append(
        to_service(
          "Args(id: String, kind: NavKind, client_at: time.Datetime, path: String)",
        ),
        [#(resolve, "  Reload\n  Spa\n", "  Reload\n")],
      ),
    )
  code |> should.equal(4)
  names(
    lines,
    "the type of the Args field `kind` cannot be decoded from the event's value",
  )
  |> should.be_true
}

// ── Rule 37: Store fields must include Path ──────────────────────────────────

pub fn store_needs_path_field_test() {
  let #(code, lines) = broken([#(gate, "      Path,\n", "")])
  code |> should.equal(3)
  names(lines, "public/gate: pageview: Store: fields has no Path")
  |> should.be_true
}

// ── Color in Args ────────────────────────────────────────────────────────────

pub fn service_args_take_color_test() {
  let #(code, lines, files) =
    generated([
      #(
        "src/service/article_create.gleam",
        "import yumemi/er.{type Key}",
        "import yumemi/er.{type Key}\nimport yumemi/front/color",
      ),
      #(
        "src/service/article_create.gleam",
        "    slug: Slug,\n",
        "    slug: Slug,\n    accent: color.Color,\n",
      ),
    ])
  code |> should.equal(0)
  names(lines, "cannot derive a decoder from its type") |> should.be_false
  let assert Ok(runtime) = list.key_find(files, "src/gen/http_runtime.mjs")
  string.contains(runtime, "['accent',['color']]") |> should.be_true
}

// ── Gate, CSP, and sink endpoint (Node) ──────────────────────────────────────

@external(javascript, "./yumemi_012_y6_test_ffi.mjs", "gate_checks")
fn gate_checks() -> String

@external(javascript, "./yumemi_012_y6_test_ffi.mjs", "receiver_checks")
fn receiver_checks() -> String

@external(javascript, "./yumemi_012_y6_test_ffi.mjs", "shell_checks")
fn shell_checks() -> String

fn count(text: String, part: String) -> Int {
  list.length(string.split(text, part)) - 1
}

pub fn gate_read_failures_are_not_found_forbidden_or_unavailable_test() {
  let out = gate_checks()
  string.contains(out, "NG ") |> should.be_false
  string.contains(out, "STDERR") |> should.be_false
  count(out, "ok ") |> should.equal(12)
}

pub fn shell_session_read_5xx_is_unavailable_test() {
  let out = shell_checks()
  string.contains(out, "NG ") |> should.be_false
  string.contains(out, "STDERR") |> should.be_false
  count(out, "ok ") |> should.equal(11)
}

pub fn receiver_to_service_requires_cookie_and_logs_test() {
  let out = receiver_checks()
  string.contains(out, "NG ") |> should.be_false
  string.contains(out, "STDERR") |> should.be_false
  count(out, "ok ") |> should.equal(13)
}

pub fn csp_has_self_on_every_declared_directive_test() {
  let #(code, _, files) = generated([])
  code |> should.equal(0)
  let assert Ok(gate_mjs) = list.key_find(files, "public/src/gen/gate.mjs")
  string.contains(
    gate_mjs,
    "\"/article/:slug\": \"frame-src 'self' https://frames.example https://*.video.example; img-src 'self' https://img.example\"",
  )
  |> should.be_true
  string.contains(
    gate_mjs,
    "\"/status\": \"connect-src 'self' https://api.example; media-src 'self' https://media.example\"",
  )
  |> should.be_true
  count(gate_mjs, "'self'") |> should.equal(4)
}

pub fn shell_read_5xx_is_unavailable_test() {
  let #(_, _, files) = generated([])
  let assert Ok(shell) = list.key_find(files, "public/src/gen/shell.mjs")
  string.contains(shell, "if (response.status >= 500) {") |> should.be_true
  string.contains(shell, "return failure(503, \"unavailable\");")
  |> should.be_true
  string.contains(
    shell,
    "console.error(source.root ? \"yumemi shell: root read error\"",
  )
  |> should.be_true
}

// ── Guards ───────────────────────────────────────────────────────────────────

pub fn form_action_takes_the_url_fence_test() {
  [
    "javascript:alert(1)", "JaVaScript:alert(1)", " javascript:alert(1)",
    "\tjavascript:alert(1)", "data:text/html,x",
  ]
  |> list.each(fn(url) {
    html.form_([attr.action(url)], [])
    |> el.to_string
    |> should.equal("<form></form>")
  })
  ["/search", "search?q=a", "http://example.com/x", "https://example.com/x"]
  |> list.each(fn(url) {
    html.form_([attr.action(url)], [])
    |> el.to_string
    |> should.equal("<form action=\"" <> url <> "\"></form>")
  })
}

pub fn named_font_family_takes_the_fence_test() {
  [
    "x;} body{color:red", "x;}", "a</style><script>",
    "\"Noto Sans JP\"; color: red", "var(--x);}", "var(--X)", "\"a\\\"b\"",
    "url(x)", "a /* c */", "", "a,,b",
  ]
  |> list.each(fn(value) {
    sketch_css.font_family(css.Named(value)) |> should.equal("unset")
  })
  [
    "var(--ma-font-ui)", "var(--ma-article-font)",
    "\"Noto Sans JP\", sans-serif", "'Hiragino Sans', system-ui",
    "\"ヒラギノ角ゴ ProN\", serif", "Noto Sans JP",
  ]
  |> list.each(fn(value) {
    sketch_css.font_family(css.Named(value)) |> should.equal(value)
  })
}
