//// yumemi_gen 1.0.0: the `yumemi` 1.0 builder declarations are read as the constructor calls the readers know, and
//// article 92 (`auth()` / `auth_connectors()` without `yumemi_auth` in `[dependencies]`).

import glance
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleeunit/should
import simplifile
import yumemi_gen
import yumemi_gen/internal/emit/back
import yumemi_gen/internal/emit/hash
import yumemi_gen/internal/glance_util as g
import yumemi_gen/internal/reader
import yumemi_gen/internal/source.{type Unit}
import yumemi_gen/internal/stop

fn module(text: String) -> glance.Module {
  let assert Ok(module) = glance.module(text)
  module
}

fn unit(path: String, text: String) -> Unit {
  source.Unit(path: path, text: text, module: module(text))
}

// ── builder chains fold back into constructor calls ───────────────────────────

const entries_text =
  "import yumemi/entry.{Anonymous, All}

pub fn entries() {
  [
    entry.http(\"public\", [PublicHost], \"/api\")
    |> entry.with_admit(Anonymous)
    |> entry.with_services(All),
  ]
}
"

fn first_entry(text: String) -> glance.Expression {
  let assert Some(constant) = g.find_constant(module(text), "entries")
  let assert [entry, ..] = g.list_elements(constant.value)
  entry
}

fn ctor_of(expression: glance.Expression, label: String) -> String {
  let assert Some(value) = g.labelled(expression, label)
  let assert Some(name) = g.ctor_name(value)
  name
}

pub fn builder_chain_folds_to_the_constructor_test() {
  let entry = first_entry(entries_text)
  g.ctor_name(entry) |> should.equal(Some("Http"))
  let assert Some(name) = g.labelled(entry, "name")
  g.string_value(name) |> should.equal(Some("public"))
  let assert Some(prefix) = g.labelled(entry, "prefix")
  g.string_value(prefix) |> should.equal(Some("/api"))
  ctor_of(entry, "admit") |> should.equal("Anonymous")
  ctor_of(entry, "services") |> should.equal("All")
  // a field the chain does not set takes the builder's default
  ctor_of(entry, "pages") |> should.equal("AllPages")
}

pub fn old_constructor_form_is_read_unchanged_test() {
  let text =
    "pub const entries = [Http(name: \"a\", hosts: [], prefix: \"/x\", admit: Anonymous, subject: AnySubject, services: All, pages: NoPages)]"
  let entry = first_entry(text)
  g.ctor_name(entry) |> should.equal(Some("Http"))
  ctor_of(entry, "admit") |> should.equal("Anonymous")
  ctor_of(entry, "pages") |> should.equal("NoPages")
}

pub fn unfold_builder_lists_the_steps_in_order_test() {
  let text =
    "pub fn entries() {\n  entry.http(\"a\", [], \"/x\") |> entry.with_admit(Anonymous) |> entry.with_services(All)\n}\n"
  let parsed = module(text)
  let assert Ok(Some(constant)) = g.raw_declaration(parsed, "entries")
  let assert Ok(chain) = g.unfold_builder([], parsed, constant.value, 8)
  chain.base_name |> should.equal("http")
  list.map(chain.steps, fn(step) { step.name })
  |> should.equal(["with_admit", "with_services"])
}

fn chain_text(steps: Int) -> String {
  let step = "\n  |> entry.with_admit(Anonymous)"
  "import yumemi/entry\n\npub fn entries() {\n  entry.http(\"a\", [], \"/x\")"
  <> string.repeat(step, steps)
  <> "\n}\n"
}

/// 11 steps chained (the `musearch` shape) fold; the old limit of 8 stopped them with exit 4.
pub fn twelve_level_builder_chain_folds_test() {
  let parsed = module(chain_text(11))
  let assert Ok(Some(constant)) = g.raw_declaration(parsed, "entries")
  let assert Ok(chain) =
    g.unfold_builder([], parsed, constant.value, g.builder_depth)
  chain.base_name |> should.equal("http")
  list.length(chain.steps) |> should.equal(11)
  let assert Ok(Some(_)) = g.find_declaration(parsed, "entries")
}

pub fn builder_chain_deeper_than_the_limit_stops_test() {
  g.builder_depth |> should.equal(32)
  // the limit itself still folds
  let ok = module(chain_text(g.builder_depth - 1))
  let assert Ok(Some(_)) = g.find_declaration(ok, "entries")
  // one step more stops with a named detail
  let deep = module(chain_text(g.builder_depth))
  let assert Error(detail) = g.find_declaration(deep, "entries")
  string.contains(detail, "nested deeper than 32 levels") |> should.be_true
}

/// `gleam format` writes `86400` as `86_400`; the readers must take both as the same number.
pub fn underscored_integer_literal_is_read_test() {
  let parsed = module("pub const ttl = 86_400\n")
  let assert Some(constant) = g.find_constant(parsed, "ttl")
  let assert Some(raw) = g.int_value(constant.value)
  raw |> should.equal("86_400")
  g.parse_int(raw) |> should.equal(Ok(86_400))
  g.parse_int("86400") |> should.equal(Ok(86_400))
  g.parse_int("1_000_000") |> should.equal(Ok(1_000_000))
  g.parse_int("x") |> should.equal(Error(Nil))
}

pub fn unknown_builder_step_is_an_error_test() {
  let text =
    "import yumemi/entry\n\npub fn entries() {\n  [entry.http(\"a\", [], \"/x\") |> entry.with_nothing(1)]\n}\n"
  let assert Error(detail) = g.find_declaration(module(text), "entries")
  string.contains(detail, "unknown builder step") |> should.be_true
  string.contains(detail, "with_nothing") |> should.be_true
}

/// A builder that cannot be folded is a contradiction in the declaration, not a syntax error: the app stops with
/// exit 4 and names the file and the step.
pub fn unknown_builder_step_stops_with_exit_4_test() {
  let dir = "build/yg1-unknown-step"
  let _ = simplifile.delete(dir)
  let assert Ok(_) = simplifile.create_directory_all(dir <> "/src")
  let assert Ok(_) =
    simplifile.write(
      dir <> "/src/entry.gleam",
      "import yumemi/entry\n\npub fn entries() {\n  [entry.http(\"a\", [], \"/x\") |> entry.with_nothing(1)]\n}\n",
    )
  let result = yumemi_gen.generate(dir)
  let _ = simplifile.delete(dir)
  let assert Error(note) = result
  note.class |> should.equal(stop.Conflict)
  stop.code(note.class) |> should.equal(4)
  string.contains(note.text, "src/entry.gleam") |> should.be_true
  string.contains(note.text, "with_nothing") |> should.be_true
}

pub fn private_declaration_is_an_error_test() {
  let text = "fn entries() {\n  []\n}\n"
  case g.find_declaration(module(text), "entries") {
    Ok(None) | Error(_) -> Nil
    Ok(Some(_)) -> should.fail()
  }
}

// ── article 92 ────────────────────────────────────────────────────────────────

const server_with_auth =
  "import yumemi_auth as auth_pkg\n\npub fn auth() {\n  auth_pkg.new()\n}\n"

const server_without_auth = "pub fn targets() {\n  []\n}\n"

const toml_without =
  "name = \"app\"\nversion = \"0.1.0\"\n\n[dependencies]\nyumemi = \">= 1.0.0 and < 2.0.0\"\ngleam_stdlib = \">= 0.44.0 and < 2.0.0\"\n"

const toml_with =
  "name = \"app\"\nversion = \"0.1.0\"\n\n[dependencies]\nyumemi = \">= 1.0.0 and < 2.0.0\"\nyumemi_auth = \">= 0.1.0 and < 1.0.0\"\n"

fn with_app(toml: String, run: fn(String) -> a) -> a {
  let dir = "build/yg1-article92"
  let _ = simplifile.delete(dir)
  let assert Ok(_) = simplifile.create_directory_all(dir)
  let assert Ok(_) = simplifile.write(dir <> "/gleam.toml", toml)
  let result = run(dir)
  let _ = simplifile.delete(dir)
  result
}

pub fn article_92_stops_auth_without_yumemi_auth_test() {
  use dir <- with_app(toml_without)
  let notes =
    yumemi_gen.auth_dependency_notes(dir, [unit("server", server_with_auth)])
  let assert [note] = notes
  note.class |> should.equal(stop.Conflict)
  stop.code(note.class) |> should.equal(4)
  string.contains(note.text, "(article 92)") |> should.be_true
  string.contains(note.text, "yumemi_auth") |> should.be_true
}

pub fn article_92_names_auth_connectors_test() {
  use dir <- with_app(toml_without)
  let text = "pub fn auth_connectors() {\n  []\n}\n"
  let assert [note] =
    yumemi_gen.auth_dependency_notes(dir, [unit("server", text)])
  string.contains(note.text, "auth_connectors()") |> should.be_true
  string.contains(note.text, "(article 92)") |> should.be_true
}

pub fn article_92_passes_with_yumemi_auth_test() {
  use dir <- with_app(toml_with)
  yumemi_gen.auth_dependency_notes(dir, [unit("server", server_with_auth)])
  |> should.equal([])
}

pub fn article_92_ignores_an_app_without_auth_test() {
  use dir <- with_app(toml_without)
  yumemi_gen.auth_dependency_notes(dir, [unit("server", server_without_auth)])
  |> should.equal([])
}

// ── `auth_connectors()` is read, and its Unlink port names `auth.Provider` ──────

const auth_connectors_server =
  "import yumemi/server
import yumemi_auth as auth

pub fn connectors() {
  [server.connector(\"mail\", [server.Send(name: \"notify\", op: \"notify\")])]
}

pub fn auth_connectors() {
  [
    auth.connector(\"idp\", [
      auth.call_port(\"party_info\", auth.PartyInfo),
      auth.task_port(\"unlink\", auth.Unlink),
    ]),
  ]
}
"

fn auth_connector_files() -> List(#(String, String)) {
  let assert Ok(units) = source.load("gen/fixtures/article")
  let units =
    list.append(list.filter(units, fn(item) { item.path != "server" }), [
      unit("server", auth_connectors_server),
    ])
  let assert Ok(app) = reader.read(units)
  back.emit(app, units, hash.of(units), [], []).files
  |> list.map(fn(file) { #(file.path, file.text) })
}

fn text_of(files: List(#(String, String)), path: String) -> String {
  let assert Ok(#(_, text)) = list.find(files, fn(item) { item.0 == path })
  text
}

pub fn auth_connectors_reach_the_runtime_test() {
  let runtime = text_of(auth_connector_files(), "src/gen/runtime.mjs")
  string.contains(runtime, "authCall") |> should.be_true
  string.contains(runtime, "auth:party_info") |> should.be_true
}

pub fn auth_connectors_unlink_names_auth_provider_test() {
  let idp = text_of(auth_connector_files(), "src/gen/connector/idp.gleam")
  string.contains(idp, "auth:party_info") |> should.be_true
  string.contains(idp, "auth_task:unlink") |> should.be_true
  string.contains(idp, "provider: auth.Provider,") |> should.be_true
  string.contains(idp, "UpstreamProvider") |> should.be_false
}

pub fn same_named_connectors_in_both_lists_become_one_file_test() {
  let same =
    "import yumemi/server
import yumemi_auth as auth

pub fn connectors() {
  [server.connector(\"idp\", [server.Send(name: \"notify\", op: \"notify\")])]
}

pub fn auth_connectors() {
  [auth.connector(\"idp\", [auth.call_port(\"party_info\", auth.PartyInfo)])]
}
"
  let assert Ok(units) = source.load("gen/fixtures/article")
  let units =
    list.append(list.filter(units, fn(item) { item.path != "server" }), [
      unit("server", same),
    ])
  let assert Ok(app) = reader.read(units)
  let merged =
    back.emit(app, units, hash.of(units), [], []).files
    |> list.filter(fn(file) { file.path == "src/gen/connector/idp.gleam" })
  let assert [file] = merged
  string.contains(file.text, "auth:party_info") |> should.be_true
  string.contains(file.text, "\"notify\"") |> should.be_true
}
