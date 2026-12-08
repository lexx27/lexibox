//// Passwordless sign-in: ask for a 6-digit code by email, then trade it
//// for a session. Codes and session tokens are only ever stored hashed
//// (`tokens.hash`); the plaintext code exists only in the email.
////
//// Only people already invited get a code. Everyone else gets the same
//// answer and no email, so nobody learns which addresses have accounts.

import config
import email
import gleam/bool
import gleam/dynamic/decode
import gleam/result
import gleam/string
import shared/account.{type User}
import sqlight
import tokens
import users
import youid/uuid

/// Seconds a code stays valid.
const code_ttl = 600

/// Wrong guesses allowed per code, so a 6-digit code can't be brute forced.
const max_attempts = 5

/// Sign-in emails per address per window, so nobody's inbox gets flooded.
const max_emails_per_window = 5

const email_window = 900

/// 30 days, in seconds. Also the cookie's max age (`web`).
pub const session_ttl = 2_592_000

pub type LoginError {
  InvalidInput
  TooManyEmails
  TooManyAttempts
  CodeExpiredOrInvalid
  /// The mail server can't be reached or refused the message.
  EmailFailed
}

pub fn error_code(error: LoginError) -> String {
  case error {
    InvalidInput -> "invalid"
    TooManyEmails -> "too_many_codes"
    TooManyAttempts -> "too_many_attempts"
    CodeExpiredOrInvalid -> "invalid_code"
    EmailFailed -> "email_failed"
  }
}

/// Emails a fresh code if the address belongs to someone invited.
pub fn request_code(
  db: sqlight.Connection,
  email_config: config.Email,
  email_address: String,
) -> Result(Nil, LoginError) {
  let email_address = account.normalise_email(email_address)
  use <- bool.guard(
    !account.looks_like_email(email_address),
    Error(InvalidInput),
  )
  case users.find_by_email(db, email_address) {
    Error(Nil) -> Ok(Nil)
    Ok(user) -> {
      use <- bool.guard(
        recent_emails(db, email_address) >= max_emails_per_window,
        Error(TooManyEmails),
      )
      exec(db, "insert into auth_emails (email) values (?)", [
        sqlight.text(email_address),
      ])
      let code = tokens.six_digit_code()
      exec(
        db,
        "insert into login_codes (id, user_id, code_hash, expires_at)
         values (?, ?, ?, unixepoch() + ?)",
        [
          sqlight.text(uuid.v7_string()),
          sqlight.text(user.id),
          sqlight.text(tokens.hash(code)),
          sqlight.int(code_ttl),
        ],
      )
      email.send(
        email_config,
        user.email,
        "Your lexibox code: " <> code,
        "Your sign-in code is " <> code <> ". It works for 10 minutes.",
      )
      |> result.replace_error(EmailFailed)
    }
  }
}

/// Checks the code against the newest unused, unexpired one for that
/// email. On success, uses up the code and starts a session; returns the
/// raw session token for the cookie.
pub fn verify_code(
  db: sqlight.Connection,
  email_address: String,
  code: String,
) -> Result(#(User, String), LoginError) {
  use user <- result.try(
    users.find_by_email(db, account.normalise_email(email_address))
    |> result.replace_error(CodeExpiredOrInvalid),
  )
  use #(code_id, code_hash, attempts) <- result.try(
    guess(db, user.id) |> result.replace_error(CodeExpiredOrInvalid),
  )
  use <- bool.guard(attempts > max_attempts, Error(TooManyAttempts))
  use <- bool.guard(
    tokens.hash(account.normalise_code(code)) != code_hash,
    Error(CodeExpiredOrInvalid),
  )
  use _ <- result.try(
    consume(db, code_id) |> result.replace_error(CodeExpiredOrInvalid),
  )
  let token = tokens.session_token()
  exec(
    db,
    "insert into sessions (id, user_id, token_hash, expires_at)
     values (?, ?, ?, unixepoch() + ?)",
    [
      sqlight.text(uuid.v7_string()),
      sqlight.text(user.id),
      sqlight.text(tokens.hash(token)),
      sqlight.int(session_ttl),
    ],
  )
  Ok(#(user, token))
}

pub fn current_user(
  db: sqlight.Connection,
  token: String,
) -> Result(User, Nil) {
  let decoder = {
    use id <- decode.field(0, decode.string)
    use email <- decode.field(1, decode.string)
    decode.success(account.User(id:, email:))
  }
  let assert Ok(rows) =
    sqlight.query(
      "select users.id, users.email from sessions
       join users on users.id = sessions.user_id
       where sessions.token_hash = ? and sessions.expires_at > unixepoch()",
      on: db,
      with: [sqlight.text(tokens.hash(token))],
      expecting: decoder,
    )
  case rows {
    [user] -> Ok(user)
    _ -> Error(Nil)
  }
}

pub fn logout(db: sqlight.Connection, token: String) -> Nil {
  exec(db, "delete from sessions where token_hash = ?", [
    sqlight.text(tokens.hash(token)),
  ])
}

/// Removes codes, sessions and email counts nothing looks at any more.
pub fn clean_up(db: sqlight.Connection) -> Nil {
  exec(
    db,
    "delete from login_codes where expires_at < unixepoch() or consumed_at is not null",
    [],
  )
  exec(db, "delete from sessions where expires_at < unixepoch()", [])
  exec(db, "delete from auth_emails where sent_at < unixepoch() - 86400", [])
}

fn recent_emails(db: sqlight.Connection, email_address: String) -> Int {
  let assert Ok([count]) =
    sqlight.query(
      "select count(*) from auth_emails where email = ? and sent_at > unixepoch() - ?",
      on: db,
      with: [sqlight.text(email_address), sqlight.int(email_window)],
      expecting: decode.field(0, decode.int, decode.success),
    )
  count
}

/// Counts a guess against the newest usable code, in one statement so
/// parallel guesses are each counted. Returns its id, hash and attempts
/// (this one included).
fn guess(
  db: sqlight.Connection,
  user_id: String,
) -> Result(#(String, String, Int), Nil) {
  let decoder = {
    use id <- decode.field(0, decode.string)
    use code_hash <- decode.field(1, decode.string)
    use attempts <- decode.field(2, decode.int)
    decode.success(#(id, code_hash, attempts))
  }
  let assert Ok(rows) =
    sqlight.query(
      "update login_codes set attempts = attempts + 1
       where id = (
         select id from login_codes
         where user_id = ? and consumed_at is null and expires_at > unixepoch()
         order by inserted_at desc, id desc
         limit 1
       )
       returning id, code_hash, attempts",
      on: db,
      with: [sqlight.text(user_id)],
      expecting: decoder,
    )
  case rows {
    [row] -> Ok(row)
    _ -> Error(Nil)
  }
}

/// `Error` if the code was already used (a parallel right guess won).
fn consume(db: sqlight.Connection, code_id: String) -> Result(Nil, Nil) {
  let assert Ok(rows) =
    sqlight.query(
      "update login_codes set consumed_at = unixepoch()
       where id = ? and consumed_at is null returning id",
      on: db,
      with: [sqlight.text(code_id)],
      expecting: decode.field(0, decode.string, decode.success),
    )
  case rows {
    [_] -> Ok(Nil)
    _ -> Error(Nil)
  }
}

fn exec(db: sqlight.Connection, sql: String, with: List(sqlight.Value)) -> Nil {
  let assert Ok(_) =
    sqlight.query(sql, on: db, with:, expecting: decode.success(Nil))
  Nil
}
