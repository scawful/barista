#!/usr/bin/env python3
"""Tests for scripts/agent_dispatch.py (provider commands, dry-run dispatch, handoffs, approvals)."""

import importlib.util
import json
import os
import sys
import tempfile
import unittest
from unittest import mock
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "scripts" / "agent_dispatch.py"
sys.path.insert(0, str(SCRIPT.parent))

ENV_KEYS = (
    "BARISTA_HUB_HOME",
    "BARISTA_HUB_SRC",
    "BARISTA_HUB_RUNS_DIR",
    "BARISTA_DISPATCH_ORDER",
    "BARISTA_DISPATCH_NO_LOCAL_PROBE",
    "BARISTA_APPROVALS_DB",
    "AFS_AGENT_APPROVALS_DB",
)


def load_module():
    spec = importlib.util.spec_from_file_location("agent_dispatch_under_test", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class AgentDispatchTests(unittest.TestCase):
    def setUp(self):
        self._env = {k: os.environ.get(k) for k in ENV_KEYS}
        self.temp = tempfile.TemporaryDirectory()
        self.home = Path(self.temp.name) / "home"
        self.src = self.home / "src"
        self.runs = self.home / ".local" / "state" / "barista" / "hub" / "runs"
        self.proj = self.src / "lab" / "demo"
        (self.proj / ".git").mkdir(parents=True)
        os.environ["BARISTA_HUB_HOME"] = str(self.home)
        os.environ["BARISTA_HUB_SRC"] = str(self.src)
        os.environ["BARISTA_HUB_RUNS_DIR"] = str(self.runs)
        os.environ["BARISTA_DISPATCH_NO_LOCAL_PROBE"] = "1"
        self.mod = load_module()

    def tearDown(self):
        for k, v in self._env.items():
            if v is None:
                os.environ.pop(k, None)
            else:
                os.environ[k] = v
        self.temp.cleanup()

    def test_paid_sdk_uses_selected_keychain_entry(self):
        auth = self.mod.barista_gemini_auth
        marker = self.home / ".config/barista/use-gemini-api-keychain"
        marker.parent.mkdir(parents=True)
        marker.touch()
        formats = (b"fixture", b"go-keyring-base64:Zml4dHVyZQ==", b"go-keyring-encoded:66697874757265")
        with mock.patch.dict(os.environ, {"GEMINI_API_KEY": "wrong-fixture"}):
            for raw in formats:
                with mock.patch.object(auth, "keychain_item", return_value=mock.Mock(stdout=raw)):
                    self.assertEqual(auth.sdk_key(), "fixture")
            with mock.patch.object(auth, "keychain_item", side_effect=OSError):
                self.assertFalse(auth.available())
                with self.assertRaises(RuntimeError):
                    auth.sdk_key()

    def test_build_command_for_all_providers(self):
        cwd = str(self.proj)
        cmd_sdk = self.mod.build_command("agy-sdk", "Fix bug", cwd, "r1", self.runs, model="gemini-3.1-pro", mode="interactive")
        self.assertIn("--backend", cmd_sdk)
        self.assertEqual(cmd_sdk[cmd_sdk.index("--backend") + 1], "gemini")
        self.assertIn("--interactive", cmd_sdk)
        self.assertIn("--model", cmd_sdk)

        cmd_local = self.mod.build_command("local", "Summarize", cwd, "r2", self.runs, mode="oneshot", local_backend="ollama")
        self.assertEqual(cmd_local[cmd_local.index("--backend") + 1], "ollama")
        self.assertNotIn("--interactive", cmd_local)

        cmd_agy = self.mod.build_command("agy", "Review", cwd, "r3", self.runs, mode="interactive")
        self.assertIn("--prompt-interactive", cmd_agy)
        cmd_agy_one = self.mod.build_command("agy", "Review", cwd, "r4", self.runs, mode="oneshot")
        self.assertIn("--print", cmd_agy_one)

        cmd_claude = self.mod.build_command("claude", "Audit", cwd, "r5", self.runs, mode="oneshot", model="sonnet")
        self.assertIn("-p", cmd_claude)
        self.assertIn("--model", cmd_claude)

        cmd_codex = self.mod.build_command("codex", "Audit", cwd, "r6", self.runs, mode="oneshot", model="gpt-5")
        self.assertEqual(cmd_codex[1], "exec")
        self.assertIn("-m", cmd_codex)

        cmd_cursor = self.mod.build_command("cursor", "Audit", cwd, "r7", self.runs, mode="oneshot")
        self.assertIn("--print", cmd_cursor)

    def test_resolve_provider_order(self):
        providers = [
            {"id": "agy-sdk", "available": False},
            {"id": "agy", "available": False},
            {"id": "claude", "available": True},
            {"id": "codex", "available": True},
        ]
        chosen, _ = self.mod.resolve_provider("auto", providers)
        self.assertEqual(chosen, "claude")

        os.environ["BARISTA_DISPATCH_ORDER"] = "codex,claude"
        chosen2, _ = self.mod.resolve_provider("auto", providers)
        self.assertEqual(chosen2, "codex")

    def test_dry_run_dispatch_leaves_disk_untouched(self):
        res = self.mod.dispatch(
            provider="claude",
            prompt="Check test suite",
            cwd=str(self.proj),
            mode="oneshot",
            dry_run=True,
        )
        self.assertTrue(res["ok"])
        self.assertTrue(res["dry_run"])
        self.assertEqual(res["run"]["status"], "planned")
        self.assertEqual(res["run"]["provider"], "claude")
        self.assertFalse(self.runs.exists())

    def test_handoff_run_writes_context_handoff_and_plans_target(self):
        self.runs.mkdir(parents=True)
        log_file = self.runs / "src-run-1.log"
        log_file.write_text("line one\nlast important finding\n", encoding="utf-8")
        self.mod.write_run("src-run-1", {
            "run_id": "src-run-1",
            "provider": "agy-sdk",
            "title": "Investigate viewer zoom",
            "cwd": str(self.proj),
            "tmux": "",
            "log_path": str(log_file),
            "status": "done",
        }, runs_dir=self.runs)

        res = self.mod.handoff_run(
            "src-run-1",
            to_provider="codex",
            note="Please write the unit test next.",
            mode="oneshot",
            dry_run=True,
            runs_dir=self.runs,
        )
        self.assertTrue(res["ok"])
        self.assertTrue(res["dry_run"])
        self.assertEqual(res["run"]["provider"], "codex")
        handoff_path = Path(res["handoff_path"])
        self.assertTrue(handoff_path.is_file())
        body = handoff_path.read_text(encoding="utf-8")
        self.assertIn("from_run: src-run-1", body)
        self.assertIn("to_provider: codex", body)
        self.assertIn("Please write the unit test next.", body)
        self.assertIn("last important finding", body)

    def test_decide_approval_validation_and_project_discovery(self):
        with self.assertRaises(ValueError):
            self.mod.decide_approval("../bad", "approve", "ok")
        with self.assertRaises(ValueError):
            self.mod.decide_approval("req_123", "maybe", "ok")
        with self.assertRaises(ValueError):
            self.mod.decide_approval("req_123", "approve", "   ")

        dock_file = self.home / ".config" / "barista" / "dock.json"
        dock_file.parent.mkdir(parents=True)
        pinned_dir = self.home / "notes"
        pinned_dir.mkdir(parents=True)
        dock_file.write_text(json.dumps({
            "pinned": [{"kind": "folder", "title": "Notes", "path": str(pinned_dir)}],
        }), encoding="utf-8")
        projects = self.mod.list_projects()
        names = {p["name"] for p in projects}
        self.assertIn("Notes", names)
        self.assertIn("lab/demo", names)


if __name__ == "__main__":
    unittest.main()
