#!/usr/bin/env python3
"""Tests for scripts/agent_hub.py. Every root is a temp directory."""

from __future__ import annotations

import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import time
import unittest
from datetime import datetime, timedelta
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "scripts" / "agent_hub.py"
ENV_KEYS = (
    "BARISTA_HUB_HOME", "BARISTA_HUB_SRC", "BARISTA_HUB_CONTEXT", "BARISTA_HUB_CLAUDE",
    "BARISTA_HUB_CODEX", "BARISTA_HUB_PLANS", "BARISTA_HUB_APPROVALS", "BARISTA_HUB_CACHE",
    "BARISTA_HUB_CURSOR_USAGE", "BARISTA_HUB_RUNS_DIR", "BARISTA_HUB_ANTIGRAVITY",
    "BARISTA_AGENTS_HOME", "BARISTA_AGENTS_AGY", "BARISTA_AGENTS_NO_LOCAL_PROBE",
    "BARISTA_DISPATCH_NO_LOCAL_PROBE",
    "AFS_AGENT_APPROVALS_DB", "AFS_AGENT_APPROVALS_PATH",
)


def load_module():
    spec = importlib.util.spec_from_file_location("agent_hub", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


class AgentHubTests(unittest.TestCase):
    def setUp(self):
        self._env = {key: os.environ.get(key) for key in ENV_KEYS}
        self.temp = tempfile.TemporaryDirectory()
        self.home = Path(self.temp.name) / "home"
        self.src = self.home / "src"
        self.cache = Path(self.temp.name) / "cache"
        self.home.mkdir()
        self.src.mkdir()
        for key in ENV_KEYS:
            os.environ.pop(key, None)
        os.environ["BARISTA_HUB_HOME"] = str(self.home)
        os.environ["BARISTA_HUB_SRC"] = str(self.src)
        os.environ["BARISTA_HUB_CACHE"] = str(self.cache)
        os.environ["BARISTA_AGENTS_NO_LOCAL_PROBE"] = "1"
        os.environ["BARISTA_DISPATCH_NO_LOCAL_PROBE"] = "1"
        self.hub = load_module()
        self.hub._AGENT_SESSIONS = None

    def tearDown(self):
        for key, value in self._env.items():
            if value is None:
                os.environ.pop(key, None)
            else:
                os.environ[key] = value
        self.temp.cleanup()

    def now_iso(self) -> str:
        return datetime.now().astimezone().isoformat(timespec="seconds")

    def write(self, path: Path, text: str) -> None:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")

    def fixture(self) -> dict:
        moment = datetime.now().astimezone()
        ts = moment.isoformat(timespec="seconds")
        old = (moment - timedelta(days=30)).isoformat(timespec="seconds")
        project = self.home / ".context" / "projects" / "alpha"
        handoff = project / "memory" / "common" / "handoffs" / "stream"
        self.write(handoff / "new.md", "\n".join([
            "---",
            "created_at: 2026-11-20T15:00:00+00:00",
            "agent_name: codex-reviewer",
            "revision_id: rev-new",
            "---",
            "# Newer handoff",
            "",
        ]))
        self.write(handoff / "old.md", "\n".join([
            "created_at: 2020-01-01T00:00:00+00:00",
            "agent_name: claude-writer",
            "# Older handoff",
            "",
        ]))
        self.write(handoff / "open.md", "\n".join([
            "created_at: 2026-11-17T00:00:00+00:00",
            "status: open",
            "# Open handoff",
            "",
        ]))
        self.write(handoff / "receipt.json", json.dumps({"status": "open", "note": "needs review"}))
        self.write(handoff / "acked.md", "\n".join([
            "created_at: 2026-11-19T00:00:00+00:00",
            "agent_name: cursor-helper",
            "revision_id: rev-acked",
            "# Acked handoff",
            "acknowledged_by = [\"sam\"]",
            "",
        ]))
        self.write(handoff / "_events.jsonl", "")
        event_dir = project / "scratchpad" / "handoffs"
        self.write(event_dir / "via-events.md", "\n".join([
            "created_at: 2026-11-18T00:00:00+00:00",
            "revision_id: rev-events",
            "stream_id: stream-events",
            "agent_name: agy-worker",
            "# Event acked",
            "",
        ]))
        self.write(event_dir / "_events.jsonl", json.dumps({
            "kind": "acknowledged", "revision_id": "rev-events", "stream_id": "stream-events",
        }) + "\n")
        # Newest mtime, oldest created_at, so ordering has to trust the file.
        now = time.time()
        os.utime(handoff / "old.md", (now, now))
        os.utime(handoff / "new.md", (now - 86400, now - 86400))
        self.write(self.home / ".context" / "global" / "scratchpad" / "inbox.md", "# Inbox\n")
        self.write(self.src / "lab" / "demo" / ".context" / "scratchpad" / "notes" / "draft.md", "\n".join([
            "status: draft",
            "# Draft note",
            "This needs review before it ships.",
            "",
        ]))
        self.write(self.home / ".claude" / "plans" / "week.md", "# Ship the hub\n")
        self.write(self.home / ".config" / "afs" / "agents" / "approvals.json", json.dumps([
            {"status": "pending", "action": "git_push", "detail": "Push the hub branch",
             "agent": "codex", "timestamp": ts},
            {"status": "rejected", "action": "file_delete", "detail": "no", "timestamp": ts},
        ]))
        os.environ["BARISTA_HUB_APPROVALS"] = str(self.home / ".config" / "afs" / "agents" / "approvals.json")

        usage = {
            "input_tokens": 10, "output_tokens": 2,
            "cache_read_input_tokens": 3, "cache_creation_input_tokens": 4,
            "iterations": [{
                "input_tokens": 10, "output_tokens": 2,
                "cache_read_input_tokens": 3, "cache_creation_input_tokens": 4,
            }],
        }
        def claude_line(message_id, request_id, counts, when):
            return json.dumps({
                "type": "assistant",
                "uuid": message_id,
                "requestId": request_id,
                "timestamp": when,
                "message": {
                    "id": message_id, "model": "claude-test", "role": "assistant",
                    "content": "hello", "usage": counts,
                },
            })

        claude = self.home / ".claude" / "projects" / "demo" / "session.jsonl"
        self.write(claude, "\n".join([
            claude_line("msg_a", "req_a", usage, ts),
            claude_line("msg_a", "req_a", usage, ts),
            claude_line("msg_b", "req_b", {"input_tokens": 7, "output_tokens": 1}, ts),
            claude_line("msg_old", "req_old", {"input_tokens": 1000, "output_tokens": 1000}, old),
        ]) + "\n")
        day = moment.date()
        codex = self.home / ".codex" / "sessions" / f"{day:%Y}" / f"{day:%m}" / f"{day:%d}" / "rollout.jsonl"
        self.write(codex, "\n".join([
            json.dumps({"timestamp": ts, "type": "turn_context", "payload": {"type": "turn_context", "model": "gpt-test"}}),
            json.dumps({"timestamp": ts, "type": "event_msg", "payload": {
                "type": "token_count",
                "info": {
                    "total_token_usage": {"input_tokens": 999999, "output_tokens": 999, "total_tokens": 999999},
                    "last_token_usage": {
                        "input_tokens": 100, "cached_input_tokens": 40,
                        "cache_write_input_tokens": 10, "output_tokens": 5, "total_tokens": 105,
                    },
                },
            }}),
            json.dumps({"timestamp": ts, "type": "event_msg", "payload": {
                "type": "token_count",
                "info": {"last_token_usage": {"input_tokens": 10, "cached_input_tokens": 0, "output_tokens": 1}},
            }}),
        ]) + "\n")
        self.write(self.home / ".cursor" / "usage.json", json.dumps({"records": [
            {"time": ts, "model": "cursor-test", "input": 3, "output": 4, "cache_read": 0, "cache_write": 0},
        ]}))
        return {"ts": ts}

    def test_schema_handoff_order_and_tokens(self):
        self.fixture()
        report = self.hub.build(use_cache=False)
        self.assertEqual(list(report), [
            "generated_at", "afs", "handoffs", "review", "agents", "runs", "providers", "tokens", "errors",
        ])
        self.assertIsInstance(report["runs"], list)
        self.assertIsInstance(report["providers"], list)
        self.assertEqual(list(report["tokens"]), ["today", "week", "by_app", "by_model", "daily"])
        self.assertEqual(list(report["tokens"]["today"]), [
            "input", "output", "cache_read", "cache_write", "total", "cost_usd",
        ])
        self.assertIsNone(report["tokens"]["today"]["cost_usd"])
        self.assertEqual(len(report["tokens"]["daily"]), 14)
        self.assertEqual(
            [row["date"] for row in report["tokens"]["daily"]],
            sorted(row["date"] for row in report["tokens"]["daily"]),
        )
        self.assertIn("T", report["generated_at"])
        self.assertTrue(report["generated_at"][-6] in "+-" or report["generated_at"].endswith("Z"))

        titles = [row["title"] for row in report["handoffs"]]
        self.assertLess(titles.index("Newer handoff"), titles.index("Older handoff"))
        self.assertEqual(report["handoffs"][0]["from"], "codex-reviewer")
        self.assertEqual(report["handoffs"][0]["status"], "")
        acked = {row["title"]: row["status"] for row in report["handoffs"]}
        self.assertEqual(acked["Acked handoff"], "acked")
        self.assertEqual(acked["Event acked"], "acked")
        for row in report["handoffs"] + report["afs"] + report["review"]:
            self.assertTrue(row["path"].startswith("/"), row["path"])

        kinds = {row["title"]: row["kind"] for row in report["afs"]}
        self.assertEqual(kinds["Inbox"], "inbox")
        self.assertEqual(kinds["Draft note"], "note")
        self.assertEqual(kinds["Newer handoff"], "handoff")

        reasons = {row["title"]: row["reason"] for row in report["review"]}
        # Only an explicitly open handoff needs you; one with no status is just listed.
        self.assertEqual(reasons["Open handoff"], "handoff open")
        self.assertNotIn("Newer handoff", reasons)
        self.assertFalse(any(row["path"].endswith("receipt.json") for row in report["review"] + report["handoffs"]),
                         "receipts are neither review nor handoffs")
        self.assertNotIn("Acked handoff", reasons)
        self.assertNotIn("Event acked", reasons)
        self.assertEqual(reasons["Draft note"], "needs review")
        self.assertEqual(reasons["Push the hub branch"], "approval pending: git_push")
        self.assertEqual(reasons["Ship the hub"], "plan from the last 7 days")
        self.assertNotIn("no", reasons)

        today = report["tokens"]["today"]
        # Claude 10+7, Codex uncached 50+10, Cursor 3. The duplicated Claude
        # message and the cumulative Codex total must not be added again.
        self.assertEqual(today["input"], 80)
        self.assertEqual(today["output"], 13)
        self.assertEqual(today["cache_read"], 43)
        self.assertEqual(today["cache_write"], 14)
        self.assertEqual(today["total"], 150)
        apps = {row["app"] for row in report["tokens"]["by_app"]}
        self.assertEqual(apps, {"claude", "codex", "cursor"})
        self.assertEqual(report["errors"], [])
        self.assertFalse((self.home / ".config" / "afs" / "agents" / "approvals.sqlite3").exists())

    def test_token_cache_reuses_bytes_and_keeps_dedup(self):
        moment = datetime.now().astimezone()
        ts = moment.isoformat(timespec="seconds")
        claude = self.home / ".claude" / "projects" / "demo" / "session.jsonl"
        usage = {"input_tokens": 10, "output_tokens": 1, "cache_read_input_tokens": 0, "cache_creation_input_tokens": 0}
        line = json.dumps({
            "type": "assistant", "requestId": "req_a", "timestamp": ts,
            "message": {"id": "msg_a", "model": "claude-test", "role": "assistant", "usage": usage},
        })
        self.write(claude, line + "\n" + line + "\n")
        (self.home / ".codex" / "sessions").mkdir(parents=True)
        self.hub.TOKEN_TTL = 0
        roots = self.hub.Roots()
        errors = []
        first = self.hub.collect_tokens(roots, errors, use_cache=True)
        self.assertEqual(first["today"]["input"], 10)
        self.assertGreater(self.hub.STATS["token_files_opened"], 0)
        second = self.hub.collect_tokens(roots, errors, use_cache=True)
        self.assertEqual(self.hub.STATS["token_files_opened"], 0)
        self.assertEqual(second["today"]["input"], 10)
        extra = json.dumps({
            "type": "assistant", "requestId": "req_b", "timestamp": ts,
            "message": {"id": "msg_b", "model": "claude-test", "role": "assistant", "usage": usage},
        })
        with claude.open("a", encoding="utf-8") as handle:
            handle.write(extra + "\n")
        third = self.hub.collect_tokens(roots, errors, use_cache=True)
        self.assertEqual(third["today"]["input"], 20)
        self.assertGreater(self.hub.STATS["token_files_opened"], 0)
        self.assertEqual(errors, [])

    def test_missing_sources_do_not_crash(self):
        env = os.environ.copy()
        for key in ENV_KEYS:
            env.pop(key, None)
        empty = Path(self.temp.name) / "empty"
        env["BARISTA_HUB_HOME"] = str(empty)
        env["BARISTA_HUB_SRC"] = str(empty / "src")
        env["BARISTA_HUB_CACHE"] = str(empty / "cache")
        proc = subprocess.run(
            [sys.executable, str(SCRIPT)],
            env=env, capture_output=True, text=True, timeout=30, check=False,
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        report = json.loads(proc.stdout)
        self.assertEqual(report["afs"], [])
        self.assertEqual(report["handoffs"], [])
        self.assertEqual(report["tokens"]["today"]["total"], 0)
        blob = " ".join(report["errors"])
        self.assertIn("afs context missing", blob)
        self.assertIn("claude transcripts missing", blob)
        self.assertIn("codex sessions missing", blob)
        self.assertNotIn("plans", blob, "no plans folder is normal, not an error")
        self.assertIn("afs approvals missing", blob)
        outside = [
            path for path in empty.rglob("*")
            if empty / "cache" not in path.parents and path != empty / "cache"
        ]
        self.assertEqual(outside, [])

    def test_session_mapping(self):
        now = 1_700_000_000
        rows = self.hub.map_sessions([
            {"tool": "claude", "title": "Fix the bar", "needs": "Allow the edit?", "working": True, "idle": 0, "target": "pid:9", "cwd": "/work/barista"},
            {"tool": "codex", "title": "Tokens", "needs": "", "working": True, "idle": 3, "target": "app:com.openai.codex", "cwd": "/work/codex", "path": "/tmp/rollout.jsonl"},
            {"tool": "cursor", "title": "Hub", "needs": "", "working": False, "idle": 30, "target": "cursor:/work/barista"},
            {"tool": "agy", "title": "Done task", "detail": "done", "needs": "", "working": False, "idle": 5, "target": "agy:conv-1", "cwd": "/work/agy", "path": "/tmp/agy.jsonl"},
            {"tool": "mystery", "title": "Other", "needs": "", "working": False, "idle": 8, "target": ""},
        ], now=now)
        self.assertEqual([row["status"] for row in rows], ["waiting", "working", "idle", "done", "idle"])
        self.assertEqual([row["app"] for row in rows], ["claude", "codex", "cursor", "agy", "other"])
        self.assertEqual(rows[0]["title"], "Allow the edit?")
        self.assertEqual(rows[0]["name"], "Fix the bar")
        self.assertEqual(rows[0]["needs"], "Allow the edit?")
        self.assertEqual(rows[0]["cwd"], "/work/barista")
        self.assertIn("focus", rows[0]["focus"])
        self.assertEqual(rows[1]["path"], "/tmp/rollout.jsonl")
        self.assertEqual(rows[2]["cwd"], "/work/barista")
        self.assertEqual(rows[2]["path"], "/work/barista")
        self.assertEqual(rows[3]["cwd"], "/work/agy")
        self.assertEqual(rows[3]["path"], "/tmp/agy.jsonl")
        self.assertIn("agy:conv-1", rows[3]["focus"])
        self.assertTrue(rows[0]["updated"].startswith("202"))

    def test_agy_tokens_claude_streaming_delta_and_codex_dedup(self):
        moment = datetime.now().astimezone()
        ts = moment.isoformat(timespec="seconds")
        agy_transcript = self.home / ".gemini" / "antigravity" / "brain" / "conv-1" / ".system_generated" / "logs" / "transcript.jsonl"
        self.write(agy_transcript, "\n".join([
            json.dumps({"step_index": 0, "type": "USER_INPUT", "content": "hi", "created_at": ts}),
            json.dumps({"step_index": 1, "type": "PLANNER_RESPONSE", "model": "gemini-4-neon-xhigh",
                        "input_tokens": 100, "output_tokens": 20, "cache_read_tokens": 500, "created_at": ts}),
            json.dumps({"step_index": 1, "type": "PLANNER_RESPONSE", "model": "gemini-4-neon-xhigh",
                        "input_tokens": 100, "output_tokens": 20, "cache_read_tokens": 500, "created_at": ts}),
        ]) + "\n")

        claude = self.home / ".claude" / "projects" / "demo" / "stream.jsonl"
        self.write(claude, "\n".join([
            json.dumps({"type": "assistant", "requestId": "req_s", "timestamp": ts,
                        "message": {"id": "msg_s", "model": "claude-test", "role": "assistant",
                                    "usage": {"input_tokens": 10, "output_tokens": 1, "cache_read_input_tokens": 0, "cache_creation_input_tokens": 0}}}),
            json.dumps({"type": "assistant", "requestId": "req_s", "timestamp": ts,
                        "message": {"id": "msg_s", "model": "claude-test", "role": "assistant",
                                    "usage": {"input_tokens": 10, "output_tokens": 25, "cache_read_input_tokens": 0, "cache_creation_input_tokens": 0}}}),
        ]) + "\n")

        day = moment.date()
        codex = self.home / ".codex" / "sessions" / f"{day:%Y}" / f"{day:%m}" / f"{day:%d}" / "dedup.jsonl"
        dup_total = {"input_tokens": 100, "cached_input_tokens": 0, "output_tokens": 5, "total_tokens": 105}
        self.write(codex, "\n".join([
            json.dumps({"timestamp": ts, "type": "turn_context", "payload": {"type": "turn_context", "model": "gpt-test"}}),
            json.dumps({"timestamp": ts, "type": "event_msg", "payload": {
                "type": "token_count", "info": {"total_token_usage": dup_total, "last_token_usage": {"input_tokens": 30, "cached_input_tokens": 0, "output_tokens": 4}},
            }}),
            json.dumps({"timestamp": ts, "type": "event_msg", "payload": {
                "type": "token_count", "info": {"total_token_usage": dup_total, "last_token_usage": {"input_tokens": 30, "cached_input_tokens": 0, "output_tokens": 4}},
            }}),
        ]) + "\n")

        self.hub.TOKEN_TTL = 0
        roots = self.hub.Roots()
        errors = []
        tokens = self.hub.collect_tokens(roots, errors, use_cache=True)
        by_app = {row["app"]: row["today"] for row in tokens["by_app"]}
        self.assertEqual(by_app["agy"]["input"], 100)
        self.assertEqual(by_app["agy"]["output"], 20)
        self.assertEqual(by_app["agy"]["cache_read"], 500)
        self.assertEqual(by_app["claude"]["output"], 25)
        self.assertEqual(by_app["codex"]["input"], 30)
        self.assertEqual(by_app["codex"]["output"], 4)
        self.assertIn("gemini-4-neon-xhigh", {row["model"] for row in tokens["by_model"]})

        # Append a new step to Antigravity transcript and ensure incremental scan adds only step 2.
        with agy_transcript.open("a", encoding="utf-8") as handle:
            handle.write(json.dumps({"step_index": 2, "type": "PLANNER_RESPONSE", "model": "gemini-4-neon-xhigh",
                                     "input_tokens": 50, "output_tokens": 10, "cache_read_tokens": 100, "created_at": ts}) + "\n")
        tokens2 = self.hub.collect_tokens(roots, errors, use_cache=True)
        by_app2 = {row["app"]: row["today"] for row in tokens2["by_app"]}
        self.assertEqual(by_app2["agy"]["input"], 150)
        self.assertEqual(by_app2["agy"]["output"], 30)
        self.assertEqual(by_app2["agy"]["cache_read"], 600)
        self.assertEqual(errors, [])

    def test_sdk_run_tokens_sqlite_request_id_and_map_sessions(self):
        import sqlite3
        ts = self.now_iso()
        db_path = self.home / ".config" / "afs" / "agents" / "approvals.sqlite3"
        db_path.parent.mkdir(parents=True, exist_ok=True)
        with sqlite3.connect(db_path) as db:
            db.execute(
                "CREATE TABLE approval_requests "
                "(request_id TEXT PRIMARY KEY, agent TEXT, action TEXT, detail TEXT, status TEXT, created_at TEXT)"
            )
            db.execute(
                "INSERT INTO approval_requests VALUES (?, ?, ?, ?, 'pending', ?)",
                ("req_sqlite_42", "claude", "git_push", "Push release branch", ts),
            )
        os.environ["BARISTA_HUB_APPROVALS"] = str(db_path)

        runs_dir = self.home / ".local" / "state" / "barista" / "hub" / "runs"
        self.write(runs_dir / "run-sdk-1.json", json.dumps({
            "run_id": "run-sdk-1",
            "provider": "agy-sdk",
            "model": "gemini-3.1-pro",
            "status": "waiting",
            "needs": "Waiting for reply",
            "title": "SDK Review",
            "cwd": str(self.src / "barista"),
            "tmux": "barista-run-sdk-1",
            "started_at": ts,
            "updated_at": ts,
            "usage": {
                "prompt_token_count": 40,
                "candidates_token_count": 7,
                "thoughts_token_count": 3,
                "cached_content_token_count": 12,
            },
        }))
        (self.home / ".claude" / "projects").mkdir(parents=True, exist_ok=True)
        (self.home / ".codex" / "sessions").mkdir(parents=True, exist_ok=True)

        report = self.hub.build(use_cache=False)
        approvals = [row for row in report["review"] if row.get("request_id") == "req_sqlite_42"]
        self.assertEqual(len(approvals), 1)
        self.assertEqual(approvals[0]["reason"], "approval pending: git_push")

        by_app = {row["app"]: row["today"] for row in report["tokens"]["by_app"]}
        self.assertEqual(by_app["agy"]["input"], 40)
        self.assertEqual(by_app["agy"]["output"], 10)
        self.assertEqual(by_app["agy"]["cache_read"], 12)
        self.assertEqual(by_app["agy"]["total"], 62)

        mapped = self.hub.map_sessions([{
            "tool": "agy", "title": "SDK Review", "needs": "Waiting for reply",
            "cwd": str(self.src / "barista"), "path": str(runs_dir / "run-sdk-1.log"),
            "idle": 1, "working": False, "run_id": "run-sdk-1", "tmux": "barista-run-sdk-1",
        }])
        self.assertEqual(mapped[0]["run_id"], "run-sdk-1")
        self.assertEqual(mapped[0]["tmux"], "barista-run-sdk-1")


if __name__ == "__main__":
    unittest.main()
