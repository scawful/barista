#!/usr/bin/env bash
# Barista ambient pill for active yabai-wm agent sandboxes + live computer-use activity.
# Hidden (drawing=off) when idle; updated instantaneously via `agent_sandbox_update`.
# Compatible with macOS /bin/bash (3.2) and launchd minimal PATH.
set -euo pipefail

export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:${PATH:-}"

SKETCHYBAR_BIN="${BARISTA_SKETCHYBAR_BIN:-${SKETCHYBAR_BIN:-$(command -v sketchybar || true)}}"
CONFIG_DIR="${BARISTA_CONFIG_DIR:-$HOME/.config/sketchybar}"
YABAI_CONTROL="${CONFIG_DIR}/scripts/yabai_control.sh"
STATE_DIR="${YAYA_STATE_DIR:-${YABAI_AGENT_STATE_DIR:-$HOME/.local/state/yaya}}"
LEASES_FILE="${STATE_DIR}/leases.json"
ACTIVITY_FILE="${STATE_DIR}/activity.json"
MAX_ROWS=4

[[ -n "$SKETCHYBAR_BIN" ]] || exit 0

MODE="${1:-update}"
JQ_BIN="${BARISTA_JQ_BIN:-$(command -v jq || true)}"
NOW="$(date +%s)"

if [[ "$MODE" == "peek" ]]; then
  [[ -n "${2:-}" && -n "$JQ_BIN" ]] || exit 1
  index="$("$HOME/bin/yaya" sandbox list | "$JQ_BIN" -er --arg id "$2" '
    .[] | select(.lease_id == $id and .stale == false) | .live_space_index')"
  [[ "$index" =~ ^[1-9][0-9]*$ ]] || exit 1
  "$YABAI_CONTROL" space-focus "$index"
  exit 0
fi

# Check live computer-use activity (e.g. "launching TextEdit" or "Safari · AXPress")
ACT_LABEL=""
ACT_COLOR="0xFFFAB387" # Catppuccin Peach
if [[ -s "$ACTIVITY_FILE" && -n "$JQ_BIN" ]]; then
  ACT_EXP="$("$JQ_BIN" -r '.expires_at // 0 | floor' "$ACTIVITY_FILE" 2>/dev/null || echo 0)"
  if (( ACT_EXP >= NOW )); then
    ACT_LABEL="$("$JQ_BIN" -r '.label // empty' "$ACTIVITY_FILE" 2>/dev/null || true)"
    ACT_CNAME="$("$JQ_BIN" -r '.color // "peach"' "$ACTIVITY_FILE" 2>/dev/null || echo peach)"
    case "$ACT_CNAME" in
      green) ACT_COLOR="0xFFA6E3A1" ;;
      blue)  ACT_COLOR="0xFF89B4FA" ;;
      red)   ACT_COLOR="0xFFF38BA8" ;;
      *)     ACT_COLOR="0xFFFAB387" ;;
    esac
  fi
fi

COUNT=0
if [[ -s "$LEASES_FILE" && -n "$JQ_BIN" ]]; then
  RAW="$(tr -d '[:space:]' < "$LEASES_FILE" 2>/dev/null || true)"
  if [[ -n "$RAW" && "$RAW" != "{}" ]]; then
    COUNT="$("$JQ_BIN" -r --argjson now "$NOW" '[to_entries[] | select((.value.expires_at // ($now + 1)) >= $now)] | length' "$LEASES_FILE" 2>/dev/null || echo 0)"
  fi
fi

if (( COUNT == 0 )) && [[ -z "$ACT_LABEL" ]]; then
  "$SKETCHYBAR_BIN" --set agent_sandbox drawing=off >/dev/null 2>&1 || true
  exit 0
fi

if [[ -n "$ACT_LABEL" ]]; then
  if (( COUNT > 0 )); then
    PILL_LABEL="${COUNT} · ${ACT_LABEL}"
  else
    PILL_LABEL="${ACT_LABEL}"
  fi
  "$SKETCHYBAR_BIN" --set agent_sandbox drawing=on label="$PILL_LABEL" icon.color="$ACT_COLOR" label.color="$ACT_COLOR" >/dev/null 2>&1 || true
else
  "$SKETCHYBAR_BIN" --set agent_sandbox drawing=on label="$COUNT" icon.color="0xFFFAB387" label.color="0xFFFAB387" >/dev/null 2>&1 || true
fi

if [[ "$MODE" != "popup" ]]; then
  exit 0
fi

ARGS=()
row=1
if (( COUNT > 0 )); then
  while IFS=$'\t' read -r lease_id owner sp_idx layout; do
    [[ -n "${lease_id:-}" ]] || continue
    (( row <= MAX_ROWS )) || break
    label="${owner} · sp#${sp_idx} (${layout})"
    [[ "$lease_id" =~ ^[a-zA-Z0-9_.-]+$ ]] || continue
    click_cmd="'${CONFIG_DIR}/plugins/agent_sandbox.sh' peek '${lease_id}'; '${SKETCHYBAR_BIN}' --set agent_sandbox popup.drawing=off"
    ARGS+=(
      --set "agent_sandbox.lease.${row}"
      drawing=on
      icon="󰍹"
      label="$label"
      click_script="$click_cmd"
    )
    row=$((row + 1))
  done < <("$JQ_BIN" -r --argjson now "$NOW" '
    to_entries
    | map(select((.value.expires_at // ($now + 1)) >= $now))
    | sort_by(.value.space_index)
    | .[:4]
    | .[]
    | "\(.key)\t\(.value.owner // "agent")\t\(.value.space_index // 0)\t\(.value.layout // "float")"
  ' "$LEASES_FILE" 2>/dev/null || true)
fi

while (( row <= MAX_ROWS )); do
  ARGS+=(--set "agent_sandbox.lease.${row}" drawing=off)
  row=$((row + 1))
done

if (( ${#ARGS[@]} > 0 )); then
  "$SKETCHYBAR_BIN" "${ARGS[@]}" >/dev/null 2>&1 || true
fi
