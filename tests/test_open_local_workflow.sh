#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RUNNER="$ROOT_DIR/scripts/open_local_workflow.sh"
TMP_DIR="$(mktemp -d)"
BIN_DIR="$TMP_DIR/bin"
LOG_FILE="$TMP_DIR/actions.log"
trap 'rm -rf "$TMP_DIR"' EXIT
mkdir -p "$BIN_DIR" "$TMP_DIR/workspace"

cat >"$BIN_DIR/osascript" <<'SH'
#!/usr/bin/env bash
printf 'osascript:%s\n' "$*" >>"${WORKFLOW_TEST_LOG:?}"
SH
cat >"$BIN_DIR/open" <<'SH'
#!/usr/bin/env bash
printf 'open:%s\n' "$*" >>"${WORKFLOW_TEST_LOG:?}"
SH
for name in antigravity claude cortex ws stop-agents; do
  cat >"$BIN_DIR/$name" <<'SH'
#!/usr/bin/env bash
printf 'tool:%s:%s\n' "$(basename "$0")" "$*" >>"${WORKFLOW_TEST_LOG:?}"
SH
  chmod +x "$BIN_DIR/$name"
done
chmod +x "$BIN_DIR/osascript" "$BIN_DIR/open"

run_workflow() {
  env \
    PATH="$BIN_DIR:/usr/bin:/bin:/usr/sbin:/sbin" \
    WORKFLOW_TEST_LOG="$LOG_FILE" \
    BARISTA_GHOSTTY_APP="$TMP_DIR/missing/Ghostty.app" \
    BARISTA_OSASCRIPT_BIN="$BIN_DIR/osascript" \
    BARISTA_OPEN_BIN="$BIN_DIR/open" \
    ANTIGRAVITY_LAUNCHER="$BIN_DIR/antigravity" \
    CLAUDE_LAUNCHER="$BIN_DIR/claude" \
    BARISTA_CORTEX_BIN="$BIN_DIR/cortex" \
    WS_LAUNCHER="$BIN_DIR/ws" \
    STOP_AGENTS_LAUNCHER="$BIN_DIR/stop-agents" \
    bash "$RUNNER" "$@"
}

run_workflow antigravity
run_workflow claude-code
run_workflow cortex
run_workflow workspace-navigator
run_workflow open-path "$TMP_DIR/workspace"
run_workflow stop-managed-agents

# A partially copied application must not hide a usable development build.
home="$TMP_DIR/Example User"
stable="$home/Applications/Scawfulbot.app"
dev="$home/src/lab/scawfulbot/apps/apple/build-macos/Build/Products/Debug/Scawfulbot.app"
mkdir -p "$stable/Contents/MacOS" "$dev/Contents/MacOS"
touch "$dev/Contents/MacOS/Scawfulbot"
chmod +x "$dev/Contents/MacOS/Scawfulbot"
if [[ ! -x /Applications/Scawfulbot.app/Contents/MacOS/Scawfulbot ]]; then
  HOME="$home" BARISTA_CODE_DIR="$home/src" run_workflow scawfulbot
  grep -Fqx "open:$dev" "$LOG_FILE"
fi
touch "$stable/Contents/MacOS/Scawfulbot"
chmod +x "$stable/Contents/MacOS/Scawfulbot"
HOME="$home" BARISTA_CODE_DIR="$home/src" run_workflow scawfulbot
grep -Fqx "open:$stable" "$LOG_FILE"

grep -Fq "$BIN_DIR/antigravity" "$LOG_FILE"
grep -Fq "$BIN_DIR/claude" "$LOG_FILE"
for _ in {1..50}; do
  grep -Fqx 'tool:cortex:' "$LOG_FILE" && break
  sleep 0.01
done
grep -Fqx 'tool:cortex:' "$LOG_FILE"
grep -Eq "$BIN_DIR/ws.*explore" "$LOG_FILE"
grep -Fqx "open:$TMP_DIR/workspace" "$LOG_FILE"
grep -Fqx 'tool:stop-agents:--managed' "$LOG_FILE"

printf 'test_open_local_workflow.sh: ok\n'
