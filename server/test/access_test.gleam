//// Who sees what. Someone sees the places given to them, what's inside
//// those, and nothing else: the rest answers 404 as if it didn't exist.
//// The rule itself is unit-tested in `shared`.

import gleam/dynamic/decode
import gleam/http
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import simplifile
import sqlight
import test_app
import web.{type Context}
import wisp/simulate

const ana = "ana@example.com"

pub fn someone_sees_only_what_was_given_to_them_test() {
  use ctx <- test_app.with
  let house = add_place(ctx, test_app.admin, "House", None)
  let garage = add_place(ctx, test_app.admin, "Garage", Some(house))
  let _drill = add_thing(ctx, test_app.admin, garage)
  let _attic = add_place(ctx, test_app.admin, "Attic", Some(house))
  invite(ctx, ana, garage)

  let body =
    simulate.browser_request(http.Get, "/api/inventory")
    |> test_app.as_user(ctx, ana)
    |> test_app.send(ctx)
    |> simulate.read_body

  assert string.contains(body, "Garage")
  assert string.contains(body, "Drill")
  assert !string.contains(body, "House")
  assert !string.contains(body, "Attic")
}

pub fn what_they_dont_see_answers_not_found_test() {
  use ctx <- test_app.with
  let garage = add_place(ctx, test_app.admin, "Garage", None)
  let attic = add_place(ctx, test_app.admin, "Attic", None)
  let lamp = add_thing(ctx, test_app.admin, attic)
  let drill = add_thing(ctx, test_app.admin, garage)
  invite(ctx, ana, garage)
  let _ =
    simulate.browser_request(http.Post, "/api/items/" <> lamp <> "/photos")
    |> simulate.bit_array_body(<<"a lamp">>)
    |> simulate.header("content-type", "image/png")
    |> test_app.as_user(ctx, test_app.admin)
    |> test_app.send(ctx)
  let assert [photo] = test_app.strings(ctx, "select file from photos")

  let as_ana = fn(req) {
    req |> test_app.as_user(ctx, ana) |> test_app.send(ctx)
  }
  let photo = simulate.browser_request(http.Get, "/photos/" <> photo) |> as_ana
  let move_in =
    simulate.browser_request(http.Put, "/api/items/" <> drill)
    |> simulate.json_body(thing_json(attic))
    |> as_ana
  let place_inside =
    simulate.browser_request(http.Post, "/api/locations")
    |> simulate.json_body(place_json("Box", Some(attic)))
    |> as_ana
  let delete =
    simulate.browser_request(http.Delete, "/api/items/" <> lamp) |> as_ana

  assert photo.status == 404
  assert move_in.status == 404
  assert place_inside.status == 404
  assert delete.status == 404
  assert test_app.count(ctx, "select count(*) from items") == 2
  assert test_app.count(ctx, "select count(*) from locations") == 2
  assert test_app.strings(
      ctx,
      "select location_id from items where id = '" <> drill <> "'",
    )
    == [garage]
}

pub fn only_the_admin_invites_test() {
  use ctx <- test_app.with
  let garage = add_place(ctx, test_app.admin, "Garage", None)
  invite(ctx, ana, garage)

  let response =
    simulate.browser_request(http.Post, "/api/people")
    |> simulate.json_body(
      json.object([
        #("email", json.string("bo@example.com")),
        #("location_id", json.string(garage)),
      ]),
    )
    |> test_app.as_user(ctx, ana)
    |> test_app.send(ctx)

  assert response.status == 403
  assert test_app.count(ctx, "select count(*) from users") == 2
}

pub fn a_place_can_be_given_and_taken_back_test() {
  use ctx <- test_app.with
  let garage = add_place(ctx, test_app.admin, "Garage", None)
  let attic = add_place(ctx, test_app.admin, "Attic", None)
  invite(ctx, ana, garage)
  let ana_id = id_of(ctx, ana)

  share(ctx, attic, [ana_id])
  assert sees(ctx, ana, "Attic")
  share(ctx, attic, [])
  assert !sees(ctx, ana, "Attic")
  // Taking back one place leaves the others.
  assert sees(ctx, ana, "Garage")
}

/// To them it's top-level, so "not inside another place" is where it is.
pub fn a_given_place_stays_inside_one_they_dont_see_test() {
  use ctx <- test_app.with
  let house = add_place(ctx, test_app.admin, "House", None)
  let garage = add_place(ctx, test_app.admin, "Garage", Some(house))
  invite(ctx, ana, garage)

  let response =
    simulate.browser_request(http.Put, "/api/locations/" <> garage)
    |> simulate.json_body(place_json("Big garage", None))
    |> test_app.as_user(ctx, ana)
    |> test_app.send(ctx)

  assert response.status == 200
  assert test_app.strings(
      ctx,
      "select parent_id from locations where name = 'Big garage'",
    )
    == [house]
}

pub fn removing_someone_gives_the_admin_what_only_they_had_test() {
  use ctx <- test_app.with
  let garage = add_place(ctx, test_app.admin, "Garage", None)
  invite(ctx, ana, garage)
  let _boxes = add_place(ctx, ana, "Ana's boxes", None)
  assert !sees(ctx, test_app.admin, "Ana's boxes")

  let response =
    simulate.browser_request(http.Delete, "/api/people/" <> id_of(ctx, ana))
    |> test_app.as_user(ctx, test_app.admin)
    |> test_app.send(ctx)

  assert response.status == 204
  assert sees(ctx, test_app.admin, "Ana's boxes")
}

/// Before access was per place, everyone saw everything.
pub fn people_from_before_keep_every_place_test() {
  use ctx <- test_app.with
  test_app.exec(
    ctx,
    "insert into users (id, email) values ('u1', 'a@example.com');
     insert into locations (id, name) values ('l1', 'Garage');
     insert into locations (id, name, parent_id) values ('l2', 'Shelf', 'l1');",
  )
  let assert Ok(schema) = simplifile.read("priv/schema.sql")
  let assert Ok(Nil) = sqlight.exec(schema, ctx.db)
  let assert Ok(Nil) = sqlight.exec(schema, ctx.db)

  assert test_app.strings(ctx, "select location_id from access") == ["l1"]
}

// Helpers ----------------------------------------------------------------------

fn place_json(name: String, parent: Option(String)) {
  json.object([
    #("name", json.string(name)),
    #("parent_id", json.nullable(parent, json.string)),
  ])
}

fn thing_json(place: String) {
  json.object([
    #("name", json.string("Drill")),
    #("notes", json.string("")),
    #("location_id", json.string(place)),
  ])
}

fn add_place(
  ctx: Context,
  as_: String,
  name: String,
  parent: Option(String),
) -> String {
  let response =
    simulate.browser_request(http.Post, "/api/locations")
    |> simulate.json_body(place_json(name, parent))
    |> test_app.as_user(ctx, as_)
    |> test_app.send(ctx)
  assert response.status == 200
  test_app.field(response, "id")
}

fn add_thing(ctx: Context, as_: String, place: String) -> String {
  let response =
    simulate.browser_request(http.Post, "/api/items")
    |> simulate.json_body(thing_json(place))
    |> test_app.as_user(ctx, as_)
    |> test_app.send(ctx)
  assert response.status == 200
  test_app.field(response, "id")
}

fn invite(ctx: Context, email: String, place: String) -> Nil {
  let response =
    simulate.browser_request(http.Post, "/api/people")
    |> simulate.json_body(
      json.object([
        #("email", json.string(email)),
        #("location_id", json.string(place)),
      ]),
    )
    |> test_app.as_user(ctx, test_app.admin)
    |> test_app.send(ctx)
  assert response.status == 200
}

fn share(ctx: Context, place: String, user_ids: List(String)) -> Nil {
  let response =
    simulate.browser_request(http.Put, "/api/locations/" <> place <> "/people")
    |> simulate.json_body(
      json.object([#("user_ids", json.array(user_ids, json.string))]),
    )
    |> test_app.as_user(ctx, test_app.admin)
    |> test_app.send(ctx)
  assert response.status == 204
}

fn sees(ctx: Context, email: String, name: String) -> Bool {
  let assert Ok(names) =
    simulate.browser_request(http.Get, "/api/inventory")
    |> test_app.as_user(ctx, email)
    |> test_app.send(ctx)
    |> simulate.read_body
    |> json.parse(decode.at(
      ["locations"],
      decode.list(decode.at(["name"], decode.string)),
    ))
  list.contains(names, name)
}

fn id_of(ctx: Context, email: String) -> String {
  let assert [id] =
    test_app.strings(
      ctx,
      "select id from users where email = '" <> email <> "'",
    )
  id
}
