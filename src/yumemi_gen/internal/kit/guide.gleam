//// Guidance attached to validation diagnostics (articles 3-5, 46, and 48).
//// Presents the lookup order in four steps:
//// 1. yumemi's built-in vocabulary -> 2. installed kits -> 3. write Gleam in a kit -> 4. JS escape hatch.
//// Placing the escape hatch last helps guide developers (and AI agents) toward declarative solutions first.
//// Step 2 is filled per face by the generator via `fill`.

import gleam/list
import gleam/string
import yumemi_gen/internal/stop.{type Note, Note}

/// Placeholder text in step 2 before filling in per-face and local kit names.
pub const kits_placeholder =
  "the kits of this face and the kits in your place (yumemi kit list)"

/// Four-step lookup guidance string.
pub fn steps() -> String {
  "look in this order: 1. yumemi's words (the yumemi/front section of the README) 2. "
  <> kits_placeholder
  <> " 3. write Gleam in a kit (yumemi kit new / kit add) 4. an escape only when JS is needed (src/escapes/<name>.mjs of the face or a kit)"
}

/// Replaces the step-2 placeholder with this face's kits and local kits (leaves unchanged if both are empty).
pub fn fill(
  notes: List(Note),
  face_kits: List(String),
  home: List(String),
) -> List(Note) {
  case face_kits, home {
    [], [] -> notes
    _, _ -> {
      let named =
        "the kits of this face ("
        <> names(face_kits)
        <> ") and the kits in your place ("
        <> names(home)
        <> ")"
      list.map(notes, fn(note) {
        Note(..note, text: string.replace(note.text, kits_placeholder, named))
      })
    }
  }
}

fn names(found: List(String)) -> String {
  case found {
    [] -> "none"
    _ -> string.join(found, ", ")
  }
}
