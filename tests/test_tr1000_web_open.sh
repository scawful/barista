#!/usr/bin/env bash
# Smoke tests for scripts/tr1000_web_open.sh without touching live services or browsers.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$ROOT_DIR/scripts/tr1000_web_open.sh"
TMP_DIR="$(mktemp -d)"
PID_FILE="$TMP_DIR/barista-web.pid"
PY_PID_FILE="$TMP_DIR/python-server.pid"

cleanup() {
  for pf in "$PID_FILE" "$PY_PID_FILE"; do
    if [ -f "$pf" ]; then
      pid="$(cat "$pf" 2>/dev/null || true)"
      if [ -n "$pid" ]; then
        kill "$pid" >/dev/null 2>&1 || true
      fi
    fi
  done
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

PORT="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')"
OPEN_LOG="$TMP_DIR/open.log"
STUDIO_LOG="$TMP_DIR/studio.log"

cat > "$TMP_DIR/fake-open" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$OPEN_LOG"
EOF
chmod +x "$TMP_DIR/fake-open"

cat > "$TMP_DIR/fake-studio" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$STUDIO_LOG"
is_lan=0
for arg in "\$@"; do
  [ "\$arg" = "--lan" ] && is_lan=1
done
exec python3 - "$PORT" "$PY_PID_FILE" "\$is_lan" <<'PY'
import http.server, json, os, signal, socketserver, sys

port = int(sys.argv[1])
pid_path = sys.argv[2]
is_lan = sys.argv[3] == "1"

with open(pid_path, "w", encoding="utf-8") as fh:
    fh.write(str(os.getpid()))

class ReuseTCPServer(socketserver.TCPServer):
    allow_reuse_address = True

class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = json.dumps({"ok": True, "lan": is_lan, "port": port}).encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def log_message(self, *args):
        pass

httpd = ReuseTCPServer(("127.0.0.1", port), Handler)
signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
httpd.serve_forever()
PY
EOF
chmod +x "$TMP_DIR/fake-studio"

run_helper() {
  BARISTA_TR1000_HOST="127.0.0.1" \
  BARISTA_TR1000_PORT="$PORT" \
  BARISTA_MUSIC_DIR="$TMP_DIR" \
  BARISTA_STUDIO_BIN="$TMP_DIR/fake-studio" \
  BARISTA_TR1000_LOG="$TMP_DIR/web.log" \
  BARISTA_TR1000_PID_FILE="$PID_FILE" \
  BARISTA_OPEN_BIN="$TMP_DIR/fake-open" \
    bash "$SCRIPT" "$@"
}

# 1. Cold start localhost: starts once and opens loopback URL.
run_helper
[ -f "$PID_FILE" ] || fail "expected PID file after cold start"
grep -qx "tr1000 web --port $PORT --host 127.0.0.1" "$STUDIO_LOG" || fail "unexpected cold start args: $(cat "$STUDIO_LOG")"
grep -qx "http://127.0.0.1:$PORT" "$OPEN_LOG" || fail "expected browser open for loopback URL"

# 2. Warm reuse localhost: does NOT spawn a second server.
run_helper
[ "$(wc -l < "$STUDIO_LOG" | tr -d ' ')" = "1" ] || fail "warm localhost call should not spawn a second server"
[ "$(wc -l < "$OPEN_LOG" | tr -d ' ')" = "2" ] || fail "warm localhost call should still open URL"

# 3. Upgrade localhost -> --lan: detects lan:false on owned server, restarts with --lan --qr, opens /?pair=1.
run_helper --lan
[ "$(wc -l < "$STUDIO_LOG" | tr -d ' ')" = "2" ] || fail "--lan upgrade should restart loopback server"
tail -n 1 "$STUDIO_LOG" | grep -qx "tr1000 web --port $PORT --lan --qr" || fail "unexpected --lan args: $(tail -n 1 "$STUDIO_LOG")"
tail -n 1 "$OPEN_LOG" | grep -qx "http://127.0.0.1:$PORT/?pair=1" || fail "expected /?pair=1 URL for --lan"

# 4. Warm reuse --lan: detects lan:true, does NOT restart, opens /?pair=1.
run_helper --lan
[ "$(wc -l < "$STUDIO_LOG" | tr -d ' ')" = "2" ] || fail "warm --lan call should reuse LAN server"
[ "$(wc -l < "$OPEN_LOG" | tr -d ' ')" = "4" ] || fail "warm --lan call should still open /?pair=1"

# 5. External launchd-managed LAN server (no PID_FILE): both normal and --lan calls reuse it without touching its PID.
lan_pid="$(cat "$PY_PID_FILE")"
rm -f "$PID_FILE"
run_helper
run_helper --lan
[ "$(wc -l < "$STUDIO_LOG" | tr -d ' ')" = "2" ] || fail "external LAN daemon should not be restarted by normal or --lan calls"
[ "$(cat "$PY_PID_FILE")" = "$lan_pid" ] || fail "external LAN daemon PID should remain unchanged"
kill -0 "$lan_pid" >/dev/null 2>&1 || fail "external LAN daemon should still be alive"
[ "$(wc -l < "$OPEN_LOG" | tr -d ' ')" = "6" ] || fail "both reuse calls should open browser URL"

# 6. Missing option values exit 2 cleanly instead of triggering unbound-variable errors.
if run_helper --port 2>"$TMP_DIR/err.log"; then
  fail "expected missing --port value to fail"
fi
grep -Fq "Missing value for --port" "$TMP_DIR/err.log" || fail "expected missing-value message: $(cat "$TMP_DIR/err.log")"

echo "test_tr1000_web_open.sh: ok"
