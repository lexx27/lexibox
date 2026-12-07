//// `/api/qr?text=…`: a QR code as SVG, for the box labels. Made here, not
//// in the browser, because the QR library would nearly triple the size of
//// every page load for one page that's rarely opened.

import gleam/http
import gleam/list
import gleam/result
import qrkit
import web.{type Context}
import wisp.{type Request, type Response}

pub fn qr(req: Request, ctx: Context) -> Response {
  use <- wisp.require_method(req, http.Get)
  use _user <- web.require_user(req, ctx)
  case list.key_find(wisp.get_query(req), "text") |> result.try(svg) {
    Ok(svg) ->
      wisp.response(200)
      |> wisp.set_header("content-type", "image/svg+xml")
      // The same text always makes the same code.
      |> wisp.set_header(
        "cache-control",
        "private, max-age=31536000, immutable",
      )
      |> wisp.string_body(svg)
    Error(Nil) -> wisp.bad_request("")
  }
}

/// Black on white, with the quiet zone scanners need. Fails on empty text,
/// or text too long for any QR code.
pub fn svg(text: String) -> Result(String, Nil) {
  case qrkit.encode(text) {
    Ok(code) -> Ok(qrkit.to_svg(code, qrkit.default_image_options()))
    Error(_) -> Error(Nil)
  }
}
