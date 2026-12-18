#!/bin/bash
# Launch the Barista control panel (the SwiftUI app in native/BaristaControlPanel).

set -euo pipefail

CONFIG_DIR="${BARISTA_CONFIG_DIR:-${CONFIG_DIR:-$HOME/.config/sketchybar}}"
CODE_DIR="${BARISTA_CODE_DIR:-${CODE_DIR:-$HOME/src}}"
LOG_FILE="${TMPDIR:-/tmp}/barista_control_panel.log"
APP_NAME="Barista"
INSTALLED_PANEL_APP="${BARISTA_CONTROL_PANEL_APP:-$HOME/Applications/${APP_NAME}.app}"
SWIFT_PANEL_APP="${BARISTA_SWIFT_PANEL_APP:-$HOME/.cache/barista-control-panel/Barista.app}"
STATE_FILE="$CONFIG_DIR/state.json"
DOC_FALLBACK="$CONFIG_DIR/docs/guides/TUI_CONFIGURATION.md"
ORACLE_MANAGER_SCRIPT="$CONFIG_DIR/bin/open_oracle_agent_manager.sh"

CONTROL_PREF="${BARISTA_CONTROL_PANEL:-${BARISTA_CONTROL_PANEL_MODE:-}}"
CUSTOM_COMMAND="${BARISTA_CONTROL_PANEL_CMD:-}"
IMGUICLI_BIN="${BARISTA_IMGUI_BIN:-}"
RUNTIME_BACKEND="${BARISTA_RUNTIME_BACKEND:-}"
CONTROL_TAB="${BARISTA_CONTROL_TAB:-}"
OPEN_ORACLE_MANAGER=0

read_state_value() {
  local query="$1"
  if command -v jq >/dev/null 2>&1 && [[ -f "$STATE_FILE" ]]; then
    jq -r "$query" "$STATE_FILE" 2>/dev/null
  fi
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --native|--cocoa)
      CONTROL_PREF="native"
      ;;
    --imgui)
      CONTROL_PREF="imgui"
      ;;
    --tui|--cli)
      CONTROL_PREF="tui"
      ;;
    --custom)
      CONTROL_PREF="custom"
      ;;
    --command)
      shift
      CUSTOM_COMMAND="${1:-}"
      ;;
    --panel)
      ;;
    --tab)
      shift
      CONTROL_TAB="${1:-}"
      ;;
    --oracle|--oracle-manager|--oracle-agent-manager|--oam)
      OPEN_ORACLE_MANAGER=1
      ;;
  esac
  shift || true
done

if [[ -z "$CONTROL_PREF" ]]; then
  CONTROL_PREF="$(read_state_value '.control_panel.preferred // empty')"
fi
if [[ -z "$CUSTOM_COMMAND" ]]; then
  CUSTOM_COMMAND="$(read_state_value '.control_panel.command // empty')"
fi
if [[ -z "$RUNTIME_BACKEND" ]]; then
  RUNTIME_BACKEND="$(read_state_value '.modes.runtime_backend // empty')"
fi

if [[ "$CONTROL_PREF" == "null" ]]; then
  CONTROL_PREF=""
fi
if [[ "$CUSTOM_COMMAND" == "null" ]]; then
  CUSTOM_COMMAND=""
fi
if [[ "$RUNTIME_BACKEND" == "null" ]]; then
  RUNTIME_BACKEND=""
fi

if [[ -z "$CONTROL_PREF" && "$RUNTIME_BACKEND" == "lua" ]]; then
  CONTROL_PREF="tui"
fi
CONTROL_PREF="${CONTROL_PREF:-native}"

resolve_imgui_bin() {
  if [[ -n "$IMGUICLI_BIN" && -x "$IMGUICLI_BIN" ]]; then
    echo "$IMGUICLI_BIN"
    return 0
  fi
  if command -v barista_config >/dev/null 2>&1; then
    command -v barista_config
    return 0
  fi
  local candidates=(
    "$CODE_DIR/lab/barista_config/build/barista_config"
    "$CODE_DIR/barista_config/build/barista_config"
    "$HOME/.local/bin/barista_config"
  )
  for candidate in "${candidates[@]}"; do
    if [[ -x "$candidate" ]]; then
      echo "$candidate"
      return 0
    fi
  done
  return 1
}

launch_custom_panel() {
  if [[ -z "$CUSTOM_COMMAND" ]]; then
    return 1
  fi
  echo "[barista] Launching custom control panel"
  nohup bash -lc "$CUSTOM_COMMAND" >"$LOG_FILE" 2>&1 &
  disown
  return 0
}

launch_imgui_panel() {
  local bin
  bin="$(resolve_imgui_bin || true)"
  if [[ -z "$bin" ]]; then
    return 1
  fi
  echo "[barista] Launching ImGui control panel ($bin)"
  nohup "$bin" >"$LOG_FILE" 2>&1 &
  disown
  return 0
}

launch_tui_panel() {
  echo "[barista] The Python TUI has been retired; use Barista.app or bin/barista-state." >&2
  return 1
}

launch_manual_fallback() {
  echo "[barista] Falling back to manual config edit" >&2
  if command -v open >/dev/null 2>&1; then
    if [[ -f "$STATE_FILE" ]]; then
      open "$STATE_FILE" >/dev/null 2>&1 || true
    fi
    if [[ -f "$DOC_FALLBACK" ]]; then
      open "$DOC_FALLBACK" >/dev/null 2>&1 || true
    fi
  else
    echo "Edit state.json: $STATE_FILE" >&2
    echo "Docs: $DOC_FALLBACK" >&2
  fi
}

launch_oracle_manager() {
  if [[ -x "$ORACLE_MANAGER_SCRIPT" ]]; then
    if "$ORACLE_MANAGER_SCRIPT"; then
      return 0
    fi
  fi
  return 1
}

# The panel keeps one window: a second launch hands its --tab to the running
# panel and exits. Old tab ids map to its four surfaces.
launch_panel_app() {
  local app="$1"
  if [[ ! -x "$app/Contents/MacOS/Barista" ]] || ! command -v open >/dev/null 2>&1; then
    return 1
  fi
  echo "[barista] Launching control panel: $app"
  if [[ -n "$CONTROL_TAB" ]]; then
    open -na "$app" --args --tab "$CONTROL_TAB" >"$LOG_FILE" 2>&1
  else
    open -na "$app" >"$LOG_FILE" 2>&1
  fi
  return 0
}

if (( OPEN_ORACLE_MANAGER == 1 )); then
  if launch_oracle_manager; then
    exit 0
  fi
  echo "[barista] Oracle Agent Manager unavailable; falling back to Barista appearance panel" >&2
  CONTROL_TAB="appearance"
fi

if [[ "$CONTROL_PREF" == "custom" ]]; then
  if launch_custom_panel; then
    exit 0
  fi
  echo "[barista] Custom control panel command missing; falling back to native" >&2
  CONTROL_PREF="native"
fi

if [[ "$CONTROL_PREF" == "imgui" ]]; then
  if launch_imgui_panel; then
    exit 0
  fi
  echo "[barista] ImGui control panel not found; falling back to native" >&2
  CONTROL_PREF="native"
fi

if [[ "$CONTROL_PREF" == "tui" ]]; then
  if launch_tui_panel; then
    exit 0
  fi
  echo "[barista] TUI control panel unavailable" >&2
  if [[ "$RUNTIME_BACKEND" == "lua" || "${BARISTA_RESTRICTED_MODE:-0}" == "1" ]]; then
    launch_manual_fallback
    exit 1
  fi
  echo "[barista] Falling back to native control panel" >&2
  CONTROL_PREF="native"
fi

# Prefer TUI on systems without build tooling or when explicitly requested.
if [[ "${BARISTA_TUI_ONLY:-0}" == "1" || "${BARISTA_LUA_ONLY:-0}" == "1" || "${BARISTA_NO_CMAKE:-0}" == "1" ]]; then
  if launch_tui_panel; then
    exit 0
  fi
fi

# The SwiftUI panel, built by `scripts/barista_control_panel.sh bundle`, or a
# copy installed by scripts/install_control_panel_app.sh.
if launch_panel_app "$SWIFT_PANEL_APP" || launch_panel_app "$INSTALLED_PANEL_APP"; then
  exit 0
fi

echo "[barista] Control panel is not built. Build it with: scripts/barista_control_panel.sh bundle" >&2
launch_manual_fallback
exit 1
