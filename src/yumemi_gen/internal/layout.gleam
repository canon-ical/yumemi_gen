//// Module placement resolver for Services and Entities placed outside `src/service/**` and `src/entity/**`
//// (e.g. domain directories like `article.gleam` + `article/publish.gleam`).
//// Immediately after loading, detected modules are remapped to internal canonical keys
//// (`service/<name>`, `entity/<name>`). The rest of the generator works with those keys, and
//// `relocate` restores real paths only in emitted references. Apps using only the conventional
//// layout have an empty mapping.
////
//// | Location | Service | Entity |
//// |---|---|---|
//// | `service/**` | all (conventional) | -- |
//// | `entity/**` | -- | all (conventional) |
//// | other (non-reserved) | `pub const service` annotated as `Service(...)` | first arg of `pub fn key` / `path_key` is a type in the same module |
////
//// Naming: conventional paths use the last path segment; relocated Services join path segments with `_`;
//// relocated Entities must sit directly under `src/` and use their filename as the name.
////
//// | Article | Condition | exit |
//// |---|---|---|
//// | 87 | Module carries both Service and Entity marks, or a reserved path carries either mark | 4 |
//// | 88 | Module outside `entity/` containing `/` carries an Entity mark | 4 |
//// | 89 | Two paths produce the same Service or Entity name (at least one relocated) | 4 |
//// | 90 | Non-Entity, non-Service module containing `/` exports `collection`, `manual_verbs`, or `handwritten_verbs` | 4 |

import glance
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import yumemi_gen/internal/emit/types
import yumemi_gen/internal/glance_util as g
import yumemi_gen/internal/model
import yumemi_gen/internal/source.{type Unit, Unit}
import yumemi_gen/internal/stop.{type Note, Note}

pub type Kind {
  ServiceUnit(name: String)
  EntityUnit(name: String)
  Other
}

/// Maps internal canonical key -> real module path (unmoved modules are omitted).
pub type Layout {
  Layout(moved: List(#(String, String)))
}

/// Classification record for one unit (`key` equals `path` when not relocated).
type Seen {
  Seen(path: String, kind: Kind, key: String)
}

/// Runs `source.load` followed by `classify` (convenience wrapper).
pub fn load(app_dir: String) -> Result(#(List(Unit), Layout), LoadError) {
  use units <- result.try(
    source.load(app_dir) |> result.map_error(SourceFailed),
  )
  classify(units) |> result.map_error(Classified)
}

pub type LoadError {
  SourceFailed(source.Error)
  Classified(Note)
}

/// Classifies all units and remaps Services/Entities to internal keys.
/// Any violations of articles 87-90 are combined into a single `Note`.
pub fn classify(units: List(Unit)) -> Result(#(List(Unit), Layout), Note) {
  let seen = list.map(units, see)
  let problems =
    list.flatten([
      list.flat_map(units, mark_problems),
      name_problems(seen),
      list.flat_map(units, outer_problems(_, seen)),
    ])
  case problems {
    [_, ..] ->
      Error(Note(class: stop.Conflict, text: string.join(problems, "\n")))
    [] -> {
      let moved =
        list.filter_map(seen, fn(item) {
          case item.key == item.path {
            True -> Error(Nil)
            False -> Ok(#(item.key, item.path))
          }
        })
      let layout = Layout(moved: moved)
      let units =
        list.map(units, fn(unit) {
          let unit = Unit(..unit, module: key_imports(unit.module, moved))
          case list.find(moved, fn(pair) { pair.1 == unit.path }) {
            Ok(#(key, _)) -> Unit(..unit, path: key)
            Error(_) -> unit
          }
        })
      Ok(#(units, layout))
    }
  }
}

/// Returns the real path for a canonical key (or `key` itself if unmoved).
pub fn real(layout: Layout, key: String) -> String {
  real_of(layout.moved, key)
}

pub fn real_of(moved: List(#(String, String)), key: String) -> String {
  list.key_find(moved, key) |> result.unwrap(key)
}

/// Rewrites imports pointing at relocated modules to their internal keys.
/// If the key's last segment differs from the real path's and there is no alias,
/// adds the real last segment as an alias to preserve qualifiers. Preserves Glance ordering.
pub fn key_imports(
  module: glance.Module,
  moved: List(#(String, String)),
) -> glance.Module {
  case moved {
    [] -> module
    _ ->
      glance.Module(
        ..module,
        imports: list.map(module.imports, fn(definition) {
          glance.Definition(
            ..definition,
            definition: key_import(definition.definition, moved),
          )
        }),
      )
  }
}

pub fn key_import(
  item: glance.Import,
  moved: List(#(String, String)),
) -> glance.Import {
  case list.find(moved, fn(pair) { pair.1 == item.module }) {
    Error(_) -> item
    Ok(#(key, path)) -> {
      let alias = case item.alias, last(key) == last(path) {
        None, False -> Some(glance.Named(last(path)))
        alias, _ -> alias
      }
      glance.Import(..item, module: key, alias: alias)
    }
  }
}

/// Also remaps handwritten `imports` strings on `Read` / `ManualRead` in `server.gleam` so
/// `emit/reads` import merging matches them against generated imports by canonical module key.
pub fn key_reads(app: model.App) -> model.App {
  case app.moved {
    [] -> app
    moved ->
      model.App(
        ..app,
        server: model.Server(
          ..app.server,
          reads: list.map(app.server.reads, fn(read) {
            model.ManualRead(
              ..read,
              imports: list.map(read.imports, key_import_text(_, moved)),
            )
          }),
          generated_reads: list.map(app.server.generated_reads, fn(read) {
            model.Read(
              ..read,
              imports: list.map(read.imports, key_import_text(_, moved)),
            )
          }),
        ),
      )
  }
}

/// Remaps the module path in an import string (e.g. `note.{type Note}` or `article/read as r`) using the same rules as `key_import`.
pub fn key_import_text(line: String, moved: List(#(String, String))) -> String {
  let #(module, rest) = split_module(string.to_graphemes(line), "")
  case list.find(moved, fn(pair) { pair.1 == module }) {
    Error(_) -> line
    Ok(#(key, path)) ->
      case last(key) == last(path) || string.contains(rest, " as ") {
        True -> key <> rest
        False -> key <> rest <> " as " <> last(path)
      }
  }
}

fn split_module(chars: List(String), acc: String) -> #(String, String) {
  case chars {
    [] -> #(acc, "")
    [char, ..rest] ->
      case char == "." || char == " " || char == "\t" {
        True -> #(acc, string.concat(chars))
        False -> split_module(rest, acc <> char)
      }
  }
}

/// Classification kind of a unit (reserved paths and ambiguous marks classify as `Other` and are rejected by `mark_problems`).
pub fn kind(unit: Unit) -> Kind {
  see(unit).kind
}

fn see(unit: Unit) -> Seen {
  let path = unit.path
  case
    string.starts_with(path, "service/"),
    string.starts_with(path, "entity/")
  {
    True, _ -> Seen(path, ServiceUnit(last(path)), path)
    _, True -> Seen(path, EntityUnit(last(path)), path)
    False, False ->
      case reserved(path) {
        True -> Seen(path, Other, path)
        False -> {
          let module = g.in_order(unit.module)
          case service_mark(module), entity_mark(module) {
            True, False -> {
              let name = string.replace(path, "/", "_")
              Seen(path, ServiceUnit(name), "service/" <> name)
            }
            False, True ->
              case string.contains(path, "/") {
                True -> Seen(path, Other, path)
                False -> Seen(path, EntityUnit(path), "entity/" <> path)
              }
            _, _ -> Seen(path, Other, path)
          }
        }
      }
  }
}

const reserved_paths = [
  "types", "server", "entry", "layout", "style", "failure", "shell", "gate",
]

const reserved_heads = ["gen/", "pages/", "blocks/", "components/"]

fn reserved(path: String) -> Bool {
  list.contains(reserved_paths, path)
  || list.any(reserved_heads, string.starts_with(path, _))
}

/// True when `pub const service` has a `Service(...)` type annotation (qualified or unqualified).
fn service_mark(module: glance.Module) -> Bool {
  case g.find_constant(module, "service") {
    Some(glance.Constant(
      publicity: glance.Public,
      annotation: Some(glance.NamedType(name: "Service", ..)),
      ..,
    )) -> True
    _ -> False
  }
}

/// True when the first parameter of `pub fn key` or `pub fn path_key` is an unqualified type defined in the same module.
fn entity_mark(module: glance.Module) -> Bool {
  list.any(["key", "path_key"], fn(name) {
    case g.find_function(module, name) {
      Some(glance.Function(
        publicity: glance.Public,
        parameters: [
          glance.FunctionParameter(
            type_: Some(glance.NamedType(name: type_name, module: None, ..)),
            ..,
          ),
          ..
        ],
        ..,
      )) -> g.find_custom_type(module, type_name) != None
      _ -> False
    }
  })
}

/// Validates articles 87 and 88.
fn mark_problems(unit: Unit) -> List(String) {
  let path = unit.path
  case
    string.starts_with(path, "service/") || string.starts_with(path, "entity/")
  {
    True -> []
    False -> {
      let module = g.in_order(unit.module)
      let marks =
        list.flatten([
          case service_mark(module) {
            True -> ["a Service mark (pub const service: Service(…))"]
            False -> []
          },
          case entity_mark(module) {
            True -> [
              "an Entity mark (the first argument of pub fn key / path_key is a type of this module)",
            ]
            False -> []
          },
        ])
      case reserved(path), marks {
        _, [] -> []
        True, _ -> [
          "src/"
          <> path
          <> ".gleam: a module on a reserved path has "
          <> string.join(marks, " and ")
          <> " (article 87) — put Services and Entities outside the reserved paths (types, server, entry, layout, style, failure, shell, gate, and under gen/, pages/, blocks/ and components/)",
        ]
        False, [_, _] -> [
          "src/"
          <> path
          <> ".gleam: one module has both "
          <> string.join(marks, " and ")
          <> " (article 87) — put the Service and the Entity in separate modules",
        ]
        False, [_] ->
          case entity_mark(module) && string.contains(path, "/") {
            True -> [
              "src/"
              <> path
              <> ".gleam: has "
              <> string.join(marks, "")
              <> " but is not directly under src (article 88) — put an Entity directly under src or in src/entity/",
            ]
            False -> []
          }
        False, _ -> []
      }
    }
  }
}

/// Validates article 89: name collisions where at least one path is relocated.
fn name_problems(seen: List(Seen)) -> List(String) {
  let services =
    list.filter_map(seen, fn(item) {
      case item.kind {
        ServiceUnit(name) -> Ok(#(name, item))
        _ -> Error(Nil)
      }
    })
  let entities =
    list.filter_map(seen, fn(item) {
      case item.kind {
        EntityUnit(name) -> Ok(#(name, item))
        _ -> Error(Nil)
      }
    })
  list.append(clashes(services, "Service"), clashes(entities, "Entity"))
}

fn clashes(named: List(#(String, Seen)), what: String) -> List(String) {
  named
  |> list.map(fn(pair) { pair.0 })
  |> list.unique
  |> list.filter_map(fn(name) {
    let same =
      list.filter_map(named, fn(pair) {
        case pair.0 == name {
          True -> Ok(pair.1)
          False -> Error(Nil)
        }
      })
    case same, list.any(same, fn(item) { item.key != item.path }) {
      [_, _, ..], True ->
        Ok(
          what
          <> " name "
          <> name
          <> " is given by two or more paths: "
          <> string.join(
            list.map(same, fn(item) { "src/" <> item.path <> ".gleam" }),
            ", ",
          )
          <> " (article 89) — move one of the modules",
        )
      _, _ -> Error(Nil)
    }
  })
}

/// Validates article 90.
fn outer_problems(unit: Unit, seen: List(Seen)) -> List(String) {
  let path = unit.path
  let other = case list.find(seen, fn(item) { item.path == path }) {
    Ok(Seen(kind: Other, ..)) -> True
    _ -> False
  }
  case
    other
    && string.contains(path, "/")
    && !reserved(path)
    && !string.starts_with(path, "service/")
    && !string.starts_with(path, "entity/")
  {
    False -> []
    True -> {
      let module = g.in_order(unit.module)
      let found =
        list.filter(
          ["collection", "manual_verbs", "handwritten_verbs"],
          fn(name) {
            case g.find_constant(module, name) {
              Some(glance.Constant(publicity: glance.Public, ..)) -> True
              _ -> False
            }
          },
        )
      case found {
        [] -> []
        _ -> [
          "src/"
          <> path
          <> ".gleam: a module that is neither an Entity nor a Service has pub const "
          <> string.join(found, ", ")
          <> " but is not directly under src (article 90) — put it directly under src",
        ]
      }
    }
  }
}

/// Warning (exit 0) for modules outside `service/`, `entity/`, and reserved paths that export
/// `pub const effect` without a `Service(...)` annotation on `pub const service`.
/// Run after `classify` so relocated modules are skipped.
pub fn unmarked_notes(units: List(Unit)) -> List(Note) {
  list.filter_map(units, fn(unit) {
    let path = unit.path
    let outside =
      !string.starts_with(path, "service/")
      && !string.starts_with(path, "entity/")
      && !reserved(path)
    let module = g.in_order(unit.module)
    let effect = case g.find_constant(module, "effect") {
      Some(glance.Constant(publicity: glance.Public, ..)) -> True
      _ -> False
    }
    case outside && effect && !service_mark(module) {
      False -> Error(Nil)
      True ->
        Ok(Note(
          class: stop.Warning,
          text: "src/"
            <> path
            <> ".gleam: has pub const effect but no Service mark, so it was read as a plain module, not a Service — to make it a Service, annotate pub const service: Service(…) (a type alias or a missing annotation is not a mark)",
        ))
    }
  })
}

/// Rewrites internal key paths back to real paths in diagnostic notes (e.g. `service/article_publish` -> `article/publish`).
/// Skips matches adjacent to path characters (`[a-z0-9_]`, or trailing `/`).
pub fn relocate_notes(notes: List(Note), layout: Layout) -> List(Note) {
  case layout.moved {
    [] -> notes
    moved -> list.map(notes, relocate_note(_, moved))
  }
}

pub fn relocate_note(note: Note, moved: List(#(String, String))) -> Note {
  case moved {
    [] -> note
    _ ->
      Note(
        ..note,
        text: list.fold(moved, note.text, fn(text, pair) {
          replace_bounded(text, pair.0, pair.1)
        }),
      )
  }
}

fn replace_bounded(text: String, key: String, real: String) -> String {
  case string.split(text, key) {
    [] | [_] -> text
    [first, ..pieces] ->
      list.fold(pieces, first, fn(acc, piece) {
        let before = case string.last(acc) {
          Ok(char) -> path_char(char)
          Error(_) -> False
        }
        let after = case string.first(piece) {
          Ok(char) -> path_char(char) || char == "/"
          Error(_) -> False
        }
        case before || after {
          True -> acc <> key <> piece
          False -> acc <> real <> piece
        }
      })
  }
}

fn path_char(char: String) -> Bool {
  string.contains("abcdefghijklmnopqrstuvwxyz0123456789_", char)
}

fn last(path: String) -> String {
  case list.last(string.split(path, "/")) {
    Ok(segment) -> segment
    Error(_) -> path
  }
}

// ── Output relocation ────────────────────────────────────────────────────────

/// Rewrites canonical key module references back to real paths before writing generated files.
pub fn relocate(files: List(types.File), layout: Layout) -> List(types.File) {
  case layout.moved {
    [] -> files
    moved ->
      list.map(files, fn(file) {
        types.File(..file, text: relocate_text(file.path, file.text, moved))
      })
  }
}

fn relocate_text(
  path: String,
  text: String,
  moved: List(#(String, String)),
) -> String {
  let text =
    list.fold(moved, text, fn(text, pair) {
      let #(key, real) = pair
      string.replace(
        text,
        "src/" <> key <> ".gleam",
        "src/" <> real <> ".gleam",
      )
    })
  case string.ends_with(path, ".gleam"), string.ends_with(path, ".mjs") {
    True, _ ->
      string.split(text, "\n")
      |> list.map(relocate_import_line(_, moved))
      |> string.join("\n")
    _, True -> relocate_js(text, moved)
    _, _ -> text
  }
}

/// Rewrites `import <key>` lines followed by `.`, whitespace, or end-of-line back to the real path.
fn relocate_import_line(
  line: String,
  moved: List(#(String, String)),
) -> String {
  case string.starts_with(line, "import ") {
    False -> line
    True ->
      case list.find(moved, fn(pair) { imports_key(line, pair.0) }) {
        Error(_) -> line
        Ok(#(key, real)) -> {
          let rest = string.drop_start(line, string.length("import " <> key))
          let line = "import " <> real <> rest
          case last(key) == last(real) || string.contains(line, " as ") {
            True -> line
            False -> line <> " as " <> last(key)
          }
        }
      }
  }
}

fn imports_key(line: String, key: String) -> Bool {
  let head = "import " <> key
  case string.starts_with(line, head) {
    False -> False
    True ->
      case string.first(string.drop_start(line, string.length(head))) {
        Error(_) -> True
        Ok(".") | Ok(" ") | Ok("\t") | Ok("\r") -> True
        Ok(_) -> False
      }
  }
}

/// Rewrites quoted JS relative imports ending in `/<key>.mjs` back to `<real>.mjs`.
fn relocate_js(text: String, moved: List(#(String, String))) -> String {
  list.fold(moved, text, fn(text, pair) {
    let #(key, real) = pair
    let tail = key <> ".mjs"
    case string.contains(text, tail) {
      False -> text
      True ->
        list.fold(["'", "\""], text, fn(text, quote) {
          relocate_quoted(text, quote, tail, real <> ".mjs")
        })
    }
  })
}

fn relocate_quoted(
  text: String,
  quote: String,
  tail: String,
  replacement: String,
) -> String {
  // Split on `<quote>../`, count leading `../` segments, and replace if followed by `<tail><quote>`.
  case string.split(text, quote <> "../") {
    [] | [_] -> text
    [first, ..pieces] ->
      first
      <> string.concat(
        list.map(pieces, fn(piece) {
          let #(ups, rest) = drop_ups(piece, "../")
          let rest = case string.starts_with(rest, tail <> quote) {
            True -> replacement <> string.drop_start(rest, string.length(tail))
            False -> rest
          }
          quote <> ups <> rest
        }),
      )
  }
}

fn drop_ups(piece: String, ups: String) -> #(String, String) {
  case string.starts_with(piece, "../") {
    True -> drop_ups(string.drop_start(piece, 3), ups <> "../")
    False -> #(ups, piece)
  }
}

/// Reports any relocated module keys still remaining in generated imports as `NotImplemented`.
pub fn leftovers(files: List(types.File), layout: Layout) -> List(Note) {
  case layout.moved {
    [] -> []
    moved ->
      list.filter_map(files, fn(file) {
        let left = case
          string.ends_with(file.path, ".gleam"),
          string.ends_with(file.path, ".mjs")
        {
          True, _ ->
            list.filter(moved, fn(pair) {
              list.any(string.split(file.text, "\n"), imports_key(_, pair.0))
            })
          _, True ->
            list.filter(moved, fn(pair) {
              string.contains(file.text, "../" <> pair.0 <> ".mjs")
            })
          _, _ -> []
        }
        case left {
          [] -> Error(Nil)
          _ ->
            Ok(Note(
              class: stop.NotImplemented,
              text: file.path
                <> ": old paths of moved modules remain: "
                <> string.join(list.map(left, fn(pair) { pair.0 }), ", ")
                <> " — the copy of the output does not cover this form",
            ))
        }
      })
  }
}
