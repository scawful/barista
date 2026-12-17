#!/usr/bin/env python3

import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
CLI = ROOT / "bin" / "barista-state"


class BaristaStateTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.state = self.root / "state.json"

    def tearDown(self):
        self.temp.cleanup()

    def run_cli(self, *args, stdin_text=None, state_file=None, extra_env=None):
        target = self.state if state_file is None else state_file
        env = dict(os.environ)
        env.update(extra_env or {})
        return subprocess.run(
            [str(CLI), "--file", str(target), *args],
            input=stdin_text,
            capture_output=True,
            text=True,
            env=env,
            check=False,
        )

    def test_get_missing_file_and_key_with_and_without_default(self):
        res = self.run_cli("get", "profile")
        self.assertEqual(res.returncode, 1)
        self.assertEqual(res.stdout, "")
        self.assertFalse(self.state.exists())

        res = self.run_cli("get", "profile", "--default", '"minimal"')
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(json.loads(res.stdout), "minimal")

        res = self.run_cli("get", "widgets.agents", "--default", "false")
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIs(json.loads(res.stdout), False)

        bad_default = self.run_cli("get", "profile", "--default", "not-json")
        self.assertEqual(bad_default.returncode, 2)

    def test_set_get_delete_and_missing_parent_dir(self):
        nested = self.root / "deep" / "nested" / "state.json"
        res = self.run_cli("set", "appearance.bar_height", "32", state_file=nested)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertTrue(nested.is_file())
        self.assertEqual(stat.S_IMODE(nested.stat().st_mode), 0o600)
        lock_file = Path(f"{nested}.lock")
        self.assertTrue(lock_file.is_file())
        self.assertEqual(stat.S_IMODE(lock_file.stat().st_mode), 0o600)

        res = self.run_cli("set", "profile", "work", "--string", state_file=nested)
        self.assertEqual(res.returncode, 0, res.stderr)
        res = self.run_cli("set", "--string", "appearance.label", "--", "-leading", state_file=nested)
        self.assertEqual(res.returncode, 0, res.stderr)
        res = self.run_cli("set", "appearance.bar_y_offset", "-2.5", state_file=nested)
        self.assertEqual(res.returncode, 0, res.stderr)

        # Replace non-dict intermediate cleanly.
        self.assertEqual(self.run_cli("set", "modes", "[]", state_file=nested).returncode, 0)
        self.assertEqual(
            self.run_cli("set", "modes.window_manager", '"disabled"', state_file=nested).returncode,
            0,
        )

        self.assertEqual(json.loads(self.run_cli("get", "appearance.bar_height", state_file=nested).stdout), 32)
        self.assertEqual(json.loads(self.run_cli("get", "profile", state_file=nested).stdout), "work")
        self.assertEqual(json.loads(self.run_cli("get", "appearance.label", state_file=nested).stdout), "-leading")
        self.assertEqual(json.loads(self.run_cli("get", "appearance.bar_y_offset", state_file=nested).stdout), -2.5)
        self.assertEqual(json.loads(self.run_cli("get", "modes.window_manager", state_file=nested).stdout), "disabled")

        # Delete existing and missing keys.
        self.assertEqual(self.run_cli("delete", "appearance.label", state_file=nested).returncode, 0)
        self.assertEqual(self.run_cli("get", "appearance.label", state_file=nested).returncode, 1)
        self.assertEqual(self.run_cli("delete", "appearance.does_not_exist", state_file=nested).returncode, 0)
        self.assertEqual(
            self.run_cli("delete", "a.b", state_file=self.root / "absent-dir" / "state.json").returncode,
            0,
        )
        self.assertFalse((self.root / "absent-dir").exists())

        # Invalid JSON and empty dotted key segments are rejected without touching the file.
        before = nested.read_bytes()
        self.assertEqual(self.run_cli("set", "bad", "{oops", state_file=nested).returncode, 2)
        self.assertEqual(self.run_cli("set", "a..b", "1", state_file=nested).returncode, 2)
        self.assertEqual(self.run_cli("set", "", "1", state_file=nested).returncode, 2)
        self.assertEqual(nested.read_bytes(), before)

    def test_merge_arg_and_stdin_and_mode_preservation(self):
        self.state.write_text(json.dumps({"a": {"keep": 1, "over": "old"}, "top": True}), encoding="utf-8")
        os.chmod(self.state, 0o644)

        res = self.run_cli("merge", '{"a": {"over": "new", "add": 2}}')
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(stat.S_IMODE(self.state.stat().st_mode), 0o644)

        res = self.run_cli("merge", "--stdin", stdin_text='{"b": [1, 2], "a": {"add": 3}}\n')
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(
            json.loads(self.state.read_text(encoding="utf-8")),
            {"a": {"keep": 1, "over": "new", "add": 3}, "top": True, "b": [1, 2]},
        )

        # Reject non-object merge and conflicting args.
        self.assertEqual(self.run_cli("merge", "[1, 2]").returncode, 2)
        self.assertEqual(self.run_cli("merge").returncode, 2)
        self.assertEqual(self.run_cli("merge", "--stdin", "{}", stdin_text="{}").returncode, 2)

    def test_corrupt_non_empty_json_backed_up_on_write_and_empty_not_backed_up(self):
        raw_corrupt = b"{broken json\xff\n"
        self.state.write_bytes(raw_corrupt)
        bak = Path(f"{self.state}.bak")

        # Read-only get fails without mutating or creating .bak.
        get_res = self.run_cli("get", "profile")
        self.assertEqual(get_res.returncode, 1)
        self.assertFalse(bak.exists())
        self.assertEqual(self.state.read_bytes(), raw_corrupt)

        # Write backs up raw bytes and recovers cleanly.
        set_res = self.run_cli("set", "profile", '"work"')
        self.assertEqual(set_res.returncode, 0, set_res.stderr)
        self.assertIn("backed up", set_res.stderr)
        self.assertEqual(bak.read_bytes(), raw_corrupt)
        self.assertEqual(stat.S_IMODE(bak.stat().st_mode), 0o600)
        self.assertEqual(json.loads(self.state.read_text(encoding="utf-8")), {"profile": "work"})

        # Non-object top-level JSON is also backed up.
        bak.unlink()
        self.state.write_text("[1, 2, 3]\n", encoding="utf-8")
        res = self.run_cli("merge", '{"ok": true}')
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(bak.read_text(encoding="utf-8"), "[1, 2, 3]\n")
        self.assertEqual(json.loads(self.state.read_text(encoding="utf-8")), {"ok": True})

        # Empty/whitespace file does not create .bak.
        bak.unlink()
        self.state.write_text("   \n", encoding="utf-8")
        res = self.run_cli("set", "fresh", "true")
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertFalse(bak.exists())
        self.assertEqual(json.loads(self.state.read_text(encoding="utf-8")), {"fresh": True})

    def test_concurrent_multiprocess_writes_lose_no_updates(self):
        workers = 8
        keys_per_worker = 20
        worker_code = """
import subprocess, sys
cli, state, wid, count = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4])
for i in range(count):
    res = subprocess.run(
        [cli, "--file", state, "set", f"items.w{wid}_k{i}", str(wid * 100 + i)],
        capture_output=True, text=True, check=False,
    )
    if res.returncode != 0:
        sys.stderr.write(res.stderr)
        sys.exit(res.returncode)
"""
        procs = [
            subprocess.Popen(
                [sys.executable, "-c", worker_code, str(CLI), str(self.state), str(wid), str(keys_per_worker)],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
            )
            for wid in range(workers)
        ]
        for proc in procs:
            _, stderr = proc.communicate(timeout=30)
            self.assertEqual(proc.returncode, 0, stderr)

        data = json.loads(self.state.read_text(encoding="utf-8"))
        items = data["items"]
        self.assertEqual(len(items), workers * keys_per_worker)
        for wid in range(workers):
            for idx in range(keys_per_worker):
                self.assertEqual(items[f"w{wid}_k{idx}"], wid * 100 + idx)

        leftover_tmps = list(self.root.glob(".state.json.*.tmp"))
        self.assertEqual(leftover_tmps, [])

    def test_wired_shell_writers(self):
        cfg = self.root / "cfg"
        cfg.mkdir()
        bin_dir = self.root / "bin"
        bin_dir.mkdir()
        sketchy_log = self.root / "sketchybar.log"
        sketchy = bin_dir / "sketchybar"
        sketchy.write_text(f"#!/usr/bin/env bash\nprintf '%s\\n' \"$*\" >> {sketchy_log}\n", encoding="utf-8")
        sketchy.chmod(0o755)
        env = dict(
            os.environ,
            PATH=f"{bin_dir}:{os.environ.get('PATH', '')}",
            BARISTA_CONFIG_DIR=str(cfg),
            CONFIG_DIR=str(cfg),
            BARISTA_NO_RELOAD="1",
        )

        # set_appearance.sh
        res = subprocess.run(
            [str(ROOT / "scripts" / "set_appearance.sh"), "--height", "34", "--scale", "1.25",
             "--y-offset", "-2", "--theme", "mocha"],
            env=env, capture_output=True, text=True, check=False,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        bad = subprocess.run(
            [str(ROOT / "scripts" / "set_appearance.sh"), "--height", "nope"],
            env=env, capture_output=True, text=True, check=False,
        )
        self.assertEqual(bad.returncode, 1)
        self.assertIn("Invalid value for bar_height", bad.stderr)

        # set_space_icon.sh (set UTF-8 glyph + delete via none/NULL)
        for args in (("1", "󰇮"), ("2", "A"), ("2", "none"), ("3", "NULL")):
            res = subprocess.run(
                [str(ROOT / "scripts" / "set_space_icon.sh"), *args],
                env=env, capture_output=True, text=True, check=False,
            )
            self.assertEqual(res.returncode, 0, res.stderr)

        # plugins/set_integration_enabled.sh
        for args in (("emacs", "on"), ("music", "off")):
            res = subprocess.run(
                [str(ROOT / "plugins" / "set_integration_enabled.sh"), *args],
                env=env, capture_output=True, text=True, check=False,
            )
            self.assertEqual(res.returncode, 0, res.stderr)

        # scripts/set_mode.sh
        res = subprocess.run(
            [str(ROOT / "scripts" / "set_mode.sh"), "work", "disabled"],
            env=env, capture_output=True, text=True, check=False,
        )
        self.assertEqual(res.returncode, 0, res.stderr)

        data = json.loads((cfg / "state.json").read_text(encoding="utf-8"))
        self.assertEqual(data["appearance"], {
            "bar_height": 34,
            "widget_scale": 1.25,
            "bar_y_offset": -2.0,
            "theme": "mocha",
        })
        self.assertEqual(data["space_icons"], {"1": "󰇮"})
        self.assertIs(data["integrations"]["emacs"]["enabled"], True)
        self.assertIs(data["integrations"]["music"]["enabled"], False)
        self.assertEqual(data["profile"], "work")
        self.assertEqual(data["modes"]["window_manager"], "disabled")
        self.assertIs(data["toggles"]["yabai_shortcuts"], False)

        # set_mode.sh without WM mode updates only profile.
        res = subprocess.run(
            [str(ROOT / "scripts" / "set_mode.sh"), "minimal"],
            env=env, capture_output=True, text=True, check=False,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        data = json.loads((cfg / "state.json").read_text(encoding="utf-8"))
        self.assertEqual(data["profile"], "minimal")
        self.assertEqual(data["modes"]["window_manager"], "disabled")

        # set_mode.sh still fails if state.json does not exist.
        missing_env = dict(env, BARISTA_STATE_FILE=str(self.root / "missing.json"))
        res = subprocess.run(
            [str(ROOT / "scripts" / "set_mode.sh"), "minimal"],
            env=missing_env, capture_output=True, text=True, check=False,
        )
        self.assertEqual(res.returncode, 1)


if __name__ == "__main__":
    unittest.main()
