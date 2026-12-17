#!/usr/bin/env bash
# AFS approvals badge.
#
# Shows how many agent-gate requests are waiting for a human decision, read
# through `afs approvals list --json` (via bin/afs-approvals-review --json,
# which also expires stale requests). Hidden while nothing is pending, so
# the badge itself is the notification. The popup lists the oldest rows;
# clicking one opens a terminal with bin/afs-approvals-review, because the
# decision must be typed on a real tty (`afs approvals approve` re-asks for the
# agent:action token). Nothing here approves anything by itself.
#
# Actions:  refresh (default) | review [request_id] | list
# Test seams (env): AFS_APPROVALS_FILE, BARISTA_SKETCHYBAR_BIN,
#   BARISTA_GHOSTTY_APP, BARISTA_AFS_REVIEWER, BARISTA_AFS_APPROVALS_ROWS

set -euo pipefail

PATH="${PATH:-}:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

_d="${0%/*}"
[ -z "$_d" ] && _d="."
[ -r "${_d}/lib/common.sh" ] && . "${_d}/lib/common.sh"

NAME="${NAME:-afs_approvals}"
ACTION="${1:-refresh}"
REQUEST_ID="${2:-}"
REVIEWER="${BARISTA_AFS_REVIEWER:-${_d}/../bin/afs-approvals-review}"
MAX_ROWS="${BARISTA_AFS_APPROVALS_ROWS:-5}"
case "$MAX_ROWS" in ''|*[!0-9]*) MAX_ROWS=5 ;; esac
CACHE_FILE="${BARISTA_AFS_APPROVALS_CACHE:-${CONFIG_DIR:-$HOME/.config/sketchybar}/cache/afs_approvals.state}"
SKETCHYBAR_BIN="${BARISTA_SKETCHYBAR_BIN:-${SKETCHYBAR_BIN:-}}"
[ -n "$SKETCHYBAR_BIN" ] || SKETCHYBAR_BIN="/opt/homebrew/bin/sketchybar"

ICON="${BARISTA_AFS_APPROVALS_ICON:-󰡁}"
COLOR_PENDING="${BARISTA_AFS_APPROVALS_COLOR:-0xfff9e2af}"
COLOR_TEXT="0xffcdd6f4"
COLOR_MUTED="0xff6c7086"

sb_set() {
  "$SKETCHYBAR_BIN" --set "$@" >/dev/null 2>&1 || true
}

# Pending requests as a compact JSON array, oldest first. The reviewer runs
# `afs approvals list --json` (honoring AFS_APPROVALS_FILE); any failure or
# non-array output reads as nothing pending.
pending_json() {
  local rows
  if ! command -v jq >/dev/null 2>&1 || ! rows="$("$REVIEWER" --json 2>/dev/null)"; then
    printf '[]'
    return 0
  fi
  printf '%s' "$rows" | jq -c 'if type == "array" then . else [] end' 2>/dev/null || printf '[]'
}

shell_quote() {
  printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
}

review_command() {
  local rid="${1:-}"
  local cmd
  cmd="$(shell_quote "$REVIEWER")"
  [ -n "$rid" ] && cmd="$cmd --request-id $(shell_quote "$rid")"
  printf '%s' "$cmd"
}

open_terminal() {
  local cmd="$1"
  local ghostty="${BARISTA_GHOSTTY_APP:-/Applications/Ghostty.app}"
  if [ -d "$ghostty" ]; then
    open -na "$ghostty" --args -e /bin/zsh -lc "$cmd" >/dev/null 2>&1 || true
    return 0
  fi
  # AppleScript string literal: JSON escaping is a superset of what it needs.
  local quoted
  quoted="$(printf '%s' "$cmd" | jq -Rs . 2>/dev/null || printf '"%s"' "$cmd")"
  osascript -e "tell application \"Terminal\" to activate" \
            -e "tell application \"Terminal\" to do script $quoted" >/dev/null 2>&1 || true
}

refresh_status() {
  local raw="[]"
  local has_jq=0
  if command -v jq >/dev/null 2>&1; then
    has_jq=1
    raw="$("$REVIEWER" --json 2>/dev/null || printf '[]')"
  fi
  [ -n "$raw" ] || raw="[]"

  local fields=() field
  if [ "$has_jq" -eq 1 ]; then
    while IFS= read -r -d '' field; do
      fields+=("$field")
    done < <(
      printf '%s' "$raw" | jq -rj --argjson max "$MAX_ROWS" '
        (if type == "array" then . else [] end) as $items
        | ($items | length | tostring), "\u0000",
          ((($items[0].timestamp // "") | tostring)[0:10]), "\u0000",
          (
            $items[0:$max][]
            | ((.request_id // "") | tostring), "\u0000",
              ((.agent // "?") | tostring), "\u0000",
              ((.action // "?") | tostring), "\u0000",
              (((.detail // "") | tostring)[0:44]), "\u0000"
          )
      ' 2>/dev/null || printf '0\0\0'
    )
  fi

  local count="${fields[0]:-0}"
  case "$count" in ''|*[!0-9]*) count=0 ;; esac
  local oldest="${fields[1]:-}"
  local args=()
  local i=1

  if [ "$count" -eq 0 ]; then
    args=(
      "$NAME" drawing=off popup.drawing=off label=""
      --set "${NAME}.summary" label="Nothing pending" icon.color="$COLOR_MUTED"
    )
    while [ "$i" -le "$MAX_ROWS" ]; do
      args+=(--set "${NAME}.row.${i}" drawing=off)
      i=$((i + 1))
    done
  else
    local self_quoted
    self_quoted="$(shell_quote "$0")"
    args=(
      "$NAME" drawing=on icon="$ICON" icon.color="$COLOR_PENDING"
      label="$count" label.color="$COLOR_TEXT"
      --set "${NAME}.summary"
      label="$count pending · oldest $oldest" icon.color="$COLOR_PENDING"
    )
    while [ "$i" -le "$MAX_ROWS" ]; do
      local base=$((2 + (i - 1) * 4))
      if [ "$i" -le "$count" ] && [ $((base + 3)) -lt "${#fields[@]}" ]; then
        local rid="${fields[$base]}"
        local agent="${fields[$((base + 1))]}"
        local action="${fields[$((base + 2))]}"
        local detail="${fields[$((base + 3))]}"
        local label="$agent · $action"
        [ -n "$detail" ] && label="$label — $detail"
        args+=(
          --set "${NAME}.row.${i}" drawing=on label="$label"
          click_script="$self_quoted review $(shell_quote "$rid")"
          icon.color="$COLOR_PENDING"
        )
      else
        args+=(--set "${NAME}.row.${i}" drawing=off)
      fi
      i=$((i + 1))
    done
  fi

  local signature
  signature="$(printf '%s\037' "${args[@]}")"
  if [ "${SENDER:-}" = "routine" ] && [ -f "$CACHE_FILE" ] && [ ! -L "$CACHE_FILE" ] && [ -r "$CACHE_FILE" ]; then
    local cached=""
    IFS= read -r -d '' cached < "$CACHE_FILE" || true
    if [ "$cached" = "$signature" ]; then
      return 0
    fi
  fi

  sb_set "${args[@]}"
  if mkdir -p "$(dirname "$CACHE_FILE")" 2>/dev/null; then
    printf '%s' "$signature" > "$CACHE_FILE" 2>/dev/null || true
  fi
}

case "${SENDER:-}" in
  mouse.entered)
    if type highlight_with_timeout >/dev/null 2>&1; then
      highlight_with_timeout "$NAME" "background.drawing=on background.color=$HIGHLIGHT" "background.drawing=off"
    fi
    exit 0
    ;;
  mouse.exited)
    if type clear_highlight >/dev/null 2>&1; then
      clear_highlight "$NAME" "background.drawing=off"
    fi
    exit 0
    ;;
  mouse.exited.global)
    sb_set "$NAME" popup.drawing=off
    if type clear_highlight >/dev/null 2>&1; then
      clear_highlight "$NAME" "background.drawing=off"
    fi
    exit 0
    ;;
esac

case "$ACTION" in
  refresh|"")
    refresh_status
    ;;
  review)
    sb_set "$NAME" popup.drawing=off
    open_terminal "$(review_command "$REQUEST_ID")"
    ;;
  list)
    pending_json
    printf '\n'
    ;;
  *)
    refresh_status
    ;;
esac
