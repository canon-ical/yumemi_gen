//// Mapping table between builder functions (e.g. `entry.http`, `front.page`, `server.route`)
//// and their underlying record constructors (`Http(..)`, `Page(..)`, `Route(..)`).
//// Generated from the `pub fn` bodies of `yumemi` so the reader can fold builder expressions
//// into constructor expressions before parsing (`yumemi_gen/internal/builders`).

import gleam/option.{type Option, None, Some}

/// Constructor metadata: `variant` is the constructor name, `fields` lists `(field, default_expr)`
/// in declaration order (`""` means passed as a parameter), and `params` lists parameter field names.
pub type Ctor {
  Ctor(variant: String, params: List(String), fields: List(#(String, String)))
}

/// A single `with_*` builder step. If `wrap` is `"Some"`, the argument is wrapped as `Some(value)`.
pub type Step {
  Step(field: String, wrap: String)
}

pub fn constructor(name: String) -> Option(Ctor) {
  case name {
    "http" ->
      Some(
        Ctor("Http", ["name", "hosts", "prefix"], [
          #("name", ""),
          #("hosts", ""),
          #("prefix", ""),
          #("admit", "Authenticated"),
          #("subject", "AnySubject"),
          #("services", "ReadOnly"),
          #("pages", "AllPages"),
        ]),
      )
    "http_api" ->
      Some(
        Ctor("HttpApi", ["name", "hosts", "prefix", "credential"], [
          #("name", ""),
          #("hosts", ""),
          #("prefix", ""),
          #("admit", "Authenticated"),
          #("subject", "AnySubject"),
          #("services", "ReadOnly"),
          #("credential", ""),
          #("pages", "AllPages"),
        ]),
      )
    "order" ->
      Some(Ctor("Order", ["field"], [#("field", ""), #("within", "[]")]))
    "layout" ->
      Some(
        Ctor("Layout", ["sp"], [
          #("vars", "[]"),
          #("sp", ""),
          #("pc", "None"),
          #("tablet", "None"),
        ]),
      )
    "page" ->
      Some(
        Ctor("Page", ["layout", "sp"], [
          #("of", "None"),
          #("layout", ""),
          #("theme", "None"),
          #("vars", "[]"),
          #("sp", ""),
          #("pc", "None"),
          #("tablet", "None"),
        ]),
      )
    "frame" ->
      Some(
        Ctor("Frame", ["areas"], [
          #("areas", ""),
          #("placements", "[]"),
          #("cols", "[]"),
          #("rows", "[]"),
          #("template", "[]"),
          #("style", "[]"),
        ]),
      )
    "area" ->
      Some(
        Ctor("Area", ["name", "flow"], [
          #("name", ""),
          #("flow", ""),
          #("pin", "css.NoPin"),
          #("style", "[]"),
        ]),
      )
    "after" ->
      Some(Ctor("After", ["ok", "error"], [#("ok", ""), #("error", "")]))
    "reloads" ->
      Some(Ctor("Reloads", ["read", "on"], [#("read", ""), #("on", "")]))
    "document" ->
      Some(
        Ctor("Options", [], [
          #("front_matter", "False"),
          #("trim_lines", "False"),
          #("count_blanks", "False"),
          #(
            "headings",
            "[#(1, 1), #(2, 2), #(3, 3), #(4, 4), #(5, 5), #(6, 6)]",
          ),
          #("rules", "ThematicBreaks"),
          #("bullets", "[\"-\", \"*\", \"+\"]"),
          #("number_marks", "[\".\", \")\"]"),
          #("number_start", "True"),
          #("nesting", "True"),
          #("code_blocks", "True"),
          #("quotes", "True"),
          #("tables", "True"),
          #("line_breaks", "JoinLines(\"\\n\")"),
          #(
            "marks",
            "[\n      EscapeMark,\n      CodeMark,\n      StrongMark,\n      EmphasisMark,\n      AutolinkMark,\n      EntityMark,\n    ]",
          ),
          #("links", "SafeLinks"),
        ]),
      )
    "post" ->
      Some(
        Ctor("Options", [], [
          #("front_matter", "False"),
          #("trim_lines", "False"),
          #("count_blanks", "True"),
          #("headings", "[#(1, 2), #(2, 2), #(3, 3)]"),
          #("rules", "OnlyDashes"),
          #("bullets", "[\"-\", \"*\"]"),
          #("number_marks", "[\".\"]"),
          #("number_start", "True"),
          #("nesting", "False"),
          #("code_blocks", "False"),
          #("quotes", "False"),
          #("tables", "False"),
          #("line_breaks", "BreakLines"),
          #("marks", "[StrongMark]"),
          #("links", "WebLinks"),
        ]),
      )
    "outline" ->
      Some(
        Ctor("Options", [], [
          #("front_matter", "True"),
          #("trim_lines", "True"),
          #("count_blanks", "False"),
          #("headings", "[#(1, 1), #(2, 2), #(3, 3)]"),
          #("rules", "NoRules"),
          #("bullets", "[\"-\"]"),
          #("number_marks", "[\".\"]"),
          #("number_start", "False"),
          #("nesting", "False"),
          #("code_blocks", "False"),
          #("quotes", "False"),
          #("tables", "False"),
          #("line_breaks", "JoinLines(\"\")"),
          #("marks", "[]"),
          #("links", "NoLinks"),
        ]),
      )
    "part" ->
      Some(Ctor("Part", ["class"], [#("class", ""), #("attributes", "[]")]))
    "defaults" ->
      Some(
        Ctor("Defaults", ["background", "text", "accent"], [
          #("background", ""),
          #("text", ""),
          #("accent", ""),
          #("background_image", "None"),
        ]),
      )
    "new" ->
      Some(
        Ctor("Gate", ["sign_in"], [
          #("sign_in", ""),
          #("rules", "[]"),
          #("redirects", "[]"),
          #("csp", "[]"),
          #("pageview", "NoPageview"),
        ]),
      )
    "sign_in" ->
      Some(
        Ctor("SignIn", ["path"], [#("path", ""), #("fallback_origin", "\"\"")]),
      )
    "rule" ->
      Some(
        Ctor("Rule", ["pages", "checks"], [
          #("pages", ""),
          #("except", "[]"),
          #("checks", ""),
        ]),
      )
    "redirect" ->
      Some(
        Ctor("Redirect", ["pages", "when", "to"], [
          #("pages", ""),
          #("when", ""),
          #("to", ""),
        ]),
      )
    "csp" ->
      Some(
        Ctor("Csp", ["pages", "directives"], [
          #("pages", ""),
          #("directives", ""),
        ]),
      )
    "pageview" ->
      Some(
        Ctor("Pageview", ["pages", "fields", "sink"], [
          #("pages", ""),
          #("only", "[]"),
          #("fields", ""),
          #("sink", ""),
        ]),
      )
    "route" ->
      Some(
        Ctor("Route", ["service", "method", "path"], [
          #("service", ""),
          #("method", ""),
          #("path", ""),
        ]),
      )
    "internal" -> Some(Ctor("Internal", ["service"], [#("service", "")]))
    "alias" ->
      Some(
        Ctor("Alias", ["name", "service", "method", "path"], [
          #("name", ""),
          #("service", ""),
          #("method", ""),
          #("path", ""),
          #("credential", "Session"),
          #("external_id", "False"),
        ]),
      )
    "attached_alias" ->
      Some(
        Ctor("AttachedAlias", ["name", "attached", "method", "path"], [
          #("name", ""),
          #("attached", ""),
          #("method", ""),
          #("path", ""),
          #("credential", "Session"),
          #("who", "Anyone"),
        ]),
      )
    "attached" ->
      Some(
        Ctor("Attached", ["name", "method", "path"], [
          #("name", ""),
          #("method", ""),
          #("path", ""),
          #("who", "Anyone"),
        ]),
      )
    "cron" ->
      Some(
        Ctor("Cron", ["schedule", "jobs"], [#("schedule", ""), #("jobs", "")]),
      )
    "hook" ->
      Some(Ctor("Hook", ["name", "module"], [#("name", ""), #("module", "")]))
    "connector" ->
      Some(
        Ctor("Connector", ["name", "ports"], [#("name", ""), #("ports", "")]),
      )
    "read" ->
      Some(
        Ctor("Read", ["service", "query", "returns"], [
          #("service", ""),
          #("query", ""),
          #("args", "[]"),
          #("returns", ""),
          #("imports", "[]"),
        ]),
      )
    "manual_verb" ->
      Some(
        Ctor("ManualVerb", ["service", "name", "query"], [
          #("service", ""),
          #("name", ""),
          #("query", ""),
          #("args", "[]"),
          #("lock", "False"),
          #("checks", "[]"),
        ]),
      )
    "browser_cookie" ->
      Some(
        Ctor("BrowserCookie", ["cookie", "key_binding", "max_age_days"], [
          #("cookie", ""),
          #("key_binding", ""),
          #("max_age_days", ""),
          #("declarations", "[]"),
        ]),
      )
    "declaration" ->
      Some(
        Ctor("Declaration", ["kind", "claim", "max_age_days"], [
          #("kind", ""),
          #("claim", ""),
          #("max_age_days", ""),
          #("consent", "None"),
        ]),
      )
    "media" ->
      Some(
        Ctor("Media", ["path", "variants"], [
          #("path", ""),
          #("variants", ""),
          #("theme_background", "\"\""),
        ]),
      )
    "image_variant" ->
      Some(
        Ctor("ImageVariant", ["name", "width"], [
          #("name", ""),
          #("width", ""),
          #("height", "None"),
          #("fit", "ScaleDown"),
        ]),
      )
    "face_entry" ->
      Some(
        Ctor("FaceEntry", ["face", "module"], [#("face", ""), #("module", "")]),
      )
    "wake" ->
      Some(
        Ctor("Wake", ["service", "query"], [#("service", ""), #("query", "")]),
      )
    "quota" ->
      Some(
        Ctor("Quota", ["name", "services", "zone"], [
          #("name", ""),
          #("services", ""),
          #("party", "0"),
          #("browser", "0"),
          #("zone", ""),
        ]),
      )
    "challenge" ->
      Some(
        Ctor("Challenge", ["field", "secret", "provider"], [
          #("field", ""),
          #("secret", ""),
          #("provider", ""),
        ]),
      )
    "system" ->
      Some(
        Ctor("System", ["name", "methods"], [#("name", ""), #("methods", "")]),
      )
    "system_method" ->
      Some(
        Ctor("SystemMethod", ["name", "service", "fields"], [
          #("name", ""),
          #("service", ""),
          #("fields", ""),
        ]),
      )
    "blobs" ->
      Some(
        Ctor("Blobs", ["store"], [
          #("store", ""),
          #("record_party", "False"),
          #("orphan_hours", "24"),
          #("reclaim", "False"),
          #("access", "[]"),
        ]),
      )
    "blob_access" ->
      Some(
        Ctor("BlobAccess", ["kind", "service", "fields"], [
          #("kind", ""),
          #("service", ""),
          #("fields", ""),
        ]),
      )
    "edge" -> Some(Ctor("Edge", [], [#("images", "None"), #("cache", "None")]))
    "edge_cache" ->
      Some(
        Ctor("EdgeCache", ["env", "seconds"], [#("env", ""), #("seconds", "")]),
      )
    "seal" ->
      Some(
        Ctor("Seal", ["name", "kek", "dek"], [
          #("name", ""),
          #("kek", ""),
          #("previous", "None"),
          #("dek", ""),
        ]),
      )
    "look" ->
      Some(
        Ctor("Look", [], [
          #("heading", "fn(_) { no_part() }"),
          #("paragraph", "no_part()"),
          #("blank", "no_part()"),
          #("code", "no_part()"),
          #("code_frame", "None"),
          #("quote", "no_part()"),
          #("bullets", "no_part()"),
          #("numbered", "no_part()"),
          #("item", "no_part()"),
          #("table", "no_part()"),
          #("table_frame", "None"),
          #("header_cell", "no_part()"),
          #("cell", "no_part()"),
          #("rule", "no_part()"),
          #("strong", "no_part()"),
          #("emphasis", "no_part()"),
          #("code_span", "no_part()"),
          #("link", "no_part()"),
          #("spaces", "CollapseSpaces"),
        ]),
      )
    _ -> extra_constructor(name)
  }
}

pub fn step(name: String) -> Option(Step) {
  case name {
    "with_admit" -> Some(Step("admit", ""))
    "with_subjects" -> Some(Step("subject", ""))
    "with_services" -> Some(Step("services", ""))
    "with_pages" -> Some(Step("pages", ""))
    "within" -> Some(Step("within", ""))
    "with_layout_vars" -> Some(Step("vars", ""))
    "with_layout_pc" -> Some(Step("pc", "Some"))
    "with_layout_tablet" -> Some(Step("tablet", "Some"))
    "with_of" -> Some(Step("of", "Some"))
    "with_theme" -> Some(Step("theme", "Some"))
    "with_vars" -> Some(Step("vars", ""))
    "with_pc" -> Some(Step("pc", "Some"))
    "with_tablet" -> Some(Step("tablet", "Some"))
    "with_placements" -> Some(Step("placements", ""))
    "with_cols" -> Some(Step("cols", ""))
    "with_rows" -> Some(Step("rows", ""))
    "with_template" -> Some(Step("template", ""))
    "with_style" -> Some(Step("style", ""))
    "with_pin" -> Some(Step("pin", ""))
    "with_area_style" -> Some(Step("style", ""))
    "with_front_matter" -> Some(Step("front_matter", ""))
    "with_trim_lines" -> Some(Step("trim_lines", ""))
    "with_count_blanks" -> Some(Step("count_blanks", ""))
    "with_headings" -> Some(Step("headings", ""))
    "with_rules" -> Some(Step("rules", ""))
    "with_bullets" -> Some(Step("bullets", ""))
    "with_number_marks" -> Some(Step("number_marks", ""))
    "with_number_start" -> Some(Step("number_start", ""))
    "with_nesting" -> Some(Step("nesting", ""))
    "with_code_blocks" -> Some(Step("code_blocks", ""))
    "with_quotes" -> Some(Step("quotes", ""))
    "with_tables" -> Some(Step("tables", ""))
    "with_line_breaks" -> Some(Step("line_breaks", ""))
    "with_marks" -> Some(Step("marks", ""))
    "with_links" -> Some(Step("links", ""))
    "with_attributes" -> Some(Step("attributes", ""))
    "with_heading" -> Some(Step("heading", ""))
    "with_paragraph" -> Some(Step("paragraph", ""))
    "with_blank" -> Some(Step("blank", ""))
    "with_code" -> Some(Step("code", ""))
    "with_code_frame" -> Some(Step("code_frame", ""))
    "with_quote" -> Some(Step("quote", ""))
    "with_bullet_list" -> Some(Step("bullets", ""))
    "with_numbered" -> Some(Step("numbered", ""))
    "with_item" -> Some(Step("item", ""))
    "with_table" -> Some(Step("table", ""))
    "with_table_frame" -> Some(Step("table_frame", ""))
    "with_header_cell" -> Some(Step("header_cell", ""))
    "with_cell" -> Some(Step("cell", ""))
    "with_rule" -> Some(Step("rule", ""))
    "with_strong" -> Some(Step("strong", ""))
    "with_emphasis" -> Some(Step("emphasis", ""))
    "with_code_span" -> Some(Step("code_span", ""))
    "with_link" -> Some(Step("link", ""))
    "with_spaces" -> Some(Step("spaces", ""))
    "with_background_image" -> Some(Step("background_image", "Some"))
    "with_redirects" -> Some(Step("redirects", ""))
    "with_csp" -> Some(Step("csp", ""))
    "with_pageview" -> Some(Step("pageview", ""))
    "with_fallback_origin" -> Some(Step("fallback_origin", ""))
    "except" -> Some(Step("except", ""))
    "with_only" -> Some(Step("only", ""))
    "with_alias_credential" -> Some(Step("credential", ""))
    "with_external_id" -> Some(Step("external_id", ""))
    "with_alias_who" -> Some(Step("who", ""))
    "with_who" -> Some(Step("who", ""))
    "with_read_args" -> Some(Step("args", ""))
    "with_read_imports" -> Some(Step("imports", ""))
    "with_read_hook" -> Some(Step("hook", ""))
    "with_verb_args" -> Some(Step("args", ""))
    "with_verb_lock" -> Some(Step("lock", ""))
    "with_verb_checks" -> Some(Step("checks", ""))
    "with_declarations" -> Some(Step("declarations", ""))
    "with_consent" -> Some(Step("consent", "Some"))
    "with_theme_background" -> Some(Step("theme_background", ""))
    "with_height" -> Some(Step("height", "Some"))
    "with_fit" -> Some(Step("fit", ""))
    "with_party_limit" -> Some(Step("party", ""))
    "with_browser_limit" -> Some(Step("browser", ""))
    "with_record_party" -> Some(Step("record_party", ""))
    "with_orphan_hours" -> Some(Step("orphan_hours", ""))
    "with_reclaim" -> Some(Step("reclaim", ""))
    "with_blob_access" -> Some(Step("access", ""))
    "with_images" -> Some(Step("images", "Some"))
    "with_edge_cache" -> Some(Step("cache", "Some"))
    "with_previous_kek" -> Some(Step("previous", "Some"))
    _ -> extra_step(name)
  }
}

/// Whether `name` is a recognized builder step (table steps, `yumemi_auth` steps, or special-cased steps).
pub fn is_known_step(name: String) -> Bool {
  case step(name) {
    Some(_) -> True
    None ->
      case name {
        "with_route_credential"
        | "with_read_hook"
        | "with_gate_layout"
        | "with_argon2"
        | "with_lockout"
        | "with_length"
        | "with_text"
        | "with_reasons"
        | "with_hide_links" -> True
        _ -> False
      }
  }
}

/// Constructors from `yumemi_auth` (`idp`, `auth`, `text`). `idp.new` is keyed as `"idp_new"` to avoid clashing with `gate.new`.
fn extra_constructor(name: String) -> Option(Ctor) {
  let human_all =
    "[SignUpGate, SignInGate, ResetRequestGate, VerifyResendGate, ResetResendGate, PhoneSendGate, PhoneResendGate]"
  case name {
    "idp_new" ->
      Some(
        Ctor("Auth", ["host", "cookie", "methods", "same_email", "brand"], [
          #("host", ""),
          #("cookie", ""),
          #("methods", ""),
          #("same_email", ""),
          #("phone", "None"),
          #("mail", "None"),
          #("human", "None"),
          #("session_days", "7"),
          #("clients", "[]"),
          #("no_subject", "Refuse"),
          #("names", "[]"),
          #("brand", ""),
          #("texts", "Texts(base: \"ja\", overrides: [])"),
          #("security_txt", "None"),
          #("short_tokens", "None"),
        ]),
      )
    "mail" ->
      Some(
        Ctor("Mail", ["binding", "from"], [
          #("binding", ""),
          #("from", ""),
          #("daily_budget", "200"),
          #("zone", "\"UTC\""),
        ]),
      )
    "human_check" ->
      Some(
        Ctor("HumanCheck", ["site_key"], [
          #("on", human_all),
          #("site_key", ""),
        ]),
      )
    "firebase_phone" ->
      Some(
        Ctor(
          "FirebasePhone",
          [
            "project_id",
            "api_key",
            "daily_budget",
            "allowed_prefixes",
            "required",
          ],
          [
            #("project_id", ""),
            #("api_key", ""),
            #("daily_budget", ""),
            #("allowed_prefixes", ""),
            #("required", ""),
            #("after_email", "False"),
            #("test_numbers", "None"),
          ],
        ),
      )
    "dcr_client" ->
      Some(
        Ctor("Dcr", ["entries", "redirects"], [
          #("entries", ""),
          #("redirects", ""),
        ]),
      )
    "cimd_client" ->
      Some(
        Ctor("Cimd", ["entries", "redirects"], [
          #("entries", ""),
          #("redirects", ""),
          #("refuse_domains", "[]"),
        ]),
      )
    "static_client" ->
      Some(
        Ctor("Static", ["id", "name", "redirects", "entries"], [
          #("id", ""),
          #("name", ""),
          #("redirects", ""),
          #("secret", "None"),
          #("entries", ""),
        ]),
      )
    "identity_relay" ->
      Some(
        Ctor(
          "IdentityClient",
          ["path", "client_id", "client_secret", "redirect_uri"],
          [
            #("path", ""),
            #("client_id", ""),
            #("client_secret", ""),
            #("redirect_uri", ""),
          ],
        ),
      )
    "brand" ->
      Some(
        Ctor("Brand", ["name", "face"], [
          #("name", ""),
          #("face", ""),
          #("logo", "None"),
          #("gate_layout", "False"),
          #("css", "None"),
        ]),
      )
    "security_txt" ->
      Some(
        Ctor("SecurityTxt", ["contact", "expires"], [
          #("contact", ""),
          #("expires", ""),
          #("languages", "\"en\""),
        ]),
      )
    "short_tokens" ->
      Some(
        Ctor("ShortTokens", ["kek"], [
          #("kek", ""),
          #("exchange", "None"),
          #("viewer", "None"),
        ]),
      )
    "token_exchange" ->
      Some(
        Ctor("TokenExchange", ["typ", "actor", "audience"], [
          #("typ", ""),
          #("ttl_seconds", "300"),
          #("actor", ""),
          #("audience", ""),
        ]),
      )
    "signed_redirect" ->
      Some(
        Ctor("ViewerToken", ["domain_env", "callback_path", "typ"], [
          #("domain_env", ""),
          #("callback_path", ""),
          #("typ", ""),
          #("ttl_seconds", "300"),
          #("endpoint_path", "\"/oauth/viewer\""),
        ]),
      )
    "default_password" ->
      Some(
        Ctor("PasswordPolicy", [], [
          #("memory_kib", "19456"),
          #("iterations", "2"),
          #("parallelism", "1"),
          #("lock_failures", "5"),
          #("lock_seconds", "900"),
          #("min_length", "6"),
          #("max_length", "256"),
          #("require_letter_and_digit", "True"),
        ]),
      )
    "call_port" ->
      Some(
        Ctor("AuthCall", ["name", "method"], [
          #("name", ""),
          #("method", ""),
        ]),
      )
    "task_port" ->
      Some(
        Ctor("AuthTask", ["name", "method"], [
          #("name", ""),
          #("method", ""),
        ]),
      )
    "reason_banner" ->
      Some(
        Ctor("ReasonBanner", ["key", "message"], [
          #("key", ""),
          #("message", ""),
          #("hide_links", "[]"),
        ]),
      )
    "ja" -> Some(Ctor("Texts", [], [#("base", "\"ja\""), #("overrides", "[]")]))
    "en" -> Some(Ctor("Texts", [], [#("base", "\"en\""), #("overrides", "[]")]))
    _ -> None
  }
}

fn extra_step(name: String) -> Option(Step) {
  case name {
    "with_phone" -> Some(Step("phone", "Some"))
    "with_mail" -> Some(Step("mail", "Some"))
    "with_human" -> Some(Step("human", "Some"))
    "with_session_days" -> Some(Step("session_days", ""))
    "with_clients" -> Some(Step("clients", ""))
    "with_no_subject" -> Some(Step("no_subject", ""))
    "with_names" -> Some(Step("names", ""))
    "with_texts" -> Some(Step("texts", ""))
    "with_security_txt" -> Some(Step("security_txt", "Some"))
    "with_short_tokens" -> Some(Step("short_tokens", "Some"))
    "with_daily_budget" -> Some(Step("daily_budget", ""))
    "with_zone" -> Some(Step("zone", ""))
    "with_gates" -> Some(Step("on", ""))
    "with_after_email" -> Some(Step("after_email", ""))
    "with_test_numbers" -> Some(Step("test_numbers", "Some"))
    "with_client_secret" -> Some(Step("secret", "Some"))
    "with_refuse_domains" -> Some(Step("refuse_domains", ""))
    "with_logo" -> Some(Step("logo", "Some"))
    "with_custom_css" -> Some(Step("css", "Some"))
    "with_languages" -> Some(Step("languages", ""))
    "with_token_exchange" -> Some(Step("exchange", "Some"))
    "with_signed_redirect" -> Some(Step("viewer", "Some"))
    "with_ttl_seconds" -> Some(Step("ttl_seconds", ""))
    "with_redirect_ttl_seconds" -> Some(Step("ttl_seconds", ""))
    "with_redirect_endpoint_path" -> Some(Step("endpoint_path", ""))
    "with_require_letter_and_digit" ->
      Some(Step("require_letter_and_digit", ""))
    _ -> None
  }
}
