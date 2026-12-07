#!/usr/bin/env bash
# Builds the client, then runs the server on http://localhost:3000,
# rebuilding and restarting on changes. Loads .env if present.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -f "$root/.env" ]; then set -a; . "$root/.env"; set +a; fi

build_client='gleam run -m lustre/dev build'
(cd "$root/client" && sh -c "$build_client")

watchexec --quiet --postpone --watch "$root/client/src" --watch "$root/shared/src" \
  --workdir "$root/client" -- sh -c "$build_client" &
client_pid=$!
trap 'kill $client_pid 2>/dev/null' EXIT INT TERM

watchexec --quiet --restart --wrap-process=session --stop-signal SIGKILL \
  --watch "$root/server/src" --watch "$root/shared/src" --watch "$root/server/priv/schema.sql" \
  --workdir "$root/server" -- gleam run
