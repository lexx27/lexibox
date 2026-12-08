//// People who can sign in. Each sees only the places given to them
//// (`inventory.visible`).

import gleam/dynamic/decode.{type Decoder}
import gleam/json.{type Json}
import gleam/string
import shared/inventory.{type Access, Above, Given, NoAccess}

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

/// Someone else, and how they see one place: its "Who can see this" page.
pub type Sharing {
  Sharing(id: String, email: String, access: Access)
}

pub fn sharing_to_json(sharing: Sharing) -> Json {
  json.object([
    #("id", json.string(sharing.id)),
    #("email", json.string(sharing.email)),
    #(
      "access",
      json.string(case sharing.access {
        Given -> "given"
        Above -> "above"
        NoAccess -> "none"
      }),
    ),
  ])
}

pub fn sharing_decoder() -> Decoder(Sharing) {
  use id <- decode.field("id", decode.string)
  use email <- decode.field("email", decode.string)
  use access <- decode.field("access", {
    use access <- decode.then(decode.string)
    case access {
      "given" -> decode.success(Given)
      "above" -> decode.success(Above)
      _ -> decode.success(NoAccess)
    }
  })
  decode.success(Sharing(id:, email:, access:))
}
