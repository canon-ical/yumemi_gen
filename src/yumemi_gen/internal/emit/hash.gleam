//// Input hashes. Every generated file starts with `GENERATED from <input>` and its input hash.
//// Fixes the exact set of inputs that determine each bundle so `app gen --check` can tell
//// whether outputs need regeneration.
////
//// | Bundle | Inputs |
//// |---|---|
//// | 1 `src/gen/types/*` | `src/types.gleam` |
//// | 2 `src/gen/query*` | all `src/entity/*.gleam` |
//// | 3 `src/gen/reads/<svc>` | that Service + `src/types.gleam` + all `src/entity/*.gleam` |
//// | 4 `db/queries/<svc>/*` | same as bundle 3 |

import gleam/list
import gleam/string
import yumemi_gen/internal/digest
import yumemi_gen/internal/source.{type Unit}

pub type Hashes {
  Hashes(
    types: String,
    entities: String,
    /// Entity module name -> hash of that single Entity file
    entity_files: List(#(String, String)),
    /// Service module name -> hash
    services: List(#(String, String)),
    /// `entry.gleam` and all Service declarations (inputs determining the route table).
    entry: String,
  )
}

pub fn of(units: List(Unit)) -> Hashes {
  let type_units = list.filter(units, fn(unit) { unit.path == "types" })
  let entity_units =
    list.filter(units, fn(unit) { string.starts_with(unit.path, "entity/") })
  let base = list.append(type_units, entity_units)
  Hashes(
    types: over(type_units),
    entities: over(entity_units),
    entity_files: entity_units
      |> list.map(fn(unit) { #(last_segment(unit.path), over([unit])) }),
    services: units
      |> list.filter(fn(unit) { string.starts_with(unit.path, "service/") })
      |> list.map(fn(unit) { #(last_segment(unit.path), over([unit, ..base])) }),
    entry: units
      |> list.filter(fn(unit) {
        unit.path == "entry" || string.starts_with(unit.path, "service/")
      })
      |> over,
  )
}

/// Input hash for a single Service; falls back to the entities hash if missing.
pub fn service(hashes: Hashes, module: String) -> String {
  case list.key_find(hashes.services, module) {
    Ok(value) -> value
    Error(_) -> hashes.entities
  }
}

pub fn entity(hashes: Hashes, module: String) -> String {
  case list.key_find(hashes.entity_files, module) {
    Ok(value) -> value
    Error(_) -> hashes.entities
  }
}

pub fn entry(hashes: Hashes) -> String {
  hashes.entry
}

fn over(units: List(Unit)) -> String {
  units
  |> list.sort(fn(left, right) { string.compare(left.path, right.path) })
  |> list.map(fn(unit) { unit.path <> "\n" <> unit.text })
  |> string.join("\n")
  |> digest.short
}

fn last_segment(path: String) -> String {
  case list.last(string.split(path, "/")) {
    Ok(segment) -> segment
    Error(_) -> path
  }
}
