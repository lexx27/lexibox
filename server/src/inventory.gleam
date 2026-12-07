//// Reads and writes locations, items and their files. The rules (valid names, no
//// location inside itself) come from `shared/inventory`; this module
//// gathers what they need from SQLite and stores what they allow.

import gleam/bool
import gleam/dict.{type Dict}
import gleam/dynamic/decode
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import shared/inventory.{
  type Attachment, type Inventory, type Item, type Location, Attachment,
  Inventory, Item, Location,
}
import sqlight
import youid/uuid

pub type Problem {
  NotFound
  InvalidName
  /// Moving the location there would put it inside itself.
  WouldCycle
  /// The location still has locations or items in it.
  NotEmpty
  /// The label is already on a place, or the place already has a label.
  LabelTaken
}

pub fn problem_code(problem: Problem) -> String {
  case problem {
    NotFound -> "not_found"
    InvalidName -> "invalid_name"
    WouldCycle -> "would_cycle"
    NotEmpty -> "not_empty"
    LabelTaken -> "label_taken"
  }
}

pub fn load(db: sqlight.Connection) -> Inventory {
  Inventory(
    locations: locations(db),
    items: items(db),
    attachments: attachments(db),
  )
}

// Locations ------------------------------------------------------------------

fn locations(db: sqlight.Connection) -> List(Location) {
  let decoder = {
    use id <- decode.field(0, decode.string)
    use name <- decode.field(1, decode.string)
    use parent_id <- decode.field(2, decode.optional(decode.string))
    use label <- decode.field(3, decode.optional(decode.int))
    decode.success(Location(id:, name:, parent_id:, label:))
  }
  let assert Ok(rows) =
    sqlight.query(
      "select id, name, parent_id, labels.number
       from locations left join labels on labels.location_id = locations.id",
      on: db,
      with: [],
      expecting: decoder,
    )
  rows
}

/// A new place, with the label `label` stuck on it if that's given: a
/// label that was just scanned.
pub fn create_location(
  db: sqlight.Connection,
  name: String,
  parent_id: Option(String),
  label: Option(Int),
) -> Result(Location, Problem) {
  use name <- result.try(
    inventory.clean_name(name) |> result.replace_error(InvalidName),
  )
  use _ <- result.try(parent_exists(db, parent_id))
  use _ <- result.try(case label {
    Some(number) -> label_is_free(db, number)
    None -> Ok(Nil)
  })
  let location = Location(id: uuid.v7_string(), name:, parent_id:, label:)
  exec(db, "insert into locations (id, name, parent_id) values (?, ?, ?)", [
    sqlight.text(location.id),
    sqlight.text(name),
    sqlight.nullable(sqlight.text, parent_id),
  ])
  case label {
    Some(number) -> stick(db, number, location.id)
    None -> Nil
  }
  Ok(location)
}

pub fn update_location(
  db: sqlight.Connection,
  id: String,
  name: String,
  parent_id: Option(String),
) -> Result(Location, Problem) {
  use name <- result.try(
    inventory.clean_name(name) |> result.replace_error(InvalidName),
  )
  let all = locations(db)
  use <- bool.guard(!list.any(all, fn(l) { l.id == id }), Error(NotFound))
  use _ <- result.try(parent_exists(db, parent_id))
  use <- bool.guard(
    inventory.would_cycle(all, id, parent_id),
    Error(WouldCycle),
  )
  exec(db, "update locations set name = ?, parent_id = ? where id = ?", [
    sqlight.text(name),
    sqlight.nullable(sqlight.text, parent_id),
    sqlight.text(id),
  ])
  let label =
    list.find(all, fn(l) { l.id == id })
    |> result.map(fn(l) { l.label })
    |> result.unwrap(None)
  Ok(Location(id:, name:, parent_id:, label:))
}

/// Only an empty location can go, so nothing is ever lost by accident.
pub fn delete_location(
  db: sqlight.Connection,
  id: String,
) -> Result(Nil, Problem) {
  let assert Ok([contents]) =
    sqlight.query(
      "select (select count(*) from locations where parent_id = ?1)
            + (select count(*) from items where location_id = ?1)",
      on: db,
      with: [sqlight.text(id)],
      expecting: decode.field(0, decode.int, decode.success),
    )
  use <- bool.guard(contents > 0, Error(NotEmpty))
  let assert Ok(deleted) =
    sqlight.query(
      "delete from locations where id = ? returning id",
      on: db,
      with: [sqlight.text(id)],
      expecting: decode.field(0, decode.string, decode.success),
    )
  case deleted {
    [_] -> Ok(Nil)
    _ -> Error(NotFound)
  }
}

// Labels ---------------------------------------------------------------------

/// Sticks label `number` on a place that has none, or takes it off
/// whatever it's on (`None`).
pub fn set_label(
  db: sqlight.Connection,
  number: Int,
  location_id: Option(String),
) -> Result(Nil, Problem) {
  case location_id {
    Some(location_id) -> {
      use _ <- result.try(location_exists(db, location_id))
      use _ <- result.try(label_is_free(db, number))
      let all = locations(db)
      use <- bool.guard(
        list.any(all, fn(l) { l.id == location_id && l.label != None }),
        Error(LabelTaken),
      )
      stick(db, number, location_id)
      Ok(Nil)
    }
    None -> {
      exec(db, "delete from labels where number = ?", [sqlight.int(number)])
      Ok(Nil)
    }
  }
}

/// Any number can be stuck on, as long as it isn't on something else:
/// the app doesn't keep track of what was printed.
fn label_is_free(db: sqlight.Connection, number: Int) -> Result(Nil, Problem) {
  let assert Ok(rows) =
    sqlight.query(
      "select 1 from labels where number = ? and location_id is not null",
      on: db,
      with: [sqlight.int(number)],
      expecting: decode.success(Nil),
    )
  case rows {
    [] -> Ok(Nil)
    _ -> Error(LabelTaken)
  }
}

fn stick(db: sqlight.Connection, number: Int, location_id: String) -> Nil {
  exec(
    db,
    "insert into labels (number, location_id) values (?, ?)
     on conflict (number) do update set location_id = excluded.location_id",
    [sqlight.int(number), sqlight.text(location_id)],
  )
}

fn parent_exists(
  db: sqlight.Connection,
  parent_id: Option(String),
) -> Result(Nil, Problem) {
  case parent_id {
    None -> Ok(Nil)
    Some(id) -> location_exists(db, id)
  }
}

fn location_exists(db: sqlight.Connection, id: String) -> Result(Nil, Problem) {
  let assert Ok(rows) =
    sqlight.query(
      "select id from locations where id = ?",
      on: db,
      with: [sqlight.text(id)],
      expecting: decode.field(0, decode.string, decode.success),
    )
  case rows {
    [_] -> Ok(Nil)
    _ -> Error(NotFound)
  }
}

// Items ----------------------------------------------------------------------

const item_columns = "id, name, notes, location_id"

/// An item without its photos: `with_photos` adds them.
fn item_decoder() -> decode.Decoder(Item) {
  use id <- decode.field(0, decode.string)
  use name <- decode.field(1, decode.string)
  use notes <- decode.field(2, decode.string)
  use location_id <- decode.field(3, decode.string)
  decode.success(Item(id:, name:, notes:, location_id:, photos: []))
}

fn items(db: sqlight.Connection) -> List(Item) {
  let assert Ok(rows) =
    sqlight.query(
      "select " <> item_columns <> " from items",
      on: db,
      with: [],
      expecting: item_decoder(),
    )
  with_photos(db, rows, "", [])
}

pub fn get_item(db: sqlight.Connection, id: String) -> Result(Item, Problem) {
  let assert Ok(rows) =
    sqlight.query(
      "select " <> item_columns <> " from items where id = ?",
      on: db,
      with: [sqlight.text(id)],
      expecting: item_decoder(),
    )
  case with_photos(db, rows, "where item_id = ?", [sqlight.text(id)]) {
    [item] -> Ok(item)
    _ -> Error(NotFound)
  }
}

/// Fills in the items' photos from the `photos` rows `where` picks.
fn with_photos(
  db: sqlight.Connection,
  items: List(Item),
  where: String,
  with: List(sqlight.Value),
) -> List(Item) {
  let photos = photos(db, where, with)
  list.map(items, fn(item) {
    Item(..item, photos: dict.get(photos, item.id) |> result.unwrap([]))
  })
}

/// Each item's photo files, oldest first.
fn photos(
  db: sqlight.Connection,
  where: String,
  with: List(sqlight.Value),
) -> Dict(String, List(String)) {
  let decoder = {
    use item_id <- decode.field(0, decode.string)
    use file <- decode.field(1, decode.string)
    decode.success(#(item_id, file))
  }
  // Newest first, since each one is put in front of the ones after it.
  let assert Ok(rows) =
    sqlight.query(
      "select item_id, file from photos " <> where <> " order by id desc",
      on: db,
      with:,
      expecting: decoder,
    )
  list.fold(rows, dict.new(), fn(photos, row) {
    let #(item_id, file) = row
    dict.upsert(photos, item_id, fn(files) {
      [file, ..option.unwrap(files, [])]
    })
  })
}

pub fn create_item(
  db: sqlight.Connection,
  name: String,
  notes: String,
  location_id: String,
) -> Result(Item, Problem) {
  use name <- result.try(
    inventory.clean_name(name) |> result.replace_error(InvalidName),
  )
  use _ <- result.try(location_exists(db, location_id))
  let item =
    Item(id: uuid.v7_string(), name:, notes:, location_id:, photos: [])
  exec(
    db,
    "insert into items (id, name, notes, location_id) values (?, ?, ?, ?)",
    [
      sqlight.text(item.id),
      sqlight.text(name),
      sqlight.text(notes),
      sqlight.text(location_id),
    ],
  )
  Ok(item)
}

pub fn update_item(
  db: sqlight.Connection,
  id: String,
  name: String,
  notes: String,
  location_id: String,
) -> Result(Item, Problem) {
  use name <- result.try(
    inventory.clean_name(name) |> result.replace_error(InvalidName),
  )
  use item <- result.try(get_item(db, id))
  use _ <- result.try(location_exists(db, location_id))
  exec(
    db,
    "update items set name = ?, notes = ?, location_id = ? where id = ?",
    [
      sqlight.text(name),
      sqlight.text(notes),
      sqlight.text(location_id),
      sqlight.text(id),
    ],
  )
  Ok(Item(..item, name:, notes:, location_id:))
}

/// Returns the deleted item and its files' names on disk, so the photos
/// and the files can be removed too. The `photos` and `attachments` rows
/// go with the item (`on delete cascade`).
pub fn delete_item(
  db: sqlight.Connection,
  id: String,
) -> Result(#(Item, List(String)), Problem) {
  use item <- result.try(get_item(db, id))
  let assert Ok(files) =
    sqlight.query(
      "select file from attachments where item_id = ?",
      on: db,
      with: [sqlight.text(id)],
      expecting: decode.field(0, decode.string, decode.success),
    )
  exec(db, "delete from items where id = ?", [sqlight.text(id)])
  Ok(#(item, files))
}

/// Keeps `file`, already saved on disk, as the item's newest photo.
pub fn add_photo(db: sqlight.Connection, item_id: String, file: String) -> Nil {
  exec(db, "insert into photos (item_id, file) values (?, ?)", [
    sqlight.text(item_id),
    sqlight.text(file),
  ])
}

/// `Ok` once the row is gone, so the file can be removed too.
pub fn delete_photo(
  db: sqlight.Connection,
  item_id: String,
  file: String,
) -> Result(Nil, Problem) {
  let assert Ok(deleted) =
    sqlight.query(
      "delete from photos where item_id = ? and file = ? returning file",
      on: db,
      with: [sqlight.text(item_id), sqlight.text(file)],
      expecting: decode.field(0, decode.string, decode.success),
    )
  case deleted {
    [_] -> Ok(Nil)
    _ -> Error(NotFound)
  }
}

// Attachments ----------------------------------------------------------------

fn attachments(db: sqlight.Connection) -> List(Attachment) {
  let decoder = {
    use id <- decode.field(0, decode.string)
    use item_id <- decode.field(1, decode.string)
    use name <- decode.field(2, decode.string)
    decode.success(Attachment(id:, item_id:, name:))
  }
  let assert Ok(rows) =
    sqlight.query(
      "select id, item_id, name from attachments",
      on: db,
      with: [],
      expecting: decoder,
    )
  rows
}

/// Keeps `file`, already saved on disk, as one of the item's files.
pub fn add_attachment(
  db: sqlight.Connection,
  item_id: String,
  name: String,
  file: String,
) -> Attachment {
  let attachment =
    Attachment(
      id: uuid.v7_string(),
      item_id:,
      name: inventory.clean_file_name(name),
    )
  exec(
    db,
    "insert into attachments (id, item_id, name, file) values (?, ?, ?, ?)",
    [
      sqlight.text(attachment.id),
      sqlight.text(item_id),
      sqlight.text(attachment.name),
      sqlight.text(file),
    ],
  )
  attachment
}

/// The name it was uploaded with, and its name on disk.
pub fn get_attachment(
  db: sqlight.Connection,
  id: String,
) -> Result(#(String, String), Problem) {
  let decoder = {
    use name <- decode.field(0, decode.string)
    use file <- decode.field(1, decode.string)
    decode.success(#(name, file))
  }
  let assert Ok(rows) =
    sqlight.query(
      "select name, file from attachments where id = ?",
      on: db,
      with: [sqlight.text(id)],
      expecting: decoder,
    )
  case rows {
    [row] -> Ok(row)
    _ -> Error(NotFound)
  }
}

/// Returns its name on disk, so the file can be removed too.
pub fn delete_attachment(
  db: sqlight.Connection,
  id: String,
) -> Result(String, Problem) {
  let assert Ok(deleted) =
    sqlight.query(
      "delete from attachments where id = ? returning file",
      on: db,
      with: [sqlight.text(id)],
      expecting: decode.field(0, decode.string, decode.success),
    )
  case deleted {
    [file] -> Ok(file)
    _ -> Error(NotFound)
  }
}

fn exec(db: sqlight.Connection, sql: String, with: List(sqlight.Value)) -> Nil {
  let assert Ok(_) =
    sqlight.query(sql, on: db, with:, expecting: decode.success(Nil))
  Nil
}
