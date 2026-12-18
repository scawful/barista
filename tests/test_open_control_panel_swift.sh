#!/bin/bash
# bin/open_control_panel.sh opens the SwiftUI panel when it is built, passes
# --tab through, falls back to an installed copy, and opens nothing when no
# panel is built. `open`, `pkill`, `pgrep`, and `osascript` are stubs, so
# nothing launches or quits.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT_DIR/bin/open_control_panel.sh"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

mkdir -p "$TMP_DIR/path" "$TMP_DIR/config" "$TMP_DIR/source" "$TMP_DIR/Barista.app/Contents/MacOS"
APP="$TMP_DIR/Barista.app"
printf '#!/bin/sh\nexit 0\n' > "$APP/Contents/MacOS/Barista"
chmod +x "$APP/Contents/MacOS/Barista"
cat > "$TMP_DIR/path/open" <<'EOF'
#!/bin/sh
printf '%s ' "$@" >> "$BARISTA_OPEN_LOG"
printf '\n' >> "$BARISTA_OPEN_LOG"
EOF
for stub in pkill pgrep osascript; do printf '#!/bin/sh\nexit 1\n' > "$TMP_DIR/path/$stub"; done
chmod +x "$TMP_DIR/path/"*

run() {
  : > "$TMP_DIR/open.log"
  env -i HOME="$TMP_DIR/home" TMPDIR="$TMP_DIR/" PATH="$TMP_DIR/path:/usr/bin:/bin" \
    BARISTA_CONFIG_DIR="$TMP_DIR/config" BARISTA_SOURCE_DIR="$TMP_DIR/source" \
    BARISTA_CONTROL_PANEL_APP="$TMP_DIR/missing/Barista.app" \
    BARISTA_SWIFT_PANEL_APP="$APP" BARISTA_OPEN_LOG="$TMP_DIR/open.log" \
    "$@" bash "$SCRIPT" ${ARGS:-} >/dev/null 2>&1 || true
}

fail() { echo "FAIL: $1"; echo "open log:"; cat "$TMP_DIR/open.log"; exit 1; }

ARGS="--tab layout" run BARISTA_CONTROL_PANEL=native
grep -qx -- "-na $APP --args --tab layout " "$TMP_DIR/open.log" || fail "tab passes through to the SwiftUI panel"

ARGS="" run BARISTA_CONTROL_PANEL=native
grep -qx -- "-na $APP " "$TMP_DIR/open.log" || fail "no tab opens the SwiftUI panel bare"

ARGS="" run BARISTA_CONTROL_PANEL=native BARISTA_SWIFT_PANEL_APP="$TMP_DIR/none/Barista.app" BARISTA_CONTROL_PANEL_APP="$APP"
grep -qx -- "-na $APP " "$TMP_DIR/open.log" || fail "an unbuilt SwiftUI panel falls back to the installed copy"

ARGS="" run BARISTA_CONTROL_PANEL=native BARISTA_SWIFT_PANEL_APP="$TMP_DIR/none/Barista.app"
if [ -s "$TMP_DIR/open.log" ]; then fail "no built panel opens nothing"; fi

echo "PASS: open_control_panel routes to the SwiftUI panel"
