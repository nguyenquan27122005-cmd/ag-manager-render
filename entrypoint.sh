#!/bin/sh
set -eu

DATA_DIR="${ABV_DATA_DIR:-/data}"
SYNC_INTERVAL="${STATE_SYNC_INTERVAL_SECONDS:-300}"
mkdir -p "$DATA_DIR"

restore_state() {
  [ -n "${STATE_DATABASE_URL:-}" ] || return 0
  echo "[state] Restoring state from Postgres into $DATA_DIR ..."
  psql "$STATE_DATABASE_URL" -v ON_ERROR_STOP=1 -c \
    "CREATE TABLE IF NOT EXISTS ag_manager_state (id INT PRIMARY KEY, updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(), payload_b64 TEXT NOT NULL);" >/dev/null
  B64_FILE="/tmp/ag_restore.b64"
  psql "$STATE_DATABASE_URL" -At -c "SELECT payload_b64 FROM ag_manager_state WHERE id = 1;" > "$B64_FILE" || true
  if [ -s "$B64_FILE" ]; then
    base64 -d "$B64_FILE" | tar -xzf - -C "$DATA_DIR"
    echo "[state] Restored state successfully."
  else
    echo "[state] No existing state found in Postgres; starting fresh."
  fi
  rm -f "$B64_FILE"
}

save_state() {
  [ -n "${STATE_DATABASE_URL:-}" ] || return 0
  STAGE="/tmp/ag_sync_stage"
  rm -rf "$STAGE" && mkdir -p "$STAGE"
  for item in accounts accounts.json gui_config.json user_tokens.db security.db token_stats.db warmup_history.json; do
    if [ -e "$DATA_DIR/$item" ]; then
      cp -a "$DATA_DIR/$item" "$STAGE/$item"
    fi
  done
  [ -n "$(ls -A "$STAGE" 2>/dev/null || true)" ] || return 0
  TAR_FILE="/tmp/ag_save.tar.gz"
  SQL_FILE="/tmp/ag_save.sql"
  tar -czf "$TAR_FILE" -C "$STAGE" .
  {
    printf "INSERT INTO ag_manager_state (id, updated_at, payload_b64) VALUES (1, NOW(), \$\$"
    base64 -w 0 "$TAR_FILE"
    printf "\$\$) ON CONFLICT (id) DO UPDATE SET updated_at = NOW(), payload_b64 = EXCLUDED.payload_b64;\n"
  } > "$SQL_FILE"
  if psql "$STATE_DATABASE_URL" -v ON_ERROR_STOP=1 -f "$SQL_FILE" >/dev/null 2>&1; then
    echo "[state] Synced state to Postgres ($(wc -c < "$TAR_FILE") bytes)."
  else
    echo "[state] Warning: failed to sync state to Postgres." >&2
  fi
  rm -rf "$STAGE" "$TAR_FILE" "$SQL_FILE"
}

restore_state

/app/antigravity-tools --headless &
APP_PID=$!

(
  while kill -0 "$APP_PID" 2>/dev/null; do
    sleep "$SYNC_INTERVAL" &
    wait $! || break
    save_state || true
  done
) &
SYNC_PID=$!

shutdown() {
  echo "[state] Caught shutdown signal, saving state..."
  kill "$SYNC_PID" 2>/dev/null || true
  kill -TERM "$APP_PID" 2>/dev/null || true
  wait "$APP_PID" 2>/dev/null || true
  save_state || true
  exit 0
}

trap shutdown TERM INT
wait "$APP_PID"
EXIT_CODE=$?
kill "$SYNC_PID" 2>/dev/null || true
save_state || true
exit "$EXIT_CODE"