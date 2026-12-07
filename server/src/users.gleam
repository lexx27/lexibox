//// SQL for the `users` table.

import gleam/dynamic/decode
import shared/account.{type User, User}
import sqlight
import youid/uuid

const columns = "id, email"

fn decoder() -> decode.Decoder(User) {
  use id <- decode.field(0, decode.string)
  use email <- decode.field(1, decode.string)
  decode.success(User(id:, email:))
}

pub fn all(db: sqlight.Connection) -> List(User) {
  let assert Ok(users) =
    sqlight.query(
      "select " <> columns <> " from users order by email",
      on: db,
      with: [],
      expecting: decoder(),
    )
  users
}

/// `email` must already be normalised (`account.normalise_email`).
pub fn find_by_email(
  db: sqlight.Connection,
  email: String,
) -> Result(User, Nil) {
  let assert Ok(users) =
    sqlight.query(
      "select " <> columns <> " from users where email = ?",
      on: db,
      with: [sqlight.text(email)],
      expecting: decoder(),
    )
  case users {
    [user] -> Ok(user)
    _ -> Error(Nil)
  }
}

/// The user with this email, added if new. `email` must already be
/// normalised.
pub fn ensure(db: sqlight.Connection, email: String) -> User {
  let assert Ok(_) =
    sqlight.query(
      "insert into users (id, email) values (?, ?) on conflict (email) do nothing",
      on: db,
      with: [sqlight.text(uuid.v7_string()), sqlight.text(email)],
      expecting: decode.success(Nil),
    )
  let assert Ok(user) = find_by_email(db, email)
  user
}

pub fn delete(db: sqlight.Connection, id: String) -> Nil {
  let assert Ok(_) =
    sqlight.query(
      "delete from users where id = ?",
      on: db,
      with: [sqlight.text(id)],
      expecting: decode.success(Nil),
    )
  Nil
}
