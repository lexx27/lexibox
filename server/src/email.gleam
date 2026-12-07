//// Sends email. `Console` prints to stdout, so development needs no setup.

import config.{type Email, Console, Smtp}
import gleam/io
import gleam/result
import gleam/string
import lumenmail/message
import lumenmail/smtp

pub fn send(
  config: Email,
  to: String,
  subject: String,
  body: String,
) -> Result(Nil, String) {
  case config {
    Console ->
      Ok(io.println(
        "\n---- Email to "
        <> to
        <> " ----\nSubject: "
        <> subject
        <> "\n\n"
        <> body
        <> "\n----",
      ))

    Smtp(host:, port:, username:, password:, from:) -> {
      let message =
        message.new()
        |> message.from_email(from)
        |> message.to_email(to)
        |> message.subject(subject)
        |> message.text_body(body)
      use client <- result.try(
        smtp.builder(host, port)
        |> smtp.auth(username, password)
        |> smtp.connect()
        |> result.map_error(string.inspect),
      )
      let sent = smtp.send(client, message) |> result.map_error(string.inspect)
      let _ = smtp.close(client)
      result.replace(sent, Nil)
    }
  }
}
