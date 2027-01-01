//// 0.16.0 failure codes and statuses `failures` (`Status`, `ServiceStatus`, `Constraint`),
//// excluding pageview Services from the route table (rule 66), browser key logging, `Origins` matching/logging,
//// and `unnamed_type` field names. Generator checks copy fixtures and declare `failures`;
//// entry checks (`http.mjs` via `yumemi_016_b13_check.mjs`) run with a fake spec.

import gleam/list
import gleam/string
import gleeunit/should
import yumemi_gen
import yumemi_gen/internal/stop

const notes = "gen/fixtures/notes"

const cms = "gen/fixtures/cms"

@external(javascript, "./yumemi_s1_test_ffi.mjs", "copy_app")
fn copy_app(from: String) -> String

@external(javascript, "./yumemi_s1_test_ffi.mjs", "remove_app")
fn remove_app(dir: String) -> Nil

@external(javascript, "./yumemi_s1_test_ffi.mjs", "edit")
fn edit(dir: String, path: String, from: String, to: String) -> Bool

@external(javascript, "./yumemi_016_b13_test_ffi.mjs", "check")
fn check(which: String) -> String

/// Copy fixture `from`, apply `edits`, generate, and return (exit_code, diagnostics, `http_runtime.mjs`).
fn generated(
  from: String,
  edits: List(#(String, String, String)),
) -> #(Int, List(String), String) {
  let dir = copy_app(from)
  list.each(edits, fn(item) {
    let #(path, old, new) = item
    edit(dir, path, old, new) |> should.be_true
  })
  let assert Ok(#(files, found)) = yumemi_gen.generate(dir)
  remove_app(dir)
  let http = case
    list.find(files, fn(file) { file.path == "src/gen/http_runtime.mjs" })
  {
    Ok(file) -> file.text
    Error(_) -> ""
  }
  #(stop.worst(found), list.map(found, stop.line), http)
}

/// Write `failures` into `src/server.gleam` in a copy of the notes fixture.
fn failures(text: String) -> List(#(String, String, String)) {
  [
    #(
      "src/server.gleam",
      "// ★ src/server.gleam",
      "import yumemi/server\n\npub const failures: List(server.Failure) = ["
        <> text
        <> "]\n\n// ★ src/server.gleam",
    ),
  ]
}

fn quiet(lines: List(String)) -> List(String) {
  list.filter(lines, fn(line) { !string.contains(line, "[exit 0 warning]") })
}

fn says(lines: List(String), text: String) -> Bool {
  list.any(lines, fn(line) { string.contains(line, text) })
}

// ── Generation: failures table ───────────────────────────────────────────────

/// All three forms pass generation and emit the `failures` table in declaration order.
pub fn failures_are_generated_test() {
  let #(code, lines, http) =
    generated(
      notes,
      failures(
        "server.Status(code: \"title_taken\", status: 409), server.ServiceStatus(service: \"note_edit\", code: \"not_found\", status: 404), server.ServiceStatus(service: \"note_edit\", code: \"title_taken\", status: 422), server.ServiceStatus(service: \"note_delete\", code: \"not_found\", status: 410), server.Constraint(name: \"note_title_key\", code: \"title_taken\")",
      ),
    )
  quiet(lines) |> should.equal([])
  code |> should.equal(0)
  string.contains(
    http,
    "const failures={status:{'title_taken':409},services:{'note_edit':{'not_found':404,'title_taken':422},'note_delete':{'not_found':410}},constraints:{'note_title_key':'title_taken'}};\n",
  )
  |> should.be_true
  string.contains(http, ",subjectFree,apiKeyPattern:keyPattern,failures});\n")
  |> should.be_true
}

/// A `Status` and `ServiceStatus` with the same code, or two `ServiceStatus` entries on different Services, do not conflict.
pub fn same_code_in_different_rows_is_fine_test() {
  let #(code, lines, _) =
    generated(
      notes,
      failures(
        "server.Status(code: \"not_found\", status: 404), server.ServiceStatus(service: \"note_edit\", code: \"not_found\", status: 410), server.ServiceStatus(service: \"note_delete\", code: \"not_found\", status: 422), server.Constraint(name: \"a\", code: \"not_found\"), server.Constraint(name: \"b\", code: \"not_found\")",
      ),
    )
  quiet(lines) |> should.equal([])
  code |> should.equal(0)
}

/// Rule 65: out-of-range status, unknown Service, duplicates, and invalid code/constraint names fail with exit 4.
pub fn failure_conflicts_stop_test() {
  let #(code, lines, _) =
    generated(
      notes,
      failures(
        "server.Status(code: \"moved\", status: 302), server.ServiceStatus(service: \"note_edit\", code: \"big\", status: 600), server.ServiceStatus(service: \"no_such\", code: \"x\", status: 404), server.Status(code: \"dup\", status: 409), server.Status(code: \"dup\", status: 409), server.ServiceStatus(service: \"note_edit\", code: \"twice\", status: 400), server.ServiceStatus(service: \"note_edit\", code: \"twice\", status: 404), server.Constraint(name: \"note_key\", code: \"a\"), server.Constraint(name: \"note_key\", code: \"b\"), server.Status(code: \"Bad-Code\", status: 400), server.Constraint(name: \"Note-Key\", code: \"c\"), server.Constraint(name: \"cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc\", code: \"c\"), server.Constraint(name: \"ddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd\", code: \"c\")",
      ),
    )
  code |> should.equal(4)
  says(
    lines,
    "Status(code: \"moved\"): status 302 is outside 400–599 (article 65)",
  )
  |> should.be_true
  says(
    lines,
    "ServiceStatus(service: \"note_edit\", code: \"big\"): status 600 is outside 400–599 (article 65)",
  )
  |> should.be_true
  says(
    lines,
    "ServiceStatus(service: \"no_such\", code: \"x\"): no such Service (article 65)",
  )
  |> should.be_true
  says(lines, "Status(code: \"dup\") appears more than once (article 65)")
  |> should.be_true
  says(
    lines,
    "ServiceStatus(service: \"note_edit\", code: \"twice\") appears more than once (article 65)",
  )
  |> should.be_true
  says(
    lines,
    "Constraint(name: \"note_key\") appears more than once (article 65)",
  )
  |> should.be_true
  says(
    lines,
    "Status(code: \"Bad-Code\"): code \"Bad-Code\" is not [a-z][a-z0-9_]*",
  )
  |> should.be_true
  says(
    lines,
    "Constraint(name: \"Note-Key\"): the constraint name is not a plain SQL identifier",
  )
  |> should.be_true
  // PostgreSQL truncates identifiers to 63 bytes: 64 bytes fail, 63 bytes pass
  says(lines, "the constraint name is longer than 63 bytes (article 65)")
  |> should.be_true
  says(
    lines,
    "Constraint(name: \"cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc\"): the constraint name is longer than 63 bytes",
  )
  |> should.be_true
  says(
    lines,
    "Constraint(name: \"ddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd\")",
  )
  |> should.be_false
  // Range boundaries (400 and 599) pass
  let #(code, _, _) =
    generated(
      notes,
      failures(
        "server.Status(code: \"low\", status: 400), server.Status(code: \"high\", status: 599)",
      ),
    )
  code |> should.equal(0)
}

/// Apps without declarations omit `failures` from `http_runtime.mjs`.
pub fn undeclared_app_has_no_failures_test() {
  let #(code, _, http) = generated(notes, [])
  code |> should.equal(0)
  string.contains(http, "failures") |> should.be_false
}

// ── Generation: Origins on API key entries ───────────────────────────────────

/// Specifying `Origins` on an API key entry fails with exit 4 (Origin checks do not run on API key entries).
pub fn origins_on_an_api_key_entry_stops_test() {
  let #(code, lines, _) =
    generated(notes, [
      #(
        "src/entry.gleam",
        "import yumemi/entry.{type Entry, All, Anonymous, AnySubject, Http, NoPages}",
        "import yumemi/entry.{type Entry, All, Anonymous, AnySubject, ApiKey, HttpApi, NoPages}",
      ),
      #(
        "src/entry.gleam",
        "  Http(\n    name: \"api\",",
        "  HttpApi(\n    name: \"api\",",
      ),
      #(
        "src/entry.gleam",
        "    pages: NoPages,",
        "    credential: ApiKey(per_minute: 60),\n    pages: NoPages,",
      ),
      #(
        "src/server.gleam",
        "// ★ src/server.gleam",
        "import yumemi/server\n\npub const intake: List(server.Intake) = [server.Origins(entry: \"api\", env: \"API_ORIGINS\")]\n\n// ★ src/server.gleam",
      ),
    ])
  code |> should.equal(4)
  says(
    lines,
    "Origins(entry: \"api\"): the entry uses an API key and does not look at Origin",
  )
  |> should.be_true
}

// ── Generation: pageview Service routes (rule 66) ────────────────────────────

const gate = "public/src/gate.gleam"

const resolve = "src/service/page_resolve.gleam"

/// Switch the cms copy's pageview endpoint to `ToService("page_resolve")` (using `pageview_record`-shaped Args).
fn to_service() -> List(#(String, String, String)) {
  [
    #(
      gate,
      "sink: Store(
      resolve: Some(\"page_resolve\"),
      rollup_by: [\"section\"],
      exclude_when: [\"own\"],
    ),",
      "sink: ToService(\"page_resolve\"),",
    ),
    #(gate, "Slug, Store,", "Slug, ToService,"),
    #(
      resolve,
      "Args(path: String)",
      "Args(id: title.Title, client_at: time.Datetime, kind: NavKind, path: title.Title, prev: option.Option(title.Title), referrer_path: option.Option(String), referrer_host: option.Option(title.Title), source_key: option.Option(title.Title))",
    ),
    #(
      resolve,
      "import gleam/string",
      "import gleam/option\nimport gleam/string\nimport gen/types/title\nimport yumemi/time\n\npub type NavKind {\n  Initial\n  Reload\n  Spa\n}",
    ),
  ]
}

fn with_server(text: String) -> List(#(String, String, String)) {
  list.append(to_service(), [
    #(
      "src/server.gleam",
      "pub const attached: List(server.Attached) = [",
      text <> "\n\npub const attached: List(server.Attached) = [",
    ),
  ])
}

/// Route declarations (`Route`, `RouteVia`, aliases) referencing a pageview Service fail with exit 4; `Internal` passes.
pub fn counted_service_has_no_route_test() {
  let #(code, lines, _) = generated(cms, to_service())
  code |> should.equal(0)
  says(lines, "(article 66)") |> should.be_false
  let #(code, lines, _) =
    generated(
      cms,
      with_server(
        "pub const routes: List(server.Route) = [server.Route(service: \"page_resolve\", method: Post, path: \"/api/pv\")]",
      ),
    )
  code |> should.equal(4)
  says(
    lines,
    "routes POST /api/pv names page_resolve, the counting sink Service of the gate's pageview (public) (article 66) — only the pageview endpoint calls a counting sink Service; give it no route",
  )
  |> should.be_true
  let #(code, lines, _) =
    generated(
      cms,
      with_server(
        "pub const aliases: List(server.Alias) = [server.Alias(name: \"pv_alt\", service: \"page_resolve\", method: Post, path: \"/api/pv2\", credential: server.Session, external_id: False)]",
      ),
    )
  code |> should.equal(4)
  says(
    lines,
    "aliases pv_alt names page_resolve, the counting sink Service of the gate's pageview (public) (article 66) — only the pageview endpoint calls a counting sink Service; give it no route",
  )
  |> should.be_true
  let #(code, lines, _) =
    generated(
      cms,
      with_server(
        "pub const routes: List(server.Route) = [server.Internal(service: \"page_resolve\")]",
      ),
    )
  says(lines, "(article 66)") |> should.be_false
  code |> should.equal(0)
}

// ── Entry checks (child Node) ────────────────────────────────────────────────

fn all_ok(output: String) -> Nil {
  let lines = string.split(output, "\n")
  list.filter(lines, fn(line) { !string.starts_with(line, "ok ") })
  |> should.equal([])
  { output != "" } |> should.be_true
}

/// Domain failure status precedence: `services`, `status`, app `failure_status`, then 422 (unchanged without table).
pub fn failure_status_reads_the_table_first_test() {
  check("status") |> all_ok
}

/// DB constraint violations map to the domain failure code in `constraints` (unlisted constraints stay 503).
pub fn constraint_maps_to_a_business_failure_test() {
  check("constraint") |> all_ok
}

/// Pageview Services (and their aliases) are excluded from HTTP route matching while remaining callable from the sink.
pub fn counted_service_is_not_routed_test() {
  check("counted") |> all_ok
}

/// Missing or too-short browser keys log one line with the reason and binding name (never the key value).
pub fn browser_key_refusal_is_logged_test() {
  check("keys") |> all_ok
}

/// `Origins` comparison lowercases and strips default ports, logging one line on mismatch (unchanged without declaration).
pub fn origins_are_normalized_and_logged_test() {
  check("origins") |> all_ok
}

/// `unnamed_type` log messages omit raw JS object keys (Gleam value field names are included).
pub fn unnamed_type_hides_plain_object_keys_test() {
  check("log") |> all_ok
}
