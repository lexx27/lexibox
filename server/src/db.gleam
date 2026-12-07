//// Opens the SQLite database and creates the tables. Every statement in
//// `priv/schema.sql` is idempotent, so it runs on every start. When a
//// change can't be written that way, that's the moment to add numbered
//// migrations.

import gleam/result
import gleam/string
import simplifile
import sqlight

pub fn open(
  path: String,
  schema_path: String,
) -> Result(sqlight.Connection, String) {
  use connection <- result.try(
    sqlight.open(path) |> result.map_error(string.inspect),
  )
  use schema <- result.try(
    simplifile.read(schema_path) |> result.map_error(string.inspect),
  )
  use _ <- result.try(
    sqlight.exec(
      "pragma foreign_keys = on; pragma journal_mode = wal; pragma busy_timeout = 5000;"
        <> schema,
      connection,
    )
    |> result.map_error(string.inspect),
  )
  Ok(connection)
}
