//// `/api/people`: who can sign in. Any signed-in person can invite or
//// remove others (a household trusts its members), but not themselves, so
//// the last person can't lock everyone out.

import gleam/bool
import gleam/dynamic/decode
import gleam/http
import gleam/json
import shared/account
import users
import web.{type Context}
import wisp.{type Request, type Response}

pub fn list_or_add(req: Request, ctx: Context) -> Response {
  use _user <- web.require_user(req, ctx)
  case req.method {
    http.Get -> web.json_ok(json.array(users.all(ctx.db), account.user_to_json))
    http.Post -> {
      use email <- web.decode_body(req, decode.at(["email"], decode.string))
      let email = account.normalise_email(email)
      use <- bool.guard(
        !account.looks_like_email(email),
        web.error(400, "invalid_email"),
      )
      web.json_ok(account.user_to_json(users.ensure(ctx.db, email)))
    }
    _ -> wisp.method_not_allowed([http.Get, http.Post])
  }
}

pub fn remove(req: Request, ctx: Context, id: String) -> Response {
  use <- wisp.require_method(req, http.Delete)
  use user <- web.require_user(req, ctx)
  use <- bool.guard(user.id == id, web.error(409, "cannot_remove_self"))
  users.delete(ctx.db, id)
  wisp.no_content()
}
