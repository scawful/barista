#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_DIR="${CONFIG_DIR:-$HOME/.config/sketchybar}"
STATE_FILE="$CONFIG_DIR/state.json"
STATE_BIN="${BARISTA_STATE_BIN:-$SCRIPT_DIR/../bin/barista-state}"
if [ ! -x "$STATE_BIN" ] && [ -x "$CONFIG_DIR/bin/barista-state" ]; then
  STATE_BIN="$CONFIG_DIR/bin/barista-state"
fi
INTEGRATION="${1:-}"
STATE_VALUE="${2:-on}"

if [ -z "$INTEGRATION" ]; then
  echo "Usage: set_integration_enabled.sh <integration> <on|off>" >&2
  exit 1
fi

ENABLED=true
case "$STATE_VALUE" in
  on|enable|enabled|true)
    ENABLED=true
    ;;
  off|disable|disabled|false)
    ENABLED=false
    ;;
  *)
    echo "Unknown state '$STATE_VALUE'" >&2
    exit 1
    ;;
esac

"$STATE_BIN" --file "$STATE_FILE" set "integrations.$INTEGRATION.enabled" "$ENABLED"

sketchybar --trigger space_mode_refresh >/dev/null 2>&1 || true
sketchybar --reload >/dev/null 2>&1 || true
