import api
import gleam/list
import gleeunit

pub fn main() -> Nil {
  gleeunit.main()
}

/// A refusal's body parses as JSON too, which once made every refusal
/// ("label_taken", "would_cycle"…) look like a success.
pub fn a_refusal_is_an_error_with_the_servers_code_test() {
  [
    #(200, "{\"id\":\"a\"}", Ok("{\"id\":\"a\"}")),
    #(204, "", Ok("")),
    #(409, "{\"error\":\"label_taken\"}", Error("label_taken")),
    #(400, "{\"error\":\"invalid_name\"}", Error("invalid_name")),
    #(401, "", Error("unauthorised")),
    #(413, "", Error("too_big")),
    #(502, "Bad Gateway", Error("status_502")),
    #(0, "", Error("network")),
  ]
  |> list.each(fn(row) {
    let #(status, body, expected) = row
    assert api.reply(status, body) == expected
  })
}
