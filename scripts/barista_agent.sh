#!/usr/bin/env bash
# Build barista-agent and switch between the Barista dock and the native Dock.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PACKAGE="$ROOT/native/BaristaAgent"
BUILD_DIR="${BARISTA_AGENT_BUILD_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/barista-agent}"
BINARY="$BUILD_DIR/release/barista-agent"
LOG_DIR="${HOME}/Library/Logs/sketchybar-barista"
LABEL="dev.barista.agent"
PLIST="${BARISTA_AGENT_PLIST:-$HOME/Library/LaunchAgents/$LABEL.plist}"
POCKET_LABEL="dev.barista.pocket-hub"
POCKET_PLIST="${BARISTA_POCKET_PLIST:-$HOME/Library/LaunchAgents/$POCKET_LABEL.plist}"
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/barista"
NATIVE_SETTINGS="$STATE_DIR/native-dock.env"
DOMAIN="gui/$(id -u)"
# Long enough that the native Dock never reveals while the Barista dock runs.
HIDDEN_DELAY=1000
# Barista Hub as a standalone app (legacy bundle id dev.barista.files);
# Crate.app and Prism.app live in the standalone scawful/crate-prism repo.
FILES_APP="${BARISTA_FILES_APP:-$HOME/Applications/Barista Files.app}"
FILES_ID="dev.barista.files"
CRATE_APP="${CRATE_APP:-$HOME/Applications/Crate.app}"
PRISM_APP="${PRISM_APP:-$HOME/Applications/Prism.app}"
VIEW_APP="${BARISTA_VIEW_APP:-$HOME/Applications/Barista View.app}"

build() {
  swift build -c release --package-path "$PACKAGE" --scratch-path "$BUILD_DIR"
  sign "$BINARY"
  bundle_files_app
}

# An ad-hoc signature changes with every build, and macOS keys an ad-hoc
# binary's Accessibility grant (New Window) to it; a certificate's grant
# survives rebuilds. BARISTA_AGENT_SIGN_IDENTITY names the identity, "-" keeps
# ad-hoc; the default is the keychain's first Apple Development identity.
sign_identity() {
  local identity="${BARISTA_AGENT_SIGN_IDENTITY:-}"
  if [ -z "$identity" ]; then
    identity="$(security find-identity -v -p codesigning 2>/dev/null \
      | awk '/"Apple Development: /{print $2; exit}')"
  fi
  printf '%s' "$identity"
}

sign() {
  local identity
  identity="$(sign_identity)"
  [ -n "$identity" ] && [ "$identity" != "-" ] || return 0
  # Signing changes the binary, so the next swift build relinks it ad-hoc;
  # every build signs again.
  codesign --force --sign "$identity" "$1"
}

# The icon is drawn by a script; it's redrawn only when the script changes.
files_icon() {
  local icns="$BUILD_DIR/BaristaFiles.icns" script="$ROOT/scripts/barista_files_icon.swift"
  if [ ! -f "$icns" ] || [ "$script" -nt "$icns" ]; then
    local work
    work="$(mktemp -d)"
    swift "$script" "$work/icon.png"
    mkdir -p "$work/BaristaFiles.iconset"
    local size
    for size in 16 32 128 256 512; do
      sips -z "$size" "$size" "$work/icon.png" --out "$work/BaristaFiles.iconset/icon_${size}x${size}.png" >/dev/null
      sips -z $((size * 2)) $((size * 2)) "$work/icon.png" \
        --out "$work/BaristaFiles.iconset/icon_${size}x${size}@2x.png" >/dev/null
    done
    iconutil -c icns "$work/BaristaFiles.iconset" -o "$icns"
    rm -rf "$work"
  fi
  printf '%s' "$icns"
}

files_info_plist() {
  local version
  version="$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo dev)"
  cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$FILES_ID</string>
  <key>CFBundleName</key><string>Barista Files</string>
  <key>CFBundleDisplayName</key><string>Barista Files</string>
  <key>CFBundleExecutable</key><string>barista-files</string>
  <key>CFBundleIconFile</key><string>BaristaFiles</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key><string>$FILES_ID</string>
      <key>CFBundleURLSchemes</key><array><string>barista-files</string></array>
    </dict>
  </array>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>Folder</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key><array><string>public.folder</string><string>public.directory</string></array>
    </dict>
  </array>
</dict>
</plist>
EOF
}

# A running copy keeps its old binary: the new one is renamed into place.
bundle_files_app() {
  local contents="$FILES_APP/Contents" icns identity
  icns="$(files_icon)"
  mkdir -p "$contents/MacOS" "$contents/Resources"
  cp "$BINARY" "$contents/MacOS/.barista-files.new"
  mv -f "$contents/MacOS/.barista-files.new" "$contents/MacOS/barista-files"
  cp "$icns" "$contents/Resources/BaristaFiles.icns"
  files_info_plist > "$contents/Info.plist"
  identity="$(sign_identity)"
  codesign --force --sign "${identity:--}" "$FILES_APP"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
    -f "$FILES_APP" >/dev/null 2>&1 || true
  echo "files app: $FILES_APP"
}

# Quits a running Barista Hub so the next request starts the new build.
restart_files_app() {
  pkill -x barista-files 2>/dev/null || return 0
  sleep 0.5
  open -b "$FILES_ID"
}

dock_value() {
  defaults read com.apple.dock "$1" 2>/dev/null || true
}

# `defaults read` prints booleans as 1/0 but `-bool` writes take true/false.
bool_word() {
  case "$1" in
    1) echo true ;;
    0) echo false ;;
  esac
}

restore_dock_value() {
  local key="$1" type="$2" value="$3"
  if [ -n "$value" ]; then
    defaults write com.apple.dock "$key" "-$type" "$value"
  else
    defaults delete com.apple.dock "$key" 2>/dev/null || true
  fi
}

# Paths go into XML; bash's ${var//&/...} treats & differently in 3.2 and 5.2+.
xml_escape() {
  printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'
}

write_plist() {
  mkdir -p "$(dirname "$PLIST")" "$LOG_DIR"
  local binary script log
  binary="$(xml_escape "$BINARY")"
  script="$(xml_escape "$ROOT/scripts/barista_agent.sh")"
  log="$(xml_escape "$LOG_DIR/barista-agent.log")"
  cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$binary</string>
    <string>run</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>BARISTA_AGENT_SCRIPT</key>
    <string>$script</string>
  </dict>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>AbandonProcessGroup</key>
  <true/>
  <key>ProcessType</key>
  <string>Interactive</string>
  <key>LimitLoadToSessionType</key>
  <array>
    <string>Aqua</string>
  </array>
  <key>StandardOutPath</key>
  <string>$log</string>
  <key>StandardErrorPath</key>
  <string>$log</string>
</dict>
</plist>
EOF
}

sync_sketchybar_dock_row() {
  local mode="$1"
  [ "${BARISTA_SKIP_SKETCHYBAR_SYNC:-0}" = "1" ] && return 0
  # Clear cached control_center rows so the next popup open reflects the new mode immediately.
  rm -f "${TMPDIR:-/tmp}"/sketchybar_control_center/*.rows 2>/dev/null || true
  local sb
  sb="$(command -v sketchybar 2>/dev/null || true)"
  [ -n "$sb" ] || return 0
  if [ "$mode" = "barista" ]; then
    "$sb" --set cc.dock "label=Dock: Barista" "icon.color=0xffa6e3a1" >/dev/null 2>&1 || true
  else
    "$sb" --set cc.dock "label=Dock: macOS" "icon.color=0xff74c7ec" >/dev/null 2>&1 || true
  fi
}

use_barista_dock() {
  [ -x "$BINARY" ] || build
  if [ ! -f "$NATIVE_SETTINGS" ]; then
    mkdir -p "$STATE_DIR"
    printf 'autohide=%s\nautohide_delay=%s\n' \
      "$(dock_value autohide)" "$(dock_value autohide-delay)" > "$NATIVE_SETTINGS"
  fi
  defaults write com.apple.dock autohide -bool true
  defaults write com.apple.dock autohide-delay -float "$HIDDEN_DELAY"
  killall Dock 2>/dev/null || true
  write_plist
  launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
  launchctl bootstrap "$DOMAIN" "$PLIST"
  sync_sketchybar_dock_row barista
  echo "dock: barista"
}

# Runs from the agent's own menu too, so unloading the agent comes last.
use_native_dock() {
  local autohide="" autohide_delay=""
  if [ -f "$NATIVE_SETTINGS" ]; then
    autohide="$(sed -n 's/^autohide=//p' "$NATIVE_SETTINGS")"
    autohide_delay="$(sed -n 's/^autohide_delay=//p' "$NATIVE_SETTINGS")"
    restore_dock_value autohide bool "$(bool_word "$autohide")"
    restore_dock_value autohide-delay float "$autohide_delay"
    rm -f "$NATIVE_SETTINGS"
  elif [ "$(dock_value autohide-delay)" = "$HIDDEN_DELAY" ]; then
    restore_dock_value autohide-delay float ""
  fi
  killall Dock 2>/dev/null || true
  rm -f "$PLIST"
  sync_sketchybar_dock_row native
  echo "dock: native"
  launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
}

dock_mode() {
  if [ -f "$PLIST" ]; then echo barista; else echo native; fi
}

dock() {
  case "${1:-status}" in
    barista|on|enable) use_barista_dock ;;
    native|off|disable) use_native_dock ;;
    toggle) if [ "$(dock_mode)" = barista ]; then use_native_dock; else use_barista_dock; fi ;;
    status) echo "dock: $(dock_mode)" ;;
    reveal)
      [ -x "$BINARY" ] || build
      "$BINARY" dock-reveal
      ;;
    settings)
      [ -x "$BINARY" ] || build
      "$BINARY" dock-settings
      ;;
    *) echo "Usage: $0 dock {barista|native|on|off|enable|disable|toggle|status|reveal|settings}" >&2; return 1 ;;
  esac
}

write_pocket_plist() {
  mkdir -p "$(dirname "$POCKET_PLIST")" "$LOG_DIR" "$STATE_DIR"
  local bin log path_env root_xml
  bin="$(xml_escape "$BINARY")"
  log="$(xml_escape "$LOG_DIR/pocket-hub.log")"
  root_xml="$(xml_escape "$ROOT")"
  path_env="$(xml_escape "$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin")"
  cat > "$POCKET_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$POCKET_LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$bin</string>
    <string>serve</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key>
    <string>$path_env</string>
    <key>BARISTA_ROOT</key>
    <string>$root_xml</string>
  </dict>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>LimitLoadToSessionType</key>
  <array>
    <string>Aqua</string>
  </array>
  <key>StandardOutPath</key>
  <string>$log</string>
  <key>StandardErrorPath</key>
  <string>$log</string>
</dict>
</plist>
EOF
}

ensure_binary() {
  [ -x "$BINARY" ] || build
}

pocket_start() {
  ensure_binary
  write_pocket_plist
  if launchctl print "$DOMAIN/$POCKET_LABEL" >/dev/null 2>&1; then
    launchctl bootout "$DOMAIN/$POCKET_LABEL" 2>/dev/null || true
    local w
    for w in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
      launchctl print "$DOMAIN/$POCKET_LABEL" >/dev/null 2>&1 || break
      sleep 0.1
    done
  fi
  launchctl bootstrap "$DOMAIN" "$POCKET_PLIST" || {
    sleep 0.4
    launchctl bootstrap "$DOMAIN" "$POCKET_PLIST"
  }
  local i
  for i in 1 2 3 4 5 6 7 8 9 10; do
    [ -f "$STATE_DIR/pocket_hub.url" ] && break
    sleep 0.2
  done
  pocket_status
}

pocket_stop() {
  launchctl bootout "$DOMAIN/$POCKET_LABEL" 2>/dev/null || true
  rm -f "$POCKET_PLIST"
  echo "pocket-hub: stopped"
}

pocket_status() {
  if launchctl print "$DOMAIN/$POCKET_LABEL" >/dev/null 2>&1; then
    echo "pocket-hub: running"
    if [ -f "$STATE_DIR/pocket_hub.url" ]; then
      printf 'url: %s\n' "$(cat "$STATE_DIR/pocket_hub.url")"
    fi
  else
    echo "pocket-hub: stopped"
  fi
}

pocket() {
  case "${1:-status}" in
    start|restart) pocket_start ;;
    stop) pocket_stop ;;
    status) pocket_status ;;
    url)
      if [ -f "$STATE_DIR/pocket_hub.url" ]; then
        cat "$STATE_DIR/pocket_hub.url"
      else
        ensure_binary
        BARISTA_ROOT="$ROOT" "$BINARY" serve --print-url
      fi
      ;;
    pair-uri)
      ensure_binary
      BARISTA_ROOT="$ROOT" "$BINARY" serve --pair-uri
      ;;
    *) echo "Usage: $0 pocket {start|stop|restart|status|url|pair-uri}" >&2; return 1 ;;
  esac
}

case "${1:-}" in
  build) build ;;
  dock) dock "${2:-status}" ;;
  pocket) pocket "${2:-status}" ;;
  restart)
    build
    [ "$(dock_mode)" = native ] || launchctl kickstart -k "$DOMAIN/$LABEL"
    restart_files_app
    ;;
  files)
    # Prefer standalone Crate.app; fall back to Barista Hub bundle.
    target_app=""
    if [ -d "$CRATE_APP" ]; then target_app="$CRATE_APP"; elif [ -d "$FILES_APP" ]; then target_app="$FILES_APP"; fi
    [ -n "$target_app" ] || { echo "Neither Crate.app nor Barista Files.app is installed." >&2; exit 1; }
    if [ -n "${2:-}" ]; then open -a "$target_app" "$2"; else open "$target_app"; fi
    ;;
  view-app)
    # Prefer standalone Prism.app; fall back to legacy Barista View.app.
    target_app=""
    if [ -d "$PRISM_APP" ]; then target_app="$PRISM_APP"; elif [ -d "$VIEW_APP" ]; then target_app="$VIEW_APP"; fi
    [ -n "$target_app" ] || { echo "Neither Prism.app nor Barista View.app is installed." >&2; exit 1; }
    shift
    if [ $# -gt 0 ]; then open -a "$target_app" "$@"; else open "$target_app"; fi
    ;;
  enhance)
    # Open PATH directly in Barista View's AI Enhance Studio.
    [ -n "${2:-}" ] || { echo "Usage: $0 enhance PATH" >&2; exit 1; }
    [ -x "$BINARY" ] || { echo "barista-agent is not built; run: $0 build" >&2; exit 1; }
    "$BINARY" enhance "$2"
    ;;
  show)
    # Puts PATH in front of the user in Barista Files with an optional note.
    [ -n "${2:-}" ] || { echo "Usage: $0 show PATH [--note TEXT] [--from NAME]" >&2; exit 1; }
    [ -x "$BINARY" ] || { echo "barista-agent is not built; run: $0 build" >&2; exit 1; }
    shift
    "$BINARY" show "$@"
    ;;
  hub)
    [ -x "$BINARY" ] || { echo "barista-agent is not built; run: $0 build" >&2; exit 1; }
    "$BINARY" hub
    ;;
  chat)
    [ -x "$BINARY" ] || { echo "barista-agent is not built; run: $0 build" >&2; exit 1; }
    "$BINARY" chat
    ;;
  view|browse|open)
    # Markdown and images in the viewer, folders in Barista Files.
    [ -n "${2:-}" ] || { echo "Usage: $0 $1 PATH" >&2; exit 1; }
    [ -x "$BINARY" ] || { echo "barista-agent is not built; run: $0 build" >&2; exit 1; }
    "$BINARY" "$@"
    ;;
  pin|shelf)
    # Pin apps/folders/files onto Barista Dock, or park files on the Dock Shelf.
    [ -n "${2:-}" ] || { echo "Usage: $0 $1 PATH [PATH ...]" >&2; exit 1; }
    [ -x "$BINARY" ] || { echo "barista-agent is not built; run: $0 build" >&2; exit 1; }
    "$BINARY" "$@"
    ;;
  group)
    # A dock group's callout, by title (subgroups too), e.g. from a hotkey.
    [ -n "${2:-}" ] || { echo "Usage: $0 group TITLE" >&2; exit 1; }
    [ -x "$BINARY" ] || { echo "barista-agent is not built; run: $0 build" >&2; exit 1; }
    "$BINARY" group "$2"
    ;;
  gallery)
    # A folder's pictures and movies as thumbnails; a file opens its folder.
    [ -n "${2:-}" ] || { echo "Usage: $0 gallery PATH" >&2; exit 1; }
    [ -x "$BINARY" ] || { echo "barista-agent is not built; run: $0 build" >&2; exit 1; }
    "$BINARY" gallery "$2"
    ;;
  collection)
    # A named collection from data/barista_collections.local.json.
    [ -n "${2:-}" ] || { echo "Usage: $0 collection NAME" >&2; exit 1; }
    [ -x "$BINARY" ] || { echo "barista-agent is not built; run: $0 build" >&2; exit 1; }
    "$BINARY" collection "$2"
    ;;
  new-window)
    # Presses the app's own New Window menu item; APP is a name, bundle id, or pid.
    [ -n "${2:-}" ] || { echo "Usage: $0 new-window APP" >&2; exit 1; }
    [ -x "$BINARY" ] || { echo "barista-agent is not built; run: $0 build" >&2; exit 1; }
    "$BINARY" new-window "$2"
    ;;
  menus)
    # The arrow keys move through the bar's popups until Esc; again ends it.
    [ -x "$BINARY" ] || { echo "barista-agent is not built; run: $0 build" >&2; exit 1; }
    "$BINARY" menus
    ;;
  media)
    # Fleet media commands: play-all, pause-all, toggle-play-all, mute-all, unmute-all, toggle-mute-all, combine, combine-gallery.
    [ -n "${2:-}" ] || { echo "Usage: $0 media {play-all|pause-all|toggle-play-all|mute-all|unmute-all|toggle-mute-all|combine|combine-gallery}" >&2; exit 1; }
    [ -x "$BINARY" ] || { echo "barista-agent is not built; run: $0 build" >&2; exit 1; }
    "$BINARY" media "$2"
    ;;
  *)
    echo "Usage: $0 {build|dock {barista|native|toggle|status|reveal|settings}|pocket {start|stop|restart|status|url|pair-uri}|restart|files [PATH]|show PATH [--note TEXT] [--from NAME]|pin PATH [PATH ...]|shelf PATH [PATH ...]|hub|chat|view PATH [PATH ...]|browse PATH|open PATH|group TITLE|gallery PATH|collection NAME|media ACTION|new-window APP|menus}" >&2
    exit 1
    ;;
esac
