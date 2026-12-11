#!/usr/bin/env python3
"""Tests for scripts/oracle_binding_sync.py."""

from __future__ import annotations

import importlib.util
import hashlib
import json
import os
import shutil
import socket
import subprocess
import threading
import time
from unittest import mock
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "scripts" / "oracle_binding_sync.py"


def load_module():
    import sys

    spec = importlib.util.spec_from_file_location("oracle_binding_sync", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    # Python 3.9 dataclasses need the module registered before exec_module.
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


class OracleBindingSyncTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.base = Path(self.temp.name)
        self.devbuilds = self.base / "DevBuilds"
        self.devbuilds.mkdir()
        self.binding_path = self.base / "oracle.json"
        self.module = load_module()
        self.module.DEVBUILDS = self.devbuilds
        self.module.BINDING = self.binding_path
        self.module.DOCK = self.base / "dock.json"
        self.module.ROLLBACK = self.base / "rollback"
        self.module.HOME = self.base
        self.module.ORACLE_SYMLINK = self.base / ".yaze/oracle/yaze.app"
        self.module.DEFAULT_PROFILE_HOME = self.base / "profiles/experimental"
        self.module.DEFAULT_PROFILE_HOME.mkdir(parents=True)

    def tearDown(self):
        self.temp.cleanup()

    def make_devbuild(self, beta, payload: bytes) -> Path:
        folder = self.devbuilds / f"oracle-beta-b{beta}-20261118"
        folder.mkdir()
        rom = folder / "oos168x.sfc"
        rom.write_bytes(payload)
        (folder / "README.md").write_text(
            f"# Oracle private beta b{beta}\n- version v0.9.0-b{beta}\n"
        )
        label = f"v0.9.0-b{beta}"
        bps = folder / f"oracle-of-secrets-{label}.bps"
        bps.write_bytes(b"BPSfixture" + payload)
        digest = hashlib.sha256(payload).hexdigest()
        (folder / f"oracle-of-secrets-{label}.manifest.json").write_text(
            json.dumps(
                dict(
                    label=label,
                    target_rom=dict(size=len(payload), sha256=digest),
                    round_trip_verified=True,
                    round_trip_sha256=digest,
                    bps_patch=dict(
                        file=bps.name,
                        size=bps.stat().st_size,
                        sha256=self.module.sha256(bps),
                    ),
                )
            )
        )
        return folder

    def test_list_devbuilds_picks_highest_beta(self):
        self.make_devbuild(66, b"b66")
        self.make_devbuild(67, b"b67")
        found = self.module.list_devbuilds(self.devbuilds)
        self.assertEqual(found[0][0], 67)

    def test_fix_release_survives_editor_refresh_and_prevents_downgrade(self):
        self.prepare_pin()
        self.make_devbuild(101, b"original")
        fixed = self.make_devbuild("101-fix1", b"corrected")
        output = self.base / "beta.json"
        with mock.patch.object(self.module, "editor_candidate", return_value=None):
            self.assertEqual(self.module.editor_context(output), 0)
        self.assertEqual(json.loads(output.read_text()), dict(
            label="b101-fix1", **self.module.published_rom("101-fix1", fixed)
        ))
        self.module.pin_latest({}, True, True)
        saved = json.loads(self.binding_path.read_text())
        self.assertEqual(saved["main_test_label"], "OoS-b101-fix1")
        next(fixed.glob("*.bps")).write_bytes(b"corrupt")
        with self.assertRaisesRegex(ValueError, "refusing downgrade"):
            self.module.latest_publication(saved["main_test_pin"])
        self.assertEqual(self.module.latest_publication(None)[0], 101)

    def test_numbered_fixes_sort_within_their_release(self):
        versions = [102, "101.1", "101-fix10", "101-fix2", 101, "99-fix8"]
        for beta in reversed(versions):
            self.make_devbuild(beta, str(beta).encode())
        self.assertEqual([b for b, _ in self.module.list_devbuilds()], versions)
        parsed = self.module.parse_main_test("--title 'v0.9.0-b101-fix10'")
        self.assertEqual(parsed["beta"], "101-fix10")

    def test_fix_directory_does_not_credit_a_base_manifest(self):
        self.make_devbuild(95, b"published")
        base = self.make_devbuild(101, b"unpatched")
        base.rename(self.devbuilds / "oracle-beta-b101-fix1-20261211")
        self.assertEqual(self.module.latest_publication(None)[0], 95)
        for suffix in ("fix", "fix0", "fix1invalid"):
            self.assertIsNone(self.module.BETA_DIR_RE.match(f"oracle-beta-b101-{suffix}"))

    def test_editor_refresh_follows_publication_and_invalidates_stale_status(self):
        self.prepare_pin()
        binding = {"main_test_pin": {"beta": "72"}}
        self.binding_path.write_text(json.dumps(binding))
        output = self.base / "project workspace" / "oracle-beta-context.json"
        self.make_devbuild(71, b"old")
        published = self.make_devbuild(72, b"current")
        draft = self.make_devbuild(74, b"private")
        next_manifest = next(draft.glob("*.manifest.json"))
        pending = next_manifest.with_suffix(".pending")
        next_manifest.rename(pending)
        with mock.patch.dict(os.environ, {"OOS_GAMEPLAY_SELECTION": str(self.base / "missing")}):
            self.assertEqual(self.module.editor_context(output), 0)
            context = json.loads(output.read_text())
            self.assertEqual(context, dict(label="b72", **self.module.published_rom(72, published)))
            pending.rename(next_manifest)
            self.assertEqual(self.module.editor_context(output), 0)
            self.assertEqual(json.loads(output.read_text())["label"], "b74")
            next_manifest.rename(pending)
            next(published.glob("*.bps")).write_bytes(b"damaged")
            self.assertNotEqual(self.module.editor_context(output), 0)
            error = json.loads(output.read_text())
            self.assertEqual(set(error), {"error"})
            self.assertIn("refusing downgrade", error["error"])
            self.binding_path.unlink()
            self.assertNotEqual(self.module.editor_context(output), 0)
            self.assertIn("No Oracle binding", json.loads(output.read_text())["error"])

    def test_audit_flags_stale_main_test(self):
        old = self.make_devbuild(66, b"old-rom")
        self.make_devbuild(67, b"new-rom")
        repo = self.base / "repo"
        launcher = repo / "Scripts/Mesen2/mesen2_launch_instance.sh"
        launcher.parent.mkdir(parents=True)
        launcher.write_text("#!/bin/bash\n")
        rom_hash = self.module.sha256(old / "oos168x.sfc")
        launch_hash = self.module.sha256(launcher)
        command = self.module.build_main_test_command(
            rom=old / "oos168x.sfc",
            rom_hash=rom_hash,
            launcher=launcher,
            launcher_hash=launch_hash,
            repo=repo,
            title="Oracle main test: v0.9.0-b66",
        )
        binding = {
            "repo": str(repo),
            "version": 168,
            "mesen_app": str(self.base / "missing-mesen.app"),
            "main_test_command": command,
        }
        checks = {c.id: c for c in self.module.audit(binding)}
        self.assertFalse(checks["main_test"].ok)
        self.assertIn("stale", checks["main_test"].title)

    def test_pin_latest_apply_writes_label_and_command(self):
        self.make_devbuild(66, b"old")
        newest = self.make_devbuild(67, b"newest-rom-bytes")
        repo = self.base / "repo"
        launcher = repo / "Scripts/Mesen2/mesen2_launch_instance.sh"
        launcher.parent.mkdir(parents=True)
        launcher.write_text("#!/bin/bash\n")
        # Minimal Open Oracle.command so symlink sync has a target.
        qualified = self.base / ".yaze/qualified/abc123/yaze.app/Contents/MacOS"
        qualified.mkdir(parents=True)
        binary = qualified / "yaze"
        binary.write_bytes(b"fake-yaze")
        binary.chmod(0o755)
        expected = self.module.sha256(binary)
        open_cmd = self.base / "Open Oracle.command"
        open_cmd.write_text(
            "#!/bin/zsh\n"
            f"oracle_app=$HOME/.yaze/qualified/abc123/yaze.app/Contents/MacOS/yaze\n"
            f'if [[ "$oracle_actual" != {expected} ]]; then\n  exit 1\nfi\n'
        )
        # Remap HOME-relative path parser by writing absolute-style path the parser expects.
        open_cmd.write_text(
            "#!/bin/zsh\n"
            "oracle_app=$HOME/.yaze/qualified/abc123/yaze.app/Contents/MacOS/yaze\n"
            f'if [[ "$oracle_actual" != {expected} ]]; then\n  exit 1\nfi\n'
        )
        # Point module HOME so $HOME expansion in parser lands in self.base.
        # The parser concatenates module.HOME + relative path from $HOME/...
        self.module.HOME = self.base
        # Create the same tree under module.HOME
        # already created above under self.base/.yaze/...

        binding = {
            "repo": str(repo),
            "version": 168,
            "project_launcher": str(open_cmd),
            "mesen_app": str(self.base / "Mesen2 OOS.app"),
            "main_test_command": "stale",
        }
        (self.base / "Mesen2 OOS.app/Contents/MacOS").mkdir(parents=True)
        self.binding_path.write_text(json.dumps(binding))
        self.module.ROLLBACK = self.base / "rollback"
        rc = self.module.pin_latest(binding, apply=True, update_dock=False)
        self.assertEqual(rc, 0)
        written = json.loads(self.binding_path.read_text())
        self.assertEqual(written["main_test_label"], "OoS-b67")
        self.assertEqual(written["main_test_rom"], str(newest / "oos168x.sfc"))
        self.assertIn("launch-beta", written["main_test_command"])
        self.assertFalse(self.module.ORACLE_SYMLINK.exists())
        self.assertEqual(
            written["main_test_rom_sha256"], self.module.sha256(newest / "oos168x.sfc")
        )

    def prepare_pin(self):
        repo = self.base / "repo"
        launcher = repo / "Scripts/Mesen2/mesen2_launch_instance.sh"
        launcher.parent.mkdir(parents=True)
        launcher.write_text(
            '#!/bin/bash\nprintf "%s\\n" "$@" > "$ORACLE_OF_SECRETS_ROOT/last-args"\n'
        )
        self.binding_path.write_text(
            json.dumps({"repo": str(repo), "unrelated": {"keep": True}})
        )
        self.module.DOCK.write_text(
            json.dumps(
                {
                    "pinned": [
                        {
                            "kind": "group",
                            "items": [
                                {
                                    "kind": "action",
                                    "title": "Old",
                                    "command": "~/.config/sketchybar/plugins/oracle_triforce.sh launch_main_test",
                                },
                                {
                                    "kind": "action",
                                    "title": "Other",
                                    "command": "/bin/true",
                                },
                            ],
                        }
                    ]
                }
            )
        )
        return repo

    def test_follow_decimal_skip_incomplete_repair_tamper_and_noop(self):
        self.prepare_pin()
        self.make_devbuild(68, b"68")
        patch = self.make_devbuild("68.1", b"68.1")
        incomplete = self.make_devbuild(70, b"70")
        (incomplete / "oos168x.sfc").write_bytes(b"NO")
        self.module.pin_latest({}, True, True)
        current = json.loads(self.binding_path.read_text())
        self.assertEqual(current["main_test_label"], "OoS-b68.1")
        self.assertEqual(
            json.loads(self.module.DOCK.read_text())["pinned"][0]["items"][0]["title"],
            "OoS-b68.1",
        )
        inode = (self.binding_path.stat().st_ino, self.module.DOCK.stat().st_ino)
        backups = list(self.module.ROLLBACK.iterdir())
        self.module.pin_latest({}, True, True)
        self.assertEqual(
            inode, (self.binding_path.stat().st_ino, self.module.DOCK.stat().st_ino)
        )
        self.assertEqual(backups, list(self.module.ROLLBACK.iterdir()))
        (incomplete / "oos168x.sfc").write_bytes(b"70")
        self.module.pin_latest({}, True, True)
        later = json.loads(self.binding_path.read_text())
        self.assertEqual(later["main_test_label"], "OoS-b70")
        self.assertNotEqual(
            current["main_test_pin"]["socket"], later["main_test_pin"]["socket"]
        )
        self.assertNotEqual(
            current["main_test_pin"]["home"], later["main_test_pin"]["home"]
        )
        self.assertEqual(later["unrelated"], {"keep": True})
        with (incomplete / "oos168x.sfc").open("wb") as f:
            f.write(b"XX")
        with self.assertRaisesRegex(ValueError, "refusing downgrade"):
            self.module.launch_beta()
        self.assertFalse((self.base / "repo/last-args").exists())

    def test_launch_guard_profile_seed_and_upgrade_use_separate_instances(self):
        repo = self.prepare_pin()
        seed = self.module.DEFAULT_PROFILE_HOME
        (seed / "Saves").mkdir()
        (seed / "Saves/oos168x.srm").write_bytes(b"first")
        (seed / "settings.json").write_text("{}")
        (seed / "SaveStates").mkdir()
        (seed / "SaveStates/old").write_text("wrong build")
        self.make_devbuild(70, b"70")
        self.assertEqual(self.module.launch_beta(), 0)
        old = json.loads(self.binding_path.read_text())["main_test_pin"]
        old_home = Path(old["home"])
        self.assertEqual((old_home / "Saves/oos168x.srm").read_bytes(), b"first")
        (old_home / "Saves/oos168x.srm").write_bytes(b"later")
        self.make_devbuild(71, b"71")
        self.assertEqual(self.module.launch_beta(), 0)
        args = (repo / "last-args").read_text().splitlines()
        new = json.loads(self.binding_path.read_text())["main_test_pin"]
        self.assertEqual(args[args.index("--title") + 1], "OoS-b71")
        self.assertEqual(args[args.index("--rom") + 1], new["rom_path"])
        self.assertNotIn("--reuse", args)
        self.assertFalse((Path(new["home"]) / "SaveStates").exists())
        self.assertEqual(
            (Path(new["home"]) / "Saves/oos168x.srm").read_bytes(), b"later"
        )
        self.assertEqual((seed / "Saves/oos168x.srm").read_bytes(), b"first")
        (repo / "last-args").unlink()
        with mock.patch.object(self.module, "live_socket_matches", return_value=True):
            self.assertEqual(self.module.launch_beta(), 0)
        self.assertFalse((repo / "last-args").exists())

    def test_refuse_same_build_socket_after_rom_was_manually_swapped(self):
        path = self.base / "info.sock"
        rom = self.base / "rom"
        rom.write_bytes(b"expected")
        with socket.socket(socket.AF_UNIX) as server:
            server.bind(str(path))
            server.listen()

            def serve():
                conn, _ = server.accept()
                with conn:
                    self.assertEqual(
                        conn.makefile("rb").readline(), b'{"type":"ROMINFO"}\n'
                    )
                    conn.sendall(b'{"success":true,"data":{"sha1":"wrong"}}\n')

            thread = threading.Thread(target=serve)
            thread.start()
            with self.assertRaisesRegex(ValueError, "different or unverified"):
                self.module.live_socket_matches(path, rom)
            thread.join()

    def test_stale_socket_requires_age_owner_and_no_open_kernel_handle(self):
        path = self.base / "orphan.sock"
        with socket.socket(socket.AF_UNIX) as owner:
            owner.bind(str(path))
            with self.assertRaises(ConnectionRefusedError):
                self.module.live_socket_matches(path, self.base / "unused-rom")
            old = time.time() - 300
            os.utime(path, (old, old))
            owned = subprocess.CompletedProcess([], 0, f"p7\nn{path} type=STREAM\n", "")
            with mock.patch.object(self.module.subprocess, "run", return_value=owned):
                with self.assertRaisesRegex(ValueError, "Cannot verify"):
                    self.module.live_socket_matches(path, self.base / "unused-rom")
            self.assertTrue(path.exists())
        empty = subprocess.CompletedProcess([], 0, "p7\nn/private/other.sock\n", "")
        with mock.patch.object(self.module.subprocess, "run", return_value=empty):
            self.assertFalse(
                self.module.live_socket_matches(path, self.base / "unused-rom")
            )
        self.assertFalse(path.exists())


if __name__ == "__main__":
    unittest.main()
