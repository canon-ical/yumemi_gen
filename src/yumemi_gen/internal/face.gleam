//// Face package discovery. Searches sibling/child packages separately from the backend's `source.load`.
////
//// Search is limited to direct children of `app_dir` and `dirname(app_dir)` so that passing
//// a directory containing multiple apps/fixtures never pulls in unrelated faces recursively.
////
//// If `app_dir` contains at least one face directory (both `gleam.toml` and `src/layout.gleam`),
//// the parent directory is not scanned (avoiding unrelated sibling projects). Otherwise, both
//// direct children of the parent directory (e.g. faces placed beside `api/`) and `app_dir` are checked.

import glance
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import simplifile
import yumemi_gen/internal/glance_util as g
import yumemi_gen/internal/source
import yumemi_gen/internal/stop

pub type Pages {
  /// `pages` field omitted; whether the entry has a face is determined by folder presence.
  UndeclaredPages
  AllPages
  NoPages
}

pub type HttpEntry {
  HttpEntry(name: String, pages: Pages)
}

/// Candidate face package. Can be constructed directly from strings in tests.
pub type Candidate {
  Candidate(name: String, path: String, has_package: Bool, has_layout: Bool)
}

pub type Package {
  Package(name: String, path: String, pages: Pages, units: List(source.Unit))
}

pub type Discovery {
  Discovery(packages: List(Package), notes: List(stop.Note))
}

pub type Selection {
  Selection(packages: List(Candidate), notes: List(stop.Note))
}

/// Matches `Http` entries in `<app>/src/entry.gleam` against discovered face packages.
pub fn discover(
  app_dir: String,
  units: List(source.Unit),
) -> Result(Discovery, source.Error) {
  let candidates =
    nearest(
      inside: candidates_in(app_dir),
      beside: candidates_in(parent(app_dir)),
    )
  let entries = http_entries(units)
  let selection = select(entries, candidates)
  use packages <- result.try(
    list.try_map(selection.packages, fn(candidate) {
      source.load(candidate.path)
      |> result.map(fn(face_units) {
        Package(
          name: candidate.name,
          path: candidate.path,
          pages: entry_pages(entries, candidate.name),
          units: face_units,
        )
      })
    }),
  )
  Ok(Discovery(packages: packages, notes: selection.notes))
}

/// A face directory name can differ from its Gleam package name.
/// The manifest `name` is used as the default title when no shell specifies one.
pub fn package_name(path: String) -> String {
  let fallback = last_segment(path)
  case simplifile.read(path <> "/gleam.toml") {
    Error(_) -> fallback
    Ok(text) ->
      case
        text
        |> string.split("\n")
        |> list.find_map(fn(line) {
          let trimmed = string.trim(line)
          case string.starts_with(trimmed, "name = \"") {
            True ->
              case string.split(trimmed, "\"") {
                [_, value, ..] -> Ok(value)
                _ -> Error(Nil)
              }
            False -> Error(Nil)
          }
        })
      {
        Ok(value) -> value
        Error(_) -> fallback
      }
  }
}

/// Selects candidate scope: if `inside` (direct children of `app_dir`) contains any face,
/// return `inside` only; otherwise return `beside` (parent's direct children) followed by `inside`.
pub fn nearest(
  inside inside: List(Candidate),
  beside beside: List(Candidate),
) -> List(Candidate) {
  case list.any(inside, is_face) {
    True -> inside
    False -> list.unique(list.append(beside, inside))
  }
}

fn is_face(candidate: Candidate) -> Bool {
  candidate.has_package && candidate.has_layout
}

/// Pure selection without filesystem access (used to unit-test negative cases).
pub fn select(
  entries: List(HttpEntry),
  candidates: List(Candidate),
) -> Selection {
  let folders =
    candidates
    |> list.filter(is_face)
  let missing =
    entries
    |> list.filter(fn(entry) {
      entry.pages == AllPages
      && !list.any(folders, fn(folder) { folder.name == entry.name })
    })
    |> list.map(fn(entry) {
      stop.Note(
        class: stop.Missing,
        text: "entry." <> entry.name <> ": an Http entry without its folder",
      )
    })
  let orphans =
    folders
    |> list.filter(fn(folder) {
      !list.any(entries, fn(entry) { entry.name == folder.name })
    })
    |> list.map(fn(folder) {
      stop.Note(
        class: stop.Missing,
        text: "face." <> folder.name <> ": a face folder without an entry",
      )
    })
  let packages =
    folders
    |> list.filter(fn(folder) {
      list.any(entries, fn(entry) { entry.name == folder.name })
    })
  Selection(packages: packages, notes: list.append(missing, orphans))
}

/// Exported so tests and readers can reuse entry parsing.
pub fn http_entries(units: List(source.Unit)) -> List(HttpEntry) {
  case list.find(units, fn(unit) { unit.path == "entry" }) {
    Error(_) -> []
    Ok(unit) -> {
      let module = g.in_order(unit.module)
      case public_constant(module, "entries") {
        None -> []
        Some(constant) ->
          g.list_elements(constant.value)
          |> list.filter_map(http_entry)
      }
    }
  }
}

fn http_entry(expression: glance.Expression) -> Result(HttpEntry, Nil) {
  // `HttpApi` only has a face when using a cookie credential (`Session` or `SessionMcp`); `ApiKey` entries have no face.
  let faced = case g.ctor_name(expression) {
    Some("Http") -> True
    Some("HttpApi") ->
      case option.then(g.labelled(expression, "credential"), g.ctor_name) {
        Some("Session") | Some("SessionMcp") -> True
        _ -> False
      }
    _ -> False
  }
  case faced {
    True ->
      case g.labelled(expression, "name") {
        Some(name) ->
          case g.string_value(name) {
            Some(name) -> Ok(HttpEntry(name: name, pages: pages_of(expression)))
            None -> Error(Nil)
          }
        None -> Error(Nil)
      }
    _ -> Error(Nil)
  }
}

fn entry_pages(entries: List(HttpEntry), name: String) -> Pages {
  case list.find(entries, fn(entry) { entry.name == name }) {
    Ok(entry) -> entry.pages
    Error(_) -> UndeclaredPages
  }
}

fn pages_of(expression: glance.Expression) -> Pages {
  case g.labelled(expression, "pages") {
    None -> UndeclaredPages
    Some(value) ->
      case g.ctor_name(value) {
        Some("AllPages") -> AllPages
        Some("NoPages") -> NoPages
        _ -> UndeclaredPages
      }
  }
}

fn public_constant(
  module: glance.Module,
  name: String,
) -> Option(glance.Constant) {
  case g.find_constant(module, name) {
    Some(constant) ->
      case constant.publicity {
        glance.Public -> Some(constant)
        glance.Private -> None
      }
    None -> None
  }
}

fn candidates_in(root: String) -> List(Candidate) {
  case simplifile.read_directory(root) {
    Error(_) -> []
    Ok(entries) ->
      entries
      |> list.sort(string.compare)
      |> list.filter_map(fn(name) {
        let path = root <> "/" <> name
        case simplifile.is_directory(path) {
          Ok(True) ->
            Ok(Candidate(
              name: name,
              path: path,
              has_package: is_file(path <> "/gleam.toml"),
              has_layout: is_file(path <> "/src/layout.gleam"),
            ))
          _ -> Error(Nil)
        }
      })
  }
}

fn is_file(path: String) -> Bool {
  case simplifile.is_file(path) {
    Ok(value) -> value
    Error(_) -> False
  }
}

fn parent(path: String) -> String {
  let parts = string.split(path, "/")
  case list.length(parts) {
    0 | 1 -> "."
    length ->
      parts
      |> list.take(length - 1)
      |> string.join("/")
  }
}

fn last_segment(path: String) -> String {
  case list.last(string.split(path, "/")) {
    Ok(value) -> value
    Error(_) -> path
  }
}
