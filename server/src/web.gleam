//// What every handler builds on: `Context`, the session cookie, and the
//// `use` guards a handler chains at its top, in this order: method,
//// `require_user` (or `require_admin`), then the body.

import access
import config.{type Config}
import gleam/dynamic/decode
import gleam/json
import gleam/option.{Some}
import gleam/result
import inventory
import login
import shared/account.{type User}
import shared/inventory.{type Inventory} as shared_inventory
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

/// Only the `ADMIN_EMAIL` person invites and removes people.
pub fn is_admin(ctx: Context, user: User) -> Bool {
  option.map(ctx.config.admin_email, account.normalise_email)
  == Some(user.email)
}

pub fn require_admin(
  req: Request,
  ctx: Context,
  next: fn(User) -> Response,
) -> Response {
  use user <- require_user(req, ctx)
  case is_admin(ctx, user) {
    True -> next(user)
    False -> error(403, "not_admin")
  }
}

/// Who's signed in, and whether they're the admin.
pub fn me_json(ctx: Context, user: User) -> json.Json {
  json.object([
    #("id", json.string(user.id)),
    #("email", json.string(user.email)),
    #("admin", json.bool(is_admin(ctx, user))),
  ])
}

/// What `user` sees: the places given to them, and everything inside.
/// The whole inventory is loaded each time: a household's is small, and
/// the client loads it all anyway.
pub fn seen_by(ctx: Context, user: User) -> Inventory {
  inventory.load(ctx.db)
  |> shared_inventory.visible(access.roots(ctx.db, user.id))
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
