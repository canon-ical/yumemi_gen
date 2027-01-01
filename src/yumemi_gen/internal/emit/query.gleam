//// Query vocabulary emitter. Splits output across three modules:
////   `src/gen/query/from.gleam`  -- From only
////   `src/gen/query/field.gleam` -- Field only
////   `src/gen/query.gleam`       -- Everything else (Arrow / Operand / Cond / ... / Select) plus type aliases for From and Field
//// Putting From and Field in the same module would collide in the constructor namespace
//// (e.g. a `consent_version` entity's From and a `Consent` entity's `version` field would both produce `ConsentVersion`).
//// From, Field, Arrow, and Operand come from entity declarations; the remaining constructors mirror
//// `yumemi/query.gleam` monomorphically (apps cannot extend the vocabulary). `Select`'s `Pick`
//// also mirrors the framework definition (verified 1-to-1 by tests).

import gleam/list
import gleam/string
import yumemi_gen/internal/emit/types.{type File, File}
import yumemi_gen/internal/model.{type App}

/// Module path holding `From` (referenced by app imports).
pub const from_module = "gen/query/from"

/// Module path holding `Field`.
pub const field_module = "gen/query/field"

pub fn emit(app: App, input_hash: String) -> List(File) {
  [
    File(
      path: "src/gen/query/from.gleam",
      text: string.concat([
        header(input_hash),
        "\n",
        block("From", from_variants(app)),
      ]),
    ),
    File(
      path: "src/gen/query/field.gleam",
      text: string.concat([
        header(input_hash),
        "\n",
        block("Field", field_variants(app)),
      ]),
    ),
    File(path: "src/gen/query.gleam", text: text(app, input_hash)),
  ]
}

fn header(input_hash: String) -> String {
  "//// GENERATED from entity declarations / named Select values [sha256:"
  <> input_hash
  <> "] — do not edit\n"
}

fn entities_in_order(app: App) -> List(model.Entity) {
  list.sort(app.entities, fn(a, b) { string.compare(a.module, b.module) })
}

fn from_variants(app: App) -> List(String) {
  list.map(entities_in_order(app), fn(entity) { entity.name })
}

fn field_variants(app: App) -> List(String) {
  list.flat_map(entities_in_order(app), fn(entity) {
    list.map(entity.fields, fn(field) { field.name })
  })
}

/// Constructors share a single namespace per module. Even after splitting,
/// names can still collide within a module (e.g. Arrow vs KeyOf, or two Fields),
/// so count and report collisions per module without silently renaming them.
pub fn collisions(app: App) -> List(#(String, String)) {
  let lifecycles = list.filter(entities_in_order(app), model.has_lifecycle)
  let query_names =
    list.flatten([
      arrow_names(app),
      ["Param", "Num", "Str", "At", "Col"],
      list.map(lifecycles, fn(entity) { "PhaseOf" <> entity.name }),
      list.map(entities_in_order(app), fn(entity) { "KeyOf" <> entity.name }),
      cond_variants(),
      ["Count", "Sum", "Min", "Max", "Avg"],
      ["AggGt", "AggGe", "AggLt", "AggLe", "AggEq"],
      ["Day", "Week", "Month"],
      ["ByField", "Bucket", "Via"],
      ["Nearest", "Asc", "Desc", "AscAgg", "DescAgg"],
      ["Distance", "Rank", "Running"],
      ["NoLimit", "Paged", "First", "FirstPerGroup"],
      ["Select", "Pick"],
    ])
  list.flatten([
    duplicates(from_module, from_variants(app)),
    duplicates(field_module, field_variants(app)),
    duplicates("gen/query", query_names),
  ])
}

fn duplicates(module: String, names: List(String)) -> List(#(String, String)) {
  names
  |> list.filter(fn(name) {
    list.length(list.filter(names, fn(other) { other == name })) > 1
  })
  |> list.unique
  |> list.map(fn(name) { #(module, name) })
}

fn cond_variants() -> List(String) {
  [
    "CurrentVersion", "Eq", "Ne", "Lt", "Le", "Gt", "Ge", "In", "Contains",
    "IsNull", "NotNull", "IsTrue", "EqOrNull", "Has", "HasNone",
  ]
}

fn text(app: App, input_hash: String) -> String {
  let entities = entities_in_order(app)
  let lifecycles = list.filter(entities, model.has_lifecycle)
  let imports =
    list.flatten([
      list.map(entities, fn(entity) { "import entity/" <> entity.module }),
      // `Key` is only used by per-entity `KeyOf...` variants (avoid unused import warnings in apps with no entities).
      case entities {
        [] -> []
        _ -> ["import yumemi/er.{type Key}"]
      },
      [
        "import yumemi/time.{type Datetime}",
        "import " <> field_module,
        "import " <> from_module,
        "import gleam/option.{type Option}",
      ],
    ])
  string.concat([
    header(input_hash),
    "\n",
    string.join(imports, "\n"),
    "\n\n",
    "/// From lives in gen/query/from. It is a separate module only to split the namespace.\n",
    "pub type From =\n  from.From\n",
    "\n",
    "/// Field lives in gen/query/field.\n",
    "pub type Field =\n  field.Field\n",
    "\n",
    "/// One forward arrow (child -> parent) per relation Property. At the end come the reverse arrows of Held\n",
    "/// written in `with:` (parent -> a List of children).\n",
    block("Arrow", arrow_names(app)),
    "\n",
    block(
      "Operand(p)",
      list.flatten([
        ["Param(p)", "Num(Int)", "Str(String)", "At(Datetime)"],
        list.map(lifecycles, fn(entity) {
          "PhaseOf" <> entity.name <> "(" <> entity.module <> ".Phase)"
        }),
        list.map(entities, fn(entity) {
          "KeyOf"
          <> entity.name
          <> "(Key("
          <> entity.module
          <> "."
          <> entity.type_name
          <> "))"
        }),
        ["Col(Field)"],
      ]),
    ),
    "\n",
    block("Cond(p)", [
      "CurrentVersion(Field, Field)",
      "Eq(Field, Operand(p))",
      "Ne(Field, Operand(p))",
      "Lt(Field, Operand(p))",
      "Le(Field, Operand(p))",
      "Gt(Field, Operand(p))",
      "Ge(Field, Operand(p))",
      "In(Field, Operand(p))",
      "Contains(Field, Operand(p))",
      "IsNull(Field)",
      "NotNull(Field)",
      "IsTrue(Field)",
      "EqOrNull(Field, Operand(p))",
      "Has(Arrow, List(Cond(p)))",
      "HasNone(Arrow, List(Cond(p)))",
    ]),
    "\n",
    block("Agg", [
      "Count", "Sum(Field)", "Min(Field)", "Max(Field)", "Avg(Field)",
    ]),
    "\n",
    block("CondAgg(p)", [
      "AggGt(Agg, Operand(p))",
      "AggGe(Agg, Operand(p))",
      "AggLt(Agg, Operand(p))",
      "AggLe(Agg, Operand(p))",
      "AggEq(Agg, Operand(p))",
    ]),
    "\n",
    block("Unit", ["Day", "Week", "Month"]),
    "\n",
    block("Group", ["ByField(Field)", "Bucket(Field, Unit)", "Via(Arrow)"]),
    "\n",
    block("Order(p)", [
      "Nearest(Field, Operand(p))",
      "Asc(Field)",
      "Desc(Field)",
      "AscAgg(Agg)",
      "DescAgg(Agg)",
    ]),
    "\n",
    block("Along", [
      "Distance", "Rank(per: Option(Group))", "Running(Agg, per: Option(Group))",
    ]),
    "\n",
    block("Limit(p)", [
      "NoLimit",
      "Paged(size: Operand(p), after: Operand(p))",
      "First(Int)",
      "FirstPerGroup(Int, Group)",
    ]),
    "\n",
    "/// `Pick` picks the columns to return. Write `Select` directly in `select`; a row becomes a record of the picked columns.\n",
    "/// Mixing columns of a with child into `columns` makes that child a record of only the picked columns too.\n",
    "pub type Select(p) {\n",
    "  Select(\n",
    "    from: From,\n",
    "    join: List(Arrow),\n",
    "    where: List(Cond(p)),\n",
    "    group: List(Group),\n",
    "    having: List(CondAgg(p)),\n",
    "    agg: List(Agg),\n",
    "    along: List(Along),\n",
    "    with: List(Arrow),\n",
    "    order: List(Order(p)),\n",
    "    limit: Limit(p),\n",
    "  )\n",
    "  Pick(columns: List(Field), select: Select(p))\n",
    "}\n",
  ])
}

/// `Arrow` constructors: forward arrows followed by reverse arrows.
fn arrow_names(app: App) -> List(String) {
  list.append(
    list.map(app.arrows, fn(arrow) { arrow.name }),
    list.map(app.reverse_arrows, fn(arrow) { arrow.name }),
  )
}

fn block(name: String, variants: List(String)) -> String {
  string.concat([
    "pub type ",
    name,
    " {\n",
    string.concat(list.map(variants, fn(variant) { "  " <> variant <> "\n" })),
    "}\n",
  ])
}
