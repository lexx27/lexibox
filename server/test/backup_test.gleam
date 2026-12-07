import backup
import gleam/dynamic/decode
import gleam/string
import sqlight
import test_app

/// The copy must be a database that opens on its own and holds what the
/// live one did, or it's no backup.
pub fn a_backup_is_a_whole_copy_of_the_database_test() {
  use ctx <- test_app.with
  test_app.exec(ctx, "insert into locations (id, name) values ('g', 'Garage')")

  let assert Ok(file) = backup.run(ctx.db, ctx.config.data_dir)

  assert string.starts_with(file, backup.directory(ctx.config.data_dir) <> "/")
  use copy <- sqlight.with_connection(file)
  let assert Ok(names) =
    sqlight.query(
      "select name from locations",
      on: copy,
      with: [],
      expecting: decode.field(0, decode.string, decode.success),
    )
  assert names == ["Garage"]
}

/// Today's copy is replaced, not refused because it already exists.
pub fn a_second_backup_on_the_same_day_replaces_the_first_test() {
  use ctx <- test_app.with
  let assert Ok(_) = backup.run(ctx.db, ctx.config.data_dir)
  test_app.exec(ctx, "insert into locations (id, name) values ('g', 'Garage')")

  let assert Ok(file) = backup.run(ctx.db, ctx.config.data_dir)

  use copy <- sqlight.with_connection(file)
  let assert Ok([count]) =
    sqlight.query(
      "select count(*) from locations",
      on: copy,
      with: [],
      expecting: decode.field(0, decode.int, decode.success),
    )
  assert count == 1
}
