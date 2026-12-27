//// GENERATED from types.category_name [sha256:cf0e3d88c145] — do not edit

import gleam/result
import types
import yumemi/spec

pub opaque type CategoryName {
  CategoryName(value: String)
}

pub fn parse(raw: String) -> Result(CategoryName, spec.Error) {
  spec.validate(raw, types.category_name) |> result.map(CategoryName)
}

pub fn to_string(value: CategoryName) -> String {
  value.value
}
