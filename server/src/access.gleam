//// SQL for the `access` table: which places were given to whom. What
//// that lets someone see is decided in `shared/inventory`.

import gleam/dynamic/decode
import sqlight

/// The places given to `user_id`.
pub fn roots(db: sqlight.Connection, user_id: String) -> List(String) {
  let assert Ok(ids) =
    sqlight.query(
      "select location_id from access where user_id = ?",
      on: db,
      with: [sqlight.text(user_id)],
      expecting: decode.field(0, decode.string, decode.success),
    )
  ids
}

pub fn give(db: sqlight.Connection, user_id: String, location_id: String) {
  let assert Ok(_) =
    sqlight.query(
      "insert into access (user_id, location_id) values (?, ?)
       on conflict do nothing",
      on: db,
      with: [sqlight.text(user_id), sqlight.text(location_id)],
      expecting: decode.success(Nil),
    )
  Nil
}

pub fn take(db: sqlight.Connection, user_id: String, location_id: String) {
  let assert Ok(_) =
    sqlight.query(
      "delete from access where user_id = ? and location_id = ?",
      on: db,
      with: [sqlight.text(user_id), sqlight.text(location_id)],
      expecting: decode.success(Nil),
    )
  Nil
}
