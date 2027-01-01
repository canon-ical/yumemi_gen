//// MCP projection of HTTP entries: entries configured with `credential: SessionMcp` expose `<prefix>/_yumemi/mcp`,
//// turning every reachable service into an MCP tool without extra declarations and applying the same validation checks.
//// Generation, parity, and endpoint behavior are exercised by `yumemi_mcp_check.mjs`.

import gleam/list
import gleam/string
import gleeunit/should
import yumemi_gen/internal/emit/mcp

@external(javascript, "./yumemi_mcp_test_ffi.mjs", "mcp_check")
fn mcp_check() -> String

@external(javascript, "./yumemi_mcp_test_ffi.mjs", "fail_closed_check")
fn fail_closed_check() -> String

/// Checks code generation, HTTP/MCP parity (`{class, code, body}`), tool set membership, error handling, endpoints, and grants.
pub fn http_and_mcp_answer_the_same_test() {
  let out = mcp_check()
  string.split(out, "\n")
  |> list.filter(fn(line) { !string.starts_with(line, "ok ") })
  |> should.equal([])
  string.split(out, "\n")
  |> list.length
  |> should.equal(73)
}

/// Fail-closed checks: rows from `grant_resolve` missing `revoked_at` or `credential_floor` return 401,
/// routes excluded by `route_skip` are omitted from MCP tools, and `_idempotency_key` treats `null` as absent
/// while rejecting non-string values with 400.
pub fn mcp_fails_closed_test() {
  let out = fail_closed_check()
  string.split(out, "\n")
  |> list.filter(fn(line) { !string.starts_with(line, "ok ") })
  |> should.equal([])
  string.split(out, "\n")
  |> list.length
  |> should.equal(24)
}

/// `description` extracts the first paragraph of `////` doc comments (ending at an empty `////` line, joining lines with spaces).
pub fn description_is_the_first_paragraph_test() {
  "//// Publish a draft.\n//// It becomes public.\n////\n//// Notes for the designer.\nimport x\n"
  |> mcp.description
  |> should.equal("Publish a draft. It becomes public.")
  "import x\n" |> mcp.description |> should.equal("")
}

/// `description` is truncated at 1,000 characters.
pub fn description_is_cut_at_1000_characters_test() {
  { "//// " <> string.repeat("あ", 1200) <> "\n" }
  |> mcp.description
  |> string.length
  |> should.equal(1000)
}
