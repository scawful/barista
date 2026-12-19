#!/bin/bash
# The normal launcher must forward every selected file, preserving spaces.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
mkdir -p "$TMP_DIR/build/release"
cat > "$TMP_DIR/build/release/barista-agent" <<'STUB'
#!/bin/bash
printf '%s\n' "$@"
STUB
chmod +x "$TMP_DIR/build/release/barista-agent"
actual="$(BARISTA_AGENT_BUILD_DIR="$TMP_DIR/build" bash "$ROOT_DIR/scripts/barista_agent.sh" view '/tmp/photo one.png' '/tmp/movie two.mov' /tmp/third.jpg)"
expected=$'view\n/tmp/photo one.png\n/tmp/movie two.mov\n/tmp/third.jpg'
[ "$actual" = "$expected" ] || { echo 'FAIL: view lost batch arguments' >&2; exit 1; }

actual_pin="$(BARISTA_AGENT_BUILD_DIR="$TMP_DIR/build" bash "$ROOT_DIR/scripts/barista_agent.sh" pin '/Applications/My App.app' '/tmp/my folder')"
expected_pin=$'pin\n/Applications/My App.app\n/tmp/my folder'
[ "$actual_pin" = "$expected_pin" ] || { echo 'FAIL: pin lost batch arguments' >&2; exit 1; }

actual_shelf="$(BARISTA_AGENT_BUILD_DIR="$TMP_DIR/build" bash "$ROOT_DIR/scripts/barista_agent.sh" shelf '/tmp/first item.txt' '/tmp/second item.png')"
expected_shelf=$'shelf\n/tmp/first item.txt\n/tmp/second item.png'
[ "$actual_shelf" = "$expected_shelf" ] || { echo 'FAIL: shelf lost batch arguments' >&2; exit 1; }

echo 'PASS: viewer, pin, and shelf launchers preserve the complete batch'
