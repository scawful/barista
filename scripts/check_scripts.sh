#!/usr/bin/env bash
set -euo pipefail

unset BARISTA_CONFIG_DIR BARISTA_STATE_FILE BARISTA_SCRIPTS_DIR

python_bin="${BARISTA_PYTHON:-$(command -v python3)}"
PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/opt/homebrew/sbin:${PATH:-}"

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
CI_MODE=0

usage() {
  cat <<EOF
Usage: $0 [--ci]

Checks:
  - Shell syntax (bash -n)
  - Perl helper syntax
  - shellcheck (if available, required with --ci)
  - shfmt formatting report (strict with BARISTA_SHFMT_STRICT=1)
  - focused Lua runtime-backend and startup checks
  - Python TUI configuration and widget regression tests
  - smoke checks for setup/update scripts
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --ci)
      CI_MODE=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage
      exit 1
      ;;
  esac
done

cd "$REPO_ROOT"

# Refuse before any suites write fixtures. Recheck at Swift dispatch too.
if [ "$(uname -s)" = "Darwin" ] && command -v swift >/dev/null 2>&1; then
  "$python_bin" -ISB scripts/check_barista_agent.py --check
fi

if command -v rg >/dev/null 2>&1; then
  mapfile -t shell_files < <(rg --files -g 'scripts/**' -g 'plugins/**' -g 'bin/**' | while read -r f; do
    [ -f "$f" ] || continue
    head -n 1 "$f" | grep -Eq '^#!.*[/[:space:]](bash|zsh|sh)([[:space:]]|$)' && echo "$f"
  done | sort)
else
  mapfile -t shell_files < <(find scripts plugins bin -type f | while read -r f; do
    head -n 1 "$f" | grep -Eq '^#!.*[/[:space:]](bash|zsh|sh)([[:space:]]|$)' && echo "$f"
  done | sort)
fi

if [ "${#shell_files[@]}" -eq 0 ]; then
  echo "No shell files found."
  exit 0
fi

echo "[check] bash -n syntax"
for f in "${shell_files[@]}"; do
  bash -n "$f"
done
/usr/bin/perl -c scripts/popup_switch_protocol_probe.pl >/dev/null

lint_candidates=(
  scripts/setup_machine.sh
  scripts/bootstrap_machine.sh
  scripts/install.sh
  scripts/set_mode.sh
  scripts/configure_restricted_work_barista.sh
  scripts/detect_capabilities.sh
  scripts/barista-fonts.sh
  scripts/barista-debug.sh
  scripts/barista-doctor.sh
  scripts/work_mac_sync.sh
  scripts/update_work_mac.sh
  scripts/check_scripts.sh
  scripts/install_missing_fonts_and_panel.sh
  scripts/install-tui.sh
  scripts/configure_work_google_apps.sh
  scripts/task_action.sh
  scripts/task_capture.sh
  scripts/task_focus.sh
  plugins/calendar.sh
  plugins/battery.sh
  plugins/agents.sh
  bin/open_control_panel.sh
  bin/barista-debug
)

lint_files=()
for f in "${lint_candidates[@]}"; do
  [ -f "$f" ] && lint_files+=("$f")
done

if command -v shellcheck >/dev/null 2>&1; then
  echo "[check] shellcheck"
  shellcheck -x -e SC2016 "${lint_files[@]}"
else
  if [ "$CI_MODE" -eq 1 ]; then
    echo "shellcheck is required in CI mode." >&2
    exit 1
  fi
  echo "[warn] shellcheck not installed; skipping"
fi

if command -v shfmt >/dev/null 2>&1; then
  echo "[check] shfmt"
  if ! shfmt -d "${lint_files[@]}" >/dev/null; then
    if [ "${BARISTA_SHFMT_STRICT:-0}" = "1" ]; then
      echo "shfmt found formatting drift." >&2
      shfmt -d "${lint_files[@]}" >&2
      exit 1
    fi
    echo "[warn] shfmt found legacy formatting drift; set BARISTA_SHFMT_STRICT=1 to enforce"
  fi
else
  if [ "$CI_MODE" -eq 1 ]; then
    echo "shfmt is required in CI mode." >&2
    exit 1
  fi
  echo "[warn] shfmt not installed; skipping"
fi

echo "[check] smoke tests"
if command -v lua >/dev/null 2>&1; then
  lua tests/run_tests.lua tests/test_binary_resolver.lua tests/test_runtime_startup.lua >/dev/null
elif [ "$CI_MODE" -eq 1 ]; then
  echo "lua is required in CI mode." >&2
  exit 1
else
  echo "[warn] lua not installed; skipping focused Lua checks"
fi
./scripts/setup_machine.sh --help >/dev/null
./scripts/barista-fonts.sh --help >/dev/null
./scripts/barista-debug.sh --help >/dev/null
tmp_state="$(mktemp)"
printf '{}' > "$tmp_state"
./scripts/setup_machine.sh --state "$tmp_state" --skip-fonts --skip-panel --work-apps --replace --dry-run --yes --no-reload >/dev/null
./scripts/setup_machine.sh --state "$tmp_state" --restricted-work --domain example.com --dry-run --yes --no-reload >/dev/null
./scripts/setup_machine.sh --state "$tmp_state" --profile-variant cozy --skip-fonts --skip-panel --dry-run --yes --no-reload >/dev/null
"$python_bin" -m py_compile scripts/restricted_config.py
"$python_bin" -m py_compile scripts/machine_profile.py
"$python_bin" -m py_compile scripts/focus_session.py
"$python_bin" scripts/machine_profile.py capabilities --format env >/dev/null
"$python_bin" tests/test_focus_session.py >/dev/null
"$python_bin" tests/test_task_snapshot.py >/dev/null
tui_python="$python_bin"
if [ -z "${BARISTA_PYTHON:-}" ] && [ -x .venv/bin/python ]; then
  tui_python=.venv/bin/python
fi
if "$tui_python" -c 'import pydantic, textual' 2>/dev/null; then
  "$tui_python" tests/test_tui_config.py >/dev/null
  "$tui_python" tests/test_tui_forward_compat.py >/dev/null
  "$tui_python" tests/test_tui_widgets.py >/dev/null
else
  echo "[warn] TUI dependencies missing for $tui_python; skipping TUI tests (scripts/install-tui.sh --venv)"
fi
bash tests/test_task_actions.sh >/dev/null
bash tests/test_task_focus.sh >/dev/null
"$python_bin" tests/test_agent_sessions.py >/dev/null
"$python_bin" tests/test_barista_state.py >/dev/null
"$python_bin" tests/test_dock_oracle.py >/dev/null
"$python_bin" tests/test_dock_studio.py >/dev/null
bash tests/test_afs_approvals.sh >/dev/null
"$python_bin" tests/test_afs_approvals_review.py >/dev/null
bash tests/test_calendar_tasks.sh >/dev/null
bash tests/test_generate_shortcuts.sh >/dev/null
bash tests/test_install_skhd.sh >/dev/null
bash tests/test_open_local_workflow.sh >/dev/null
bash tests/test_open_control_panel_swift.sh >/dev/null
"$python_bin" tests/test_agent_hub.py >/dev/null
bash tests/test_onboard_portable.sh >/dev/null
bash tests/test_yabai_control_shortcuts.sh >/dev/null
bash tests/test_set_space_mode.sh >/dev/null
bash tests/test_yabai_control_app_defaults.sh >/dev/null
bash tests/test_yabai_control_app_levels.sh >/dev/null
bash tests/test_yabai_control_window_rules.sh >/dev/null
bash tests/test_yabai_control_rules_audit.sh >/dev/null
bash tests/test_control_center_plugin.sh >/dev/null
bash tests/test_space_menu_action.sh >/dev/null
bash tests/test_front_app_plugin.sh >/dev/null
bash tests/test_window_menu_action.sh >/dev/null
bash tests/test_common_state_parsing.sh >/dev/null
bash tests/test_launch_agent_manager.sh >/dev/null
bash tests/test_barista_agent_dock.sh >/dev/null
bash tests/test_barista_launch.sh >/dev/null
bash tests/test_display_density.sh >/dev/null
bash tests/test_toggle_shortcuts.sh >/dev/null
bash tests/test_shortcut_menu_action.sh >/dev/null
"$python_bin" tests/test_yabai_restore.py >/dev/null
bash tests/test_yabai_control_doctor.sh >/dev/null
bash tests/test_yabai_control_actions.sh >/dev/null
bash tests/test_yabai_startup.sh >/dev/null
bash tests/test_menu_action.sh >/dev/null
bash tests/test_popup_anchor.sh >/dev/null
bash tests/test_popup_hover.sh >/dev/null
bash tests/test_hover_serialization.sh >/dev/null
bash tests/test_popup_click.sh >/dev/null
bash tests/test_popup_manager.sh >/dev/null
bash tests/test_perf_clock.sh >/dev/null
bash tests/test_file_lock.sh >/dev/null
bash tests/test_runtime_backend_marker.sh >/dev/null
bash tests/test_simple_spaces_full_rebuild.sh >/dev/null
bash tests/test_simple_spaces_incremental.sh >/dev/null
bash tests/test_simple_spaces_multidisplay_creator.sh >/dev/null
bash tests/test_space_creator_hover.sh >/dev/null
bash tests/test_space_hover_timeout.sh >/dev/null
bash tests/test_space_action_click.sh >/dev/null
bash tests/test_barista_stats.sh >/dev/null
bash tests/test_barista_workflow.sh >/dev/null
bash tests/test_refresh_spaces.sh >/dev/null
bash tests/test_refresh_spaces_coalescing.sh >/dev/null
bash tests/test_mission_control_guard.sh >/dev/null
bash tests/test_sketchybar_wrapper.sh >/dev/null
bash tests/test_space_visuals.sh >/dev/null
bash tests/test_space_visual_helper.sh >/dev/null
bash tests/test_reload_sketchybar.sh >/dev/null
bash tests/test_runtime_context_daemon_exec.sh >/dev/null
bash tests/test_runtime_context_media_efficiency.sh >/dev/null
bash tests/test_runtime_context_helper_publication.sh >/dev/null
bash tests/test_runtime_context_helper_subprocess.sh >/dev/null
bash tests/test_battery.sh >/dev/null
bash tests/test_volume_plugin.sh >/dev/null
bash tests/test_volume_popup_helper.sh >/dev/null
bash tests/test_system_info_memory.sh >/dev/null
if [ "$(uname -s)" = "Darwin" ] \
  && [ -f tests/test_system_info_widget.sh ] \
  && [ -f helpers/system_info_widget.c ] \
  && command -v clang >/dev/null 2>&1; then
  bash tests/test_system_info_widget.sh >/dev/null
fi
if [ "$(uname -s)" = "Darwin" ] && command -v swift >/dev/null 2>&1; then
  "$python_bin" -ISB scripts/check_barista_agent.py --all
fi
bash tests/test_restricted_config.sh >/dev/null
bash tests/test_setup_machine_work_apps.sh >/dev/null
bash tests/test_setup_machine_shortcuts.sh >/dev/null
bash tests/test_state_migration.sh >/dev/null
bash tests/test_work_profile_entrypoints.sh >/dev/null
bash tests/test_restricted_work_parity.sh >/dev/null
bash tests/test_portable_bootstrap.sh >/dev/null
rm -f "$tmp_state" >/dev/null 2>&1 || true
./scripts/barista-doctor.sh --help >/dev/null
./scripts/install-tui.sh --check >/dev/null || true
./scripts/work_mac_sync.sh --help >/dev/null
./scripts/update_work_mac.sh --help >/dev/null
./bin/barista-update --help >/dev/null
./bin/barista-debug --help >/dev/null

font_tmp="$(mktemp -d)"
font_state="$(mktemp)"
mkdir -p "$font_tmp/fonts"
touch "$font_tmp/fonts/HackNerdFont-Regular.ttf" "$font_tmp/fonts/SourceCodePro-Regular.ttf" "$font_tmp/fonts/SFMono-Regular.otf"
printf '{"appearance":{"font_icon":"Missing Nerd Font"}}' > "$font_state"
BARISTA_FONT_DIRS="$font_tmp/fonts" ./scripts/barista-fonts.sh --state "$font_state" --apply-state --report >/dev/null
jq -e '.appearance.font_icon == "Hack Nerd Font" and .appearance.font_text == "Source Code Pro" and .appearance.font_numbers == "SF Mono"' "$font_state" >/dev/null
rm -rf "$font_tmp" "$font_state" >/dev/null 2>&1 || true

echo "[ok] script checks passed"
