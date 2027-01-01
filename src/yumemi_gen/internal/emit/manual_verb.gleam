//// Handwritten SQL verb bindings (`server.verbs`) — emits `src/gen/verbs/<service>.gleam`.
//// Generates one typed function `<name>` per `ManualVerb` and registers `'<service>/<name>'` in
//// `gen/runtime.mjs`'s `verbs` table. The SQL comes from `db/queries/<service>/<query>.sql`
//// (`$n` binds in `args` declaration order) and is staged through the same `stageVerb` path so it
//// executes in the same transaction in Logic call order.
////
//// Type strings are resolved via `slot_of` to Gleam types and DB value types. `yumemi.At` uses the
//// request's `at` timestamp and `yumemi.NewKey` allocates a fresh ID from `x.nextId` (same sequence
//// as `new_<entity>()`); neither appears as a function parameter.
////
//// `Key(<Entity>)` maps to `er.Key` for keyed Entities (passed as its key string).
//// `List(<type>)` binds as a jsonb slot (`['ja']`), applying `encode_<name>` per element for value
//// types. `lock: True` places the statement at the start of the transaction (after earlier locks,
//// before other statements). `checks` lists app queries `db/queries/<service>/<name>.sql` staged
//// immediately after the verb; if a check returns 0 rows or any row's first column is false/NULL,
//// `framework.require_rows` raises P0001 with `<name>` to roll back the transaction and surface
//// business failure `<name>` (status: `failures` table -> `failure_status` hook -> 422). Checks
//// bind the leading `$n` parameters of the verb's own values.
////
//// Article 63 — Manual verb bindings (exit 4; exit 3 for missing SQL files): unknown `service`,
//// duplicate `name` within a Service, unknown type string, invalid or colliding Gleam identifier,
//// more than one `lock: True` per Service, invalid/missing/`conflict`/over-parameterized `checks`
//// (`conflict` collides with verb CAS failure and would trigger infinite consumer retries),
//// `query`/`checks` pointing at generated SQL (`-- GENERATED`) or `root.sql`, or unqualified type/
//// module name collisions in the generated module. Apps without `server.verbs` are unchanged.

import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import yumemi_gen/internal/digest
import yumemi_gen/internal/emit/hash
import yumemi_gen/internal/emit/types.{type File, File}
import yumemi_gen/internal/model.{type App}
import yumemi_gen/internal/stop.{type Note, Note}

/// Mapping of one argument. `Arg` is a function parameter (Gleam type, import, optional value-type
/// encoder name, jsonb flag); `At` and `NewKey` are supplied by the runtime.
pub type Slot {
  Arg(
    name: String,
    gleam: String,
    imports: List(#(String, String)),
    scalar: Option(String),
    json: Bool,
  )
  At
  NewKey
}

/// Failure code reserved for verb CAS conflicts (`framework.require_rows(…,'conflict')`, P0001); disallowed as a `checks` name.
const conflict_code = "conflict"

/// Built-in yumemi types in the mapping table as `(type_string, gleam_type, module)`.
const framework_types = [
  #("yumemi.Datetime", "Datetime", "yumemi/time"),
  #("yumemi.Date", "Date", "yumemi/time"),
  #("yumemi.PartyId", "PartyId", "yumemi/party"),
]

/// Identifiers used inside generated wrappers and Gleam reserved keywords (disallowed for verb and argument names).
const reserved = [
  "ctx", "stage", "verb", "as", "assert", "auto", "case", "const", "delegate",
  "derive", "echo", "else", "fn", "if", "implement", "import", "let", "macro",
  "opaque", "panic", "pub", "test", "todo", "type", "use",
]

/// Maps a type string to its `Slot`, or `Error` if unknown. Any Entity type name is accepted for
/// `Key(<Entity>)` here; Article 63 verifies via `keyed` that it has a generated key.
pub fn slot_of(app: App, name: String, type_: String) -> Result(Slot, Nil) {
  case type_ {
    "yumemi.At" -> Ok(At)
    "yumemi.NewKey" -> Ok(NewKey)
    _ ->
      case wrapped(type_, "Option(") {
        Ok(inner) ->
          case plain(app, inner) {
            Ok(#(gleam, imports, scalar, json)) ->
              Ok(Arg(
                name: name,
                gleam: "Option(" <> gleam <> ")",
                imports: [#("gleam/option", "Option"), ..imports],
                scalar: scalar,
                json: json,
              ))
            Error(_) -> Error(Nil)
          }
        Error(_) ->
          case plain(app, type_) {
            Ok(#(gleam, imports, scalar, json)) ->
              Ok(Arg(
                name: name,
                gleam: gleam,
                imports: imports,
                scalar: scalar,
                json: json,
              ))
            Error(_) -> Error(Nil)
          }
      }
  }
}

/// Extracts the interior of `<head>...)`.
fn wrapped(type_: String, head: String) -> Result(String, Nil) {
  case string.starts_with(type_, head) && string.ends_with(type_, ")") {
    True ->
      Ok(string.drop_end(string.drop_start(type_, string.length(head)), 1))
    False -> Error(Nil)
  }
}

/// `List(...)` binds as a jsonb slot (single inner type; no nested `Option`/`List`). Retains the
/// inner value type name so the runtime applies `encode_<name>` to each element.
fn plain(
  app: App,
  type_: String,
) -> Result(#(String, List(#(String, String)), Option(String), Bool), Nil) {
  case wrapped(type_, "List(") {
    Ok(inner) ->
      case one_type(app, inner) {
        Ok(#(gleam, imports, scalar)) ->
          Ok(#("List(" <> gleam <> ")", imports, scalar, True))
        Error(_) -> Error(Nil)
      }
    Error(_) ->
      case one_type(app, type_) {
        Ok(#(gleam, imports, scalar)) -> Ok(#(gleam, imports, scalar, False))
        Error(_) -> Error(Nil)
      }
  }
}

/// `Key(<Entity>)` maps to `yumemi/er.Key` with the `entity/<module>` type and passes the raw key string to SQL.
fn one_type(
  app: App,
  type_: String,
) -> Result(#(String, List(#(String, String)), Option(String)), Nil) {
  case wrapped(type_, "Key(") {
    Ok(inner) ->
      case list.find(app.entities, fn(entity) { entity.type_name == inner }) {
        Ok(entity) ->
          Ok(#(
            type_,
            [#("yumemi/er", "Key"), #("entity/" <> entity.module, inner)],
            None,
          ))
        Error(_) -> Error(Nil)
      }
    Error(_) -> base(app, type_)
  }
}

fn base(
  app: App,
  type_: String,
) -> Result(#(String, List(#(String, String)), Option(String)), Nil) {
  case type_ {
    "String" | "Int" | "Float" | "Bool" -> Ok(#(type_, [], None))
    _ ->
      case list.find(framework_types, fn(row) { row.0 == type_ }) {
        Ok(#(_, gleam, module)) -> Ok(#(gleam, [#(module, gleam)], None))
        Error(_) ->
          case model.value_type_by_name(app.value_types, type_) {
            Some(value) ->
              Ok(#(
                value.type_name,
                [#("gen/types/" <> value.name, value.type_name)],
                Some(value.name),
              ))
            None -> Error(Nil)
          }
      }
  }
}

/// Supported type names formatted for Article 63 error messages (`keyed`: Entities with generated keys).
fn table_text(app: App, keyed: List(String)) -> String {
  type_names(app, keyed) <> "; also yumemi.At and yumemi.NewKey"
}

/// Supported type names including wrappers (shared with manual `Read` arg validation).
pub fn type_names(app: App, keyed: List(String)) -> String {
  list.flatten([
    ["String", "Int", "Float", "Bool"],
    list.map(framework_types, fn(row) { row.0 }),
    list.map(app.value_types, fn(value) { value.type_name }),
    list.map(keyed, fn(name) { "Key(" <> name <> ")" }),
  ])
  |> string.join(", ")
  <> "; each may be wrapped in Option(…), List(…) or Option(List(…))"
}

/// Checks whether every `Key(<Entity>)` appearing in `type_` names an Entity in `keyed` (shared with manual `Read` args).
pub fn keys_declared(type_: String, keyed: List(String)) -> Bool {
  keys_known(type_, keyed)
}

/// Checks whether every `Key(<Entity>)` appearing in `type_` names an Entity in `keyed`.
fn keys_known(type_: String, keyed: List(String)) -> Bool {
  case string.split(type_, "Key(") {
    [_, ..rest] ->
      list.all(rest, fn(part) {
        case string.split_once(part, ")") {
          Ok(#(name, _)) -> list.contains(keyed, name)
          Error(_) -> False
        }
      })
    [] -> True
  }
}

fn slots(app: App, verb: model.ManualVerb) -> List(Slot) {
  list.filter_map(verb.args, fn(arg) { slot_of(app, arg.0, arg.1) })
}

fn visible(slots: List(Slot)) -> List(Slot) {
  list.filter(slots, fn(slot) {
    case slot {
      Arg(..) -> True
      _ -> False
    }
  })
}

// ── Generated output ─────────────────────────────────────────────────────────

pub fn emit(app: App, hashes: hash.Hashes) -> List(File) {
  app.server.verbs
  |> list.map(fn(verb) { verb.service })
  |> list.unique
  |> list.sort(string.compare)
  |> list.map(fn(service) {
    let verbs =
      list.filter(app.server.verbs, fn(verb) { verb.service == service })
    one(app, service, verbs, hash.service(hashes, service))
  })
}

/// Imports needed by a generated verb module as `(module, unqualified_type_name)`.
fn service_imports(
  app: App,
  verbs: List(model.ManualVerb),
) -> List(#(String, String)) {
  verbs
  |> list.flat_map(fn(verb) {
    list.flat_map(visible(slots(app, verb)), fn(slot) {
      case slot {
        Arg(imports: imports, ..) -> imports
        _ -> []
      }
    })
  })
  |> list.append([
    #("yumemi/io", "Context"),
    #("yumemi/io", "Promise"),
    #("yumemi/verb", "Verb"),
  ])
  |> list.unique
}

/// Input hash for a verb module: combines the Service hash (plus types/entities) with its `server.verbs` declarations.
fn verbs_hash(service_hash: String, verbs: List(model.ManualVerb)) -> String {
  digest.short(
    service_hash
    <> "\n"
    <> string.join(
      list.map(verbs, fn(verb) {
        string.join(
          [
            verb.service,
            verb.name,
            verb.query,
            string.join(
              list.map(verb.args, fn(arg) { arg.0 <> ":" <> arg.1 }),
              ",",
            ),
            case verb.lock {
              True -> "lock"
              False -> ""
            },
            string.join(verb.checks, ","),
          ],
          "|",
        )
      }),
      "\n",
    ),
  )
}

fn one(
  app: App,
  service: String,
  verbs: List(model.ManualVerb),
  input_hash: String,
) -> File {
  let imports = service_imports(app, verbs)
  let modules =
    imports
    |> list.map(fn(pair) { pair.0 })
    |> list.unique
    |> list.sort(string.compare)
  let import_lines =
    list.map(modules, fn(module) {
      let names =
        imports
        |> list.filter(fn(pair) { pair.0 == module })
        |> list.map(fn(pair) { "type " <> pair.1 })
        |> list.sort(string.compare)
      "import " <> module <> ".{" <> string.join(names, ", ") <> "}\n"
    })
  let functions =
    list.map(verbs, fn(verb) {
      let args = visible(slots(app, verb))
      let names =
        list.filter_map(args, fn(slot) {
          case slot {
            Arg(name: name, ..) -> Ok(name)
            _ -> Error(Nil)
          }
        })
      let input = case names {
        [] -> "Nil"
        [single] -> single
        many -> "#(" <> string.join(many, ", ") <> ")"
      }
      "\n/// db/queries/"
      <> service
      <> "/"
      <> verb.query
      <> ".sql\npub fn "
      <> verb.name
      <> "("
      <> string.join(
        list.filter_map(args, fn(slot) {
          case slot {
            Arg(name: name, gleam: gleam, ..) -> Ok(name <> ": " <> gleam)
            _ -> Error(Nil)
          }
        }),
        ", ",
      )
      <> ") -> Verb(Nil) {\n  verb.staged(fn(ctx) { stage(ctx, \""
      <> key(verb)
      <> "\", "
      <> input
      <> ") })\n}\n"
    })
  File(
    path: "src/gen/verbs/" <> service <> ".gleam",
    text: "//// GENERATED from service."
      <> service
      <> " + server.verbs("
      <> service
      <> ") [sha256:"
      <> verbs_hash(input_hash, verbs)
      <> "] — do not edit\n\n"
      <> string.concat(import_lines)
      <> "\n@external(javascript, \"../operations_ffi.mjs\", \"stage\")\n"
      <> "fn stage(ctx: Context, name: String, input: a) -> Promise(b)\n"
      <> string.concat(functions),
  )
}

/// Runtime table key namespaced by Service so it cannot collide with generated verbs.
fn key(verb: model.ManualVerb) -> String {
  verb.service <> "/" <> verb.name
}

/// Emits runtime `verbs` table entries appended in `emit/runtime`. Slots follow `args` order:
/// `['a', idx, value_type]` (or `['ja', idx]` / `['ja', idx, value_type]` for `List(...)`), `['at']`
/// for `At`, `['id']` for `NewKey` (`x.nextId`). `lock: True` emits `lock:true`, and `checks` emits
/// `checks:[['<service>/<name>','<name>',arity]]`. `queries` supplies `db/queries/**` to count `$n`.
pub fn runtime_table(
  app: App,
  queries: List(#(String, String)),
) -> List(#(String, String)) {
  list.map(app.server.verbs, fn(verb) {
    let slots = slots(app, verb)
    let #(params, _) =
      list.fold(slots, #([], 0), fn(carry, slot) {
        let #(params, index) = carry
        case slot {
          Arg(json: True, scalar: scalar, ..) -> #(
            [
              "['ja',"
                <> int.to_string(index)
                <> case scalar {
                Some(name) -> ",'" <> name <> "'"
                None -> ""
              }
                <> "]",
              ..params
            ],
            index + 1,
          )
          Arg(scalar: scalar, ..) -> #(
            [
              "['a',"
                <> int.to_string(index)
                <> ","
                <> case scalar {
                Some(name) -> "'" <> name <> "'"
                None -> "null"
              }
                <> "]",
              ..params
            ],
            index + 1,
          )
          At -> #(["['at']", ..params], index)
          NewKey -> #(["['id']", ..params], index)
        }
      })
    let tuple = list.length(visible(slots)) > 1
    let lock = case verb.lock {
      True -> ",lock:true"
      False -> ""
    }
    let checks = case verb.checks {
      [] -> ""
      names ->
        ",checks:["
        <> string.join(
          list.map(names, fn(name) {
            let holes = case
              list.key_find(queries, verb.service <> "/" <> name)
            {
              Ok(text) -> int.min(placeholders(text), list.length(slots))
              Error(_) -> 0
            }
            "['"
            <> verb.service
            <> "/"
            <> name
            <> "','"
            <> name
            <> "',"
            <> int.to_string(holes)
            <> "]"
          }),
          ",",
        )
        <> "]"
    }
    #(
      "'" <> key(verb) <> "'",
      "{key:'"
        <> verb.service
        <> "/"
        <> verb.query
        <> "',tuple:"
        <> case tuple {
        True -> "true"
        False -> "false"
      }
        <> ",params:["
        <> string.join(list.reverse(params), ",")
        <> "]"
        <> lock
        <> checks
        <> "}",
    )
  })
}

/// Returns SQL with comments and string literals collapsed to single spaces (shared with manual `Read` SELECT column parsing).
pub fn code(sql: String) -> String {
  code_only(string.to_graphemes(sql), []) |> string.concat
}

/// Returns the highest `$n` placeholder index in `sql` (0 if none), ignoring comments (`--`, `/* */`)
/// and literals (`'...'`, `$tag$...$tag$`) so header comments documenting `$n` are not miscounted.
pub fn placeholders(sql: String) -> Int {
  code_only(string.to_graphemes(sql), [])
  |> string.concat
  |> string.split("$")
  |> list.drop(1)
  |> list.fold(0, fn(top, part) {
    let digits =
      part
      |> string.to_graphemes
      |> list.take_while(fn(char) { string.contains("0123456789", char) })
      |> string.concat
    case int.parse(digits) {
      Ok(n) -> int.max(top, n)
      Error(_) -> top
    }
  })
}

/// Collapses comments and literals to single spaces (unterminated comments/literals run to EOF).
fn code_only(chars: List(String), kept: List(String)) -> List(String) {
  case chars {
    [] -> list.reverse(kept)
    ["-", "-", ..rest] ->
      code_only(
        list.drop_while(rest, fn(char) { char != "\n" && char != "\r\n" }),
        [" ", ..kept],
      )
    ["/", "*", ..rest] -> code_only(block_comment(rest, 1), [" ", ..kept])
    ["'", ..rest] -> code_only(quoted(rest), [" ", ..kept])
    ["$", ..rest] ->
      case dollar_tag(rest, []) {
        Ok(#(tag, after)) ->
          case string.split_once(string.concat(after), "$" <> tag <> "$") {
            Ok(#(_, tail)) ->
              code_only(string.to_graphemes(tail), [" ", ..kept])
            Error(_) -> list.reverse([" ", ..kept])
          }
        Error(_) -> code_only(rest, ["$", ..kept])
      }
    [char, ..rest] -> code_only(rest, [char, ..kept])
  }
}

/// Scans past `/* ... */` (supports PostgreSQL nested block comments).
fn block_comment(chars: List(String), depth: Int) -> List(String) {
  case chars {
    [] -> []
    ["*", "/", ..rest] if depth == 1 -> rest
    ["*", "/", ..rest] -> block_comment(rest, depth - 1)
    ["/", "*", ..rest] -> block_comment(rest, depth + 1)
    [_, ..rest] -> block_comment(rest, depth)
  }
}

/// Scans past `'...'` (`''` escapes a single quote).
fn quoted(chars: List(String)) -> List(String) {
  case chars {
    [] -> []
    ["'", "'", ..rest] -> quoted(rest)
    ["'", ..rest] -> rest
    [_, ..rest] -> quoted(rest)
  }
}

/// If `$` begins a dollar-quote delimiter `$tag$`, returns `(tag, rest)`; rejects positional `$1`.
fn dollar_tag(
  chars: List(String),
  tag: List(String),
) -> Result(#(String, List(String)), Nil) {
  case chars {
    ["$", ..rest] -> Ok(#(string.concat(list.reverse(tag)), rest))
    [char, ..rest] ->
      case
        string.contains(
          "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_",
          char,
        )
        || { tag != [] && string.contains("0123456789", char) }
      {
        True -> dollar_tag(rest, [char, ..tag])
        False -> Error(Nil)
      }
    [] -> Error(Nil)
  }
}

// ── Article 63 ───────────────────────────────────────────────────────────────

/// Article 63 checks. `app_queries` lists `db/queries/**` paths without `.sql`; `keyed` lists
/// Entity type names with generated keys (matches `emit/back.keyed_entities`).
pub fn notes(
  app: App,
  app_queries: List(#(String, String)),
  keyed: List(String),
) -> List(Note) {
  let services = list.map(app.services, fn(service) { service.module })
  let per_verb =
    list.flat_map(app.server.verbs, fn(verb) {
      let label =
        "verbs ManualVerb(service: \""
        <> verb.service
        <> "\", name: \""
        <> verb.name
        <> "\")"
      let known = list.contains(services, verb.service)
      let twice =
        list.count(app.server.verbs, fn(other) {
          other.service == verb.service && other.name == verb.name
        })
        > 1
      let names = list.map(verb.args, fn(arg) { arg.0 })
      list.flatten([
        case known {
          True -> []
          False -> [
            conflict(
              label
              <> " names a Service that is not declared — write service as the name of a module in src/service/",
            ),
          ]
        },
        case twice {
          True -> [
            conflict(
              label
              <> " appears twice in the same Service — a verb name is unique within its Service",
            ),
          ]
          False -> []
        },
        case usable(verb.name) {
          True -> []
          False -> [
            conflict(
              label
              <> ": the name cannot be a verb name — use a Gleam name of lower-case letters, digits and _ that is not a Gleam keyword, ctx, stage or verb",
            ),
          ]
        },
        case
          known
          && !list.any(app_queries, fn(pair) {
            pair.0 == verb.service <> "/" <> verb.query
          })
        {
          True -> [
            Note(
              class: stop.Missing,
              text: located(
                label
                <> " has no SQL: db/queries/"
                <> verb.service
                <> "/"
                <> verb.query
                <> ".sql — write it with holes from $1 in the order of args",
              ),
            ),
          ]
          False -> []
        },
        list.filter_map(verb.args, fn(arg) {
          case slot_of(app, arg.0, arg.1), keys_known(arg.1, keyed) {
            Ok(_), True -> Error(Nil)
            _, _ ->
              Ok(conflict(
                label
                <> ": the type \""
                <> arg.1
                <> "\" of args "
                <> arg.0
                <> " is not in the type table — types you can write: "
                <> table_text(app, keyed),
              ))
          }
        }),
        list.filter_map(verb.args, fn(arg) {
          case
            usable(arg.0) && list.count(names, fn(name) { name == arg.0 }) == 1
          {
            True -> Error(Nil)
            False ->
              Ok(conflict(
                label
                <> ": the args name "
                <> arg.0
                <> " cannot be used — use a Gleam name of lower-case letters, digits and _, once per verb, that is not a Gleam keyword, ctx, stage or verb",
              ))
          }
        })
          |> list.unique,
        // At most one `lock: True` verb per Service
        case
          verb.lock
          && list.count(app.server.verbs, fn(other) {
            other.service == verb.service && other.lock
          })
          > 1
        {
          True -> [
            conflict(
              label
              <> " has lock: True twice in the same Service — a Service has one statement at the head of its transaction",
            ),
          ]
          False -> []
        },
        case known {
          True ->
            foreign(label <> " query", verb.service, verb.query, app_queries)
          False -> []
        },
        list.flat_map(verb.checks, fn(name) {
          let place = "db/queries/" <> verb.service <> "/" <> name <> ".sql"
          case gleam_name(name) && name != conflict_code, known {
            False, _ if name == conflict_code -> [
              conflict(
                label
                <> ": the checks name \"conflict\" cannot be used (it is the code of a lost CAS of the verb, so a failed check is not counted as a business failure and is retried forever) — use another name",
              ),
            ]
            False, _ -> [
              conflict(
                label
                <> ": the checks name \""
                <> name
                <> "\" cannot be a failure code — use a name of lower-case letters, digits and _ (it becomes the business failure code when the check fails)",
              ),
            ]
            True, False -> []
            True, True ->
              case list.key_find(app_queries, verb.service <> "/" <> name) {
                Error(_) -> [
                  Note(
                    class: stop.Missing,
                    text: located(
                      label
                      <> " checks has no SQL: "
                      <> place
                      <> " — write a statement that uses the verb's $1… from the start and returns the rows to check",
                    ),
                  ),
                ]
                Ok(text) ->
                  list.append(
                    foreign(label <> " checks", verb.service, name, app_queries),
                    case placeholders(text) > list.length(verb.args) {
                      True -> [
                        conflict(
                          label
                          <> ": checks "
                          <> place
                          <> " uses $"
                          <> int.to_string(placeholders(text))
                          <> " — the holes of a check start from the head of the verb's args ("
                          <> int.to_string(list.length(verb.args))
                          <> " of them)",
                        ),
                      ]
                      False -> []
                    },
                  )
              }
          }
        }),
      ])
    })
  list.append(per_verb, clashes(app, services))
}

/// Returns whether `query` or `checks` points to generated SQL (`-- GENERATED`) or `root.sql` instead of user SQL.
fn foreign(
  what: String,
  service: String,
  query: String,
  app_queries: List(#(String, String)),
) -> List(Note) {
  let generated = case list.key_find(app_queries, service <> "/" <> query) {
    Ok(text) -> string.starts_with(string.trim_start(text), "-- GENERATED")
    Error(_) -> False
  }
  case query == "root", generated {
    True, _ -> [
      conflict(
        what
        <> " \""
        <> query
        <> "\" points at the root statement (db/queries/"
        <> service
        <> "/root.sql) — write the hand-written verb's statement in another file",
      ),
    ]
    False, True -> [
      conflict(
        what
        <> " \""
        <> query
        <> "\" points at generated SQL (the first line of db/queries/"
        <> service
        <> "/"
        <> query
        <> ".sql is -- GENERATED) — the generator rewrites generated SQL; write it in a ★ file",
      ),
    ]
    False, False -> []
  }
}

/// Detects unqualified type or module name collisions inside `src/gen/verbs/<service>.gleam`.
fn clashes(app: App, services: List(String)) -> List(Note) {
  app.server.verbs
  |> list.map(fn(verb) { verb.service })
  |> list.unique
  |> list.filter(fn(service) { list.contains(services, service) })
  |> list.sort(string.compare)
  |> list.flat_map(fn(service) {
    let imports =
      service_imports(
        app,
        list.filter(app.server.verbs, fn(verb) { verb.service == service }),
      )
    let modules =
      imports
      |> list.map(fn(pair) { pair.0 })
      |> list.unique
    let overlap = fn(pairs: List(#(String, String)), word: String) {
      pairs
      |> list.map(fn(pair) { pair.0 })
      |> list.unique
      |> list.sort(string.compare)
      |> list.filter_map(fn(name) {
        let owners =
          pairs
          |> list.filter(fn(pair) { pair.0 == name })
          |> list.map(fn(pair) { pair.1 })
          |> list.unique
          |> list.sort(string.compare)
        case owners {
          [_, _, ..] ->
            Ok(conflict(
              "verbs Service \""
              <> service
              <> "\": the generated module src/gen/verbs/"
              <> service
              <> ".gleam has overlapping "
              <> word
              <> " "
              <> name
              <> " ("
              <> string.join(owners, ", ")
              <> ") — rename the value type or Entity, or move the overlapping types to another Service's verbs",
            ))
          _ -> Error(Nil)
        }
      })
    }
    list.append(
      overlap(list.map(imports, fn(pair) { #(pair.1, pair.0) }), "type name"),
      overlap(
        list.map(modules, fn(module) { #(last(module), module) }),
        "module name",
      ),
    )
  })
}

fn last(path: String) -> String {
  case list.last(string.split(path, "/")) {
    Ok(name) -> name
    Error(_) -> path
  }
}

fn usable(text: String) -> Bool {
  gleam_name(text) && !list.contains(reserved, text)
}

fn gleam_name(text: String) -> Bool {
  case string.to_graphemes(text) {
    [first, ..rest] ->
      string.contains("abcdefghijklmnopqrstuvwxyz", first)
      && list.all(rest, fn(char) {
        string.contains("abcdefghijklmnopqrstuvwxyz0123456789_", char)
      })
    [] -> False
  }
}

fn conflict(text: String) -> Note {
  Note(class: stop.Conflict, text: located(text))
}

/// Formats diagnostic text by inserting the article label before the fix hint (` — ...`).
fn located(text: String) -> String {
  "server.gleam: "
  <> case string.split_once(text, " — ") {
    Ok(#(why, fix)) -> why <> " (article 63) — " <> fix
    Error(_) -> text <> " (article 63)"
  }
}
