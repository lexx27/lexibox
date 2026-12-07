//// The server's configuration, from the environment. `load` reports every
//// problem at once.
////
//// - `HOST` (default `localhost`), `PORT` (default 3000).
//// - `DATA_DIR` (default `data`): the SQLite file, the photos, the files
////   and a week of daily copies of the database (`backup`). Back up this
////   one folder.
//// - `SECRET_KEY_BASE`: signs session cookies. Keep it stable or everyone
////   is signed out on restart. If unset, a random one is used, with a
////   warning.
//// - `ADMIN_EMAIL`: added as a user at start-up, so there's someone to sign
////   in and invite the rest. Optional once a user exists.
//// - `EMAIL_PROVIDER`: `console` (default, prints to stdout) or `smtp`,
////   which needs `SMTP_HOST`, `SMTP_PORT`, `SMTP_USERNAME`,
////   `SMTP_PASSWORD`, `SMTP_FROM`.

import gleam/int
import gleam/list
import gleam/option.{type Option}
import gleam/result

pub type Config {
  Config(
    host: String,
    port: Int,
    data_dir: String,
    secret_key_base: Option(String),
    admin_email: Option(String),
    email: Email,
  )
}

pub type Email {
  Console
  Smtp(
    host: String,
    port: Int,
    username: String,
    password: String,
    from: String,
  )
}

/// `get` is `envoy.get`, or a fake in tests.
pub fn load(
  get: fn(String) -> Result(String, Nil),
) -> Result(Config, List(String)) {
  let optional = fn(name) { get(name) |> option.from_result }
  let or = fn(name, default) { get(name) |> result.unwrap(default) }
  let #(port, port_problems) = case int.parse(or("PORT", "3000")) {
    Ok(port) -> #(port, [])
    Error(Nil) -> #(0, ["PORT must be a number"])
  }
  let #(email, email_problems) = email(get)
  case list.append(port_problems, email_problems) {
    [] ->
      Ok(Config(
        host: or("HOST", "localhost"),
        port:,
        data_dir: or("DATA_DIR", "data"),
        secret_key_base: optional("SECRET_KEY_BASE"),
        admin_email: optional("ADMIN_EMAIL"),
        email:,
      ))
    problems -> Error(problems)
  }
}

fn email(get: fn(String) -> Result(String, Nil)) -> #(Email, List(String)) {
  case get("EMAIL_PROVIDER") {
    Error(Nil) | Ok("console") -> #(Console, [])
    Ok("smtp") -> {
      let required = fn(name) {
        get(name) |> result.replace_error(name <> " is required for smtp")
      }
      let port =
        required("SMTP_PORT")
        |> result.try(fn(port) {
          int.parse(port) |> result.replace_error("SMTP_PORT must be a number")
        })
      case
        required("SMTP_HOST"),
        port,
        required("SMTP_USERNAME"),
        required("SMTP_PASSWORD"),
        required("SMTP_FROM")
      {
        Ok(host), Ok(port), Ok(username), Ok(password), Ok(from) -> #(
          Smtp(host:, port:, username:, password:, from:),
          [],
        )
        host, port, username, password, from -> #(
          Console,
          [
            result.unwrap_error(host, ""),
            result.unwrap_error(port, ""),
            result.unwrap_error(username, ""),
            result.unwrap_error(password, ""),
            result.unwrap_error(from, ""),
          ]
            |> list.filter(fn(problem) { problem != "" }),
        )
      }
    }
    Ok(other) -> #(Console, [
      "EMAIL_PROVIDER must be console or smtp, not " <> other,
    ])
  }
}
