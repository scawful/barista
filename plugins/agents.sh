#!/usr/bin/env bash
# Agents widget: running Codex/Claude/Cursor/Gemini sessions and usage.
#
# Actions: refresh (default) | popup (refresh plus the Local Models submenu)

set -euo pipefail

PATH="${PATH:-}:$HOME/.lmstudio/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

_d="${0%/*}"
[ -z "$_d" ] && _d="."
# shellcheck source=plugins/lib/common.sh
[ -r "${_d}/lib/common.sh" ] && . "${_d}/lib/common.sh"

NAME="${NAME:-agents}"
SKETCHYBAR_BIN="${BARISTA_SKETCHYBAR_BIN:-${SKETCHYBAR_BIN:-}}"
[ -n "$SKETCHYBAR_BIN" ] || SKETCHYBAR_BIN="/opt/homebrew/bin/sketchybar"
export BARISTA_SKETCHYBAR_BIN="$SKETCHYBAR_BIN"
LMSTUDIO_SCRIPT="${BARISTA_LMSTUDIO_SCRIPT:-${_d}/lmstudio_model.sh}"
MAGI_FLEET_SCRIPT="${BARISTA_MAGI_PLUGIN_SCRIPT:-${_d}/magi_fleet.sh}"

case "${SENDER:-}" in
  mouse.entered)
    highlight_with_timeout "$NAME" "background.drawing=on background.color=$HIGHLIGHT" "background.drawing=off"
    exit 0
    ;;
  mouse.exited)
    clear_highlight "$NAME" "background.drawing=off"
    exit 0
    ;;
esac

BARISTA_BIN=""
for candidate in \
  "${BARISTA_AGENT_BIN:-}" \
  "$HOME/.cache/barista-agent/release/barista-agent" \
  "$HOME/.local/bin/barista-agent" \
  "${_d}/../native/BaristaAgent/.build/release/barista-agent" \
  "$(command -v barista-agent 2>/dev/null || true)"; do
  if [ -n "$candidate" ] && [ -x "$candidate" ]; then
    BARISTA_BIN="$candidate"
    break
  fi
done

# A separately verified CLI can update the one-shot session meter while an
# existing Dock and Pocket Hub stay running. A newer full build supersedes it.
sessions_cli="${XDG_CACHE_HOME:-$HOME/.cache}/barista-sessions/release/barista-agent"
if [ -z "${BARISTA_AGENT_BIN:-}" ] && [ -x "$sessions_cli" ] \
    && { [ -z "$BARISTA_BIN" ] || [ "$sessions_cli" -nt "$BARISTA_BIN" ]; }; then
  BARISTA_BIN="$sessions_cli"
fi

if [ -n "${BARISTA_AGENT_SESSIONS_SCRIPT:-}" ]; then
  "$BARISTA_AGENT_SESSIONS_SCRIPT" apply
elif [ -n "$BARISTA_BIN" ]; then
  "$BARISTA_BIN" sessions apply
else
  "${_d}/../scripts/agent_sessions.py" apply
fi
if [ "${1:-refresh}" = "popup" ]; then
  if [ -x "$LMSTUDIO_SCRIPT" ]; then
    "$LMSTUDIO_SCRIPT" refresh
  fi
  if [ -x "$MAGI_FLEET_SCRIPT" ]; then
    "$MAGI_FLEET_SCRIPT" refresh
  fi
fi
