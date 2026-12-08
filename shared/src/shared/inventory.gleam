//// What lexibox stores: locations nested in other locations, items in a
//// location, and files (receipts, warranties, manuals) on items. The JSON codecs live here so server and client agree on one
//// shape. Everything in this module is pure.

import gleam/dynamic/decode.{type Decoder}
import gleam/json.{type Json}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import shared/labels

pub type Location {
  /// `parent_id` is `None` for a top-level location (a house, a storage unit).
  /// `label` is the number of the printed label stuck on it, if any.
  Location(
    id: String,
    name: String,
    parent_id: Option(String),
    label: Option(Int),
  )
}

pub type Item {
  /// `photos` are the stored photos' file names, oldest first. The first
  /// is the cover (`cover`).
  Item(
    id: String,
    name: String,
    notes: String,
    location_id: String,
    photos: List(String),
  )
}

/// A file kept with an item: a receipt, a warranty, a manual. `name` is
/// the name it was uploaded with. It's opened at `/files/<id>`.
pub type Attachment {
  Attachment(id: String, item_id: String, name: String)
}

/// Everything at once. A household inventory is small enough for the
/// client to hold it all and search it locally.
pub type Inventory {
  Inventory(
    locations: List(Location),
    items: List(Item),
    attachments: List(Attachment),
  )
}

// Rules ----------------------------------------------------------------------

/// The photo that stands for the item in lists and at the top of its
/// page: the first one added.
pub fn cover(item: Item) -> Option(String) {
  list.first(item.photos) |> option.from_result
}

/// A name as it's stored: trimmed, and not empty.
pub fn clean_name(name: String) -> Result(String, Nil) {
  case string.trim(name) {
    "" -> Error(Nil)
    name -> Ok(name)
  }
}

/// The locations from the top down to `id`, `id` included. Stops at a
/// missing parent, so it always ends.
pub fn path(locations: List(Location), id: String) -> List(Location) {
  path_loop(locations, Some(id), [], list.length(locations))
}

fn path_loop(
  locations: List(Location),
  id: Option(String),
  acc: List(Location),
  fuel: Int,
) -> List(Location) {
  case id, fuel {
    None, _ | _, 0 -> acc
    Some(id), _ ->
      case list.find(locations, fn(location) { location.id == id }) {
        Ok(location) ->
          path_loop(locations, location.parent_id, [location, ..acc], fuel - 1)
        Error(Nil) -> acc
      }
  }
}

/// How a place is shown everywhere: "Red box 14 🦊" when it has a
/// label, so the place on screen matches the box on the shelf. The
/// name leads, so the page reads by what it is.
pub fn place_name(location: Location) -> String {
  case location.label {
    Some(number) -> location.name <> " " <> labels.tag(number)
    None -> location.name
  }
}

/// "House › Garage › Red box 14 🦊". Search looks in it too, so a
/// label's number finds what's in its box.
pub fn path_label(locations: List(Location), id: String) -> String {
  path(locations, id)
  |> list.map(place_name)
  |> string.join(" › ")
}

/// An uploaded file's name as it's kept: without any folder the browser
/// sent, trimmed, at most 200 characters, and never empty.
pub fn clean_file_name(name: String) -> String {
  let name =
    name
    |> string.replace("\\", "/")
    |> string.split("/")
    |> list.last
    |> result.unwrap("")
    |> string.trim
    |> string.slice(0, 200)
  case name {
    "" -> "File"
    name -> name
  }
}

pub fn children(
  locations: List(Location),
  parent_id: Option(String),
) -> List(Location) {
  locations
  |> list.filter(fn(location) { location.parent_id == parent_id })
  |> list.sort(fn(a, b) { string.compare(a.name, b.name) })
}

pub fn items_in(items: List(Item), location_id: String) -> List(Item) {
  items
  |> list.filter(fn(item) { item.location_id == location_id })
  |> list.sort(fn(a, b) { string.compare(a.name, b.name) })
}

/// The items in `location_id` and in every place inside it, at any depth.
pub fn everything_inside(
  inventory: Inventory,
  location_id: String,
) -> List(Item) {
  inventory.items
  |> list.filter(fn(item) {
    path(inventory.locations, item.location_id)
    |> list.any(fn(location) { location.id == location_id })
  })
}

/// The item's files, by name.
pub fn attachments_of(
  attachments: List(Attachment),
  item_id: String,
) -> List(Attachment) {
  attachments
  |> list.filter(fn(a) { a.item_id == item_id })
  |> list.sort(fn(a, b) { string.compare(a.name, b.name) })
}

/// The `count` most recently added items, newest first. Item ids are
/// UUID v7, which sort in the order they were made, so no timestamp is
/// needed.
pub fn recent(items: List(Item), count: Int) -> List(Item) {
  items
  |> list.sort(fn(a, b) { string.compare(b.id, a.id) })
  |> list.take(count)
}

/// Moving `id` under `new_parent` would put a location inside itself.
pub fn would_cycle(
  locations: List(Location),
  id: String,
  new_parent: Option(String),
) -> Bool {
  case new_parent {
    None -> False
    Some(parent) ->
      path(locations, parent) |> list.any(fn(location) { location.id == id })
  }
}

// Access ---------------------------------------------------------------------

/// How someone sees a place. `roots` are the places given to them: each
/// one, the places inside it and the things in all of them.
pub type Access {
  /// The place itself was given to them.
  Given
  /// A place it's in was given to them.
  Above
  NoAccess
}

pub fn access(
  locations: List(Location),
  roots: List(String),
  id: String,
) -> Access {
  case list.contains(roots, id), sees(locations, roots, id) {
    True, _ -> Given
    False, True -> Above
    False, False -> NoAccess
  }
}

/// One of `roots` is `id` or a place it's in.
pub fn sees(
  locations: List(Location),
  roots: List(String),
  id: String,
) -> Bool {
  path(locations, id) |> list.any(fn(l) { list.contains(roots, l.id) })
}

/// What someone given `roots` sees, and nothing else. A given place whose
/// parent they don't see is top-level for them, so their paths start at
/// what they were given.
pub fn visible(inventory: Inventory, roots: List(String)) -> Inventory {
  let locations =
    list.filter(inventory.locations, fn(l) {
      sees(inventory.locations, roots, l.id)
    })
  let ids = list.map(locations, fn(l) { l.id })
  let locations =
    list.map(locations, fn(l) {
      case l.parent_id {
        Some(parent) ->
          case list.contains(ids, parent) {
            True -> l
            False -> Location(..l, parent_id: None)
          }
        None -> l
      }
    })
  let items =
    list.filter(inventory.items, fn(i) { list.contains(ids, i.location_id) })
  let item_ids = list.map(items, fn(i) { i.id })
  let attachments =
    list.filter(inventory.attachments, fn(a) {
      list.contains(item_ids, a.item_id)
    })
  Inventory(locations:, items:, attachments:)
}

/// Items whose name, notes, location path or file names contain every
/// word of `query` (so "warranty" finds the things that have one),
/// ignoring case and Greek accents (see `fold`).
pub fn search(inventory: Inventory, query: String) -> List(Item) {
  case words(query) {
    [] -> []
    words ->
      inventory.items
      |> list.filter(fn(item) {
        let haystack =
          fold(
            item.name
            <> " "
            <> item.notes
            <> " "
            <> path_label(inventory.locations, item.location_id)
            <> " "
            <> file_names(inventory.attachments, item.id),
          )
        list.all(words, string.contains(haystack, _))
      })
      |> list.sort(fn(a, b) { string.compare(a.name, b.name) })
  }
}

/// Places whose shown name (with its label, so "14" finds box 14)
/// contains every word of `query`. Only the place's own name: the places
/// inside a match are found through it, not listed with it.
pub fn search_places(inventory: Inventory, query: String) -> List(Location) {
  case words(query) {
    [] -> []
    words ->
      inventory.locations
      |> list.filter(fn(location) {
        let name = fold(place_name(location))
        list.all(words, string.contains(name, _))
      })
      |> list.sort(fn(a, b) { string.compare(a.name, b.name) })
  }
}

fn words(query: String) -> List(String) {
  query
  |> fold
  |> string.split(" ")
  |> list.filter(fn(word) { word != "" })
}

fn file_names(attachments: List(Attachment), item_id: String) -> String {
  attachments
  |> list.filter_map(fn(a) {
    case a.item_id == item_id {
      True -> Ok(a.name)
      False -> Error(Nil)
    }
  })
  |> string.join(" ")
}

/// Lowercase, drop Greek accents and turn final ς into σ, so "κλειδιασ"
/// finds "Κλειδιά". Applied to both the text and the query.
fn fold(text: String) -> String {
  text
  |> string.lowercase
  |> string.to_graphemes
  |> list.map(fn(letter) {
    case letter {
      "ά" -> "α"
      "έ" -> "ε"
      "ή" -> "η"
      "ί" | "ϊ" | "ΐ" -> "ι"
      "ό" -> "ο"
      "ύ" | "ϋ" | "ΰ" -> "υ"
      "ώ" -> "ω"
      "ς" -> "σ"
      _ -> letter
    }
  })
  |> string.concat
}

// JSON -----------------------------------------------------------------------

pub fn location_to_json(location: Location) -> Json {
  json.object([
    #("id", json.string(location.id)),
    #("name", json.string(location.name)),
    #("parent_id", json.nullable(location.parent_id, json.string)),
    #("label", json.nullable(location.label, json.int)),
  ])
}

pub fn location_decoder() -> Decoder(Location) {
  use id <- decode.field("id", decode.string)
  use name <- decode.field("name", decode.string)
  use parent_id <- decode.field("parent_id", decode.optional(decode.string))
  use label <- decode.field("label", decode.optional(decode.int))
  decode.success(Location(id:, name:, parent_id:, label:))
}

pub fn item_to_json(item: Item) -> Json {
  json.object([
    #("id", json.string(item.id)),
    #("name", json.string(item.name)),
    #("notes", json.string(item.notes)),
    #("location_id", json.string(item.location_id)),
    #("photos", json.array(item.photos, json.string)),
  ])
}

pub fn item_decoder() -> Decoder(Item) {
  use id <- decode.field("id", decode.string)
  use name <- decode.field("name", decode.string)
  use notes <- decode.field("notes", decode.string)
  use location_id <- decode.field("location_id", decode.string)
  use photos <- decode.field("photos", decode.list(decode.string))
  decode.success(Item(id:, name:, notes:, location_id:, photos:))
}

pub fn attachment_to_json(attachment: Attachment) -> Json {
  json.object([
    #("id", json.string(attachment.id)),
    #("item_id", json.string(attachment.item_id)),
    #("name", json.string(attachment.name)),
  ])
}

pub fn attachment_decoder() -> Decoder(Attachment) {
  use id <- decode.field("id", decode.string)
  use item_id <- decode.field("item_id", decode.string)
  use name <- decode.field("name", decode.string)
  decode.success(Attachment(id:, item_id:, name:))
}

pub fn inventory_to_json(inventory: Inventory) -> Json {
  json.object([
    #("locations", json.array(inventory.locations, location_to_json)),
    #("items", json.array(inventory.items, item_to_json)),
    #("attachments", json.array(inventory.attachments, attachment_to_json)),
  ])
}

pub fn inventory_decoder() -> Decoder(Inventory) {
  use locations <- decode.field("locations", decode.list(location_decoder()))
  use items <- decode.field("items", decode.list(item_decoder()))
  use attachments <- decode.field(
    "attachments",
    decode.list(attachment_decoder()),
  )
  decode.success(Inventory(locations:, items:, attachments:))
}
