//// GENERATED from types.title [sha256:11da963e891e] — do not edit

import gleam/result
import types
import yumemi/spec

pub opaque type Title {
  Title(value: String)
}

pub fn parse(raw: String) -> Result(Title, spec.Error) {
  spec.validate(raw, types.title) |> result.map(Title)
}

pub fn to_string(value: Title) -> String {
  value.value
}
