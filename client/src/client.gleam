//// The lexibox app. One model for the whole app; after every change the
//// whole inventory is fetched again, so there's only one way the screen
//// gets its data.

import api
import gleam/dynamic.{type Dynamic}
import gleam/dynamic/decode
import gleam/http
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import gleam/uri
import lustre
import lustre/attribute.{type Attribute} as attr
import lustre/effect.{type Effect}
import lustre/element.{type Element}
import lustre/element/html
import lustre/element/keyed
import lustre/event
import modem
import route.{
  type Route, AddPage, DeleteItemPage, DeleteLocationPage, EditItemPage,
  EditLocationPage, HomePage, ItemFilesPage, ItemPage, ItemPhotosPage, LabelPage,
  LabelsPage, LocationLabelPage, LocationPage, LocationPeoplePage, NewPlacePage,
  NotFoundPage, PeoplePage,
}
import shared/account.{type Sharing, type User}
import shared/inventory.{type Inventory, type Item, type Location, Inventory}
import shared/labels

pub fn main() -> Nil {
  let app = lustre.application(init, update, view)
  let assert Ok(_) = lustre.start(app, "#app", search_shortcut())
  Nil
}

/// Installs Ctrl+K (⌘K on a Mac) to focus search from anywhere, and returns
/// how to write it on this computer: "Ctrl K" or "⌘K".
@external(javascript, "./browser.mjs", "searchShortcut")
fn search_shortcut() -> String

// MODEL ----------------------------------------------------------------------

pub type Model {
  Model(
    route: Route,
    /// Where the app is served from, like "https://box.example.com". Box
    /// labels link to it.
    origin: String,
    session: Session,
    /// The `ADMIN_EMAIL` person: the only one who invites and removes
    /// people.
    admin: Bool,
    inventory: Remote(Inventory),
    people: Remote(List(User)),
    /// Everyone else, and how they see the place on its "Who can see
    /// this" page.
    sharing: Remote(List(Sharing)),
    search: String,
    /// The search shortcut as written on this computer, for its hint.
    search_shortcut: String,
    save: Save,
    /// Counts finished saves. Forms are keyed on it, so they start empty
    /// again after each one.
    saves: Int,
    notice: Notice,
    /// The delete button (by element id) that is asking "are you sure?".
    confirming: Option(String),
    /// The place picked last when adding an item, so adding several things
    /// to one place doesn't mean picking it each time.
    last_place: Option(String),
    /// The photos picked on the Add page, in order, each with a URL for
    /// its preview. The first will be the cover.
    add_photos: List(#(Dynamic, String)),
    /// The thing just added on the Add page, to confirm it.
    added: Option(Item),
    /// The label numbers to print.
    sheet: List(Int),
    /// The main menu, unfolded. Only narrow screens fold it (app.css).
    menu: Bool,
    /// The "More" menu at the end of a thing's or place's title, unfolded.
    more: Bool,
  )
}

/// What a search found.
pub type Found {
  Found(things: List(Item), places: List(Location))
}

pub type Remote(a) {
  Loading
  Loaded(a)
  Failed(String)
}

pub type Session {
  Checking
  SignedOut(step: SignInStep, status: Save, notice: Notice)
  SignedIn(User)
}

pub type SignInStep {
  AskEmail
  AskCode(email: String)
}

pub type Save {
  Idle
  Saving
  Uploading
}

/// Where focus goes after a save. Forms are rebuilt after each save, which
/// drops focus, so every save says where to put it.
pub type Next {
  /// Stay on the page and focus this element: the form's first field.
  FocusOn(id: String)
  /// Go to this page; focus moves to its heading.
  GoTo(Route)
  /// Stay on the page and focus its heading: the form that was used is
  /// gone or folded away.
  FocusHeading
}

pub type Notice {
  NoNotice
  Success(String)
  Problem(String)
}

fn init(search_shortcut: String) -> #(Model, Effect(Msg)) {
  let #(route, origin) = case modem.initial_uri() {
    Ok(uri) -> #(route.from_uri(uri), uri.origin(uri) |> result.unwrap(""))
    Error(Nil) -> #(HomePage, "")
  }
  let model =
    Model(
      route:,
      origin:,
      session: Checking,
      admin: False,
      inventory: Loading,
      people: Loading,
      sharing: Loading,
      search: "",
      search_shortcut:,
      save: Idle,
      saves: 0,
      notice: NoNotice,
      confirming: None,
      last_place: place_to_add_to(route, None),
      add_photos: [],
      added: None,
      sheet: [],
      menu: False,
      more: False,
    )
  #(
    model,
    effect.batch([
      modem.init(fn(uri) { BrowserChangedRoute(route.from_uri(uri)) }),
      api.get("/api/me", ApiReturnedMe),
    ]),
  )
}

// UPDATE ---------------------------------------------------------------------

type Fields =
  List(#(String, String))

pub opaque type Msg {
  BrowserChangedRoute(Route)
  ApiReturnedMe(api.Reply)
  UserSubmittedEmail(Fields)
  ApiSentCode(email: String, reply: api.Reply)
  UserSubmittedCode(email: String, fields: Fields)
  ApiVerifiedCode(api.Reply)
  UserClickedUseAnotherEmail
  UserClickedSignOut
  UserClickedMenu
  UserClickedMore
  /// Escape inside the open "More" menu.
  UserPressedEscapeInMore
  ApiSignedOut(api.Reply)
  ApiReturnedInventory(api.Reply)
  ApiReturnedPeople(api.Reply)
  ApiReturnedSharing(api.Reply)
  /// Who's given the place itself, from its "Who can see this" page.
  UserSubmittedSharing(location: Location, fields: Fields)
  UserTypedSearch(String)
  UserSubmittedNewLocation(parent_id: Option(String), fields: Fields)
  UserSubmittedLocation(id: String, fields: Fields)
  UserClickedStarterPlace(name: String)
  /// Any range, from the Labels page.
  UserSubmittedPrint(Fields)
  /// Reprint one label, from its place's page.
  UserClickedReprint(label: Int)
  /// A new place, with the label that was just scanned on it.
  UserSubmittedLabelPlace(label: Int, fields: Fields)
  /// A label goes on a place that already exists. Both come with the
  /// form: a scanned label's page picks the place, a place's page types
  /// the number.
  UserSubmittedLabel(Fields)
  UserClickedTakeLabelOff(label: Int)
  UserPickedAddPhotos(files: List(Dynamic))
  BrowserMadePreviews(photos: List(#(Dynamic, String)))
  /// `index` is the photo's place among those picked.
  UserRemovedAddPhoto(index: Int)
  UserSubmittedAdd(Fields)
  /// The thing exists; its photos, if any, are uploaded next.
  ApiCreatedItem(api.Reply)
  ApiAddedPhotos(item: Item, reply: api.Reply)
  UserSubmittedItem(id: String, fields: Fields)
  UserPickedPhotos(item_id: String, files: List(Dynamic))
  UserPickedFile(item: Item, file: Dynamic, name: String)
  UserSubmittedInvite(Fields)
  /// Deleting asks first, inline. `id` is the delete
  /// button's element id.
  UserClickedDelete(id: String)
  UserCancelledDelete(id: String)
  UserConfirmedDelete(path: String, done: String, then: Route)
  /// Any change finished. `done` is what to tell the person; `next`, where
  /// focus goes.
  ApiSaved(done: String, next: Next, reply: api.Reply)
}

fn update(model: Model, msg: Msg) -> #(Model, Effect(Msg)) {
  // Buttons stay focusable while busy (aria-disabled), so ignore repeats.
  let signing_in = case model.session {
    SignedOut(status: Saving, ..) -> True
    _ -> False
  }
  case msg {
    UserSubmittedEmail(_) | UserSubmittedCode(..) if signing_in -> #(
      model,
      effect.none(),
    )

    BrowserChangedRoute(route) -> enter(model, route)

    UserClickedMenu -> #(Model(..model, menu: !model.menu), effect.none())

    UserClickedMore -> #(Model(..model, more: !model.more), effect.none())

    // Focus goes back to the button, as it may have been on a link that's
    // now hidden.
    UserPressedEscapeInMore -> #(
      Model(..model, more: False),
      focus("more-button"),
    )

    ApiReturnedMe(reply) ->
      case api.decode(reply, me_decoder()) {
        Ok(#(user, admin)) -> signed_in(model, user, admin)
        Error(_) -> #(signed_out(model), sync_title())
      }

    UserSubmittedEmail(fields) -> {
      let email = field(fields, "email")
      #(
        Model(
          ..model,
          session: SignedOut(sign_in_step(model), Saving, NoNotice),
        ),
        api.send(
          http.Post,
          "/api/auth/code",
          Some(json.object([#("email", json.string(email))])),
          ApiSentCode(email, _),
        ),
      )
    }

    ApiSentCode(email:, reply:) ->
      case reply {
        Ok(_) -> {
          // Asked again from the code step: say so, or nothing seems to happen.
          let notice = case sign_in_step(model) {
            AskCode(_) ->
              Success(
                "If " <> email <> " has been invited, a new code is on its way.",
              )
            AskEmail -> NoNotice
          }
          #(
            Model(..model, session: SignedOut(AskCode(email), Idle, notice)),
            sync_title(),
          )
        }
        Error(code) -> #(
          Model(
            ..model,
            session: SignedOut(
              sign_in_step(model),
              Idle,
              Problem(explain(code)),
            ),
          ),
          effect.none(),
        )
      }

    UserSubmittedCode(email:, fields:) -> #(
      Model(..model, session: SignedOut(AskCode(email), Saving, NoNotice)),
      api.send(
        http.Post,
        "/api/auth/verify",
        Some(
          json.object([
            #("email", json.string(email)),
            #("code", json.string(field(fields, "code"))),
          ]),
        ),
        ApiVerifiedCode,
      ),
    )

    ApiVerifiedCode(reply) ->
      case api.decode(reply, me_decoder()), model.session {
        Ok(#(user, admin)), _ -> signed_in(model, user, admin)
        Error(code), SignedOut(step:, ..) -> #(
          Model(..model, session: SignedOut(step, Idle, Problem(explain(code)))),
          effect.none(),
        )
        Error(_), _ -> #(model, effect.none())
      }

    UserClickedUseAnotherEmail -> #(signed_out(model), sync_title())

    UserClickedSignOut -> #(
      model,
      api.send(http.Post, "/api/auth/logout", None, ApiSignedOut),
    )

    ApiSignedOut(_) -> #(signed_out(model), sync_title())

    ApiReturnedInventory(reply) ->
      case api.decode(reply, inventory.inventory_decoder()) {
        Ok(inventory) -> #(
          Model(..model, inventory: Loaded(inventory)),
          sync_title(),
        )
        Error("unauthorised") -> #(signed_out(model), effect.none())
        Error(code) -> #(
          Model(..model, inventory: Failed(explain(code))),
          effect.none(),
        )
      }

    ApiReturnedPeople(reply) ->
      case api.decode(reply, decode.list(account.user_decoder())) {
        Ok(people) -> #(Model(..model, people: Loaded(people)), effect.none())
        Error(code) -> #(
          Model(..model, people: Failed(explain(code))),
          effect.none(),
        )
      }

    ApiReturnedSharing(reply) ->
      case api.decode(reply, decode.list(account.sharing_decoder())) {
        Ok(sharing) -> #(
          Model(..model, sharing: Loaded(sharing)),
          effect.none(),
        )
        Error(code) -> #(
          Model(..model, sharing: Failed(explain(code))),
          effect.none(),
        )
      }

    UserSubmittedSharing(location:, fields:) -> {
      let user_ids =
        list.filter_map(fields, fn(field) {
          case field {
            #("user", id) -> Ok(id)
            _ -> Error(Nil)
          }
        })
      saving(
        model,
        api.send(
          http.Put,
          "/api/locations/" <> location.id <> "/people",
          Some(json.object([#("user_ids", json.array(user_ids, json.string))])),
          ApiSaved(
            "Saved who can see " <> location.name <> ".",
            GoTo(LocationPage(location.id)),
            _,
          ),
        ),
      )
    }

    UserTypedSearch(search) -> #(Model(..model, search:), effect.none())

    UserSubmittedNewLocation(parent_id:, fields:) -> {
      let name = string.trim(field(fields, "name"))
      // Optional: a label that's already stuck on it.
      let label = int.parse(field(fields, "label")) |> option.from_result
      saving(
        model,
        api.send(
          http.Post,
          "/api/locations",
          Some(new_place_json(name, parent_id, label)),
          ApiSaved(
            case label {
              Some(number) ->
                "Added "
                <> name
                <> " with label "
                <> int.to_string(number)
                <> "."
              None -> "Added " <> name <> "."
            },
            after_new_place(model),
            _,
          ),
        ),
      )
    }

    UserSubmittedLocation(id:, fields:) ->
      saving(
        model,
        api.send(
          http.Put,
          "/api/locations/" <> id,
          Some(location_json(
            field(fields, "name"),
            optional(field(fields, "parent_id")),
          )),
          ApiSaved(place_saved(model, id, fields), GoTo(LocationPage(id)), _),
        ),
      )

    UserSubmittedPrint(fields) ->
      case labels.print_range(field(fields, "from"), field(fields, "to")) {
        Ok(#(first, last)) -> print_labels(model, first, last)
        Error(Nil) -> #(model, effect.none())
      }

    UserClickedReprint(label) -> print_labels(model, label, label)

    UserSubmittedLabelPlace(label:, fields:) ->
      saving(
        model,
        api.send(
          http.Post,
          "/api/locations",
          Some(new_place_json(
            field(fields, "name"),
            optional(field(fields, "parent_id")),
            Some(label),
          )),
          ApiSaved(
            "Label "
              <> int.to_string(label)
              <> " is on "
              <> string.trim(field(fields, "name"))
              <> " now.",
            FocusHeading,
            _,
          ),
        ),
      )

    UserSubmittedLabel(fields) -> {
      let location_id = field(fields, "location_id")
      let name = case model.inventory {
        Loaded(inventory) ->
          list.find(inventory.locations, fn(l) { l.id == location_id })
          |> result.map(fn(l) { l.name })
          |> result.unwrap("it")
        _ -> "it"
      }
      case int.parse(field(fields, "number")) {
        Ok(label) ->
          saving(
            model,
            api.send(
              http.Put,
              "/api/labels/" <> int.to_string(label),
              Some(json.object([#("location_id", json.string(location_id))])),
              ApiSaved(
                "Label " <> int.to_string(label) <> " is on " <> name <> " now.",
                FocusHeading,
                _,
              ),
            ),
          )
        Error(Nil) -> #(model, effect.none())
      }
    }

    UserClickedTakeLabelOff(label) ->
      saving(
        model,
        api.send(
          http.Put,
          "/api/labels/" <> int.to_string(label),
          Some(json.object([#("location_id", json.null())])),
          ApiSaved(
            "Took label "
              <> int.to_string(label)
              <> " off. Scan it to put it on something else.",
            FocusHeading,
            _,
          ),
        ),
      )

    UserClickedStarterPlace(name) ->
      saving(
        model,
        api.send(
          http.Post,
          "/api/locations",
          Some(new_place_json(name, None, None)),
          ApiSaved("Added " <> name <> ".", after_new_place(model), _),
        ),
      )

    UserPickedAddPhotos([]) -> #(model, effect.none())
    UserPickedAddPhotos(files) -> #(model, {
      use dispatch <- effect.from
      dispatch(
        BrowserMadePreviews(
          list.map(files, fn(file) { #(file, object_url(file)) }),
        ),
      )
    })

    // Picking again adds to the ones already picked.
    BrowserMadePreviews(photos) -> #(
      Model(..model, add_photos: list.append(model.add_photos, photos)),
      focus("add-name"),
    )

    UserRemovedAddPhoto(_) if model.save != Idle -> #(model, effect.none())
    UserRemovedAddPhoto(index) -> #(
      Model(
        ..model,
        add_photos: list.append(
          list.take(model.add_photos, index),
          list.drop(model.add_photos, index + 1),
        ),
      ),
      focus("add-photo"),
    )

    UserSubmittedAdd(fields) -> {
      let location_id = field(fields, "location_id")
      let #(model, effect) =
        saving(
          model,
          api.send(
            http.Post,
            "/api/items",
            Some(item_json(fields, location_id)),
            ApiCreatedItem,
          ),
        )
      #(Model(..model, last_place: Some(location_id)), effect)
    }

    ApiCreatedItem(reply) ->
      case api.decode(reply, inventory.item_decoder()), model.add_photos {
        Ok(item), [] -> added(model, item, NoNotice)
        Ok(item), photos -> #(
          Model(..model, save: Uploading),
          api.upload(
            http.Post,
            "/api/items/" <> item.id <> "/photos",
            list.map(photos, fn(photo) { photo.0 }),
            photos: True,
            to_msg: ApiAddedPhotos(item, _),
          ),
        )
        Error("unauthorised"), _ -> #(signed_out(model), effect.none())
        Error(code), _ -> #(
          Model(..model, save: Idle, notice: Problem(explain(code))),
          show_notice(),
        )
      }

    ApiAddedPhotos(item:, reply:) ->
      case reply, model.add_photos {
        Ok(_), _ -> added(model, item, NoNotice)
        Error(code), [_] ->
          added(
            model,
            item,
            Problem(
              "Added "
              <> item.name
              <> ", but the photo didn't upload. "
              <> explain(code)
              <> " You can add it on its page.",
            ),
          )
        Error(code), _ ->
          added(
            model,
            item,
            Problem(
              "Added "
              <> item.name
              <> ", but not all its photos uploaded. "
              <> explain(code)
              <> " You can add the rest on its page.",
            ),
          )
      }

    UserSubmittedItem(id:, fields:) ->
      saving(
        model,
        api.send(
          http.Put,
          "/api/items/" <> id,
          Some(item_json(fields, field(fields, "location_id"))),
          ApiSaved(item_saved(model, id, fields), GoTo(ItemPage(id)), _),
        ),
      )

    UserPickedPhotos(files: [], ..) -> #(model, effect.none())
    UserPickedPhotos(item_id:, files:) ->
      busy(
        model,
        Uploading,
        api.upload(
          http.Post,
          "/api/items/" <> item_id <> "/photos",
          files,
          photos: True,
          to_msg: ApiSaved(
            case files {
              [_] -> "Photo added."
              _ -> int.to_string(list.length(files)) <> " photos added."
            },
            FocusOn("photo"),
            _,
          ),
        ),
      )

    UserPickedFile(item:, file:, name:) ->
      busy(
        model,
        Uploading,
        api.upload(
          http.Post,
          "/api/items/" <> item.id <> "/files?name=" <> uri.percent_encode(name),
          [file],
          photos: False,
          to_msg: ApiSaved(
            "Added " <> name <> " to " <> item.name <> ".",
            FocusOn("file"),
            _,
          ),
        ),
      )

    UserSubmittedInvite(fields) ->
      saving(
        model,
        api.send(
          http.Post,
          "/api/people",
          Some(
            json.object([
              #("email", json.string(field(fields, "email"))),
              #("location_id", json.string(field(fields, "location_id"))),
            ]),
          ),
          ApiSaved(
            field(fields, "email") <> " can now sign in.",
            FocusOn("invite-email"),
            _,
          ),
        ),
      )

    UserClickedDelete(id) -> #(
      Model(..model, confirming: Some(id)),
      focus(id <> "-cancel"),
    )

    UserCancelledDelete(_) if model.save != Idle -> #(model, effect.none())
    UserCancelledDelete(id) -> #(Model(..model, confirming: None), focus(id))

    UserConfirmedDelete(path:, done:, then:) ->
      saving(
        model,
        api.send(http.Delete, path, None, ApiSaved(done, GoTo(then), _)),
      )

    ApiSaved(done:, next:, reply:) ->
      case reply {
        Ok(_) -> {
          // Going to another page happens here, not through modem, which
          // would clear the notice that says what was done.
          let reload = load_page_data(model.route)
          let #(model, go) = case next {
            GoTo(route) if route != model.route -> {
              let #(model, entered) = enter(model, route)
              #(model, effect.batch([push_url(route.to_path(route)), entered]))
            }
            FocusOn(id) -> #(model, effect.batch([reload, focus(id)]))
            // Already there (removing a file, a photo, a person): stay.
            GoTo(_) | FocusHeading -> #(
              model,
              effect.batch([reload, focus_heading()]),
            )
          }
          #(
            Model(
              ..model,
              save: Idle,
              saves: model.saves + 1,
              notice: Success(done),
              confirming: None,
            ),
            go,
          )
        }
        Error("unauthorised") -> #(signed_out(model), effect.none())
        Error(code) -> #(
          Model(
            ..model,
            save: Idle,
            notice: Problem(explain(code)),
            confirming: None,
          ),
          effect.batch([
            // Back to the delete button that was asking, if one was.
            case model.confirming {
              Some(id) -> focus(id)
              None -> effect.none()
            },
            show_notice(),
          ]),
        )
      }
  }
}

/// Arriving on a page: it starts fresh, with its data and focus on its
/// heading.
fn enter(model: Model, route: Route) -> #(Model, Effect(Msg)) {
  #(
    Model(
      ..model,
      route:,
      notice: NoNotice,
      search: "",
      confirming: None,
      added: None,
      add_photos: [],
      last_place: place_to_add_to(route, model.last_place),
      menu: False,
      more: False,
    ),
    effect.batch([load_page_data(route), focus_heading(), sync_title()]),
  )
}

/// Labels `first` to `last`, sent to the printer.
fn print_labels(model: Model, first: Int, last: Int) -> #(Model, Effect(Msg)) {
  #(
    Model(
      ..model,
      sheet: labels.numbers(first, last),
      notice: Success(case first == last {
        True -> "Label " <> labels.range(first, last) <> " sent to print."
        False -> "Labels " <> labels.range(first, last) <> " sent to print."
      }),
    ),
    print(),
  )
}

/// Coming to Add from a place presets that place, also on a reload.
fn place_to_add_to(route: Route, last: Option(String)) -> Option(String) {
  case route {
    AddPage(Some(id)) -> Some(id)
    _ -> last
  }
}

/// Where focus goes after adding a place: the first one ever turns the
/// welcome page into the next step.
fn after_new_place(model: Model) -> Next {
  case model.inventory {
    Loaded(Inventory(locations: [], ..)) -> FocusOn("next-step")
    _ -> FocusOn("new-location-name")
  }
}

/// Say what a save did: a move names where it went, as finding it
/// later depends on it; anything else just names the thing.
fn item_saved(model: Model, id: String, fields: Fields) -> String {
  let name = string.trim(field(fields, "name"))
  let to = field(fields, "location_id")
  case model.inventory {
    Loaded(inventory) ->
      case list.find(inventory.items, fn(item) { item.id == id }) {
        Ok(before) if before.location_id != to ->
          "Moved "
          <> name
          <> " to "
          <> inventory.path_label(inventory.locations, to)
          <> "."
        _ -> "Saved " <> name <> "."
      }
    _ -> "Saved " <> name <> "."
  }
}

/// The same for a place: a move names where it went.
fn place_saved(model: Model, id: String, fields: Fields) -> String {
  let name = string.trim(field(fields, "name"))
  let to = optional(field(fields, "parent_id"))
  let moved = case model.inventory {
    Loaded(inventory) ->
      case list.find(inventory.locations, fn(l) { l.id == id }) {
        Ok(before) if before.parent_id != to -> Some(inventory)
        _ -> None
      }
    _ -> None
  }
  case moved, to {
    Some(inventory), Some(parent) ->
      "Moved "
      <> name
      <> " to "
      <> inventory.path_label(inventory.locations, parent)
      <> "."
    Some(_), None -> name <> " isn't inside another place now."
    None, _ -> "Saved " <> name <> "."
  }
}

/// A thing was added on the Add page: confirm it, and get the form ready
/// for the next one.
fn added(model: Model, item: Item, notice: Notice) -> #(Model, Effect(Msg)) {
  #(
    Model(
      ..model,
      save: Idle,
      saves: model.saves + 1,
      added: Some(item),
      add_photos: [],
      notice:,
    ),
    effect.batch([load_page_data(model.route), focus("add-name")]),
  )
}

/// `/api/me`: who's signed in, and whether they're the admin.
fn me_decoder() -> decode.Decoder(#(User, Bool)) {
  use user <- decode.then(account.user_decoder())
  use admin <- decode.optional_field("admin", False, decode.bool)
  decode.success(#(user, admin))
}

fn signed_in(model: Model, user: User, admin: Bool) -> #(Model, Effect(Msg)) {
  #(
    Model(..model, session: SignedIn(user), admin:, notice: NoNotice),
    load_page_data(model.route),
  )
}

fn sign_in_step(model: Model) -> SignInStep {
  case model.session {
    SignedOut(step:, ..) -> step
    _ -> AskEmail
  }
}

fn signed_out(model: Model) -> Model {
  Model(
    ..model,
    session: SignedOut(AskEmail, Idle, NoNotice),
    admin: False,
    inventory: Loading,
    people: Loading,
    sharing: Loading,
    save: Idle,
  )
}

fn saving(model: Model, effect: Effect(Msg)) -> #(Model, Effect(Msg)) {
  busy(model, Saving, effect)
}

/// One save at a time: a second one while busy is ignored.
fn busy(model: Model, as_: Save, effect: Effect(Msg)) -> #(Model, Effect(Msg)) {
  case model.save {
    Idle -> #(Model(..model, save: as_, notice: NoNotice), effect)
    _ -> #(model, effect.none())
  }
}

/// The inventory is needed everywhere; the people list only on its page.
fn load_page_data(route: Route) -> Effect(Msg) {
  let inventory = api.get("/api/inventory", ApiReturnedInventory)
  case route {
    PeoplePage ->
      effect.batch([inventory, api.get("/api/people", ApiReturnedPeople)])
    LocationPeoplePage(id) ->
      effect.batch([
        inventory,
        api.get("/api/locations/" <> id <> "/people", ApiReturnedSharing),
      ])
    _ -> inventory
  }
}

fn focus_heading() -> Effect(Msg) {
  use _, _ <- effect.after_paint
  do_focus_heading()
}

@external(javascript, "./browser.mjs", "focusHeading")
fn do_focus_heading() -> Nil

/// After paint, so the sheet is on the page. `browser.mjs` also waits
/// for its QR codes to load.
fn print() -> Effect(Msg) {
  use _, _ <- effect.after_paint
  do_print()
}

@external(javascript, "./browser.mjs", "print")
fn do_print() -> Nil

/// The tab's title follows the page's `h1`, so it's defined in one place.
fn sync_title() -> Effect(Msg) {
  use _, _ <- effect.after_paint
  do_sync_title()
}

@external(javascript, "./browser.mjs", "syncTitle")
fn do_sync_title() -> Nil

/// The notice is at the top; a form that failed may be far below it.
fn show_notice() -> Effect(Msg) {
  use _, _ <- effect.after_paint
  do_show_notice()
}

@external(javascript, "./browser.mjs", "showNotice")
fn do_show_notice() -> Nil

fn push_url(path: String) -> Effect(Msg) {
  use _ <- effect.from
  do_push_url(path)
}

@external(javascript, "./browser.mjs", "pushUrl")
fn do_push_url(path: String) -> Nil

@external(javascript, "./browser.mjs", "objectUrl")
fn object_url(file: Dynamic) -> String

/// The photos picked in a file input, in order. `multiple` lets people
/// pick several at once.
fn on_pick_photos(to_msg: fn(List(Dynamic)) -> Msg) -> Attribute(Msg) {
  event.on("change", {
    use files <- decode.subfield(["target", "files"], decode.dynamic)
    decode.success(to_msg(picked_files(files)))
  })
}

@external(javascript, "./browser.mjs", "files")
fn picked_files(file_list: Dynamic) -> List(Dynamic)

fn focus(id: String) -> Effect(Msg) {
  use _, _ <- effect.after_paint
  do_focus(id)
}

@external(javascript, "./browser.mjs", "focus")
fn do_focus(id: String) -> Nil

/// A new place, maybe with a label already on it.
fn new_place_json(
  name: String,
  parent_id: Option(String),
  label: Option(Int),
) -> json.Json {
  json.object([
    #("name", json.string(name)),
    #("parent_id", json.nullable(parent_id, json.string)),
    #("label", json.nullable(label, json.int)),
  ])
}

fn location_json(name: String, parent_id: Option(String)) -> json.Json {
  json.object([
    #("name", json.string(name)),
    #("parent_id", json.nullable(parent_id, json.string)),
  ])
}

fn item_json(fields: Fields, location_id: String) -> json.Json {
  json.object([
    #("name", json.string(field(fields, "name"))),
    #("notes", json.string(string.trim(field(fields, "notes")))),
    #("location_id", json.string(location_id)),
  ])
}

fn field(fields: Fields, name: String) -> String {
  case list.key_find(fields, name) {
    Ok(value) -> value
    Error(Nil) -> ""
  }
}

fn optional(value: String) -> Option(String) {
  case value {
    "" -> None
    value -> Some(value)
  }
}

/// What a server error code means, said so the person knows what to do.
fn explain(code: String) -> String {
  case code {
    "invalid" | "invalid_email" -> "That doesn't look like an email address."
    "invalid_code" ->
      "That code is wrong or has expired. Check it, or ask for a new one."
    "too_many_attempts" -> "Too many wrong tries. Ask for a new code."
    "too_many_codes" -> "Too many codes asked for. Try again in 15 minutes."
    "email_failed" -> "The email couldn't be sent. Try again in a few minutes."
    "invalid_name" -> "Give it a name first."
    "would_cycle" ->
      "A place can't go inside itself or inside one of its own places."
    "not_empty" -> "Empty this place first: move or delete what's inside it."
    // A place or thing they can't see answers a bare 404.
    "not_found" | "status_404" ->
      "That's gone. Someone may have deleted it, or stopped sharing it with you."
    "label_taken" ->
      "That label is already on something, or that place already has a label. Take its label off first."
    "unsupported_image" -> "Use a JPEG, PNG, WebP or AVIF photo."
    "unsupported_file" -> "Use a PDF, or a JPEG, PNG, WebP or AVIF picture."
    "too_big" -> "That file is too big. The limit is 15 MB."
    "cannot_remove_self" -> "You can't remove yourself."
    "not_admin" -> "Only the admin can invite or remove people."
    "network" -> "Can't reach lexibox. Check your connection and try again."
    _ -> "Something went wrong (" <> code <> "). Try again."
  }
}

// VIEW -----------------------------------------------------------------------

fn view(model: Model) -> Element(Msg) {
  case model.session {
    Checking ->
      html.main([attr.id("main")], [html.p([], [html.text("Loading…")])])
    SignedOut(step:, status:, notice:) -> view_sign_in(step, status, notice)
    SignedIn(user) -> view_app(model, user)
  }
}

fn view_sign_in(
  step: SignInStep,
  status: Save,
  notice: Notice,
) -> Element(Msg) {
  // The code step gets its own heading: it's the moment to switch to the
  // mail app, and "Sign in" again would read as nothing happened (D7).
  let #(heading, content) = case step {
    AskEmail -> #("Sign in to lexibox", [
      html.form([attr.class("card"), event.on_submit(UserSubmittedEmail)], [
        text_field("email", "email", "Email", "", [
          attr.type_("email"),
          attr.autocomplete("email"),
          attr.required(True),
          attr.autofocus(True),
          attr.aria_describedby("email-hint"),
        ]),
        html.p([attr.id("email-hint"), attr.class("hint")], [
          html.text("No password: we email you a code to sign in with."),
        ]),
        submit("Email me a code", status),
      ]),
    ])
    AskCode(email) -> #("Check your email", [
      html.p([], [
        html.text("If "),
        html.strong([], [html.text(email)]),
        html.text(
          " has been invited, a 6-digit code is on its way. It works for 10 minutes.",
        ),
      ]),
      html.form(
        [attr.class("card"), event.on_submit(UserSubmittedCode(email, _))],
        [
          text_field("code", "code", "Code", "", [
            attr.inputmode("numeric"),
            attr.autocomplete("one-time-code"),
            attr.required(True),
            attr.autofocus(True),
          ]),
          submit("Sign in", status),
        ],
      ),
      html.div([attr.class("actions")], [
        html.button(
          [
            attr.type_("button"),
            attr.class("link"),
            attr.aria_disabled(status != Idle),
            event.on_click(UserSubmittedEmail([#("email", email)])),
          ],
          [html.text("Email me a new code")],
        ),
        html.button(
          [
            attr.type_("button"),
            attr.class("link"),
            event.on_click(UserClickedUseAnotherEmail),
          ],
          [html.text("Use another email")],
        ),
      ]),
    ])
  }
  html.main([attr.id("main"), attr.class("narrow")], [
    html.img([
      attr.src("/static/logo.svg"),
      attr.alt(""),
      attr.width(64),
      attr.height(64),
      attr.class("logo"),
    ]),
    html.h1([attr.tabindex(-1)], [html.text(heading)]),
    view_notice(notice),
    ..content
  ])
}

fn view_app(model: Model, user: User) -> Element(Msg) {
  let results = case model.inventory, string.trim(model.search) {
    _, "" -> None
    Loaded(inventory), query ->
      Some(Found(
        things: inventory.search(inventory, query),
        places: inventory.search_places(inventory, query),
      ))
    _, _ -> None
  }
  html.div([], [
    html.a([attr.href("#main"), attr.class("skip")], [
      html.text("Skip to content"),
    ]),
    html.header([], [
      html.nav([attr.aria_label("Main")], [
        html.a([attr.href("/"), attr.class("brand")], [
          html.img([
            attr.src("/static/logo.svg"),
            attr.alt(""),
            attr.width(32),
            attr.height(32),
          ]),
          html.text("lexibox"),
        ]),
        // Adding a thing is the app's second job, so Add is never folded.
        nav_link(AddPage(None), "Add", case model.route {
          AddPage(_) -> True
          _ -> False
        }),
        // Narrow screens fold the other links behind "Menu", a word rather
        // than a burger icon. Wider ones show them and hide this button.
        html.button(
          [
            attr.type_("button"),
            attr.class("link menu-button"),
            attr.aria_expanded(model.menu),
            attr.aria_controls("menu"),
            event.on_click(UserClickedMenu),
          ],
          [html.text("Menu")],
        ),
        html.div([attr.id("menu"), attr.classes([#("open", model.menu)])], [
          nav_link(LabelsPage, "Labels", model.route == LabelsPage),
          case model.admin {
            True -> nav_link(PeoplePage, "People", model.route == PeoplePage)
            False -> element.none()
          },
          html.button(
            [
              attr.type_("button"),
              attr.class("link"),
              event.on_click(UserClickedSignOut),
            ],
            [html.text("Sign out")],
          ),
        ]),
      ]),
      view_search_bar(model, results),
    ]),
    view_notice(model.notice),
    html.main([attr.id("main")], case model.inventory, results {
      Loading, _ -> [heading("Loading…")]
      Failed(problem), _ -> [
        heading("Couldn't load your stuff"),
        html.p([], [html.text(problem)]),
      ]
      // The page is hidden, not removed, so a half-filled form survives a
      // search.
      Loaded(inventory), results -> [
        case results {
          Some(results) -> view_results(inventory, results)
          None -> element.none()
        },
        html.div(
          [attr.hidden(results != None)],
          view_page(model, user, inventory),
        ),
        view_sheets(model),
      ]
    }),
  ])
}

/// On every page, under the nav. Typing shows the results in place of the
/// page; opening one, or clearing the field, brings pages back.
fn view_search_bar(model: Model, results: Option(Found)) -> Element(Msg) {
  html.div([attr.role("search"), attr.class("search-bar")], [
    // The one field without a visible label: a lone search field inside
    // role="search" is a familiar pattern.
    html.input([
      attr.id("search"),
      attr.type_("search"),
      attr.value(model.search),
      attr.aria_label("Find"),
      attr.placeholder("Find… drill, garage"),
      attr.attribute("aria-keyshortcuts", "Control+K Meta+K"),
      attr.autocomplete("off"),
      event.on_input(UserTypedSearch),
      // Escape gives the page back (not every browser clears on its own).
      event.on("keydown", {
        use key <- decode.field("key", decode.string)
        case key {
          "Escape" -> decode.success(UserTypedSearch(""))
          _ -> decode.failure(UserTypedSearch(""), "Escape")
        }
      }),
    ]),
    // The shortcut's hint, for keyboards only (CSS hides it on touch
    // screens, while typing and once the field has focus). Screen readers
    // get it from aria-keyshortcuts instead.
    html.kbd([attr.aria_hidden(True)], [html.text(model.search_shortcut)]),
    // Always in the page, so screen readers announce each new count.
    html.p([attr.role("status"), attr.class("sr-only")], [
      html.text(search_status(results)),
    ]),
  ])
}

fn nav_link(to: Route, label: String, current: Bool) -> Element(Msg) {
  html.a(
    [
      attr.href(route.to_path(to)),
      case current {
        True -> attr.aria_current("page")
        False -> attr.none()
      },
    ],
    [html.text(label)],
  )
}

/// Always in the page, so screen readers announce what changes in it.
fn view_notice(notice: Notice) -> Element(Msg) {
  let #(class, text) = case notice {
    NoNotice -> #("notice", "")
    Success(text) -> #("notice success", text)
    Problem(text) -> #("notice problem", text)
  }
  html.div([attr.class(class), attr.role("status")], [html.text(text)])
}

fn view_page(
  model: Model,
  user: User,
  inventory: Inventory,
) -> List(Element(Msg)) {
  case model.route {
    HomePage -> view_home(model, inventory)
    LocationPage(id) ->
      with_location(inventory, id, view_location(model, inventory, _))
    EditLocationPage(id) ->
      with_location(inventory, id, view_edit_location(model, inventory, _))
    NewPlacePage(id) ->
      with_location(inventory, id, view_new_place(model, inventory, _))
    LocationLabelPage(id) ->
      with_location(inventory, id, view_location_label(model, inventory, _))
    DeleteLocationPage(id) ->
      with_location(inventory, id, view_delete_location(model, inventory, _))
    LabelsPage -> view_labels(model, inventory)
    LabelPage(number) ->
      case list.find(inventory.locations, fn(l) { l.label == Some(number) }) {
        Ok(location) -> view_location(model, inventory, location)
        Error(Nil) -> view_free_label(model, inventory, number)
      }
    ItemPage(id) -> with_item(inventory, id, view_item(model, inventory, _))
    EditItemPage(id) ->
      with_item(inventory, id, view_edit_item(model, inventory, _))
    ItemPhotosPage(id) ->
      with_item(inventory, id, view_item_photos(model, inventory, _))
    ItemFilesPage(id) ->
      with_item(inventory, id, view_item_files(model, inventory, _))
    DeleteItemPage(id) ->
      with_item(inventory, id, view_delete_item(model, inventory, _))
    AddPage(_) -> view_add(model, inventory)
    PeoplePage if model.admin -> view_people(model, user, inventory)
    PeoplePage -> view_not_found()
    LocationPeoplePage(id) ->
      with_location(inventory, id, view_location_people(model, inventory, _))
    NotFoundPage -> view_not_found()
  }
}

fn with_location(
  inventory: Inventory,
  id: String,
  view: fn(Location) -> List(Element(Msg)),
) -> List(Element(Msg)) {
  case list.find(inventory.locations, fn(l) { l.id == id }) {
    Ok(location) -> view(location)
    Error(Nil) -> view_not_found()
  }
}

fn with_item(
  inventory: Inventory,
  id: String,
  view: fn(Item) -> List(Element(Msg)),
) -> List(Element(Msg)) {
  case list.find(inventory.items, fn(i) { i.id == id }) {
    Ok(item) -> view(item)
    Error(Nil) -> view_not_found()
  }
}

fn view_not_found() -> List(Element(Msg)) {
  [
    heading("Not found"),
    html.p([], [html.text("It may have been deleted.")]),
    html.p([], [
      html.a([attr.href("/"), attr.class("button secondary")], [
        html.text("Back to your stuff"),
      ]),
    ]),
  ]
}

// Home -----------------------------------------------------------------------

fn view_home(model: Model, inventory: Inventory) -> List(Element(Msg)) {
  case inventory.locations {
    [] -> view_welcome(model)
    _ -> view_find(model, inventory)
  }
}

const starter_places = [
  "🍳 Kitchen", "🛋️ Living room", "🛏️ Bedroom", "🔧 Garage", "📦 Storage",
]

/// First run: nothing yet, so say where to start.
fn view_welcome(model: Model) -> List(Element(Msg)) {
  [
    heading("Welcome to lexibox"),
    html.p([attr.class("lead")], [
      html.text("Two steps, and you'll always know where your stuff is."),
    ]),
    html.ol([attr.class("steps")], [
      html.li([], [
        html.h2([], [html.text("Add your first place")]),
        html.p([], [
          html.text(
            "A room, a cupboard, a storage unit. Pick one to start, or name your own.",
          ),
        ]),
        html.div(
          [attr.class("starters")],
          list.map(starter_places, fn(name) {
            html.button(
              [
                attr.type_("button"),
                attr.class("secondary"),
                attr.aria_disabled(model.save != Idle),
                event.on_click(UserClickedStarterPlace(name)),
              ],
              [html.text(name)],
            )
          }),
        ),
        html.details([attr.class("add")], [
          html.summary([], [html.text("Name your own place")]),
          view_new_location_form(model, None),
        ]),
      ]),
      html.li([attr.class("later")], [
        html.h2([], [html.text("Add your first thing")]),
        html.p([], [html.text("Once there's a place to put it in.")]),
      ]),
    ]),
  ]
}

fn view_find(model: Model, inventory: Inventory) -> List(Element(Msg)) {
  // What came in last is the page's heading: it's what you're most likely
  // looking for, and "Add" is in the nav, so nothing sits above it.
  case inventory.recent(inventory.items, 4) {
    [] -> [
      heading("Your stuff"),
      view_next_step(),
      view_places(model, inventory),
    ]
    recent -> [
      heading("Recently added"),
      view_item_list(inventory, recent, True),
      view_places(model, inventory),
    ]
  }
}

/// There are places but no things yet.
fn view_next_step() -> Element(Msg) {
  html.section([attr.class("next-step"), attr.aria_labelledby("next-step")], [
    html.h2([attr.id("next-step"), attr.tabindex(-1)], [
      html.text("Next: add your first thing"),
    ]),
    html.p([], [
      html.text("Snap a photo, give it a name, pick its place. Done."),
    ]),
    add_link(None, "Add your first thing"),
  ])
}

fn add_link(in: Option(String), label: String) -> Element(Msg) {
  html.a([attr.href(route.to_path(AddPage(in))), attr.class("button")], [
    html.text(label),
  ])
}

fn view_places(model: Model, inventory: Inventory) -> Element(Msg) {
  html.section([attr.aria_labelledby("places")], [
    html.h2([attr.id("places")], [html.text("Places")]),
    view_location_list(
      inventory,
      inventory.children(inventory.locations, None),
      False,
    ),
    html.details([attr.class("add")], [
      html.summary([], [html.text("Add a place")]),
      view_new_location_form(model, None),
    ]),
  ])
}

/// `None` when nobody is searching.
fn search_status(results: Option(Found)) -> String {
  case results {
    None -> ""
    Some(Found([], [])) -> "Nothing found. Try fewer or shorter words."
    Some(found) -> found_label(found) <> "."
  }
}

/// "3 things, 1 place found".
fn found_label(found: Found) -> String {
  contents_label(list.length(found.things), list.length(found.places))
  <> " found"
}

/// Things first, as finding them is the app's first job. Places that
/// match follow, so a box (or label "14") can be found even when it's
/// empty.
fn view_results(inventory: Inventory, found: Found) -> Element(Msg) {
  html.section([attr.aria_labelledby("results")], [
    html.h1([attr.id("results")], [
      html.text(case found {
        Found([], []) -> "Nothing found"
        _ -> found_label(found)
      }),
    ]),
    case found {
      Found([], []) ->
        html.p([attr.class("hint")], [
          html.text(
            "Try fewer or shorter words. Names, notes and places all count.",
          ),
        ])
      Found(things:, places:) ->
        element.fragment([
          case things {
            [] -> element.none()
            _ -> view_item_list(inventory, things, True)
          },
          case places {
            [] -> element.none()
            _ ->
              element.fragment([
                html.h2([], [html.text("Places")]),
                view_location_list(inventory, places, True),
              ])
          },
        ])
    },
  ])
}

// Add ------------------------------------------------------------------------

/// One focused form for adding a thing: photo first (it's the quickest way
/// to recognise it later), then what it is and where it goes.
fn view_add(model: Model, inventory: Inventory) -> List(Element(Msg)) {
  [
    heading("Add a thing"),
    // Always in the page, so the confirmation is announced.
    html.div([attr.class("added"), attr.role("status")], case model.added {
      None -> []
      Some(item) -> [
        html.p([], [
          html.text("Added "),
          html.strong([], [html.text(item.name)]),
          html.text(
            " to "
            <> inventory.path_label(inventory.locations, item.location_id)
            <> ". Add another below.",
          ),
        ]),
        html.p([], [
          html.a(
            [
              attr.href(route.to_path(ItemPage(item.id))),
              attr.class("button secondary"),
            ],
            [html.text("View " <> item.name)],
          ),
        ]),
      ]
    }),
    case inventory.locations {
      [] ->
        element.fragment([
          html.p([], [html.text("Things go in places, so start with one.")]),
          html.p([], [
            html.a([attr.href("/"), attr.class("button")], [
              html.text("Add a place"),
            ]),
          ]),
        ])
      locations ->
        keyed_form(model, "add", [
          html.form([attr.class("card"), event.on_submit(UserSubmittedAdd)], [
            view_add_photo(model),
            text_field("add-name", "name", "What is it?", "", [
              attr.required(True),
            ]),
            location_select(
              "add-place",
              "Where does it go?",
              "location_id",
              locations,
              fn(_) { True },
              model.last_place,
              Some("Choose a place"),
              [attr.required(True)],
            ),
            textarea_field("add-notes", "Notes (optional)", "", "notes"),
            submit("Add it", model.save),
          ]),
        ])
    },
  ]
}

/// Photos are kept here until the thing is added, then uploaded in the
/// order picked. Picking again adds more.
fn view_add_photo(model: Model) -> Element(Msg) {
  let busy = model.save != Idle
  html.div([attr.class("field")], [
    html.label([attr.for("add-photo")], [html.text("Photos (optional)")]),
    case model.add_photos {
      [] -> element.none()
      photos ->
        html.ul(
          [attr.class("previews")],
          list.index_map(photos, fn(photo, index) {
            let name = photo_name(index)
            html.li([], [
              html.img([
                attr.src(photo.1),
                attr.alt(name <> " you picked"),
                attr.class("preview"),
              ]),
              html.button(
                [
                  attr.type_("button"),
                  attr.class("link"),
                  attr.aria_label("Remove " <> string.lowercase(name)),
                  attr.aria_disabled(busy),
                  event.on_click(UserRemovedAddPhoto(index)),
                ],
                [html.text("Remove")],
              ),
            ])
          }),
        )
    },
    // A new input after each pick, so it doesn't still show the last
    // pick's file names next to their previews.
    keyed.div([attr.class("picker")], [
      #(
        int.to_string(list.length(model.add_photos)),
        html.input([
          attr.id("add-photo"),
          attr.type_("file"),
          attr.accept(photo_types),
          attr.attribute("multiple", ""),
          attr.disabled(busy),
          attr.aria_describedby("add-photo-hint"),
          on_pick_photos(UserPickedAddPhotos),
        ]),
      ),
    ]),
    html.p(
      [attr.id("add-photo-hint"), attr.class("hint"), attr.role("status")],
      [
        html.text(case model.save, model.add_photos {
          Uploading, [_] -> "Uploading the photo…"
          Uploading, _ -> "Uploading the photos…"
          _, [] ->
            "Take or pick one or more: they make the thing easy to spot later. The first is the cover. JPEG, PNG, WebP or AVIF, up to 15 MB each."
          _, _ -> "The first is the cover."
        }),
      ],
    ),
  ])
}

/// "Cover photo", "Photo 2", …: the first photo is the cover.
fn photo_name(index: Int) -> String {
  case index {
    0 -> "Cover photo"
    _ -> "Photo " <> int.to_string(index + 1)
  }
}

const photo_types = ["image/jpeg", "image/png", "image/webp", "image/avif"]

// Location -------------------------------------------------------------------

fn view_location(
  model: Model,
  inventory: Inventory,
  location: Location,
) -> List(Element(Msg)) {
  let places = inventory.children(inventory.locations, Some(location.id))
  let items = inventory.items_in(inventory.items, location.id)
  let all = list.length(inventory.everything_inside(inventory, location.id))
  [
    view_breadcrumbs(inventory, location.parent_id, []),
    // Housekeeping, most frequent first: boxes move more often than
    // they're renamed, or get places put inside them.
    view_title(model, inventory.place_name(location), [
      #(EditLocationPage(location.id), "Move or rename"),
      #(NewPlacePage(location.id), "Add a place inside"),
      #(LocationLabelPage(location.id), case location.label {
        Some(number) -> "Reprint or take off label " <> int.to_string(number)
        None -> "Put a label on"
      }),
      #(LocationPeoplePage(location.id), "Who can see this"),
      #(DeleteLocationPage(location.id), "Delete this place"),
    ]),
    case place_summary(list.length(items), all, list.length(places)) {
      Some(summary) -> html.p([attr.class("hint")], [html.text(summary)])
      None -> element.none()
    },
    html.p([], [add_link(Some(location.id), "Add a thing here")]),
    // Like "Places inside": no heading over nothing. With places inside,
    // "Nothing here" would be wrong, as their cards show.
    case items {
      [] -> element.none()
      _ ->
        html.section([attr.aria_labelledby("things")], [
          html.h2([attr.id("things")], [
            html.text(count(list.length(items), "thing", "things") <> " here"),
          ]),
          view_item_list(inventory, items, False),
        ])
    },
    case places {
      [] -> element.none()
      _ ->
        html.section([attr.aria_labelledby("inside")], [
          html.h2([attr.id("inside")], [html.text("Places inside")]),
          view_location_list(inventory, places, False),
        ])
    },
  ]
}

/// The top of a place's own pages: the path back to it, then the title.
fn place_task_title(
  inventory: Inventory,
  location: Location,
  title: String,
) -> List(Element(Msg)) {
  [view_breadcrumbs(inventory, Some(location.id), []), heading(title)]
}

fn view_edit_location(
  model: Model,
  inventory: Inventory,
  location: Location,
) -> List(Element(Msg)) {
  list.append(
    place_task_title(inventory, location, "Move or rename " <> location.name),
    [
      keyed_form(model, "edit-" <> location.id, [
        html.form(
          [
            attr.class("card"),
            event.on_submit(UserSubmittedLocation(location.id, _)),
          ],
          [
            location_select(
              "location-parent",
              "Inside",
              "parent_id",
              inventory.locations,
              fn(l) {
                !inventory.would_cycle(
                  inventory.locations,
                  location.id,
                  Some(l.id),
                )
              },
              location.parent_id,
              Some("Not inside another place"),
              [],
            ),
            text_field("location-name", "name", "Name", location.name, [
              attr.required(True),
            ]),
            submit_or_cancel(
              "Save changes",
              model.save,
              LocationPage(location.id),
            ),
          ],
        ),
      ]),
    ],
  )
}

fn view_new_place(
  model: Model,
  inventory: Inventory,
  location: Location,
) -> List(Element(Msg)) {
  list.append(
    place_task_title(
      inventory,
      location,
      "Add a place inside " <> location.name,
    ),
    [
      html.div([attr.class("card")], [
        view_new_location_form(model, Some(location.id)),
      ]),
    ],
  )
}

/// Who sees the place: those given it, and those given a place it's in.
/// Ticking someone gives them this place and everything inside it.
fn view_location_people(
  model: Model,
  inventory: Inventory,
  location: Location,
) -> List(Element(Msg)) {
  list.append(
    place_task_title(inventory, location, "Who can see " <> location.name),
    [
      html.p([], [
        html.text(
          "Whoever can see it also sees every place inside it and everything in them.",
        ),
      ]),
      case model.sharing {
        Loading -> html.p([], [html.text("Loading…")])
        Failed(problem) -> html.p([], [html.text(problem)])
        Loaded([]) ->
          html.p([attr.class("hint")], [
            html.text("Nobody else can sign in yet. The admin invites people."),
          ])
        Loaded(people) ->
          keyed_form(model, "sharing-" <> location.id, [
            html.form(
              [
                attr.class("card"),
                event.on_submit(UserSubmittedSharing(location, _)),
              ],
              [
                html.fieldset([], [
                  html.legend([], [html.text("Share it with")]),
                  html.ul(
                    [attr.class("checks")],
                    list.map(people, view_sharing),
                  ),
                ]),
                submit_or_cancel(
                  "Save who can see it",
                  model.save,
                  LocationPage(location.id),
                ),
              ],
            ),
          ])
      },
    ],
  )
}

/// Someone who sees it through a place it's in can't be unticked here:
/// that's changed on the place they were given, which may be one you
/// don't see, so it isn't named.
fn view_sharing(person: Sharing) -> Element(Msg) {
  case person.access {
    inventory.Above ->
      html.li([], [
        html.p([], [
          html.text(person.email),
          html.span([attr.class("hint")], [
            html.text(" already sees it, through a place it's in"),
          ]),
        ]),
      ])
    access ->
      html.li([], [
        html.label([], [
          html.input([
            attr.type_("checkbox"),
            attr.name("user"),
            attr.value(person.id),
            attr.default_checked(access == inventory.Given),
          ]),
          html.text(person.email),
        ]),
      ])
  }
}

/// With a label: it at real size, as it prints, to reprint or take off.
/// Without: type the number of one to put on. Scanning a new label does
/// the same; this is for when there's no phone at hand.
fn view_location_label(
  model: Model,
  inventory: Inventory,
  location: Location,
) -> List(Element(Msg)) {
  list.append(
    place_task_title(inventory, location, "Label for " <> location.name),
    case location.label {
      Some(number) -> [
        html.div([attr.class("label-sample")], [view_label(model, number)]),
        html.button(
          [
            attr.type_("button"),
            attr.class("secondary"),
            event.on_click(UserClickedReprint(number)),
          ],
          [html.text("Reprint label " <> int.to_string(number))],
        ),
        html.div([attr.class("part")], [
          html.button(
            [
              attr.type_("button"),
              attr.class("neutral"),
              attr.aria_disabled(model.save != Idle),
              event.on_click(UserClickedTakeLabelOff(number)),
            ],
            [html.text("Take label " <> int.to_string(number) <> " off")],
          ),
        ]),
      ]
      None -> [
        keyed_form(model, "label-" <> location.id, [
          html.form([attr.class("card"), event.on_submit(UserSubmittedLabel)], [
            hidden("location_id", location.id),
            label_number_field("label-number", "number", "Label number", "", [
              attr.required(True),
              attr.aria_describedby("label-number-hint"),
            ]),
            html.p([attr.id("label-number-hint"), attr.class("hint")], [
              html.text(
                "The big number on the label. Or scan the label with your phone.",
              ),
            ]),
            submit_or_cancel(
              "Put the label on",
              model.save,
              LocationPage(location.id),
            ),
          ]),
        ]),
      ]
    },
  )
}

/// Deleting a full place can only fail, so it isn't offered.
fn view_delete_location(
  model: Model,
  inventory: Inventory,
  location: Location,
) -> List(Element(Msg)) {
  let empty =
    inventory.items_in(inventory.items, location.id) == []
    && inventory.children(inventory.locations, Some(location.id)) == []
  let back = case location.parent_id {
    Some(parent) -> LocationPage(parent)
    None -> HomePage
  }
  case empty {
    True ->
      view_delete_page(
        model,
        crumbs: view_breadcrumbs(inventory, Some(location.id), []),
        name: location.name,
        also: "",
        back: LocationPage(location.id),
        confirmed: UserConfirmedDelete(
          path: "/api/locations/" <> location.id,
          done: "Deleted " <> location.name <> ".",
          then: back,
        ),
      )
    False ->
      list.append(
        place_task_title(inventory, location, "Delete " <> location.name),
        [
          html.p([], [
            html.text(
              "To delete this place, first move or delete what's inside it.",
            ),
          ]),
          html.p([], [
            html.a(
              [
                attr.href(route.to_path(LocationPage(location.id))),
                attr.class("button secondary"),
              ],
              [html.text("Back to " <> location.name)],
            ),
          ]),
        ],
      )
  }
}

/// A delete's own page is its "are you sure?": the question, Cancel
/// first, then the delete.
fn view_delete_page(
  model: Model,
  crumbs crumbs: Element(Msg),
  name name: String,
  also also: String,
  back back: Route,
  confirmed confirmed: Msg,
) -> List(Element(Msg)) {
  let saving = model.save != Idle
  [
    crumbs,
    heading("Delete " <> name <> "?"),
    html.div([attr.class("confirm")], [
      html.p([], [html.text(also <> "This can't be undone.")]),
      html.a([attr.href(route.to_path(back)), attr.class("button neutral")], [
        html.text("Cancel"),
      ]),
      html.button(
        [
          attr.type_("button"),
          attr.class("danger"),
          attr.aria_disabled(saving),
          event.on_click(confirmed),
        ],
        [
          html.text(case saving {
            True -> "Deleting…"
            False -> "Delete " <> name
          }),
        ],
      ),
    ]),
  ]
}

// Labels ---------------------------------------------------------------------

/// Printing labels: any range of numbers. A label is a number and a QR
/// code; what it's on is said by scanning it.
fn view_labels(model: Model, inventory: Inventory) -> List(Element(Msg)) {
  // A suggestion only: the app doesn't keep track of what was printed.
  let from =
    list.fold(inventory.locations, 0, fn(last, l) {
      int.max(last, option.unwrap(l.label, 0))
    })
    + 1
  [
    heading("Labels"),
    html.p([attr.class("lead")], [
      html.text(
        "Stick one on a box and scan it with your phone to say what the box is. After that, scanning it shows what's inside.",
      ),
    ]),
    html.p([attr.class("hint")], [
      html.text(
        "For Avery 3475 sheets (70 × 36 mm, 24 a sheet). Try plain paper first and hold it against a sheet. In the print dialog, set margins to None and scale to 100%.",
      ),
    ]),
    keyed_form(model, "print", [
      html.form([attr.class("card"), event.on_submit(UserSubmittedPrint)], [
        label_number_field("print-from", "from", "From", int.to_string(from), [
          attr.required(True),
        ]),
        label_number_field(
          "print-to",
          "to",
          "To",
          int.to_string(from + labels.per_sheet - 1),
          [attr.aria_describedby("print-hint")],
        ),
        html.p([attr.id("print-hint"), attr.class("hint")], [
          html.text(
            "From starts after the highest label on a place. Leave To empty for one label. They print from the top-left corner of the sheet, 24 a sheet.",
          ),
        ]),
        html.button([attr.type_("submit")], [html.text("Print labels")]),
      ]),
    ]),
    html.h2([], [html.text("Each label looks like this")]),
    html.div([attr.class("label-sample")], [view_label(model, from)]),
  ]
}

/// The labels to print, one list per sheet of paper. On every page, so
/// a label can print from its place too. Hidden on screen; when printing,
/// it's all that shows (app.css).
fn view_sheets(model: Model) -> Element(Msg) {
  html.div(
    [attr.class("sheets")],
    list.sized_chunk(model.sheet, labels.per_sheet)
      |> list.map(fn(sheet) {
        html.ul(
          [attr.class("sheet")],
          list.map(sheet, fn(number) {
            html.li([], [view_label(model, number)])
          }),
        )
      }),
  )
}

fn hidden(name: String, value: String) -> Element(Msg) {
  html.input([attr.type_("hidden"), attr.name(name), attr.value(value)])
}

fn label_number_field(
  id: String,
  name: String,
  label: String,
  value: String,
  attrs: List(Attribute(Msg)),
) -> Element(Msg) {
  text_field(id, name, label, value, [
    attr.type_("number"),
    attr.inputmode("numeric"),
    attr.min("1"),
    ..attrs
  ])
}

/// The number, big, beside a QR code that opens `/l/<number>`. The rest
/// of the label is left blank for a name in marker.
fn view_label(model: Model, number: Int) -> Element(Msg) {
  let url = model.origin <> route.to_path(LabelPage(number))
  html.div([attr.class("label")], [
    // The number is right beside it, so it's decorative.
    html.img([
      attr.src("/api/qr?text=" <> uri.percent_encode(url)),
      attr.alt(""),
    ]),
    html.div([attr.class("label-text")], [
      // Smaller as the number gets longer, so it always fits (app.css).
      html.span(
        [
          attr.classes([
            #("three-digits", number >= 100 && number < 1000),
            #("four-digits", number >= 1000),
          ]),
        ],
        [html.text(labels.tag(number))],
      ),
      // A line to write a name on in marker.
      html.span([attr.class("write-on")], []),
    ]),
  ])
}

/// A scanned label that isn't on anything yet: say what it's on.
fn view_free_label(
  model: Model,
  inventory: Inventory,
  number: Int,
) -> List(Element(Msg)) {
  let label = int.to_string(number)
  let unlabelled = list.filter(inventory.locations, fn(l) { l.label == None })
  [
    heading("Label " <> label),
    html.p([attr.class("lead")], [
      html.text("This label isn't on anything yet. What is it on?"),
    ]),
    keyed_form(model, "label-place", [
      html.form(
        [
          attr.class("card"),
          event.on_submit(UserSubmittedLabelPlace(number, _)),
        ],
        [
          text_field("label-name", "name", "Name", "Box", [
            attr.required(True),
          ]),
          location_select(
            "label-parent",
            "Where is it?",
            "parent_id",
            inventory.locations,
            fn(_) { True },
            None,
            Some("Not inside another place"),
            [],
          ),
          submit("Add it", model.save),
        ],
      ),
    ]),
    case unlabelled {
      [] -> element.none()
      _ ->
        html.details([attr.class("add")], [
          html.summary([], [html.text("Or put it on a place you already have")]),
          keyed_form(model, "label-on", [
            html.form([event.on_submit(UserSubmittedLabel)], [
              hidden("number", label),
              location_select(
                "label-on",
                "Which place?",
                "location_id",
                inventory.locations,
                fn(l) { l.label == None },
                None,
                None,
                [attr.required(True)],
              ),
              submit("Put label " <> label <> " on it", model.save),
            ]),
          ]),
        ])
    },
  ]
}

fn view_new_location_form(
  model: Model,
  parent_id: Option(String),
) -> Element(Msg) {
  keyed_form(model, "new-location", [
    html.form([event.on_submit(UserSubmittedNewLocation(parent_id, _))], [
      text_field("new-location-name", "name", "Name", "", [
        attr.required(True),
        attr.aria_describedby("new-location-hint"),
      ]),
      html.p([attr.id("new-location-hint"), attr.class("hint")], [
        html.text("Tip: start with an emoji, like “🔧 Garage”."),
      ]),
      // A box gets its label as it's packed, so it can go on in the same
      // step. Scanning the label later does the same.
      label_number_field(
        "new-location-label",
        "label",
        "Label number (optional)",
        "",
        [attr.aria_describedby("new-location-label-hint")],
      ),
      html.p([attr.id("new-location-label-hint"), attr.class("hint")], [
        html.text("The big number on a printed label, if one's on it."),
      ]),
      case parent_id {
        // On a place's own page: back to it. On home, it's a fold.
        Some(id) -> submit_or_cancel("Add place", model.save, LocationPage(id))
        None -> submit("Add place", model.save)
      },
    ]),
  ])
}

/// Each place with what's inside it: counts and a few photos. `with_place`
/// adds where it is, as the answer to "where is it?" (search results).
fn view_location_list(
  inventory: Inventory,
  locations: List(Location),
  with_place: Bool,
) -> Element(Msg) {
  keyed.ul(
    [attr.class("list places")],
    list.map(locations, fn(location) {
      let inside = inventory.everything_inside(inventory, location.id)
      let places = inventory.children(inventory.locations, Some(location.id))
      let photos =
        inside
        |> list.filter_map(fn(item) {
          inventory.cover(item) |> option.to_result(Nil)
        })
        |> list.take(4)
      #(
        location.id,
        html.li([], [
          html.a([attr.href(route.to_path(LocationPage(location.id)))], [
            html.span([attr.class("name")], [
              html.text(inventory.place_name(location)),
            ]),
            // In search results, where it is, as for a thing. A top-level
            // place isn't in anything.
            case with_place, location.parent_id {
              True, Some(parent) ->
                html.span([attr.class("where")], [
                  html.text(
                    "in " <> inventory.path_label(inventory.locations, parent),
                  ),
                ])
              _, _ -> element.none()
            },
            html.span([attr.class("hint")], [
              html.text(contents_label(list.length(inside), list.length(places))),
            ]),
            case photos {
              [] -> element.none()
              _ ->
                html.span(
                  [attr.class("strip")],
                  list.map(photos, fn(photo) {
                    html.img([
                      attr.src("/photos/" <> photo),
                      attr.alt(""),
                      attr.attribute("loading", "lazy"),
                    ])
                  }),
                )
            },
          ]),
        ]),
      )
    }),
  )
}

/// A place's count line, only when it says more than the "3 things
/// here" heading: empty, or more inside than the list shows, counting
/// the places inside ("5 things in all, 2 places").
fn place_summary(here: Int, all: Int, places: Int) -> Option(String) {
  case all, places {
    0, 0 -> Some("Nothing here yet.")
    _, _ if all > here ->
      Some(
        count(all, "thing", "things")
        <> " in all"
        <> case places {
          0 -> ""
          _ -> ", " <> count(places, "place", "places")
        },
      )
    _, _ -> None
  }
}

/// "12 things, 3 places", "1 thing", "Empty".
fn contents_label(things: Int, places: Int) -> String {
  case things, places {
    0, 0 -> "Empty"
    _, 0 -> count(things, "thing", "things")
    0, _ -> count(places, "place", "places")
    _, _ ->
      count(things, "thing", "things")
      <> ", "
      <> count(places, "place", "places")
  }
}

fn count(n: Int, one: String, many: String) -> String {
  case n {
    1 -> "1 " <> one
    _ -> int.to_string(n) <> " " <> many
  }
}

// Item -----------------------------------------------------------------------

fn view_item(
  model: Model,
  inventory: Inventory,
  item: Item,
) -> List(Element(Msg)) {
  let files = inventory.attachments_of(inventory.attachments, item.id)
  [
    // Housekeeping, most frequent first: things get moved far more often
    // than renamed. Delete comes last.
    view_title(model, item.name, [
      #(EditItemPage(item.id), "Move or edit"),
      #(ItemPhotosPage(item.id), case item.photos {
        [] -> "Add photos"
        _ -> "Add or remove photos"
      }),
      #(ItemFilesPage(item.id), case files {
        [] -> "Add files"
        _ -> "Add or remove files"
      }),
      #(DeleteItemPage(item.id), "Delete this thing"),
    ]),
    // The answer, and the way there: no breadcrumbs above, this is the path.
    html.nav([attr.class("where"), attr.aria_label("Where it is")], [
      html.span([], [html.text("In")]),
      html.ol(
        [attr.class("breadcrumbs")],
        list.map(inventory.path(inventory.locations, item.location_id), crumb),
      ),
    ]),
    case item.notes {
      "" -> element.none()
      notes ->
        element.fragment([
          html.h2([], [html.text("Notes")]),
          html.p([attr.class("card notes")], [html.text(notes)]),
        ])
    },
    view_photos(item),
    case files {
      [] -> element.none()
      files ->
        element.fragment([
          html.h2([], [html.text("Files")]),
          keyed.ul(
            [attr.class("list")],
            list.map(files, fn(file) {
              #(file.id, html.li([attr.class("row")], [file_link(file)]))
            }),
          ),
        ])
    },
  ]
}

/// The top of a thing's own pages: the path back to it, then the title.
fn item_task_title(
  inventory: Inventory,
  item: Item,
  title: String,
) -> List(Element(Msg)) {
  [
    view_breadcrumbs(inventory, Some(item.location_id), [
      #(ItemPage(item.id), item.name),
    ]),
    heading(title),
  ]
}

/// Most frequent first: things move far more often than they're renamed,
/// so "Where it is" leads.
fn view_edit_item(
  model: Model,
  inventory: Inventory,
  item: Item,
) -> List(Element(Msg)) {
  list.append(item_task_title(inventory, item, "Move or edit " <> item.name), [
    keyed_form(model, "edit-" <> item.id, [
      html.form(
        [attr.class("card"), event.on_submit(UserSubmittedItem(item.id, _))],
        [
          location_select(
            "item-location",
            "Where it is",
            "location_id",
            inventory.locations,
            fn(_) { True },
            Some(item.location_id),
            None,
            [],
          ),
          text_field("item-name", "name", "Name", item.name, [
            attr.required(True),
          ]),
          textarea_field("item-notes", "Notes", item.notes, "notes"),
          submit_or_cancel("Save changes", model.save, ItemPage(item.id)),
        ],
      ),
    ]),
  ])
}

/// Adding comes first, as it's more common than removing. Each photo has
/// a Remove that asks first; removing the cover makes the next one the
/// cover.
fn view_item_photos(
  model: Model,
  inventory: Inventory,
  item: Item,
) -> List(Element(Msg)) {
  list.append(item_task_title(inventory, item, "Photos of " <> item.name), [
    html.div([attr.class("card")], [
      view_photo_field(model, item),
    ]),
    case item.photos {
      [] -> element.none()
      photos ->
        element.fragment([
          html.h2([], [html.text("Photos")]),
          keyed.ul(
            [attr.class("list")],
            list.index_map(photos, fn(photo, index) {
              #(photo, view_remove_photo(model, item, photo, index))
            }),
          ),
        ])
    },
  ])
}

/// Receipts, warranties, manuals. Picking a file uploads it, like a photo.
fn view_item_files(
  model: Model,
  inventory: Inventory,
  item: Item,
) -> List(Element(Msg)) {
  let files = inventory.attachments_of(inventory.attachments, item.id)
  list.append(item_task_title(inventory, item, "Files for " <> item.name), [
    keyed_form(model, "file-" <> item.id, [
      html.div([attr.class("card")], [
        html.div([attr.class("field")], [
          html.label([attr.for("file")], [html.text("Add a file")]),
          html.input([
            attr.id("file"),
            attr.type_("file"),
            attr.accept([
              "application/pdf", "image/jpeg", "image/png", "image/webp",
              "image/avif",
            ]),
            attr.disabled(model.save != Idle),
            attr.aria_describedby("file-hint"),
            event.on("change", {
              use file <- decode.subfield(
                ["target", "files", "0"],
                decode.dynamic,
              )
              use name <- decode.subfield(
                ["target", "files", "0", "name"],
                decode.string,
              )
              decode.success(UserPickedFile(item, file, name))
            }),
          ]),
          html.p(
            [attr.id("file-hint"), attr.class("hint"), attr.role("status")],
            [
              html.text(case model.save {
                Uploading -> "Uploading…"
                _ ->
                  "A receipt, warranty or manual. A PDF or a picture, up to 15 MB."
              }),
            ],
          ),
        ]),
      ]),
    ]),
    case files {
      [] -> element.none()
      files ->
        element.fragment([
          html.h2([], [html.text("Files")]),
          keyed.ul(
            [attr.class("list")],
            list.map(files, fn(file) {
              #(file.id, view_remove_file(model, item, file))
            }),
          ),
        ])
    },
  ])
}

fn view_delete_item(
  model: Model,
  inventory: Inventory,
  item: Item,
) -> List(Element(Msg)) {
  view_delete_page(
    model,
    crumbs: view_breadcrumbs(inventory, Some(item.location_id), [
      #(ItemPage(item.id), item.name),
    ]),
    name: item.name,
    also: goes_with(
      list.length(item.photos),
      list.length(inventory.attachments_of(inventory.attachments, item.id)),
    ),
    back: ItemPage(item.id),
    confirmed: UserConfirmedDelete(
      path: "/api/items/" <> item.id,
      done: "Deleted " <> item.name <> ".",
      then: LocationPage(item.location_id),
    ),
  )
}

/// What a thing's delete takes with it, said before it happens:
/// "This also deletes its 3 photos and 1 file. ", or nothing.
fn goes_with(photos: Int, files: Int) -> String {
  let parts =
    [#(photos, "photo", "photos"), #(files, "file", "files")]
    |> list.filter(fn(part) { part.0 > 0 })
    |> list.map(fn(part) { count(part.0, part.1, part.2) })
  case parts {
    [] -> ""
    parts -> "This also deletes its " <> string.join(parts, " and ") <> ". "
  }
}

/// Opens in a new tab, where the browser shows it: the router would treat
/// a same-tab link to /files as an app page.
fn file_link(file: inventory.Attachment) -> Element(Msg) {
  html.a([attr.href("/files/" <> file.id), attr.target("_blank")], [
    html.text(file.name),
    html.span([attr.class("sr-only")], [html.text(", opens in a new tab")]),
  ])
}

fn view_remove_file(
  model: Model,
  item: Item,
  file: inventory.Attachment,
) -> Element(Msg) {
  html.li([attr.class("row")], [
    file_link(file),
    delete_control(
      model,
      id: "remove-" <> file.id,
      label: "Remove " <> file.name,
      pending: "Removing…",
      question: "Remove " <> file.name <> "? This can't be undone.",
      class: "link danger",
      shown: Some("Remove"),
      confirmed: UserConfirmedDelete(
        path: "/api/files/" <> file.id,
        done: "Removed " <> file.name <> ".",
        then: ItemFilesPage(item.id),
      ),
    ),
  ])
}

/// The cover at full width, the rest as thumbnails under it. Each opens
/// full size in a new tab, because the router would treat a same-tab link
/// to /photos as an app page, and the browser does the zooming.
fn view_photos(item: Item) -> Element(Msg) {
  case item.photos {
    // Adding them is in the More menu, like every other change.
    [] -> element.none()
    [cover, ..rest] ->
      element.fragment([
        html.a(
          [
            attr.href("/photos/" <> cover),
            attr.target("_blank"),
            attr.class("photo-link"),
          ],
          [
            html.img([
              attr.src("/photos/" <> cover),
              attr.alt(
                "Photo of " <> item.name <> ", opens full size in a new tab",
              ),
              attr.class("photo"),
            ]),
          ],
        ),
        case rest {
          [] -> element.none()
          rest ->
            keyed.ul(
              [attr.class("gallery")],
              list.index_map(rest, fn(photo, index) {
                #(
                  photo,
                  html.li([], [
                    html.a(
                      [attr.href("/photos/" <> photo), attr.target("_blank")],
                      [
                        html.img([
                          attr.src("/photos/" <> photo),
                          attr.alt(
                            photo_name(index + 1)
                            <> " of "
                            <> item.name
                            <> ", opens full size in a new tab",
                          ),
                          attr.attribute("loading", "lazy"),
                        ]),
                      ],
                    ),
                  ]),
                )
              }),
            )
        },
      ])
  }
}

/// Pick one or more photos and they upload, after the ones already there.
fn view_photo_field(model: Model, item: Item) -> Element(Msg) {
  keyed_form(model, "photo-" <> item.id, [
    html.div([attr.class("field")], [
      html.label([attr.for("photo")], [html.text("Add photos")]),
      html.input([
        attr.id("photo"),
        attr.type_("file"),
        attr.accept(photo_types),
        attr.attribute("multiple", ""),
        attr.disabled(model.save != Idle),
        attr.aria_describedby("photo-hint"),
        on_pick_photos(UserPickedPhotos(item.id, _)),
      ]),
      html.p([attr.id("photo-hint"), attr.class("hint"), attr.role("status")], [
        html.text(case model.save, item.photos {
          Uploading, _ -> "Uploading…"
          _, [] ->
            "One or more. The first is the cover. JPEG, PNG, WebP or AVIF, up to 15 MB each."
          _, _ ->
            "One or more, after the ones there. JPEG, PNG, WebP or AVIF, up to 15 MB each."
        }),
      ]),
    ]),
  ])
}

/// A row on the Photos page: the photo small, and Remove, which asks first.
fn view_remove_photo(
  model: Model,
  item: Item,
  photo: String,
  index: Int,
) -> Element(Msg) {
  let name = photo_name(index)
  html.li([attr.class("row")], [
    html.img([
      attr.src("/photos/" <> photo),
      attr.alt(name),
      attr.class("thumb"),
      attr.attribute("loading", "lazy"),
    ]),
    delete_control(
      model,
      id: "remove-photo-" <> int.to_string(index),
      label: "Remove " <> string.lowercase(name),
      pending: "Removing…",
      question: "Remove " <> string.lowercase(name) <> "? This can't be undone.",
      class: "link danger",
      shown: Some("Remove"),
      confirmed: UserConfirmedDelete(
        path: "/api/items/" <> item.id <> "/photos/" <> photo,
        done: case index {
          0 -> "Removed the cover photo."
          _ -> "Removed " <> string.lowercase(name) <> "."
        },
        then: ItemPhotosPage(item.id),
      ),
    ),
  ])
}

/// The whole row is the link. `with_place` adds where each thing is, as the
/// answer to "where is it?" (search results, recently added).
fn view_item_list(
  inventory: Inventory,
  items: List(Item),
  with_place: Bool,
) -> Element(Msg) {
  keyed.ul(
    [attr.class("list items")],
    list.map(items, fn(item) {
      #(
        item.id,
        html.li([], [
          html.a([attr.href(route.to_path(ItemPage(item.id)))], [
            case inventory.cover(item) {
              Some(photo) ->
                html.img([
                  attr.src("/photos/" <> photo),
                  attr.alt(""),
                  attr.class("thumb"),
                  attr.attribute("loading", "lazy"),
                ])
              None -> html.span([attr.class("thumb")], [])
            },
            html.span([], [
              html.span([attr.class("name")], [html.text(item.name)]),
              case with_place {
                True ->
                  html.span([attr.class("where")], [
                    html.text(
                      "in "
                      <> inventory.path_label(
                        inventory.locations,
                        item.location_id,
                      ),
                    ),
                  ])
                False -> element.none()
              },
            ]),
          ]),
        ]),
      )
    }),
  )
}

// People ---------------------------------------------------------------------

fn view_people(
  model: Model,
  user: User,
  inventory: Inventory,
) -> List(Element(Msg)) {
  [
    heading("People"),
    html.p([], [
      html.text(
        "Each person sees only the places shared with them, and everything inside. Share more from a place's More menu: Who can see this.",
      ),
    ]),
    case model.people {
      Loading -> html.p([], [html.text("Loading…")])
      Failed(problem) -> html.p([], [html.text(problem)])
      Loaded(people) ->
        keyed.ul(
          [attr.class("list")],
          list.map(people, fn(person) {
            #(
              person.id,
              html.li([attr.class("row")], [
                html.span([], [html.text(person.email)]),
                case person.id == user.id {
                  True -> html.span([attr.class("hint")], [html.text("you")])
                  False ->
                    delete_control(
                      model,
                      id: "remove-" <> person.id,
                      label: "Remove " <> person.email,
                      pending: "Removing…",
                      question: "Remove "
                        <> person.email
                        <> "? They won't be able to sign in any more.",
                      class: "link danger",
                      // The email is right beside it; saying it twice made
                      // the row break mid-address at 320px.
                      shown: Some("Remove"),
                      confirmed: UserConfirmedDelete(
                        path: "/api/people/" <> person.id,
                        done: "Removed " <> person.email <> ".",
                        then: PeoplePage,
                      ),
                    )
                },
              ]),
            )
          }),
        )
    },
    keyed_form(model, "invite", [
      html.form([attr.class("card"), event.on_submit(UserSubmittedInvite)], [
        html.h2([], [html.text("Invite someone")]),
        text_field("invite-email", "email", "Email", "", [
          attr.type_("email"),
          attr.required(True),
        ]),
        html.p([attr.class("hint")], [
          html.text("They sign in with this address. No email is sent now."),
        ]),
        location_select(
          "invite-place",
          "Share a place with them",
          "location_id",
          inventory.locations,
          fn(_) { True },
          None,
          None,
          [attr.required(True)],
        ),
        html.p([attr.class("hint")], [
          html.text("They'll see it and everything inside it."),
        ]),
        submit("Invite", model.save),
      ]),
    ]),
  ]
}

// Pieces ---------------------------------------------------------------------

/// The page's `h1`. Focus moves here on every page change (`focus_heading`).
fn heading(text: String) -> Element(Msg) {
  html.h1([attr.tabindex(-1)], [html.text(text)])
}

/// A thing's or a place's title, with "More" at its end: its secondary
/// actions, each a link to its own page, folded so the page shows the
/// stuff, not the admin. A word, not an icon, and the same
/// disclosure as the main menu.
fn view_title(
  model: Model,
  title: String,
  actions: List(#(Route, String)),
) -> Element(Msg) {
  let escape = UserPressedEscapeInMore
  html.div(
    [
      attr.class("title"),
      // Escape folds it, from the button or a link in it.
      case model.more {
        True ->
          event.on("keydown", {
            use key <- decode.field("key", decode.string)
            case key {
              "Escape" -> decode.success(escape)
              _ -> decode.failure(escape, "Escape")
            }
          })
        False -> attr.none()
      },
    ],
    [
      heading(title),
      html.button(
        [
          attr.type_("button"),
          attr.id("more-button"),
          attr.class("link more-button"),
          attr.aria_expanded(model.more),
          attr.aria_controls("more"),
          event.on_click(UserClickedMore),
        ],
        [html.text("More")],
      ),
      html.ul(
        [
          attr.id("more"),
          attr.class("list more"),
          attr.hidden(!model.more),
        ],
        list.map(actions, fn(action) {
          html.li([], [
            html.a([attr.href(route.to_path(action.0))], [html.text(action.1)]),
          ])
        }),
      ),
    ],
  )
}

/// The path to here, as links: the places, then any `more` crumbs (the
/// thing a thing's own pages belong to). The page itself isn't a crumb:
/// the `h1` right below says it.
fn view_breadcrumbs(
  inventory: Inventory,
  parent_id: Option(String),
  more: List(#(Route, String)),
) -> Element(Msg) {
  let ancestors = case parent_id {
    Some(id) -> inventory.path(inventory.locations, id)
    None -> []
  }
  html.nav([attr.aria_label("Breadcrumb")], [
    html.ol([attr.class("breadcrumbs")], [
      html.li([], [html.a([attr.href("/")], [html.text("All places")])]),
      ..list.append(
        list.map(ancestors, crumb),
        list.map(more, fn(link) {
          html.li([], [
            html.a([attr.href(route.to_path(link.0))], [html.text(link.1)]),
          ])
        }),
      )
    ]),
  ])
}

fn crumb(location: Location) -> Element(Msg) {
  html.li([], [
    html.a([attr.href(route.to_path(LocationPage(location.id)))], [
      html.text(inventory.place_name(location)),
    ]),
  ])
}

/// Forms aren't bound to the model: their fields arrive with the submit.
/// Keying them on `saves` gives a fresh, empty form after each save.
fn keyed_form(
  model: Model,
  name: String,
  children: List(Element(Msg)),
) -> Element(Msg) {
  keyed.div([], [
    #(name <> "-" <> int.to_string(model.saves), html.div([], children)),
  ])
}

fn text_field(
  id: String,
  name: String,
  label: String,
  value: String,
  attrs: List(Attribute(Msg)),
) -> Element(Msg) {
  html.div([attr.class("field")], [
    html.label([attr.for(id)], [html.text(label)]),
    html.input([
      attr.id(id),
      attr.name(name),
      attr.default_value(value),
      ..attrs
    ]),
  ])
}

fn textarea_field(
  id: String,
  label: String,
  value: String,
  name: String,
) -> Element(Msg) {
  html.div([attr.class("field")], [
    html.label([attr.for(id)], [html.text(label)]),
    html.textarea([attr.id(id), attr.name(name), attr.rows(5)], value),
  ])
}

/// The `allowed` places, each by its full path, sorted. `none_label` adds
/// an empty choice.
fn location_select(
  id: String,
  label: String,
  name: String,
  locations: List(Location),
  allowed: fn(Location) -> Bool,
  selected: Option(String),
  none_label: Option(String),
  attrs: List(Attribute(Msg)),
) -> Element(Msg) {
  let options =
    locations
    |> list.filter(allowed)
    |> list.map(fn(l) { #(l.id, inventory.path_label(locations, l.id)) })
    |> list.sort(fn(a, b) { string.compare(a.1, b.1) })
    |> list.map(fn(entry) {
      let #(location_id, path) = entry
      html.option(
        [
          attr.value(location_id),
          attr.default_selected(selected == Some(location_id)),
        ],
        path,
      )
    })
  let options = case none_label {
    Some(text) -> [
      html.option(
        [attr.value(""), attr.default_selected(selected == None)],
        text,
      ),
      ..options
    ]
    None -> options
  }
  html.div([attr.class("field")], [
    html.label([attr.for(id)], [html.text(label)]),
    html.select([attr.id(id), attr.name(name), ..attrs], options),
  ])
}

/// A delete button that asks first, in place: the question, then Cancel
/// (which gets focus) and the delete itself. Escape cancels. No modal and
/// no `window.confirm`. `shown` is a shorter visible
/// label for a row that already names the object; `label` stays its name.
fn delete_control(
  model: Model,
  id id: String,
  label label: String,
  pending pending: String,
  question question: String,
  class class: String,
  shown shown: Option(String),
  confirmed confirmed: Msg,
) -> Element(Msg) {
  case model.confirming == Some(id) {
    False ->
      html.button(
        [
          attr.type_("button"),
          attr.id(id),
          attr.class(class),
          case shown {
            Some(_) -> attr.aria_label(label)
            None -> attr.none()
          },
          event.on_click(UserClickedDelete(id)),
        ],
        [html.text(option.unwrap(shown, label))],
      )
    True -> {
      let saving = model.save != Idle
      let cancel = UserCancelledDelete(id)
      html.div(
        [
          attr.class("confirm"),
          attr.role("group"),
          attr.aria_labelledby(id <> "-question"),
          event.on("keydown", {
            use key <- decode.field("key", decode.string)
            case key {
              "Escape" -> decode.success(cancel)
              _ -> decode.failure(cancel, "Escape")
            }
          }),
        ],
        [
          html.p([attr.id(id <> "-question")], [html.text(question)]),
          html.button(
            [
              attr.type_("button"),
              attr.id(id <> "-cancel"),
              attr.class("neutral"),
              attr.aria_disabled(saving),
              event.on_click(cancel),
            ],
            [html.text("Cancel")],
          ),
          html.button(
            [
              attr.type_("button"),
              attr.class("danger"),
              attr.aria_disabled(saving),
              event.on_click(confirmed),
            ],
            [
              html.text(case saving {
                True -> pending
                False -> label
              }),
            ],
          ),
        ],
      )
    }
  }
}

/// A form on an action's own page: its button, then Cancel, a way back
/// to the thing or place without saving.
fn submit_or_cancel(label: String, save: Save, back: Route) -> Element(Msg) {
  html.div([attr.class("actions")], [
    submit(label, save),
    html.a([attr.href(route.to_path(back)), attr.class("button neutral")], [
      html.text("Cancel"),
    ]),
  ])
}

/// Busy buttons are `aria-disabled`, not `disabled`: a disabled button drops
/// keyboard focus. `saving` ignores the repeat click instead.
fn submit(label: String, save: Save) -> Element(Msg) {
  html.button([attr.type_("submit"), attr.aria_disabled(save != Idle)], [
    html.text(case save {
      Idle -> label
      _ -> "Saving…"
    }),
  ])
}
