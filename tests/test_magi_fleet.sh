#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "${0%/*}/.." && pwd)"
bash -n "$ROOT/plugins/magi_fleet.sh" "$ROOT/plugins/agents.sh"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/fake_sketchybar" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_LOG"
EOF
chmod +x "$TMP/fake_sketchybar"

cat > "$TMP/fake_fleet.py" <<'EOF'
#!/usr/bin/env python3
print("bar\tMAGI 1/3")
print("summary\tMECHANICA:muse-glimmer-1.5-30b")
print("online\t1")
EOF
chmod +x "$TMP/fake_fleet.py"

export FAKE_LOG="$TMP/calls.log"
export BARISTA_SKETCHYBAR_BIN="$TMP/fake_sketchybar"
export BARISTA_MAGI_FLEET_SCRIPT="$TMP/fake_fleet.py"

"$ROOT/plugins/magi_fleet.sh" refresh

grep -q -- "--set magi icon.color=0xffa6e3a1" "$FAKE_LOG"
grep -q -- "--set magi.state label=MAGI 1/3 · MECHANICA:muse-glimmer-1.5-30b" "$FAKE_LOG"
echo "test_magi_fleet: PASS"
