#!/usr/bin/env bash
# Build, bundle, test, and open the SwiftUI Barista control panel
# (native/BaristaControlPanel). Everything builds outside the repo.
#
#   scripts/barista_control_panel.sh build          release build
#   scripts/barista_control_panel.sh bundle         build + Barista.app
#   scripts/barista_control_panel.sh open [--tab X] bundle + open (one instance)
#   scripts/barista_control_panel.sh test           swift test
#   scripts/barista_control_panel.sh snapshot [DIR] render each surface offscreen to PNGs
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PACKAGE="$ROOT/native/BaristaControlPanel"
BUILD_DIR="${BARISTA_PANEL_BUILD_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/barista-control-panel}"
TEST_DIR="${BARISTA_PANEL_TEST_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/barista-control-panel-tests}"
BINARY="$BUILD_DIR/release/barista-control-panel"
APP="${BARISTA_PANEL_APP:-$BUILD_DIR/Barista.app}"
BUNDLE_ID="dev.barista.panel"
# open_control_panel.sh looks for Contents/MacOS/Barista and pkill -x Barista.
EXECUTABLE="Barista"

build() {
  swift build -c release --package-path "$PACKAGE" --scratch-path "$BUILD_DIR"
}

# Same identity rule as scripts/barista_agent.sh: BARISTA_AGENT_SIGN_IDENTITY,
# else the keychain's first Apple Development identity, else ad-hoc.
sign_identity() {
  local identity="${BARISTA_AGENT_SIGN_IDENTITY:-}"
  if [ -z "$identity" ]; then
    identity="$(security find-identity -v -p codesigning 2>/dev/null \
      | awk '/"Apple Development: /{print $2; exit}')"
  fi
  printf '%s' "${identity:--}"
}

# The icon is drawn by Tools/MakeIcon.swift; redrawn only when the script changes.
icon() {
  local icns="$BUILD_DIR/Barista.icns" script="$PACKAGE/Tools/MakeIcon.swift"
  if [ ! -f "$icns" ] || [ "$script" -nt "$icns" ]; then
    local work
    work="$(mktemp -d)"
    swift "$script" "$work/Barista.iconset" >/dev/null
    iconutil -c icns "$work/Barista.iconset" -o "$icns"
    rm -rf "$work"
  fi
  printf '%s' "$icns"
}

bundle() {
  build
  local icns version
  icns="$(icon)"
  version="$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo dev)"
  rm -rf "$APP"
  mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
  cp "$BINARY" "$APP/Contents/MacOS/$EXECUTABLE"
  cp "$icns" "$APP/Contents/Resources/Barista.icns"
  cat >"$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Barista</string>
  <key>CFBundleDisplayName</key><string>Barista</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>$EXECUTABLE</string>
  <key>CFBundleIconFile</key><string>Barista</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>2.0</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticTermination</key><false/>
</dict>
</plist>
PLIST
  codesign --force --sign "$(sign_identity)" "$APP" >/dev/null 2>&1 \
    || codesign --force --sign - "$APP"
  echo "$APP"
}

open_app() {
  local args=()
  while [ $# -gt 0 ]; do
    case "$1" in
      --tab) shift; args+=(--tab "${1:-style}") ;;
    esac
    shift || true
  done
  bundle >/dev/null
  if [ ${#args[@]} -gt 0 ]; then
    open -na "$APP" --args "${args[@]}"
  else
    open -na "$APP"
  fi
}

case "${1:-}" in
  build) build ;;
  bundle) bundle ;;
  open) shift; open_app "$@" ;;
  test) swift test --package-path "$PACKAGE" --scratch-path "$TEST_DIR" ;;
  snapshot)
    # Renders every surface offscreen (ImageRenderer, no window) in light and dark.
    dir="${2:-${TMPDIR:-/tmp}/barista-panel-snapshots}"
    mkdir -p "$dir"
    BARISTA_PANEL_SNAPSHOT_DIR="$dir" swift test --package-path "$PACKAGE" --scratch-path "$TEST_DIR" \
      --filter SurfaceSnapshotTests && echo "$dir"
    ;;
  *)
    echo "usage: $0 {build|bundle|open [--tab NAME]|test|snapshot [DIR]}" >&2
    exit 2
    ;;
esac
