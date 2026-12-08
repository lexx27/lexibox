//// The app as the tests drive it: the real router on a fresh in-memory
//// database, with uploads in a folder of their own that's removed after.

import config.{Config, Console}
import db
import gleam/bit_array
import gleam/crypto
import gleam/dynamic/decode
import gleam/json
import gleam/option.{None, Some}
import router
import simplifile
import sqlight
import tokens
import uploads
import users
import web.{type Context, Context}
import wisp.{type Request, type Response}
import wisp/simulate

/// `ADMIN_EMAIL` in the tests.
pub const admin = "admin@example.com"

pub fn with(run: fn(Context) -> a) -> a {
  let data_dir =
    "build/test-data/" <> bit_array.base16_encode(crypto.strong_random_bytes(8))
  let assert Ok(Nil) = simplifile.create_directory_all(uploads.photos(data_dir))
  let assert Ok(Nil) = simplifile.create_directory_all(uploads.files(data_dir))
  let assert Ok(connection) = db.open(":memory:", "priv/schema.sql")
  let config =
    Config(
      host: "localhost",
      port: 0,
      data_dir:,
      secret_key_base: None,
      admin_email: Some(admin),
      email: Console,
    )
  let result =
    run(Context(db: connection, config:, static_directory: "priv/static"))
  let _ = sqlight.close(connection)
  let _ = simplifile.delete(data_dir)
  result
}

pub fn send(req: Request, ctx: Context) -> Response {
  router.handle_request(req, ctx)
}

/// The request as `email` would send it once signed in: invited, with a
/// session, and its cookie on the request.
pub fn as_user(req: Request, ctx: Context, email: String) -> Request {
  let user = users.ensure(ctx.db, email)
  let token = "session-of-" <> email
  let assert Ok(_) =
    sqlight.query(
      "insert into sessions (id, user_id, token_hash, expires_at)
       values (?1, ?2, ?1, unixepoch() + 600) on conflict do nothing",
      on: ctx.db,
      with: [sqlight.text(tokens.hash(token)), sqlight.text(user.id)],
      expecting: decode.success(Nil),
    )
  simulate.cookie(req, web.session_cookie, token, wisp.Signed)
}

/// Invites `email` and stores a sign-in code for them, as if it had
/// been emailed.
pub fn give_code(ctx: Context, email: String, code: String) -> Nil {
  let user = users.ensure(ctx.db, email)
  let assert Ok(_) =
    sqlight.query(
      "insert into login_codes (id, user_id, code_hash, expires_at)
       values (?, ?, ?, unixepoch() + 600)",
      on: ctx.db,
      with: [
        sqlight.text(email <> "-" <> code),
        sqlight.text(user.id),
        sqlight.text(tokens.hash(code)),
      ],
      expecting: decode.success(Nil),
    )
  Nil
}

/// The `{"error": "…"}` code of a refusal.
pub fn error_code(response: Response) -> String {
  let assert Ok(code) =
    json.parse(
      simulate.read_body(response),
      decode.at(["error"], decode.string),
    )
  code
}

/// A field of a JSON reply, such as a new place's `id`.
pub fn field(response: Response, name: String) -> String {
  let assert Ok(value) =
    json.parse(simulate.read_body(response), decode.at([name], decode.string))
  value
}

pub fn count(ctx: Context, sql: String) -> Int {
  let assert Ok([n]) =
    sqlight.query(
      sql,
      on: ctx.db,
      with: [],
      expecting: decode.field(0, decode.int, decode.success),
    )
  n
}

pub fn strings(ctx: Context, sql: String) -> List(String) {
  let assert Ok(rows) =
    sqlight.query(
      sql,
      on: ctx.db,
      with: [],
      expecting: decode.field(0, decode.string, decode.success),
    )
  rows
}

pub fn exec(ctx: Context, sql: String) -> Nil {
  let assert Ok(_) = sqlight.exec(sql, ctx.db)
  Nil
}
