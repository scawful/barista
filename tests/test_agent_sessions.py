#!/usr/bin/env python3

import contextlib
import datetime as dt
import importlib.util
import io
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import time
import unittest


ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "scripts" / "agent_sessions.py"


def write_jsonl(path, *records):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("".join(json.dumps(record) + "\n" for record in records), encoding="utf-8")


class AgentSessionsTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.home = Path(self.temp.name)
        self.config = self.home / "barista-config"
        today = dt.date.today()
        self.codex_day = codex_day = (self.home / ".codex" / "sessions"
                                      / f"{today:%Y}" / f"{today:%m}" / f"{today:%d}")
        resets = int(time.time()) + 3 * 86400
        write_jsonl(
            codex_day / "rollout-main.jsonl",
            {"type": "session_meta", "payload": {"cwd": "/work/oracle-of-secrets", "thread_source": "user"}},
            {"type": "event_msg", "payload": {"rate_limits": {
                "primary": {"used_percent": 88.0, "window_minutes": 10080, "resets_at": resets},
                "secondary": None,
            }}},
        )
        write_jsonl(
            codex_day / "rollout-sub.jsonl",
            {"type": "session_meta", "payload": {"cwd": "/work/oracle-of-secrets", "thread_source": "subagent"}},
        )
        stale = codex_day / "rollout-stale.jsonl"
        write_jsonl(stale, {"type": "session_meta", "payload": {"cwd": "/work/old"}})
        old = time.time() - 3600
        os.utime(stale, (old, old))

        sessions = self.home / ".claude" / "sessions"
        sessions.mkdir(parents=True)
        (sessions / "live.json").write_text(json.dumps({
            "pid": os.getpid(), "sessionId": "cli-live", "name": "Oracle review", "cwd": "/work/oracle",
            "entrypoint": "cli", "status": "busy", "updatedAt": int(time.time() * 1000),
        }), encoding="utf-8")
        (sessions / "dead.json").write_text(json.dumps({
            "pid": 999999, "name": "Gone", "entrypoint": "claude-desktop", "status": "idle",
        }), encoding="utf-8")

        self.transcripts = self.home / ".cursor" / "projects" / "tmp-project" / "agent-transcripts"
        write_jsonl(self.transcripts / "abc" / "abc.jsonl", {"role": "user", "message": {"content": [
            {"type": "text", "text": "<timestamp>x</timestamp>\n<user_query>\nfix the popup lag please\n</user_query>"},
        ]}})

    def tearDown(self):
        self.temp.cleanup()

    def run_script(self, *arguments, extra_env=None):
        env = dict(os.environ, BARISTA_AGENTS_HOME=str(self.home), BARISTA_CONFIG_DIR=str(self.config),
                   BARISTA_AGENT_BADGES_FILE=str(self.home / "badges.json"))
        env.pop("BARISTA_AGENT_SESSION_ROOTS", None)
        env.update(extra_env or {})
        result = subprocess.run([sys.executable, str(SCRIPT), *arguments], capture_output=True,
                                text=True, env=env, check=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result

    def load_module(self):
        os.environ["BARISTA_AGENTS_HOME"] = str(self.home)
        prior_roots = os.environ.pop("BARISTA_AGENT_SESSION_ROOTS", None)
        self.addCleanup(os.environ.pop, "BARISTA_AGENTS_HOME", None)
        if prior_roots is not None:
            self.addCleanup(os.environ.__setitem__, "BARISTA_AGENT_SESSION_ROOTS", prior_roots)
        spec = importlib.util.spec_from_file_location("agent_sessions_under_test", SCRIPT)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        return module

    def test_snapshot_counts_live_sessions_only(self):
        snap = json.loads(self.run_script("json").stdout)
        counts = snap["counts"]
        self.assertEqual(counts["codex"], 1, "subagent and stale rollouts are not sessions")
        self.assertEqual(counts["claude"], 1, "dead pids are not sessions")
        self.assertEqual(counts["cursor"], 1)
        titles = {s["tool"]: s for s in snap["sessions"]}
        self.assertEqual(titles["codex"]["title"], "oracle-of-secrets")
        self.assertEqual(titles["claude"]["target"], f"pid:{os.getpid()}")
        self.assertEqual(titles["cursor"]["title"], "fix the popup lag please")
        self.assertEqual(snap["usage"]["codex"], "7d 12% left")

    def test_quota_uses_freshest_observation_and_reported_window(self):
        module = self.load_module()
        now = time.time()

        def event(age, used, reset=None):
            return {"type": "event_msg", "timestamp": dt.datetime.fromtimestamp(now - age, dt.timezone.utc).isoformat(),
                    "payload": {"rate_limits": {"primary": {"used_percent": used, "window_minutes": 90,
                                                             "resets_at": reset}}}}
        write_jsonl(self.codex_day / "rollout-main.jsonl", event(2, 99.8), event(1, True), event(0, 60, now - 1))
        write_jsonl(self.codex_day / "rollout-sub.jsonl", event(300, 67))
        self.assertEqual(module.codex_usage(now), "90m <1% left")
        self.assertIsNone(module.codex_quota(now + 3601))

    def test_invalid_and_unrelated_quota_are_not_plan_readings(self):
        module = self.load_module()
        write_jsonl(self.codex_day / "rollout-main.jsonl",
                    {"type": "event_msg", "payload": {"rate_limits": {"primary": {"used_percent": 120}}}},
                    {"type": "event_msg", "payload": {"rate_limits": {"limit_id": "other",
                                                                        "primary": {"used_percent": 18}}}},
                    {"type": "response_item", "payload": {"rate_limits": {"primary": {"used_percent": 18}}}})
        self.assertIsNone(module.codex_quota(time.time()))

    def test_resumed_codex_sessions_in_older_day_folders_are_listed(self):
        started = dt.date.today() - dt.timedelta(days=5)
        write_jsonl(
            self.home / ".codex" / "sessions" / f"{started:%Y}" / f"{started:%m}" / f"{started:%d}"
            / "rollout-resumed.jsonl",
            {"type": "session_meta", "payload": {"cwd": "/work/yaze", "thread_source": "user"}},
        )
        snap = json.loads(self.run_script("json").stdout)
        ids = {s["id"] for s in snap["sessions"]}
        self.assertIn("codex:rollout-resumed", ids, "a resumed session writes into its start-day folder")

    def test_archived_chats_are_hidden_and_app_names_win(self):
        archived_rollout = self.codex_day / "rollout-archived.jsonl"
        write_jsonl(archived_rollout, {"type": "session_meta", "payload": {"cwd": "/work/done"}})
        with sqlite3.connect(self.home / ".codex" / "state_5.sqlite") as db:
            db.execute("create table threads (rollout_path text, archived integer, name text)")
            db.executemany("insert into threads values (?, ?, ?)", [
                (str(self.codex_day / "rollout-main.jsonl"), 0, "Oracle Coordinator"),
                (str(archived_rollout), 1, "Finished"),
            ])

        (self.home / ".claude" / "sessions" / "archived.json").write_text(json.dumps({
            "pid": os.getpid(), "sessionId": "cli-archived", "entrypoint": "claude-desktop",
            "status": "idle", "updatedAt": int(time.time() * 1000),
        }), encoding="utf-8")
        desktop = (self.home / "Library" / "Application Support" / "Claude"
                   / "claude-code-sessions" / "account" / "org")
        desktop.mkdir(parents=True)
        (desktop / "local_a.json").write_text(json.dumps(
            {"cliSessionId": "cli-live", "title": "Desktop title", "isArchived": False}), encoding="utf-8")
        (desktop / "local_b.json").write_text(json.dumps(
            {"cliSessionId": "cli-archived", "title": "Archived", "isArchived": True}), encoding="utf-8")

        write_jsonl(self.transcripts / "def" / "def.jsonl", {"role": "user", "message": {"content": []}})
        cursor_db = self.home / "Library" / "Application Support" / "Cursor" / "User" / "globalStorage"
        cursor_db.mkdir(parents=True)
        with sqlite3.connect(cursor_db / "state.vscdb") as db:
            db.execute("create table cursorDiskKV (key text unique, value blob)")
            db.executemany("insert into cursorDiskKV values (?, ?)", [
                ("composerData:abc", json.dumps({"name": "Popup lag"})),
                ("composerData:def", json.dumps({"name": "Done", "isArchived": True})),
            ])

        snap = json.loads(self.run_script("json").stdout)
        self.assertEqual(snap["counts"], {"codex": 1, "claude": 1, "cursor": 1, "agy": 0, "local": 0})
        titles = {s["tool"]: s["title"] for s in snap["sessions"]}
        self.assertEqual(titles, {"codex": "Oracle Coordinator", "claude": "Desktop title",
                                  "cursor": "Popup lag"})

    def test_apply_sets_bar_rows_and_slots_in_one_call(self):
        log = self.home / "sketchybar.log"
        fake = self.home / "sketchybar"
        fake.write_text(f"#!/bin/sh\nprintf '%s\\n' \"$@\" >> {log}\n", encoding="utf-8")
        fake.chmod(0o755)
        self.run_script("apply", extra_env={"BARISTA_SKETCHYBAR_BIN": str(fake), "BARISTA_AGENTS_ROWS": "4"})
        args = log.read_text(encoding="utf-8").splitlines()
        self.assertEqual(args[:3], ["--set", "agents", "label="], "no number while nothing needs you")
        self.assertEqual(args[args.index("agents.tool.codex") + 1], "label=Codex 1 · 7d 12% left")
        self.assertEqual(args[args.index("agents.tool.local") + 1], "label=Local AI")
        self.assertIn("agents.session.4", args)
        session_clicks = [a for a in args if a.startswith("click_script=")]
        self.assertTrue(any("focus 'pid:" in a or f"focus pid:{os.getpid()}" in a for a in session_clicks))
        self.assertTrue(all("popup.drawing=off" in a for a in session_clicks))

        badges = json.loads((self.home / "badges.json").read_text(encoding="utf-8"))
        self.assertEqual(badges["needs"], {}, "running sessions alone badge nothing")
        self.assertLessEqual(abs(badges["updated"] - time.time()), 60)

        dock = {s["id"]: s for s in badges["sessions"]}
        claude = dock["claude:cli-live"]
        self.assertEqual(claude["app"], "com.anthropic.claudefordesktop")
        self.assertTrue(claude["working"], "a busy Claude session is working")
        self.assertIn("focus", claude["focus"])
        self.assertIn(f"pid:{os.getpid()}", claude["focus"])
        self.assertTrue(dock["codex:rollout-main"]["working"], "a rollout written just now is working")
        self.assertEqual(dock["cursor:abc"]["app"], "com.todesktop.230313mzl4w4u92")
        self.assertEqual(badges["usage"], {"com.openai.codex": "7d 12% left"})

    def test_sessions_waiting_on_you_are_flagged_listed_first_and_badged(self):
        hours_ago = time.time() - 7200
        (self.home / ".claude" / "sessions" / "live.json").write_text(json.dumps({
            "pid": os.getpid(), "sessionId": "cli-live", "name": "Oracle review", "entrypoint": "claude-desktop",
            "status": "waiting", "waitingFor": "permission dialog", "updatedAt": int(hours_ago * 1000),
        }), encoding="utf-8")

        def codex_rollout(name, *records):
            path = self.codex_day / name
            write_jsonl(path, {"type": "session_meta", "payload": {"cwd": f"/work/{name}"}}, *records)
            os.utime(path, (hours_ago, hours_ago))

        ask = {"type": "response_item", "payload": {
            "type": "function_call", "name": "request_user_input_async",
            "arguments": json.dumps({"questions": [{"title": "Which ROM should I test?"}]})}}
        reply = {"type": "response_item", "payload": {"type": "message", "role": "user", "content": []}}
        codex_rollout("rollout-asking.jsonl", ask)
        codex_rollout("rollout-answered.jsonl", ask, reply)

        write_jsonl(self.transcripts / "plan" / "plan.jsonl", {"role": "assistant", "message": {"content": [
            {"type": "tool_use", "name": "CreatePlan", "input": {"name": "Dock modes"}},
        ]}})
        os.utime(self.transcripts / "plan" / "plan.jsonl", (hours_ago, hours_ago))

        snap = json.loads(self.run_script("json").stdout)
        needs = {s["id"]: s["needs"] for s in snap["sessions"] if s["needs"]}
        self.assertEqual(needs, {
            "codex:rollout-asking": "Which ROM should I test?",
            "claude:cli-live": "Permission dialog",
            "cursor:plan": "Plan ready: Dock modes",
        })
        ids = [s["id"] for s in snap["sessions"]]
        self.assertNotIn("codex:rollout-answered", ids, "an answered question in a quiet rollout drops out")
        self.assertEqual(set(ids[:3]), set(needs), "sessions that need you come first")
        self.assertEqual(snap["needs"], {"codex": 1, "claude": 1, "cursor": 1, "local": 0, "agy": 0})

        log = self.home / "sketchybar.log"
        fake = self.home / "sketchybar"
        fake.write_text(f"#!/bin/sh\nprintf '%s\\n' \"$@\" >> {log}\n", encoding="utf-8")
        fake.chmod(0o755)
        self.run_script("apply", extra_env={"BARISTA_SKETCHYBAR_BIN": str(fake)})
        args = log.read_text(encoding="utf-8").splitlines()
        self.assertEqual(args[2], "label=3")
        self.assertIn("label=Cursor 2 · 1 need you", args)
        badges = json.loads((self.home / "badges.json").read_text(encoding="utf-8"))
        self.assertEqual(badges["needs"], {"com.openai.codex": 1, "com.anthropic.claudefordesktop": 1,
                                           "com.todesktop.230313mzl4w4u92": 1})
        dock = {s["id"]: s for s in badges["sessions"]}
        self.assertEqual(dock["cursor:plan"]["needs"], "Plan ready: Dock modes")

    def test_malformed_sessions_or_a_missing_bar_still_write_the_dock_feed(self):
        sessions = self.home / ".claude" / "sessions"
        (sessions / "live.json").write_text(json.dumps({
            "pid": os.getpid(), "sessionId": ["not", "a", "string"], "updatedAt": "soon",
        }), encoding="utf-8")
        for name, pid in (("zero", 0), ("group", -1), ("flag", True)):
            (sessions / f"{name}.json").write_text(json.dumps({"pid": pid, "sessionId": name}), encoding="utf-8")
        result = self.run_script("apply", extra_env={"BARISTA_SKETCHYBAR_BIN": str(self.home / "missing")})
        self.assertIn("could not update the bar", result.stderr)
        self.assertNotIn("failed", result.stderr, "a malformed record costs that record, not its tool")
        badges = json.loads((self.home / "badges.json").read_text(encoding="utf-8"))
        claude = [s["id"] for s in badges["sessions"] if s["id"].startswith("claude:")]
        self.assertEqual(claude, [f"claude:{os.getpid()}"], "pids 0, -1, and true are never live")
        self.assertEqual({s["id"].split(":")[0] for s in badges["sessions"]}, {"codex", "cursor", "claude"})

    def test_badges_writes_the_dock_feed_without_touching_the_bar(self):
        log = self.home / "sketchybar.log"
        fake = self.home / "sketchybar"
        fake.write_text(f"#!/bin/sh\nprintf '%s\\n' \"$@\" >> {log}\n", encoding="utf-8")
        fake.chmod(0o755)
        result = self.run_script("badges", extra_env={"BARISTA_SKETCHYBAR_BIN": str(fake)})
        self.assertEqual(result.stdout, "")
        self.assertFalse(log.exists(), "the dock's refresh never redraws the bar")
        badges = json.loads((self.home / "badges.json").read_text(encoding="utf-8"))
        self.assertLessEqual(abs(badges["updated"] - time.time()), 60)
        self.assertIn("claude:cli-live", {s["id"] for s in badges["sessions"]})

    def test_a_failing_source_costs_only_its_own_sessions(self):
        module = self.load_module()

        def claude_sessions():
            raise RuntimeError("format changed")
        error = io.StringIO()
        with contextlib.redirect_stderr(error):
            self.assertEqual(module.guarded(claude_sessions, default=[]), [])
        self.assertIn("claude_sessions failed", error.getvalue())

    def test_managed_run_sessions_include_sdk_and_tmux_targets(self):
        from datetime import datetime
        module = self.load_module()
        now = time.time()
        ts = datetime.now().astimezone().isoformat(timespec="seconds")
        runs_dir = self.home / ".local" / "state" / "barista" / "hub" / "runs"
        runs_dir.mkdir(parents=True)
        log_path = runs_dir / "run-agy.log"
        log_path.write_text("sdk ready\n", encoding="utf-8")
        (runs_dir / "run-agy.json").write_text(json.dumps({
            "run_id": "run-agy",
            "provider": "agy-sdk",
            "model": "gemini-3.1-pro",
            "status": "waiting",
            "needs": "Waiting for follow-up",
            "title": "Check ROM",
            "cwd": str(self.home / "proj"),
            "updated_at": ts,
            "tmux": "barista-run-agy",
            "log_path": str(log_path),
        }), encoding="utf-8")
        (runs_dir / "run-local.json").write_text(json.dumps({
            "run_id": "run-local",
            "provider": "local",
            "backend": "lmstudio",
            "model": "qwen3-8b",
            "status": "working",
            "title": "Refactor helper",
            "cwd": str(self.home / "proj"),
            "updated_at": ts,
            "tmux": "",
            "log_path": "",
        }), encoding="utf-8")
        module.live_tmux_sessions = lambda: {"barista-run-agy"}
        rows = {s["id"]: s for s in module.managed_run_sessions(now)}
        self.assertEqual(set(rows), {"run:run-agy", "run:run-local"})
        self.assertEqual(rows["run:run-agy"]["tool"], "agy")
        self.assertEqual(rows["run:run-agy"]["target"], "tmux:barista-run-agy")
        self.assertEqual(rows["run:run-agy"]["needs"], "Waiting for follow-up")
        self.assertEqual(rows["run:run-agy"]["run_id"], "run-agy")
        self.assertEqual(rows["run:run-local"]["tool"], "local")
        self.assertTrue(rows["run:run-local"]["working"])
        self.assertEqual(rows["run:run-local"]["detail"], "local · qwen3-8b")

    def test_the_newest_codex_database_wins_by_number(self):
        module = self.load_module()
        for version in (5, 10, 9):
            (self.home / ".codex" / f"state_{version}.sqlite").write_bytes(b"")
        seen = []
        module.sqlite_rows = lambda path, query, params: seen.append(path.name) or []
        module.codex_threads(["/rollout"])
        self.assertEqual(seen, ["state_10.sqlite"])

    def test_quiet_transcripts_are_not_working(self):
        quiet = time.time() - 300
        os.utime(self.codex_day / "rollout-main.jsonl", (quiet, quiet))
        snap = json.loads(self.run_script("json").stdout)
        codex = next(s for s in snap["sessions"] if s["tool"] == "codex")
        self.assertFalse(codex["working"])
        self.assertEqual(codex["detail"], "5m")

    def test_antigravity_sessions_subagents_and_questions(self):
        agy = self.home / ".gemini" / "antigravity"
        agy.mkdir(parents=True)
        now_iso = dt.datetime.now(dt.timezone.utc).isoformat()
        old_iso = (dt.datetime.now(dt.timezone.utc) - dt.timedelta(hours=2)).isoformat()
        with sqlite3.connect(agy / "conversation_summaries.db") as db:
            db.execute("""
                create table conversation_summaries (
                    conversation_id text, title text, preview text, status text,
                    not_fully_idle integer, last_modified_time text, workspace_uris text,
                    parent_conversation_id text, nesting_depth integer, killed integer
                )
            """)
            db.executemany(
                "insert into conversation_summaries values (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                [
                    ("conv-parent", "", "Fallback preview title", "CASCADE_RUN_STATUS_RUNNING", 1,
                     now_iso, json.dumps(["file:///Users/scawful/src/lab/barista"]), "", 0, 0),
                    ("conv-sub", "", "Subagent task", "CASCADE_RUN_STATUS_RUNNING", 1,
                     now_iso, json.dumps(["file:///Users/scawful/src/lab/barista"]), "conv-parent", 1, 0),
                    ("conv-wait", "Plan review", "Waiting", "CASCADE_RUN_STATUS_IDLE", 1,
                     old_iso, json.dumps(["file:///Users/scawful/src/hobby/yaze"]), "", 0, 0),
                    ("conv-killed", "Killed", "Gone", "CASCADE_RUN_STATUS_RUNNING", 1,
                     now_iso, "[]", "", 0, 1),
                ],
            )
        ann = agy / "annotations"
        ann.mkdir()
        (ann / "conv-parent.pbtxt").write_text('title:"Barista Improvements" pinned:true', encoding="utf-8")
        write_jsonl(
            agy / "brain" / "conv-wait" / ".system_generated" / "logs" / "transcript.jsonl",
            {"type": "USER_INPUT", "source": "USER_EXPLICIT", "content": "check"},
            {"type": "PLANNER_RESPONSE", "status": "DONE", "tool_calls": [
                {"name": "ask_question", "args": {"questions": [{"question": "Pick option 1 or 2?"}]}}
            ]},
        )
        old_ts = time.time() - 7200
        os.utime(agy / "brain" / "conv-wait" / ".system_generated" / "logs" / "transcript.jsonl", (old_ts, old_ts))

        snap = json.loads(self.run_script("json").stdout)
        self.assertEqual(snap["counts"]["agy"], 2)
        self.assertEqual(snap["needs"]["agy"], 1)
        agy_sessions = {s["id"]: s for s in snap["sessions"] if s["tool"] == "agy"}
        self.assertNotIn("agy:conv-sub", agy_sessions)
        self.assertNotIn("agy:conv-killed", agy_sessions)
        parent = agy_sessions["agy:conv-parent"]
        self.assertEqual(parent["title"], "Barista Improvements")
        self.assertEqual(parent["detail"], "1 subagent")
        self.assertTrue(parent["working"])
        self.assertEqual(parent["cwd"], "/Users/scawful/src/lab/barista")
        waiting = agy_sessions["agy:conv-wait"]
        self.assertEqual(waiting["needs"], "Pick option 1 or 2?")
        self.assertEqual(waiting["cwd"], "/Users/scawful/src/hobby/yaze")

        self.run_script("badges")
        badges = json.loads((self.home / "badges.json").read_text(encoding="utf-8"))
        self.assertEqual(badges["needs"]["com.google.antigravity"], 1)

    def _write_agy_db(self, root: Path, rows: list[tuple]) -> None:
        root.mkdir(parents=True, exist_ok=True)
        with contextlib.closing(sqlite3.connect(root / "conversation_summaries.db")) as db:
            db.execute("""
                create table conversation_summaries (
                    conversation_id text, title text, preview text, status text,
                    not_fully_idle integer, last_modified_time text, workspace_uris text,
                    parent_conversation_id text, nesting_depth integer, killed integer
                )
            """)
            db.executemany(
                "insert into conversation_summaries values (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                rows,
            )
            db.commit()

    def test_session_roots_kind_prefixed_overrides_defaults(self):
        now_iso = dt.datetime.now(dt.timezone.utc).isoformat()
        today = dt.date.today()
        alt = self.home / "alt-roots"

        alt_agy = alt / "agy-store"
        self._write_agy_db(alt_agy, [
            ("conv-alt", "Alt Agy", "Running", "CASCADE_RUN_STATUS_RUNNING", 1,
             now_iso, json.dumps(["file:///work/alpha"]), "", 0, 0),
        ])
        alt_codex = alt / "codex-store"
        alt_rollout = alt_codex / "sessions" / f"{today:%Y}" / f"{today:%m}" / f"{today:%d}" / "rollout-alt.jsonl"
        resets = int(time.time()) + 3600
        write_jsonl(
            alt_rollout,
            {"type": "session_meta", "payload": {"cwd": "/work/beta", "thread_source": "user"}},
            {"type": "event_msg", "payload": {"rate_limits": {
                "primary": {"used_percent": 25.0, "window_minutes": 300, "resets_at": resets},
            }}},
        )
        with contextlib.closing(sqlite3.connect(alt_codex / "state_2.sqlite")) as db:
            db.execute("create table threads (rollout_path text, archived integer, name text)")
            db.execute("insert into threads values (?, ?, ?)", (str(alt_rollout), 0, "Alt Codex"))
            db.commit()

        alt_claude = alt / "claude-store"
        alt_claude.mkdir(parents=True)
        (alt_claude / "session.json").write_text(json.dumps({
            "pid": os.getpid(), "sessionId": "alt-cli", "name": "Alt Claude",
            "cwd": "/work/gamma", "entrypoint": "cli", "status": "busy",
            "updatedAt": int(time.time() * 1000),
        }), encoding="utf-8")

        alt_cursor = alt / "cursor-store"
        write_jsonl(
            alt_cursor / "proj-a" / "agent-transcripts" / "cur-alt.jsonl",
            {"role": "user", "message": {"content": [{"type": "text", "text": "<user_query>Alt Cursor</user_query>"}]}},
        )

        alt_runs = alt / "runs-store"
        alt_runs.mkdir(parents=True)
        (alt_runs / "run-1.json").write_text(json.dumps({
            "run_id": "run-alt", "provider": "local", "backend": "lmstudio",
            "model": "qwen", "status": "working", "title": "Alt Run",
            "cwd": "/work/delta", "updated_at": now_iso,
        }), encoding="utf-8")

        roots_env = os.pathsep.join([
            f"antigravity={alt_agy}",
            f"codex={alt_codex}",
            f"claude={alt_claude}",
            f"cursor={alt_cursor}",
            f"runs={alt_runs}",
        ])
        snap = json.loads(self.run_script("json", extra_env={"BARISTA_AGENT_SESSION_ROOTS": roots_env}).stdout)
        self.assertEqual(snap["counts"], {"codex": 1, "claude": 1, "cursor": 1, "agy": 1, "local": 1})
        by_id = {s["id"]: s["title"] for s in snap["sessions"]}
        self.assertEqual(by_id, {
            "agy:conv-alt": "Alt Agy",
            "codex:rollout-alt": "Alt Codex",
            "claude:alt-cli": "Alt Claude",
            "cursor:cur-alt": "Alt Cursor",
            "run:run-alt": "Alt Run",
        })
        self.assertEqual(snap["usage"]["codex"], "5h 75% left")

    def test_session_roots_plain_paths_auto_detect_and_deduplicate(self):
        now_iso = dt.datetime.now(dt.timezone.utc).isoformat()
        today = dt.date.today()
        alt = self.home / "plain-roots"

        agy_dir = alt / "one"
        self._write_agy_db(agy_dir, [
            ("conv-plain", "Plain Agy", "", "CASCADE_RUN_STATUS_RUNNING", 1, now_iso, "[]", "", 0, 0),
        ])
        codex_sessions_dir = alt / "two" / "sessions"
        write_jsonl(
            codex_sessions_dir / f"{today:%Y}" / f"{today:%m}" / f"{today:%d}" / "rollout-plain.jsonl",
            {"type": "session_meta", "payload": {"cwd": "/work/plain-codex", "thread_source": "user"}},
        )
        claude_dir = alt / "three"
        claude_dir.mkdir(parents=True)
        (claude_dir / "live.json").write_text(json.dumps({
            "pid": os.getpid(), "sessionId": "plain-claude", "name": "Plain Claude",
            "status": "idle", "updatedAt": int(time.time() * 1000),
        }), encoding="utf-8")
        cursor_dir = alt / "four"
        write_jsonl(
            cursor_dir / "proj-x" / "agent-transcripts" / "plain-cur.jsonl",
            {"role": "user", "message": {"content": [{"type": "text", "text": "<user_query>Plain Cursor</user_query>"}]}},
        )
        runs_dir = alt / "five"
        runs_dir.mkdir(parents=True)
        (runs_dir / "r.json").write_text(json.dumps({
            "run_id": "plain-run", "provider": "local", "status": "working",
            "title": "Plain Run", "updated_at": now_iso,
        }), encoding="utf-8")
        empty_dir = alt / "empty"
        empty_dir.mkdir(parents=True)

        roots_env = os.pathsep.join([
            str(agy_dir),
            str(agy_dir),
            str(codex_sessions_dir),
            str(claude_dir),
            str(cursor_dir),
            str(runs_dir),
            str(empty_dir),
            str(alt / "missing"),
        ])
        result = self.run_script("json", extra_env={"BARISTA_AGENT_SESSION_ROOTS": roots_env})
        self.assertEqual(result.stderr, "")
        snap = json.loads(result.stdout)
        self.assertEqual(snap["counts"], {"codex": 1, "claude": 1, "cursor": 1, "agy": 1, "local": 1})
        self.assertEqual(
            {s["id"] for s in snap["sessions"]},
            {"agy:conv-plain", "codex:rollout-plain", "claude:plain-claude", "cursor:plain-cur", "run:plain-run"},
        )

    def test_session_roots_multiple_same_kind_precedence_and_isolation(self):
        now_iso = dt.datetime.now(dt.timezone.utc).isoformat()
        first = self.home / "agy-first"
        second = self.home / "agy-second"
        self._write_agy_db(first, [
            ("shared", "First Wins", "", "CASCADE_RUN_STATUS_RUNNING", 1, now_iso, "[]", "", 0, 0),
            ("only-1", "Only First", "", "CASCADE_RUN_STATUS_RUNNING", 1, now_iso, "[]", "", 0, 0),
        ])
        self._write_agy_db(second, [
            ("shared", "Second Loses", "", "CASCADE_RUN_STATUS_RUNNING", 1, now_iso, "[]", "", 0, 0),
            ("only-2", "Only Second", "", "CASCADE_RUN_STATUS_RUNNING", 1, now_iso, "[]", "", 0, 0),
        ])
        roots_env = os.pathsep.join([f"agy={first}", f"agy={second}"])
        snap = json.loads(self.run_script("json", extra_env={"BARISTA_AGENT_SESSION_ROOTS": roots_env}).stdout)
        self.assertEqual(snap["counts"], {"codex": 0, "claude": 0, "cursor": 0, "agy": 3, "local": 0})
        self.assertEqual(
            {s["id"]: s["title"] for s in snap["sessions"]},
            {"agy:shared": "First Wins", "agy:only-1": "Only First", "agy:only-2": "Only Second"},
        )
        self.assertIsNone(snap["codex_quota"])

    def test_session_roots_blank_preserves_defaults_and_unknown_kind_warns(self):
        for blank in ("", f"  {os.pathsep}  "):
            snap = json.loads(self.run_script("json", extra_env={"BARISTA_AGENT_SESSION_ROOTS": blank}).stdout)
            self.assertEqual(snap["counts"], {"codex": 1, "claude": 1, "cursor": 1, "agy": 0, "local": 0})

        alt_agy = self.home / "agy-only"
        now_iso = dt.datetime.now(dt.timezone.utc).isoformat()
        self._write_agy_db(alt_agy, [
            ("c1", "Valid", "", "CASCADE_RUN_STATUS_RUNNING", 1, now_iso, "[]", "", 0, 0),
        ])
        roots_env = os.pathsep.join([f"unknown={self.home / 'nope'}", f"agy={alt_agy}"])
        result = self.run_script("json", extra_env={"BARISTA_AGENT_SESSION_ROOTS": roots_env})
        self.assertIn("unknown session root kind: unknown", result.stderr)
        snap = json.loads(result.stdout)
        self.assertEqual(snap["counts"], {"codex": 0, "claude": 0, "cursor": 0, "agy": 1, "local": 0})


if __name__ == "__main__":
    unittest.main()
