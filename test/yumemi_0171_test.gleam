//// Verifies that browser-bound `client.mjs` strips source comments, build path markers (`// public/build/…`),
//// and the leading `// GENERATED …` line (via esbuild `--minify-whitespace --legal-comments=none`).
//// Checks by re-running esbuild and comparing output to input (avoids false positives on `//` inside strings).

import gleeunit/should

@external(javascript, "./yumemi_0171_test_ffi.mjs", "client_comment_free")
fn client_comment_free(file: String) -> String

@external(javascript, "./yumemi_0171_test_ffi.mjs", "detector_self_check")
fn detector_self_check() -> String

/// Re-check allows `//` inside strings and detects line or block comments.
pub fn detector_tells_strings_from_comments_test() {
  detector_self_check() |> should.equal("")
}

/// Regenerated fixture `client.mjs` (`cms`) contains no comments.
pub fn cms_client_has_no_comments_test() {
  client_comment_free("gen/fixtures/cms/public/priv/static/_yumemi/client.mjs")
  |> should.equal("")
}

/// Regenerated fixture `client.mjs` (`article`) contains no comments.
pub fn article_client_has_no_comments_test() {
  client_comment_free(
    "gen/fixtures/article/public/priv/static/_yumemi/client.mjs",
  )
  |> should.equal("")
}

/// Regenerated fixture `client.mjs` (`article_domain`) contains no comments.
pub fn article_domain_client_has_no_comments_test() {
  client_comment_free(
    "gen/fixtures/article_domain/public/priv/static/_yumemi/client.mjs",
  )
  |> should.equal("")
}
