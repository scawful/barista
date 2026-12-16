#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
dir="$(mktemp -d)"
trap 'rm -rf "$dir"' EXIT
export HOME="$dir" XDG_CACHE_HOME="$dir/.cache" BARISTA_CONFIG_DIR="$dir"
unset BARISTA_AGENT_BIN BARISTA_AGENT_SESSIONS_SCRIPT SENDER
full="$HOME/.cache/barista-agent/release/barista-agent"
meter="$HOME/.cache/barista-sessions/release/barista-agent"
mkdir -p "$(dirname "$full")" "$(dirname "$meter")"
for item in "$full" "$meter" "$dir/explicit"; do
  cat > "$item" <<'SCRIPT'
#!/bin/bash
printf '%s %s\n' "$0" "$*"
SCRIPT
  chmod +x "$item"
done
touch -t 202612150100 "$full"
touch -t 202612150200 "$meter"
test "$(bash "$root/plugins/agents.sh")" = "$meter sessions apply"
test "$(BARISTA_AGENT_BIN="$dir/explicit" bash "$root/plugins/agents.sh")" = "$dir/explicit sessions apply"
test "$(BARISTA_AGENT_SESSIONS_SCRIPT="$dir/explicit" bash "$root/plugins/agents.sh")" = "$dir/explicit apply"
touch -t 202612150300 "$full"
test "$(bash "$root/plugins/agents.sh")" = "$full sessions apply"
echo "test_agent_sessions_plugin: ok"
