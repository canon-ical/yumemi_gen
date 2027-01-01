//// Unit tests for `yumemi_gen/migrate` (converting legacy declarations to 1.0 builder declarations).
//// All inputs are self-contained strings with no external file dependencies.

import gleam/list
import gleam/string
import yumemi_gen/migrate

fn migrated(source: String) -> String {
  case migrate.migrate_source(source) {
    Ok(text) -> text
    Error(detail) -> panic as detail
  }
}

fn has(text: String, part: String) -> Bool {
  string.contains(text, part)
}

pub fn entry_test() {
  let out =
    migrated(
      "import yumemi/entry.{type Entry, Anonymous, AnySubject, Http, HttpApi}

pub const entries: List(Entry(Subject, Host)) = [
  Http(
    name: \"api\",
    hosts: [ApiHost],
    prefix: \"/api\",
    admit: Anonymous,
    subject: AnySubject,
    services: All,
    pages: NoPages,
  ),
  HttpApi(
    name: \"b\",
    hosts: [BHost],
    prefix: \"/b\",
    credential: Session,
    admit: Authenticated,
    subject: AnySubject,
    services: ReadOnly,
    pages: AllPages,
  ),
]
",
    )
  assert has(out, "pub fn entries() -> List(Entry(Subject, Host)) {")
  assert has(out, "entry.http(\"api\", [ApiHost], \"/api\")")
  assert has(out, "|> entry.with_admit(Anonymous)")
  assert has(out, "|> entry.with_services(All)")
  assert has(out, "|> entry.with_pages(NoPages)")
  assert has(out, "entry.http_api(\"b\", [BHost], \"/b\", Session)")
  // Do not emit builder calls for fields matching their defaults.
  assert !has(out, "with_subjects")
  assert !has(out, "Authenticated)")
  assert !has(out, "AllPages")
  // Constructor imports are removed while type imports remain.
  assert has(out, "import yumemi/entry.{type Entry, Anonymous, AnySubject}")
}

pub fn server_test() {
  let out =
    migrated(
      "import gleam/option.{None, Some}
import yumemi/server.{Get, Post}

pub const routes: List(server.Route) = [
  server.Route(service: \"file_delete\", method: Post, path: \"/api/x/:id\"),
  server.RouteVia(
    service: \"feed\",
    method: Get,
    path: \"/v1/feed\",
    credential: server.ApiKey(per_minute: 60),
  ),
  server.Internal(service: \"sweep\"),
]

pub const reads: List(server.ManualRead) = [
  server.Read(
    service: \"worktree_read\",
    query: \"files\",
    args: [#(\"worktree\", \"WorktreeId\")],
    returns: \"List(file.File)\",
    imports: [],
  ),
  server.ManualRead(
    service: \"hooked\",
    query: \"q\",
    args: [],
    returns: \"Int\",
    imports: [],
    hook: \"h\",
  ),
]

pub const media: server.Media = server.Media(
  path: \"/media\",
  variants: [
    server.ImageVariant(name: \"w1\", width: 1, height: Some(2), fit: server.ScaleDown),
  ],
  theme_background: \"w1\",
)

pub const kinds: List(String) = [\"a\", \"b\"]
",
    )
  assert has(out, "pub fn routes() -> List(server.Route) {")
  assert has(out, "server.route(\"file_delete\", Post, \"/api/x/:id\")")
  assert has(out, "server.route(\"feed\", Get, \"/v1/feed\")")
  assert has(
    out,
    "|> server.with_route_credential(server.ApiKey(per_minute: 60))",
  )
  assert has(out, "server.internal(\"sweep\")")
  assert has(out, "|> server.with_read_args([#(\"worktree\", \"WorktreeId\")])")
  assert has(out, "|> server.with_read_hook(\"h\")")
  assert has(out, "server.image_variant(\"w1\", 1)")
  assert has(out, "|> server.with_height(2)")
  // Do not emit `with_fit` for the default `fit`.
  assert !has(out, "with_fit")
  assert has(out, "|> server.with_theme_background(\"w1\")")
  // Constants without legacy constructors are left untouched.
  assert has(out, "pub const kinds: List(String) = [\"a\", \"b\"]")
}

pub fn auth_connectors_split_test() {
  let out =
    migrated(
      "import yumemi/server.{Verification, Unlink}

pub const connectors: List(server.Connector) = [
  server.Connector(name: \"idp\", ports: [
    server.AuthCall(name: \"party_info\", method: PartyInfo),
    server.AuthTask(name: \"unlink\", method: Unlink),
  ]),
  server.Connector(name: \"mail\", ports: [server.Send(name: \"s\")]),
]
",
    )
  assert has(out, "pub fn auth_connectors() -> List(auth.Connector) {")
  assert has(out, "auth.connector(\"idp\", [")
  assert has(out, "auth.call_port(\"party_info\", auth.PartyInfo)")
  assert has(out, "auth.task_port(\"unlink\", auth.Unlink)")
  assert has(out, "import yumemi_auth as auth")
  // Non-Auth ports stay in `connectors`.
  assert has(out, "pub fn connectors() -> List(server.Connector) {")
  assert has(out, "server.connector(\"mail\", [server.Send(name: \"s\")])")
  assert !has(out, "server.AuthCall")
}

pub fn auth_declaration_test() {
  let out =
    migrated(
      "import gleam/option.{None, Some}
import yumemi/auth_text
import yumemi/server

pub const auth: server.Auth = server.Auth(
  host: server.SharedHost(entry: \"web\"),
  cookie: server.HostOnly,
  methods: [server.Password(policy: server.default_password), server.Google],
  same_email: server.Merge,
  phone: None,
  mail: Some(server.Mail(binding: \"MAIL\", from: \"FROM\", daily_budget: 500, zone: \"UTC\")),
  human: None,
  session_days: 7,
  clients: [],
  no_subject: server.SendTo(path: \"/welcome\"),
  names: [server.ShowLogin],
  brand: server.GateBrand(name: \"App\", face: \"web\", logo: Some(\"l.svg\"), css: Some(\"g.css\")),
  texts: auth_text.Texts(..auth_text.ja, viewer_sign_in_lead: Some(\"Hi\"), sign_in_title: \"Sign in\"),
  security_txt: None,
  short_tokens: Some(server.ShortTokens(
    kek: \"KEK\",
    exchange: None,
    viewer: Some(server.ViewerToken(domain_env: \"D\", callback_path: \"/cb\", typ: \"t+jwt\", ttl_seconds: 120)),
  )),
)
",
    )
  assert has(out, "pub fn auth() -> idp.Config {")
  assert has(
    out,
    "idp.new(host: idp.SharedHost(entry: \"web\"), cookie: idp.HostOnly",
  )
  assert has(out, "idp.Password(policy: idp.default_password())")
  assert has(out, "|> idp.with_mail(")
  assert has(out, "idp.mail(binding: \"MAIL\", from: \"FROM\")")
  assert has(out, "|> idp.with_daily_budget(500)")
  assert has(out, "|> idp.with_no_subject(idp.SendTo(path: \"/welcome\"))")
  assert has(out, "idp.brand(name: \"App\", face: \"web\")")
  assert has(out, "|> idp.with_gate_layout()")
  assert has(out, "|> idp.with_custom_css(\"g.css\")")
  assert has(out, "auth_text.ja()")
  assert has(out, "|> auth_text.with_redirect_sign_in_lead(\"Hi\")")
  assert has(out, "|> auth_text.with_sign_in_title(\"Sign in\")")
  assert has(
    out,
    "idp.signed_redirect(domain_env: \"D\", callback_path: \"/cb\", typ: \"t+jwt\")",
  )
  assert has(out, "|> idp.with_redirect_ttl_seconds(120)")
  assert has(out, "import yumemi_auth/text as auth_text")
  assert has(out, "import yumemi_auth/idp")
  assert !has(out, "import yumemi/auth_text")
  // Do not emit a setter for the default `session_days: 7`.
  assert !has(out, "with_session_days")
}

pub fn gate_and_theme_test() {
  let out =
    migrated(
      "import yumemi/front/theme
import yumemi/gate.{Exact, Gate, Rule, SignIn}
import gleam/option.{None, Some}

pub const gate: gate.Gate = Gate(
  sign_in: SignIn(path: \"/auth/sign-in\", fallback_origin: \"\"),
  rules: [Rule(pages: [Exact(\"/x\")], except: [], checks: [])],
  redirects: [],
  csp: [],
  pageview: gate.NoPageview,
)

pub const theme: theme.Defaults = theme.Defaults(
  background: \"#fff\",
  text: \"#000\",
  accent: \"#f00\",
  background_image: Some(\"bg.png\"),
)
",
    )
  assert has(out, "pub fn gate() -> gate.Gate {")
  assert has(out, "gate.new(gate.sign_in(\"/auth/sign-in\"))")
  assert has(out, "|> gate.with_rules([gate.rule([Exact(\"/x\")], [])])")
  assert !has(out, "with_redirects")
  assert !has(out, "with_pageview")
  assert has(out, "pub fn theme() -> theme.Defaults {")
  assert has(
    out,
    "theme.defaults(background: \"#fff\", text: \"#000\", accent: \"#f00\")",
  )
  assert has(out, "|> theme.with_background_image(\"bg.png\")")
}

pub fn front_test() {
  let out =
    migrated(
      "import gleam/option.{None, Some}
import yumemi/front.{type Page, Area, Frame, Page}
import yumemi/front/css

pub const page: Page(service.Service, blocks.Block) = Page(
  of: Some(service.Home),
  layout: layout.www,
  theme: Some(\"page_theme\"),
  vars: [],
  sp: Frame(
    areas: [
      Area(name: \"page\", flow: css.Stack(gap: css.Px(0.0)), pin: css.NoPin, style: style.page),
    ],
    placements: [],
    cols: [],
    rows: [],
    template: [],
  ),
  pc: None,
  tablet: None,
)
",
    )
  assert has(out, "pub fn page() -> Page(service.Service, blocks.Block) {")
  assert has(out, "front.page(layout.www, front.frame([")
  assert has(out, "front.area(\"page\", css.Stack(gap: css.Px(0.0)))")
  assert has(out, "|> front.with_area_style(style.page)")
  assert has(out, "|> front.with_of(service.Home)")
  assert has(out, "|> front.with_theme(\"page_theme\")")
  // Do not emit setters for default values (empty lists, `None`, `NoPin`).
  assert !has(out, "with_pc")
  assert !has(out, "with_cols")
  assert !has(out, "with_pin")
  assert has(out, "import yumemi/front.{type Page}")
}

pub fn live_and_markdown_test() {
  let out =
    migrated(
      "import yumemi/front/live
import yumemi/front/markdown

pub fn component() {
  #(
    live.After(ok: live.Stay, error: live.Stay),
    live.Reloads(read: service.Title, on: [title.Slug]),
  )
}

pub fn options() {
  markdown.Options(
    front_matter: False,
    trim_lines: False,
    count_blanks: True,
    headings: [#(1, 2), #(2, 2), #(3, 3)],
    rules: markdown.OnlyDashes,
    bullets: [\"-\", \"*\"],
    number_marks: [\".\"],
    number_start: True,
    nesting: False,
    code_blocks: False,
    quotes: False,
    tables: False,
    line_breaks: markdown.BreakLines,
    marks: [markdown.StrongMark],
    links: markdown.WebLinks,
  )
}

pub fn part() {
  markdown.Part(class: css.class([]), attributes: [])
}
",
    )
  assert has(out, "live.after(ok: live.Stay, error: live.Stay)")
  assert has(out, "live.reloads(read: service.Title, on: [title.Slug])")
  // Matches `post()` defaults, so use `markdown.post()` with no extra setters.
  assert has(out, "markdown.post()")
  assert !has(out, "markdown.document()")
  assert has(out, "markdown.part(css.class([]))")
}

pub fn reference_follows_conversion_test() {
  let assert Ok(done) =
    migrate.migrate_files([
      #(
        "/p/web/src/layout.gleam",
        "import yumemi/front.{Frame, Layout}

pub const www: Layout(a, b) = Layout(vars: [], sp: Frame(areas: [], placements: [], cols: [], rows: [], template: []), pc: None, tablet: None)
",
      ),
      #(
        "/p/web/src/pages/page.gleam",
        "import layout
import yumemi/front.{Page}

pub const home: Page(a, b) = Page(of: None, layout: layout.www, theme: None, vars: [], sp: layout.sp, pc: None, tablet: None)

pub const alias = layout.www

pub fn use_it() { layout.www }
",
      ),
    ])
  let assert [#(_, layout_text), #(_, page_text)] = done
  assert has(layout_text, "pub fn www() -> Layout(a, b) {")
  assert has(layout_text, "front.layout(front.frame([]))")
  // References from other files become function calls, and constants referencing them become functions too.
  assert has(page_text, "front.page(layout.www(), layout.sp)")
  assert has(page_text, "pub fn alias() {")
  assert has(page_text, "layout.www()")
  assert has(page_text, "pub fn use_it() {")
}

pub fn idempotent_and_deterministic_test() {
  let source =
    "import yumemi/entry.{type Entry, Http}

pub const entries: List(Entry(S, H)) = [
  Http(name: \"a\", hosts: [], prefix: \"/a\", admit: Anonymous, subject: AnySubject, services: ReadOnly, pages: AllPages),
]
"
  let once = migrated(source)
  assert once == migrated(source)
  assert migrated(once) == once
  // Existing 1.0 builder declarations are returned unchanged.
  let already =
    "import yumemi/entry

pub fn entries() {
  [entry.http(\"a\", [], \"/a\")]
}
"
  assert migrated(already) == already
}

pub fn unsupported_shape_names_the_declaration_test() {
  let result =
    migrate.migrate_source(
      "import yumemi/entry.{Http}

pub const entries = [Http(name: \"a\", prefix: \"/a\")]
",
    )
  let assert Error(detail) = result
  assert has(detail, "entries")
  assert has(detail, "hosts")
  let bad_field =
    migrate.migrate_source(
      "import yumemi/gate.{Rule}

pub const r = Rule(pages: [], checks: [], bogus: 1)
",
    )
  let assert Error(detail2) = bad_field
  assert list.any(["bogus"], fn(word) { has(detail2, word) })
}
