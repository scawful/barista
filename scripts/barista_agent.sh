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
# Barista Files & Barista View as standalone apps in the Barista Suite:
# the same binary, bundled separately so ⌘Q, ⌘Tab, Dock icons, and OS file
# associations stay independent (see FilesApp.swift & ViewApp.swift).
FILES_APP="${BARISTA_FILES_APP:-$HOME/Applications/Barista Files.app}"
FILES_ID="dev.barista.files"
VIEW_APP="${BARISTA_VIEW_APP:-$HOME/Applications/Barista View.app}"
VIEW_ID="dev.barista.view"

build() {
  swift build -c release --package-path "$PACKAGE" --scratch-path "$BUILD_DIR"
  sign "$BINARY"
  bundle_files_app
  bundle_view_app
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

# Quits a running Barista Files so the next request starts the new build.
restart_files_app() {
  pkill -x barista-files 2>/dev/null || return 0
  sleep 0.5
  open -b "$FILES_ID"
}

view_icon() {
  local icns="$BUILD_DIR/BaristaView.icns" script="$ROOT/scripts/barista_view_icon.swift"
  if [ ! -f "$icns" ] || [ "$script" -nt "$icns" ]; then
    local work
    work="$(mktemp -d)"
    swift "$script" "$work/icon.png"
    mkdir -p "$work/BaristaView.iconset"
    local size
    for size in 16 32 128 256 512; do
      sips -z "$size" "$size" "$work/icon.png" --out "$work/BaristaView.iconset/icon_${size}x${size}.png" >/dev/null
      sips -z $((size * 2)) $((size * 2)) "$work/icon.png" \
        --out "$work/BaristaView.iconset/icon_${size}x${size}@2x.png" >/dev/null
    done
    iconutil -c icns "$work/BaristaView.iconset" -o "$icns"
    rm -rf "$work"
  fi
  printf '%s' "$icns"
}

view_info_plist() {
  local version
  version="$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo dev)"
  cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$VIEW_ID</string>
  <key>CFBundleName</key><string>Barista View</string>
  <key>CFBundleDisplayName</key><string>Barista View</string>
  <key>CFBundleExecutable</key><string>barista-view</string>
  <key>CFBundleIconFile</key><string>BaristaView</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.photography</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key><string>$VIEW_ID</string>
      <key>CFBundleURLSchemes</key><array><string>barista-view</string></array>
    </dict>
  </array>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>Image</string>
      <key>CFBundleTypeRole</key><string>Editor</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key>
      <array>
        <string>public.image</string>
        <string>public.png</string>
        <string>public.jpeg</string>
        <string>com.compuserve.gif</string>
        <string>org.webmproject.webp</string>
        <string>public.heic</string>
        <string>public.avif</string>
        <string>public.tiff</string>
        <string>com.microsoft.bmp</string>
        <string>public.svg-image</string>
      </array>
    </dict>
    <dict>
      <key>CFBundleTypeName</key><string>Movie</string>
      <key>CFBundleTypeRole</key><string>Editor</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key>
      <array>
        <string>public.movie</string>
        <string>public.mpeg-4</string>
        <string>com.apple.quicktime-movie</string>
        <string>com.apple.m4v-video</string>
        <string>public.avi</string>
        <string>public.mpeg</string>
        <string>public.mpeg-2-transport-stream</string>
        <string>org.matroska.mkv</string>
        <string>org.webmproject.webm</string>
      </array>
      <key>CFBundleTypeExtensions</key>
      <array>
        <string>mov</string><string>mp4</string><string>m4v</string>
        <string>mkv</string><string>webm</string><string>avi</string>
        <string>flv</string><string>wmv</string><string>ts</string>
        <string>m2ts</string><string>mts</string><string>ogv</string>
        <string>mpg</string><string>mpeg</string><string>mxf</string>
      </array>
    </dict>
    <dict>
      <key>CFBundleTypeName</key><string>Markdown Document</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key><array><string>net.daringfireball.markdown</string></array>
    </dict>
    <dict>
      <key>CFBundleTypeName</key><string>Media Folder Gallery</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key><array><string>public.folder</string><string>public.directory</string></array>
    </dict>
  </array>
</dict>
</plist>
EOF
}

bundle_view_app() {
  local contents="$VIEW_APP/Contents" icns identity
  icns="$(view_icon)"
  mkdir -p "$contents/MacOS" "$contents/Resources"
  cp "$BINARY" "$contents/MacOS/.barista-view.new"
  mv -f "$contents/MacOS/.barista-view.new" "$contents/MacOS/barista-view"
  cp "$icns" "$contents/Resources/BaristaView.icns"
  view_info_plist > "$contents/Info.plist"
  identity="$(sign_identity)"
  codesign --force --sign "${identity:--}" "$VIEW_APP"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
    -f "$VIEW_APP" >/dev/null 2>&1 || true
  echo "view app: $VIEW_APP"
}

restart_view_app() {
  # Stop any stale Barista View process cleanly; it launches on demand when opening media/AI Studio
  # without popping open an unwanted empty/Favorites window beside Barista Files.
  pkill -x barista-view 2>/dev/null || return 0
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
  echo "dock: native"
  launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
}

dock_mode() {
  if [ -f "$PLIST" ]; then echo barista; else echo native; fi
}

dock() {
  case "${1:-status}" in
    barista) use_barista_dock ;;
    native) use_native_dock ;;
    toggle) if [ "$(dock_mode)" = barista ]; then use_native_dock; else use_barista_dock; fi ;;
    status) echo "dock: $(dock_mode)" ;;
    *) echo "Usage: $0 dock {barista|native|toggle|status}" >&2; return 1 ;;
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
    restart_view_app
    ;;
  files)
    # Barista Files.app at PATH, or its front window.
    [ -d "$FILES_APP" ] || { echo "Barista Files.app is not built; run: $0 build" >&2; exit 1; }
    if [ -n "${2:-}" ]; then open -a "$FILES_APP" "$2"; else open "$FILES_APP"; fi
    ;;
  view-app)
    # Barista View.app at PATH(s), or Favorites gallery.
    [ -d "$VIEW_APP" ] || { echo "Barista View.app is not built; run: $0 build" >&2; exit 1; }
    shift
    if [ $# -gt 0 ]; then open -a "$VIEW_APP" "$@"; else open "$VIEW_APP"; fi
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
    echo "Usage: $0 {build|dock {barista|native|toggle|status}|pocket {start|stop|restart|status|url|pair-uri}|restart|files [PATH]|show PATH [--note TEXT] [--from NAME]|hub|chat|view PATH|browse PATH|open PATH|group TITLE|gallery PATH|collection NAME|new-window APP|menus}" >&2
    exit 1
    ;;
esac
