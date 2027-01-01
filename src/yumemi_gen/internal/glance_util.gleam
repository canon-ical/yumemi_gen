//// Helpers for inspecting Glance ASTs. Glance prepends definitions in reverse order, so restoring order lives here too.

import glance
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import yumemi_gen/internal/builder_table

/// Glance prepends definitions onto each module list; reverse them back to declaration order.
pub fn in_order(module: glance.Module) -> glance.Module {
  glance.Module(
    imports: list.reverse(module.imports),
    custom_types: list.reverse(module.custom_types),
    type_aliases: list.reverse(module.type_aliases),
    constants: list.reverse(module.constants),
    functions: list.reverse(module.functions),
  )
}

/// Constructor name with any module qualifier stripped (e.g. `q.Select` -> `"Select"`).
pub fn ctor_name(expression: glance.Expression) -> Option(String) {
  case expression {
    glance.Call(function: function, ..) -> ctor_name(function)
    glance.FieldAccess(label: label, ..) -> Some(label)
    glance.Variable(name: name, ..) -> Some(name)
    _ -> None
  }
}

/// Module qualifier of a constructor (e.g. `article.Published` -> `"article"`).
pub fn ctor_module(expression: glance.Expression) -> Option(String) {
  case expression {
    glance.Call(function: function, ..) -> ctor_module(function)
    glance.FieldAccess(container: glance.Variable(name: name, ..), ..) ->
      Some(name)
    _ -> None
  }
}

/// Call arguments in order, ignoring labels.
pub fn args(expression: glance.Expression) -> List(glance.Expression) {
  case expression {
    glance.Call(arguments: arguments, ..) ->
      list.filter_map(arguments, fn(field) {
        case field {
          glance.LabelledField(item: item, ..) -> Ok(item)
          glance.UnlabelledField(item: item) -> Ok(item)
          glance.ShorthandField(..) -> Error(Nil)
        }
      })
    _ -> []
  }
}

/// Looks up a labelled argument by name.
pub fn labelled(
  expression: glance.Expression,
  label: String,
) -> Option(glance.Expression) {
  case expression {
    glance.Call(arguments: arguments, ..) ->
      case
        list.find_map(arguments, fn(field) {
          case field {
            glance.LabelledField(label: found, item: item, ..)
              if found == label
            -> Ok(item)
            _ -> Error(Nil)
          }
        })
      {
        Ok(item) -> Some(item)
        Error(_) -> None
      }
    _ -> None
  }
}

pub fn list_elements(expression: glance.Expression) -> List(glance.Expression) {
  case expression {
    glance.List(elements: elements, ..) -> elements
    _ -> []
  }
}

pub fn int_value(expression: glance.Expression) -> Option(String) {
  case expression {
    glance.Int(value: value, ..) -> Some(value)
    _ -> None
  }
}

/// Parses a Gleam integer literal string (allowing `_` separators such as `86_400`) into `Int`.
pub fn parse_int(raw: String) -> Result(Int, Nil) {
  raw |> string.replace("_", "") |> int.parse
}

pub fn string_value(expression: glance.Expression) -> Option(String) {
  case expression {
    glance.String(value: value, ..) -> Some(value)
    _ -> None
  }
}

/// Type annotation name (e.g. `q.Select(P)` -> `"Select"`).
pub fn type_name(annotation: glance.Type) -> Option(String) {
  case annotation {
    glance.NamedType(name: name, ..) -> Some(name)
    _ -> None
  }
}

pub fn type_module(annotation: glance.Type) -> Option(String) {
  case annotation {
    glance.NamedType(module: module, ..) -> module
    _ -> None
  }
}

pub fn type_params(annotation: glance.Type) -> List(glance.Type) {
  case annotation {
    glance.NamedType(parameters: parameters, ..) -> parameters
    _ -> []
  }
}

pub fn variant_field_label(field: glance.VariantField) -> Option(String) {
  case field {
    glance.LabelledVariantField(label: label, ..) -> Some(label)
    glance.UnlabelledVariantField(..) -> None
  }
}

pub fn variant_field_type(field: glance.VariantField) -> glance.Type {
  case field {
    glance.LabelledVariantField(item: item, ..) -> item
    glance.UnlabelledVariantField(item: item) -> item
  }
}

pub fn find_custom_type(
  module: glance.Module,
  name: String,
) -> Option(glance.CustomType) {
  case
    list.find(module.custom_types, fn(definition) {
      definition.definition.name == name
    })
  {
    Ok(definition) -> Some(definition.definition)
    Error(_) -> None
  }
}

pub fn find_type_alias(
  module: glance.Module,
  name: String,
) -> Option(glance.TypeAlias) {
  case
    list.find(module.type_aliases, fn(definition) {
      definition.definition.name == name
    })
  {
    Ok(definition) -> Some(definition.definition)
    Error(_) -> None
  }
}

/// Finds `pub const <name>`, or a zero-arg builder `pub fn <name>()` normalized into a constructor
/// expression (`normalize`). Returns `None` for non-static or unnormalizable declarations; use
/// `find_declaration` to report errors explicitly (`check_module` validates all declarations during load).
pub fn find_constant(
  module: glance.Module,
  name: String,
) -> Option(glance.Constant) {
  case raw_declaration(module, name) {
    Ok(Some(constant)) ->
      case normalize(module, constant.value, normalize_depth) {
        Ok(value) -> Some(glance.Constant(..constant, value: value))
        Error(_) -> None
      }
    _ -> None
  }
}

/// Looks up a `pub const` or zero-arg `pub fn` declaration. Zero-arg functions fold `let` bindings
/// into an environment and evaluate the final expression. Returns `Error` for unnormalizable builders
/// (unknown `with_*`, chain depth exceeded). Functions with parameters or `use`/`assert`/`case` bodies
/// are treated as non-builder declarations (`Ok(None)`).
pub fn find_declaration(
  module: glance.Module,
  name: String,
) -> Result(Option(glance.Constant), String) {
  use found <- result.try(raw_declaration(module, name))
  case found {
    None -> Ok(None)
    Some(constant) ->
      case constant.publicity {
        glance.Private -> Error(name <> " is not pub")
        glance.Public ->
          normalize(module, constant.value, normalize_depth)
          |> result.map_error(fn(detail) { name <> ": " <> detail })
          |> result.map(fn(value) {
            Some(glance.Constant(..constant, value: value))
          })
      }
  }
}

/// Passes every `pub const` and zero-arg `pub fn` in a loaded module through `find_declaration`
/// to report unnormalizable builders explicitly. Dynamic function bodies (`use`/`case`) are skipped.
pub fn check_module(module: glance.Module) -> Result(Nil, String) {
  let names =
    list.append(
      list.map(module.constants, fn(d) { d.definition.name }),
      list.filter_map(module.functions, fn(d) {
        case d.definition.parameters {
          [] -> Ok(d.definition.name)
          _ -> Error(Nil)
        }
      }),
    )
  list.try_each(names, fn(name) {
    case raw_declaration(module, name) {
      Ok(Some(constant)) ->
        case constant.publicity {
          glance.Public ->
            normalize(module, constant.value, normalize_depth)
            |> result.map_error(fn(detail) { name <> ": " <> detail })
            |> result.replace(Nil)
          glance.Private -> Ok(Nil)
        }
      _ -> Ok(Nil)
    }
  })
}

const normalize_depth = 64

/// Raw declaration (`pub const` or zero-arg `pub fn`) prior to builder normalization.
pub fn raw_declaration(
  module: glance.Module,
  name: String,
) -> Result(Option(glance.Constant), String) {
  case list.find(module.constants, fn(d) { d.definition.name == name }) {
    Ok(definition) -> Ok(Some(definition.definition))
    Error(_) ->
      case list.find(module.functions, fn(d) { d.definition.name == name }) {
        Error(_) -> Ok(None)
        Ok(definition) -> {
          let function = definition.definition
          case function.parameters {
            [_, ..] -> Ok(None)
            [] ->
              case static_body(function.body, []) {
                Ok(value) ->
                  Ok(
                    Some(glance.Constant(
                      location: function.location,
                      name: name,
                      publicity: function.publicity,
                      annotation: function.return,
                      value: value,
                    )),
                  )
                Error(_) -> Ok(None)
              }
          }
        }
      }
  }
}

/// Folds a zero-arg function body into a single expression with `let` bindings inlined.
fn static_body(
  body: List(glance.Statement),
  env: List(#(String, glance.Expression)),
) -> Result(glance.Expression, Nil) {
  case body {
    [glance.Expression(final)] -> Ok(substitute(env, final))
    [
      glance.Assignment(
        kind: glance.Let,
        pattern: glance.PatternVariable(name: var, ..),
        value: value,
        ..,
      ),
      ..rest
    ] -> static_body(rest, [#(var, substitute(env, value)), ..env])
    _ -> Error(Nil)
  }
}

/// Substitutes `let`-bound variables with their binding expressions across the expression tree.
pub fn substitute(
  env: List(#(String, glance.Expression)),
  expression: glance.Expression,
) -> glance.Expression {
  case env {
    [] -> expression
    _ ->
      map_expression(expression, fn(inner) {
        case inner {
          glance.Variable(name: name, ..) ->
            case list.key_find(env, name) {
              Ok(value) -> value
              Error(_) -> inner
            }
          _ -> inner
        }
      })
  }
}

/// Rewrites an expression tree bottom-up (`leaf` runs after children are rewritten).
pub fn map_expression(
  expression: glance.Expression,
  leaf: fn(glance.Expression) -> glance.Expression,
) -> glance.Expression {
  let recur = fn(e) { map_expression(e, leaf) }
  let field = fn(f) {
    case f {
      glance.LabelledField(label: l, label_location: loc, item: item) ->
        glance.LabelledField(label: l, label_location: loc, item: recur(item))
      glance.UnlabelledField(item: item) ->
        glance.UnlabelledField(item: recur(item))
      glance.ShorthandField(label: l, location: loc) ->
        case leaf(glance.Variable(location: loc, name: l)) {
          glance.Variable(name: n, ..) if n == l ->
            glance.ShorthandField(label: l, location: loc)
          other ->
            glance.LabelledField(label: l, label_location: loc, item: other)
        }
    }
  }
  let rebuilt = case expression {
    glance.Tuple(location: loc, elements: elements) ->
      glance.Tuple(location: loc, elements: list.map(elements, recur))
    glance.List(location: loc, elements: elements, rest: rest) ->
      glance.List(
        location: loc,
        elements: list.map(elements, recur),
        rest: option.map(rest, recur),
      )
    glance.Call(location: loc, function: function, arguments: arguments) ->
      glance.Call(
        location: loc,
        function: recur(function),
        arguments: list.map(arguments, field),
      )
    glance.BinaryOperator(location: loc, name: name, left: left, right: right) ->
      glance.BinaryOperator(
        location: loc,
        name: name,
        left: recur(left),
        right: recur(right),
      )
    glance.FnCapture(
      location: loc,
      label: label,
      function: function,
      arguments_before: before,
      arguments_after: after,
    ) ->
      glance.FnCapture(
        location: loc,
        label: label,
        function: recur(function),
        arguments_before: list.map(before, field),
        arguments_after: list.map(after, field),
      )
    glance.FieldAccess(location: loc, container: container, label: label) ->
      glance.FieldAccess(
        location: loc,
        container: recur(container),
        label: label,
      )
    other -> other
  }
  leaf(rebuilt)
}

// ── Builder unfolding ───────────────────────────────────────────────────────

/// One builder step (`|> mod.with_x(..)`). `args` excludes the piped receiver.
pub type BuilderStep {
  BuilderStep(
    module: Option(String),
    name: String,
    args: List(glance.Field(glance.Expression)),
  )
}

/// Flattened builder chain: `base_*` is the initial constructor call (`entry.http(..)`); `steps` are `with_*` calls.
pub type BuilderChain {
  BuilderChain(
    base_module: Option(String),
    base_name: String,
    base_args: List(glance.Field(glance.Expression)),
    steps: List(BuilderStep),
  )
}

/// Maximum builder chain nesting depth.
pub const builder_depth = 32

/// Whether `name` is a builder step name (`with_*`, `except`, `within`).
pub fn is_step_name(name: String) -> Bool {
  string.starts_with(name, "with_") || name == "except" || name == "within"
}

/// Unfolds a builder expression into a flat chain, following local and zero-arg module variables,
/// pipes `|>`, and nested calls (`mod.with_x(mod.new(..), v)`). Limited to `builder_depth` (32).
/// Unknown `with_*` calls fail with `Error` (exit 4).
pub fn unfold_builder(
  env: List(#(String, glance.Expression)),
  module: glance.Module,
  expression: glance.Expression,
  depth: Int,
) -> Result(BuilderChain, String) {
  case depth <= 0 {
    True ->
      Error(
        "builder chain is nested deeper than "
        <> int.to_string(builder_depth)
        <> " levels",
      )
    False ->
      case expression {
        glance.Variable(name: name, ..) ->
          case list.key_find(env, name) {
            Ok(value) -> unfold_builder(env, module, value, depth - 1)
            Error(_) ->
              case raw_declaration(module, name) {
                Ok(Some(found)) ->
                  unfold_builder(env, module, found.value, depth - 1)
                Ok(None) -> Ok(BuilderChain(None, name, [], []))
                Error(detail) -> Error(detail)
              }
          }
        glance.FieldAccess(
          container: glance.Variable(name: m, ..),
          label: l,
          ..,
        ) -> Ok(BuilderChain(Some(m), l, [], []))
        glance.BinaryOperator(name: glance.Pipe, left: left, right: right, ..) -> {
          use inner <- result.try(unfold_builder(env, module, left, depth - 1))
          use step <- result.try(step_of(right))
          Ok(BuilderChain(..inner, steps: list.append(inner.steps, [step])))
        }
        glance.Call(function: function, arguments: arguments, ..) ->
          case ctor_name(function), arguments {
            Some(name), [glance.UnlabelledField(item: first), ..rest] ->
              case is_step_name(name) {
                True -> {
                  use inner <- result.try(unfold_builder(
                    env,
                    module,
                    first,
                    depth - 1,
                  ))
                  Ok(
                    BuilderChain(
                      ..inner,
                      steps: list.append(inner.steps, [
                        BuilderStep(ctor_module(function), name, rest),
                      ]),
                    ),
                  )
                }
                False ->
                  Ok(BuilderChain(ctor_module(function), name, arguments, []))
              }
            Some(name), _ ->
              Ok(BuilderChain(ctor_module(function), name, arguments, []))
            None, _ -> Error("not a builder call")
          }
        _ -> Error("not a builder expression")
      }
  }
}

fn step_of(right: glance.Expression) -> Result(BuilderStep, String) {
  case right {
    glance.Call(function: function, arguments: arguments, ..) ->
      case ctor_name(function) {
        Some(name) -> Ok(BuilderStep(ctor_module(function), name, arguments))
        None -> Error("a pipe step is not a builder call")
      }
    glance.FnCapture(
      function: function,
      arguments_before: before,
      arguments_after: after,
      ..,
    ) ->
      case ctor_name(function) {
        Some(name) ->
          Ok(BuilderStep(
            ctor_module(function),
            name,
            list.append(before, after),
          ))
        None -> Error("a pipe step is not a builder call")
      }
    _ -> Error("a pipe step is not a builder call")
  }
}

pub fn find_function(
  module: glance.Module,
  name: String,
) -> Option(glance.Function) {
  case
    list.find(module.functions, fn(definition) {
      definition.definition.name == name
    })
  {
    Ok(definition) -> Some(definition.definition)
    Error(_) -> None
  }
}

// ── Normalizing builder expressions to constructor expressions ──────────────

const no_span = glance.Span(0, 0)

/// Folds builder chains (`entry.http(..) |> entry.with_admit(..)`) into constructor expressions
/// (`Http(name: .., admit: .., ..)`) with all fields filled in declaration order from table defaults.
/// Zero-arg non-constructor calls (`layout.www()`) become plain references (`layout.www`).
/// Unknown `with_*` steps or missing constructor arguments fail with `Error` (exit 4).
pub fn normalize(
  module: glance.Module,
  expression: glance.Expression,
  depth: Int,
) -> Result(glance.Expression, String) {
  case depth <= 0 {
    True ->
      Error(
        "builder is nested deeper than "
        <> int.to_string(normalize_depth)
        <> " levels",
      )
    False ->
      case is_builder(module, expression) {
        True -> {
          use chain <- result.try(unfold_builder(
            [],
            module,
            expression,
            builder_depth,
          ))
          assemble(module, chain, depth - 1)
        }
        False -> descend(module, expression, depth)
      }
  }
}

fn descend(
  module: glance.Module,
  expression: glance.Expression,
  depth: Int,
) -> Result(glance.Expression, String) {
  let again = fn(e) { normalize(module, e, depth - 1) }
  let field = fn(f) {
    case f {
      glance.LabelledField(label: l, label_location: loc, item: item) ->
        again(item)
        |> result.map(fn(v) {
          glance.LabelledField(label: l, label_location: loc, item: v)
        })
      glance.UnlabelledField(item: item) ->
        again(item) |> result.map(glance.UnlabelledField)
      glance.ShorthandField(..) -> Ok(f)
    }
  }
  case expression {
    glance.Call(function: function, arguments: [], ..) ->
      case reference_of(function) {
        Some(reference) -> Ok(reference)
        None -> Ok(expression)
      }
    glance.Call(location: loc, function: function, arguments: arguments) -> {
      use arguments <- result.try(list.try_map(arguments, field))
      Ok(glance.Call(location: loc, function: function, arguments: arguments))
    }
    glance.List(location: loc, elements: elements, rest: rest) -> {
      use elements <- result.try(list.try_map(elements, again))
      Ok(glance.List(location: loc, elements: elements, rest: rest))
    }
    glance.Tuple(location: loc, elements: elements) -> {
      use elements <- result.try(list.try_map(elements, again))
      Ok(glance.Tuple(location: loc, elements: elements))
    }
    glance.RecordUpdate(
      location: loc,
      module: m,
      constructor: c,
      record: record,
      fields: fields,
    ) -> {
      use record <- result.try(again(record))
      use fields <- result.try(
        list.try_map(fields, fn(f) {
          case f {
            glance.RecordUpdateField(label: l, item: Some(item)) ->
              again(item)
              |> result.map(fn(v) {
                glance.RecordUpdateField(label: l, item: Some(v))
              })
            _ -> Ok(f)
          }
        }),
      )
      Ok(glance.RecordUpdate(
        location: loc,
        module: m,
        constructor: c,
        record: record,
        fields: fields,
      ))
    }
    _ -> Ok(expression)
  }
}

/// Converts lowercase `name()` / `module.name()` into constant references (`name` / `module.name`).
fn reference_of(function: glance.Expression) -> Option(glance.Expression) {
  case function {
    glance.Variable(name: name, ..) ->
      case lower_name(name) {
        True -> Some(function)
        False -> None
      }
    glance.FieldAccess(container: glance.Variable(..), label: label, ..) ->
      case lower_name(label) {
        True -> Some(function)
        False -> None
      }
    _ -> None
  }
}

fn lower_name(name: String) -> Bool {
  case string.first(name) {
    Ok(first) -> first == string.lowercase(first) && first != "_"
    Error(_) -> False
  }
}

/// Whether `alias` refers to an imported `yumemi/*` or `yumemi_auth` module.
fn yumemi_alias(module: glance.Module, alias: String) -> Bool {
  list.any(module.imports, fn(definition) {
    let import_ = definition.definition
    let last = case list.last(string.split(import_.module, "/")) {
      Ok(last) -> last
      Error(_) -> import_.module
    }
    let name = case import_.alias {
      Some(glance.Named(name)) -> name
      _ -> last
    }
    name == alias && is_yumemi_path(import_.module)
  })
}

fn is_yumemi_path(path: String) -> Bool {
  string.starts_with(path, "yumemi/")
  || path == "yumemi"
  || string.starts_with(path, "yumemi_auth")
}

/// Whether `name` is an unqualified import from a `yumemi` module (e.g. `import yumemi/server.{route}`).
fn yumemi_unqualified(module: glance.Module, name: String) -> Bool {
  list.any(module.imports, fn(definition) {
    let import_ = definition.definition
    is_yumemi_path(import_.module)
    && list.any(import_.unqualified_values, fn(value) {
      case value.alias {
        Some(alias) -> alias == name
        None -> value.name == name
      }
    })
  })
}

fn from_yumemi(module: glance.Module, function: glance.Expression) -> Bool {
  case ctor_module(function) {
    Some(alias) -> yumemi_alias(module, alias)
    None ->
      case function {
        glance.Variable(name: name, ..) -> yumemi_unqualified(module, name)
        _ -> False
      }
  }
}

/// Whether an expression is a builder call, piped step, or nested step call.
fn is_builder(module: glance.Module, expression: glance.Expression) -> Bool {
  case expression {
    glance.BinaryOperator(name: glance.Pipe, left: left, right: right, ..) ->
      is_builder(module, left)
      || {
        case step_function(right) {
          Some(function) ->
            from_yumemi(module, function)
            && case ctor_name(function) {
              Some(name) -> builder_table.is_known_step(name)
              None -> False
            }
          None -> False
        }
      }
    glance.Call(function: function, arguments: arguments, ..) ->
      case ctor_name(function) {
        Some(name) ->
          from_yumemi(module, function)
          && {
            is_ctor_name(name, arguments)
            || {
              is_step_name(name)
              && case arguments {
                [glance.UnlabelledField(item: first), ..] ->
                  is_builder(module, first)
                _ -> False
              }
            }
          }
        None -> False
      }
    _ -> False
  }
}

fn step_function(right: glance.Expression) -> Option(glance.Expression) {
  case right {
    glance.Call(function: function, ..) -> Some(function)
    glance.FnCapture(function: function, ..) -> Some(function)
    _ -> None
  }
}

/// Whether `name` is a constructor name in the builder table. Disambiguates `idp.new` (labelled) vs `gate.new` by arguments.
fn is_ctor_name(name: String, arguments: List(glance.Field(a))) -> Bool {
  case table_key(name, arguments) {
    "" -> False
    key -> option.is_some(builder_table.constructor(key))
  }
}

fn table_key(name: String, arguments: List(glance.Field(a))) -> String {
  case name {
    "new" ->
      case arguments {
        [glance.LabelledField(..), ..] | [glance.ShorthandField(..), ..] ->
          "idp_new"
        _ -> "new"
      }
    _ -> name
  }
}

/// Parses a default value expression string from the builder table into a Glance expression.
fn parse_default(source: String) -> Result(glance.Expression, String) {
  case glance.module("const x = " <> source) {
    Ok(parsed) ->
      case parsed.constants {
        [definition] -> Ok(definition.definition.value)
        _ -> Error("builder default is not a single expression: " <> source)
      }
    Error(_) -> Error("builder default does not parse: " <> source)
  }
}

fn some_of(value: glance.Expression) -> glance.Expression {
  glance.Call(
    location: no_span,
    function: glance.Variable(location: no_span, name: "Some"),
    arguments: [glance.UnlabelledField(item: value)],
  )
}

fn string_of(value: String) -> glance.Expression {
  glance.String(location: no_span, value: value)
}

/// Constructor fields in declaration order.
type Fields =
  List(#(String, glance.Expression))

fn arg_value(
  arguments: List(glance.Field(glance.Expression)),
  label: String,
  index: Int,
) -> Option(glance.Expression) {
  let labelled =
    list.find_map(arguments, fn(f) {
      case f {
        glance.LabelledField(label: l, item: item, ..) if l == label -> Ok(item)
        glance.ShorthandField(label: l, location: loc) if l == label ->
          Ok(glance.Variable(location: loc, name: l))
        _ -> Error(Nil)
      }
    })
  case labelled {
    Ok(item) -> Some(item)
    Error(_) -> {
      let positional =
        list.filter_map(arguments, fn(f) {
          case f {
            glance.UnlabelledField(item: item) -> Ok(item)
            _ -> Error(Nil)
          }
        })
      // Labelled arguments are excluded from positional indexing (in `f(a, label: b)`, only `a` is positional).
      case list.drop(positional, index) {
        [item, ..] -> Some(item)
        [] -> None
      }
    }
  }
}

fn assemble(
  module: glance.Module,
  chain: BuilderChain,
  depth: Int,
) -> Result(glance.Expression, String) {
  let key = table_key(chain.base_name, chain.base_args)
  case builder_table.constructor(key) {
    None -> Error("unknown builder: " <> chain.base_name)
    Some(ctor) -> {
      use fields <- result.try(build_fields(
        module,
        ctor,
        chain.base_name,
        chain.base_args,
        depth,
      ))
      use done <- result.try(
        list.try_fold(chain.steps, #(ctor.variant, fields), fn(acc, step) {
          apply_step(module, acc, step, depth)
        }),
      )
      finalize(done.0, done.1)
    }
  }
}

fn build_fields(
  module: glance.Module,
  ctor: builder_table.Ctor,
  fn_name: String,
  arguments: List(glance.Field(glance.Expression)),
  depth: Int,
) -> Result(Fields, String) {
  list.try_map(ctor.fields, fn(field) {
    let #(label, default) = field
    case default {
      "" ->
        case index_of(ctor.params, label) {
          Some(index) ->
            case arg_value(arguments, label, index) {
              Some(value) ->
                normalize(module, value, depth)
                |> result.map(fn(v) { #(label, v) })
              None ->
                Error(fn_name <> " is missing the argument `" <> label <> "`")
            }
          None -> Error(fn_name <> ": no argument for " <> label)
        }
      source -> parse_default(source) |> result.map(fn(v) { #(label, v) })
    }
  })
}

fn index_of(items: List(String), item: String) -> Option(Int) {
  index_loop(items, item, 0)
}

fn index_loop(items: List(String), item: String, at: Int) -> Option(Int) {
  case items {
    [] -> None
    [first, ..rest] ->
      case first == item {
        True -> Some(at)
        False -> index_loop(rest, item, at + 1)
      }
  }
}

fn set_field(
  fields: Fields,
  label: String,
  value: glance.Expression,
) -> Fields {
  list.map(fields, fn(pair) {
    case pair.0 == label {
      True -> #(label, value)
      False -> pair
    }
  })
}

fn has_field(fields: Fields, label: String) -> Bool {
  list.any(fields, fn(pair) { pair.0 == label })
}

/// Applies a single `with_*` step to constructor fields. Steps absent from a variant (e.g. `with_alias_who` on `Alias`) are no-ops.
fn apply_step(
  module: glance.Module,
  state: #(String, Fields),
  step: BuilderStep,
  depth: Int,
) -> Result(#(String, Fields), String) {
  let #(variant, fields) = state
  let one = fn() {
    case step.args {
      [glance.UnlabelledField(item: item)]
      | [glance.LabelledField(item: item, ..)] ->
        normalize(module, item, depth) |> result.map(Some)
      [glance.ShorthandField(label: l, location: loc)] ->
        Ok(Some(glance.Variable(location: loc, name: l)))
      [] -> Ok(None)
      _ -> Error(step.name <> " takes one argument")
    }
  }
  let set = fn(label: String, wrap: String) {
    use value <- result.try(one())
    case value {
      None -> Error(step.name <> " needs an argument")
      Some(v) ->
        case has_field(fields, label) {
          True ->
            Ok(#(
              variant,
              set_field(fields, label, case wrap {
                "Some" -> some_of(v)
                _ -> v
              }),
            ))
          False ->
            case step.name {
              // Steps targeting a field present only on the sibling constructor (e.g. `Alias.external_id` on `AttachedAlias`) are no-ops.
              "with_external_id" | "with_alias_who" -> Ok(state)
              _ ->
                Error(
                  "unknown builder step: "
                  <> step.name
                  <> " (not for "
                  <> variant
                  <> ")",
                )
            }
        }
    }
  }
  case variant, step.name {
    "Texts", name -> text_step(module, fields, name, step, depth)
    "Route", "with_route_credential" -> {
      use value <- result.try(one())
      case value {
        Some(v) -> Ok(#("RouteVia", list.append(fields, [#("credential", v)])))
        None -> Error("with_route_credential needs an argument")
      }
    }
    "RouteVia", "with_route_credential" -> set("credential", "")
    "Internal", "with_route_credential" -> Ok(state)
    "Read", "with_read_hook" -> {
      use value <- result.try(one())
      case value {
        Some(v) -> Ok(#("ManualRead", list.append(fields, [#("hook", v)])))
        None -> Error("with_read_hook needs an argument")
      }
    }
    "ManualRead", "with_read_hook" -> set("hook", "")
    _, "with_gate_layout" ->
      case has_field(fields, "gate_layout") {
        True ->
          Ok(#(
            variant,
            set_field(
              fields,
              "gate_layout",
              glance.Variable(location: no_span, name: "True"),
            ),
          ))
        False -> Error("with_gate_layout is for a brand")
      }
    _, "with_argon2" ->
      multi(state, step, module, depth, [
        #("memory_kib", "memory_kib"),
        #("iterations", "iterations"),
        #("parallelism", "parallelism"),
      ])
    _, "with_lockout" ->
      multi(state, step, module, depth, [
        #("failures", "lock_failures"),
        #("seconds", "lock_seconds"),
      ])
    _, "with_length" ->
      multi(state, step, module, depth, [
        #("min", "min_length"),
        #("max", "max_length"),
      ])
    _, "with_hide_links" -> set("hide_links", "")
    _, name ->
      case builder_table.step(name) {
        Some(table_step) -> set(table_step.field, table_step.wrap)
        None -> Error("unknown builder step: " <> name)
      }
  }
}

fn multi(
  state: #(String, Fields),
  step: BuilderStep,
  module: glance.Module,
  depth: Int,
  mapping: List(#(String, String)),
) -> Result(#(String, Fields), String) {
  let #(variant, fields) = state
  use updated <- result.try(
    list.try_fold(
      list.index_map(mapping, fn(pair, index) { #(pair, index) }),
      fields,
      fn(acc, item) {
        let #(#(label, field), index) = item
        case arg_value(step.args, label, index) {
          Some(value) ->
            normalize(module, value, depth)
            |> result.map(fn(v) { set_field(acc, field, v) })
          None -> Error(step.name <> " is missing `" <> label <> "`")
        }
      },
    ),
  )
  Ok(#(variant, updated))
}

/// Text override step: accumulates `with_text(key, value)`, `with_<key>(value)`, and `with_reasons([..])` into `overrides`.
fn text_step(
  module: glance.Module,
  fields: Fields,
  name: String,
  step: BuilderStep,
  depth: Int,
) -> Result(#(String, Fields), String) {
  use #(key, value_expr) <- result.try(case name, step.args {
    "with_text", [first, second] ->
      case field_item(first) {
        glance.String(value: key, ..) -> Ok(#(key, field_item(second)))
        _ -> Error("with_text needs a literal key")
      }
    "with_text", _ -> Error("with_text takes a key and a value")
    _, [only] ->
      case string.starts_with(name, "with_") {
        True -> Ok(#(string.drop_start(name, 5), field_item(only)))
        False -> Error("unknown text builder: " <> name)
      }
    _, _ -> Error("a text builder takes one argument: " <> name)
  })
  use value <- result.try(normalize(module, value_expr, depth))
  let pair = glance.Tuple(location: no_span, elements: [string_of(key), value])
  let overrides = case list.key_find(fields, "overrides") {
    Ok(glance.List(elements: elements, ..)) -> elements
    _ -> []
  }
  let kept =
    list.filter(overrides, fn(existing) {
      case existing {
        glance.Tuple(elements: [glance.String(value: k, ..), ..], ..) ->
          k != key
        _ -> True
      }
    })
  Ok(#(
    "Texts",
    set_field(
      fields,
      "overrides",
      glance.List(
        location: no_span,
        elements: list.append(kept, [pair]),
        rest: None,
      ),
    ),
  ))
}

/// Extracts the expression from a call argument field (dropping any label).
pub fn field_item(field: glance.Field(glance.Expression)) -> glance.Expression {
  case field {
    glance.LabelledField(item: item, ..) -> item
    glance.UnlabelledField(item: item) -> item
    glance.ShorthandField(label: l, location: loc) ->
      glance.Variable(location: loc, name: l)
  }
}

/// Rebuilds the constructor expression, converting builder-level shapes (`Frame.style`,
/// `Declaration.consent`, `Brand` gate layout) back into the reader's constructor shapes.
fn finalize(
  variant: String,
  fields: Fields,
) -> Result(glance.Expression, String) {
  let build = fn(variant: String, fields: Fields) {
    glance.Call(
      location: no_span,
      function: glance.Variable(location: no_span, name: variant),
      arguments: list.map(fields, fn(pair) {
        glance.LabelledField(
          label: pair.0,
          label_location: no_span,
          item: pair.1,
        )
      }),
    )
  }
  let without = fn(fields: Fields, label: String) {
    list.filter(fields, fn(pair) { pair.0 != label })
  }
  case variant {
    "Frame" ->
      case list.key_find(fields, "style") {
        Ok(glance.List(elements: [], ..)) ->
          Ok(build("Frame", without(fields, "style")))
        _ -> Ok(build("StyledFrame", fields))
      }
    "Declaration" ->
      case list.key_find(fields, "consent") {
        Ok(glance.Call(
          function: glance.Variable(name: "Some", ..),
          arguments: [glance.UnlabelledField(item: consent)],
          ..,
        )) ->
          Ok(build(
            "ConsentDeclaration",
            list.map(without(fields, "consent"), fn(pair) { pair })
              |> list.append([#("consent", consent)]),
          ))
        _ -> Ok(build("Declaration", without(fields, "consent")))
      }
    "Brand" -> {
      let gate_layout = case list.key_find(fields, "gate_layout") {
        Ok(glance.Variable(name: "True", ..)) -> True
        _ -> False
      }
      let css_none = case list.key_find(fields, "css") {
        Ok(glance.Variable(name: "None", ..)) -> True
        _ -> False
      }
      let plain = without(without(fields, "gate_layout"), "css")
      case gate_layout, css_none {
        True, _ ->
          Ok(build(
            "GateBrand",
            list.append(plain, [
              #(
                "css",
                list.key_find(fields, "css")
                  |> result.unwrap(glance.Variable(
                    location: no_span,
                    name: "None",
                  )),
              ),
            ]),
          ))
        False, True -> Ok(build("Brand", plain))
        False, False ->
          Error("with_custom_css needs with_gate_layout on the brand")
      }
    }
    "Texts" -> Ok(build("Texts", fields))
    other -> Ok(build(other, fields))
  }
}
