//// Input hash helper: returns the first 12 hex digits of SHA-256 so it fits on one header line.

@external(javascript, "./digest_ffi.mjs", "sha256_short")
pub fn short(text: String) -> String
