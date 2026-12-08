//// Signing in with an emailed code, and the limits that keep it safe.

import gleam/http
import gleam/http/request
import gleam/json
import gleam/list
import gleam/string
import test_app
import web.{type Context}
import wisp/simulate

pub fn the_right_code_signs_in_test() {
  use ctx <- test_app.with
  test_app.give_code(ctx, "a@example.com", "123456")

  let response = verify(ctx, "a@example.com", "123456")

  assert response.status == 200
  let assert Ok(cookie) = list.key_find(response.headers, "set-cookie")
  assert string.starts_with(cookie, web.session_cookie <> "=")
}

/// Mail apps and password managers may paste the code with a space or a
/// dash in the middle. It's still the right code.
pub fn a_code_pasted_with_a_space_signs_in_test() {
  use ctx <- test_app.with
  test_app.give_code(ctx, "a@example.com", "123456")

  assert verify(ctx, "a@example.com", " 123 456 ").status == 200
}

/// The proxy in front of the app ends HTTPS, so the app may only see
/// plain HTTP. The cookie must still be `Secure` (and `HttpOnly`), or it
/// could travel unencrypted. Wisp leaves `Secure` off only for
/// `localhost` without `x-forwarded-proto`, which is local development.
pub fn the_session_cookie_is_secure_behind_a_proxy_test() {
  use ctx <- test_app.with
  test_app.give_code(ctx, "a@example.com", "123456")

  let response =
    request.Request(
      ..simulate.browser_request(http.Post, "/api/auth/verify"),
      scheme: http.Http,
      host: "lexibox.example.com",
    )
    |> simulate.json_body(code_json("a@example.com", "123456"))
    |> test_app.send(ctx)

  let assert Ok(cookie) = list.key_find(response.headers, "set-cookie")
  assert string.contains(cookie, "Secure")
  assert string.contains(cookie, "HttpOnly")
}

pub fn a_code_works_only_once_test() {
  use ctx <- test_app.with
  test_app.give_code(ctx, "a@example.com", "123456")
  let _first = verify(ctx, "a@example.com", "123456")

  let second = verify(ctx, "a@example.com", "123456")

  assert second.status == 401
}

/// A 6-digit code would fall to guessing without a limit.
pub fn after_five_wrong_guesses_even_the_right_code_is_refused_test() {
  use ctx <- test_app.with
  test_app.give_code(ctx, "a@example.com", "123456")
  list.each([1, 2, 3, 4, 5], fn(_) {
    let wrong = verify(ctx, "a@example.com", "000000")
    assert wrong.status == 401
  })

  let response = verify(ctx, "a@example.com", "123456")

  assert response.status == 429
  assert test_app.error_code(response) == "too_many_attempts"
}

pub fn an_inbox_gets_at_most_five_codes_in_fifteen_minutes_test() {
  use ctx <- test_app.with
  test_app.give_code(ctx, "a@example.com", "123456")
  list.each([1, 2, 3, 4, 5], fn(_) {
    test_app.exec(
      ctx,
      "insert into auth_emails (email) values ('a@example.com')",
    )
  })

  let response = request_code(ctx, "a@example.com")

  assert response.status == 429
  assert test_app.error_code(response) == "too_many_codes"
}

/// Everyone gets the same answer, so nobody learns who has an account.
pub fn an_address_without_an_account_gets_no_email_test() {
  use ctx <- test_app.with

  let response = request_code(ctx, "stranger@example.com")

  assert response.status == 204
  assert test_app.count(ctx, "select count(*) from auth_emails") == 0
  assert test_app.count(ctx, "select count(*) from users") == 0
}

// Helpers ----------------------------------------------------------------------

fn code_json(email: String, code: String) {
  json.object([#("email", json.string(email)), #("code", json.string(code))])
}

fn verify(ctx: Context, email: String, code: String) {
  simulate.browser_request(http.Post, "/api/auth/verify")
  |> simulate.json_body(code_json(email, code))
  |> test_app.send(ctx)
}

fn request_code(ctx: Context, email: String) {
  simulate.browser_request(http.Post, "/api/auth/code")
  |> simulate.json_body(json.object([#("email", json.string(email))]))
  |> test_app.send(ctx)
}
