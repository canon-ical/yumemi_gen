//// Typed read emitter (`src/gen/reads/<service>.gleam`): one typed function per named query value.
//// Services with a root entity also receive read functions for arrows leaving that root.

import gleam/list
import gleam/option.{None, Some}
import gleam/string
import yumemi_gen/internal/digest
import yumemi_gen/internal/emit/hash
import yumemi_gen/internal/emit/manual_verb
import yumemi_gen/internal/emit/render.{type Style, Style}
import yumemi_gen/internal/emit/root
import yumemi_gen/internal/emit/typed_read
import yumemi_gen/internal/emit/types.{type File, File}
import yumemi_gen/internal/emit/typing
import yumemi_gen/internal/model
import yumemi_gen/internal/naming

pub fn emit(app: model.App, hashes: hash.Hashes) -> List(File) {
  app.services
  |> list.filter(fn(service) {
    service.queries != []
    || root_arrows(app, service) != []
    || manual_reads(app, service) != []
  })
  |> list.map(fn(service) {
    // For services with typed `Read` declarations, include those rows in the header hash so declaration changes invalidate it.
    let typed = typed_read.mouth_reads(app, service.module)
    let input_hash = case typed {
      [] -> hash.service(hashes, service.module)
      _ ->
        digest.short(
          hash.service(hashes, service.module)
          <> "\n"
          <> typed_read.hash_rows(list.map(typed, fn(item) { item.0 })),
        )
    }
    let file = one(app, service, input_hash)
    case manual_reads(app, service) {
      [] -> file
      manual -> with_manual(file, service, manual, typed != [])
    }
  })
}

/// Handwritten SQL reads from `server.reads` for a service. Typed `Read` entries returning an
/// entity, app record, or value type share the same call shape and are appended without a hook
/// (row decoding comes from the runtime table's `out`).
pub fn manual_reads(
  app: model.App,
  service: model.Service,
) -> List(model.ManualRead) {
  list.append(
    list.filter(app.server.reads, fn(read) { read.service == service.module }),
    list.map(typed_read.mouth_reads(app, service.module), fn(item) {
      let #(read, maybe) = item
      // Insert `Option` import when the return type uses `Option(...)` (matching arg type imports).
      let option = case maybe {
        True -> ["gleam/option.{type Option}"]
        False -> []
      }
      let slots =
        list.map(read.args, fn(arg) {
          case manual_verb.slot_of(app, arg.0, arg.1) {
            Ok(manual_verb.Arg(gleam: gleam, imports: imports, ..)) -> #(
              #(arg.0, gleam),
              imports,
            )
            _ -> #(arg, [])
          }
        })
      model.ManualRead(
        service: read.service,
        query: read.query,
        args: list.map(slots, fn(slot) { slot.0 }),
        returns: read.returns,
        imports: list.flatten([
          read.imports,
          option,
          list.flat_map(slots, fn(slot) {
            list.map(slot.1, fn(pair) { pair.0 <> ".{type " <> pair.1 <> "}" })
          }),
        ]),
        hook: "",
      )
    }),
  )
}

/// Emits functions for handwritten SQL reads. Types use the declared spelling and row decoding
/// is passed to the hook by the runtime. When `merge` is true (services with typed `Read`s),
/// imports are merged per module so generated imports and declared `imports` do not duplicate.
/// Even without `merge`, duplicate identical imports are merged to avoid build failures;
/// distinct aliases for the same module are left separate.
fn with_manual(
  file: File,
  service: model.Service,
  manual: List(model.ManualRead),
  merge: Bool,
) -> File {
  let wanted =
    list.flatten([
      [
        "yumemi/io.{type Context, type Promise}",
        "yumemi/step.{type Step}",
      ],
      list.flat_map(manual, fn(read) { read.imports }),
    ])
    |> list.unique
  let present = fn(line) {
    string.contains(file.text, "\nimport " <> line <> "\n")
  }
  let imports =
    wanted
    |> list.filter(fn(line) { !present(line) })
    |> list.map(fn(line) { "import " <> line <> "\n" })
    |> string.concat
  let port = case string.contains(file.text, "fn query(ctx: Context") {
    True -> ""
    False ->
      "\n@external(javascript, \"../operations_ffi.mjs\", \"read_of\")\n"
      <> "fn query(ctx: Context, owner: String, name: String, input: a) -> Promise(b)\n"
  }
  let functions =
    manual
    |> list.map(fn(read) {
      let input = case read.args {
        [single] -> single.0
        many ->
          "#(" <> string.join(list.map(many, fn(arg) { arg.0 }), ", ") <> ")"
      }
      "\npub fn "
      <> read.query
      <> "(\n"
      <> string.concat(
        list.map(read.args, fn(arg) {
          "  " <> arg.0 <> " " <> arg.0 <> ": " <> arg.1 <> ",\n"
        }),
      )
      <> "  then then: fn("
      <> read.returns
      <> ") -> Step(out, err, state),\n) -> Step(out, err, state) {\n  step.read(fn(ctx) { query(ctx, \""
      <> read.service
      <> "\", \""
      <> read.query
      <> "\", "
      <> input
      <> ") }, then)\n}\n"
    })
    |> string.concat
  // Append declared imports after the header's import block, then the FFI stub, then the read functions.
  let #(head, rest) = case string.split_once(file.text, "\n") {
    Ok(pair) -> pair
    Error(_) -> #(file.text, "")
  }
  let head = case string.contains(head, "manual") {
    True -> head
    False ->
      string.replace(
        head,
        " [sha256:",
        " + server.reads(" <> service.module <> ") [sha256:",
      )
  }
  let lines = string.split(string.trim_start(rest), "\n")
  let import_lines =
    list.take_while(lines, fn(line) {
      string.starts_with(line, "import ") || string.trim(line) == ""
    })
  let body =
    list.drop(lines, list.length(import_lines))
    |> string.join("\n")
  let import_block =
    list.filter(import_lines, fn(line) { string.trim(line) != "" })
    |> list.map(fn(line) { line <> "\n" })
    |> string.concat
  let all_lines =
    string.split(import_block <> imports, "\n")
    |> list.filter(fn(line) { line != "" })
  let #(import_block, imports) = case merge || twice(all_lines) {
    False -> #(import_block, imports)
    True -> #(
      string.split(import_block <> imports, "\n")
        |> list.filter(fn(line) { line != "" })
        |> merged
        |> list.map(fn(line) { line <> "\n" })
        |> string.concat,
      "",
    )
  }
  File(
    ..file,
    text: head
      <> "\n\n"
      <> import_block
      <> imports
      <> port
      <> "\n"
      <> body
      <> functions,
  )
}

/// Returns whether two or more import lines import the same module under the same binding name.
fn twice(lines: List(String)) -> Bool {
  merged(lines) |> list.length < list.length(lines)
}

/// Merges `import <module>[.{...}][ as <name>]` lines per `(module, alias)` using `typed_read.merge_imports`.
fn merged(lines: List(String)) -> List(String) {
  lines
  |> list.map(fn(line) { string.drop_start(line, string.length("import ")) })
  |> typed_read.merge_imports
  |> list.map(fn(line) { "import " <> line })
}

fn one(app: model.App, service: model.Service, input_hash: String) -> File {
  let outs = list.map(service.queries, fn(query) { typing.out(app, query) })
  let picked =
    list.flat_map(service.queries, fn(query) {
      case query.select.columns {
        Some(_) ->
          list.flatten([
            list.map(typing.picked_fields(app, query), fn(pair) { pair.1 }),
            list.flat_map(typing.child_records(app, query), fn(record) {
              list.map(record.1, fn(pair) { pair.1 })
            }),
          ])
        None -> []
      }
    })
  let arrows = root_arrows(app, service)
  let arrow_outs = list.map(arrows, arrow_out(app, _))
  let params =
    list.flat_map(service.queries, fn(query) {
      typing.params(app, query.select)
    })
  // Entity modules appearing in return types are qualified; modules used only in `Key` or params are unqualified.
  // Picked record fields count as return types as well.
  let qualified =
    list.flatten([outs, picked, arrow_outs])
    |> list.flat_map(typing.entity_modules)
    |> list.unique
  let style = Style(qualified: qualified, aliases: [])
  let all_types =
    list.flatten([
      outs,
      picked,
      arrow_outs,
      list.map(params, fn(param) { param.ty }),
    ])
  let extra =
    list.append(
      [
        #("yumemi/step", ["Step"]),
        #("gen/root/" <> service.module, ["Root"]),
      ],
      case service.queries != [], arrows != [] {
        True, _ | _, True -> [#("yumemi/io", ["Context", "Promise"])]
        False, False -> []
      },
    )
  // Arrow reads extract keys from relation values (`er.of` / `er.of_held` / `er.of_multi`),
  // mapping via `option.map` for optional relations and `list.map` for multi relations.
  let extra = case arrows {
    [] -> extra
    _ ->
      list.append(extra, [
        #("yumemi/er", []),
        ..list.append(
          case list.any(arrows, fn(arrow) { arrow_shape(arrow) == Optional }) {
            True -> [#("gleam/option", [])]
            False -> []
          },
          case list.any(arrows, fn(arrow) { arrow_shape(arrow) == Many }) {
            True -> [#("gleam/list", [])]
            False -> []
          },
        )
      ])
  }
  let imports = render.imports(style, all_types, extra)
  let root_module = case root.root_for(app, service) {
    Some(entity) -> entity.module
    None -> ""
  }
  let body =
    list.append(
      list.map(service.queries, fn(query) {
        picked_record(app, style, query)
        <> function(app, style, service.module, query)
      }),
      list.map(arrows, arrow_function(
        app,
        style,
        service.module,
        root_module,
        _,
      )),
    )
    |> string.join("\n")
  File(
    path: "src/gen/reads/" <> service.module <> ".gleam",
    text: string.concat([
      header(service, input_hash),
      "\n",
      imports,
      "\n\n",
      case service.queries {
        [] -> ""
        _ ->
          "@external(javascript, \"../operations_ffi.mjs\", \"read_of\")\n"
          <> "fn query(ctx: Context, owner: String, name: String, input: a) -> Promise(b)\n"
      },
      "\n",
      "\n",
      body,
    ]),
  )
}

fn header(service: model.Service, input_hash: String) -> String {
  let stamp = " [sha256:" <> input_hash <> "] — do not edit\n"
  case service.queries {
    [single] ->
      "//// GENERATED from service."
      <> service.module
      <> "."
      <> single.name
      <> stamp
    _ -> "//// GENERATED from service." <> service.module <> stamp
  }
}

pub fn root_arrows(
  app: model.App,
  service: model.Service,
) -> List(model.Arrow) {
  case root.root_for(app, service) {
    None -> []
    Some(entity) ->
      list.filter(app.arrows, fn(arrow) { arrow.from_entity == entity.name })
  }
}

fn arrow_out(app: model.App, arrow: model.Arrow) -> typing.Ty {
  let base = case model.entity_by_name(app.entities, arrow.target_entity) {
    Some(entity) ->
      typing.TyRef(
        module: Some("entity/" <> entity.module),
        name: entity.type_name,
      )
    None -> typing.TyRef(module: None, name: arrow.target_entity)
  }
  case arrow.kind {
    model.Multi -> typing.list_of(base)
    model.Link -> typing.option(base)
    _ ->
      case arrow.optional {
        True -> typing.option(base)
        False -> base
      }
  }
}

/// Cardinality shape of an arrow's output (matches `arrow_out`: `Multi -> List`, `Link`/`Option -> Option`).
pub type Shape {
  One
  Optional
  Many
}

pub fn arrow_shape(arrow: model.Arrow) -> Shape {
  case arrow.kind {
    model.Multi -> Many
    model.Link -> Optional
    _ ->
      case arrow.optional {
        True -> Optional
        False -> One
      }
  }
}

/// Generated SQL name (`db/queries/<service>/<query>.sql`, runtime key `<service>/<query>`).
pub fn arrow_query(arrow: model.Arrow) -> String {
  "to_" <> naming.snake(arrow.prop)
}

/// Expression extracting key string(s) from a typed root relation field.
fn key_expression(root_module: String, arrow: model.Arrow) -> String {
  let value = "it." <> root_module <> "." <> arrow.prop
  let of = case arrow.kind {
    model.Has -> "er.of"
    model.Held -> "er.of_held"
    _ -> "er.of"
  }
  case arrow_shape(arrow) {
    One -> "er.to_string(" <> of <> "(" <> value <> "))"
    Optional ->
      case arrow.kind {
        // `Link(e)` is directly `Option(Key(e))`.
        model.Link -> "option.map(" <> value <> ", er.to_string)"
        _ ->
          "option.map("
          <> value
          <> ", fn(held) { er.to_string("
          <> of
          <> "(held)) })"
      }
    Many -> "list.map(er.of_multi(" <> value <> "), er.to_string)"
  }
}

fn arrow_function(
  app: model.App,
  style: Style,
  service: String,
  root_module: String,
  arrow: model.Arrow,
) -> String {
  let out = arrow_out(app, arrow)
  let target_module = case
    model.entity_by_name(app.entities, arrow.target_entity)
  {
    Some(entity) -> entity.module
    None -> naming.snake(arrow.target_entity)
  }
  let read = case arrow_shape(arrow) {
    One -> "io.relation_one"
    Optional -> "io.relation_option"
    Many -> "io.relation_many"
  }
  let name = "to_" <> naming.snake(arrow.prop)
  string.concat([
    "/// Arrow ",
    arrow.name,
    " (",
    root_module,
    ".",
    arrow.prop,
    " -> ",
    target_module,
    "). Fetching and decoding the related Entity is the Context contract `relation`.\n",
    "const ",
    name,
    "_relation = io.Relation(\n",
    "  service: \"",
    service,
    "\",\n",
    "  query: \"",
    arrow_query(arrow),
    "\",\n",
    "  arrow: \"",
    arrow.name,
    "\",\n",
    "  from: \"",
    root_module,
    "\",\n",
    "  prop: \"",
    arrow.prop,
    "\",\n",
    "  target: \"",
    target_module,
    "\",\n",
    ")\n\n",
    "pub fn ",
    name,
    "(\n",
    "  it: Root,\n",
    "  then: fn(",
    render.ty(style, out),
    ") -> Step(out, err, state),\n",
    ") -> Step(out, err, state) {\n",
    "  step.read(\n",
    "    fn(ctx) {\n",
    "      ",
    read,
    "(\n",
    "        ctx,\n",
    "        ",
    name,
    "_relation,\n",
    "        ",
    key_expression(root_module, arrow),
    ",\n",
    "      )\n",
    "    },\n",
    "    then,\n",
    "  )\n",
    "}\n",
  ])
}

/// Emits the row record for a `q.Pick` read. Field names and order match SQL `AS` aliases
/// so the runtime copies JSON keys directly into record fields. If columns are picked on a
/// `with` child, emits a child record whose fields match the `jsonb_build_object` keys.
fn picked_record(
  app: model.App,
  style: Style,
  query: model.NamedQuery,
) -> String {
  case query.select.columns {
    None -> ""
    Some(_) ->
      string.concat([
        record(
          style,
          "/// One row of the read "
            <> query.name
            <> " with picked columns. The field names are those of `AS` in the SQL.\n",
          typing.picked_name(query.name),
          typing.picked_fields(app, query),
        ),
        string.concat(
          list.map(typing.child_records(app, query), fn(child) {
            record(
              style,
              "/// One row of a with child of the read "
                <> query.name
                <> " with picked columns. The field names are the keys of `jsonb_build_object` in the SQL.\n",
              child.0,
              child.1,
            )
          }),
        ),
      ])
  }
}

fn record(
  style: Style,
  doc: String,
  name: String,
  fields: List(#(String, typing.Ty)),
) -> String {
  string.concat([
    doc,
    "pub type ",
    name,
    " {\n  ",
    name,
    "(\n",
    string.concat(
      list.map(fields, fn(pair) {
        "    " <> pair.0 <> ": " <> render.ty(style, pair.1) <> ",\n"
      }),
    ),
    "  )\n}\n\n",
  ])
}

/// Read functions pass both `owner` service and query name so importing two read modules
/// with identically named queries cannot collide at runtime.
fn function(
  app: model.App,
  style: Style,
  owner: String,
  query: model.NamedQuery,
) -> String {
  let params = typing.params(app, query.select)
  let out = typing.out(app, query)
  let arguments =
    list.map(params, fn(param) {
      "  "
      <> param.label
      <> " "
      <> param.label
      <> ": "
      <> render.ty(style, param.ty)
      <> ",\n"
    })
  let input = case list.map(params, fn(param) { param.label }) {
    [] -> "Nil"
    [single] -> single
    many -> "#(" <> string.join(many, ", ") <> ")"
  }
  string.concat([
    "pub fn ",
    query.name,
    "(\n",
    string.concat(arguments),
    "  then then: fn(",
    render.ty(style, out),
    ") -> Step(out, err, state),\n",
    ") -> Step(out, err, state) {\n",
    "  step.read(fn(ctx) { query(ctx, \"",
    owner,
    "\", \"",
    query.name,
    "\", ",
    input,
    ") }, then)\n",
    "}\n",
  ])
}

/// Return type tree (exported for verification/tests).
pub fn out_type(app: model.App, query: model.NamedQuery) -> typing.Ty {
  typing.out(app, query)
}
