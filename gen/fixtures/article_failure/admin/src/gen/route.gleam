//// GENERATED from admin/src/pages/**/page.gleam [sha256:745148b11810] — do not edit

/// The closed enum of the face's Pages (the targets of `live.GoTo` in interactive Components).
pub type Route {
  Top
}

pub type PageRoute {
  PageRoute(route: Route, path: String)
}

pub const routes: List(PageRoute) = [
  PageRoute(route: Top, path: "/top"),
]
