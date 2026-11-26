"""The ROM library asks for editor state without launching or activating Yaze."""

import importlib.util
import json
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
import subprocess
import threading
import unittest
from unittest import mock

script = Path(__file__).resolve().parents[1] / "scripts" / "yaze_live_status.py"
spec = importlib.util.spec_from_file_location("yaze_live_status", script)
live = importlib.util.module_from_spec(spec)
spec.loader.exec_module(live)


def editor_reply(pid):
    return {
        "protocol": "yaze-editor-control/v1",
        "command": "status",
        "status": "ok",
        "state": {
            "pid": pid,
            "session_count": 2,
            "session_id": 1,
            "room": 0x36,
            "rom_path": "/private/draft.sfc",
            "rom_sha256": "a" * 64,
            "sessions": [
                {
                    "session_id": 0,
                    "active": False,
                    "loaded": True,
                    "rom_path": "/original.sfc",
                    "project_path": "",
                    "rom_dirty": False,
                    "unsaved": False,
                },
                {
                    "session_id": 1,
                    "active": True,
                    "loaded": True,
                    "rom_path": "/private/draft.sfc",
                    "project_path": "/private/project.yaze",
                    "rom_dirty": False,
                    "unsaved": True,
                },
            ],
        },
    }


@mock.patch.object(live.sys, "platform", "darwin")
class LiveStatusTest(unittest.TestCase):
    def test_only_pid_owned_loopback_ports(self):
        stdout = "p20\nn*:8080\nn127.0.0.1:9001\np30\nn127.0.0.1:22\np21\nn[::]:8080\n"
        process = subprocess.CompletedProcess([], 0, stdout, "")
        with mock.patch.object(live.subprocess, "run", return_value=process) as run:
            self.assertEqual(live._listeners([20, 21], 0.5), {20: {9001}, 21: set()})
        self.assertIn("-a", run.call_args.args[0])
        self.assertIn("20,21", run.call_args.args[0])

    def test_closed_and_unavailable_are_distinct(self):
        with (
            mock.patch.object(live, "_process_ids", return_value=[]),
            mock.patch.object(live, "_listeners") as listeners,
        ):
            self.assertEqual(live.yaze_live_status()["status"], "closed")
            listeners.assert_not_called()
        with (
            mock.patch.object(live, "_process_ids", return_value=[32]),
            mock.patch.object(live, "_listeners", return_value={32: set()}),
        ):
            self.assertEqual(
                live.yaze_live_status(),
                dict(status="unavailable", sessions=[], unavailable_instances=1),
            )

    def test_partial_when_another_instance_has_no_control(self):
        with (
            mock.patch.object(live, "_process_ids", return_value=[11, 20]),
            mock.patch.object(live, "_listeners", return_value={11: {8080}, 20: set()}),
            mock.patch.object(live, "_snapshot", return_value=editor_reply(11)),
        ):
            state = live.yaze_live_status()
        self.assertEqual(
            (state["status"], state["unavailable_instances"]), ("partial", 1)
        )
        inactive, active = state["sessions"]
        self.assertIsNone(inactive["rom_sha256"])
        self.assertIsNone(inactive["room"])
        self.assertIsNone(inactive["project_path"])
        self.assertEqual(active["rom_sha256"], "a" * 64)
        self.assertTrue(active["unsaved"])
        self.assertFalse(active["rom_dirty"])
        self.assertEqual(active["room"], 0x36)

    def test_pid_mismatch_and_inconsistent_active_path_are_rejected(self):
        reply = editor_reply(12)
        with self.assertRaises(ValueError):
            live._sessions(reply, 99)
        reply["state"]["rom_path"] = "/other.sfc"
        with self.assertRaises(ValueError):
            live._sessions(reply, 12)

    def test_only_read_only_status_goes_over_the_wire(self):
        requests = []

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *_):
                pass

            def do_POST(self):
                body = self.rfile.read(int(self.headers["Content-Length"]))
                requests.append(
                    (self.path, self.headers["X-Yaze-Control"], json.loads(body))
                )
                self.send_response(200)
                self.end_headers()
                self.wfile.write(json.dumps(editor_reply(81)).encode())

        with HTTPServer(("127.0.0.1", 0), Handler) as server:
            thread = threading.Thread(target=server.handle_request, daemon=True)
            thread.start()
            with (
                mock.patch.object(live, "_process_ids", return_value=[81]),
                mock.patch.object(
                    live, "_listeners", return_value={81: {server.server_port}}
                ),
            ):
                self.assertEqual(live.yaze_live_status()["status"], "online")
            thread.join(1)
        self.assertEqual(
            requests, [("/api/v1/editor/control", "1", {"command": "status"})]
        )

    def test_no_loaded_rom_can_still_be_online(self):
        reply = editor_reply(12)
        reply["state"].update(session_count=0, sessions=[])
        self.assertEqual(live._sessions(reply, 12), [])


if __name__ == "__main__":
    unittest.main()
