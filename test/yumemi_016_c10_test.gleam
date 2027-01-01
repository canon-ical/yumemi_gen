//// Cross-app call nonce replay protection, service-binding-only RPC checks, banning `conflict` as a `checks` name,
//// and repeated-conflict receiver logs. Tests codegen output (nonce table/SQL emission) and article 63 here;
//// signature v2, replay rejection, pruning boundary, binding detection, and receiver logs run in `yumemi_016_c10_check.mjs`.
//// Fixtures without these declarations produce unchanged generated output.

import gleam/list
import gleam/string
import gleeunit/should
import simplifile
import yumemi_gen
import yumemi_gen/internal/emit/system_nonce
import yumemi_gen/internal/stop

@external(javascript, "./yumemi_s1_test_ffi.mjs", "copy_app")
fn copy_app(from: String) -> String

@external(javascript, "./yumemi_s1_test_ffi.mjs", "remove_app")
fn remove_app(dir: String) -> Nil

@external(javascript, "./yumemi_s1_test_ffi.mjs", "edit")
fn edit(dir: String, path: String, from: String, to: String) -> Bool

@external(javascript, "./yumemi_016_c10_test_ffi.mjs", "c10_check")
fn c10_check() -> String

/// Read Service restricted to system-entrypoint callers only (`allow` contains only `System`).
const digest_service =
  "import yumemi/effect.{type Effect, Read}
import yumemi/step.{type Start, type Step}
import gen/allow/article as allow
import gen/root/article_digest.{type Actor, type Root, type Service, Service}
import gen/types/slug.{type Slug}
import gen/types/title.{type Title}

pub const effect: Effect = Read

pub type Args {
  Args(slug: Slug)
}

pub type Out {
  Out(title: Title, version: Int)
}

pub type Error

pub const service: Service(Args, Out, Error) = Service(
  allow: [allow.Clause(who: allow.System, at: allow.AnyPhase, owner: allow.NoOwner)],
  logic: logic,
)

pub fn logic(_by: Actor, it: Root, _args: Args) -> Step(Out, Error, Start) {
  step.done(Out(title: it.article.title, version: it.article.version))
}
"

const systems =
  "
pub const systems: List(server.System) = [
  server.System(name: \"crm_read\", methods: [server.SystemMethod(name: \"digest\", service: \"article_digest\", fields: [\"title\"])]),
]
"

/// Copies `fixture`, applies `edits` (path, old, new), optionally adds a system entrypoint, and runs codegen.
fn generated(
  fixture: String,
  with_systems: Bool,
  edits: List(#(String, String, String)),
  files: List(#(String, String)),
) -> #(List(#(String, String)), List(String)) {
  let dir = copy_app(fixture)
  case with_systems {
    True -> {
      let assert Ok(_) =
        simplifile.write(
          dir <> "/src/service/article_digest.gleam",
          digest_service,
        )
      let assert Ok(_) =
        simplifile.create_directory_all(dir <> "/db/queries/article_digest")
      let assert Ok(sql) =
        simplifile.read(dir <> "/db/queries/article_title/root.sql")
      let assert Ok(_) =
        simplifile.write(dir <> "/db/queries/article_digest/root.sql", sql)
      let assert Ok(_) = simplifile.append(dir <> "/src/server.gleam", systems)
      Nil
    }
    False -> Nil
  }
  list.each(edits, fn(item) {
    let #(path, old, new) = item
    edit(dir, path, old, new) |> should.be_true
  })
  list.each(files, fn(file) {
    let assert Ok(_) = simplifile.write(dir <> "/" <> file.0, file.1)
  })
  let assert Ok(#(made, notes)) = yumemi_gen.generate(dir)
  remove_app(dir)
  #(
    list.map(made, fn(file) { #(file.path, file.text) }),
    list.map(notes, stop.line),
  )
}

fn text_of(files: List(#(String, String)), path: String) -> String {
  let assert Ok(#(_, text)) = list.find(files, fn(file) { file.0 == path })
  text
}

fn has(files: List(#(String, String)), path: String) -> Bool {
  list.any(files, fn(file) { file.0 == path })
}

const take = "\"framework/system_nonce_take\": "

/// Verifies all 29 checks (signature, replay, pruning boundary, binding, receiver logs) pass.
pub fn nonce_binding_and_conflict_paths_test() {
  let out = c10_check()
  string.split(out, "\n")
  |> list.filter(fn(line) { !string.starts_with(line, "ok ") })
  |> should.equal([])
  string.split(out, "\n") |> list.length |> should.equal(29)
}

/// Apps declaring `Lambda` (`lambda_target`) emit nonce table DDL/SQL defaults and pass
/// `database`, `observe`, and `run` to `systemHttp` in both shells.
pub fn lambda_app_writes_nonce_table_test() {
  let #(files, _) = generated("gen/fixtures/lambda_target", False, [], [])
  text_of(files, "db/framework/system_nonce.sql")
  |> should.equal(system_nonce.ddl())
  let ddl = system_nonce.ddl()
  string.contains(ddl, "CONSTRAINT system_nonce_pkey PRIMARY KEY (nonce)")
  |> should.be_true
  string.contains(
    ddl,
    "CREATE INDEX IF NOT EXISTS system_nonce_at ON framework.system_nonce (at);",
  )
  |> should.be_true
  string.contains(
    text_of(files, "src/gen/sql.mjs"),
    take
      <> "\"-- GENERATED from framework.system_nonce_take — do not edit\\nWITH swept AS (DELETE FROM framework.system_nonce WHERE at<$3::timestamptz)\\nINSERT INTO framework.system_nonce(nonce,at) VALUES($1,$2::timestamptz) ON CONFLICT DO NOTHING RETURNING 1;\\n\"",
  )
  |> should.be_true
  string.contains(
    text_of(files, "src/gen/shell.lambda.mjs"),
    "names:[]}),database,observe,run});\n",
  )
  |> should.be_true
  string.contains(
    text_of(files, "src/gen/shell.mjs"),
    "names:[]}),database,observe,run});\n",
  )
  |> should.be_true
}

/// Apps declaring only `systems` (`lambda_target` without `Lambda`) also wire the nonce table in Workers `systemHttp`
/// and emit the DDL and SQL defaults.
pub fn systems_only_app_writes_nonce_table_test() {
  let #(files, notes) =
    generated(
      "gen/fixtures/lambda_target",
      True,
      [#("src/server.gleam", "  server.Lambda(faces: []),\n", "")],
      [],
    )
  list.filter(notes, fn(line) { string.contains(line, "(article 69)") })
  |> should.equal([])
  has(files, "src/gen/shell.lambda.mjs") |> should.be_false
  // Apps without Lambda omit the cron lease table (the nonce table comes from `systems`).
  has(files, "db/framework/cron_lease.sql") |> should.be_false
  text_of(files, "db/framework/system_nonce.sql")
  |> should.equal(system_nonce.ddl())
  string.contains(text_of(files, "src/gen/sql.mjs"), take) |> should.be_true
  string.contains(
    text_of(files, "src/gen/shell.mjs"),
    "systems:httpSystems({app:null,methods:systems,names:['crm_read']}),database,observe,run});\n",
  )
  |> should.be_true
}

/// Apps with neither `systems` nor `Lambda` (`manual_lock`) emit no nonce table or SQL.
pub fn undeclared_app_has_no_nonce_table_test() {
  let #(files, _) = generated("gen/fixtures/manual_lock", False, [], [])
  has(files, "db/framework/system_nonce.sql") |> should.be_false
  string.contains(text_of(files, "src/gen/sql.mjs"), "system_nonce")
  |> should.be_false
  string.contains(text_of(files, "src/gen/shell.mjs"), "systemHttp")
  |> should.be_false
}

/// Article 63: a `checks` entry named `conflict` (matching verb CAS conflict code) is rejected even when SQL exists.
pub fn checks_named_conflict_stops_test() {
  let #(_, notes) =
    generated(
      "gen/fixtures/manual_lock",
      False,
      [
        #(
          "src/server.gleam",
          "checks: [\"note_gone\"]",
          "checks: [\"conflict\"]",
        ),
      ],
      [
        #(
          "db/queries/note_edit/conflict.sql",
          "SELECT true FROM app.note n WHERE n.id=$1::uuid;\n",
        ),
      ],
    )
  list.filter(notes, fn(line) { string.contains(line, "(article 63)") })
  |> should.equal([
    "[exit 4 contradiction] server.gleam: verbs ManualVerb(service: \"note_edit\", name: \"hold\"): the checks name \"conflict\" cannot be used (it is the code of a lost CAS of the verb, so a failed check is not counted as a business failure and is retried forever) (article 63) — use another name",
  ])
}

/// Article 63: similar names like `conflicted` are allowed.
pub fn checks_named_like_conflict_passes_test() {
  let #(_, notes) =
    generated(
      "gen/fixtures/manual_lock",
      False,
      [
        #(
          "src/server.gleam",
          "checks: [\"note_gone\"]",
          "checks: [\"conflicted\"]",
        ),
      ],
      [
        #(
          "db/queries/note_edit/conflicted.sql",
          "SELECT true FROM app.note n WHERE n.id=$1::uuid;\n",
        ),
      ],
    )
  list.filter(notes, fn(line) { string.contains(line, "(article 63)") })
  |> should.equal([])
}
