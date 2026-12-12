#!/bin/sh
# Cloud Run's disk is lost whenever the service scales to zero. /data is restored at start from OMB_STATE_DIR, the
# Cloud Storage bucket Cloud Run mounts, and saved back there every OMB_STATE_INTERVAL seconds and on SIGTERM.
# SQLite files are never used on the bucket mount itself (Cloud Storage FUSE has no locks): each is copied with
# SQLite's online backup, so a copy taken while the server writes is still consistent.
set -u

DATA=/data
STATE=${OMB_STATE_DIR:-}
INTERVAL=${OMB_STATE_INTERVAL:-30}
# Last uploaded copy of each database, so an unchanged one is not sent again.
SNAP=${OMB_STATE_SNAPSHOTS:-/tmp/omb-state-snapshots}
# Only the instance that restored last saves: Cloud Run keeps an old revision's instance alive while its requests
# drain, and its older /data would otherwise overwrite the bucket.
OWNER="${K_REVISION:-local}-$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')"

# rsync's 24: a file vanished while it was copied, as the live server's and the browser's files do.
rsync_ok() { [ "$1" -eq 0 ] || [ "$1" -eq 24 ]; }

# A previous revision may still be saving while this one starts (Cloud Run overlaps them during a deploy), and a file it
# replaces mid-read fails with a stale handle: read again. Never start on a partial restore, whose first save would
# delete the rest from the bucket.
restore_from() {
  for attempt in 1 2 3 4 5; do
    rsync -a --exclude='.*.partial' "$1" "$DATA/"; rsync_ok $? && return 0
    echo "state: restore of $1 failed, attempt $attempt" >&2
    sleep 3
  done
  return 1
}

restore() {
  [ -n "$STATE" ] || return 0
  mkdir -p "$STATE/files" "$STATE/db" || exit 1
  restore_from "$STATE/files/" || { echo "state: restore of files failed" >&2; exit 1; }
  restore_from "$STATE/db/" || { echo "state: restore of databases failed" >&2; exit 1; }
  echo "$OWNER" > "$STATE/owner" || { echo "state: could not claim the bucket" >&2; exit 1; }
  echo "state: restored from $STATE as $OWNER"
}

# Cloud Storage FUSE caches what it last read of a file for about a minute, long enough for an old instance to miss
# that a new one claimed the bucket: read the claim from the Cloud Storage API instead, with the instance's token.
current_owner() {
  if [ -n "${OMB_STATE_BUCKET:-}" ]; then
    token=$(curl -sf --max-time 5 -H 'Metadata-Flavor: Google' \
      http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/token \
      | sed -n 's/.*"access_token":"\([^"]*\)".*/\1/p')
    [ -n "$token" ] && curl -sf --max-time 10 -H "Authorization: Bearer $token" \
      "https://storage.googleapis.com/storage/v1/b/$OMB_STATE_BUCKET/o/owner?alt=media" && return 0
    echo "state: could not read the owner from Cloud Storage; reading the mount" >&2
  fi
  cat "$STATE/owner" 2>/dev/null
}

owns_state() {
  owner=$(current_owner)
  [ "$owner" = "$OWNER" ] && return 0
  echo "state: $owner owns the bucket now; $OWNER no longer saves" >&2
  return 1
}

# OpenMausBot's own databases: copied with SQLite's backup. The browser profiles' databases are Chrome's, held open by
# it, and go with the other files.
app_databases() {
  find "$DATA/.openmausbot" \( -path "$DATA/.openmausbot/agent-browser-profiles" -o -path "$DATA/.openmausbot/browser" \) -prune \
    -o -name '*.db' -type f -print 2>/dev/null
}

save() {
  [ -n "$STATE" ] || return 0
  owns_state || return 1
  # shortcut: Cloud Storage FUSE takes no symlinks, so none is saved; keep them in a list if one ever matters.
  timeout 600 rsync -a --delete --no-specials --no-devices --no-links \
    --exclude='*.lease' --exclude='/.cache/' --exclude='/.npm/' --exclude='/node-compile-cache/' --exclude='/.codex/tmp/' \
    --include='/.openmausbot/agent-browser-profiles/***' --include='/.openmausbot/browser/***' \
    --exclude='/.openmausbot/**.db' --exclude='/.openmausbot/**.db-wal' --exclude='/.openmausbot/**.db-shm' \
    --exclude='/.openmausbot/**.db-journal' \
    "$DATA/" "$STATE/files/"
  rsync_ok $? || echo "state: saving files failed" >&2
  mkdir -p "$SNAP"
  app_databases | while read -r db; do
    rel=${db#"$DATA"/}
    snap="$SNAP/$rel"
    mkdir -p "$(dirname "$snap")"
    if ! timeout 60 sqlite3 "$db" ".timeout 5000" ".backup '$snap'"; then echo "state: backup of $rel failed" >&2; continue; fi
    sum=$(sha256sum "$snap" | cut -d' ' -f1)
    [ "$sum" = "$(cat "$snap.sum" 2>/dev/null)" ] && continue
    target="$STATE/db/$rel"
    tmp="$(dirname "$target")/.$(basename "$target").partial"
    if timeout 30 mkdir -p "$(dirname "$target")" && timeout 300 cp "$snap" "$tmp" && timeout 60 mv -f "$tmp" "$target"; then
      echo "$sum" > "$snap.sum"
    else
      rm -f "$tmp"; echo "state: upload of $rel failed" >&2
    fi
  done
}

restore
mkdir -p /run/openmausbot

node /app/dist-server/server-launcher.js &
SERVER=$!
# Cloud Run sends traffic once $PORT accepts connections: open it only when the server does, since Caddy cannot retry a
# request whose body it already read.
while [ ! -S "$OMB_TUNNEL_SOCKET" ] && kill -0 "$SERVER" 2>/dev/null; do sleep 0.2; done
caddy run --config /app/cloudrun/Caddyfile --adapter caddyfile &
CADDY=$!
( while sleep "$INTERVAL"; do save; done ) &
SAVER=$!

stop() {
  kill "$SAVER" 2>/dev/null; wait "$SAVER" 2>/dev/null
  kill -TERM "$SERVER" 2>/dev/null; wait "$SERVER" 2>/dev/null
  save && echo "state: saved"
  kill -TERM "$CADDY" 2>/dev/null
  exit 0
}
trap stop TERM INT

wait "$SERVER"
code=$?
# Reached only when the server exits on its own: keep what it wrote.
kill "$SAVER" 2>/dev/null
save
kill -TERM "$CADDY" 2>/dev/null
exit "$code"
