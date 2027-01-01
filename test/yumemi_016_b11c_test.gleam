//// 0.16.0 media variant transformation and edge caching (`pub const edge: server.Edge`, contract `transform`/`cache`).
//// Generator tests copy `gen/fixtures/blobs` (`media` variants, `blobs`, targets `[Workers, Lambda]`) and add `edge`.
//// The committed fixture does not declare `edge`. Transform, edge caching, purge, health, and sweep run in
//// `yumemi_016_b11c_check.mjs` (fake Images, Cache API, Cloudflare, and CloudFront).

import gleam/list
import gleam/string
import gleeunit/should
import simplifile
import yumemi_gen
import yumemi_gen/internal/stop

const fixture = "gen/fixtures/blobs"

const imports = "import gleam/option.{None}"

const edge =
  "import gleam/option.{None, Some}

pub const edge: server.Edge = server.Edge(
  images: Some(\"IMAGES\"),
  cache: Some(server.EdgeCache(env: \"MEDIA_CACHE\", seconds: 86400)),
)"

@external(javascript, "./yumemi_s1_test_ffi.mjs", "copy_app")
fn copy_app(from: String) -> String

@external(javascript, "./yumemi_s1_test_ffi.mjs", "remove_app")
fn remove_app(dir: String) -> Nil

@external(javascript, "./yumemi_s1_test_ffi.mjs", "edit")
fn edit(dir: String, path: String, from: String, to: String) -> Bool

@external(javascript, "./yumemi_016_b11c_test_ffi.mjs", "check")
fn check(which: String) -> String

/// Copy `from`, apply `edits`, and generate. Returns (exit_code, diagnostics, written (path, content) pairs).
fn generated(
  from: String,
  edits: List(#(String, String, String)),
) -> #(Int, List(String), List(#(String, String))) {
  let dir = copy_app(from)
  list.each(edits, fn(item) {
    let #(path, old, new) = item
    edit(dir, path, old, new) |> should.be_true
  })
  let assert Ok(#(files, found)) = yumemi_gen.generate(dir)
  remove_app(dir)
  #(
    stop.worst(found),
    list.map(found, stop.line),
    list.map(files, fn(file) { #(file.path, file.text) }),
  )
}

fn text_of(files: List(#(String, String)), path: String) -> String {
  case list.find(files, fn(file) { file.0 == path }) {
    Ok(file) -> file.1
    Error(_) -> ""
  }
}

/// Strip lines containing input hashes (generated header and version markers).
fn unhashed(text: String) -> String {
  string.split(text, "\n")
  |> list.filter(fn(line) {
    !string.contains(line, "sha256:") && !string.contains(line, "input")
  })
  |> string.join("\n")
}

fn with_edge(declaration: String) -> List(#(String, String, String)) {
  [#("src/server.gleam", imports, declaration)]
}

fn lines_with(lines: List(String), part: String) -> List(String) {
  list.filter(lines, fn(line) { string.contains(line, part) })
}

/// Assert child Node output has at least one `ok` and no `NG` lines.
fn all_ok(which: String) {
  let text = check(which)
  #(which, string.contains(text, "ok ")) |> should.equal(#(which, True))
  string.split(text, "\n")
  |> list.filter(fn(line) { !string.starts_with(line, "ok ") })
  |> should.equal([])
}

// ── Generation ───────────────────────────────────────────────────────────────

/// App declaring `edge`: adds `edge` (binding, env/seconds, `media` variant table) to the `blobs` table and CloudFront
/// distribution to Lambda env. Emits one warning line (exit 0) for features dropped on Lambda.
pub fn edge_is_generated_test() {
  let #(code, lines, files) = generated(fixture, with_edge(edge))
  code |> should.equal(0)
  let http = text_of(files, "src/gen/http_runtime.mjs")
  string.contains(
    http,
    "detach:true,edge:{images:'IMAGES',cache:{env:'MEDIA_CACHE',seconds:86400},variants:{w1600:{width:1600,height:null,fit:'scale-down'}}},access:[",
  )
  |> should.be_true
  let targets = text_of(files, "src/gen/targets.json")
  string.contains(targets, "\"name\": \"MEDIA_CACHE_DISTRIBUTION\"")
  |> should.be_true
  // Workers-only names (zone, token, Images binding) are omitted from Lambda's env table
  ["MEDIA_CACHE_ZONE", "MEDIA_CACHE_TOKEN", "\"IMAGES\""]
  |> list.filter(fn(name) { string.contains(targets, name) })
  |> should.equal([])
  lines_with(lines, "server.gleam: edge: Lambda drops")
  |> should.equal([
    "[exit 0 warning] server.gleam: edge: Lambda drops media transforms (Images): only transformed variants (<key>/<name> in media storage) are served, otherwise the original; the edge cache in the function (Cache API): public media is kept in CloudFront by the response's s-maxage, and purge is CreateInvalidation (env MEDIA_CACHE_DISTRIBUTION; nothing is kept at the edge if absent) (also listed in dropped of health)",
  ])
  // Shell and SQL are unchanged outside input-hash lines (dropped health entries are derived from the declaration table at runtime)
  let #(_, _, plain) = generated(fixture, [])
  ["src/gen/shell.mjs", "src/gen/shell.lambda.mjs", "src/gen/sql.mjs"]
  |> list.filter(fn(path) {
    unhashed(text_of(files, path)) != unhashed(text_of(plain, path))
  })
  |> should.equal([])
}

/// `gleam format` writes `86400` as `86_400`; edge seconds parse to the same number either way.
pub fn edge_cache_seconds_with_underscores_test() {
  let #(code, _, files) =
    generated(
      fixture,
      with_edge(string.replace(edge, "seconds: 86400", "seconds: 86_400")),
    )
  code |> should.equal(0)
  string.contains(
    text_of(files, "src/gen/http_runtime.mjs"),
    "cache:{env:'MEDIA_CACHE',seconds:86400}",
  )
  |> should.be_true
}

/// An `edge`-enabled app records the column type of `<id>` (first Args field of the read Service) as `id` in `access`
/// so the runtime canonicalizes edge keys, tags, and purge ids (`text` for Pattern slug, `uuid` for Uuid value types).
pub fn access_carries_id_kind_test() {
  let #(code, _, files) = generated(fixture, with_edge(edge))
  code |> should.equal(0)
  string.contains(
    text_of(files, "src/gen/http_runtime.mjs"),
    "access:[{kind:'article',service:'article_media',fields:['images'],id:'text'}]",
  )
  |> should.be_true
  let #(code, _, files) =
    generated(
      fixture,
      list.append(with_edge(edge), [
        #(
          "src/types.gleam",
          "import yumemi/spec.{type Spec, Markdown, Pattern, Text}",
          "import yumemi/spec.{type Spec, Markdown, Text, Uuid}",
        ),
        #(
          "src/types.gleam",
          "pub const slug: Spec = Pattern(min: 1, max: 64, regex: \"^[a-z0-9]+(-[a-z0-9]+)*$\")",
          "pub const slug: Spec = Uuid",
        ),
      ]),
    )
  code |> should.equal(0)
  string.contains(
    text_of(files, "src/gen/http_runtime.mjs"),
    "access:[{kind:'article',service:'article_media',fields:['images'],id:'uuid'}]",
  )
  |> should.be_true
}

/// Workers-only apps emit no warning line. `edge` without `cache` adds nothing to the env table.
pub fn workers_only_edge_has_no_warning_test() {
  let #(code, lines, files) =
    generated(fixture, [
      #(
        "src/server.gleam",
        imports,
        "import gleam/option.{None, Some}

pub const edge: server.Edge = server.Edge(images: Some(\"IMAGES\"), cache: None)",
      ),
      #("src/server.gleam", "  server.Lambda(faces: []),\n", ""),
    ])
  code |> should.equal(0)
  lines_with(lines, "edge") |> should.equal([])
  string.contains(
    text_of(files, "src/gen/http_runtime.mjs"),
    "edge:{images:'IMAGES',cache:null,variants:{",
  )
  |> should.be_true
}

/// Rule 83: `edge` without `blobs`, `images` without `media`, invalid env names, and out-of-range `seconds`.
pub fn clause_86_test() {
  let note = fn(declaration, extra) {
    let #(code, lines, _) =
      generated(fixture, list.append(with_edge(declaration), extra))
    #(code, lines_with(lines, "(article 83)"))
  }
  let decl = fn(images, cache) { "import gleam/option.{None, Some}

pub const edge: server.Edge = server.Edge(images: " <> images <> ", cache: " <> cache <> ")" }
  let prefix = "server.gleam: edge: "
  note(
    decl(
      "Some(\"images\")",
      "Some(server.EdgeCache(env: \"MEDIA_CACHE\", seconds: 59))",
    ),
    [],
  )
  |> should.equal(
    #(4, [
      "[exit 4 contradiction] "
        <> prefix
        <> "images \"images\" is not [A-Z][A-Z0-9_]* (article 83)",
      "[exit 4 contradiction] "
        <> prefix
        <> "cache seconds is outside 60–2592000 (30 days) (article 83)",
    ]),
  )
  note(
    decl("None", "Some(server.EdgeCache(env: \"9X\", seconds: 2592001))"),
    [],
  )
  |> should.equal(
    #(4, [
      "[exit 4 contradiction] "
        <> prefix
        <> "cache env \"9X\" is not [A-Z][A-Z0-9_]* (article 83)",
      "[exit 4 contradiction] "
        <> prefix
        <> "cache seconds is outside 60–2592000 (30 days) (article 83)",
    ]),
  )
  // `images` without `media`, and `edge` without `blobs` (rename the `blobs` declaration away)
  note(decl("Some(\"IMAGES\")", "None"), [
    #(
      "src/server.gleam",
      "pub const media: server.Media",
      "const unused_media: server.Media",
    ),
  ]).1
  |> list.any(fn(line) {
    string.contains(line, "images is written but media has no variants")
  })
  |> should.be_true
  note(decl("None", "None"), [
    #(
      "src/server.gleam",
      "pub const blobs: server.Blobs",
      "const unused_blobs: server.Blobs",
    ),
  ]).1
  |> list.any(fn(line) { string.contains(line, "blobs is not declared") })
  |> should.be_true
  // Boundary values pass
  note(decl("None", "Some(server.EdgeCache(env: \"EDGE_1\", seconds: 60))"), [])
  |> should.equal(#(0, []))
}

/// Committed `blobs` fixture (no `edge`): no `edge` references in generated output; matches committed files.
pub fn undeclared_app_has_no_edge_test() {
  let #(_, lines, files) = generated(fixture, [])
  string.contains(text_of(files, "src/gen/http_runtime.mjs"), "edge")
  |> should.be_false
  string.contains(text_of(files, "src/gen/targets.json"), "DISTRIBUTION")
  |> should.be_false
  lines_with(lines, "edge") |> should.equal([])
  list.each(
    [
      "src/gen/http_runtime.mjs",
      "src/gen/targets.json",
      "src/gen/shell.lambda.mjs",
    ],
    fn(path) {
      let assert Ok(committed) = simplifile.read(fixture <> "/" <> path)
      #(path, text_of(files, path)) |> should.equal(#(path, committed))
    },
  )
}

// ── Child Node ───────────────────────────────────────────────────────────────

pub fn variant_test() {
  all_ok("variant")
}

pub fn cache_test() {
  all_ok("cache")
}

pub fn purge_test() {
  all_ok("purge")
}

pub fn canonical_test() {
  all_ok("canonical")
}

pub fn targets_test() {
  all_ok("targets")
}

pub fn health_test() {
  all_ok("health")
}

pub fn sweep_test() {
  all_ok("sweep")
}
