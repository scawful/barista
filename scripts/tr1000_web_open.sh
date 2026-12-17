#!/usr/bin/env bash
# Start (or reuse) the local TR-1000 Remote Web UI and open it in the browser.
set -euo pipefail

HOST="${BARISTA_TR1000_HOST:-127.0.0.1}"
PORT="${BARISTA_TR1000_PORT:-55270}"
MUSIC_DIR="${BARISTA_MUSIC_DIR:-$HOME/Music}"
STUDIO_BIN="${BARISTA_STUDIO_BIN:-$MUSIC_DIR/Studio/Tools/studio/bin/studio}"
LOG_FILE="${BARISTA_TR1000_LOG:-${TMPDIR:-/tmp}/barista-tr1000-web.log}"
WAIT_STEPS="${BARISTA_TR1000_WAIT_STEPS:-30}"
OPEN_BIN="${BARISTA_OPEN_BIN:-/usr/bin/open}"
DRY_RUN="${BARISTA_TR1000_DRY_RUN:-0}"
NO_OPEN=0

while [ $# -gt 0 ]; do
  case "$1" in
    --no-open)
      NO_OPEN=1
      shift
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --host)
      HOST="$2"
      shift 2
      ;;
    --port)
      PORT="$2"
      shift 2
      ;;
    -h|--help)
      printf 'Usage: %s [--no-open] [--dry-run] [--host HOST] [--port PORT]\n' "$0"
      exit 0
      ;;
    *)
      printf 'Unknown argument: %s\n' "$1" >&2
      exit 2
      ;;
  esac
done

OPEN_HOST="$HOST"
if [ "$OPEN_HOST" = "0.0.0.0" ]; then
  OPEN_HOST="127.0.0.1"
fi
URL="http://${OPEN_HOST}:${PORT}"

is_listening() {
  /usr/bin/nc -z "$OPEN_HOST" "$PORT" >/dev/null 2>&1
}

if ! is_listening; then
  if [ ! -x "$STUDIO_BIN" ]; then
    printf 'studio CLI not found or not executable: %s\n' "$STUDIO_BIN" >&2
    exit 1
  fi

  cmd_args=(tr1000 web --host "$HOST" --port "$PORT")
  if [ "$DRY_RUN" = "1" ]; then
    cmd_args+=(--dry-run)
  fi

  (
    cd "$MUSIC_DIR"
    nohup "$STUDIO_BIN" "${cmd_args[@]}" >>"$LOG_FILE" 2>&1 </dev/null &
  )

  step=0
  while [ "$step" -lt "$WAIT_STEPS" ]; do
    if is_listening; then
      break
    fi
    sleep 0.1
    step=$((step + 1))
  done
fi

if [ "$NO_OPEN" -eq 0 ]; then
  "$OPEN_BIN" "$URL"
fi
