#!/bin/bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$ROOT_DIR/scripts/yabai_control.sh"
YABAIRC="$ROOT_DIR/extras/yabai/yabairc"
TMP_DIR="$(mktemp -d)"
BIN_DIR="$TMP_DIR/bin"
EXPECTED_JSON='[
  {"label":"Finder","app":"^Finder$","sub_layer":"normal"},
  {"label":"Barista","app":"^Barista$","sub_layer":"normal"},
  {"label":"Yaze","app":"^[Yy]aze$","sub_layer":"below"},
  {"label":"Mesen","app":"^(Mesen|Mesen2.*)$","sub_layer":"below"},
  {"label":"Cortex","app":"^Cortex$","sub_layer":"normal"}
]'

cleanup() {
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

grep -Fq 'yabai -m rule --add label="yaze-window-policy" app="^[Yy]aze$" manage=off sub-layer=below sticky=off' "$YABAIRC" || {
  echo "FAIL: shipped yabairc must keep the Yaze editor floating below unrelated windows" >&2
  exit 1
}
grep -Fq 'yabai -m rule --add app="^(Mesen|Mesen2.*)$" manage=off sub-layer=below' "$YABAIRC"
grep -Fq '{"label":"Mesen","app":"^(Mesen|Mesen2.*)$","sub_layer":"below"}' "$SCRIPT"

mkdir -p "$BIN_DIR"

cat > "$BIN_DIR/yabai" <<'EOF'
#!/bin/bash
set -euo pipefail
case "$*" in
  '-m rule --list')
    cat <<'JSON'
[
  {"app":"^Finder$","title":"","manage":false,"sub-layer":"below"},
  {"app":"^Barista$","title":"","manage":false,"sub-layer":"normal"},
  {"app":"^[Yy]aze$","title":"","manage":false,"sub-layer":"below","sticky":false},
  {"app":"^(Mesen|Mesen2.*)$","title":"","manage":false,"sub-layer":"below"}
]
JSON
    ;;
  '-m query --windows')
    cat <<'JSON'
[
  {"id":1,"app":"Barista","title":"Settings","sub-layer":"below","layer":"normal","is-minimized":false},
  {"id":2,"app":"ghostty","title":"","sub-layer":"above","layer":"normal","is-minimized":false},
  {"id":3,"app":"Cortex Helper","title":"hello","sub-layer":"normal","layer":"normal","is-minimized":false},
  {"id":4,"app":"Oracle Helper","title":"","sub-layer":"normal","layer":"normal","is-minimized":true},
  {"id":5,"app":"Yaze","title":"Yet Another Zelda3 Editor","sub-layer":"below","layer":"normal","is-minimized":false},
  {"id":6,"app":"Mesen2 OoS","title":"Oracle","sub-layer":"below","layer":"normal","is-minimized":false},
  {"id":7,"app":"Claude","title":"Claude","sub-layer":"normal","layer":"above","is-minimized":false}
]
JSON
    ;;
  *)
    exit 1
    ;;
esac
EOF
chmod +x "$BIN_DIR/yabai"

run_control() {
  PATH="$BIN_DIR:/usr/bin:/bin:/usr/sbin:/sbin" \
    YABAI_BIN="$BIN_DIR/yabai" \
    BARISTA_RULES_AUDIT_EXPECTED_JSON="$EXPECTED_JSON" \
    "$SCRIPT" "$@"
}

set +e
TEXT_OUTPUT="$(run_control rules-audit 2>&1)"
TEXT_RC=$?
set -e

[ "$TEXT_RC" -eq 1 ] || {
  echo "FAIL: rules-audit should fail when expected rules are missing or malformed" >&2
  printf '%s\n' "$TEXT_OUTPUT" >&2
  exit 1
}
printf '%s\n' "$TEXT_OUTPUT" | grep -Fq 'expected unmanaged rules: 4/5 present' || {
  echo "FAIL: expected-rule count missing" >&2
  printf '%s\n' "$TEXT_OUTPUT" >&2
  exit 1
}
for expected in missing-rule rule-without-normal live-policy-mismatch manual-topmost app-variant-review; do
  printf '%s\n' "$TEXT_OUTPUT" | grep -Fq "$expected" || {
    echo "FAIL: expected finding '$expected'" >&2
    printf '%s\n' "$TEXT_OUTPUT" >&2
    exit 1
  }
done
if printf '%s\n' "$TEXT_OUTPUT" | grep -Fq 'Oracle Helper'; then
  echo "FAIL: minimized app variants should not be reported" >&2
  printf '%s\n' "$TEXT_OUTPUT" >&2
  exit 1
fi

set +e
JSON_OUTPUT="$(run_control rules-audit --json 2>&1)"
JSON_RC=$?
set -e

[ "$JSON_RC" -eq 1 ] || {
  echo "FAIL: rules-audit --json should preserve failure status" >&2
  printf '%s\n' "$JSON_OUTPUT" >&2
  exit 1
}
RULES_AUDIT_JSON="$JSON_OUTPUT" /usr/bin/python3 - <<'PY'
import json
import os

payload = json.loads(os.environ["RULES_AUDIT_JSON"])
summary = payload["summary"]
types = {item["type"] for item in payload["findings"]}
assert summary["errors"] == 2, summary
assert summary["warnings"] == 3, summary
assert summary["info"] == 1, summary
assert {"missing-rule", "rule-without-normal", "live-policy-mismatch", "manual-topmost", "app-topmost", "app-variant-review"} <= types
assert not any(item.get("label") == "Yaze" for item in payload["findings"]), payload
assert not any(item.get("label") == "Mesen" for item in payload["findings"]), payload
PY

printf 'test_yabai_control_rules_audit.sh: ok\n'
