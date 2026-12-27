import gleam/option.{None}
import yumemi/front/theme

pub const lang: String = "ja"

pub const title: String = "both targets fixture"

pub fn theme() -> theme.Defaults {
  theme.defaults(background: "#FAF7F0", text: "#3D2419", accent: "#A93632")
}

pub const stylesheets: List(String) = ["/fixture.css"]
