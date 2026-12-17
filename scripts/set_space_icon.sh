#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_DIR="${BARISTA_CONFIG_DIR:-$HOME/.config/sketchybar}"
STATE_FILE="$CONFIG_DIR/state.json"
STATE_BIN="${BARISTA_STATE_BIN:-$SCRIPT_DIR/../bin/barista-state}"
if [[ ! -x "$STATE_BIN" && -x "$CONFIG_DIR/bin/barista-state" ]]; then
  STATE_BIN="$CONFIG_DIR/bin/barista-state"
fi

usage() {
  echo "Usage: set_space_icon.sh <space> <glyph|none>" >&2
}

space="${1:-}"
glyph="${2:-}"

if [[ -z "$space" || -z "$glyph" ]]; then
  usage
  exit 1
fi

case "$glyph" in
  [Nn][Oo][Nn][Ee]|[Nn][Uu][Ll][Ll]|"")
    "$STATE_BIN" --file "$STATE_FILE" delete "space_icons.$space"
    ;;
  *)
    "$STATE_BIN" --file "$STATE_FILE" set --string "space_icons.$space" -- "$glyph"
    ;;
esac

if command -v sketchybar >/dev/null 2>&1; then
  sketchybar --trigger space_mode_refresh >/dev/null 2>&1 || true
fi
