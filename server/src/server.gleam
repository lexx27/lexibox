//// Start-up: reads the config, opens the database, starts the daily
//// backup, adds `ADMIN_EMAIL`, and serves HTTP with Mist.

import backup
import config
import db
import envoy
import gleam/erlang/process
import gleam/io
import gleam/option.{None, Some}
import gleam/string
import login
import mist
import router
import shared/account
import simplifile
import uploads
import users
import web.{Context}
import wisp
import wisp/wisp_mist

pub fn main() -> Nil {
  wisp.configure_logger()

  let assert Ok(config) = case config.load(envoy.get) {
    Ok(config) -> Ok(config)
    Error(problems) -> {
      io.println_error(
        "Configuration problems:\n- " <> string.join(problems, "\n- "),
      )
      halt(1)
      Error(Nil)
    }
  }

  let assert Ok(Nil) =
    simplifile.create_directory_all(uploads.photos(config.data_dir))
  let assert Ok(Nil) =
    simplifile.create_directory_all(uploads.files(config.data_dir))
  let assert Ok(priv) = wisp.priv_directory("server")
  let assert Ok(db) =
    db.open(config.data_dir <> "/lexibox.sqlite", priv <> "/schema.sql")
  login.clean_up(db)
  backup.start(db, config.data_dir)

  case config.admin_email {
    Some(email) -> {
      users.ensure(db, account.normalise_email(email))
      Nil
    }
    None -> Nil
  }

  let secret_key_base = case config.secret_key_base {
    Some(secret) -> secret
    None -> {
      wisp.log_warning(
        "SECRET_KEY_BASE is not set: sessions won't survive a restart",
      )
      wisp.random_string(64)
    }
  }

  let ctx = Context(db:, config:, static_directory: priv <> "/static")
  let assert Ok(_) =
    router.handle_request(_, ctx)
    |> wisp_mist.handler(secret_key_base)
    |> mist.new
    |> mist.bind(config.host)
    |> mist.port(config.port)
    |> mist.start

  process.sleep_forever()
}

@external(erlang, "erlang", "halt")
fn halt(status: Int) -> Nil
