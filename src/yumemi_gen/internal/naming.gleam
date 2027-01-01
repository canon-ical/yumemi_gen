//// Conversions between snake_case and PascalCase. Contains no app-specific names.

import gleam/list
import gleam/string

/// "article_id" -> "ArticleId"
pub fn pascal(snake: String) -> String {
  snake
  |> string.split("_")
  |> list.map(capitalise)
  |> string.concat
}

/// "ArticleId" -> "article_id"
pub fn snake(pascal: String) -> String {
  pascal
  |> string.to_graphemes
  |> list.index_map(fn(char, index) {
    case is_upper(char), index {
      True, 0 -> string.lowercase(char)
      True, _ -> "_" <> string.lowercase(char)
      False, _ -> char
    }
  })
  |> string.concat
}

/// Capitalise the first letter. Segments starting with digits ("2plus") skip the digits -> "2Plus".
pub fn capitalise(word: String) -> String {
  case string.pop_grapheme(word) {
    Ok(#(head, rest)) ->
      case is_digit(head) {
        True -> head <> capitalise(rest)
        False -> string.uppercase(head) <> rest
      }
    Error(_) -> word
  }
}

fn is_digit(char: String) -> Bool {
  list.contains(["0", "1", "2", "3", "4", "5", "6", "7", "8", "9"], char)
}

fn is_upper(char: String) -> Bool {
  char != string.lowercase(char)
}

/// First letter of the last segment, used for SQL aliases ("free_space" -> "s").
pub fn initial(snake_name: String) -> String {
  let last =
    snake_name
    |> string.split("_")
    |> list.last
    |> unwrap_or(snake_name)
  case string.pop_grapheme(last) {
    Ok(#(head, _)) -> head
    Error(_) -> "x"
  }
}

fn unwrap_or(result: Result(String, a), fallback: String) -> String {
  case result {
    Ok(value) -> value
    Error(_) -> fallback
  }
}

/// Reserved words in strict-mode JS modules. If a generated JS import or declaration uses one of
/// these names, bundling fails with a syntax error (Gleam modules may be named `class`, `package`, `default`, etc.).
pub const js_reserved = [
  "arguments", "await", "break", "case", "catch", "class", "const", "continue",
  "debugger", "default", "delete", "do", "else", "enum", "eval", "export",
  "extends", "false", "finally", "for", "function", "if", "implements", "import",
  "in", "instanceof", "interface", "let", "new", "null", "package", "private",
  "protected", "public", "return", "static", "super", "switch", "this", "throw",
  "true", "try", "typeof", "var", "void", "while", "with", "yield",
]
