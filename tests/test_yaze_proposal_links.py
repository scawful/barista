import base64
import json
import sys
import tempfile
import unittest
from html.parser import HTMLParser
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import yaze_proposal_links as links


class Download(HTMLParser):
    attrs = {}

    def handle_starttag(self, tag, attrs):
        if tag == "a" and "download" in dict(attrs):
            self.attrs = dict(attrs)


class ProposalLinksTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name).resolve()
        self.cache = root / "cache"
        self.project = root / "Oracle & Co.yazeproj" / "project.yaze"
        self.project.parent.mkdir()
        self.project.touch()
        self.queue = self.project.parent / ".workspace/proposals"
        self.queue.mkdir(parents=True)
        self.row = {
            "kind": "workbench",
            "id": "my-draft",
            "revision": 1,
            "revision_sha256": "f" * 64,
            "title": "Zora / Temple: $036 -> $020",
        }
        self.folder = root / "Yaze Proposals" / self.project.parent.stem

    def set_queue(self, *rows):
        (self.queue / "proposal-queue.json").write_text(
            json.dumps({"schema": "yaze.proposal_queue.v1", "entries": list(rows)})
        )

    def snapshot(self, *rows):
        data = {
            "project_available": True,
            "project": str(self.project),
            "queue_directory": str(self.queue),
            "proposals": [dict(r) for r in rows],
        }
        links.publish(data, open_cache=self.cache)
        return data["proposals"]

    def test_download_and_finder_copy_have_identical_guarded_identity(self):
        other = dict(self.row, kind="actor")
        self.set_queue(self.row, other)
        offered = self.snapshot(self.row, other)
        self.assertEqual(len(list(self.folder.glob("*.yazeproposal"))), 2)
        for offer in offered:
            out = Download()
            markup = links.anchor(str(self.project), offer)
            self.assertIn(">Download proposal</a>", markup)
            digest = offer["open_digest"]
            self.assertIn(f'href="yaze-proposal://open/{digest}">Open in Yaze</a>', markup)
            cached = (self.cache / (digest + ".yazeproposal")).read_bytes()
            self.assertEqual(links.sha(cached), digest)
            self.assertEqual(cached, Path(offer["link_path"]).read_bytes())
            out.feed(markup)
            raw = base64.b64decode(out.attrs["href"].split(",")[1])
            doc = json.loads(raw)
            self.assertEqual(
                doc,
                dict(
                    schema="yaze.proposal-link.v1",
                    project=str(self.project),
                    kind=offer["kind"],
                    id="my-draft",
                    revision=1,
                    sha256="f" * 64,
                ),
            )
            self.assertEqual((self.folder / out.attrs["download"]).read_bytes(), raw)
            self.assertEqual(Path(offer["link_path"]).read_bytes(), raw)

    def test_reoffer_cannot_be_undone_by_a_stale_dashboard_snapshot(self):
        self.set_queue(self.row)
        first = self.snapshot(self.row)[0]
        old = Path(first["link_path"])
        original_cache = self.cache / (first["open_digest"] + ".yazeproposal")
        original_bytes = original_cache.read_bytes()
        revised = dict(
            self.row, revision=2, revision_sha256="b" * 64, title="Revised title"
        )
        self.set_queue(revised)
        stale = self.snapshot(self.row)[0]
        self.assertFalse(old.exists())
        second = self.snapshot(revised)[0]
        self.assertNotEqual(second["open_digest"], first["open_digest"])
        self.assertEqual(original_cache.read_bytes(), original_bytes)
        self.assertEqual(links.anchor(str(self.project), stale), "")
        [now] = self.folder.glob("*.yazeproposal")
        self.assertEqual(json.loads(now.read_text())["sha256"], "b" * 64)
        self.set_queue()
        self.snapshot()
        self.assertFalse(now.exists())

    def test_user_edits_and_unrelated_documents_survive_regeneration(self):
        self.set_queue(self.row)
        original = Path(self.snapshot(self.row)[0]["link_path"])
        user_file = self.folder / "mine.yazeproposal"
        user_file.write_text("notes")
        original.write_text("my local file")
        self.set_queue()
        self.snapshot()
        self.assertEqual(original.read_text(), "my local file")
        self.assertEqual(user_file.read_text(), "notes")

    def test_rejects_unbound_or_malformed_link_fields(self):
        for change in (
            {"revision": True},
            {"revision": 0},
            {"revision_sha256": "no"},
            {"kind": "file"},
            {"id": "../foreign"},
        ):
            self.assertIsNone(
                links.proposal_document(self.project, dict(self.row, **change))
            )
        self.assertIsNone(links.proposal_document(Path("project.yaze"), self.row))
        self.assertIsNone(
            links.proposal_document(self.project.with_suffix(".json"), self.row)
        )


if __name__ == "__main__":
    unittest.main()
