//// The inventory's refusals, through the API. The rules themselves are
//// unit-tested in `shared`; these check that each one reaches the client
//// as a refusal and that nothing changes.

import gleam/http
import gleam/json
import gleam/option.{type Option, None, Some}
import test_app
import web.{type Context}
import wisp/simulate

pub fn signed_out_people_see_nothing_test() {
  use ctx <- test_app.with
  let response =
    simulate.browser_request(http.Get, "/api/inventory") |> test_app.send(ctx)
  assert response.status == 401
}

pub fn a_label_already_on_a_place_is_refused_test() {
  use ctx <- test_app.with
  let _box = add_place(ctx, "Red box", None, Some(14))

  let response = post_place(ctx, "Blue box", None, Some(14))

  assert response.status == 409
  assert test_app.error_code(response) == "label_taken"
  assert test_app.count(ctx, "select count(*) from locations") == 1
}

pub fn a_place_cannot_move_inside_a_place_inside_it_test() {
  use ctx <- test_app.with
  let garage = add_place(ctx, "Garage", None, None)
  let shelf = add_place(ctx, "Shelf", Some(garage), None)

  let response =
    simulate.browser_request(http.Put, "/api/locations/" <> garage)
    |> simulate.json_body(place_json("Garage", Some(shelf), None))
    |> test_app.as_user(ctx, "a@example.com")
    |> test_app.send(ctx)

  assert response.status == 409
  assert test_app.error_code(response) == "would_cycle"
  assert test_app.count(
      ctx,
      "select count(*) from locations where parent_id is null",
    )
    == 1
}

pub fn a_place_with_a_thing_in_it_cannot_be_deleted_test() {
  use ctx <- test_app.with
  let garage = add_place(ctx, "Garage", None, None)
  let _drill = add_thing(ctx, garage)

  let response =
    simulate.browser_request(http.Delete, "/api/locations/" <> garage)
    |> test_app.as_user(ctx, "a@example.com")
    |> test_app.send(ctx)

  assert response.status == 409
  assert test_app.error_code(response) == "not_empty"
  assert test_app.count(ctx, "select count(*) from locations") == 1
}

pub fn a_blank_name_is_refused_test() {
  use ctx <- test_app.with
  let response = post_place(ctx, "   ", None, None)
  assert response.status == 400
  assert test_app.error_code(response) == "invalid_name"
  assert test_app.count(ctx, "select count(*) from locations") == 0
}

// Photos and files -------------------------------------------------------------

pub fn a_photo_is_shown_only_to_signed_in_people_test() {
  use ctx <- test_app.with
  let drill = add_thing(ctx, add_place(ctx, "Garage", None, None))
  let _ =
    simulate.browser_request(http.Post, "/api/items/" <> drill <> "/photos")
    |> simulate.bit_array_body(<<"not really a png">>)
    |> simulate.header("content-type", "image/png")
    |> test_app.as_user(ctx, "a@example.com")
    |> test_app.send(ctx)
  let assert [file] = test_app.strings(ctx, "select file from photos")

  let signed_out =
    simulate.browser_request(http.Get, "/photos/" <> file) |> test_app.send(ctx)
  let signed_in =
    simulate.browser_request(http.Get, "/photos/" <> file)
    |> test_app.as_user(ctx, "a@example.com")
    |> test_app.send(ctx)

  assert signed_out.status == 401
  assert signed_in.status == 200
  assert simulate.read_body_bits(signed_in) == <<"not really a png">>
}

/// Same-origin HTML or SVG could run script, so only PDFs and pictures.
pub fn a_file_that_could_run_script_is_refused_test() {
  use ctx <- test_app.with
  let drill = add_thing(ctx, add_place(ctx, "Garage", None, None))

  let response =
    simulate.browser_request(
      http.Post,
      "/api/items/" <> drill <> "/files?name=a.svg",
    )
    |> simulate.bit_array_body(<<"<svg onload='alert(1)'/>">>)
    |> simulate.header("content-type", "image/svg+xml")
    |> test_app.as_user(ctx, "a@example.com")
    |> test_app.send(ctx)

  assert response.status == 415
  assert test_app.count(ctx, "select count(*) from attachments") == 0
}

pub fn a_photo_over_the_size_limit_is_refused_test() {
  use ctx <- test_app.with
  let drill = add_thing(ctx, add_place(ctx, "Garage", None, None))

  let response =
    simulate.browser_request(http.Post, "/api/items/" <> drill <> "/photos")
    |> simulate.bit_array_body(<<0:size(15_000_001)-unit(8)>>)
    |> simulate.header("content-type", "image/jpeg")
    |> test_app.as_user(ctx, "a@example.com")
    |> test_app.send(ctx)

  assert response.status == 413
  assert test_app.count(ctx, "select count(*) from photos") == 0
}

// People -----------------------------------------------------------------------

/// Otherwise the last person could lock everyone out.
pub fn nobody_can_remove_themselves_test() {
  use ctx <- test_app.with
  let me =
    simulate.browser_request(http.Get, "/api/me")
    |> test_app.as_user(ctx, "a@example.com")
    |> test_app.send(ctx)
    |> test_app.field("id")

  let response =
    simulate.browser_request(http.Delete, "/api/people/" <> me)
    |> test_app.as_user(ctx, "a@example.com")
    |> test_app.send(ctx)

  assert response.status == 409
  assert test_app.count(ctx, "select count(*) from users") == 1
}

// Helpers ----------------------------------------------------------------------

fn place_json(name: String, parent: Option(String), label: Option(Int)) {
  json.object([
    #("name", json.string(name)),
    #("parent_id", json.nullable(parent, json.string)),
    #("label", json.nullable(label, json.int)),
  ])
}

fn post_place(
  ctx: Context,
  name: String,
  parent: Option(String),
  label: Option(Int),
) {
  simulate.browser_request(http.Post, "/api/locations")
  |> simulate.json_body(place_json(name, parent, label))
  |> test_app.as_user(ctx, "a@example.com")
  |> test_app.send(ctx)
}

/// Adds a place and returns its id.
fn add_place(
  ctx: Context,
  name: String,
  parent: Option(String),
  label: Option(Int),
) -> String {
  let response = post_place(ctx, name, parent, label)
  assert response.status == 200
  test_app.field(response, "id")
}

/// Adds a Drill to the place and returns its id.
fn add_thing(ctx: Context, place: String) -> String {
  let response =
    simulate.browser_request(http.Post, "/api/items")
    |> simulate.json_body(
      json.object([
        #("name", json.string("Drill")),
        #("notes", json.string("")),
        #("location_id", json.string(place)),
      ]),
    )
    |> test_app.as_user(ctx, "a@example.com")
    |> test_app.send(ctx)
  assert response.status == 200
  test_app.field(response, "id")
}
