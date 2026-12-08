//// People who can sign in. Everyone sees and edits the same inventory.

import gleam/dynamic/decode.{type Decoder}
import gleam/json.{type Json}
import gleam/string

pub type User {
  User(id: String, email: String)
}

/// Loose on purpose: the code we email is the real check.
pub fn looks_like_email(email: String) -> Bool {
  case string.split(email, "@") {
    [local, domain] -> local != "" && string.contains(domain, ".")
    _ -> False
  }
}

/// Emails are compared case-insensitively and without stray spaces.
pub fn normalise_email(email: String) -> String {
  email |> string.trim |> string.lowercase
}

/// A pasted or typed code may come as "123 456" or "123-456": only the
/// digits count, so formatting never costs one of the few tries.
pub fn normalise_code(code: String) -> String {
  code |> string.replace(" ", "") |> string.replace("-", "") |> string.trim
}

pub fn user_to_json(user: User) -> Json {
  json.object([
    #("id", json.string(user.id)),
    #("email", json.string(user.email)),
  ])
}

pub fn user_decoder() -> Decoder(User) {
  use id <- decode.field("id", decode.string)
  use email <- decode.field("email", decode.string)
  decode.success(User(id:, email:))
}
