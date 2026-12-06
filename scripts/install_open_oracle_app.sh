#!/bin/zsh
# Build ~/Applications/Open Oracle.app and make it Finder's default opener for
# .yazeproj bundles (UTI org.halext.yaze.project), so a double-clicked project
# goes through Open Oracle.command (Daily, ROM lock, notifications) via
# scripts/oracle_yaze_hub.py instead of the always-on /Applications/yaze.app.
#
#   install_open_oracle_app.sh            build, install, set as default
#   install_open_oracle_app.sh --status   print the current default opener
#   install_open_oracle_app.sh --restore  give .yazeproj back to the previous opener
#   install_open_oracle_app.sh --build DIR  only build DIR/Open Oracle.app (tests;
#                                         OPEN_ORACLE_HUB / OPEN_ORACLE_BUNDLE_ID override)
set -euo pipefail

CONFIG_DIR=${0:A:h:h}
SOURCE="$CONFIG_DIR/native/OpenOracle/OpenOracle.m"
HUB="${OPEN_ORACLE_HUB:-$CONFIG_DIR/scripts/oracle_yaze_hub.py}"
APP="$HOME/Applications/Open Oracle.app"
BUNDLE_ID="${OPEN_ORACLE_BUNDLE_ID:-dev.barista.open-oracle}"
UTI=org.halext.yaze.project
PREVIOUS_FILE="$HOME/.config/barista/open-oracle.previous-handler"
ICON_SOURCE=/Applications/yaze.app/Contents/Resources/yaze.icns
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

# handler UTI [BUNDLE_ID]: print the default opener, setting it first when given.
# macOS 26 ignores LSSetDefaultRoleHandlerForContentType, so set through NSWorkspace
# (macOS may show a confirmation for the change).
handler() {
  local out
  out=$(/usr/bin/swift -e 'import AppKit
import UniformTypeIdentifiers
let args = CommandLine.arguments
func fail(_ m: String) -> Never { FileHandle.standardError.write((m + "\n").data(using: .utf8)!); exit(1) }
if args.count > 2 {
  guard let type = UTType(args[1]) else { fail("unknown UTI \(args[1])") }
  guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: args[2]) else { fail("no app for \(args[2])") }
  let done = DispatchSemaphore(value: 0)
  var failure: Error?
  NSWorkspace.shared.setDefaultApplication(at: app, toOpen: type) { failure = $0; done.signal() }
  if done.wait(timeout: .now() + 60) == .timedOut { fail("timed out setting the default opener") }
  if let failure { fail("setDefaultApplication: \(failure)") }
}
if let h = LSCopyDefaultRoleHandlerForContentType(args[1] as NSString as CFString, .all)?.takeRetainedValue() { print(h as String) } else { print("none") }' "$UTI" "$@" 2>&1) || {
    print -u2 -r -- "$out"
    exit 1
  }
  print -r -- "$out"
}

case "${1:-}" in
  --status)
    print -r -- "$UTI -> $(handler)"
    exit 0
    ;;
  --restore)
    previous=$(<"$PREVIOUS_FILE")
    print -r -- "$UTI -> $(handler "$previous")"
    exit 0
    ;;
  --build)
    [[ -n "${2:-}" ]] || { print -u2 "usage: ${0:t} --build DIR"; exit 2; }
    stage=${2:A}
    ;;
  "") ;;
  *)
    print -u2 "usage: ${0:t} [--status|--restore|--build DIR]"
    exit 2
    ;;
esac

if [[ -z "${stage:-}" ]]; then
  stage=$(/usr/bin/mktemp -d)
  trap '/bin/rm -rf "$stage"' EXIT
fi
contents="$stage/Open Oracle.app/Contents"
/bin/mkdir -p "$contents/MacOS" "$contents/Resources"
/usr/bin/clang -fobjc-arc -O2 -mmacosx-version-min=13.0 -framework Cocoa \
  -o "$contents/MacOS/OpenOracle" "$SOURCE"
[[ -f "$ICON_SOURCE" ]] && /bin/cp "$ICON_SOURCE" "$contents/Resources/yaze.icns"
/bin/cat > "$contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDisplayName</key><string>Open Oracle</string>
  <key>CFBundleName</key><string>Open Oracle</string>
  <key>CFBundleExecutable</key><string>OpenOracle</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleIconFile</key><string>yaze.icns</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>OracleHubScript</key><string>$HUB</string>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>Yaze Project Bundle</string>
      <key>CFBundleTypeRole</key><string>Editor</string>
      <key>LSHandlerRank</key><string>Owner</string>
      <key>LSTypeIsPackage</key><true/>
      <key>LSItemContentTypes</key><array><string>$UTI</string></array>
    </dict>
  </array>
</dict>
</plist>
EOF
/usr/bin/plutil -lint "$contents/Info.plist" >/dev/null
/usr/bin/codesign --force --sign - "$stage/Open Oracle.app"
if [[ "${1:-}" == --build ]]; then
  print -r -- "built $stage/Open Oracle.app ($BUNDLE_ID, hub $HUB)"
  exit 0
fi

/bin/mkdir -p "${APP:h}"
if [[ -d "$APP" ]]; then
  /bin/mv "$APP" "$stage/previous.app"
fi
/bin/mv "$stage/Open Oracle.app" "$APP"
"$LSREGISTER" -f "$APP"

current=$(handler)
if [[ "$current" != "$BUNDLE_ID" ]]; then
  /bin/mkdir -p "${PREVIOUS_FILE:h}"
  print -r -- "$current" > "$PREVIOUS_FILE"
fi
print -r -- "installed $APP"
previous=none
[[ -f "$PREVIOUS_FILE" ]] && previous=$(<"$PREVIOUS_FILE")
print -r -- "$UTI -> $(handler "$BUNDLE_ID") (previous: $previous)"
