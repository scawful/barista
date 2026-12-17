#!/usr/bin/env bash
# Start (or reuse) the local/LAN TR-1000 Remote Web UI and open it in the browser.
set -euo pipefail

HOST="${BARISTA_TR1000_HOST:-127.0.0.1}"
PORT="${BARISTA_TR1000_PORT:-55280}"
MUSIC_DIR="${BARISTA_MUSIC_DIR:-$HOME/Music}"
STUDIO_BIN="${BARISTA_STUDIO_BIN:-$MUSIC_DIR/Studio/Tools/studio/bin/studio}"
LOG_FILE="${BARISTA_TR1000_LOG:-${TMPDIR:-/tmp}/barista-tr1000-web.log}"
WAIT_STEPS="${BARISTA_TR1000_WAIT_STEPS:-30}"
OPEN_BIN="${BARISTA_OPEN_BIN:-/usr/bin/open}"
DRY_RUN="${BARISTA_TR1000_DRY_RUN:-0}"
LAN="${BARISTA_TR1000_LAN:-0}"
QR="${BARISTA_TR1000_QR:-0}"
NO_OPEN=0

while [ $# -gt 0 ]; do
  case "$1" in
    --lan)
      LAN=1
      QR=1
      shift
      ;;
    --qr)
      QR=1
      shift
      ;;
    --no-open)
      NO_OPEN=1
      shift
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --host)
      [ $# -ge 2 ] || { printf 'Missing value for %s\n' "$1" >&2; exit 2; }
      HOST="$2"
      shift 2
      ;;
    --port)
      [ $# -ge 2 ] || { printf 'Missing value for %s\n' "$1" >&2; exit 2; }
      PORT="$2"
      shift 2
      ;;
    -h|--help)
      printf 'Usage: %s [--lan] [--qr] [--no-open] [--dry-run] [--host HOST] [--port PORT]\n' "$0"
      exit 0
      ;;
    *)
      printf 'Unknown argument: %s\n' "$1" >&2
      exit 2
      ;;
  esac
done

if [ "$HOST" = "0.0.0.0" ]; then
  LAN=1
fi

OPEN_HOST="$HOST"
if [ "$LAN" = "1" ] || [ "$OPEN_HOST" = "0.0.0.0" ]; then
  OPEN_HOST="127.0.0.1"
fi

PID_FILE="${BARISTA_TR1000_PID_FILE:-${TMPDIR:-/tmp}/barista-tr1000-web-${PORT}.pid}"
BASE_URL="http://${OPEN_HOST}:${PORT}"
OPEN_URL="$BASE_URL"
if [ "$LAN" = "1" ] || [ "$QR" = "1" ]; then
  OPEN_URL="${BASE_URL}/?pair=1"
fi

is_listening() {
  /usr/bin/nc -z "$OPEN_HOST" "$PORT" >/dev/null 2>&1
}

server_is_lan() {
  local health=""
  health="$(/usr/bin/curl -sf --max-time 0.6 "${BASE_URL}/api/health" 2>/dev/null || true)"
  printf '%s' "$health" | grep -Eq '"lan"[[:space:]]*:[[:space:]]*true'
}

stop_owned_loopback_server() {
  [ -f "$PID_FILE" ] || return 1
  local pid=""
  IFS= read -r pid < "$PID_FILE" || true
  case "$pid" in
    ""|*[!0-9]*) return 1 ;;
  esac
  if ! kill -0 "$pid" >/dev/null 2>&1; then
    rm -f "$PID_FILE"
    return 1
  fi
  local cmd=""
  cmd="$(/bin/ps -p "$pid" -o command= 2>/dev/null || true)"
  case "$cmd" in
    *tr1000*|*"$PORT"*) ;;
    *)
      rm -f "$PID_FILE"
      return 1
      ;;
  esac
  kill "$pid" >/dev/null 2>&1 || return 1
  local step=0
  while [ "$step" -lt 25 ]; do
    if ! is_listening; then
      rm -f "$PID_FILE"
      return 0
    fi
    sleep 0.1
    step=$((step + 1))
  done
  return 1
}

need_start=0
if ! is_listening; then
  need_start=1
elif [ "$LAN" = "1" ] && ! server_is_lan; then
  # Upgrade our own Barista-spawned loopback server to LAN mode without touching external processes.
  if stop_owned_loopback_server; then
    need_start=1
  else
    printf 'Port %s already has a non-Barista loopback server; opening %s without restarting it.\n' "$PORT" "$OPEN_URL" >&2
  fi
fi

if [ "$need_start" -eq 1 ]; then
  if [ ! -x "$STUDIO_BIN" ]; then
    printf 'studio CLI not found or not executable: %s\n' "$STUDIO_BIN" >&2
    exit 1
  fi

  cmd_args=(tr1000 web --port "$PORT")
  if [ "$LAN" = "1" ]; then
    cmd_args+=(--lan --qr)
  else
    cmd_args+=(--host "$HOST")
    if [ "$QR" = "1" ]; then
      cmd_args+=(--qr)
    fi
  fi
  if [ "$DRY_RUN" = "1" ]; then
    cmd_args+=(--dry-run)
  fi

  (
    cd "$MUSIC_DIR"
    nohup "$STUDIO_BIN" "${cmd_args[@]}" >>"$LOG_FILE" 2>&1 </dev/null &
    printf '%s\n' "$!" > "$PID_FILE"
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
  "$OPEN_BIN" "$OPEN_URL"
fi
