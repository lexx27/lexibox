#!/usr/bin/env bash
# Screenshots and accessibility checks of the real app, with seed data.
#
#   tools/shot.sh                 every page
#   tools/shot.sh place item      only those pages (names in shot.mjs)
#
# Starts its own server on :3100 with a throwaway data folder, so your
# dev data (./dev.sh on :3000) is never touched. Pictures go to
# tools/shots/<page>-<width>-<theme>.png. Needs `npm install` in tools/ once.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
data="$(mktemp -d)"
port=3100
email=dev@example.com

(cd "$root/client" && gleam run -m lustre/dev build >/dev/null 2>&1)
(cd "$root/server" && gleam build >/dev/null 2>&1)

# Its own process group, so stopping it also stops the Erlang VM.
cd "$root/server"
PORT=$port DATA_DIR="$data" ADMIN_EMAIL=$email \
  SECRET_KEY_BASE=shot-only-not-a-secret-shot-only-not-a-secret-shot-only \
  setsid gleam run >"$data/server.log" 2>&1 &
server=$!
trap 'kill -- -$server 2>/dev/null; rm -rf "$data"' EXIT INT TERM

for _ in $(seq 150); do
  curl -s -o /dev/null "http://localhost:$port/" && break
  sleep 0.2
done

node --no-warnings "$root/tools/shot.mjs" "http://localhost:$port" "$data/lexibox.sqlite" "$email" "$@"
