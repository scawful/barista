#!/bin/bash
set -euo pipefail

PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/opt/homebrew/sbin:${PATH:-}"
export LC_ALL="${LC_ALL:-en_US.UTF-8}"
export LANG="${LANG:-en_US.UTF-8}"

_d="${0%/*}"
[ -z "$_d" ] && _d="."
ROOT_DIR="$(cd "$_d/.." && pwd)"
[ -r "$ROOT_DIR/plugins/lib/common.sh" ] && . "$ROOT_DIR/plugins/lib/common.sh"
if command -v resolve_scripts_dir >/dev/null 2>&1; then resolve_scripts_dir; fi

YABAI_BIN="${BARISTA_YABAI_BIN:-$(command -v yabai 2>/dev/null || true)}"
JQ_BIN="${BARISTA_JQ_BIN:-$(command -v jq 2>/dev/null || true)}"
OSASCRIPT_BIN="${BARISTA_OSASCRIPT_BIN:-$(command -v osascript 2>/dev/null || true)}"
RUNTIME_CONTEXT_SCRIPT="${BARISTA_RUNTIME_CONTEXT_SCRIPT:-$SCRIPTS_DIR/runtime_context.sh}"
MODE="full"
APP_NAME="${INFO:-}"

emit() {
  printf '%s\t%s\n' "$1" "$2"
}

usage() {
  echo "Usage: $0 [--mode full|focused-space] [--app APP_NAME]" >&2
}

while [ $# -gt 0 ]; do
  case "$1" in
    --mode)
      MODE="${2:-}"
      shift 2
      ;;
    --app)
      APP_NAME="${2:-}"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      usage
      exit 1
      ;;
  esac
done

query_runtime_context() {
  local command_name="front-app"
  local output runtime_app_name

  [ -x "$RUNTIME_CONTEXT_SCRIPT" ] || return 1
  if [ "$MODE" = "focused-space" ]; then
    command_name="focused-space"
  fi

  if ! output="$("$RUNTIME_CONTEXT_SCRIPT" "$command_name" 2>/dev/null)"; then
    output=""
  fi
  [ -n "$output" ] || return 1

  if [ -n "$APP_NAME" ]; then
    runtime_app_name="$(printf '%s\n' "$output" | awk -F'\t' '$1 == "app_name" { print $2; exit }')"
    if [ -n "$runtime_app_name" ] && [ "$(printf '%s' "$runtime_app_name" | tr '[:upper:]' '[:lower:]')" != "$(printf '%s' "$APP_NAME" | tr '[:upper:]' '[:lower:]')" ]; then
      return 1
    fi
  fi

  printf '%s\n' "$output"
  return 0
}

# Queries run in $(...) subshells, so a stall is remembered in a per-run file:
# once yabai times out, later fallbacks skip it instead of each waiting 1s.
YABAI_STALL_MARK="${TMPDIR:-/tmp}/barista-front-app-yabai-stall.$$"
trap 'rm -f "$YABAI_STALL_MARK"' EXIT

query_json() {
  local status=0
  [ -n "$YABAI_BIN" ] || return 1
  [ ! -e "$YABAI_STALL_MARK" ] || return 0
  run_with_timeout 1 "$YABAI_BIN" -m "$@" 2>/dev/null || status=$?
  case "$status" in
    124|142) : > "$YABAI_STALL_MARK" 2>/dev/null || true ;;
  esac
  return 0
}

query_spaces_json() {
  query_json query --spaces
}

query_current_space_json() {
  local spaces_json
  spaces_json="$(query_spaces_json)"
  [ -n "$spaces_json" ] || return 0
  printf '%s\n' "$spaces_json" | "$JQ_BIN" -c '
    (map(select(."has-focus" == true))[0])
    // (map(select(."is-visible" == true))[0])
    // empty
  ' 2>/dev/null || true
}

query_space_json_by_index() {
  local space_index="${1:-}"
  [ -n "$space_index" ] || return 0
  query_json query --spaces --space "$space_index"
}

query_focused_window_json() {
  query_json query --windows --window
}

query_all_windows_json() {
  query_json query --windows
}

emit_focused_space_context_from_window() {
  local focused_window_json focused_app focused_space focused_display focused_minimized requested_app

  [ -n "$YABAI_BIN" ] && [ -n "$JQ_BIN" ] || return 1
  focused_window_json="$(query_focused_window_json)"
  [ -n "$focused_window_json" ] || return 1

  focused_minimized="$(printf '%s\n' "$focused_window_json" | "$JQ_BIN" -r '."is-minimized" // false' 2>/dev/null || echo false)"
  [ "$focused_minimized" != "true" ] || return 1

  focused_app="$(printf '%s\n' "$focused_window_json" | "$JQ_BIN" -r '.app // empty' 2>/dev/null || true)"
  focused_space="$(printf '%s\n' "$focused_window_json" | "$JQ_BIN" -r '.space // empty' 2>/dev/null || true)"
  focused_display="$(printf '%s\n' "$focused_window_json" | "$JQ_BIN" -r '.display // empty' 2>/dev/null || true)"
  [ -n "$focused_app" ] || return 1
  [ -n "$focused_space" ] || return 1
  [ -n "$focused_display" ] || return 1

  requested_app="${APP_NAME:-}"
  if [ -n "$requested_app" ] && [ "$(printf '%s' "$focused_app" | tr '[:upper:]' '[:lower:]')" != "$(printf '%s' "$requested_app" | tr '[:upper:]' '[:lower:]')" ]; then
    return 1
  fi

  emit app_name "$focused_app"
  emit space_index "$focused_space"
  emit display_index "$focused_display"
  emit space_visible true
}

emit_current_visible_space_context() {
  local app_name current_space_json current_space_index current_display_index current_space_visible

  [ -n "$YABAI_BIN" ] && [ -n "$JQ_BIN" ] || return 1
  current_space_json="$(query_current_space_json)"
  [ -n "$current_space_json" ] || return 1

  current_space_index="$(printf '%s\n' "$current_space_json" | "$JQ_BIN" -r '.index // empty' 2>/dev/null || true)"
  current_display_index="$(printf '%s\n' "$current_space_json" | "$JQ_BIN" -r '.display // empty' 2>/dev/null || true)"
  current_space_visible="$(printf '%s\n' "$current_space_json" | "$JQ_BIN" -r '."is-visible" // false' 2>/dev/null || echo false)"
  [ -n "$current_space_index" ] || return 1
  [ -n "$current_display_index" ] || return 1
  [ "$current_space_visible" = "true" ] || return 1

  app_name="$(resolve_front_app_name)"
  [ -n "$app_name" ] || return 1

  emit app_name "$app_name"
  emit space_index "$current_space_index"
  emit display_index "$current_display_index"
  emit space_visible "$current_space_visible"
}

resolve_front_app_name() {
  local app_name="${APP_NAME:-}"
  local focused_window_json
  if [ -n "$app_name" ]; then
    printf '%s' "$app_name"
    return 0
  fi

  if [ -n "$YABAI_BIN" ] && [ -n "$JQ_BIN" ]; then
    focused_window_json="$(query_focused_window_json)"
    if [ -n "$focused_window_json" ]; then
      app_name="$(printf '%s\n' "$focused_window_json" | "$JQ_BIN" -r '.app // empty' 2>/dev/null || true)"
      if [ -n "$app_name" ]; then
        printf '%s' "$app_name"
        return 0
      fi
    fi
  fi

  [ -n "$OSASCRIPT_BIN" ] || return 0
  "$OSASCRIPT_BIN" -e 'tell application "System Events" to name of first process whose frontmost is true' 2>/dev/null || true
}

select_matching_window_json() {
  local app_name="${1:-}"
  local current_space="${2:-0}"
  local current_display="${3:-0}"
  local focused_window_json all_windows_json

  [ -n "$app_name" ] || return 0
  [ -n "$YABAI_BIN" ] && [ -n "$JQ_BIN" ] || return 0

  focused_window_json="$(query_focused_window_json)"
  if [ -n "$focused_window_json" ]; then
    if printf '%s\n' "$focused_window_json" | "$JQ_BIN" -e --arg app "$app_name" '
      ((((.app // "") | ascii_downcase) == ($app | ascii_downcase)) or
       ($app == "Barista Files" and .app == "barista-agent" and ((.title // "") | contains("Barista Files"))) or
       ($app == "Barista View" and .app == "barista-agent" and ((.title // "") | contains("Barista View"))))
      and (."is-minimized" // false) == false
    ' >/dev/null 2>&1; then
      printf '%s' "$focused_window_json"
      return 0
    fi
  fi

  all_windows_json="$(query_all_windows_json)"
  [ -n "$all_windows_json" ] || return 0
  printf '%s\n' "$all_windows_json" | "$JQ_BIN" -c \
    --arg app "$app_name" \
    --argjson space "$current_space" \
    --argjson display "$current_display" '
      map(select(
        ((((.app // "") | ascii_downcase) == ($app | ascii_downcase)) or
         ($app == "Barista Files" and .app == "barista-agent" and ((.title // "") | contains("Barista Files"))) or
         ($app == "Barista View" and .app == "barista-agent" and ((.title // "") | contains("Barista View"))))
        and (."is-minimized" // false) == false
      ))
      | sort_by(
          (if ."has-focus" == true then 0 else 1 end),
          (if (.space // 0) == $space then 0 else 1 end),
          (if (.display // 0) == $display then 0 else 1 end),
          (.id // 0)
        )
      | .[0] // empty
    ' 2>/dev/null || true
}

space_type_for_index() {
  local space_index="${1:-}"
  local current_space_json="${2:-}"
  local current_space_index current_space_type

  [ -n "$space_index" ] || return 0

  if [ -n "$current_space_json" ]; then
    current_space_index="$(printf '%s\n' "$current_space_json" | "$JQ_BIN" -r '.index // empty' 2>/dev/null || true)"
    if [ -n "$current_space_index" ] && [ "$current_space_index" = "$space_index" ]; then
      current_space_type="$(printf '%s\n' "$current_space_json" | "$JQ_BIN" -r '.type // empty' 2>/dev/null || true)"
      if [ -n "$current_space_type" ] && [ "$current_space_type" != "null" ]; then
        printf '%s' "$current_space_type"
        return 0
      fi
    fi
  fi

  query_space_json_by_index "$space_index" | "$JQ_BIN" -r '.type // empty' 2>/dev/null || true
}

append_space_context_label() {
  local label="${1:-}"
  local floating="${2:-false}"
  local space_type="${3:-}"

  case "$space_type" in
    float)
      printf '%s' "$label · Float Space"
      ;;
    bsp|stack)
      if [ "$floating" = "true" ]; then
        printf '%s' "$label · Managed Space"
      else
        printf '%s' "$label"
      fi
      ;;
    *)
      printf '%s' "$label"
      ;;
  esac
}

window_stack_label() {
  local window_json="${1:-}"
  local sub_layer layer

  sub_layer="$(printf '%s\n' "$window_json" | "$JQ_BIN" -r '."sub-layer" // empty' 2>/dev/null || true)"
  layer="$(printf '%s\n' "$window_json" | "$JQ_BIN" -r '.layer // "normal"' 2>/dev/null || echo normal)"

  if [ "$sub_layer" = "above" ] || [ "$layer" = "above" ]; then
    printf '%s' "Above"
    return 0
  fi

  if [ "$layer" = "below" ]; then
    printf '%s' "Below"
    return 0
  fi

  printf '%s' ""
}

build_state_label() {
  local window_json="${1:-}"
  local space_type="${2:-}"
  local floating sticky fullscreen stack_label stack_idx stack_total stack_badge="" label

  floating="$(printf '%s\n' "$window_json" | "$JQ_BIN" -r '."is-floating" // false' 2>/dev/null || echo false)"
  sticky="$(printf '%s\n' "$window_json" | "$JQ_BIN" -r '."is-sticky" // false' 2>/dev/null || echo false)"
  fullscreen="$(printf '%s\n' "$window_json" | "$JQ_BIN" -r '."has-fullscreen-zoom" // ."is-native-fullscreen" // false' 2>/dev/null || echo false)"
  stack_idx="$(printf '%s\n' "$window_json" | "$JQ_BIN" -r '."stack-index" // 0' 2>/dev/null || echo 0)"
  stack_label="$(window_stack_label "$window_json")"

  if [ "${stack_idx:-0}" -gt 0 ] 2>/dev/null; then
    local stack_ind_enabled="true"
    if [ -r "${STATE_FILE:-}" ]; then
      stack_ind_enabled="$("$JQ_BIN" -r 'if .toggles.stack_indicator == false then "false" else "true" end' "$STATE_FILE" 2>/dev/null || echo true)"
    fi
    if [ "$stack_ind_enabled" = "true" ]; then
      # Windows in one yabai stack share a frame; a bsp space can hold several stacks.
      stack_total="$(query_all_windows_json 2>/dev/null | "$JQ_BIN" -r --argjson win "$window_json" '
        [ .[] | select(.space == $win.space and ((."stack-index" // 0) > 0) and .frame == $win.frame) ] | length
      ' 2>/dev/null || echo 0)"
      if [ "${stack_total:-0}" -ge "$stack_idx" ] 2>/dev/null && [ "${stack_total:-0}" -gt 0 ] 2>/dev/null; then
        stack_badge="[${stack_idx}/${stack_total}]"
      else
        stack_badge="[#${stack_idx}]"
      fi
      emit stack_badge "$stack_badge"
    fi
  fi

  if [ "$fullscreen" = "true" ]; then
    emit state_icon "󰊓"
    label="Fullscreen"
  elif [ "$floating" = "true" ]; then
    emit state_icon "󰒄"
    label="Floating"
  elif [ -n "$stack_badge" ]; then
    emit state_icon "󰓩"
    label="Stacked $stack_badge"
  else
    emit state_icon "󰆾"
    label="Tiled"
  fi

  if [ "$sticky" = "true" ]; then
    label="$label · Sticky"
  fi

  if [ -n "$stack_label" ]; then
    label="$label · $stack_label"
  fi

  label="$(append_space_context_label "$label" "$floating" "$space_type")"
  emit state_label "$label"
}

main() {
  local app_name current_space_json current_space_index current_display_index current_space_visible
  local window_json window_space window_display window_focused window_space_type window_app
  local runtime_output

  if [ "$MODE" = "focused-space" ]; then
    if emit_focused_space_context_from_window; then
      exit 0
    fi
    if emit_current_visible_space_context; then
      exit 0
    fi
  fi

  runtime_output="$(query_runtime_context || true)"
  if [ -n "$runtime_output" ]; then
    printf '%s\n' "$runtime_output"
    exit 0
  fi

  app_name="$(resolve_front_app_name)"
  [ -n "$app_name" ] || exit 0

  current_space_json=""
  current_space_index=""
  current_display_index=""
  current_space_visible="false"
  if [ -n "$YABAI_BIN" ] && [ -n "$JQ_BIN" ]; then
    current_space_json="$(query_current_space_json)"
    if [ -n "$current_space_json" ]; then
      current_space_index="$(printf '%s\n' "$current_space_json" | "$JQ_BIN" -r '.index // empty' 2>/dev/null || true)"
      current_display_index="$(printf '%s\n' "$current_space_json" | "$JQ_BIN" -r '.display // empty' 2>/dev/null || true)"
      current_space_visible="$(printf '%s\n' "$current_space_json" | "$JQ_BIN" -r '."is-visible" // false' 2>/dev/null || echo false)"
    fi
  fi

  if [ -n "$YABAI_BIN" ] && [ -n "$JQ_BIN" ]; then
    window_json="$(select_matching_window_json "$app_name" "${current_space_index:-0}" "${current_display_index:-0}")"
  else
    window_json=""
  fi

  if [ -n "$window_json" ]; then
    window_app="$(printf '%s\n' "$window_json" | "$JQ_BIN" -r '.app // empty' 2>/dev/null || true)"
    window_title="$(printf '%s\n' "$window_json" | "$JQ_BIN" -r '.title // empty' 2>/dev/null || true)"
    if [ -n "$window_app" ] && [ "$(printf '%s' "$window_app" | tr '[:upper:]' '[:lower:]')" = "$(printf '%s' "$app_name" | tr '[:upper:]' '[:lower:]')" ]; then
      app_name="$window_app"
    fi
    if [ "$app_name" = "barista-agent" ]; then
      case "$window_title" in
        *"Barista Files"*) app_name="Barista Files" ;;
        *"Barista View"*) app_name="Barista View" ;;
      esac
    fi
    window_space="$(printf '%s\n' "$window_json" | "$JQ_BIN" -r '.space // empty' 2>/dev/null || true)"
    window_display="$(printf '%s\n' "$window_json" | "$JQ_BIN" -r '.display // empty' 2>/dev/null || true)"
    window_focused="$(printf '%s\n' "$window_json" | "$JQ_BIN" -r '."has-focus" // false' 2>/dev/null || echo false)"
    window_space_type="$(space_type_for_index "${window_space:-${current_space_index:-}}" "$current_space_json")"

    if [ -z "$current_space_index" ] && [ -n "$window_space" ]; then
      current_space_index="$window_space"
    fi
    if [ -z "$current_display_index" ] && [ -n "$window_display" ]; then
      current_display_index="$window_display"
    fi
    if [ "${current_space_visible:-false}" != "true" ] && [ "$window_focused" = "true" ]; then
      current_space_visible="true"
    fi
  fi

  emit app_name "$app_name"
  emit space_index "${current_space_index:-}"
  emit display_index "${current_display_index:-}"
  emit space_visible "${current_space_visible:-false}"

  if [ "$MODE" = "focused-space" ]; then
    exit 0
  fi

  if [ -n "$window_json" ]; then
    emit window_available "true"
    emit window_id "$(printf '%s\n' "$window_json" | "$JQ_BIN" -r '.id // empty' 2>/dev/null || true)"
    emit window_space_type "$window_space_type"
    build_state_label "$window_json" "$window_space_type"
    emit location_label "Space ${window_space:-${current_space_index:-?}} · Display ${window_display:-${current_display_index:-?}}"
    exit 0
  fi

  emit window_available "false"
  emit window_id ""
  emit window_space_type ""
  emit state_icon "󰋽"
  emit state_label "No managed window"
  emit location_label "Space ${current_space_index:-?} · Display ${current_display_index:-?}"
}

main "$@"
