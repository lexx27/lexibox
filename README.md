# lexibox

Where is my stuff? A small household inventory: places inside places (a garage, a shelf, a box), things in places, photos of each thing, files such as receipts and warranties, and search. Print sheets of numbered labels with QR codes, stick one on a box, and scanning it with a phone opens that box, or offers to add it. Several people can sign in with a code sent to their email. Each sees only the places shared with them, and everything inside those.

![The home page: recently added things, each with where it is, and the places they're in.](screenshot.png)

Gleam everywhere: a Wisp server with SQLite (`server/`), a Lustre app (`client/`), and the types and rules both use (`shared/`).

## Run it locally (how-to)

Needs Gleam, Erlang and `watchexec`.

1. `cp .env.example .env` and set `ADMIN_EMAIL` to your address.
2. `./dev.sh`, then open http://localhost:3000.
3. Sign in with your address. Without SMTP set up, the code is printed in the terminal.

Invite others from the People page, sharing a place with each. Anyone can share a place they see from its More menu: Who can see this.

## Run it on a server (how-to)

Needs Gleam and Erlang on the machine that builds, and only Erlang on the server: the same OTP version or newer (it's developed on OTP 27). This uses Caddy in front for HTTPS.

1. Build the client, then the server, which bundles the client into one folder:

   ```sh
   (cd client && gleam run -m lustre/dev build)
   (cd server && gleam export erlang-shipment)
   ```

2. Copy `server/build/erlang-shipment/` to the server, for example to `/opt/lexibox/app`.

3. Make `/opt/lexibox/env` with your settings. Every one is explained at the top of `server/src/config.gleam`; these are the ones that matter in production:

   ```sh
   DATA_DIR=/opt/lexibox/data
   ADMIN_EMAIL=you@example.com
   # Without it, everyone is signed out on every restart. Any long random
   # string: `openssl rand -base64 48`.
   SECRET_KEY_BASE=…
   # Without SMTP, sign-in codes only appear in the server's log.
   EMAIL_PROVIDER=smtp
   SMTP_HOST=…
   SMTP_PORT=587
   SMTP_USERNAME=…
   SMTP_PASSWORD=…
   SMTP_FROM=…
   ```

   The app listens on `localhost:3000` (`HOST`, `PORT`), so only the proxy can reach it.

4. Run it with systemd, in `/etc/systemd/system/lexibox.service`:

   ```ini
   [Unit]
   Description=lexibox
   After=network.target

   [Service]
   EnvironmentFile=/opt/lexibox/env
   ExecStart=/opt/lexibox/app/entrypoint.sh run
   Restart=always
   User=lexibox

   [Install]
   WantedBy=multi-user.target
   ```

   Then `systemctl enable --now lexibox`. The `lexibox` user needs to be able to write to `DATA_DIR`.

5. Put Caddy in front. It gets and renews the HTTPS certificate itself. In the `Caddyfile`:

   ```
   lexibox.example.com {
   	reverse_proxy localhost:3000
   }
   ```

   With nginx instead, add `proxy_set_header X-Forwarded-Proto $scheme;`, or the sign-in cookie isn't marked `Secure`.

### Update to a new version

Build as in step 1, then stop the service, replace `/opt/lexibox/app` and start it again. The database updates itself at start-up, and the backups below are there if anything goes wrong.

## Back up and restore (how-to)

Everything lives in `DATA_DIR`: the database, `photos/`, `files/` and `backups/`. Back up that one folder with any tool, while the server runs.

The live `lexibox.sqlite` may be mid-write when your tool copies it, so restore from `backups/` instead. The server writes a whole copy of the database there when it starts and then once a day, one per weekday (`lexibox-mon.sqlite` … `lexibox-sun.sqlite`), so the last seven days are always there.

To restore: stop the server, delete `lexibox.sqlite`, `lexibox.sqlite-wal` and `lexibox.sqlite-shm`, copy the backup you want to `lexibox.sqlite`, and start the server again. Photos and files never change once saved, so the copies of those folders from your backup are fine as they are.

## Tests

Run `gleam test` in each of `shared/`, `server/` and `client/` (the client's needs Node).

- `shared/`: the rules (paths, labels, names), as plain unit tests.
- `server/`: every refusal and sign-in limit, and the daily backup, sent through the real router to an in-memory database (`server/test/test_app.gleam`).
- `client/`: turning the server's reply into success or an error code.

## Screenshots and accessibility checks (how-to)

Needs Node 22. Once: `cd tools && npm install`.

`tools/shot.sh` builds the app, starts it on :3100 with a throwaway, seeded database, and saves every page and state (signed out, first run, an open More menu, a delete confirm…) at 320px and 1024px in both themes to `tools/shots/`. It also runs axe on each one and exits non-zero if axe finds problems. `tools/shot.sh item place` shoots only those pages (names in `tools/shot.mjs`). Your own data on :3000 isn't touched. The README's `screenshot.png` is `tools/shots/home-1024-light.png`: after a visible change, `tools/shot.sh home` and copy it over.

## Licence

MIT, see `LICENSE`.
