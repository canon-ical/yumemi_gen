//// Exit-code taxonomy for generator stops. Inconsistent output must never exit 0.
////
//// | exit | Category | Who fixes it |
//// |---|---|---|
//// | 0 | Success | — |
//// | 1 | Internal error / not implemented / missing value source | Generator or input-source owner |
//// | 2 | Cannot parse syntax | Generator author |
//// | 3 | Missing declaration | App author |
//// | 4 | Contradictory declaration | App author |
//// | 5 | Missing vocabulary | Framework maintainer |
//// | 6 | Irreversible diff | Framework maintainer |

import gleam/int
import gleam/list
import gleam/string

pub type Class {
  /// 0 — Non-fatal warning; generated output is still written.
  Warning
  /// 1 — Not yet supported by the generator, including things derivable from the app source.
  NotImplemented
  /// 1 — A value source required for page load is not available on this surface.
  ValueSource
  /// 2 — Cannot be parsed by glance.
  Syntax
  /// 3 — Required declaration is missing (e.g. missing `key` or `collection`).
  Missing
  /// 4 — Declarations contradict each other (unreachable column, `Paged` without `order`, name collision).
  Conflict
  /// 5 — Missing vocabulary; escalate to framework maintainer.
  Vocabulary
  /// 6 — Diff that drops information; escalate to framework maintainer.
  Irreversible
}

pub type Note {
  Note(class: Class, text: String)
}

pub fn code(class: Class) -> Int {
  case class {
    Warning -> 0
    NotImplemented -> 1
    ValueSource -> 1
    Syntax -> 2
    Missing -> 3
    Conflict -> 4
    Vocabulary -> 5
    Irreversible -> 6
  }
}

pub fn label(class: Class) -> String {
  case class {
    Warning -> "warning"
    NotImplemented -> "cannot write yet"
    ValueSource -> "no value source"
    Syntax -> "cannot parse"
    Missing -> "missing declaration"
    Conflict -> "contradiction"
    Vocabulary -> "no word"
    Irreversible -> "information lost"
  }
}

/// Single-line formatting shared by `_diagnostics.txt` and stderr.
pub fn line(note: Note) -> String {
  "[exit "
  <> int.to_string(code(note.class))
  <> " "
  <> label(note.class)
  <> "] "
  <> note.text
}

/// When multiple stop reasons exist, return the highest-escalation code first (6 -> 5 -> 4 -> 3 -> 2 -> 1).
/// CI routes strictly by exit code, so the most severe reason must win.
pub fn worst(notes: List(Note)) -> Int {
  let codes = list.map(notes, fn(note) { code(note.class) })
  case list.contains(codes, 6) {
    True -> 6
    False ->
      case list.contains(codes, 5) {
        True -> 5
        False ->
          case list.contains(codes, 4) {
            True -> 4
            False ->
              case list.contains(codes, 3) {
                True -> 3
                False ->
                  case list.contains(codes, 2) {
                    True -> 2
                    False ->
                      case codes {
                        [] -> 0
                        _ ->
                          case list.contains(codes, 1) {
                            True -> 1
                            False -> 0
                          }
                      }
                  }
              }
          }
      }
  }
}

pub fn report(notes: List(Note)) -> String {
  notes
  |> list.map(line)
  |> string.join("\n")
}
