#!/bin/bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/native.sh
. "$ROOT_DIR/tests/lib/native.sh"
SOURCE="$ROOT_DIR/helpers/menu_action.cpp"
SHELL_FALLBACK="$ROOT_DIR/plugins/menu_action.sh"
TMP_DIR="$(mktemp -d)"
HOME_DIR="$TMP_DIR/home"
BIN_DIR="$TMP_DIR/bin with spaces"
SKETCHYBAR="$BIN_DIR/sketchybar"
HELPER="$TMP_DIR/menu_action"
LOG="$TMP_DIR/sketchybar.log"
ACTION_TMP="$TMP_DIR/action.tmp"
ACTION_FLAG="$TMP_DIR/action.done"
WAIT_SECONDS="${MENU_ACTION_TEST_TIMEOUT:-10}"
CXX_BIN="${CXX:-$(command -v c++ 2>/dev/null || true)}"

[[ "$WAIT_SECONDS" =~ ^[1-9][0-9]*$ ]] || WAIT_SECONDS=10

cleanup() {
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

log_lines() {
  if [ -f "$LOG" ]; then
    wc -l < "$LOG" | tr -d '[:space:]'
  else
    printf '0\n'
  fi
}

mkdir -p "$BIN_DIR" "$HOME_DIR"
cat > "$SKETCHYBAR" <<EOF
#!/bin/bash
{
  printf 'CALL'
  printf '\t<%s>' "\$@"
  printf '\n'
} >> "$LOG"
EOF
chmod +x "$SKETCHYBAR"
if ! barista_native_use_prebuilt menu_action "$HELPER"; then
  barista_native_require_compile
  [ -n "$CXX_BIN" ] || {
    echo "FAIL: a C++ compiler is required" >&2
    exit 1
  }
  barista_native_exec_probe "$CXX_BIN" "$TMP_DIR"
  "$CXX_BIN" -std=c++17 -Wall -Wextra -Werror "$SOURCE" -o "$HELPER"
fi

ITEM='menu row;not shell'
POPUP='popup name $(literal)'
HOME="$HOME_DIR" \
BASH_ENV="" \
BARISTA_SKETCHYBAR_BIN="$SKETCHYBAR" \
MENU_ACTION_RESET_DELAY=0 \
MENU_ACTION_CMD="printf done > '$ACTION_TMP' && mv '$ACTION_TMP' '$ACTION_FLAG'" \
  "$HELPER" "$ITEM" "$POPUP"

deadline=$((SECONDS + WAIT_SECONDS))
while :; do
  if [ -s "$ACTION_FLAG" ] && [ "$(log_lines)" -ge 2 ]; then
    break
  fi
  [ "$SECONDS" -ge "$deadline" ] && break
  sleep 0.02
done
[ -s "$ACTION_FLAG" ] && [ "$(cat "$ACTION_FLAG")" = "done" ] || {
  echo "FAIL: native menu action command did not run" >&2
  exit 1
}
[ "$(log_lines)" -eq 2 ] || {
  echo "FAIL: native helper should issue one batch and one reset" >&2
  [ -f "$LOG" ] && cat "$LOG" >&2
  exit 1
}
first_call="$(sed -n '1p' "$LOG")"
[[ "$first_call" == *$'<--set>\t<menu row;not shell>\t<background.drawing=on>'* ]] || {
  echo "FAIL: native helper did not preserve the item argv" >&2
  exit 1
}
[[ "$first_call" == *$'<--set>\t<popup name $(literal)>\t<popup.drawing=off>'* ]] || {
  echo "FAIL: native helper did not batch popup dismissal" >&2
  exit 1
}

oversized="$(printf '%0256d' 0)"
if BARISTA_SKETCHYBAR_BIN="$SKETCHYBAR" "$HELPER" "$oversized" ""; then
  echo "FAIL: native helper must reject oversized item names" >&2
  exit 1
fi

: > "$LOG"
HOME="$HOME_DIR" \
BASH_ENV="" \
BARISTA_SKETCHYBAR_BIN="$SKETCHYBAR" \
MENU_ACTION_RESET_DELAY=0 \
MENU_ACTION_CMD="" \
  bash "$SHELL_FALLBACK" "$ITEM" "$POPUP"

[ "$(log_lines)" -eq 2 ] || { echo "FAIL: shell fallback should issue one batch and one reset" >&2; cat "$LOG" >&2; exit 1; }
shell_first="$(sed -n '1p' "$LOG")"
[[ "$shell_first" == *$'<--set>\t<menu row;not shell>\t<background.drawing=on>'* \
  && "$shell_first" == *$'<--set>\t<popup name $(literal)>\t<popup.drawing=off>'* ]] || {
  echo "FAIL: shell fallback must preserve argv and batch its first update" >&2
  exit 1
}

printf 'test_menu_action.sh: ok\n'
