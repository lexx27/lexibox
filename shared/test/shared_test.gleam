import gleam/list
import gleam/option.{None, Some}
import gleeunit
import shared/inventory.{Attachment, Inventory, Item, Location}
import shared/labels

pub fn main() -> Nil {
  gleeunit.main()
}

const house = Location("h", "House", None, None)

const garage = Location("g", "Garage", Some("h"), None)

const shelf = Location("s", "Shelf 2", Some("g"), None)

pub fn path_label_walks_up_to_the_top_test() {
  assert inventory.path_label([shelf, house, garage], "s")
    == "House › Garage › Shelf 2"
}

pub fn path_ends_even_if_the_data_has_a_loop_test() {
  let a = Location("a", "A", Some("b"), None)
  let b = Location("b", "B", Some("a"), None)
  assert inventory.path_label([a, b], "a") == "B › A"
}

pub fn a_location_cannot_move_inside_itself_test() {
  let locations = [house, garage, shelf]
  assert inventory.would_cycle(locations, "g", Some("s"))
  assert inventory.would_cycle(locations, "g", Some("g"))
  assert !inventory.would_cycle(locations, "s", Some("h"))
  assert !inventory.would_cycle(locations, "g", None)
}

pub fn search_matches_every_word_across_name_notes_and_place_test() {
  let drill = Item("1", "Drill", "Bosch, 18V", "s", [])
  let tent = Item("2", "Tent", "", "h", [])
  let inv = Inventory([house, garage, shelf], [drill, tent], [])
  assert inventory.search(inv, "garage bosch") == [drill]
  assert inventory.search(inv, "HOUSE") == [drill, tent]
  assert inventory.search(inv, "  ") == []
}

pub fn search_ignores_greek_accents_and_final_sigma_test() {
  let keys = Item("1", "Κλειδιά αποθήκης", "", "h", [])
  let inv = Inventory([house], [keys], [])
  assert inventory.search(inv, "κλειδια") == [keys]
  assert inventory.search(inv, "ΚΛΕΙΔΙΆ") == [keys]
  assert inventory.search(inv, "αποθηκησ") == [keys]
  assert inventory.search(inv, "αποθήκης") == [keys]
}

pub fn everything_inside_includes_places_within_places_test() {
  let drill = Item("1", "Drill", "", "s", [])
  let tent = Item("2", "Tent", "", "h", [])
  let inv = Inventory([house, garage, shelf], [drill, tent], [])
  assert inventory.everything_inside(inv, "g") == [drill]
  assert inventory.everything_inside(inv, "h") == [drill, tent]
  assert inventory.everything_inside(inv, "s") == [drill]
}

pub fn recent_is_newest_first_by_id_test() {
  // UUID v7 ids sort by the time they were made.
  let old = Item("0190a000-0000-7000-8000-000000000000", "Old", "", "h", [])
  let new = Item("0190b000-0000-7000-8000-000000000000", "New", "", "h", [])
  let newer = Item("0190c000-0000-7000-8000-000000000000", "Newer", "", "h", [])
  assert inventory.recent([new, old, newer], 2) == [newer, new]
}

// Labels -------------------------------------------------------------------

pub fn print_one_label_when_to_is_empty_test() {
  assert labels.print_range("7", "") == Ok(#(7, 7))
}

pub fn print_a_range_either_way_round_test() {
  assert labels.print_range("1", "25") == Ok(#(1, 25))
  assert labels.print_range("25", "1") == Ok(#(1, 25))
}

pub fn print_needs_numbers_test() {
  assert labels.print_range("", "") == Error(Nil)
  assert labels.print_range("1", "x") == Error(Nil)
}

pub fn no_animal_repeats_within_40_labels_test() {
  let first_40 = list.map(labels.numbers(1, 40), labels.animal)
  assert list.length(list.unique(first_40)) == 40
  assert labels.animal(41) == labels.animal(1)
}

pub fn a_labelled_place_shows_its_label_test() {
  let box = Location("b", "Red box", Some("g"), Some(5))
  assert inventory.place_name(box) == "Red box 5 🦊"
  assert inventory.place_name(garage) == "Garage"
}

pub fn search_finds_what_is_in_a_box_by_its_label_test() {
  let box = Location("b", "Red box", Some("g"), Some(5))
  let lights = Item("1", "Lights", "", "b", [])
  let inv = Inventory([house, garage, box], [lights], [])
  assert inventory.search(inv, "5") == [lights]
}

pub fn search_places_finds_a_place_by_its_name_or_label_test() {
  let box = Location("b", "Red box", Some("g"), Some(5))
  let inv = Inventory([house, garage, shelf, box], [], [])
  assert inventory.search_places(inv, "garage") == [garage]
  assert inventory.search_places(inv, "5") == [box]
  assert inventory.search_places(inv, "RED box") == [box]
  assert inventory.search_places(inv, "garage shelf") == []
  assert inventory.search_places(inv, " ") == []
}

pub fn search_finds_things_by_their_file_names_test() {
  let drill = Item("1", "Drill", "", "s", [])
  let tent = Item("2", "Tent", "", "h", [])
  let warranty = Attachment("a", "1", "Bosch warranty.pdf")
  let inv = Inventory([house, garage, shelf], [drill, tent], [warranty])
  assert inventory.search(inv, "warranty") == [drill]
}

pub fn a_file_name_loses_its_folder_and_is_never_empty_test() {
  assert inventory.clean_file_name("C:\\Users\\me\\receipt.pdf")
    == "receipt.pdf"
  assert inventory.clean_file_name(" scans/manual.pdf ") == "manual.pdf"
  assert inventory.clean_file_name("  ") == "File"
}

// Access -----------------------------------------------------------------------

pub fn a_given_place_shows_with_everything_inside_and_nothing_else_test() {
  let attic = Location("a", "Attic", Some("h"), None)
  let drill = Item("d", "Drill", "", "s", [])
  let lamp = Item("l", "Lamp", "", "a", [])
  let everything =
    Inventory(
      locations: [house, garage, shelf, attic],
      items: [drill, lamp],
      attachments: [
        Attachment("r", "d", "receipt.pdf"),
        Attachment("m", "l", "manual.pdf"),
      ],
    )

  let seen = inventory.visible(everything, ["g"])

  // The garage is top-level for them: they don't see the house.
  assert seen.locations == [Location(..garage, parent_id: None), shelf]
  assert seen.items == [drill]
  assert seen.attachments == [Attachment("r", "d", "receipt.pdf")]
}

pub fn access_says_whether_a_place_was_given_or_one_above_it_test() {
  let locations = [house, garage, shelf]
  assert inventory.access(locations, ["g"], "g") == inventory.Given
  assert inventory.access(locations, ["g"], "s") == inventory.Above
  assert inventory.access(locations, ["g"], "h") == inventory.NoAccess
  assert inventory.access(locations, [], "s") == inventory.NoAccess
}
