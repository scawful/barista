#!/bin/bash
# set_mode.sh - Switch Barista profiles or WM modes
# Usage: ./set_mode.sh [profile_name] [wm_mode]

set -e

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_DIR="${BARISTA_CONFIG_DIR:-${HOME}/.config/sketchybar}"
STATE_FILE="${BARISTA_STATE_FILE:-${CONFIG_DIR}/state.json}"
STATE_BIN="${BARISTA_STATE_BIN:-${SCRIPT_DIR}/../bin/barista-state}"
if [ ! -x "$STATE_BIN" ] && [ -x "${CONFIG_DIR}/bin/barista-state" ]; then
  STATE_BIN="${CONFIG_DIR}/bin/barista-state"
fi
NO_RELOAD="${BARISTA_NO_RELOAD:-0}"

if [ ! -f "$STATE_FILE" ]; then
  echo "Error: State file not found at $STATE_FILE"
  exit 1
fi

PROFILE=${1:-}
WM_MODE=${2:-}

if [ -z "$PROFILE" ]; then
  echo "Current State:"
  cat "$STATE_FILE"
  echo ""
  echo "Usage: $0 <profile> [wm_mode]"
  echo "Profiles: minimal, cozy, personal, work"
  echo "WM Modes: auto, disabled, required"
  exit 0
fi

# Update profile and optional WM mode atomically.
if [ ! -f "$CONFIG_DIR/profiles/$PROFILE.lua" ]; then
  echo "Warning: Profile '$PROFILE' not found in $CONFIG_DIR/profiles/"
fi

# Profile switching is intentionally reversible: preserve explicit local
# overrides. Use setup_machine.sh --profile-variant work when a privacy
# boundary should clear personal task and integration state.
if [ -n "$WM_MODE" ]; then
  if [ "$WM_MODE" = "disabled" ]; then
    # Disable yabai shortcuts in disabled mode.
    patch="$(python3 -c 'import json, sys; print(json.dumps({"profile": sys.argv[1], "modes": {"window_manager": sys.argv[2]}, "toggles": {"yabai_shortcuts": False}}))' "$PROFILE" "$WM_MODE")"
  else
    patch="$(python3 -c 'import json, sys; print(json.dumps({"profile": sys.argv[1], "modes": {"window_manager": sys.argv[2]}}))' "$PROFILE" "$WM_MODE")"
  fi
  printf '%s\n' "$patch" | "$STATE_BIN" --file "$STATE_FILE" merge --stdin
  echo "Switched to profile: $PROFILE"
  echo "Window Manager mode set to: $WM_MODE"
else
  "$STATE_BIN" --file "$STATE_FILE" set --string profile -- "$PROFILE"
  echo "Switched to profile: $PROFILE"
fi

if [ -x "$CONFIG_DIR/scripts/setup_machine.sh" ]; then
  if [ "$NO_RELOAD" = "1" ]; then
    BARISTA_RELOAD_SKHD=0 "$CONFIG_DIR/scripts/setup_machine.sh" \
      --state "$STATE_FILE" --refresh-shortcuts-only --yes --no-reload >/dev/null
  else
    "$CONFIG_DIR/scripts/setup_machine.sh" \
      --state "$STATE_FILE" --refresh-shortcuts-only --yes --no-reload >/dev/null
  fi
fi

if [ "$NO_RELOAD" != "1" ]; then
  echo "Reloading SketchyBar..."
  if [ -x "$CONFIG_DIR/plugins/reload_sketchybar.sh" ]; then
    "$CONFIG_DIR/plugins/reload_sketchybar.sh"
  else
    sketchybar --reload
  fi
fi
