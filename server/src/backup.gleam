//// A copy of the database in `DATA_DIR/backups`, made at start-up and
//// then once a day, one file per weekday (`lexibox-mon.sqlite`), so the
//// last seven days are always there and old ones are overwritten.
////
//// The live database can't safely be copied while the server writes to
//// it, but these copies can: each is written whole by SQLite's
//// `vacuum into`, then renamed into place. Backing up `DATA_DIR` with any
//// tool is safe as long as it's these you'd restore from.

import gleam/dynamic/decode
import gleam/erlang/process
import gleam/result
import gleam/string
import simplifile
import sqlight
import wisp

const day_ms = 86_400_000

pub fn directory(data_dir: String) -> String {
  data_dir <> "/backups"
}

/// Backs up now, then every 24 hours, in a process of its own: a failed
/// backup is logged and never stops the server.
pub fn start(db: sqlight.Connection, data_dir: String) -> Nil {
  process.spawn_unlinked(fn() { every_day(db, data_dir) })
  Nil
}

fn every_day(db: sqlight.Connection, data_dir: String) -> Nil {
  case run(db, data_dir) {
    Ok(file) -> wisp.log_info("Backed up the database to " <> file)
    Error(problem) -> wisp.log_error("Backup failed: " <> problem)
  }
  process.sleep(day_ms)
  every_day(db, data_dir)
}

/// Writes today's copy and returns its path.
pub fn run(db: sqlight.Connection, data_dir: String) -> Result(String, String) {
  let directory = directory(data_dir)
  use _ <- result.try(
    simplifile.create_directory_all(directory)
    |> result.map_error(string.inspect),
  )
  let assert Ok([weekday]) =
    sqlight.query(
      "select cast(strftime('%w', 'now') as integer)",
      on: db,
      with: [],
      expecting: decode.field(0, decode.int, decode.success),
    )
  let file = directory <> "/lexibox-" <> day_name(weekday) <> ".sqlite"
  // `vacuum into` won't overwrite, and a half-written copy must never
  // take the place of a good one.
  let partial = file <> ".partial"
  let _ = simplifile.delete(partial)
  use _ <- result.try(
    sqlight.query(
      "vacuum into ?",
      on: db,
      with: [sqlight.text(partial)],
      expecting: decode.success(Nil),
    )
    |> result.map_error(string.inspect),
  )
  use _ <- result.try(
    simplifile.rename(partial, file) |> result.map_error(string.inspect),
  )
  Ok(file)
}

/// SQLite's `%w`: 0 is Sunday.
fn day_name(weekday: Int) -> String {
  case weekday {
    0 -> "sun"
    1 -> "mon"
    2 -> "tue"
    3 -> "wed"
    4 -> "thu"
    5 -> "fri"
    _ -> "sat"
  }
}
