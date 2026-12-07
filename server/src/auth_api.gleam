//// `/api/auth/*` and `/api/me`. The rules live in `login`.

import gleam/dynamic/decode
import gleam/http
import login
import shared/account
import web.{type Context}
import wisp.{type Request, type Response}

pub fn request_code(req: Request, ctx: Context) -> Response {
  use <- wisp.require_method(req, http.Post)
  use email <- web.decode_body(req, decode.at(["email"], decode.string))
  case login.request_code(ctx.db, ctx.config.email, email) {
    Ok(Nil) -> wisp.no_content()
    Error(error) -> login_error(error)
  }
}

pub fn verify(req: Request, ctx: Context) -> Response {
  let decoder = {
    use email <- decode.field("email", decode.string)
    use code <- decode.field("code", decode.string)
    decode.success(#(email, code))
  }
  use <- wisp.require_method(req, http.Post)
  use #(email, code) <- web.decode_body(req, decoder)
  case login.verify_code(ctx.db, email, code) {
    Ok(#(user, token)) ->
      web.json_ok(account.user_to_json(user))
      |> wisp.set_cookie(
        req,
        web.session_cookie,
        token,
        wisp.Signed,
        login.session_ttl,
      )
    Error(error) -> login_error(error)
  }
}

pub fn me(req: Request, ctx: Context) -> Response {
  use <- wisp.require_method(req, http.Get)
  use user <- web.require_user(req, ctx)
  web.json_ok(account.user_to_json(user))
}

pub fn logout(req: Request, ctx: Context) -> Response {
  use <- wisp.require_method(req, http.Post)
  case wisp.get_cookie(req, web.session_cookie, wisp.Signed) {
    Ok(token) -> login.logout(ctx.db, token)
    Error(Nil) -> Nil
  }
  wisp.no_content()
  |> wisp.set_cookie(req, web.session_cookie, "", wisp.Signed, 0)
}

fn login_error(error: login.LoginError) -> Response {
  let status = case error {
    login.InvalidInput -> 400
    login.TooManyEmails | login.TooManyAttempts -> 429
    login.EmailFailed -> 503
    login.CodeExpiredOrInvalid -> 401
  }
  web.error(status, login.error_code(error))
}
