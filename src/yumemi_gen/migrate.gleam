//// Deterministically rewrites `yumemi` 0.x declarations (such as `pub const entries = [Http(..)]`)
//// into 1.0 builder declarations (`pub fn entries() { [entry.http(..)] }`).
//// Usage: `gleam run -m yumemi_gen/migrate -- <target_dir>`.
////
//// Parses with `glance` and replaces only the spans of legacy constructor calls, keeping comments
//// and untouched formatting intact, then runs `gleam format`. Idempotent on already-migrated code.

import argv
import glance
import gleam/io
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/order
import gleam/result
import gleam/string
import simplifile
import yumemi_gen/internal/builder_table

@external(javascript, "./migrate_ffi.mjs", "slice")
fn slice(text: String, start: Int, end: Int) -> String

@external(javascript, "./migrate_ffi.mjs", "utf16_length")
fn utf16_length(text: String) -> Int

@external(javascript, "./migrate_ffi.mjs", "gleam_files")
fn gleam_files(dir: String) -> List(String)

@external(javascript, "./migrate_ffi.mjs", "format_files")
fn format_files(files: List(String)) -> Bool

@external(javascript, "node:process", "exit")
fn halt(code: Int) -> Nil

// ── CLI ────────────────────────────────────────────────────────────────────────

pub fn main() {
  case argv.load().arguments {
    [dir] ->
      case migrate_dir(dir) {
        Ok(changed) -> {
          io.println(
            "yumemi_gen/migrate: "
            <> int_text(list.length(changed))
            <> " file(s) migrated",
          )
          halt(0)
        }
        Error(detail) -> {
          io.println_error("yumemi_gen/migrate: " <> detail)
          halt(4)
        }
      }
    _ -> {
      io.println_error("Usage: gleam run -m yumemi_gen/migrate -- <target_dir>")
      halt(2)
    }
  }
}

fn int_text(n: Int) -> String {
  string.inspect(n)
}

/// Rewrites `.gleam` files under `dir` to 1.0 declarations, saves them, and runs `gleam format`.
/// Returns the paths of modified files.
pub fn migrate_dir(dir: String) -> Result(List(String), String) {
  let paths = gleam_files(dir)
  use files <- result.try(
    list.try_map(paths, fn(path) {
      simplifile.read(path)
      |> result.map(fn(text) { #(path, text) })
      |> result.map_error(fn(e) { path <> ": " <> simplifile.describe_error(e) })
    }),
  )
  use migrated <- result.try(migrate_files(files))
  let changed =
    list.filter_map(list.zip(files, migrated), fn(pair) {
      let #(#(path, before), #(_, after)) = pair
      case before == after {
        True -> Error(Nil)
        False -> Ok(#(path, after))
      }
    })
  use _ <- result.try(
    list.try_each(changed, fn(item) {
      simplifile.write(item.0, item.1)
      |> result.map_error(fn(e) {
        item.0 <> ": " <> simplifile.describe_error(e)
      })
    }),
  )
  let paths = list.map(changed, fn(item) { item.0 })
  case format_files(paths) {
    True -> Ok(paths)
    False -> Error("gleam format failed on the migrated files")
  }
}

/// Rewrites a single source string without running `gleam format` or resolving cross-file references.
pub fn migrate_source(source: String) -> Result(String, String) {
  use done <- result.try(migrate_files([#("<source>", source)]))
  case glance.module(source), done {
    Error(_), _ -> Error("cannot parse as Gleam")
    _, [#(_, text)] -> Ok(text)
    _, _ -> Error("internal: one source in, one source out")
  }
}

// ── Rules ───────────────────────────────────────────────────────────────────────

type Kind {
  /// Pass the value directly; omit if equal to the default.
  Plain
  /// Legacy value is `Some(x)` / `None`; pass `x` on `Some(x)` and omit on `None`.
  Unwrap
  /// Zero-argument builder method (the legacy constructor itself acts as the flag).
  Flag
}

type Rule {
  Rule(
    variant: String,
    old_module: String,
    new_module: String,
    key: String,
    fn_name: String,
    labelled: Bool,
    order: List(String),
    steps: List(#(String, String, Kind)),
  )
}

const server = "yumemi/server"

const idp = "yumemi_auth/idp"

fn table_fields(key: String) -> List(String) {
  case builder_table.constructor(key) {
    Some(ctor) -> list.map(ctor.fields, fn(pair) { pair.0 })
    None -> []
  }
}

fn rule(
  variant: String,
  old_module: String,
  key: String,
  fn_name: String,
  steps: List(#(String, String, Kind)),
) -> Rule {
  Rule(
    variant: variant,
    old_module: old_module,
    new_module: old_module,
    key: key,
    fn_name: fn_name,
    labelled: False,
    order: table_fields(key),
    steps: steps,
  )
}

fn labelled(r: Rule) -> Rule {
  Rule(..r, labelled: True)
}

fn moved(r: Rule, new_module: String) -> Rule {
  Rule(..r, new_module: new_module)
}

fn ordered(r: Rule, order: List(String)) -> Rule {
  Rule(..r, order: order)
}

fn without(r: Rule, field: String) -> Rule {
  Rule(..r, order: list.filter(r.order, fn(f) { f != field }))
}

fn rules() -> List(Rule) {
  let entry = "yumemi/entry"
  let front = "yumemi/front"
  let gate = "yumemi/gate"
  let entry_steps = [
    #("admit", "with_admit", Plain),
    #("subject", "with_subjects", Plain),
    #("services", "with_services", Plain),
    #("pages", "with_pages", Plain),
  ]
  [
    rule("Http", entry, "http", "http", entry_steps),
    rule("HttpApi", entry, "http_api", "http_api", entry_steps),
    rule("Layout", front, "layout", "layout", [
      #("vars", "with_layout_vars", Plain),
      #("pc", "with_layout_pc", Unwrap),
      #("tablet", "with_layout_tablet", Unwrap),
    ]),
    rule("Page", front, "page", "page", [
      #("of", "with_of", Unwrap),
      #("theme", "with_theme", Unwrap),
      #("vars", "with_vars", Plain),
      #("pc", "with_pc", Unwrap),
      #("tablet", "with_tablet", Unwrap),
    ]),
    rule("Frame", front, "frame", "frame", frame_steps())
      |> without("style"),
    rule("StyledFrame", front, "frame", "frame", frame_steps()),
    rule("Area", front, "area", "area", [
      #("pin", "with_pin", Plain),
      #("style", "with_area_style", Plain),
    ]),
    rule("After", "yumemi/front/live", "after", "after", [])
      |> labelled,
    rule("Reloads", "yumemi/front/live", "reloads", "reloads", [])
      |> labelled,
    rule("Defaults", "yumemi/front/theme", "defaults", "defaults", [
      #("background_image", "with_background_image", Unwrap),
    ])
      |> labelled,
    rule("Gate", gate, "new", "new", [
      #("rules", "with_rules", Plain),
      #("redirects", "with_redirects", Plain),
      #("csp", "with_csp", Plain),
      #("pageview", "with_pageview", Plain),
    ]),
    rule("SignIn", gate, "sign_in", "sign_in", [
      #("fallback_origin", "with_fallback_origin", Plain),
    ]),
    rule("Rule", gate, "rule", "rule", [#("except", "except", Plain)]),
    rule("Redirect", gate, "redirect", "redirect", []),
    rule("Csp", gate, "csp", "csp", []),
    rule("Pageview", gate, "pageview", "pageview", [
      #("only", "with_only", Plain),
    ]),
    rule("Order", "yumemi/verbs", "order", "order", [
      #("within", "within", Plain),
    ]),
    // server
    rule("Route", server, "route", "route", [])
      |> ordered(["service", "method", "path"]),
    rule("RouteVia", server, "route", "route", [
      #("credential", "with_route_credential", Plain),
    ])
      |> ordered(["service", "method", "path", "credential"]),
    rule("Internal", server, "internal", "internal", []),
    rule("Alias", server, "alias", "alias", [
      #("credential", "with_alias_credential", Plain),
      #("external_id", "with_external_id", Plain),
    ]),
    rule("AttachedAlias", server, "attached_alias", "attached_alias", [
      #("credential", "with_alias_credential", Plain),
      #("who", "with_alias_who", Plain),
    ]),
    rule("Attached", server, "attached", "attached", [
      #("who", "with_who", Plain),
    ]),
    rule("Cron", server, "cron", "cron", []),
    rule("Hook", server, "hook", "hook", []),
    rule("Connector", server, "connector", "connector", []),
    rule("Read", server, "read", "read", read_steps())
      |> ordered(["service", "query", "args", "returns", "imports"]),
    rule("ManualRead", server, "read", "read", [
      #("hook", "with_read_hook", Plain),
      ..read_steps()
    ])
      |> ordered(["service", "query", "args", "returns", "imports", "hook"]),
    rule("ManualVerb", server, "manual_verb", "manual_verb", [
      #("args", "with_verb_args", Plain),
      #("lock", "with_verb_lock", Plain),
      #("checks", "with_verb_checks", Plain),
    ]),
    rule("BrowserCookie", server, "browser_cookie", "browser_cookie", [
      #("declarations", "with_declarations", Plain),
    ]),
    rule("Declaration", server, "declaration", "declaration", [])
      |> without("consent"),
    rule("ConsentDeclaration", server, "declaration", "declaration", [
      #("consent", "with_consent", Plain),
    ])
      |> ordered(["kind", "claim", "max_age_days", "consent"]),
    rule("Media", server, "media", "media", [
      #("theme_background", "with_theme_background", Plain),
    ]),
    rule("ImageVariant", server, "image_variant", "image_variant", [
      #("height", "with_height", Unwrap),
      #("fit", "with_fit", Plain),
    ]),
    rule("FaceEntry", server, "face_entry", "face_entry", []),
    rule("Wake", server, "wake", "wake", []),
    rule("Quota", server, "quota", "quota", [
      #("party", "with_party_limit", Plain),
      #("browser", "with_browser_limit", Plain),
    ]),
    rule("Challenge", server, "challenge", "challenge", []),
    rule("System", server, "system", "system", []),
    rule("SystemMethod", server, "system_method", "system_method", []),
    rule("Blobs", server, "blobs", "blobs", [
      #("record_party", "with_record_party", Plain),
      #("orphan_hours", "with_orphan_hours", Plain),
      #("reclaim", "with_reclaim", Plain),
      #("access", "with_blob_access", Plain),
    ]),
    rule("BlobAccess", server, "blob_access", "blob_access", []),
    rule("Edge", server, "edge", "edge", [
      #("images", "with_images", Unwrap),
      #("cache", "with_edge_cache", Unwrap),
    ]),
    rule("EdgeCache", server, "edge_cache", "edge_cache", []),
    rule("Seal", server, "seal", "seal", [
      #("previous", "with_previous_kek", Unwrap),
    ]),
    // Auth (declared in `yumemi/server` in 0.x, moved to `yumemi_auth/idp` in 1.0)
    rule("Auth", server, "idp_new", "new", [
      #("phone", "with_phone", Unwrap),
      #("mail", "with_mail", Unwrap),
      #("human", "with_human", Unwrap),
      #("session_days", "with_session_days", Plain),
      #("clients", "with_clients", Plain),
      #("no_subject", "with_no_subject", Plain),
      #("names", "with_names", Plain),
      #("texts", "with_texts", Plain),
      #("security_txt", "with_security_txt", Unwrap),
      #("short_tokens", "with_short_tokens", Unwrap),
    ])
      |> labelled
      |> moved(idp),
    rule("Mail", server, "mail", "mail", [
      #("daily_budget", "with_daily_budget", Plain),
      #("zone", "with_zone", Plain),
    ])
      |> labelled
      |> moved(idp),
    rule("HumanCheck", server, "human_check", "human_check", [
      #("on", "with_gates", Plain),
    ])
      |> labelled
      |> moved(idp),
    rule("FirebasePhone", server, "firebase_phone", "firebase_phone", [
      #("after_email", "with_after_email", Plain),
      #("test_numbers", "with_test_numbers", Unwrap),
    ])
      |> labelled
      |> moved(idp),
    rule("Dcr", server, "dcr_client", "dcr_client", [])
      |> labelled
      |> moved(idp),
    rule("Cimd", server, "cimd_client", "cimd_client", [
      #("refuse_domains", "with_refuse_domains", Plain),
    ])
      |> labelled
      |> moved(idp),
    rule("Static", server, "static_client", "static_client", [
      #("secret", "with_client_secret", Unwrap),
    ])
      |> labelled
      |> moved(idp),
    rule("IdentityClient", server, "identity_relay", "identity_relay", [])
      |> labelled
      |> moved(idp),
    rule("Brand", server, "brand", "brand", [#("logo", "with_logo", Unwrap)])
      |> labelled
      |> moved(idp)
      |> ordered(["name", "face", "logo"]),
    rule("GateBrand", server, "brand", "brand", [
      #("logo", "with_logo", Unwrap),
      #("*", "with_gate_layout", Flag),
      #("css", "with_custom_css", Unwrap),
    ])
      |> labelled
      |> moved(idp)
      |> ordered(["name", "face", "logo", "css"]),
    rule("SecurityTxt", server, "security_txt", "security_txt", [
      #("languages", "with_languages", Plain),
    ])
      |> labelled
      |> moved(idp),
    rule("ShortTokens", server, "short_tokens", "short_tokens", [
      #("exchange", "with_token_exchange", Unwrap),
      #("viewer", "with_signed_redirect", Unwrap),
    ])
      |> labelled
      |> moved(idp)
      |> ordered(["kek", "exchange", "viewer"]),
    rule("TokenExchange", server, "token_exchange", "token_exchange", [
      #("ttl_seconds", "with_ttl_seconds", Plain),
    ])
      |> labelled
      |> moved(idp)
      |> ordered(["typ", "ttl_seconds", "actor", "audience"]),
    rule("ViewerToken", server, "signed_redirect", "signed_redirect", [
      #("ttl_seconds", "with_redirect_ttl_seconds", Plain),
    ])
      |> labelled
      |> moved(idp)
      |> ordered(["domain_env", "callback_path", "typ", "ttl_seconds"]),
    rule("AuthCall", server, "call_port", "call_port", [])
      |> moved("yumemi_auth"),
    rule("AuthTask", server, "task_port", "task_port", [])
      |> moved("yumemi_auth"),
  ]
}

fn frame_steps() -> List(#(String, String, Kind)) {
  [
    #("placements", "with_placements", Plain),
    #("cols", "with_cols", Plain),
    #("rows", "with_rows", Plain),
    #("template", "with_template", Plain),
    #("style", "with_style", Plain),
  ]
}

fn read_steps() -> List(#(String, String, Kind)) {
  [
    #("args", "with_read_args", Plain),
    #("imports", "with_read_imports", Plain),
  ]
}

/// Closed choice types for Auth (moved from `yumemi/server` to `yumemi_auth/idp` in 1.0).
const idp_names = [
  "OwnHost", "SharedHost", "CookieDomain", "HostOnly", "Password", "Google",
  "GitHub", "Separate", "Merge", "SignUpGate", "SignInGate", "ResetRequestGate",
  "VerifyResendGate", "ResetResendGate", "PhoneSendGate", "PhoneResendGate",
  "Loopback", "FromEnv", "RedirectUris", "Refuse", "SendTo", "ShowLogin",
  "ShowName", "ShowEmail", "HttpsSubdomain", "HttpsHostFromEnv", "DnsLabel",
  "LowerAlnum",
]

/// `AuthCall` / `AuthTask` method names (at the root of `yumemi_auth` in 1.0).
const auth_method_names = [
  "Verification", "PartyOf", "PartyInfo", "Names", "ClientNames", "CheckSiteKey",
  "Invite", "Reissue", "SendMail", "CheckStart", "CheckFinish", "ExchangeToken",
  "EraseCall", "DropCall", "DisableCall", "Erase", "Drop", "Disable", "Unlink",
  "ProofRevoke",
]

/// Renames text override fields from legacy names to generic names.
fn text_field(name: String) -> String {
  case name {
    "viewer_sign_in_lead" -> "redirect_sign_in_lead"
    "viewer_bad_entry_message" -> "redirect_bad_entry_message"
    "access_refused_title" -> "relay_refused_title"
    "access_bad_entry_message" -> "relay_bad_entry_message"
    "recaptcha_legal_html" -> "challenge_legal_html"
    other -> other
  }
}

// ── Context ─────────────────────────────────────────────────────────────────────

/// Carries imports to add and unqualified names to drop during rewriting.
type Out {
  Out(text: String, needs: List(String))
}

type Ctx {
  Ctx(
    src: String,
    module: glance.Module,
    /// References to constants converted into functions: `#(None, name)` for same-module or
    /// unqualified imports, `#(Some(alias), name)` for `alias.name`.
    refs: List(#(Option(String), String)),
  )
}

fn join_out(parts: List(Out)) -> List(String) {
  list.flat_map(parts, fn(o) { o.needs }) |> list.unique
}

/// Local alias for an import (`c` for `import a/b as c`, otherwise the last segment).
fn alias_of(import_: glance.Import) -> String {
  case import_.alias {
    Some(glance.Named(name)) -> name
    _ ->
      case list.last(string.split(import_.module, "/")) {
        Ok(last) -> last
        Error(_) -> import_.module
      }
  }
}

fn imports_of(ctx: Ctx) -> List(glance.Import) {
  list.map(ctx.module.imports, fn(d) { d.definition })
}

/// Module path referenced by `alias`.
fn path_of_alias(ctx: Ctx, alias: String) -> Option(String) {
  case list.find(imports_of(ctx), fn(i) { alias_of(i) == alias }) {
    Ok(import_) -> Some(import_.module)
    Error(_) -> None
  }
}

/// Module path providing the unqualified import `name`.
fn path_of_unqualified(ctx: Ctx, name: String) -> Option(String) {
  case
    list.find(imports_of(ctx), fn(i) {
      list.any(i.unqualified_values, fn(v) { v.name == name && v.alias == None })
    })
  {
    Ok(import_) -> Some(import_.module)
    Error(_) -> None
  }
}

/// Builder call prefix (e.g. `entry.`) and imports to add.
fn module_prefix(ctx: Ctx, path: String) -> #(String, List(String)) {
  case path {
    "yumemi_auth/text" -> #("auth_text", [
      "import yumemi_auth/text as auth_text",
    ])
    "yumemi_auth" -> #("auth", ["import yumemi_auth as auth"])
    _ ->
      case list.find(imports_of(ctx), fn(i) { i.module == path }) {
        Ok(import_) -> #(alias_of(import_), [])
        Error(_) -> {
          let last = case list.last(string.split(path, "/")) {
            Ok(last) -> last
            Error(_) -> path
          }
          #(last, ["import " <> path])
        }
      }
  }
}

// ── Expression structure ────────────────────────────────────────────────────────

fn span_of(expression: glance.Expression) -> glance.Span {
  case expression {
    // glance reports string end offsets in bytes for non-ASCII text; compute real length from start + quotes + content.
    glance.String(location: l, value: v) ->
      glance.Span(l.start, l.start + 2 + utf16_length(v))
    glance.Int(location: l, ..)
    | glance.Float(location: l, ..)
    | glance.Variable(location: l, ..)
    | glance.NegateInt(location: l, ..)
    | glance.NegateBool(location: l, ..)
    | glance.Block(location: l, ..)
    | glance.Panic(location: l, ..)
    | glance.Todo(location: l, ..)
    | glance.Tuple(location: l, ..)
    | glance.List(location: l, ..)
    | glance.Fn(location: l, ..)
    | glance.RecordUpdate(location: l, ..)
    | glance.FieldAccess(location: l, ..)
    | glance.Call(location: l, ..)
    | glance.TupleIndex(location: l, ..)
    | glance.FnCapture(location: l, ..)
    | glance.BitString(location: l, ..)
    | glance.Case(location: l, ..)
    | glance.BinaryOperator(location: l, ..)
    | glance.Echo(location: l, ..) -> l
  }
}

fn text_of(ctx: Ctx, expression: glance.Expression) -> String {
  let s = span_of(expression)
  slice(ctx.src, s.start, s.end)
}

fn field_exprs(
  fields: List(glance.Field(glance.Expression)),
) -> List(glance.Expression) {
  list.filter_map(fields, fn(f) {
    case f {
      glance.LabelledField(item: item, ..) -> Ok(item)
      glance.UnlabelledField(item: item) -> Ok(item)
      glance.ShorthandField(..) -> Error(Nil)
    }
  })
}

fn statement_exprs(
  statements: List(glance.Statement),
) -> List(glance.Expression) {
  list.flat_map(statements, fn(s) {
    case s {
      glance.Use(function: function, ..) -> [function]
      glance.Assignment(value: value, ..) -> [value]
      glance.Assert(expression: e, message: m, ..) ->
        case m {
          Some(message) -> [e, message]
          None -> [e]
        }
      glance.Expression(e) -> [e]
    }
  })
}

/// Direct child expressions (excludes unchanged leaf literals).
fn children(expression: glance.Expression) -> List(glance.Expression) {
  case expression {
    glance.NegateInt(value: v, ..) | glance.NegateBool(value: v, ..) -> [v]
    glance.Block(statements: s, ..) -> statement_exprs(s)
    glance.Panic(message: m, ..) | glance.Todo(message: m, ..) ->
      option.to_result(m, Nil) |> result.map(fn(e) { [e] }) |> result.unwrap([])
    glance.Tuple(elements: es, ..) -> es
    glance.List(elements: es, rest: rest, ..) ->
      case rest {
        Some(r) -> list.append(es, [r])
        None -> es
      }
    glance.Fn(body: body, ..) -> statement_exprs(body)
    glance.RecordUpdate(record: record, fields: fields, ..) -> [
      record,
      ..list.filter_map(fields, fn(f) { option.to_result(f.item, Nil) })
    ]
    glance.FieldAccess(container: c, ..) -> [c]
    glance.Call(function: f, arguments: args, ..) -> [f, ..field_exprs(args)]
    glance.TupleIndex(tuple: t, ..) -> [t]
    glance.FnCapture(function: f, arguments_before: b, arguments_after: a, ..) ->
      list.flatten([[f], field_exprs(b), field_exprs(a)])
    glance.Case(subjects: subjects, clauses: clauses, ..) ->
      list.append(
        subjects,
        list.flat_map(clauses, fn(c) {
          case c.guard {
            Some(g) -> [g, c.body]
            None -> [c.body]
          }
        }),
      )
    glance.BinaryOperator(left: l, right: r, ..) -> [l, r]
    glance.Echo(expression: e, message: m, ..) ->
      list.flatten([
        option.to_result(e, Nil)
          |> result.map(fn(x) { [x] })
          |> result.unwrap([]),
        option.to_result(m, Nil)
          |> result.map(fn(x) { [x] })
          |> result.unwrap([]),
      ])
    _ -> []
  }
}

/// Replaces only the sub-spans of `expression` whose children were rewritten.
fn splice(
  ctx: Ctx,
  start: Int,
  end: Int,
  expressions: List(glance.Expression),
) -> Result(Out, String) {
  use outs <- result.try(
    list.try_map(expressions, fn(e) {
      rewrite(ctx, e) |> result.map(fn(o) { #(e, o) })
    }),
  )
  let changed =
    list.filter(outs, fn(pair) { pair.1.text != text_of(ctx, pair.0) })
  let needs = join_out(list.map(outs, fn(pair) { pair.1 }))
  case changed {
    [] -> Ok(Out(slice(ctx.src, start, end), needs))
    _ -> {
      let sorted =
        list.sort(changed, fn(a, b) {
          int_compare(span_of(a.0).start, span_of(b.0).start)
        })
      let #(text, cursor) =
        list.fold(sorted, #("", start), fn(acc, pair) {
          let s = span_of(pair.0)
          #(acc.0 <> slice(ctx.src, acc.1, s.start) <> { pair.1 }.text, s.end)
        })
      Ok(Out(text <> slice(ctx.src, cursor, end), needs))
    }
  }
}

fn int_compare(a: Int, b: Int) -> order.Order {
  case a < b {
    True -> order.Lt
    False ->
      case a > b {
        True -> order.Gt
        False -> order.Eq
      }
  }
}

// ── Rewriting ───────────────────────────────────────────────────────────────────

fn rewrite(ctx: Ctx, expression: glance.Expression) -> Result(Out, String) {
  case match_rule(ctx, expression) {
    Some(found) -> build(ctx, found.0, expression, found.1)
    None ->
      case special(ctx, expression) {
        Some(result) -> result
        None ->
          case expression {
            // The LHS of `module.name` is a module alias; do not rewrite it as a same-name const reference.
            glance.FieldAccess(container: glance.Variable(..), ..) ->
              Ok(Out(text_of(ctx, expression), []))
            _ -> {
              let s = span_of(expression)
              splice(ctx, s.start, s.end, children(expression))
            }
          }
      }
  }
}

fn base_name(function: glance.Expression) -> Option(#(Option(String), String)) {
  case function {
    glance.Variable(name: name, ..) -> Some(#(None, name))
    glance.FieldAccess(container: glance.Variable(name: m, ..), label: l, ..) ->
      Some(#(Some(m), l))
    _ -> None
  }
}

/// Matches a legacy constructor call, returning `#(rule, call_arguments)`.
fn match_rule(
  ctx: Ctx,
  expression: glance.Expression,
) -> Option(#(Rule, List(glance.Field(glance.Expression)))) {
  case expression {
    glance.Call(function: function, arguments: arguments, ..) ->
      case base_name(function) {
        Some(#(qualifier, name)) -> {
          let path = case qualifier {
            Some(alias) -> path_of_alias(ctx, alias)
            None -> path_of_unqualified(ctx, name)
          }
          case path {
            Some(p) ->
              case
                list.find(rules(), fn(r) {
                  r.variant == name && r.old_module == p
                })
              {
                Ok(found) -> Some(#(found, arguments))
                Error(_) -> None
              }
            None -> None
          }
        }
        None -> None
      }
    _ -> None
  }
}

/// Looks up an argument by label or legacy positional order. `Ok(None)` means omitted.
fn arg_expr(
  arguments: List(glance.Field(glance.Expression)),
  order: List(String),
  field: String,
) -> Option(Result(glance.Expression, String)) {
  let labelled =
    list.find_map(arguments, fn(f) {
      case f {
        glance.LabelledField(label: l, item: item, ..) if l == field ->
          Ok(Ok(item))
        glance.ShorthandField(label: l, ..) if l == field -> Ok(Error(l))
        _ -> Error(Nil)
      }
    })
  case labelled {
    Ok(found) -> Some(found)
    Error(_) -> {
      let positional =
        list.filter_map(arguments, fn(f) {
          case f {
            glance.UnlabelledField(item: item) -> Ok(item)
            _ -> Error(Nil)
          }
        })
      case index_of(order, field) {
        Some(index) ->
          case list.drop(positional, index) {
            [item, ..] -> Some(Ok(item))
            [] -> None
          }
        None -> None
      }
    }
  }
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

/// Rewritten source text for a value; shorthand arguments (`name:`) stay as the variable name.
fn value_text(
  ctx: Ctx,
  found: Result(glance.Expression, String),
) -> Result(Out, String) {
  case found {
    Ok(expression) -> rewrite(ctx, expression)
    Error(label) -> Ok(Out(label, []))
  }
}

/// Compares expressions after stripping whitespace and leading `mod.` qualifiers.
fn same_value(value: String, default: String) -> Bool {
  normal(value) == normal(default)
}

fn normal(text: String) -> String {
  let squeezed =
    text
    |> string.replace(" ", "")
    |> string.replace("\n", "")
    |> string.replace("\t", "")
    |> string.replace(",]", "]")
    |> string.replace(",)", ")")
  case string.split_once(squeezed, ".") {
    Ok(#(head, rest)) ->
      case
        head != ""
        && string.lowercase(head) == head
        && !string.contains(head, "(")
        && !string.contains(head, "[")
        && !string.contains(head, "\"")
        && starts_upper(rest)
      {
        True -> rest
        False -> squeezed
      }
    Error(_) -> squeezed
  }
}

fn starts_upper(text: String) -> Bool {
  case string.first(text) {
    Ok(first) -> first != string.lowercase(first)
    Error(_) -> False
  }
}

fn default_of(key: String, field: String) -> Option(String) {
  case builder_table.constructor(key) {
    Some(ctor) ->
      case list.key_find(ctor.fields, field) {
        Ok("") -> None
        Ok(source) -> Some(source)
        Error(_) -> None
      }
    None -> None
  }
}

fn params_of(key: String) -> List(String) {
  case builder_table.constructor(key) {
    Some(ctor) -> ctor.params
    None -> []
  }
}

/// Unwraps `Some(x)` -> `Ok(Some(x))` and `None` -> `Ok(None)`.
fn unwrap_option(
  expression: glance.Expression,
) -> Result(Option(glance.Expression), Nil) {
  case expression {
    glance.Call(
      function: f,
      arguments: [glance.UnlabelledField(item: inner)],
      ..,
    ) ->
      case base_name(f) {
        Some(#(_, "Some")) -> Ok(Some(inner))
        _ -> Error(Nil)
      }
    glance.Variable(name: "None", ..) | glance.FieldAccess(label: "None", ..) ->
      Ok(None)
    _ -> Error(Nil)
  }
}

fn build(
  ctx: Ctx,
  r: Rule,
  expression: glance.Expression,
  arguments: List(glance.Field(glance.Expression)),
) -> Result(Out, String) {
  build_rule(ctx, r, expression, arguments)
}

fn build_rule(
  ctx: Ctx,
  r: Rule,
  _expression: glance.Expression,
  arguments: List(glance.Field(glance.Expression)),
) -> Result(Out, String) {
  let #(prefix, import_needs) = module_prefix(ctx, r.new_module)
  let params = params_of(r.key)
  use _ <- result.try(unknown_labels(r, arguments))
  use params_out <- result.try(
    list.try_map(params, fn(field) {
      case arg_expr(arguments, r.order, field) {
        // `entry.http` requires `prefix` in 1.0; emit `""` for legacy declarations missing it.
        None if field == "prefix" -> Ok(#(field, Out("\"\"", [])))
        None ->
          Error(r.variant <> ": the argument `" <> field <> "` is missing")
        Some(found) -> {
          use out <- result.try(call_value(ctx, r, field, found))
          Ok(#(field, out))
        }
      }
    }),
  )
  let call_args =
    list.map(params_out, fn(item) {
      case r.labelled {
        True -> item.0 <> ": " <> { item.1 }.text
        False -> { item.1 }.text
      }
    })
  use step_out <- result.try(
    list.try_fold(r.steps, [], fn(acc, step) {
      let #(field, step_fn, kind) = step
      case kind {
        Flag ->
          Ok(
            list.append(acc, [#("|> " <> prefix <> "." <> step_fn <> "()", [])]),
          )
        _ ->
          case arg_expr(arguments, r.order, field) {
            None -> Ok(acc)
            Some(found) -> {
              use out <- result.try(rewrite_found(ctx, found))
              let is_default = case default_of(r.key, field) {
                Some(source) -> same_value(out.text, source)
                None -> False
              }
              case is_default {
                True -> Ok(acc)
                False ->
                  case kind {
                    Unwrap ->
                      case found {
                        Ok(inner) ->
                          case unwrap_option(inner) {
                            Ok(None) -> Ok(acc)
                            Ok(Some(value)) -> {
                              use v <- result.try(rewrite(ctx, value))
                              Ok(
                                list.append(acc, [
                                  #(
                                    "|> "
                                      <> prefix
                                      <> "."
                                      <> step_fn
                                      <> "("
                                      <> v.text
                                      <> ")",
                                    v.needs,
                                  ),
                                ]),
                              )
                            }
                            Error(_) ->
                              Error(
                                r.variant
                                <> "."
                                <> field
                                <> " is not a literal Some(..) / None",
                              )
                          }
                        Error(_) ->
                          Error(
                            r.variant
                            <> "."
                            <> field
                            <> " is not Some(..) / None",
                          )
                      }
                    _ ->
                      Ok(
                        list.append(acc, [
                          #(
                            "|> "
                              <> prefix
                              <> "."
                              <> step_fn
                              <> "("
                              <> out.text
                              <> ")",
                            out.needs,
                          ),
                        ]),
                      )
                  }
              }
            }
          }
      }
    }),
  )
  let head =
    prefix <> "." <> r.fn_name <> "(" <> string.join(call_args, ", ") <> ")"
  let text = string.join([head, ..list.map(step_out, fn(s) { s.0 })], " ")
  let needs =
    list.flatten([
      import_needs,
      join_out(list.map(params_out, fn(p) { p.1 })),
      list.flat_map(step_out, fn(s) { s.1 }),
      moved_names(r, arguments),
    ])
    |> list.unique
  Ok(Out(text, needs))
}

/// Fails on unknown fields instead of silently dropping them (`reads` has no 1.0 target and is dropped).
fn unknown_labels(
  r: Rule,
  arguments: List(glance.Field(glance.Expression)),
) -> Result(Nil, String) {
  let known = list.append(r.order, ["reads"])
  list.try_each(arguments, fn(f) {
    case f {
      glance.LabelledField(label: l, ..)
      | glance.ShorthandField(label: l, ..) ->
        case list.contains(known, l) {
          True -> Ok(Nil)
          False -> Error(r.variant <> ": unknown field `" <> l <> "`")
        }
      glance.UnlabelledField(..) -> Ok(Nil)
    }
  })
}

/// Formats a call argument value (prefixes `auth.` onto `AuthCall` methods only).
fn call_value(
  ctx: Ctx,
  r: Rule,
  field: String,
  found: Result(glance.Expression, String),
) -> Result(Out, String) {
  case r.variant, field {
    "AuthCall", "method" | "AuthTask", "method" ->
      case found {
        Ok(expression) -> {
          let name = case base_name(expression) {
            Some(#(_, n)) -> n
            None -> text_of(ctx, expression)
          }
          Ok(
            Out("auth." <> name, ["import yumemi_auth as auth", "drop:" <> name]),
          )
        }
        Error(label) -> Ok(Out(label, []))
      }
    _, _ -> value_text(ctx, found)
  }
}

fn rewrite_found(
  ctx: Ctx,
  found: Result(glance.Expression, String),
) -> Result(Out, String) {
  value_text(ctx, found)
}

/// Names to remove from unqualified imports once converted to builders (e.g. `Http`).
fn moved_names(
  r: Rule,
  _arguments: List(glance.Field(glance.Expression)),
) -> List(String) {
  ["drop:" <> r.variant]
}

// ── Special expressions ─────────────────────────────────────────────────────────

fn special(
  ctx: Ctx,
  expression: glance.Expression,
) -> Option(Result(Out, String)) {
  case expression {
    glance.Variable(name: name, ..) ->
      case list.contains(ctx.refs, #(None, name)) {
        True -> Some(Ok(Out(name <> "()", [])))
        False ->
          case
            list.contains(idp_names, name)
            && path_of_unqualified(ctx, name) == Some(server)
          {
            True -> {
              let #(prefix, needs) = module_prefix(ctx, idp)
              Some(Ok(Out(prefix <> "." <> name, ["drop:" <> name, ..needs])))
            }
            False -> None
          }
      }
    glance.FieldAccess(container: glance.Variable(name: m, ..), label: l, ..) ->
      case list.contains(ctx.refs, #(Some(m), l)) {
        True -> Some(Ok(Out(m <> "." <> l <> "()", [])))
        False ->
          case path_of_alias(ctx, m) {
            Some(p) if p == server ->
              case list.contains(idp_names, l) {
                True -> {
                  let #(prefix, needs) = module_prefix(ctx, idp)
                  Some(Ok(Out(prefix <> "." <> l, needs)))
                }
                False ->
                  case l {
                    "default_password" -> {
                      let #(prefix, needs) = module_prefix(ctx, idp)
                      Some(Ok(Out(prefix <> ".default_password()", needs)))
                    }
                    _ ->
                      case list.contains(auth_method_names, l) {
                        True ->
                          Some(
                            Ok(
                              Out("auth." <> l, ["import yumemi_auth as auth"]),
                            ),
                          )
                        False -> None
                      }
                  }
              }
            Some("yumemi/auth_text") ->
              case l {
                "ja" | "en" ->
                  Some(
                    Ok(
                      Out("auth_text." <> l <> "()", [
                        "import yumemi_auth/text as auth_text",
                        "old:yumemi/auth_text",
                      ]),
                    ),
                  )
                _ -> None
              }
            _ -> None
          }
      }
    glance.RecordUpdate(
      constructor: "Texts",
      record: record,
      fields: fields,
      ..,
    ) -> Some(texts_update(ctx, record, fields))
    glance.Call(function: f, arguments: arguments, ..) ->
      case base_name(f) {
        Some(#(Some(m), "Texts")) ->
          case path_of_alias(ctx, m) {
            Some("yumemi/auth_text") -> Some(texts_full(ctx, arguments))
            _ -> None
          }
        Some(#(Some(m), "ReasonBanner")) ->
          case path_of_alias(ctx, m) {
            Some("yumemi/auth_text") -> Some(reason_banner(ctx, arguments))
            _ -> None
          }
        Some(#(qualifier, "PasswordPolicy")) -> {
          let path = case qualifier {
            Some(a) -> path_of_alias(ctx, a)
            None -> path_of_unqualified(ctx, "PasswordPolicy")
          }
          case path {
            Some(p) if p == server -> Some(password_policy(ctx, arguments))
            _ -> None
          }
        }
        Some(#(qualifier, "Options"))
        | Some(#(qualifier, "Look"))
        | Some(#(qualifier, "Part")) -> {
          let path = case qualifier {
            Some(a) -> path_of_alias(ctx, a)
            None -> path_of_unqualified(ctx, "Options")
          }
          case path {
            Some("yumemi/front/markdown") ->
              case base_name(f) {
                Some(#(_, "Options")) -> Some(markdown_options(ctx, arguments))
                Some(#(_, "Look")) -> Some(markdown_look(ctx, arguments))
                _ -> Some(markdown_part(ctx, arguments))
              }
            _ -> None
          }
        }
        _ -> None
      }
    _ -> None
  }
}

fn labelled_items(
  arguments: List(glance.Field(glance.Expression)),
) -> List(#(String, glance.Expression)) {
  list.filter_map(arguments, fn(f) {
    case f {
      glance.LabelledField(label: l, item: item, ..) -> Ok(#(l, item))
      _ -> Error(Nil)
    }
  })
}

// ── markdown ──────────────────────────────────────────────────────────────────

fn markdown_options(
  ctx: Ctx,
  arguments: List(glance.Field(glance.Expression)),
) -> Result(Out, String) {
  let #(prefix, needs) = module_prefix(ctx, "yumemi/front/markdown")
  let items = labelled_items(arguments)
  use outs <- result.try(
    list.try_map(items, fn(item) {
      rewrite(ctx, item.1) |> result.map(fn(o) { #(item.0, o) })
    }),
  )
  let mismatches = fn(base: String) {
    list.filter(outs, fn(pair) {
      case default_of(base, pair.0) {
        Some(source) -> !same_value(pair.1.text, source)
        None -> True
      }
    })
  }
  let best =
    list.fold(["document", "post", "outline"], None, fn(acc, base) {
      let found = mismatches(base)
      case acc {
        None -> Some(#(base, found))
        Some(#(_, current)) ->
          case list.length(found) < list.length(current) {
            True -> Some(#(base, found))
            False -> acc
          }
      }
    })
  case best {
    Some(#(base, found)) ->
      Ok(Out(
        string.join(
          [
            prefix <> "." <> base <> "()",
            ..list.map(found, fn(pair) {
              "|> " <> prefix <> ".with_" <> pair.0 <> "(" <> pair.1.text <> ")"
            })
          ],
          " ",
        ),
        list.append(needs, join_out(list.map(outs, fn(p) { p.1 }))),
      ))
    None -> Error("markdown.Options has no base")
  }
}

fn markdown_look(
  ctx: Ctx,
  arguments: List(glance.Field(glance.Expression)),
) -> Result(Out, String) {
  let #(prefix, needs) = module_prefix(ctx, "yumemi/front/markdown")
  let items = labelled_items(arguments)
  use outs <- result.try(
    list.try_map(items, fn(item) {
      rewrite(ctx, item.1) |> result.map(fn(o) { #(item.0, o) })
    }),
  )
  let steps =
    list.filter_map(outs, fn(pair) {
      let #(field, out) = pair
      let skip = case default_of("look", field) {
        Some(source) -> same_value(out.text, source)
        None -> False
      }
      case skip {
        True -> Error(Nil)
        False ->
          Ok(
            "|> "
            <> prefix
            <> "."
            <> case field {
              "bullets" -> "with_bullet_list"
              other -> "with_" <> other
            }
            <> "("
            <> out.text
            <> ")",
          )
      }
    })
  Ok(Out(
    string.join([prefix <> ".look()", ..steps], " "),
    list.append(needs, join_out(list.map(outs, fn(p) { p.1 }))),
  ))
}

fn markdown_part(
  ctx: Ctx,
  arguments: List(glance.Field(glance.Expression)),
) -> Result(Out, String) {
  let #(prefix, needs) = module_prefix(ctx, "yumemi/front/markdown")
  let order = ["class", "attributes"]
  use class_out <- result.try(case arg_expr(arguments, order, "class") {
    Some(found) -> value_text(ctx, found)
    None -> Error("markdown.Part is missing `class`")
  })
  use attrs_out <- result.try(case arg_expr(arguments, order, "attributes") {
    Some(found) -> value_text(ctx, found) |> result.map(Some)
    None -> Ok(None)
  })
  let step = case attrs_out {
    Some(o) ->
      case same_value(o.text, "[]") {
        True -> []
        False -> ["|> " <> prefix <> ".with_attributes(" <> o.text <> ")"]
      }
    None -> []
  }
  Ok(Out(
    string.join([prefix <> ".part(" <> class_out.text <> ")", ..step], " "),
    list.append(
      needs,
      list.append(class_out.needs, case attrs_out {
        Some(o) -> o.needs
        None -> []
      }),
    ),
  ))
}

// ── PasswordPolicy ────────────────────────────────────────────────────────────

fn password_policy(
  ctx: Ctx,
  arguments: List(glance.Field(glance.Expression)),
) -> Result(Out, String) {
  let #(prefix, needs) = module_prefix(ctx, idp)
  let order = [
    "memory_kib", "iterations", "parallelism", "lock_failures", "lock_seconds",
    "min_length", "max_length", "require_letter_and_digit",
  ]
  let get = fn(field: String, default: String) {
    case arg_expr(arguments, order, field) {
      Some(found) -> value_text(ctx, found)
      None -> Ok(Out(default, []))
    }
  }
  use memory <- result.try(get("memory_kib", "19456"))
  use iterations <- result.try(get("iterations", "2"))
  use parallelism <- result.try(get("parallelism", "1"))
  use failures <- result.try(get("lock_failures", "5"))
  use seconds <- result.try(get("lock_seconds", "900"))
  use min <- result.try(get("min_length", "6"))
  use max <- result.try(get("max_length", "256"))
  use letter <- result.try(get("require_letter_and_digit", "True"))
  let steps =
    list.flatten([
      case
        same_value(memory.text, "19456")
        && same_value(iterations.text, "2")
        && same_value(parallelism.text, "1")
      {
        True -> []
        False -> [
          "|> "
          <> prefix
          <> ".with_argon2(memory_kib: "
          <> memory.text
          <> ", iterations: "
          <> iterations.text
          <> ", parallelism: "
          <> parallelism.text
          <> ")",
        ]
      },
      case same_value(failures.text, "5") && same_value(seconds.text, "900") {
        True -> []
        False -> [
          "|> "
          <> prefix
          <> ".with_lockout(failures: "
          <> failures.text
          <> ", seconds: "
          <> seconds.text
          <> ")",
        ]
      },
      case same_value(min.text, "6") && same_value(max.text, "256") {
        True -> []
        False -> [
          "|> "
          <> prefix
          <> ".with_length(min: "
          <> min.text
          <> ", max: "
          <> max.text
          <> ")",
        ]
      },
      case same_value(letter.text, "True") {
        True -> []
        False -> [
          "|> "
          <> prefix
          <> ".with_require_letter_and_digit("
          <> letter.text
          <> ")",
        ]
      },
    ])
  Ok(Out(
    string.join([prefix <> ".default_password()", ..steps], " "),
    list.append(needs, ["drop:PasswordPolicy"]),
  ))
}

// ── Auth text overrides ─────────────────────────────────────────────────────────

fn texts_update(
  ctx: Ctx,
  record: glance.Expression,
  fields: List(glance.RecordUpdateField(glance.Expression)),
) -> Result(Out, String) {
  use base <- result.try(rewrite(ctx, record))
  text_steps(
    ctx,
    base,
    list.filter_map(fields, fn(f) {
      case f.item {
        Some(item) -> Ok(#(f.label, item))
        None -> Error(Nil)
      }
    }),
  )
}

fn texts_full(
  ctx: Ctx,
  arguments: List(glance.Field(glance.Expression)),
) -> Result(Out, String) {
  let items = labelled_items(arguments)
  let lang = case list.key_find(items, "lang") {
    Ok(glance.String(value: "en", ..)) -> "en"
    _ -> "ja"
  }
  let rest = list.filter(items, fn(item) { item.0 != "lang" })
  text_steps(
    ctx,
    Out("auth_text." <> lang <> "()", [
      "import yumemi_auth/text as auth_text",
      "old:yumemi/auth_text",
    ]),
    rest,
  )
}

fn text_steps(
  ctx: Ctx,
  base: Out,
  items: List(#(String, glance.Expression)),
) -> Result(Out, String) {
  use steps <- result.try(
    list.try_fold(items, [], fn(acc, item) {
      let #(field, value) = item
      let name = text_field(field)
      case field {
        "lang" -> Ok(acc)
        _ -> {
          use inner <- result.try(case unwrap_option(value) {
            Ok(None) -> Ok(None)
            Ok(Some(x)) -> Ok(Some(x))
            Error(_) -> Ok(Some(value))
          })
          case inner {
            None -> Ok(acc)
            Some(x) -> {
              use out <- result.try(rewrite(ctx, x))
              Ok(
                list.append(acc, [
                  #(
                    "|> auth_text.with_" <> name <> "(" <> out.text <> ")",
                    out.needs,
                  ),
                ]),
              )
            }
          }
        }
      }
    }),
  )
  Ok(Out(
    string.join([base.text, ..list.map(steps, fn(s) { s.0 })], " "),
    list.append(base.needs, list.flat_map(steps, fn(s) { s.1 })),
  ))
}

fn reason_banner(
  ctx: Ctx,
  arguments: List(glance.Field(glance.Expression)),
) -> Result(Out, String) {
  let order = ["key", "message", "hide_links"]
  use key <- result.try(case arg_expr(arguments, order, "key") {
    Some(found) -> value_text(ctx, found)
    None -> Error("ReasonBanner is missing `key`")
  })
  use message <- result.try(case arg_expr(arguments, order, "message") {
    Some(found) -> value_text(ctx, found)
    None -> Error("ReasonBanner is missing `message`")
  })
  use hide <- result.try(case arg_expr(arguments, order, "hide_links") {
    Some(found) -> value_text(ctx, found) |> result.map(Some)
    None -> Ok(None)
  })
  let step = case hide {
    Some(h) ->
      case same_value(h.text, "[]") {
        True -> []
        False -> ["|> auth_text.with_hide_links(" <> h.text <> ")"]
      }
    None -> []
  }
  Ok(
    Out(
      string.join(
        [
          "auth_text.reason_banner(" <> key.text <> ", " <> message.text <> ")",
          ..step
        ],
        " ",
      ),
      ["import yumemi_auth/text as auth_text", "old:yumemi/auth_text"],
    ),
  )
}

// ── Whole files ─────────────────────────────────────────────────────────────────

type Edit {
  Edit(start: Int, end: Int, text: String)
}

type File {
  File(
    path: String,
    source: String,
    module: glance.Module,
    root: String,
    name: String,
  )
}

/// Extracts `#(src_root, module_name)` from a path under `src/` (e.g. `#("/x/admin/src", "pages/page")`).
fn module_name(path: String) -> #(String, String) {
  let trimmed = case string.ends_with(path, ".gleam") {
    True -> string.drop_end(path, 6)
    False -> path
  }
  case last_split(trimmed, "/src/") {
    Some(#(root, rest)) -> #(root <> "/src", rest)
    None -> #("", trimmed)
  }
}

fn last_split(text: String, marker: String) -> Option(#(String, String)) {
  case string.split(text, marker) {
    [] | [_] -> None
    [first, ..rest] -> {
      let parts = list.reverse(rest)
      case parts {
        [last, ..before] ->
          Some(#(string.join([first, ..list.reverse(before)], marker), last))
        [] -> None
      }
    }
  }
}

/// Rewrites all files, preserving input order.
pub fn migrate_files(
  files: List(#(String, String)),
) -> Result(List(#(String, String)), String) {
  let parsed =
    list.map(files, fn(item) {
      let #(path, source) = item
      case glance.module(source) {
        Ok(module) -> {
          let #(root, name) = module_name(path)
          #(path, source, Some(File(path, source, module, root, name)))
        }
        // Leave files with syntax errors untouched (e.g. negative test fixtures).
        Error(_) -> #(path, source, None)
      }
    })
  let usable = list.filter_map(parsed, fn(p) { option.to_result(p.2, Nil) })
  use converted <- result.try(converge(usable, []))
  list.try_map(parsed, fn(item) {
    case item.2 {
      None -> Ok(#(item.0, item.1))
      Some(file) -> {
        use #(text, _) <- result.try(migrate_file(file, converted))
        Ok(#(file.path, text))
      }
    }
  })
}

/// Fixed-point set of constants converted into functions (`root|module|name`), propagating through references.
fn converge(
  parsed: List(File),
  current: List(String),
) -> Result(List(String), String) {
  use next <- result.try(
    list.try_fold(parsed, current, fn(acc, file) {
      use #(_, found) <- result.try(migrate_file(file, acc))
      Ok(list.unique(list.append(acc, found)))
    }),
  )
  case list.length(next) == list.length(current) {
    True -> Ok(next)
    False -> converge(parsed, next)
  }
}

fn key_of(file: File, name: String) -> String {
  file.root <> "|" <> file.name <> "|" <> name
}

fn refs_of(
  file: File,
  converted: List(String),
) -> List(#(Option(String), String)) {
  let ctx_imports = list.map(file.module.imports, fn(d) { d.definition })
  let local =
    list.filter_map(converted, fn(key) {
      case string.split(key, "|") {
        [root, module, name] if root == file.root && module == file.name ->
          Ok(#(None, name))
        _ -> Error(Nil)
      }
    })
  let imported =
    list.flat_map(ctx_imports, fn(i) {
      let alias = alias_of(i)
      list.filter_map(converted, fn(key) {
        case string.split(key, "|") {
          [root, module, name] if root == file.root && module == i.module ->
            Ok(#(Some(alias), name))
          _ -> Error(Nil)
        }
      })
      |> list.append(
        list.filter_map(converted, fn(key) {
          case string.split(key, "|") {
            [root, module, name] if root == file.root && module == i.module ->
              case
                list.any(i.unqualified_values, fn(v) {
                  v.name == name && v.alias == None
                })
              {
                True -> Ok(#(None, name))
                False -> Error(Nil)
              }
            _ -> Error(Nil)
          }
        }),
      )
    })
  list.unique(list.append(local, imported))
}

/// Rewrites one file, returning the new source and the keys of constants converted into functions.
fn migrate_file(
  file: File,
  converted: List(String),
) -> Result(#(String, List(String)), String) {
  let ctx =
    Ctx(src: file.source, module: file.module, refs: refs_of(file, converted))
  let fail = fn(detail: String) { file.path <> ": " <> detail }
  // const
  use const_edits <- result.try(
    list.try_map(file.module.constants, fn(definition) {
      let c = definition.definition
      case rewrite(ctx, c.value) {
        Error(detail) -> Error(fail(c.name <> ": " <> detail))
        Ok(out) -> {
          let s = span_of(c.value)
          let changed = out.text != slice(file.source, s.start, s.end)
          let forced = list.contains(converted, key_of(file, c.name))
          case changed || forced {
            False -> Ok(#(None, [], None))
            True -> {
              use split <- result.try(
                connector_split(ctx, c, out)
                |> result.map_error(fn(d) { fail(c.name <> ": " <> d) }),
              )
              Ok(#(
                Some(const_edit(ctx, c, split)),
                split.needs,
                Some(key_of(file, c.name)),
              ))
            }
          }
        }
      }
    }),
  )
  // Function bodies
  use fn_edits <- result.try(
    list.try_map(file.module.functions, fn(definition) {
      let f = definition.definition
      let exprs = statement_exprs(f.body)
      case exprs {
        [] -> Ok(#(None, []))
        _ -> {
          let s = f.location
          use out <- result.try(
            splice(ctx, s.start, s.end, exprs)
            |> result.map_error(fn(d) { fail(f.name <> ": " <> d) }),
          )
          case out.text == slice(file.source, s.start, s.end) {
            True -> Ok(#(None, out.needs))
            False -> Ok(#(Some(Edit(s.start, s.end, out.text)), out.needs))
          }
        }
      }
    }),
  )
  let const_edit_list =
    list.filter_map(const_edits, fn(e) { option.to_result(e.0, Nil) })
  let fn_edit_list =
    list.filter_map(fn_edits, fn(e) { option.to_result(e.0, Nil) })
  let needs =
    list.flatten([
      list.flat_map(const_edits, fn(e) { e.1 }),
      list.flat_map(fn_edits, fn(e) { e.1 }),
    ])
    |> list.unique
  let converted_here =
    list.filter_map(const_edits, fn(e) { option.to_result(e.2, Nil) })
  case list.append(const_edit_list, fn_edit_list) {
    [] -> Ok(#(file.source, converted_here))
    body_edits -> {
      let import_edits = import_edits(ctx, needs)
      let all = list.append(body_edits, import_edits)
      Ok(#(apply_edits(file.source, all), converted_here))
    }
  }
}

fn apply_edits(source: String, edits: List(Edit)) -> String {
  let sorted = list.sort(edits, fn(a, b) { int_compare(a.start, b.start) })
  let #(text, cursor) =
    list.fold(sorted, #("", 0), fn(acc, edit) {
      #(acc.0 <> slice(source, acc.1, edit.start) <> edit.text, edit.end)
    })
  text <> slice(source, cursor, utf16_length(source))
}

type Split {
  Split(
    /// Body expression of `pub fn name()`
    body: String,
    /// Return type annotation (copied or replaced)
    annotation: Option(String),
    /// Additional function emitted alongside (`auth_connectors`)
    extra: String,
    needs: List(String),
  )
}

fn connector_split(
  ctx: Ctx,
  c: glance.Constant,
  out: Out,
) -> Result(Split, String) {
  let annotation = case c.annotation {
    Some(t) -> Some(slice(ctx.src, type_span(t).start, type_span(t).end))
    None -> None
  }
  case c.name, c.value {
    "auth", _ ->
      case annotation {
        Some(_) ->
          Ok(Split(
            out.text,
            Some("idp.Config"),
            "",
            ["import yumemi_auth/idp"]
              |> list.append(out.needs),
          ))
        None -> Ok(Split(out.text, None, "", out.needs))
      }
    _, glance.List(elements: elements, rest: None, ..) ->
      split_connectors(ctx, c, out, elements, annotation)
    _, _ -> Ok(Split(out.text, annotation, "", out.needs))
  }
}

fn type_span(t: glance.Type) -> glance.Span {
  case t {
    glance.NamedType(location: l, ..)
    | glance.TupleType(location: l, ..)
    | glance.FunctionType(location: l, ..)
    | glance.VariableType(location: l, ..)
    | glance.HoleType(location: l, ..) -> l
  }
}

/// Splits `AuthCall` / `AuthTask` ports from `connectors` into `auth_connectors()`.
fn split_connectors(
  ctx: Ctx,
  c: glance.Constant,
  out: Out,
  elements: List(glance.Expression),
  annotation: Option(String),
) -> Result(Split, String) {
  let has_auth = fn(element: glance.Expression) {
    case match_rule(ctx, element) {
      Some(#(r, arguments)) if r.variant == "Connector" ->
        case arg_expr(arguments, r.order, "ports") {
          Some(Ok(glance.List(elements: ports, ..))) ->
            list.any(ports, fn(p) { is_auth_port(ctx, p) })
          _ -> False
        }
      _ -> False
    }
  }
  case list.any(elements, has_auth) {
    False -> Ok(Split(out.text, annotation, "", out.needs))
    True -> {
      let _ = c
      let #(auth_prefix, auth_needs) = module_prefix(ctx, "yumemi_auth")
      use parts <- result.try(
        list.try_map(elements, fn(element) {
          case match_rule(ctx, element) {
            Some(#(r, arguments)) if r.variant == "Connector" ->
              case
                arg_expr(arguments, r.order, "name"),
                arg_expr(arguments, r.order, "ports")
              {
                Some(Ok(name)), Some(Ok(glance.List(elements: ports, ..))) -> {
                  let auth_ports =
                    list.filter(ports, fn(p) { is_auth_port(ctx, p) })
                  let other_ports =
                    list.filter(ports, fn(p) { !is_auth_port(ctx, p) })
                  use name_out <- result.try(rewrite(ctx, name))
                  use auth_outs <- result.try(
                    list.try_map(auth_ports, fn(p) { rewrite(ctx, p) }),
                  )
                  use other_outs <- result.try(
                    list.try_map(other_ports, fn(p) { rewrite(ctx, p) }),
                  )
                  let auth_connector = case auth_outs {
                    [] -> None
                    _ ->
                      Some(
                        auth_prefix
                        <> ".connector("
                        <> name_out.text
                        <> ", ["
                        <> string.join(
                          list.map(auth_outs, fn(o) { o.text }),
                          ", ",
                        )
                        <> "])",
                      )
                  }
                  let other_connector = case other_outs {
                    [] -> None
                    _ -> {
                      use_prefix(ctx)
                      |> fn(p) {
                        Some(
                          p
                          <> ".connector("
                          <> name_out.text
                          <> ", ["
                          <> string.join(
                            list.map(other_outs, fn(o) { o.text }),
                            ", ",
                          )
                          <> "])",
                        )
                      }
                    }
                  }
                  Ok(#(
                    other_connector,
                    auth_connector,
                    join_out(list.append(auth_outs, other_outs)),
                  ))
                }
                _, _ ->
                  Error(
                    "a Connector with a computed name or ports cannot be split",
                  )
              }
            _ -> {
              use o <- result.try(rewrite(ctx, element))
              Ok(#(Some(o.text), None, o.needs))
            }
          }
        }),
      )
      let others = list.filter_map(parts, fn(p) { option.to_result(p.0, Nil) })
      let autos = list.filter_map(parts, fn(p) { option.to_result(p.1, Nil) })
      let needs = list.flat_map(parts, fn(p) { p.2 })
      let extra =
        "\n\npub fn auth_connectors() -> List("
        <> auth_prefix
        <> ".Connector) {\n  ["
        <> string.join(autos, ", ")
        <> "]\n}"
      Ok(Split(
        "[" <> string.join(others, ", ") <> "]",
        annotation,
        extra,
        list.flatten([auth_needs, needs, out.needs]),
      ))
    }
  }
}

fn use_prefix(ctx: Ctx) -> String {
  module_prefix(ctx, server).0
}

fn is_auth_port(ctx: Ctx, expression: glance.Expression) -> Bool {
  case match_rule(ctx, expression) {
    Some(#(r, _)) -> r.variant == "AuthCall" || r.variant == "AuthTask"
    None -> False
  }
}

fn const_edit(ctx: Ctx, c: glance.Constant, split: Split) -> Edit {
  let publicity = case c.publicity {
    glance.Public -> "pub "
    glance.Private -> ""
  }
  let annotation = case split.annotation {
    Some(t) -> " -> " <> t
    None -> ""
  }
  let text =
    publicity
    <> "fn "
    <> c.name
    <> "()"
    <> annotation
    <> " {\n  "
    <> split.body
    <> "\n}"
    <> split.extra
  let _ = ctx
  Edit(c.location.start, c.location.end, text)
}

// ── import ────────────────────────────────────────────────────────────────────

fn import_edits(ctx: Ctx, needs: List(String)) -> List(Edit) {
  let dropped =
    list.filter_map(needs, fn(n) {
      case string.starts_with(n, "drop:") {
        True -> Ok(string.drop_start(n, 5))
        False -> Error(Nil)
      }
    })
  let old_modules =
    list.filter_map(needs, fn(n) {
      case string.starts_with(n, "old:") {
        True -> Ok(string.drop_start(n, 4))
        False -> Error(Nil)
      }
    })
  let wanted =
    list.filter(needs, fn(n) {
      !string.starts_with(n, "drop:") && !string.starts_with(n, "old:")
    })
    |> list.unique
    |> list.sort(string.compare)
  let existing = imports_of(ctx)
  // Replace legacy `yumemi/auth_text` import with `yumemi_auth/text`.
  let rewritten =
    list.filter_map(ctx.module.imports, fn(definition) {
      let i = definition.definition
      case list.contains(old_modules, i.module) {
        True -> Ok(Edit(i.location.start, i.location.end, ""))
        False -> {
          let kept_values =
            list.filter(i.unqualified_values, fn(v) {
              !{
                list.contains(dropped, v.name)
                && v.alias == None
                && drops_here(i.module, v.name)
              }
              // `NoPageview` is the default of `gate.new`; its constructor is hidden in 1.0 (`gate.no_pageview()`)
              && !{
                i.module == "yumemi/gate"
                && v.name == "NoPageview"
                && v.alias == None
              }
            })
          case list.length(kept_values) == list.length(i.unqualified_values) {
            True -> Error(Nil)
            False ->
              Ok(Edit(
                i.location.start,
                i.location.end,
                import_text(i, kept_values),
              ))
          }
        }
      }
    })
  let already = fn(line: String) {
    list.any(existing, fn(i) {
      case line {
        "import yumemi_auth as auth" ->
          alias_of(i) == "auth" && i.module == "yumemi_auth"
        "import yumemi_auth/text as auth_text" ->
          alias_of(i) == "auth_text" && i.module == "yumemi_auth/text"
        _ -> "import " <> i.module == line
      }
    })
  }
  let fresh = list.filter(wanted, fn(line) { !already(line) })
  let insert = case fresh {
    [] -> []
    _ -> {
      let at = import_position(ctx)
      [Edit(at, at, string.join(fresh, "\n") <> "\n")]
    }
  }
  list.append(rewritten, insert)
}

/// Whether `name` should be dropped from `module`'s import list (only the builder's original module).
fn drops_here(module: String, name: String) -> Bool {
  case module {
    "yumemi/server" -> True
    _ ->
      list.any(rules(), fn(r) { r.variant == name && r.old_module == module })
  }
}

fn import_text(
  i: glance.Import,
  values: List(glance.UnqualifiedImport),
) -> String {
  let alias = case i.alias {
    Some(glance.Named(name)) -> " as " <> name
    _ -> ""
  }
  let one = fn(prefix: String, v: glance.UnqualifiedImport) {
    prefix
    <> v.name
    <> case v.alias {
      Some(a) -> " as " <> a
      None -> ""
    }
  }
  let items =
    list.append(
      list.map(i.unqualified_types, fn(v) { one("type ", v) }),
      list.map(values, fn(v) { one("", v) }),
    )
  case items {
    [] -> "import " <> i.module <> alias
    _ ->
      "import " <> i.module <> ".{" <> string.join(items, ", ") <> "}" <> alias
  }
}

/// Insertion point for added imports: line after the last import, or before the first definition.
fn import_position(ctx: Ctx) -> Int {
  // glance stores definitions in reverse order, so pick the max end offset rather than the head.
  let ends = list.map(ctx.module.imports, fn(d) { d.definition.location.end })
  case list.sort(ends, int_compare) |> list.reverse {
    [last, ..] -> last + 1
    [] -> {
      let starts =
        list.flatten([
          list.map(ctx.module.constants, fn(d) { d.definition.location.start }),
          list.map(ctx.module.functions, fn(d) { d.definition.location.start }),
          list.map(ctx.module.custom_types, fn(d) {
            d.definition.location.start
          }),
          list.map(ctx.module.type_aliases, fn(d) {
            d.definition.location.start
          }),
        ])
      case list.sort(starts, int_compare) {
        [first, ..] -> first
        [] -> 0
      }
    }
  }
}
