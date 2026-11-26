#!/usr/bin/env python3
"""Tests for scripts/pocket_hub.py (bind safety, Tailscale parsing, auth, file confinement, dismiss, dispatch)."""

import http.cookiejar
import importlib.util
import json
import os
import subprocess
import tempfile
import unittest
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "scripts" / "pocket_hub.py"

ENV_KEYS = (
    "BARISTA_HUB_HOME",
    "BARISTA_HUB_SRC",
    "BARISTA_HUB_CONTEXT",
    "BARISTA_HUB_CACHE",
    "BARISTA_HUB_RUNS_DIR",
    "BARISTA_POCKET_TOKEN_FILE",
    "BARISTA_POCKET_URL_FILE",
    "BARISTA_SHOWN_FILE",
    "BARISTA_POCKET_TAILSCALE_IP",
    "BARISTA_POCKET_MAGIC_DNS",
    "BARISTA_DOCK_CONFIG",
    "BARISTA_AGENTS_NO_LOCAL_PROBE",
    "BARISTA_DISPATCH_NO_LOCAL_PROBE",
)


def load_module():
    spec = importlib.util.spec_from_file_location("pocket_hub_under_test", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


class PocketHubTests(unittest.TestCase):
    def setUp(self):
        self._env = {k: os.environ.get(k) for k in ENV_KEYS}
        self.temp = tempfile.TemporaryDirectory()
        self.home = Path(self.temp.name) / "home"
        self.src = self.home / "src"
        self.context = self.home / ".context"
        self.cache = Path(self.temp.name) / "cache"
        self.state = self.home / ".local" / "state" / "barista"
        self.runs = self.state / "hub" / "runs"
        self.shown = self.state / "shown.json"
        self.outside = Path(self.temp.name) / "outside_secret.txt"
        self.outside.write_text("top secret", encoding="utf-8")

        (self.home / ".claude" / "projects").mkdir(parents=True)
        (self.home / ".codex" / "sessions").mkdir(parents=True)
        (self.src / "barista").mkdir(parents=True)
        (self.src / "barista" / ".git").mkdir()
        (self.context / "projects").mkdir(parents=True)
        self.state.mkdir(parents=True)

        os.environ["BARISTA_HUB_HOME"] = str(self.home)
        os.environ["BARISTA_HUB_SRC"] = str(self.src)
        os.environ["BARISTA_HUB_CONTEXT"] = str(self.context)
        os.environ["BARISTA_HUB_CACHE"] = str(self.cache)
        os.environ["BARISTA_HUB_RUNS_DIR"] = str(self.runs)
        os.environ["BARISTA_POCKET_TOKEN_FILE"] = str(self.state / "pocket_hub.token")
        os.environ["BARISTA_POCKET_URL_FILE"] = str(self.state / "pocket_hub.url")
        os.environ["BARISTA_SHOWN_FILE"] = str(self.shown)
        os.environ["BARISTA_POCKET_TAILSCALE_IP"] = "none"
        os.environ["BARISTA_AGENTS_NO_LOCAL_PROBE"] = "1"
        os.environ["BARISTA_DISPATCH_NO_LOCAL_PROBE"] = "1"

        self.mod = load_module()
        self.servers = []

    def tearDown(self):
        for srv in self.servers:
            srv.shutdown()
            srv.server_close()
        for k, v in self._env.items():
            if v is None:
                os.environ.pop(k, None)
            else:
                os.environ[k] = v
        self.temp.cleanup()

    def start_test_server(self, token="test-token-value-1234567890abcdef"):
        servers, _, state = self.mod.start_servers(
            port=0,
            token=token,
            ts_ip="",
            local_only=True,
            require_token_local=True,
        )
        self.servers = servers
        port = servers[0].server_address[1]
        return f"http://127.0.0.1:{port}", token, state

    def test_bind_hosts_never_bind_unspecified_and_tailscale_ip_ignores_warning(self):
        hosts = self.mod.build_bind_hosts("100.115.9.3", extra_hosts=["0.0.0.0", "::", "100.115.9.3", "127.0.0.1"])
        self.assertEqual(hosts, ["127.0.0.1", "100.115.9.3"])
        self.assertEqual(self.mod.build_bind_hosts("100.115.9.3", local_only=True), ["127.0.0.1"])

        old_env = os.environ.pop("BARISTA_POCKET_TAILSCALE_IP", None)
        try:
            fake = subprocess.CompletedProcess(
                args=["tailscale", "ip", "-4"],
                returncode=0,
                stdout="Warning: client version 1.88.0.1 != tailscaled server version 1.86.2.0\n100.115.9.3\n",
                stderr="",
            )
            with mock.patch.object(self.mod.subprocess, "run", return_value=fake), \
                 mock.patch.object(self.mod.shutil, "which", return_value="/opt/homebrew/bin/tailscale"):
                self.assertEqual(self.mod.tailscale_ip(), "100.115.9.3")
        finally:
            if old_env is not None:
                os.environ["BARISTA_POCKET_TAILSCALE_IP"] = old_env

    def test_auth_cookie_redirect_and_bearer(self):
        base, token, _ = self.start_test_server()

        with self.assertRaises(urllib.error.HTTPError) as ctx:
            urllib.request.urlopen(f"{base}/api/snapshot")
        self.assertEqual(ctx.exception.code, 401)

        with self.assertRaises(urllib.error.HTTPError) as ctx_root:
            urllib.request.urlopen(f"{base}/")
        self.assertEqual(ctx_root.exception.code, 401)

        opener_no_redir = urllib.request.build_opener(_NoRedirect())
        with self.assertRaises(urllib.error.HTTPError) as ctx_redir:
            opener_no_redir.open(f"{base}/?token={token}")
        self.assertEqual(ctx_redir.exception.code, 302)
        cookie = ctx_redir.exception.headers.get("Set-Cookie") or ""
        self.assertIn("barista_hub=", cookie)

        jar = http.cookiejar.CookieJar()
        opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(jar))
        with opener.open(f"{base}/?token={token}") as resp:
            self.assertEqual(resp.status, 200)
            self.assertIn("Pocket Hub", resp.read().decode("utf-8"))
        with opener.open(f"{base}/api/snapshot") as resp:
            data = json.loads(resp.read().decode("utf-8"))
            self.assertTrue(data["ok"])
            self.assertIn("report", data)

        req = urllib.request.Request(f"{base}/api/snapshot", headers={"Authorization": f"Bearer {token}"})
        with urllib.request.urlopen(req) as resp:
            self.assertEqual(resp.status, 200)

        req_evil = urllib.request.Request(
            f"{base}/api/dispatch",
            data=json.dumps({"provider": "claude", "prompt": "hi", "dry_run": True}).encode("utf-8"),
            headers={
                "Authorization": f"Bearer {token}",
                "Content-Type": "application/json",
                "Origin": "https://evil.example",
            },
            method="POST",
        )
        with self.assertRaises(urllib.error.HTTPError) as ctx_evil:
            urllib.request.urlopen(req_evil)
        self.assertEqual(ctx_evil.exception.code, 403)

    def test_file_confinement_dismiss_and_dry_run_dispatch(self):
        base, token, _ = self.start_test_server()
        headers = {"Authorization": f"Bearer {token}"}

        note_file = self.src / "barista" / "README.md"
        note_file.write_text("# Hello Barista\n", encoding="utf-8")

        shown_img = Path(self.temp.name) / "shown_shot.png"
        shown_img.write_bytes(b"\x89PNG\r\n\x1a\nfake")
        self.shown.write_text(json.dumps([
            {"id": "/tmp/a|123", "path": str(note_file), "note": "check me", "from": "Codex", "time": "2026-11-23T12:00:00Z"},
            {"id": "img-1", "path": str(shown_img), "note": "shot", "from": "Agy", "time": "2026-11-23T12:01:00Z"},
        ]), encoding="utf-8")

        req_ok = urllib.request.Request(
            f"{base}/api/file?path={urllib.parse.quote(str(note_file))}", headers=headers
        )
        with urllib.request.urlopen(req_ok) as resp:
            payload = json.loads(resp.read().decode("utf-8"))
            self.assertEqual(payload["kind"], "text")
            self.assertIn("Hello Barista", payload["content"])

        req_img = urllib.request.Request(
            f"{base}/api/file?path={urllib.parse.quote(str(shown_img))}&raw=1", headers=headers
        )
        with urllib.request.urlopen(req_img) as resp:
            self.assertEqual(resp.headers.get("Content-Type"), "image/png")
            self.assertEqual(resp.read(), b"\x89PNG\r\n\x1a\nfake")

        req_bad = urllib.request.Request(
            f"{base}/api/file?path={urllib.parse.quote(str(self.outside))}", headers=headers
        )
        with self.assertRaises(urllib.error.HTTPError) as ctx_bad:
            urllib.request.urlopen(req_bad)
        self.assertEqual(ctx_bad.exception.code, 403)

        req_dismiss = urllib.request.Request(
            f"{base}/api/shown/dismiss",
            data=json.dumps({"id": "/tmp/a|123"}).encode("utf-8"),
            headers={**headers, "Content-Type": "application/json"},
            method="POST",
        )
        with urllib.request.urlopen(req_dismiss) as resp:
            d_payload = json.loads(resp.read().decode("utf-8"))
            self.assertTrue(d_payload["removed"])
        remaining = json.loads(self.shown.read_text(encoding="utf-8"))
        self.assertEqual([x["id"] for x in remaining], ["img-1"])

        req_disp = urllib.request.Request(
            f"{base}/api/dispatch",
            data=json.dumps({
                "provider": "claude",
                "prompt": "Verify pocket dispatch",
                "cwd": str(self.src / "barista"),
                "mode": "oneshot",
                "dry_run": True,
            }).encode("utf-8"),
            headers={**headers, "Content-Type": "application/json"},
            method="POST",
        )
        with urllib.request.urlopen(req_disp) as resp:
            dp = json.loads(resp.read().decode("utf-8"))
            self.assertTrue(dp["ok"])
            self.assertTrue(dp["dry_run"])
            self.assertEqual(dp["run"]["status"], "planned")

    def test_pair_and_filesystem_endpoints(self):
        dock_cfg = self.home / ".config" / "barista" / "dock.json"
        dock_cfg.parent.mkdir(parents=True)
        pinned = self.home / "PinnedDocs"
        pinned.mkdir()
        dock_cfg.write_text(json.dumps({
            "pinned": [{"kind": "folder", "title": "PinnedDocs", "path": str(pinned)}],
        }), encoding="utf-8")
        os.environ["BARISTA_DOCK_CONFIG"] = str(dock_cfg)

        uri = self.mod.pair_uri(55270, "tok123", ts_ip="100.115.9.3", magic_dns="oracle-m5.tail23ff5d.ts.net")
        self.assertIn("barista://pair?", uri)
        self.assertIn("host=oracle-m5.tail23ff5d.ts.net", uri)
        self.assertIn("ip=100.115.9.3", uri)
        self.assertIn("token=tok123", uri)

        base, token, _ = self.start_test_server()
        headers = {"Authorization": f"Bearer {token}"}

        # /api/pair
        with urllib.request.urlopen(urllib.request.Request(f"{base}/api/pair", headers=headers)) as resp:
            pair_data = json.loads(resp.read().decode("utf-8"))
            self.assertTrue(pair_data["ok"])
            self.assertIn("port", pair_data)

        # /api/fs/roots
        with urllib.request.urlopen(urllib.request.Request(f"{base}/api/fs/roots", headers=headers)) as resp:
            roots_data = json.loads(resp.read().decode("utf-8"))
            root_paths = {r["path"] for r in roots_data["roots"]}
            self.assertIn(str(self.src.resolve()), root_paths)
            self.assertIn(str(pinned.resolve()), root_paths)

        # Populate test directory
        work = self.src / "barista"
        (work / "shot.png").write_bytes(b"\x89PNG\r\n\x1a\npayload")
        (work / "main.swift").write_text("print(1)\n", encoding="utf-8")
        (work / ".hidden").write_text("secret", encoding="utf-8")
        (work / "subdir").mkdir()

        # /api/fs/list filtering, sorting, hidden toggle, and confinement
        with urllib.request.urlopen(
            urllib.request.Request(f"{base}/api/fs/list?path={urllib.parse.quote(str(work))}&kind=code", headers=headers)
        ) as resp:
            listing = json.loads(resp.read().decode("utf-8"))
            self.assertEqual([e["name"] for e in listing["entries"]], ["main.swift"])

        with urllib.request.urlopen(
            urllib.request.Request(f"{base}/api/fs/list?path={urllib.parse.quote(str(work))}&hidden=1", headers=headers)
        ) as resp:
            listing_all = json.loads(resp.read().decode("utf-8"))
            self.assertIn(".hidden", [e["name"] for e in listing_all["entries"]])

        with self.assertRaises(urllib.error.HTTPError) as ctx_list_bad:
            urllib.request.urlopen(
                urllib.request.Request(f"{base}/api/fs/list?path={urllib.parse.quote(str(self.outside.parent))}", headers=headers)
            )
        self.assertEqual(ctx_list_bad.exception.code, 403)

        # /api/fs/search
        with urllib.request.urlopen(
            urllib.request.Request(f"{base}/api/fs/search?q=main.swift&root={urllib.parse.quote(str(self.src))}", headers=headers)
        ) as resp:
            found = json.loads(resp.read().decode("utf-8"))
            self.assertEqual([e["name"] for e in found["entries"]], ["main.swift"])

        # /api/fs/download streaming and 403 outside root
        with urllib.request.urlopen(
            urllib.request.Request(f"{base}/api/fs/download?path={urllib.parse.quote(str(work / 'shot.png'))}", headers=headers)
        ) as resp:
            self.assertEqual(resp.read(), b"\x89PNG\r\n\x1a\npayload")
        with self.assertRaises(urllib.error.HTTPError) as ctx_dl_bad:
            urllib.request.urlopen(
                urllib.request.Request(f"{base}/api/fs/download?path={urllib.parse.quote(str(self.outside))}", headers=headers)
            )
        self.assertEqual(ctx_dl_bad.exception.code, 403)

        # /api/fs/mkdir
        with urllib.request.urlopen(urllib.request.Request(
            f"{base}/api/fs/mkdir",
            data=json.dumps({"parent": str(work), "name": "uploads"}).encode("utf-8"),
            headers={**headers, "Content-Type": "application/json"},
            method="POST",
        )) as resp:
            mk = json.loads(resp.read().decode("utf-8"))
            self.assertEqual(mk["name"], "uploads")
            self.assertTrue((work / "uploads").is_dir())

        # /api/fs/upload raw binary + traversal strip + auto-suffix
        upload_dir = urllib.parse.quote(str(work / "uploads"))
        req_up1 = urllib.request.Request(
            f"{base}/api/fs/upload?dir={upload_dir}&name={urllib.parse.quote('../../evil/hello.txt')}",
            data=b"hello-v1",
            headers={**headers, "Content-Type": "application/octet-stream"},
            method="POST",
        )
        with urllib.request.urlopen(req_up1) as resp:
            up1 = json.loads(resp.read().decode("utf-8"))
            self.assertEqual(up1["name"], "hello.txt")
            self.assertEqual((work / "uploads" / "hello.txt").read_bytes(), b"hello-v1")

        req_up2 = urllib.request.Request(
            f"{base}/api/fs/upload?dir={upload_dir}&name=hello.txt",
            data=b"hello-v2",
            headers={**headers, "Content-Type": "application/octet-stream"},
            method="POST",
        )
        with urllib.request.urlopen(req_up2) as resp:
            up2 = json.loads(resp.read().decode("utf-8"))
            self.assertEqual(up2["name"], "hello (1).txt")

        # /api/fs/rename
        with urllib.request.urlopen(urllib.request.Request(
            f"{base}/api/fs/rename",
            data=json.dumps({"path": str(work / "uploads" / "hello (1).txt"), "new_name": "renamed.txt"}).encode("utf-8"),
            headers={**headers, "Content-Type": "application/json"},
            method="POST",
        )) as resp:
            ren = json.loads(resp.read().decode("utf-8"))
            self.assertEqual(ren["name"], "renamed.txt")
            self.assertTrue((work / "uploads" / "renamed.txt").is_file())

        # /api/fs/show
        with urllib.request.urlopen(urllib.request.Request(
            f"{base}/api/fs/show",
            data=json.dumps({"path": str(work / "uploads" / "renamed.txt"), "note": "from phone", "from": "iPhone"}).encode("utf-8"),
            headers={**headers, "Content-Type": "application/json"},
            method="POST",
        )) as resp:
            sh = json.loads(resp.read().decode("utf-8"))
            self.assertEqual(sh["item"]["from"], "iPhone")
        shown_items = json.loads(self.shown.read_text(encoding="utf-8"))
        self.assertEqual(shown_items[0]["note"], "from phone")

        # /api/fs/trash
        with urllib.request.urlopen(urllib.request.Request(
            f"{base}/api/fs/trash",
            data=json.dumps({"path": str(work / "uploads" / "renamed.txt")}).encode("utf-8"),
            headers={**headers, "Content-Type": "application/json"},
            method="POST",
        )) as resp:
            tr = json.loads(resp.read().decode("utf-8"))
            self.assertTrue(tr["ok"])
            self.assertFalse((work / "uploads" / "renamed.txt").exists())
            self.assertTrue(Path(tr["trash_path"]).is_file())


if __name__ == "__main__":
    unittest.main()
