"""Publish Finder documents for specific revisions in an existing Yaze proposal queue."""

import base64
import fcntl
import hashlib
import html
import json
import os
import re
import sys
import tempfile
import unicodedata
from pathlib import Path
from urllib.parse import quote

KINDS = {"workbench", "dungeon", "overworld", "actor", "private_rom"}
SCHEMA = "yaze.proposal-link.v1"
OPEN_CACHE = (
    Path.home() / "Library/Caches/com.scawful.yaze.qualified/proposals"
    if sys.platform == "darwin" else None
)


def proposal_document(project, row):
    ident, kind = row.get("id"), row.get("kind")
    revision, digest = row.get("revision"), row.get("revision_sha256")
    if not (
        project.is_absolute()
        and project.suffix.lower() == ".yaze"
        and isinstance(ident, str)
        and re.fullmatch(r"[A-Za-z0-9._-]{1,128}", ident)
        and ident not in {".", ".."}
        and isinstance(kind, str)
        and kind in KINDS
        and type(revision) is int
        and 1 <= revision <= 2147483647
        and isinstance(digest, str)
        and re.fullmatch(r"[0-9a-f]{64}", digest)
    ):
        return None
    return {
        "schema": SCHEMA,
        "project": str(project),
        "kind": kind,
        "id": ident,
        "revision": revision,
        "sha256": digest,
    }


def encoded(doc):
    return (json.dumps(doc, indent=2, ensure_ascii=False) + "\n").encode()


def sha(content):
    return hashlib.sha256(content).hexdigest()


def title_stem(doc, title):
    # Browsers sanitize downloaded names even on macOS. Use the same name in
    # Finder and in the download prompt, including for arrows in producer titles.
    title = title.replace("->", "→") if isinstance(title, str) else ""
    stem = re.sub(r'[\\/:<>|?*"\x00-\x1f\x7f]+', " ", title)
    stem = " ".join(stem.split()).strip(" .")
    return (stem or doc["id"]).encode()[:135].decode(errors="ignore")


def names_and_documents(project, rows):
    docs = []
    stems = {}
    for row in rows:
        if not isinstance(row, dict):
            continue
        doc = proposal_document(project, row)
        if doc:
            stem = title_stem(doc, row.get("title"))
            key = unicodedata.normalize("NFD", stem).casefold()
            docs.append((doc, stem, key))
            stems[key] = stems.get(key, 0) + 1
    for doc, stem, key in docs:
        if stems[key] > 1:
            stem += " [" + doc["kind"] + "-" + sha(doc["id"].encode())[:8] + "]"
        yield doc, stem + ".yazeproposal"


def anchor(project_file, offer):
    doc = proposal_document(Path(project_file), offer)
    if not doc or not offer.get("link_current"):
        return ""
    name = html.escape(offer["link_filename"], quote=True)
    body = base64.b64encode(encoded(doc)).decode("ascii")
    link = (
        f'<a class="download-proposal" download="{name}" '
        f'href="data:application/octet-stream;base64,{body}">Download proposal</a>'
    )
    if offer.get("open_digest") == sha(encoded(doc)):
        link = f'<a href="yaze-proposal://open/{offer["open_digest"]}">Open in Yaze</a> · ' + link
    if offer.get("link_path"):
        url = "barista-files://browse?path=" + quote(offer["link_path"], safe="")
        return link + f' · <a href="{html.escape(url)}">Show document in Files</a>'
    return link


def atomic_bytes(path, data):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as out:
        tmp = Path(out.name)
        try:
            out.write(data)
            out.flush()
            os.replace(tmp, path)
        finally:
            tmp.unlink(missing_ok=True)


def cache_open_document(doc, directory):
    # A browser can request only the digest of this local, revision-pinned file.
    raw = encoded(doc)
    digest = sha(raw)
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    path = directory / (digest + ".yazeproposal")
    if path.is_symlink() or not path.is_file() or path.stat().st_size != len(raw) or path.read_bytes() != raw:
        atomic_bytes(path, raw)
    return digest


def publish(data, *, open_cache=OPEN_CACHE):
    project = Path(data["project"])
    if not data["project_available"]:
        return
    directory = (
        project.parent.parent / "Yaze Proposals"
        if project.parent.suffix == ".yazeproj"
        else project.parent / (project.stem + " Yaze Proposals")
    )
    if (
        project.parent.suffix == ".yazeproj"
        and project.parent.stem != project.parent.parent.name
    ):
        directory /= project.parent.stem
    if not directory.exists() and not data["proposals"]:
        return
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    # Serialize page/CLI refreshes. Re-read the authoritative queue while holding
    # the lock so an older dashboard calculation cannot republish a prior revision.
    with (directory / ".publish.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        queue = Path(data["queue_directory"]) / "proposal-queue.json"
        try:
            with queue.open("rb") as source:
                raw = source.read((4 << 20) + 1)
            if len(raw) > 4 << 20:
                return
            current = json.loads(raw)
            if (
                not isinstance(current, dict)
                or current.get("schema") != "yaze.proposal_queue.v1"
            ):
                return
            rows = current.get("entries")
            if not isinstance(rows, list):
                return
        except (OSError, ValueError):
            return
        # Only this manifest's previously recorded, unmodified generated files
        # may be updated or retired. Other documents in the folder belong to the user.
        manifest = directory / ".generated-links.json"
        try:
            old = json.loads(manifest.read_text())
            if not isinstance(old, dict):
                old = {}
        except (OSError, ValueError):
            old = {}
        new = {}
        current_docs = {}
        for doc, name in names_and_documents(project, rows):
            key = (doc["kind"], doc["id"])
            raw = encoded(doc)
            target = directory / name
            current_docs[key] = (doc, name, None)
            if target.is_symlink():
                continue
            if target.exists():
                if not target.is_file() or target.stat().st_size > 16384:
                    continue
                previous = target.read_bytes()
                if previous != raw:
                    if sha(previous) != old.get(name):
                        continue
                    atomic_bytes(target, raw)
            else:
                atomic_bytes(target, raw)
            new[name] = sha(raw)
            current_docs[key] = (doc, name, str(target))
        for name, fingerprint in old.items():
            if (
                not isinstance(name, str)
                or Path(name).name != name
                or not name.endswith(".yazeproposal")
                or name in new
            ):
                continue
            target = directory / name
            if (
                not target.is_symlink()
                and target.is_file()
                and target.stat().st_size <= 16384
                and sha(target.read_bytes()) == fingerprint
            ):
                target.unlink()
        if old != new:
            atomic_bytes(
                manifest, (json.dumps(new, indent=2, sort_keys=True) + "\n").encode()
            )
        for row in data["proposals"]:
            row.pop("link_path", None)
            row.pop("open_digest", None)
            key = (row["kind"], row["id"])
            doc, name, path = current_docs.get(key, (None, None, None))
            row["link_current"] = bool(doc and proposal_document(project, row) == doc)
            if row["link_current"]:
                row["link_filename"] = name
                if open_cache is not None:
                    try:
                        row["open_digest"] = cache_open_document(doc, open_cache)
                    except OSError:
                        pass  # Downloads still work if the app cache is unavailable.
            if row["link_current"] and path:
                row["link_path"] = path
        data["proposal_documents"] = str(directory)
