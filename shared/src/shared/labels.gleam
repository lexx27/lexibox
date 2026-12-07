//// The rules for printed labels. Pure, so a label always comes out the
//// same, however often it's printed.

import gleam/int
import gleam/list
import gleam/result

/// Avery 3475: 3 across and 8 down, 70 × 36 mm each.
pub const per_sheet = 24

/// Animals only: food or things on a box would read as what's in it.
/// Each has a name to say ("the fox box"), and they look different even
/// printed in grey.
const animals = [
  "🐶", "🐱", "🐭", "🐰", "🦊", "🐻", "🐼", "🐨", "🦁", "🐮", "🐷", "🐸", "🐵", "🐔", "🐧", "🦆",
  "🦉", "🦇", "🐺", "🐴", "🦄", "🐝", "🦋", "🐌", "🐞", "🐢", "🐍", "🐙", "🦀", "🐳", "🐬", "🦈",
  "🐘", "🦒", "🦓", "🐪", "🦔", "🦩", "🦘", "🦜",
]

/// The animal on label `number`. Always the same one for a number, and
/// never the same as its neighbours': it repeats only every 40 labels.
pub fn animal(number: Int) -> String {
  let index = int.modulo(number - 1, list.length(animals)) |> result.unwrap(0)
  list.drop(animals, index) |> list.first |> result.unwrap("")
}

/// What a label says, and how a labelled place is tagged on screen:
/// "14 🦊".
pub fn tag(number: Int) -> String {
  int.to_string(number) <> " " <> animal(number)
}

/// The labels to print, from the form's "From" and "To". An empty "To"
/// means just one label, and a backwards range is turned around.
pub fn print_range(from: String, to: String) -> Result(#(Int, Int), Nil) {
  use first <- result.try(int.parse(from))
  use last <- result.try(case to {
    "" -> Ok(first)
    _ -> int.parse(to)
  })
  Ok(#(int.min(first, last), int.max(first, last)))
}

/// `first` to `last`, both included.
pub fn numbers(first: Int, last: Int) -> List(Int) {
  numbers_loop(first, last, [])
}

fn numbers_loop(first: Int, last: Int, acc: List(Int)) -> List(Int) {
  case last < first {
    True -> acc
    False -> numbers_loop(first, last - 1, [last, ..acc])
  }
}

/// "1–24", or "7" for one label.
pub fn range(first: Int, last: Int) -> String {
  case first == last {
    True -> int.to_string(first)
    False -> int.to_string(first) <> "–" <> int.to_string(last)
  }
}
