//// Media variants — generates `src/gen/media.gleam` per frontend from `pub const media: Media`
//// in `src/server.gleam`: a closed `Variant` enum and a `url` helper that percent-encodes each
//// `/`-delimited blob key segment and appends `?v=<name>`. Delivery (serving, edge caching, purge)
//// stays with the app. Emits nothing when `media` is undeclared. Name collisions, spelling, and
//// `theme_background` checks live in `reader/cms` (Article 39).

import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import yumemi_gen/internal/digest
import yumemi_gen/internal/emit/hash
import yumemi_gen/internal/emit/types.{type File, File}
import yumemi_gen/internal/model
import yumemi_gen/internal/naming

pub fn emit(
  app: model.App,
  face_name: String,
  hashes: hash.Hashes,
) -> List(File) {
  case app.server.media {
    None -> []
    Some(media) -> [
      File(path: face_name <> "/src/gen/media.gleam", text: text(media, hashes)),
    ]
  }
}

fn text(media: model.Media, hashes: hash.Hashes) -> String {
  let variants =
    list.map(media.variants, fn(variant) {
      #(naming.pascal(variant.name), variant)
    })
  "//// GENERATED from src/server.gleam (media) [sha256:"
  <> digest.short(hash.entry(hashes) <> string.inspect(media))
  <> "] — do not edit\n"
  <> "//// Image variants and their URLs (`"
  <> media.path
  <> "/<key>?v=<name>`). The page's theme background image is `"
  <> media.theme_background
  <> "`.\n\n"
  <> "import gleam/list\n"
  <> "import gleam/string\n"
  <> "import gleam/uri\n"
  <> "import yumemi/blob.{type Blob}\n"
  <> "import yumemi/front/el\n\n"
  <> "pub type Variant {\n"
  <> string.concat(
    list.map(variants, fn(pair) {
      let #(name, variant) = pair
      "  /// "
      <> int.to_string(variant.width)
      <> case variant.height {
        Some(height) -> "×" <> int.to_string(height)
        None -> ""
      }
      <> ", "
      <> variant.fit
      <> "\n  "
      <> name
      <> "\n"
    }),
  )
  <> "}\n\n"
  <> "/// The variant used for the page's theme background image.\n"
  <> "pub const theme_background: Variant = "
  <> naming.pascal(media.theme_background)
  <> "\n\n"
  <> "pub fn name(variant: Variant) -> String {\n"
  <> "  case variant {\n"
  <> string.concat(
    list.map(variants, fn(pair) {
      "    " <> pair.0 <> " -> \"" <> { pair.1 }.name <> "\"\n"
    }),
  )
  <> "  }\n}\n\n"
  <> "/// The src of `el.img`.\n"
  <> "pub fn src(blob: Blob, variant: Variant) -> el.Src {\n"
  <> "  el.media_src(url(blob, variant))\n"
  <> "}\n\n"
  <> "/// Splits the blob key on `/` and percent-encodes each segment (`+` too, as `%2B`).\n"
  <> "pub fn url(blob: Blob, variant: Variant) -> String {\n"
  <> "  let key =\n"
  <> "    blob.to_string(blob)\n"
  <> "    |> string.split(on: \"/\")\n"
  <> "    |> list.map(fn(segment) {\n"
  <> "      uri.percent_encode(segment) |> string.replace(each: \"+\", with: \"%2B\")\n"
  <> "    })\n"
  <> "    |> string.join(with: \"/\")\n"
  <> "  \""
  <> media.path
  <> "/\" <> key <> \"?v=\" <> name(variant)\n"
  <> "}\n"
}
