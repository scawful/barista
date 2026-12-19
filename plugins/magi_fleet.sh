#!/usr/bin/env bash
# Read-only MAGI fleet telemetry widget for the Barista agents popup.
# Updates the `magi` / `magi.state` SketchyBar items without loading GPU weights.

set -euo pipefail

PATH="${PATH:-}:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

_d="${0%/*}"
[ -z "$_d" ] && _d="."
# shellcheck source=plugins/lib/common.sh
[ -r "${_d}/lib/common.sh" ] && . "${_d}/lib/common.sh"

ROW="${BARISTA_MAGI_ROW:-magi}"
ACTION="${1:-refresh}"
FLEET_SCRIPT="${BARISTA_MAGI_FLEET_SCRIPT:-${SCRIPTS_DIR:-${_d}/../scripts}/magi_fleet_status.py}"
SKETCHYBAR_BIN="${BARISTA_SKETCHYBAR_BIN:-${SKETCHYBAR_BIN:-}}"
[ -n "$SKETCHYBAR_BIN" ] || SKETCHYBAR_BIN="/opt/homebrew/bin/sketchybar"

set_popup_item() {
  local item="$1"
  shift
  "$SKETCHYBAR_BIN" --set "$item" "$@" >/dev/null 2>&1 || true
}

refresh_status() {
  if [ ! -r "$FLEET_SCRIPT" ]; then
    set_popup_item "$ROW" "icon.color=0xff6c7086"
    set_popup_item "${ROW}.state" "label=MAGI script missing" "icon.color=0xff6c7086"
    return 0
  fi

  local online="0"
  local bar_text="MAGI off"
  local summary="MAGI router unreachable"
  local key val
  while IFS=$'\t' read -r key val; do
    case "$key" in
      online) online="$val" ;;
      bar) bar_text="$val" ;;
      summary) summary="$val" ;;
    esac
  done < <(python3 "$FLEET_SCRIPT" --barista-fields --timeout "${BARISTA_MAGI_TIMEOUT:-2.0}" 2>/dev/null || true)

  local color="0xff6c7086"
  if [ "$online" = "1" ]; then
    if [[ "$summary" == *":"* ]]; then
      color="0xffa6e3a1"
    else
      color="0xff89b4fa"
    fi
  fi

  set_popup_item "$ROW" "icon.color=${color}"
  set_popup_item "${ROW}.state" "label=${bar_text} · ${summary}" "icon.color=${color}"
}

case "$ACTION" in
  refresh|"")
    refresh_status
    ;;
  *)
    refresh_status
    ;;
esac
