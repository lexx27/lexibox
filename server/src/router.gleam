//// Every URL the server answers, in one place.

import auth_api
import gleam/http
import gleam/string
import inventory_api
import people_api
import qr_api
import simplifile
import web.{type Context}
import wisp.{type Request, type Response}

pub fn handle_request(req: Request, ctx: Context) -> Response {
  use <- wisp.log_request(req)
  use <- wisp.rescue_crashes
  use req <- wisp.handle_head(req)
  use req <- wisp.csrf_known_header_protection(req)
  use <- wisp.serve_static(req, under: "/static", from: ctx.static_directory)

  case wisp.path_segments(req) {
    ["api", "me"] -> auth_api.me(req, ctx)
    ["api", "auth", "code"] -> auth_api.request_code(req, ctx)
    ["api", "auth", "verify"] -> auth_api.verify(req, ctx)
    ["api", "auth", "logout"] -> auth_api.logout(req, ctx)
    ["api", "inventory"] -> inventory_api.everything(req, ctx)
    ["api", "locations"] -> inventory_api.create_location(req, ctx)
    ["api", "locations", id] -> inventory_api.location(req, ctx, id)
    ["api", "locations", id, "people"] -> people_api.of_place(req, ctx, id)
    ["api", "items"] -> inventory_api.create_item(req, ctx)
    ["api", "items", id] -> inventory_api.item(req, ctx, id)
    ["api", "items", id, "photos"] -> inventory_api.add_photo(req, ctx, id)
    ["api", "items", id, "photos", file] ->
      inventory_api.delete_photo(req, ctx, id, file)
    ["api", "items", id, "files"] -> inventory_api.add_file(req, ctx, id)
    ["api", "files", id] -> inventory_api.delete_file(req, ctx, id)
    ["api", "labels", number] -> inventory_api.label(req, ctx, number)
    ["api", "people"] -> people_api.list_or_add(req, ctx)
    ["api", "people", id] -> people_api.remove(req, ctx, id)
    ["api", "qr"] -> qr_api.qr(req, ctx)
    ["photos", file] -> inventory_api.photo_file(req, ctx, file)
    ["files", id] -> inventory_api.file(req, ctx, id)
    ["api", ..] -> wisp.not_found()
    // Every other page is the client app, which routes itself.
    _ -> app_shell(req, ctx)
  }
}

fn app_shell(req: Request, ctx: Context) -> Response {
  use <- wisp.require_method(req, http.Get)
  case simplifile.read(ctx.static_directory <> "/index.html") {
    Ok(html) -> wisp.html_response(html, 200)
    Error(error) -> wisp.html_response(string.inspect(error), 500)
  }
}
