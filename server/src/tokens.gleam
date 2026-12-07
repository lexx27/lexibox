//// Every secret this app generates or stores (login codes and session
//// tokens) goes through here. They're only ever stored hashed.

import gleam/bit_array
import gleam/crypto
import gleam/int
import gleam/string

/// A random 6-digit login code, zero-padded (e.g. `"004821"`).
pub fn six_digit_code() -> String {
  let assert <<n:size(32)>> = crypto.strong_random_bytes(4)
  { n % 1_000_000 }
  |> int.to_string
  |> string.pad_start(to: 6, with: "0")
}

/// An opaque, URL-safe token: what goes in the signed cookie.
pub fn session_token() -> String {
  crypto.strong_random_bytes(32)
  |> bit_array.base64_url_encode(False)
}

/// Hex SHA-256, for storing codes and tokens at rest.
pub fn hash(secret: String) -> String {
  crypto.hash(crypto.Sha256, bit_array.from_string(secret))
  |> bit_array.base16_encode
}
