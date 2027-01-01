//// Service root / actor / step-container emitter (`src/gen/root/<service>.gleam`).
//// The root type is derived from the allow module's entity and the `Args` key / `path_key` types.
//// When there is a single subject, `Actor` is that type directly; when there are multiple subjects
//// or only `Anyone`, `pub type Actor = allow.Actor` (variants live in `gen/allow/<m>` via `emit/allow`).

import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import yumemi_gen/internal/emit/hash
import yumemi_gen/internal/emit/types.{type File, File}
import yumemi_gen/internal/model.{
  type App, type Entity, type Service, type Subject,
}
import yumemi_gen/internal/stop

pub fn emit(app: App, hashes: hash.Hashes) -> List(File) {
  list.map(app.services, fn(service) {
    File(
      path: "src/gen/root/" <> service.module <> ".gleam",
      text: text(app, service, hash.service(hashes, service.module)),
    )
  })
}

pub fn notes(app: App) -> List(stop.Note) {
  list.filter_map(app.services, fn(service) {
    // Services with an explicit root in `server.roots` intentionally differ from the module prefix.
    case shape_of(app, service) {
      Some(_) -> Error(Nil)
      None -> name_note(app, service)
    }
  })
}

fn name_note(app: App, service: Service) -> Result(stop.Note, Nil) {
  {
    case root_for(app, service) {
      Some(root) ->
        case module_prefix(service.module) == root.module {
          True -> Error(Nil)
          False ->
            Ok(stop.Note(
              class: stop.Warning,
              text: "service."
                <> service.module
                <> ": the module name before `_` differs from the root Entity: "
                <> root.module,
            ))
        }
      None -> Error(Nil)
    }
  }
}

pub fn root_for(app: App, service: Service) -> Option(Entity) {
  case shape_of(app, service) {
    Some(model.Rootless(..)) -> None
    Some(model.RootOf(entity: module, ..)) ->
      model_entity_by_module(app.entities, module)
    Some(model.OwnRoot(..)) ->
      case service.allow_module {
        Some(path) -> model_entity_by_module(app.entities, last_segment(path))
        None -> None
      }
    _ -> derived_root(app, service)
  }
}

/// Root used when deriving endpoint paths. Services whose root is the subject's own row (`OwnRoot`) have no key in the path.
pub fn path_root(app: App, service: Service) -> Option(Entity) {
  case shape_of(app, service) {
    Some(model.OwnRoot(..)) -> derived_root(app, service)
    _ -> root_for(app, service)
  }
}

/// Returns the `server.roots` entry that determines the root entity (`Rootless` / `OwnRoot` / `RootOf`).
pub fn shape_of(app: App, service: Service) -> Option(model.RootShape) {
  list.find(app.server.roots, fn(shape) {
    shape.service == service.module
    && case shape {
      model.Rootless(..) | model.OwnRoot(..) | model.RootOf(..) -> True
      _ -> False
    }
  })
  |> option.from_result
}

/// Whether `version` is carried on `Root` (`WithVersion`).
pub fn with_version(app: App, service: Service) -> Bool {
  list.any(app.server.roots, fn(shape) {
    case shape {
      model.WithVersion(service: name) -> name == service.module
      _ -> False
    }
  })
}

/// Entry-level values carried on `Root` (`Carried`).
pub fn carried(app: App, service: Service) -> List(#(String, String, String)) {
  list.filter_map(app.server.roots, fn(shape) {
    case shape {
      model.Carried(service: name, name: field, type_: type_, import_: path)
        if name == service.module
      -> Ok(#(field, type_, path))
      _ -> Error(Nil)
    }
  })
}

fn derived_root(app: App, service: Service) -> Option(Entity) {
  case service.allow_module {
    None -> None
    Some(path) -> {
      let module = last_segment(path)
      case model_entity_by_module(app.entities, module) {
        None -> None
        Some(entity) ->
          case key_matches(entity, service) {
            True -> Some(entity)
            False -> None
          }
      }
    }
  }
}

fn key_matches(entity: Entity, service: Service) -> Bool {
  let shapes =
    list.append(
      option_shapes(entity.key_type),
      option_shapes(entity.path_key_type),
    )
  list.any(service.args, fn(arg) {
    list.any(shapes, fn(shape) { arg.type_ == shape })
  })
}

fn option_shapes(shape: Option(model.TypeShape)) -> List(model.TypeShape) {
  case shape {
    None -> []
    Some(value) -> flatten_shape(value)
  }
}

fn flatten_shape(shape: model.TypeShape) -> List(model.TypeShape) {
  case shape {
    model.TupleShape(items) -> list.flat_map(items, flatten_shape)
    _ -> [shape]
  }
}

fn model_entity_by_module(
  entities: List(Entity),
  module: String,
) -> Option(Entity) {
  case list.find(entities, fn(entity) { entity.module == module }) {
    Ok(entity) -> Some(entity)
    Error(_) -> None
  }
}

type ActorPlan {
  Direct(type_: String, imports: List(String))
  /// Multiple subjects or `Anyone` only: reuse `allow.Actor` instead of emitting a root-local variant type.
  Sum
}

fn actor_plan(subjects: List(Subject)) -> ActorPlan {
  case list.unique(subjects) {
    [model.SubjectEntity(module: module, type_name: type_name)] ->
      Direct(type_: module <> "." <> type_name, imports: ["entity/" <> module])
    [model.SubjectParty] -> Direct(type_: "allow.PartyActor", imports: [])
    [model.SubjectSystem] -> Direct(type_: "allow.SystemActor", imports: [])
    _ -> Sum
  }
}

/// Whether the root's `Actor` is an alias of `allow.Actor`. Used by `emit/allow` to collect actor variants.
pub fn actor_is_sum(subjects: List(Subject)) -> Bool {
  actor_plan(subjects) == Sum
}

/// Returns whether the `X` in an allow clause's `who` (`As<X>`) is the allow entity itself (subject row == allow row).
/// Skipping read filtering when all clauses are `Self` (`emit/sql`) and entry phase gates (`emit/http` `phaseGates`)
/// apply only in this case: when `X` is a different entity, `Self` binds read rows to the subject rather than gating by the subject's phase.
pub fn who_is_allow_entity(app: App, service: Service, who: String) -> Bool {
  let name = last_segment(string.replace(who, ".", "/"))
  case service.allow_module, string.starts_with(name, "As") {
    Some(path), True ->
      case model_entity_by_module(app.entities, last_segment(path)) {
        Some(entity) -> entity.name == string.drop_start(name, 2)
        None -> False
      }
    _, _ -> False
  }
}

/// Path of the allow module imported by the root. Services without an explicit allow import default to the prefix before `_`.
pub fn allow_path(service: Service) -> String {
  case service.allow_module {
    Some(path) -> path
    None -> "gen/allow/" <> module_prefix(service.module)
  }
}

fn actor_argument(plan: ActorPlan) -> String {
  case plan {
    Direct(type_: type_, ..) -> type_
    Sum -> "Actor"
  }
}

fn actor_declaration(plan: ActorPlan) -> String {
  case plan {
    Direct(..) -> ""
    Sum -> "pub type Actor =\n  allow.Actor\n\n"
  }
}

fn actor_imports(plan: ActorPlan) -> List(String) {
  case plan {
    Direct(imports: imports, ..) -> imports
    Sum -> []
  }
}

fn text(app: App, service: Service, input_hash: String) -> String {
  let plan = actor_plan(service.subjects)
  let allow_path = allow_path(service)
  let base_imports = [
    "yumemi/step",
    "yumemi/time.{type Datetime}",
    allow_path <> " as allow",
  ]
  let imports = case root_for(app, service) {
    Some(root) -> [
      "entity/" <> root.module,
      ..list.append(base_imports, actor_imports(plan))
    ]
    None -> list.append(base_imports, actor_imports(plan))
  }
  let extras = carried(app, service)
  let option_import = case
    list.any(extras, fn(extra) { string.contains(extra.1, "Option(") })
  {
    True -> ["gleam/option.{type Option}"]
    False -> []
  }
  let imports =
    list.flatten([
      imports,
      list.map(extras, fn(extra) { extra.2 }),
      option_import,
    ])
    |> list.unique
    |> list.sort(string.compare)
  let root = root_for(app, service)
  string.concat([
    "//// GENERATED from service.",
    service.module,
    " [sha256:",
    input_hash,
    "] — do not edit\n\n",
    list.map(imports, fn(path) { "import " <> path })
      |> string.join("\n"),
    "\n\n",
    actor_declaration(plan),
    root_declaration(root, with_version(app, service), extras),
    "pub type Service(args, out, err) {\n",
    "  Service(\n",
    "    allow: List(allow.Clause),\n",
    "    logic: fn(",
    actor_argument(plan),
    ", Root, args) -> step.Step(out, err, step.Start),\n",
    "  )\n",
    "}\n",
  ])
}

fn root_declaration(
  root: Option(Entity),
  version: Bool,
  extras: List(#(String, String, String)),
) -> String {
  let extra_fields =
    list.map(extras, fn(extra) { "    " <> extra.0 <> ": " <> extra.1 <> "," })
  case root, extra_fields {
    None, [] -> "pub type Root {\n  Root(at: Datetime, seed: String)\n}\n\n"
    None, _ ->
      string.concat([
        "pub type Root {\n",
        "  Root(\n",
        string.join(extra_fields, "\n"),
        "\n    at: Datetime,\n",
        "    seed: String,\n",
        "  )\n",
        "}\n\n",
      ])
    Some(entity), _ -> {
      let phase_fields = case entity.phases {
        [] -> []
        _ -> ["    phase: " <> entity.module <> ".Phase,"]
      }
      let phase_fields = case version {
        True -> list.append(phase_fields, ["    version: Int,"])
        False -> phase_fields
      }
      let phase_fields = list.append(phase_fields, extra_fields)
      let fields = [
        "    "
          <> entity.module
          <> ": "
          <> entity.module
          <> "."
          <> entity.type_name
          <> ",",
        ..phase_fields
      ]
      string.concat([
        "pub type Root {\n",
        "  Root(\n",
        string.join(fields, "\n"),
        "\n    at: Datetime,\n",
        "    seed: String,\n",
        "  )\n",
        "}\n\n",
      ])
    }
  }
}

fn module_prefix(module: String) -> String {
  case list.first(string.split(module, "_")) {
    Ok(prefix) -> prefix
    Error(_) -> module
  }
}

fn last_segment(path: String) -> String {
  case list.last(string.split(path, "/")) {
    Ok(segment) -> segment
    Error(_) -> path
  }
}
