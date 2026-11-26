import hashlib
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import oracle_rom_library as lib


def save(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data))


def sha(raw):
    return hashlib.sha256(raw).hexdigest()


class LibraryTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name).resolve()
        self.project = self.root / "My Oracle.yazeproj"
        self.project.mkdir()
        (self.project / "project.yaze").write_text(
            "[files]\nrom_filename=rom\n[workspace]\nproposal_folder=.workspace/proposals\n"
        )
        self.base = self.project / "rom"
        self.base.write_bytes(b"base")
        self.queue = self.project / ".workspace/proposals"
        self.repo = self.root / "oracle"
        self.dev = self.root / "DevBuilds"
        self.stage = self.dev / "oracle-beta-b68.1-proof"
        self.stage.mkdir(parents=True)
        self.pinned = self.stage / "oos168x.sfc"
        self.pinned.write_bytes(b"patched")
        self.manifest = self.stage / "OoS.manifest.json"
        save(
            self.manifest,
            {
                "label": "v0.9.0-b68.1",
                "target_rom": {
                    "source_path": "isolated:oos168x.sfc",
                    "sha256": sha(b"patched"),
                },
            },
        )
        self.binding = self.root / "binding.json"
        save(
            self.binding,
            {
                "repo": str(self.repo),
                "version": 168,
                "project": str(self.project),
                "main_test_rom": str(self.pinned),
                "main_test_rom_sha256": sha(b"patched"),
            },
        )
        self.registry = self.root / "sources.json"
        save(self.registry, {"sources": []})
        self.cache = {}
        self.art = b"\x89PNG\r\n\x1a\nexact visual fixture"
        self.digest = "d" * 64

    def collect(self, live=None):
        return lib.library(self.binding, self.registry, self.cache, live)

    def offer(self):
        png = self.queue / "previews" / "thumb.png"
        png.parent.mkdir(parents=True, exist_ok=True)
        png.write_bytes(self.art)
        draft = self.project / "draft.rom"
        draft.write_bytes(b"base")
        save(
            self.queue / "proposal-queue.json",
            {
                "schema": "yaze.proposal_queue.v1",
                "entries": [
                    {
                        "kind": "workbench",
                        "id": "test-id",
                        "title": "A < B",
                        "candidate_rom_path": "draft.rom",
                        "baseline_rom_path": "rom",
                        "candidate_sha256": sha(b"base"),
                        "baseline_sha256": sha(b"base"),
                        "revision": 1,
                        "revision_sha256": self.digest,
                        "author": "One",
                        "packet_path": "proposal.json",
                        "state": "applied",
                    }
                ],
            },
        )
        save(
            self.queue / "previews" / (self.digest + ".json"),
            {
                "schema": "yaze.proposal-preview.v1",
                "revision_sha256": self.digest,
                "images": [
                    {"file": "thumb.png", "sha256": sha(self.art), "label": "Design"}
                ],
            },
        )
        return draft, png

    def test_offer_is_distinct_from_rom_contents_and_live_unsaved_bytes(self):
        draft, _ = self.offer()
        data = self.collect(
            {
                "status": "online",
                "sessions": [
                    {
                        "rom_path": str(self.base),
                        "loaded": True,
                        "active": True,
                        "rom_sha256": sha(b"unsaved"),
                        "unsaved": True,
                    }
                ],
            }
        )
        row = next(r for r in data["roms"] if r["path"] == str(self.base))
        self.assertFalse(row["live"][0]["sha_matches_file"])
        self.assertIn(str(draft), row["same_bytes"])
        self.assertEqual(
            data["proposals"][0]["bytes"], "Draft matches its baseline byte for byte"
        )
        text = lib.page(data)
        self.assertIn("More → Compare ROMs", text)
        self.assertIn("A &lt; B", text)
        self.assertIn("memory differs from disk", text)
        self.assertIn("My%20Oracle.yazeproj", text)
        self.assertNotIn("My+Oracle", text)

    def test_merge_decision_binds_exact_revision_and_supports_withdrawal(self):
        self.offer()
        receipt = self.queue / "proposal-merge-decisions.json"
        queue = self.queue / "proposal-queue.json"
        before = queue.read_bytes()
        self.assertIsNone(self.collect()["proposals"][0]["merge_decision"])
        self.assertFalse(receipt.exists())
        exact = dict(kind="workbench", id="test-id", revision=1, sha256=self.digest,
                     decided_at="2026-11-23T23:00:00Z", decision="approved_for_merge")
        others = [dict(exact, kind="dungeon"), dict(exact, id="other"),
                  dict(exact, revision=2), dict(exact, sha256="e" * 64)]
        def write(events):
            save(receipt, {"schema": "yaze.proposal_merge_decisions.v1", "decisions": events})
        write(others)
        self.assertIsNone(self.collect()["proposals"][0]["merge_decision"])
        write([exact, *others])
        for hosted in (True, False):
            self.assertEqual(lib.page(self.collect(), hosted).count("Approved for merge"), 2)
        write([exact, dict(exact, decision="withdrawn")])
        data = self.collect()
        self.assertEqual(data["proposals"][0]["merge_decision"]["status"], "withdrawn")
        self.assertIn("Approval withdrawn", lib.page(data))
        self.assertNotIn("Approved for merge", lib.page(data))
        self.assertEqual(before, queue.read_bytes())
        current = json.loads(before)
        current["entries"][0]["revision"] = 3
        save(queue, current)
        self.assertIsNone(self.collect()["proposals"][0]["merge_decision"])
        write([exact, dict(exact, revision=True)])
        self.assertIn("Merge decision records are unavailable", lib.page(self.collect()))

    def test_stale_files_invalidate_fingerprints_and_suppress_art(self):
        draft, png = self.offer()
        self.collect()
        png.write_bytes(b"replacement")
        draft.write_bytes(b"edit")
        data = self.collect()
        self.assertEqual(data["proposals"][0]["artwork"], [])
        self.assertIn("differ from the offer", data["proposals"][0]["bytes"])

    def test_verified_build_label_uses_manifest_even_for_fractional_beta(self):
        data = self.collect()
        target = next(r for r in data["roms"] if r["path"] == str(self.pinned))
        self.assertEqual(target["titles"], ["Main test", "OoS-b68.1"])
        self.pinned.write_bytes(b"other")
        target = next(
            r for r in self.collect()["roms"] if r["path"] == str(self.pinned)
        )
        self.assertNotIn("OoS-b68.1", target["titles"])
        self.assertFalse(target["records"][-1]["match"])

    def test_unavailable_project_keeps_staged_builds_but_hides_old_queue(self):
        self.offer()
        (self.project / "project.yaze").unlink()
        data = self.collect()
        self.assertFalse(data["project_available"])
        self.assertFalse(data["proposals"])
        self.assertIn("OoS-b68.1", lib.page(data))
        self.assertIn("Oracle project unavailable", lib.page(data))

    def test_renderer_retries_only_a_new_input_after_unsupported_layout(self):
        from subprocess import CompletedProcess

        tool = self.root / "renderer"
        tool.write_bytes(b"first version")
        binding = {"z3ed": str(tool)}
        renders = self.root / "render-cache"
        def row():
            return {"sha256": sha(self.base.read_bytes()), "path": str(self.base),
                    "artwork": [], "preview_room": 0x36}
        def render():
            current = row()
            lib.render_main({"roms": [current]}, binding, renders)
            return current

        diagnostic = "Unsupported or malformed expanded dungeon room metadata: unsupported descriptor version"
        with patch.object(lib.subprocess, "run", return_value=CompletedProcess([], 1, diagnostic)) as run:
            self.assertIn("preview unavailable", render()["preview_error"])
            self.assertIn("preview unavailable", render()["preview_error"])
            self.assertEqual(run.call_count, 1)
            self.base.write_bytes(b"replaced ROM")
            render()
            self.assertEqual(run.call_count, 2)
            tool.write_bytes(b"updated executable")
            render()
            self.assertEqual(run.call_count, 3)

        tool.write_bytes(b"newer tool")
        with patch.object(lib.subprocess, "run", return_value=CompletedProcess([], 1, "temporary failure")) as run:
            for _ in range(2):
                with self.assertRaisesRegex(ValueError, "temporary failure"):
                    render()
            self.assertEqual(run.call_count, 2)

        def draw(command, **options):
            output = next(arg.split("=", 1)[1] for arg in command if arg.startswith("--output="))
            Path(output).write_bytes(self.art)
            return CompletedProcess(command, 0, "")
        with patch.object(lib.subprocess, "run", side_effect=draw):
            self.assertEqual(render()["artwork"][0]["sha256"], sha(self.art))

    def test_native_gallery_and_open_use_existing_exact_destinations(self):
        _, png = self.offer()
        flags = [
            "--binding",
            str(self.binding),
            "--sources",
            str(self.registry),
            "--cache",
            str(self.root / "cache"),
        ]
        from types import SimpleNamespace

        with patch("oracle_rom_library.render_main"), patch(
            "yaze_live_status.yaze_live_status", return_value={}
        ), patch(
            "oracle_rom_library.subprocess.run",
            return_value=SimpleNamespace(returncode=0),
        ) as run:
            self.assertEqual(lib.main(flags + ["--gallery"]), 0)
            self.assertEqual(run.call_args.args[0][1:], ["view", str(png)])
            self.assertEqual(lib.main(flags + ["--open"]), 0)
            self.assertEqual(
                run.call_args.args[0],
                ["/usr/bin/open", str(self.root / "cache" / "index.html")],
            )


if __name__ == "__main__":
    unittest.main()
