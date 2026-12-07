//// What every handler builds on: `Context`, the session cookie, and the
//// `use` guards a handler chains at its top, in this order: method,
//// `require_user`, then the body.

import config.{type Config}
import gleam/dynamic/decode
import gleam/json
import gleam/result
import login
import shared/account.{type User}
import sqlight
import wisp.{type Request, type Response}

pub type Context {
  Context(db: sqlight.Connection, config: Config, static_directory: String)
}

pub const session_cookie = "session"

pub fn require_user(
  req: Request,
  ctx: Context,
  next: fn(User) -> Response,
) -> Response {
  let user =
    wisp.get_cookie(req, session_cookie, wisp.Signed)
    |> result.try(login.current_user(ctx.db, _))
  case user {
    Ok(user) -> next(user)
    Error(Nil) -> wisp.response(401)
  }
}

/// The JSON body, or 400 `invalid_body` when it doesn't match.
pub fn decode_body(
  req: Request,
  decoder: decode.Decoder(a),
  next: fn(a) -> Response,
) -> Response {
  use body <- wisp.require_json(req)
  case decode.run(body, decoder) {
    Ok(value) -> next(value)
    Error(_) -> error(400, "invalid_body")
  }
}

/// A JSON error the client can branch on: `{"error": "code"}`.
pub fn error(status: Int, code: String) -> Response {
  json.object([#("error", json.string(code))])
  |> json.to_string
  |> wisp.json_response(status)
}

pub fn json_ok(value: json.Json) -> Response {
  value |> json.to_string |> wisp.json_response(200)
}
