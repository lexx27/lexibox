//// Talking to the server. Every call answers a `Reply`: the body of a 2xx
//// response, or the error code the server sent (`"network"` when it
//// can't be reached).

import gleam/dynamic.{type Dynamic}
import gleam/dynamic/decode.{type Decoder}
import gleam/http.{type Method}
import gleam/http/request
import gleam/int
import gleam/json.{type Json}
import gleam/option.{type Option, None, Some}
import gleam/result
import lustre/effect.{type Effect}
import rsvp

pub type Reply =
  Result(String, String)

pub fn send(
  method: Method,
  path: String,
  body: Option(Json),
  to_msg: fn(Reply) -> msg,
) -> Effect(msg) {
  case rsvp.parse_relative_uri(path) |> result.try(request.from_uri) {
    Error(Nil) -> effect.none()
    Ok(req) -> {
      let req = request.set_method(req, method)
      let req = case body {
        Some(body) ->
          req
          |> request.set_header("content-type", "application/json")
          |> request.set_body(json.to_string(body))
        None -> req
      }
      rsvp.send(
        req,
        rsvp.expect_any_response(fn(result) {
          case result {
            Ok(response) -> to_msg(reply(response.status, response.body))
            Error(_) -> to_msg(Error("network"))
          }
        }),
      )
    }
  }
}

pub fn get(path: String, to_msg: fn(Reply) -> msg) -> Effect(msg) {
  send(http.Get, path, None, to_msg)
}

/// Sends the files the person picked (browser `File`s) one at a time, each
/// as the raw body, so they arrive in the order picked. Stops at the first
/// that fails and answers its reply. Photos are made smaller first (see
/// `shrink` in `browser.mjs`); other files are sent as they are.
pub fn upload(
  method: Method,
  path: String,
  files: List(Dynamic),
  photos photos: Bool,
  to_msg to_msg: fn(Reply) -> msg,
) -> Effect(msg) {
  use dispatch <- effect.from
  upload_each(
    http.method_to_string(method),
    path,
    files,
    photos,
    Ok(""),
    fn(reply) { dispatch(to_msg(reply)) },
  )
}

fn upload_each(
  method: String,
  path: String,
  files: List(Dynamic),
  photos: Bool,
  last: Reply,
  done: fn(Reply) -> Nil,
) -> Nil {
  case files {
    [] -> done(last)
    [file, ..rest] ->
      do_upload(method, path, file, photos, fn(status, body) {
        case reply(status, body) {
          Ok(_) as ok -> upload_each(method, path, rest, photos, ok, done)
          Error(_) as error -> done(error)
        }
      })
  }
}

@external(javascript, "./browser.mjs", "upload")
fn do_upload(
  method: String,
  path: String,
  file: Dynamic,
  is_photo: Bool,
  done: fn(Int, String) -> Nil,
) -> Nil

/// The reply's body, decoded.
pub fn decode(reply: Reply, decoder: Decoder(a)) -> Result(a, String) {
  use body <- result.try(reply)
  json.parse(body, decoder) |> result.replace_error("bad_response")
}

pub fn reply(status: Int, body: String) -> Reply {
  case status >= 200 && status < 300, status {
    True, _ -> Ok(body)
    False, 0 -> Error("network")
    False, 401 -> Error("unauthorised")
    False, 413 -> Error("too_big")
    // The server's error code, like "label_taken". It must stay an
    // error: parsing it succeeds, which once made every refusal look
    // like a success.
    False, _ ->
      case json.parse(body, decode.at(["error"], decode.string)) {
        Ok(code) -> Error(code)
        Error(_) -> Error("status_" <> int.to_string(status))
      }
  }
}
