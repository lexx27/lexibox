//// `/api/inventory`, `/api/locations`, `/api/items`, and items' photos
//// and files.
////
//// Everyone sees only the places given to them and what's inside
//// (`web.seen_by`). Anything else answers 404, the same as if it didn't
//// exist, so nobody learns what's there.

import access
import gleam/bool
import gleam/dynamic/decode
import gleam/http
import gleam/http/request
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import inventory
import shared/inventory.{type Inventory, type Item, type Location} as shared_inventory
import uploads
import web.{type Context}
import wisp.{type Request, type Response}

pub fn everything(req: Request, ctx: Context) -> Response {
  use <- wisp.require_method(req, http.Get)
  use user <- web.require_user(req, ctx)
  web.json_ok(shared_inventory.inventory_to_json(web.seen_by(ctx, user)))
}

// Locations ------------------------------------------------------------------

fn location_body() {
  use name <- decode.field("name", decode.string)
  use parent_id <- decode.field("parent_id", decode.optional(decode.string))
  decode.success(#(name, parent_id))
}

/// A place can be made with a label on it: one that was just scanned.
fn new_location_body() {
  use #(name, parent_id) <- decode.then(location_body())
  use label <- decode.optional_field("label", None, decode.optional(decode.int))
  decode.success(#(name, parent_id, label))
}

pub fn create_location(req: Request, ctx: Context) -> Response {
  use <- wisp.require_method(req, http.Post)
  use user <- web.require_user(req, ctx)
  use #(name, parent_id, label) <- web.decode_body(req, new_location_body())
  let seen = web.seen_by(ctx, user)
  use <- require_parent(seen, parent_id)
  let created = inventory.create_location(ctx.db, name, parent_id, label)
  // A new top-level place is only inside itself: whoever made it gets it.
  case created, parent_id {
    Ok(location), None -> access.give(ctx.db, user.id, location.id)
    _, _ -> Nil
  }
  created |> respond(shared_inventory.location_to_json)
}

pub fn location(req: Request, ctx: Context, id: String) -> Response {
  use user <- web.require_user(req, ctx)
  let seen = web.seen_by(ctx, user)
  use _ <- require_place(seen, id)
  case req.method {
    http.Put -> {
      use #(name, parent_id) <- web.decode_body(req, location_body())
      use <- require_parent(seen, parent_id)
      // A given place inside one they don't see is top-level to them, so
      // "not inside another place" leaves it where it really is.
      let real_parent =
        inventory.load(ctx.db).locations
        |> list.find(fn(l) { l.id == id })
        |> result.map(fn(l) { l.parent_id })
        |> result.unwrap(None)
      let parent_id = case parent_id, real_parent {
        None, Some(hidden) ->
          case list.any(seen.locations, fn(l) { l.id == hidden }) {
            True -> None
            False -> Some(hidden)
          }
        _, _ -> parent_id
      }
      let updated = inventory.update_location(ctx.db, id, name, parent_id)
      // Made top-level, it's only inside itself: whoever moved it keeps it.
      case updated, parent_id {
        Ok(_), None -> access.give(ctx.db, user.id, id)
        _, _ -> Nil
      }
      updated |> respond(shared_inventory.location_to_json)
    }
    http.Delete ->
      case inventory.delete_location(ctx.db, id) {
        Ok(Nil) -> wisp.no_content()
        Error(problem) -> problem_response(problem)
      }
    _ -> wisp.method_not_allowed([http.Put, http.Delete])
  }
}

// Labels ---------------------------------------------------------------------

/// `PUT /api/labels/<number>` with `{"location_id": …}`: stick the label on
/// a place, or take it off with `null`.
pub fn label(req: Request, ctx: Context, number: String) -> Response {
  use <- wisp.require_method(req, http.Put)
  use user <- web.require_user(req, ctx)
  use location_id <- web.decode_body(
    req,
    decode.field("location_id", decode.optional(decode.string), decode.success),
  )
  let seen = web.seen_by(ctx, user)
  case int.parse(number) {
    Ok(number) -> {
      // Putting it on: a place they see. Taking it off: it must be on one.
      use <- bool.guard(
        case location_id {
          Some(id) -> !list.any(seen.locations, fn(l) { l.id == id })
          None -> !list.any(seen.locations, fn(l) { l.label == Some(number) })
        },
        wisp.not_found(),
      )
      case inventory.set_label(ctx.db, number, location_id) {
        Ok(Nil) -> wisp.no_content()
        Error(problem) -> problem_response(problem)
      }
    }
    Error(Nil) -> wisp.not_found()
  }
}

// Items ----------------------------------------------------------------------

fn item_body() {
  use name <- decode.field("name", decode.string)
  use notes <- decode.field("notes", decode.string)
  use location_id <- decode.field("location_id", decode.string)
  decode.success(#(name, notes, location_id))
}

pub fn create_item(req: Request, ctx: Context) -> Response {
  use <- wisp.require_method(req, http.Post)
  use user <- web.require_user(req, ctx)
  use #(name, notes, location_id) <- web.decode_body(req, item_body())
  use _ <- require_place(web.seen_by(ctx, user), location_id)
  inventory.create_item(ctx.db, name, notes, location_id)
  |> respond(shared_inventory.item_to_json)
}

pub fn item(req: Request, ctx: Context, id: String) -> Response {
  use user <- web.require_user(req, ctx)
  let seen = web.seen_by(ctx, user)
  use _ <- require_item(seen, id)
  case req.method {
    http.Put -> {
      use #(name, notes, location_id) <- web.decode_body(req, item_body())
      use _ <- require_place(seen, location_id)
      inventory.update_item(ctx.db, id, name, notes, location_id)
      |> respond(shared_inventory.item_to_json)
    }
    http.Delete ->
      case inventory.delete_item(ctx.db, id) {
        Ok(#(item, files)) -> {
          list.each(item.photos, uploads.delete(photos_dir(ctx), _))
          list.each(files, uploads.delete(files_dir(ctx), _))
          wisp.no_content()
        }
        Error(problem) -> problem_response(problem)
      }
    _ -> wisp.method_not_allowed([http.Put, http.Delete])
  }
}

/// `POST /api/items/:id/photos`: the raw image as the body, with its
/// `content-type`. It goes after the ones already there.
pub fn add_photo(req: Request, ctx: Context, item_id: String) -> Response {
  use <- wisp.require_method(req, http.Post)
  use user <- web.require_user(req, ctx)
  use _ <- require_item(web.seen_by(ctx, user), item_id)
  let content_type =
    request.get_header(req, "content-type") |> result.unwrap("")
  case
    inventory.get_item(ctx.db, item_id),
    uploads.image_extension(content_type)
  {
    Error(problem), _ -> problem_response(problem)
    _, Error(Nil) -> web.error(415, "unsupported_image")
    Ok(_), Ok(extension) -> {
      let req = wisp.set_max_body_size(req, uploads.max_bytes)
      use bits <- wisp.require_bit_array_body(req)
      case uploads.save(photos_dir(ctx), bits, extension) {
        Error(_) -> web.error(500, "photo_not_saved")
        Ok(file) -> {
          inventory.add_photo(ctx.db, item_id, file)
          wisp.no_content()
        }
      }
    }
  }
}

/// `DELETE /api/items/:id/photos/:file`
pub fn delete_photo(
  req: Request,
  ctx: Context,
  item_id: String,
  file: String,
) -> Response {
  use <- wisp.require_method(req, http.Delete)
  use user <- web.require_user(req, ctx)
  use _ <- require_item(web.seen_by(ctx, user), item_id)
  case inventory.delete_photo(ctx.db, item_id, file) {
    Ok(Nil) -> {
      uploads.delete(photos_dir(ctx), file)
      wisp.no_content()
    }
    Error(problem) -> problem_response(problem)
  }
}

/// `GET /photos/:file`, for those who see the thing it's of.
pub fn photo_file(req: Request, ctx: Context, file: String) -> Response {
  use <- wisp.require_method(req, http.Get)
  use user <- web.require_user(req, ctx)
  let seen = web.seen_by(ctx, user).items
  case list.any(seen, fn(item) { list.contains(item.photos, file) }) {
    False -> wisp.not_found()
    True -> send_file(photos_dir(ctx), file)
  }
}

// Files ----------------------------------------------------------------------

/// `POST /api/items/:id/files?name=receipt.pdf`: the raw file as the body,
/// with its `content-type`. A PDF or a picture.
pub fn add_file(req: Request, ctx: Context, item_id: String) -> Response {
  use <- wisp.require_method(req, http.Post)
  use user <- web.require_user(req, ctx)
  use _ <- require_item(web.seen_by(ctx, user), item_id)
  let content_type =
    request.get_header(req, "content-type") |> result.unwrap("")
  let name = wisp.get_query(req) |> list.key_find("name") |> result.unwrap("")
  case
    inventory.get_item(ctx.db, item_id),
    uploads.file_extension(content_type)
  {
    Error(problem), _ -> problem_response(problem)
    _, Error(Nil) -> web.error(415, "unsupported_file")
    Ok(_), Ok(extension) -> {
      let req = wisp.set_max_body_size(req, uploads.max_bytes)
      use bits <- wisp.require_bit_array_body(req)
      case uploads.save(files_dir(ctx), bits, extension) {
        Error(_) -> web.error(500, "file_not_saved")
        Ok(file) ->
          inventory.add_attachment(ctx.db, item_id, name, file)
          |> shared_inventory.attachment_to_json
          |> web.json_ok
      }
    }
  }
}

/// `DELETE /api/files/:id`
pub fn delete_file(req: Request, ctx: Context, id: String) -> Response {
  use <- wisp.require_method(req, http.Delete)
  use user <- web.require_user(req, ctx)
  use <- require_attachment(web.seen_by(ctx, user), id)
  case inventory.delete_attachment(ctx.db, id) {
    Ok(file) -> {
      uploads.delete(files_dir(ctx), file)
      wisp.no_content()
    }
    Error(problem) -> problem_response(problem)
  }
}

/// `GET /files/:id`, for those who see the thing it's on. Shown in the
/// browser, and saved under the name it was uploaded with.
pub fn file(req: Request, ctx: Context, id: String) -> Response {
  use <- wisp.require_method(req, http.Get)
  use user <- web.require_user(req, ctx)
  use <- require_attachment(web.seen_by(ctx, user), id)
  case inventory.get_attachment(ctx.db, id) {
    Error(problem) -> problem_response(problem)
    Ok(#(name, file)) ->
      send_file(files_dir(ctx), file)
      |> wisp.set_header("content-disposition", uploads.disposition(name))
  }
}

fn send_file(directory: String, file: String) -> Response {
  wisp.response(200)
  |> wisp.set_header("content-type", uploads.content_type(file))
  |> wisp.set_header("x-content-type-options", "nosniff")
  // Names on disk are never reused, so the file never changes.
  |> wisp.set_header("cache-control", "private, max-age=31536000, immutable")
  |> wisp.set_body(wisp.File(
    path: directory <> "/" <> file,
    offset: 0,
    limit: None,
  ))
}

fn photos_dir(ctx: Context) -> String {
  uploads.photos(ctx.config.data_dir)
}

fn files_dir(ctx: Context) -> String {
  uploads.files(ctx.config.data_dir)
}

// What they see ----------------------------------------------------------------

fn require_place(
  seen: Inventory,
  id: String,
  next: fn(Location) -> Response,
) -> Response {
  case list.find(seen.locations, fn(l) { l.id == id }) {
    Ok(location) -> next(location)
    Error(Nil) -> wisp.not_found()
  }
}

/// Top-level, or inside a place they see.
fn require_parent(
  seen: Inventory,
  parent_id: Option(String),
  next: fn() -> Response,
) -> Response {
  case parent_id {
    None -> next()
    Some(id) -> require_place(seen, id, fn(_) { next() })
  }
}

fn require_item(
  seen: Inventory,
  id: String,
  next: fn(Item) -> Response,
) -> Response {
  case list.find(seen.items, fn(i) { i.id == id }) {
    Ok(item) -> next(item)
    Error(Nil) -> wisp.not_found()
  }
}

fn require_attachment(
  seen: Inventory,
  id: String,
  next: fn() -> Response,
) -> Response {
  case list.any(seen.attachments, fn(a) { a.id == id }) {
    True -> next()
    False -> wisp.not_found()
  }
}

fn respond(result: Result(a, inventory.Problem), to_json) -> Response {
  case result {
    Ok(value) -> web.json_ok(to_json(value))
    Error(problem) -> problem_response(problem)
  }
}

fn problem_response(problem: inventory.Problem) -> Response {
  let status = case problem {
    inventory.NotFound -> 404
    inventory.InvalidName -> 400
    inventory.WouldCycle | inventory.NotEmpty | inventory.LabelTaken -> 409
  }
  web.error(status, inventory.problem_code(problem))
}
