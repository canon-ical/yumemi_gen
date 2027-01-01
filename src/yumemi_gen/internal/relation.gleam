//// Rules for resolving `join:` and `with:` items into arrows. Shared by the SQL layer
//// (`emit/sql`) and the typing layer (`emit/typing` and `Arrow` in `gen/query.gleam`)
//// so both layers agree on the exact same set of arrows.
////
//// Reverse arrow names for `with:` follow `<Parent>To<plural short child name>`
//// (e.g. `RosterToPhotos` for the reverse of `RosterPhoto.roster`,
//// `LinkImportToCandidates` for the reverse of `LinkImportCandidate.link_import`).
//// If the child name starts with the parent name, that prefix is stripped to form the short name.
//// Names that do not match this pattern are not resolved.

import gleam/list
import gleam/option.{None, Some}
import gleam/string
import yumemi_gen/internal/model.{type App, type Arrow, type Entity}
import yumemi_gen/internal/naming
import yumemi_gen/internal/stop

/// Reason resolution failed. `class` maps directly to `stop`'s exit code table.
pub type Miss {
  Miss(class: stop.Class, text: String)
}

/// Resolves a `join:` item to a forward arrow pointing to a single row (`Multi` lives in a join table and has no column).
pub fn join_arrow(app: App, name: String) -> Result(Arrow, Miss) {
  case model.arrow_by_name(app.arrows, name) {
    Some(arrow) ->
      case arrow.kind {
        model.Multi ->
          Error(Miss(
            stop.Conflict,
            "the join arrow is Multi (it has no column): " <> name,
          ))
        _ -> Ok(arrow)
      }
    None ->
      case model.arrow_by_name(app.reverse_arrows, name) {
        Some(_) ->
          Error(Miss(
            stop.Conflict,
            "join cannot take a reverse arrow (use with): " <> name,
          ))
        None -> Error(Miss(stop.Conflict, "no such arrow: " <> name))
      }
  }
}

/// Resolves a `with:` item as the reverse of a `Held` relation owned by `from`, returning the parent -> child arrow.
pub fn with_arrow(
  entities: List(Entity),
  arrows: List(Arrow),
  from: Entity,
  name: String,
) -> Result(Arrow, Miss) {
  case model.arrow_by_name(arrows, name) {
    Some(arrow) if arrow.from_entity == from.name ->
      Error(Miss(
        stop.NotImplemented,
        "with does not take a forward arrow yet: " <> name,
      ))
    _ -> reverse(entities, arrows, from, name)
  }
}

fn reverse(
  entities: List(Entity),
  arrows: List(Arrow),
  from: Entity,
  name: String,
) -> Result(Arrow, Miss) {
  let named =
    arrows
    |> list.filter(fn(arrow) { arrow.target_entity == from.name })
    |> list.filter_map(fn(arrow) {
      case model.entity_by_name(entities, arrow.from_entity) {
        Some(child) ->
          case name_matches(name, from, child) {
            True -> Ok(#(child, arrow))
            False -> Error(Nil)
          }
        None -> Error(Nil)
      }
    })
  case named {
    [#(child, arrow)] ->
      case arrow.kind {
        model.Held ->
          Ok(model.Arrow(
            name: name,
            from_entity: from.name,
            prop: arrow.prop,
            target_entity: child.name,
            kind: model.Held,
            optional: False,
          ))
        model.Has | model.Link | model.Multi ->
          Error(Miss(
            stop.NotImplemented,
            "with takes a reverse arrow only for a Held relation: " <> name,
          ))
      }
    [] ->
      Error(Miss(
        stop.Conflict,
        "no such reverse arrow for with: "
          <> name
          <> " — name it "
          <> from.name
          <> "To<plural of the child's short name>",
      ))
    _ ->
      Error(Miss(
        stop.Conflict,
        "more than one reverse arrow for with: " <> name,
      ))
  }
}

/// Reverse-arrow naming rule: strip the `from` prefix from the child name when present, pluralise, and compare.
pub fn name_matches(name: String, from: Entity, child: Entity) -> Bool {
  let prefix = from.name <> "To"
  case string.starts_with(name, prefix) {
    False -> False
    True -> {
      let requested = string.drop_start(name, string.length(prefix))
      let short = case string.starts_with(child.name, from.name) {
        True -> string.drop_start(child.name, string.length(from.name))
        False -> child.name
      }
      requested == plural(short)
    }
  }
}

fn plural(word: String) -> String {
  case string.ends_with(word, "y") {
    True -> string.drop_end(word, 1) <> "ies"
    False ->
      case
        string.ends_with(word, "s")
        || string.ends_with(word, "x")
        || string.ends_with(word, "ch")
        || string.ends_with(word, "sh")
      {
        True -> word <> "es"
        False -> word <> "s"
      }
  }
}

/// Output field name for a row (used for SQL `AS` and typing tuple descriptions). `RosterToPhotos` -> `photos`.
pub fn with_output(from: Entity, name: String) -> String {
  let prefix = from.name <> "To"
  case string.starts_with(name, prefix) {
    True -> naming.snake(string.drop_start(name, string.length(prefix)))
    False -> naming.snake(name)
  }
}

/// Resolved reverse arrows referenced in `with:`, emitted as `Arrow` variants in `gen/query.gleam`.
/// Ordered by parent entity order, then alphabetically within each parent.
pub fn reverse_arrows(
  entities: List(Entity),
  arrows: List(Arrow),
  services: List(model.Service),
) -> List(Arrow) {
  let found =
    list.flat_map(services, fn(service) {
      list.flat_map(service.queries, fn(query) {
        case model.entity_by_name(entities, query.select.from) {
          None -> []
          Some(from) ->
            list.filter_map(query.select.with, fn(name) {
              with_arrow(entities, arrows, from, name)
            })
        }
      })
    })
  list.flat_map(entities, fn(entity) {
    found
    |> list.filter(fn(arrow) { arrow.from_entity == entity.name })
    |> list.map(fn(arrow) { arrow.name })
    |> list.unique
    |> list.sort(string.compare)
    |> list.filter_map(fn(name) {
      list.find(found, fn(arrow) { arrow.name == name })
    })
  })
}
