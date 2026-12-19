#!/usr/bin/env python3

import datetime as dt
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "scripts" / "task_snapshot.py"


class TaskSnapshotTests(unittest.TestCase):
    def run_snapshot(self, *arguments, env=None):
        result = subprocess.run(
            [sys.executable, str(SCRIPT), *map(str, arguments)],
            check=False,
            capture_output=True,
            text=True,
            env=env,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        return result

    def test_files_provider_normalizes_markdown_org_and_missing_sources(self):
        with tempfile.TemporaryDirectory() as temp_dir:
            root = Path(temp_dir)
            markdown = root / "active.md"
            org = root / "project.org"
            missing = root / "missing.md"
            markdown.write_text(
                """# Tasks

## Active
- [ ] Current task
- [ ] [NEXT] Ship snapshot
- [x] Completed task

## Waiting
- [ ] Await review

## Blocked
- [ ] Need credentials

## Inbox
- [ ] Triage notes
""",
                encoding="utf-8",
            )
            org.write_text(
                """#+title: Project Tasks
* Project
** STARTED Active org task :dev:
** TODO [#A] Follow-up task
** CANCELLED Retired task
""",
                encoding="utf-8",
            )

            first = self.run_snapshot(
                "--source",
                markdown,
                "--sources",
                f"{org}:{missing}",
            )
            snapshot = json.loads(first.stdout)

            self.assertEqual(snapshot["version"], 1)
            self.assertEqual(snapshot["provider"], "files")
            self.assertTrue(snapshot["generated_at"].endswith("Z"))
            self.assertEqual(len(snapshot["sources"]), 3)
            self.assertEqual(snapshot["sources"][2]["error"], "missing")
            self.assertFalse(snapshot["sources"][2]["exists"])

            counts = snapshot["counts"]
            self.assertEqual(counts["total"], 9)
            self.assertEqual(counts["open"], 7)
            self.assertEqual(counts["closed"], 2)
            self.assertEqual(counts["active"], 2)
            self.assertEqual(counts["next"], 1)
            self.assertEqual(counts["waiting"], 1)
            self.assertEqual(counts["blocked"], 1)
            self.assertEqual(counts["todo"], 2)
            self.assertEqual(counts["done"], 1)
            self.assertEqual(counts["cancelled"], 1)

            self.assertEqual(snapshot["focus"]["title"], "Current task")
            self.assertEqual(snapshot["next"]["title"], "Ship snapshot")
            self.assertEqual(snapshot["waiting"]["title"], "Await review")
            self.assertEqual(snapshot["blocked"]["title"], "Need credentials")
            org_active = next(task for task in snapshot["tasks"] if task["title"] == "Active org task")
            self.assertEqual(org_active["state"], "ACTIVE")
            self.assertEqual(org_active["section"], "Project")
            self.assertEqual(len(org_active["id"]), 64)

            second = json.loads(
                self.run_snapshot("--source", markdown, "--source", org).stdout
            )
            first_ids = {task["title"]: task["id"] for task in snapshot["tasks"]}
            second_ids = {task["title"]: task["id"] for task in second["tasks"]}
            for title, identity in second_ids.items():
                self.assertEqual(identity, first_ids[title])

    def test_output_is_atomic_and_stdout_stays_empty(self):
        with tempfile.TemporaryDirectory() as temp_dir:
            root = Path(temp_dir)
            source = root / "tasks.md"
            output = root / "cache" / "snapshot.json"
            source.write_text("## Next\n- [ ] First task\n", encoding="utf-8")

            result = self.run_snapshot("--source", source, "--output", output)
            self.assertEqual(result.stdout, "")
            snapshot = json.loads(output.read_text(encoding="utf-8"))
            self.assertEqual(snapshot["focus"]["title"], "First task")
            self.assertEqual(snapshot["next"], None)
            self.assertEqual(list(output.parent.glob(f".{output.name}.*.tmp")), [])

            source.write_text("## Active\n- [ ] Replacement task\n", encoding="utf-8")
            self.run_snapshot("--source", source, "--output", output)
            replacement = json.loads(output.read_text(encoding="utf-8"))
            self.assertEqual(replacement["focus"]["title"], "Replacement task")

    def test_barista_fields_share_snapshot_process_and_render_focus_state(self):
        with tempfile.TemporaryDirectory() as temp_dir:
            root = Path(temp_dir)
            source = root / "tasks.md"
            output = root / "cache" / "snapshot.json"
            state_file = root / "focus-state.json"
            source.write_text(
                """## Active
- [ ] Current task with a title long enough to require compact rendering

## Next
- [ ] Follow-up

## Waiting
- [ ] Await review
""",
                encoding="utf-8",
            )
            started_at = dt.datetime(2000, 1, 1, tzinfo=dt.timezone.utc)
            ends_at = started_at + dt.timedelta(minutes=25)
            state_file.write_text(
                json.dumps(
                    {
                        "version": 1,
                        "state": "active",
                        "duration_minutes": 25,
                        "started_at": started_at.isoformat().replace("+00:00", "Z"),
                        "ends_at": ends_at.isoformat().replace("+00:00", "Z"),
                    }
                ),
                encoding="utf-8",
            )

            result = self.run_snapshot(
                "--source",
                source,
                "--output",
                output,
                "--barista-fields",
                "--focus-state-file",
                state_file,
            )

            self.assertTrue(output.is_file())
            self.assertEqual(
                result.stdout.splitlines(),
                [
                    "bar\t3",
                    "summary\t3 open · 1 active · 1 next",
                    "focus\tFocus: Current task with a title long enough t…",
                    "next\tNext: Follow-up",
                    "waiting\tWaiting: Await review",
                    "blocked\tBlocked: Clear",
                    "timer\tFocus Session complete · start 25m",
                ],
            )
            snapshot = json.loads(output.read_text(encoding="utf-8"))
            self.assertEqual(
                snapshot["focus"]["title"],
                "Current task with a title long enough to require compact rendering",
            )

    def test_syshelp_is_only_used_when_explicitly_selected(self):
        with tempfile.TemporaryDirectory() as temp_dir:
            root = Path(temp_dir)
            bin_dir = root / "bin"
            bin_dir.mkdir()
            log = root / "syshelp.log"
            payload_file = root / "payload.json"
            task_file = root / "syshelp-tasks.md"
            task_file.write_text("# fixture\n", encoding="utf-8")
            payload_file.write_text(
                json.dumps(
                    {
                        "file": str(task_file),
                        "sections": [
                            {
                                "name": "Active",
                                "tasks": [
                                    {
                                        "line": 4,
                                        "state": "ACTIVE",
                                        "title": "Provider focus",
                                        "open": True,
                                    },
                                    {
                                        "line": 5,
                                        "state": "NEXT",
                                        "title": "Provider next",
                                        "open": True,
                                    },
                                ],
                            },
                            {
                                "name": "Waiting",
                                "tasks": [
                                    {
                                        "line": 8,
                                        "state": "WAITING",
                                        "title": "Provider wait",
                                        "open": True,
                                    }
                                ],
                            },
                        ],
                    }
                ),
                encoding="utf-8",
            )
            syshelp = bin_dir / "syshelp"
            syshelp.write_text(
                """#!/bin/sh
printf '%s\n' "$*" > "$TASK_SNAPSHOT_SYSHELP_LOG"
cat "$TASK_SNAPSHOT_SYSHELP_PAYLOAD"
""",
                encoding="utf-8",
            )
            syshelp.chmod(0o755)
            env = os.environ.copy()
            env["PATH"] = f"{bin_dir}:{env.get('PATH', '')}"
            env["TASK_SNAPSHOT_SYSHELP_LOG"] = str(log)
            env["TASK_SNAPSHOT_SYSHELP_PAYLOAD"] = str(payload_file)

            default_snapshot = json.loads(self.run_snapshot(env=env).stdout)
            self.assertEqual(default_snapshot["provider"], "files")
            self.assertFalse(log.exists())

            explicit = self.run_snapshot("--provider", "syshelp", env=env)
            snapshot = json.loads(explicit.stdout)
            self.assertEqual(log.read_text(encoding="utf-8").strip(), "plan tasks json")
            self.assertEqual(snapshot["provider"], "syshelp")
            self.assertEqual(snapshot["counts"]["total"], 3)
            self.assertEqual(snapshot["focus"]["title"], "Provider focus")
            self.assertEqual(snapshot["next"]["title"], "Provider next")
            self.assertEqual(snapshot["waiting"]["title"], "Provider wait")
            self.assertIsNone(snapshot["blocked"])

            explicit_path = self.run_snapshot(
                "--provider",
                "syshelp",
                "--syshelp-bin",
                syshelp,
                env={**env, "PATH": "/usr/bin:/bin"},
            )
            self.assertEqual(json.loads(explicit_path.stdout)["focus"]["title"], "Provider focus")

    def test_afs_pickup_provider_surfaces_warnings_runtime_handoffs_and_failed_jobs(self):
        with tempfile.TemporaryDirectory() as temp_dir:
            root = Path(temp_dir)
            fake_py = root / "fake_afs_python"
            payload_file = root / "afs_payload.json"
            fake_py.write_text(
                f"""#!{sys.executable}
import os, sys
with open(os.environ["FAKE_AFS_PAYLOAD"], encoding="utf-8") as fh:
    sys.stdout.write(fh.read())
""",
                encoding="utf-8",
            )
            fake_py.chmod(0o755)
            base_env = {
                **os.environ,
                "BARISTA_AFS_PYTHON": str(fake_py),
                "FAKE_AFS_PAYLOAD": str(payload_file),
            }

            # 1. Genuine empty snapshot (zero warnings) renders Clear
            payload_file.write_text(
                json.dumps(
                    {
                        "inbox_path": str(root / "latest.md"),
                        "inbox_present": False,
                        "open_tasks": [],
                        "open_handoffs": [],
                        "queue_requests": [],
                        "active_jobs": [],
                        "warnings": [],
                    }
                ),
                encoding="utf-8",
            )
            empty_fields = self.run_snapshot(
                "--provider", "afs-pickup", "--barista-fields", env=base_env
            ).stdout.splitlines()
            self.assertIn("bar\tClear", empty_fields)
            self.assertIn("summary\t0 open · 0 active · 0 next", empty_fields)

            # 2. Source warning with empty tasks MUST look distinct from genuine empty
            payload_file.write_text(
                json.dumps(
                    {
                        "inbox_path": str(root / "latest.md"),
                        "inbox_present": False,
                        "open_tasks": [],
                        "open_handoffs": [],
                        "queue_requests": [],
                        "active_jobs": [],
                        "warnings": ["handoffs[common]: permission denied"],
                    }
                ),
                encoding="utf-8",
            )
            warn_json = json.loads(
                self.run_snapshot("--provider", "afs-pickup", env=base_env).stdout
            )
            self.assertEqual(warn_json["sources"][0]["runtime"], str(fake_py))
            self.assertEqual(
                warn_json["sources"][0]["warnings"],
                ["handoffs[common]: permission denied"],
            )
            self.assertIn("permission denied", warn_json["sources"][0]["error"])
            warn_fields = self.run_snapshot(
                "--provider", "afs-pickup", "--barista-fields", env=base_env
            ).stdout.splitlines()
            self.assertIn("bar\tTasks !", warn_fields)
            self.assertTrue(
                any(line.startswith("summary\tAFS warning: handoffs[common]:") for line in warn_fields),
                warn_fields,
            )

            # 3. Populated common handoff + failed job + partial warning stays visible
            payload_file.write_text(
                json.dumps(
                    {
                        "inbox_path": str(root / "latest.md"),
                        "inbox_present": True,
                        "open_tasks": [],
                        "open_handoffs": [
                            {
                                "stream_id": "common-handoff-1",
                                "title": "Common Scope Handoff",
                                "scope_id": "common",
                                "revisions": 1,
                                "updated_at": "2026-12-19T00:00:00Z",
                                "unacked": True,
                            }
                        ],
                        "queue_requests": [],
                        "active_jobs": [
                            {"id": "j1", "title": "Queued job", "state": "queue"},
                            {"id": "j2", "title": "Broken nightly", "state": "failed"},
                        ],
                        "warnings": ["tasks: unreadable"],
                    }
                ),
                encoding="utf-8",
            )
            pop_json = json.loads(
                self.run_snapshot("--provider", "afs-pickup", env=base_env).stdout
            )
            self.assertEqual(pop_json["focus"]["title"], "[Handoff · unacked] Common Scope Handoff")
            self.assertEqual(pop_json["blocked"]["title"], "[Job · failed] Broken nightly")
            self.assertEqual(pop_json["sources"][0]["active_jobs_count"], 2)
            self.assertEqual(pop_json["sources"][0]["failed_jobs_count"], 1)
            pop_fields = self.run_snapshot(
                "--provider", "afs-pickup", "--barista-fields", env=base_env
            ).stdout.splitlines()
            self.assertIn("bar\t2", pop_fields)
            self.assertTrue(
                any("1 warning" in line for line in pop_fields),
                pop_fields,
            )


if __name__ == "__main__":
    unittest.main()
