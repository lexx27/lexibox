//// The pages, and their URLs.

import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/uri.{type Uri}

/// A thing's and a place's secondary actions each have their own page,
/// linked from the "More" menu at the end of its title.
pub type Route {
  HomePage
  LocationPage(id: String)
  EditLocationPage(id: String)
  /// Adding a place inside place `id`.
  NewPlacePage(in: String)
  LocationLabelPage(id: String)
  DeleteLocationPage(id: String)
  /// Who can see the place, and sharing it.
  LocationPeoplePage(id: String)
  /// Printing sheets of labels.
  LabelsPage
  /// Where a printed label's QR code leads: the place it's on, or a way to
  /// say what it's on.
  LabelPage(number: Int)
  ItemPage(id: String)
  EditItemPage(id: String)
  ItemPhotosPage(id: String)
  ItemFilesPage(id: String)
  DeleteItemPage(id: String)
  /// `in` is the place to put the new thing in, when you came from one.
  AddPage(in: Option(String))
  PeoplePage
  NotFoundPage
}

pub fn from_uri(uri: Uri) -> Route {
  case uri.path_segments(uri.path) {
    [] -> HomePage
    ["locations", id] -> LocationPage(id)
    ["locations", id, "edit"] -> EditLocationPage(id)
    ["locations", id, "new"] -> NewPlacePage(id)
    ["locations", id, "label"] -> LocationLabelPage(id)
    ["locations", id, "delete"] -> DeleteLocationPage(id)
    ["locations", id, "people"] -> LocationPeoplePage(id)
    ["labels"] -> LabelsPage
    ["l", number] ->
      case int.parse(number) {
        Ok(number) if number > 0 -> LabelPage(number)
        _ -> NotFoundPage
      }
    ["items", id] -> ItemPage(id)
    ["items", id, "edit"] -> EditItemPage(id)
    ["items", id, "photos"] -> ItemPhotosPage(id)
    ["items", id, "files"] -> ItemFilesPage(id)
    ["items", id, "delete"] -> DeleteItemPage(id)
    ["add"] -> AddPage(query_param(uri, "in"))
    ["people"] -> PeoplePage
    _ -> NotFoundPage
  }
}

pub fn to_path(route: Route) -> String {
  case route {
    HomePage | NotFoundPage -> "/"
    LocationPage(id) -> "/locations/" <> id
    EditLocationPage(id) -> "/locations/" <> id <> "/edit"
    NewPlacePage(id) -> "/locations/" <> id <> "/new"
    LocationLabelPage(id) -> "/locations/" <> id <> "/label"
    DeleteLocationPage(id) -> "/locations/" <> id <> "/delete"
    LocationPeoplePage(id) -> "/locations/" <> id <> "/people"
    LabelsPage -> "/labels"
    // Short, so the QR code on the label stays coarse and easy to scan.
    LabelPage(number) -> "/l/" <> int.to_string(number)
    ItemPage(id) -> "/items/" <> id
    EditItemPage(id) -> "/items/" <> id <> "/edit"
    ItemPhotosPage(id) -> "/items/" <> id <> "/photos"
    ItemFilesPage(id) -> "/items/" <> id <> "/files"
    DeleteItemPage(id) -> "/items/" <> id <> "/delete"
    AddPage(None) -> "/add"
    AddPage(Some(id)) -> "/add?in=" <> uri.percent_encode(id)
    PeoplePage -> "/people"
  }
}

fn query_param(uri: Uri, name: String) -> Option(String) {
  option.to_result(uri.query, Nil)
  |> result.try(uri.parse_query)
  |> result.try(list.key_find(_, name))
  |> option.from_result
}
