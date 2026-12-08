//// `/api/people` and `/api/locations/:id/people`. Only the `ADMIN_EMAIL`
//// person invites and removes people, and nobody removes themselves, so
//// the admin always remains. Anyone can give a place they see to
//// others, or take it back.

import access
import gleam/bool
import gleam/dynamic/decode
import gleam/http
import gleam/json
import gleam/list
import inventory
import shared/account.{Sharing}
import shared/inventory as shared_inventory
import users
import web.{type Context}
import wisp.{type Request, type Response}

pub fn list_or_add(req: Request, ctx: Context) -> Response {
  use admin <- web.require_admin(req, ctx)
  case req.method {
    http.Get -> web.json_ok(json.array(users.all(ctx.db), account.user_to_json))
    // Someone new always gets a place, so they don't sign in to nothing.
    http.Post -> {
      use #(email, location_id) <- web.decode_body(req, {
        use email <- decode.field("email", decode.string)
        use location_id <- decode.field("location_id", decode.string)
        decode.success(#(email, location_id))
      })
      let email = account.normalise_email(email)
      use <- bool.guard(
        !account.looks_like_email(email),
        web.error(400, "invalid_email"),
      )
      let seen = web.seen_by(ctx, admin)
      use <- bool.guard(
        !list.any(seen.locations, fn(l) { l.id == location_id }),
        wisp.not_found(),
      )
      let user = users.ensure(ctx.db, email)
      access.give(ctx.db, user.id, location_id)
      web.json_ok(account.user_to_json(user))
    }
    _ -> wisp.method_not_allowed([http.Get, http.Post])
  }
}

pub fn remove(req: Request, ctx: Context, id: String) -> Response {
  use <- wisp.require_method(req, http.Delete)
  use admin <- web.require_admin(req, ctx)
  use <- bool.guard(admin.id == id, web.error(409, "cannot_remove_self"))
  // Places only they had would be seen by nobody, so the admin gets them.
  let locations = inventory.load(ctx.db).locations
  let admin_roots = access.roots(ctx.db, admin.id)
  access.roots(ctx.db, id)
  |> list.filter(fn(root) {
    !shared_inventory.sees(locations, admin_roots, root)
  })
  |> list.each(access.give(ctx.db, admin.id, _))
  users.delete(ctx.db, id)
  wisp.no_content()
}

/// `GET`: everyone else, and how they see the place. `PUT` with
/// `{"user_ids": […]}`: exactly those people are given the place itself.
/// Your own access isn't changed here, so you can't lose sight of it.
pub fn of_place(req: Request, ctx: Context, location_id: String) -> Response {
  use user <- web.require_user(req, ctx)
  let seen = web.seen_by(ctx, user)
  use <- bool.guard(
    !list.any(seen.locations, fn(l) { l.id == location_id }),
    wisp.not_found(),
  )
  let others =
    users.all(ctx.db) |> list.filter(fn(other) { other.id != user.id })
  case req.method {
    http.Get -> {
      let locations = inventory.load(ctx.db).locations
      others
      |> list.map(fn(other) {
        let roots = access.roots(ctx.db, other.id)
        Sharing(
          id: other.id,
          email: other.email,
          access: shared_inventory.access(locations, roots, location_id),
        )
      })
      |> json.array(account.sharing_to_json)
      |> web.json_ok
    }
    http.Put -> {
      use user_ids <- web.decode_body(
        req,
        decode.at(["user_ids"], decode.list(decode.string)),
      )
      list.each(others, fn(other) {
        case list.contains(user_ids, other.id) {
          True -> access.give(ctx.db, other.id, location_id)
          False -> access.take(ctx.db, other.id, location_id)
        }
      })
      wisp.no_content()
    }
    _ -> wisp.method_not_allowed([http.Get, http.Put])
  }
}
