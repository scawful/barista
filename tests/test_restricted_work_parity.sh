#!/usr/bin/env bash
# Linux-safe end-to-end parity test for the restricted-work onboarding flow:
#   setup_machine.sh --restricted-work -> barista-doctor.sh --onboard --offline
#   -> agent_sessions.py / widgets.agents snapshot via BARISTA_AGENT_SESSION_ROOTS
set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
REAL_HOME="${HOME:-}"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

FAKE_HOME="$TMP_DIR/home"
RUNTIME="$FAKE_HOME/.config/sketchybar"
STATE_FILE="$RUNTIME/state.json"
MACHINE_FILE="$RUNTIME/data/machine.local.json"
SKHD_FILE="$FAKE_HOME/.config/skhd/barista_shortcuts.conf"
BIN_DIR="$TMP_DIR/bin"
SKETCHYBAR_LOG="$TMP_DIR/sketchybar.log"

mkdir -p \
  "$FAKE_HOME/.config/skhd" \
  "$FAKE_HOME/Applications/Barista Files.app" \
  "$FAKE_HOME/Applications/Barista View.app" \
  "$FAKE_HOME/Applications/Crate.app" \
  "$FAKE_HOME/Applications/Prism.app" \
  "$RUNTIME/data" \
  "$RUNTIME/modules" \
  "$RUNTIME/scripts" \
  "$RUNTIME/bin" \
  "$BIN_DIR"

cp "$ROOT_DIR/data/onboard.defaults.json" "$RUNTIME/data/"
printf 'local shortcut_mode = true\n' >"$RUNTIME/modules/items_left.lua"

cat >"$RUNTIME/scripts/open_local_workflow.sh" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$RUNTIME/scripts/open_local_workflow.sh"

cat >"$RUNTIME/scripts/yabai_control.sh" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$RUNTIME/scripts/yabai_control.sh"

cat >"$BIN_DIR/sketchybar" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$@" >> "$SKETCHYBAR_LOG"
exit 0
EOF
chmod +x "$BIN_DIR/sketchybar"

if command -v jq >/dev/null 2>&1; then
  ln -sf "$(command -v jq)" "$BIN_DIR/jq"
else
  echo "FAIL: jq is required for restricted-work doctor parity checks" >&2
  exit 1
fi

# Seed personal settings and stale task shortcuts that --restricted-work must clear.
cat >"$STATE_FILE" <<'JSON'
{
  "_version": 2,
  "profile": "personal",
  "widgets": {
    "agents": true,
    "task_focus": true,
    "lmstudio": true
  },
  "integrations": {
    "oracle": {"enabled": true},
    "music": {"enabled": true},
    "journal": {"enabled": true},
    "nerv": {"enabled": true},
    "yaze": {"enabled": true},
    "halext": {"enabled": true},
    "halext_org": {"enabled": true},
    "workspace": {"enabled": true}
  },
  "menus": {
    "apple": {
      "items": {
        "barista_files": {"enabled": true},
        "barista_view": {"enabled": true},
        "crate": {"enabled": true},
        "prism": {"enabled": true}
      }
    },
    "calendar": {
      "task_provider": "syshelp",
      "task_sources": ["~/private/tasks.md"],
      "meeting_cache_file": "~/private/events.tsv",
      "syshelp_path": "/opt/private/bin/syshelp"
    }
  }
}
JSON

cat >"$SKHD_FILE" <<'SKHD'
cmd + alt - d : BARISTA_CALENDAR_TASK_SOURCES='~/private/tasks.md' '/tmp/task_focus.sh'
cmd + alt - n : BARISTA_CALENDAR_TASK_SOURCES='~/private/tasks.md' '/tmp/task_capture.sh'
# Open Barista Files - ⌘⌥E
# barista-action: open_barista_files
cmd + alt - e : '/tmp/barista_agent.sh' 'files'
# Toggle Barista / macOS Dock - ⌘⌥⇧D
# barista-action: toggle_barista_dock
cmd + alt + shift - d : '/tmp/barista_agent.sh' 'dock' 'toggle'
SKHD

# 1. Run restricted-work onboarding (Python-only, no lua/yabai/skhd/reload).
HOME="$FAKE_HOME" \
  PATH="$BIN_DIR:/usr/bin:/bin:/usr/sbin:/sbin" \
  BARISTA_CONFIG_DIR="$RUNTIME" \
  BARISTA_STATE_FILE="$STATE_FILE" \
  BARISTA_SKHD_SHORTCUTS_FILE="$SKHD_FILE" \
  BARISTA_RELOAD_SKHD=0 \
  "$ROOT_DIR/scripts/setup_machine.sh" \
    --restricted-work \
    --state "$STATE_FILE" \
    --domain example.com \
    --replace \
    --yes \
    --no-reload \
    --report >"$TMP_DIR/setup.out"

grep -Fq 'machine_profile.report.status=ok' "$TMP_DIR/setup.out"
grep -Fq 'machine_profile.report.variant=restricted-work' "$TMP_DIR/setup.out"
grep -Fq 'machine_profile.report.restricted=1' "$TMP_DIR/setup.out"

python3 - "$STATE_FILE" "$MACHINE_FILE" <<'PY'
import json
import pathlib
import sys

state_path = pathlib.Path(sys.argv[1])
machine_path = pathlib.Path(sys.argv[2])
state = json.loads(state_path.read_text(encoding="utf-8"))
machine = json.loads(machine_path.read_text(encoding="utf-8"))

assert state["profile"] == "work"
assert state["modes"]["window_manager"] == "disabled"
assert state["modes"]["runtime_backend"] == "lua"
assert state["modes"]["widget_daemon"] == "disabled"
assert state["toggles"]["yabai_shortcuts"] is False
assert state["widgets"]["agents"] is False
assert state["widgets"]["task_focus"] is False
assert "lmstudio" not in state["widgets"]
for name in ("oracle", "music", "journal", "nerv", "yaze", "halext", "halext_org", "workspace"):
    assert state["integrations"][name]["enabled"] is False
assert state["menus"]["calendar"]["task_provider"] == "files"
assert state["menus"]["calendar"]["task_sources"] == []
assert state["menus"]["calendar"]["meeting_cache_file"] == ""
assert state["menus"]["calendar"]["syshelp_path"] == ""
for item_id in ("barista_files", "barista_view", "crate", "prism", "kino"):
    assert state["menus"]["apple"]["items"][item_id]["enabled"] is False
assert state["menus"]["work"]["workspace_domain"] == "example.com"

apps = json.loads((state_path.parent / state["menus"]["work"]["apps_file"]).read_text(encoding="utf-8"))
assert len(apps) == 6
assert apps[0]["url"] == "https://mail.google.com/a/example.com/"

assert machine["profile_variant"] == "restricted-work"
assert machine["restricted"] is True
assert machine["allowed_features"]["compiled_helpers"] is False
assert machine["allowed_features"]["native_panel"] is False
assert machine["allowed_features"]["window_manager"] is False
assert machine["allowed_features"]["work_apps"] is True
PY

grep -Fq '# barista-action: open_task_focus' "$SKHD_FILE"
if grep -Fq 'private/tasks.md' "$SKHD_FILE" \
  || grep -Fq 'cmd + alt - n :' "$SKHD_FILE" \
  || grep -Fq 'barista-action: open_barista_files' "$SKHD_FILE" \
  || grep -Fq 'cmd + alt - e :' "$SKHD_FILE" \
  || grep -Fq 'barista-action: toggle_barista_dock' "$SKHD_FILE" \
  || grep -Fq 'cmd + alt + shift - d :' "$SKHD_FILE"; then
  echo "FAIL: restricted-work setup left personal task, Barista Files, or Dock shortcuts" >&2
  exit 1
fi
test ! -e "$FAKE_HOME/Library/LaunchAgents/dev.barista.agent.plist"

# 2. Verify barista-doctor --onboard --offline passes without yabai/skhd/real HOME.
HOME="$FAKE_HOME" \
  PATH="$BIN_DIR:/usr/bin:/bin:/usr/sbin:/sbin" \
  BARISTA_CONFIG_DIR="$RUNTIME" \
  BARISTA_STATE_FILE="$STATE_FILE" \
  "$ROOT_DIR/scripts/barista-doctor.sh" \
    --config-dir "$RUNTIME" \
    --state "$STATE_FILE" \
    --onboard \
    --offline \
    --report >"$TMP_DIR/doctor.out" 2>"$TMP_DIR/doctor.err"

grep -Fq 'doctor.report.status=ok' "$TMP_DIR/doctor.out"
grep -Fq 'doctor.report.fail_count=0' "$TMP_DIR/doctor.out"
grep -Fq 'doctor.report.onboard_mode=1' "$TMP_DIR/doctor.out"
grep -Fq 'doctor.report.offline_mode=1' "$TMP_DIR/doctor.out"
grep -Fq 'doctor.report.runtime_backend=lua' "$TMP_DIR/doctor.out"
grep -Fq 'doctor.report.profile_variant=restricted-work' "$TMP_DIR/doctor.out"
grep -Fq 'Runtime backend pinned to Lua-only mode' "$TMP_DIR/doctor.out"
grep -Fq 'Onboard config loaded (portable defaults only)' "$TMP_DIR/doctor.out"
grep -Fq 'Machine profile present: variant=restricted-work' "$TMP_DIR/doctor.out"

if [ -n "$REAL_HOME" ] && [[ "$TMP_DIR" != "$REAL_HOME"* ]]; then
  if grep -Fq "$REAL_HOME" "$TMP_DIR/doctor.out" "$TMP_DIR/doctor.err"; then
    echo "FAIL: barista-doctor referenced real HOME" >&2
    exit 1
  fi
fi

# 3. Verify agent_sessions.py baseline (empty isolated HOME) and opt-in widgets.agents
#    discovery using BARISTA_AGENT_SESSION_ROOTS.
BADGES_FILE="$RUNTIME/cache/agent_sessions.json"
EMPTY_SNAP="$(
  env -u BARISTA_AGENT_SESSION_ROOTS -u BARISTA_AGENTS_AGY -u BARISTA_HUB_RUNS_DIR \
    HOME="$FAKE_HOME" \
    BARISTA_AGENTS_HOME="$FAKE_HOME" \
    BARISTA_CONFIG_DIR="$RUNTIME" \
    BARISTA_AGENT_BADGES_FILE="$BADGES_FILE" \
    BARISTA_AGENTS_NO_LOCAL_PROBE=1 \
    python3 "$ROOT_DIR/scripts/agent_sessions.py" json
)"
python3 - "$EMPTY_SNAP" <<'PY'
import json
import sys

snap = json.loads(sys.argv[1])
assert snap["counts"] == {"codex": 0, "claude": 0, "cursor": 0, "agy": 0, "local": 0}, snap
assert snap["sessions"] == [], snap
PY

AGY_ROOT="$TMP_DIR/roots/work-agy"
CODEX_ROOT="$TMP_DIR/roots/work-codex"
python3 - "$STATE_FILE" "$AGY_ROOT" "$CODEX_ROOT" <<'PY'
import contextlib
import datetime as dt
import json
import pathlib
import sqlite3
import sys

state_path = pathlib.Path(sys.argv[1])
agy_root = pathlib.Path(sys.argv[2])
codex_root = pathlib.Path(sys.argv[3])

state = json.loads(state_path.read_text(encoding="utf-8"))
state.setdefault("widgets", {})["agents"] = True
state_path.write_text(json.dumps(state, indent=2) + "\n", encoding="utf-8")

now = dt.datetime.now(dt.timezone.utc)
now_iso = now.isoformat()
agy_root.mkdir(parents=True, exist_ok=True)
with contextlib.closing(sqlite3.connect(agy_root / "conversation_summaries.db")) as db:
    db.execute("""
        create table conversation_summaries (
            conversation_id text, title text, preview text, status text,
            not_fully_idle integer, last_modified_time text, workspace_uris text,
            parent_conversation_id text, nesting_depth integer, killed integer
        )
    """)
    db.executemany(
        "insert into conversation_summaries values (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
        [
            ("w-run", "Work Run", "Active", "CASCADE_RUN_STATUS_RUNNING", 1,
             now_iso, json.dumps(["file:///work/service"]), "", 0, 0),
            ("w-ask", "Work Question", "Waiting", "CASCADE_RUN_STATUS_IDLE", 1,
             now_iso, json.dumps(["file:///work/service"]), "", 0, 0),
        ],
    )
    db.commit()

transcript = agy_root / "brain" / "w-ask" / ".system_generated" / "logs" / "transcript.jsonl"
transcript.parent.mkdir(parents=True, exist_ok=True)
transcript.write_text(
    json.dumps({"type": "PLANNER_RESPONSE", "status": "DONE", "tool_calls": [
        {"name": "ask_question", "args": {"questions": [{"question": "Approve change?"}]}}
    ]}) + "\n",
    encoding="utf-8",
)

today = dt.date.today()
rollout = codex_root / f"{today:%Y}" / f"{today:%m}" / f"{today:%d}" / "rollout-work.jsonl"
rollout.parent.mkdir(parents=True, exist_ok=True)
rollout.write_text(
    json.dumps({"type": "session_meta", "payload": {"cwd": "/work/cli", "thread_source": "user"}}) + "\n",
    encoding="utf-8",
)
PY

jq -e '.widgets.agents == true' "$STATE_FILE" >/dev/null

ROOTS_SPEC="agy=$AGY_ROOT:$CODEX_ROOT"
: >"$SKETCHYBAR_LOG"
WORK_SNAP="$(
  HOME="$FAKE_HOME" \
    BARISTA_AGENTS_HOME="$FAKE_HOME" \
    BARISTA_CONFIG_DIR="$RUNTIME" \
    BARISTA_AGENT_BADGES_FILE="$BADGES_FILE" \
    BARISTA_AGENT_SESSION_ROOTS="$ROOTS_SPEC" \
    BARISTA_AGENTS_NO_LOCAL_PROBE=1 \
    BARISTA_SKETCHYBAR_BIN="$BIN_DIR/sketchybar" \
    python3 "$ROOT_DIR/scripts/agent_sessions.py" json
)"

HOME="$FAKE_HOME" \
  BARISTA_AGENTS_HOME="$FAKE_HOME" \
  BARISTA_CONFIG_DIR="$RUNTIME" \
  BARISTA_AGENT_BADGES_FILE="$BADGES_FILE" \
  BARISTA_AGENT_SESSION_ROOTS="$ROOTS_SPEC" \
  BARISTA_AGENTS_NO_LOCAL_PROBE=1 \
  BARISTA_SKETCHYBAR_BIN="$BIN_DIR/sketchybar" \
  python3 "$ROOT_DIR/scripts/agent_sessions.py" apply

python3 - "$WORK_SNAP" "$BADGES_FILE" "$SKETCHYBAR_LOG" <<'PY'
import json
import pathlib
import sys

snap = json.loads(sys.argv[1])
badges = json.loads(pathlib.Path(sys.argv[2]).read_text(encoding="utf-8"))
bar_args = pathlib.Path(sys.argv[3]).read_text(encoding="utf-8").splitlines()

assert snap["counts"] == {"codex": 1, "claude": 0, "cursor": 0, "agy": 2, "local": 0}, snap
assert snap["needs"] == {"codex": 0, "claude": 0, "cursor": 0, "agy": 1, "local": 0}, snap
assert {s["id"] for s in snap["sessions"]} == {"agy:w-run", "agy:w-ask", "codex:rollout-work"}
assert badges["needs"] == {"com.google.antigravity": 1}, badges
assert bar_args[:3] == ["--set", "agents", "label=1"], bar_args[:6]
PY

printf 'test_restricted_work_parity.sh: ok\n'
