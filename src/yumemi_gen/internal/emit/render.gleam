//// Type and import emitter. In entity modules, modules appearing in return types
//// are qualified, while modules used only inside `Key` or hole types are unqualified.

import gleam/dict.{type Dict}
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import yumemi_gen/internal/emit/typing.{type Ty, TyApp, TyRef, TyTuple}

pub type Style {
  /// Module paths to emit qualified (e.g. `entity/muse`).
  /// `aliases` maps module paths to collision-free local aliases.
  Style(qualified: List(String), aliases: List(#(String, String)))
}

fn last_segment(path: String) -> String {
  case list.last(string.split(path, "/")) {
    Ok(segment) -> segment
    Error(_) -> path
  }
}

fn alias(style: Style, path: String) -> String {
  case list.key_find(style.aliases, path) {
    Ok(name) -> name
    Error(_) -> last_segment(path)
  }
}

pub fn ty(style: Style, value: Ty) -> String {
  case value {
    TyRef(module: None, name: name) -> name
    TyRef(module: Some(path), name: name) ->
      case list.contains(style.qualified, path) {
        True -> alias(style, path) <> "." <> name
        False -> name
      }
    TyApp(head: head, args: args) ->
      ty(style, head)
      <> "("
      <> string.join(list.map(args, ty(style, _)), ", ")
      <> ")"
    TyTuple(items) ->
      "#(" <> string.join(list.map(items, ty(style, _)), ", ") <> ")"
  }
}

/// Builds import lines from a list of type trees. `extra` carries imports
/// not referenced directly by types (e.g. `yumemi/step`).
pub fn imports(
  style: Style,
  values: List(Ty),
  extra: List(#(String, List(String))),
) -> String {
  let from_types =
    list.fold(values, dict.new(), fn(acc, value) { walk(style, value, acc) })
  let all =
    list.fold(extra, from_types, fn(acc, entry) {
      let #(path, names) = entry
      add(acc, path, names)
    })
  all
  |> dict.to_list
  |> list.sort(fn(left, right) { string.compare(left.0, right.0) })
  |> list.map(fn(entry) {
    let #(path, names) = entry
    case list.contains(style.qualified, path) {
      True -> "import " <> path <> " as " <> alias(style, path)
      False ->
        case list.sort(list.unique(names), string.compare) {
          [] -> "import " <> path
          sorted ->
            "import "
            <> path
            <> ".{"
            <> string.join(list.map(sorted, fn(name) { "type " <> name }), ", ")
            <> "}"
        }
    }
  })
  |> string.join("\n")
}

fn add(
  acc: Dict(String, List(String)),
  path: String,
  names: List(String),
) -> Dict(String, List(String)) {
  case dict.get(acc, path) {
    Ok(existing) -> dict.insert(acc, path, list.append(existing, names))
    Error(_) -> dict.insert(acc, path, names)
  }
}

fn walk(
  style: Style,
  value: Ty,
  acc: Dict(String, List(String)),
) -> Dict(String, List(String)) {
  case value {
    TyRef(module: None, ..) -> acc
    TyRef(module: Some(path), name: name) ->
      case list.contains(style.qualified, path) {
        True -> add(acc, path, [])
        False -> add(acc, path, [name])
      }
    TyApp(head: head, args: args) ->
      list.fold(args, walk(style, head, acc), fn(inner, item) {
        walk(style, item, inner)
      })
    TyTuple(items) ->
      list.fold(items, acc, fn(inner, item) { walk(style, item, inner) })
  }
}
