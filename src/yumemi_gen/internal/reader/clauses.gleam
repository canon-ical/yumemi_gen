//// Reads `allow` clauses (`who` / `at` / `owner`) from Service modules.
//// Used only by `emit/sql` to embed allow clauses into generated reads, separate from
//// Actor and `gen/allow` code generation.
////
//// Clauses take the form `allow.Clause(who: .., at: .., owner: ..)` or a `who`-only shorthand
//// (`allow.Anyone` = `at: AnyPhase, owner: NoOwner`). Only capitalised constructors
//// (`Anyone` / `allow.AsMuse`) and references to the `allow` import alias (`allow.staff`,
//// clauses from `gen/allow/*`) are accepted as shorthands. Constant references (`published_only`,
//// `other.clauses`), function calls, spreads, and non-List `allow:` values are preserved as
//// `UnreadClause` rather than discarded — silently treating them as unrestricted would drop
//// allow checks from SQL — so emission can fail with exit 4 naming the offending clause.

import glance
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import yumemi_gen/internal/glance_util as g
import yumemi_gen/internal/model
import yumemi_gen/internal/source.{type Unit}

/// Maps Service module name -> allow clauses. Services without a `service` constant or
/// whose `allow` is not a List are omitted (that check belongs to `subjects_of` in `reader.gleam`).
pub fn read(units: List(Unit)) -> List(#(String, List(model.Clause))) {
  units
  |> list.filter(fn(unit) { string.starts_with(unit.path, "service/") })
  |> list.filter_map(fn(unit) {
    let module = g.in_order(unit.module)
    case g.find_constant(module, "service") {
      None -> Error(Nil)
      Some(service) ->
        case g.labelled(service.value, "allow") {
          Some(glance.List(elements: elements, rest: None, ..)) ->
            Ok(#(last_segment(unit.path), list.map(elements, clause)))
          Some(glance.List(elements: elements, rest: Some(_), ..)) ->
            Ok(#(
              last_segment(unit.path),
              list.append(list.map(elements, clause), [
                model.UnreadClause("a spread (..) in allow"),
              ]),
            ))
          Some(_) ->
            Ok(
              #(last_segment(unit.path), [
                model.UnreadClause("allow is not a List literal"),
              ]),
            )
          None -> Error(Nil)
        }
    }
  })
}

fn last_segment(path: String) -> String {
  case list.last(string.split(path, "/")) {
    Ok(segment) -> segment
    Error(_) -> path
  }
}

fn clause(expression: glance.Expression) -> model.Clause {
  case g.ctor_name(expression) {
    Some("Clause") ->
      case
        g.labelled(expression, "who") |> option.then(g.ctor_name),
        g.labelled(expression, "at"),
        g.labelled(expression, "owner") |> option.then(g.ctor_name)
      {
        Some(who), Some(at), Some(owner) ->
          model.Clause(who: who, at: at_of(at), owner: owner)
        _, _, _ -> model.UnreadClause("who / at / owner of allow.Clause")
      }
    Some(name) ->
      case shorthand(expression) {
        True -> model.Clause(who: name, at: model.AnyPhaseAt, owner: "NoOwner")
        False -> model.UnreadClause("the allow clause " <> name)
      }
    None -> model.UnreadClause("the allow clause")
  }
}

/// Whether an expression may be read as a `who`-only shorthand: a capitalised constructor
/// (qualified or not) or a clause reference on the `allow` import alias (matching `allow_module_of`).
fn shorthand(expression: glance.Expression) -> Bool {
  case expression {
    glance.Variable(name: name, ..) -> capitalised(name)
    glance.FieldAccess(container: glance.Variable(name: "allow", ..), ..) ->
      True
    glance.FieldAccess(label: label, ..) -> capitalised(label)
    _ -> False
  }
}

fn capitalised(name: String) -> Bool {
  case string.first(name) {
    Ok(head) -> string.uppercase(head) == head && string.lowercase(head) != head
    Error(_) -> False
  }
}

fn at_of(expression: glance.Expression) -> model.ClauseAt {
  case g.ctor_name(expression) {
    Some("AnyPhase") -> model.AnyPhaseAt
    Some("Only") ->
      case g.args(expression) {
        [glance.List(elements: elements, rest: None, ..)] -> {
          let names =
            list.filter_map(elements, fn(item) {
              g.ctor_name(item) |> option.to_result(Nil)
            })
          case list.length(names) == list.length(elements) {
            True -> model.OnlyAt(names)
            False -> model.UnreadAt("the phases of Only")
          }
        }
        _ -> model.UnreadAt("the argument of Only")
      }
    Some(name) -> model.UnreadAt(name)
    None -> model.UnreadAt("at")
  }
}
