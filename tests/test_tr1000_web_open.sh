#!/usr/bin/env bash
# Smoke tests for scripts/tr1000_web_open.sh without touching live services or browsers.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$ROOT_DIR/scripts/tr1000_web_open.sh"
TMP_DIR="$(mktemp -d)"
SERVER_PID=""

cleanup() {
  if [ -n "$SERVER_PID" ]; then
    kill "$SERVER_PID" >/dev/null 2>&1 || true
    wait "$SERVER_PID" >/dev/null 2>&1 || true
  fi
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

# Pick an ephemeral free localhost port.
PORT="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')"
OPEN_LOG="$TMP_DIR/open.log"
STUDIO_LOG="$TMP_DIR/studio.log"
PID_FILE="$TMP_DIR/server.pid"

cat > "$TMP_DIR/fake-open" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$OPEN_LOG"
EOF
chmod +x "$TMP_DIR/fake-open"

cat > "$TMP_DIR/fake-studio" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$STUDIO_LOG"
python3 - "$PORT" "$PID_FILE" <<'PY'
import http.server, os, socketserver, sys
port = int(sys.argv[1])
with open(sys.argv[2], "w", encoding="utf-8") as fh:
    fh.write(str(os.getpid()))
class Quiet(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.end_headers()
    def log_message(self, *args):
        pass
with socketserver.TCPServer(("127.0.0.1", port), Quiet) as httpd:
    httpd.serve_forever()
PY
EOF
chmod +x "$TMP_DIR/fake-studio"

# 1. Cold start: starts server once and opens URL.
BARISTA_TR1000_HOST="127.0.0.1" \
BARISTA_TR1000_PORT="$PORT" \
BARISTA_MUSIC_DIR="$TMP_DIR" \
BARISTA_STUDIO_BIN="$TMP_DIR/fake-studio" \
BARISTA_TR1000_LOG="$TMP_DIR/web.log" \
BARISTA_OPEN_BIN="$TMP_DIR/fake-open" \
  bash "$SCRIPT"

[ -f "$PID_FILE" ] || fail "expected fake studio web server to start"
SERVER_PID="$(cat "$PID_FILE")"
grep -qx "tr1000 web --host 127.0.0.1 --port $PORT" "$STUDIO_LOG" || fail "unexpected studio args: $(cat "$STUDIO_LOG")"
grep -qx "http://127.0.0.1:$PORT" "$OPEN_LOG" || fail "expected browser open for URL"

# 2. Warm reuse: does NOT spawn a second server, only opens URL again.
BARISTA_TR1000_HOST="127.0.0.1" \
BARISTA_TR1000_PORT="$PORT" \
BARISTA_MUSIC_DIR="$TMP_DIR" \
BARISTA_STUDIO_BIN="$TMP_DIR/fake-studio" \
BARISTA_TR1000_LOG="$TMP_DIR/web.log" \
BARISTA_OPEN_BIN="$TMP_DIR/fake-open" \
  bash "$SCRIPT"

[ "$(wc -l < "$STUDIO_LOG" | tr -d ' ')" = "1" ] || fail "warm call should not start a second server"
[ "$(wc -l < "$OPEN_LOG" | tr -d ' ')" = "2" ] || fail "warm call should still open URL"

echo "test_tr1000_web_open.sh: ok"
