#!/usr/bin/env python3
"""Build the local Oracle ROM library on request; never loads an editor or emulator."""
from __future__ import annotations

import argparse
import configparser
import hashlib
import html
import json
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path
from urllib.parse import quote, urlencode
from urllib.request import urlopen

import yaze_proposal_links

DEFAULT_SOURCES = (
    Path(__file__).resolve().parents[1] / "data" / "oracle_rom_sources.json"
)
DEFAULT_CACHE = Path.home() / "Library/Caches/Barista/Oracle ROM library"


def document(path, limit=4 << 20):
    try:
        with Path(path).open("rb") as f:
            data = f.read(limit + 1)
        if len(data) <= limit:
            value = json.loads(data)
            if isinstance(value, dict):
                return value
    except (OSError, ValueError, TypeError):
        pass
    return {}


def file_hash(path):
    digest = hashlib.sha256()
    with path.open("rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def resolve_path(value, anchor):
    if not isinstance(value, str) or not value:
        return None
    p = Path(value).expanduser()
    if p.is_absolute():
        return p.resolve()
    if ".." in p.parts:
        return None
    return (anchor / p).resolve()


def matches_digest(value):
    return isinstance(value, str) and re.fullmatch(r"[0-9a-f]{64}", value) is not None


def preview(file, root, digest, label):
    path = resolve_path(file, root)
    if (
        not path
        or not path.is_relative_to(root.resolve())
        or path.suffix.lower() != ".png"
        or not matches_digest(digest)
    ):
        return None
    try:
        if path.stat().st_size > 12 << 20 or file_hash(path) != digest:
            return None
        with path.open("rb") as f:
            if f.read(8) != b"\x89PNG\r\n\x1a\n":
                return None
    except OSError:
        return None
    return {"path": str(path), "label": label, "sha256": digest}


def queue_art(queue, rev):
    if not matches_digest(rev):
        return []
    root = queue / "previews"
    index = document(root / (rev + ".json"))
    if (
        index.get("schema") != "yaze.proposal-preview.v1"
        or index.get("revision_sha256") != rev
    ):
        return []
    return [
        p
        for item in index.get("images", [])[:32]
        if isinstance(item, dict)
        if (
            p := preview(
                item.get("file"),
                root,
                item.get("sha256"),
                item.get("label") or "Proposal artwork",
            )
        )
    ]


def merge_decisions(directory, descriptor):
    path = directory / "proposal-merge-decisions.json"
    try:
        path.stat()
    except FileNotFoundError:
        return {}, False
    except OSError:
        return {}, True
    ledger = document(path)
    if ledger.get("schema") != "yaze.proposal_merge_decisions.v1" or not isinstance(
        ledger.get("decisions"), list
    ):
        return {}, True
    decisions = {}
    for event in ledger["decisions"]:
        if not isinstance(event, dict):
            return {}, True
        identity = yaze_proposal_links.proposal_document(
            descriptor, dict(event, revision_sha256=event.get("sha256"))
        )
        status, at = event.get("decision"), event.get("decided_at")
        if not identity or status not in ("approved_for_merge", "withdrawn") or not isinstance(at, str) or not at:
            return {}, True
        key = (identity["kind"], identity["id"], identity["revision"], identity["sha256"])
        decisions[key] = {"status": status, "decided_at": at,
                          "revision": identity["revision"], "sha256": identity["sha256"]}
    return decisions, False


def build_label(tag):
    m = re.fullmatch(r"(?:v?\d+(?:\.\d+)*-)?b(\d+(?:\.\d+)*)", str(tag), re.I)
    return "OoS-b" + m[1] if m else None


def identify(path, cache):
    try:
        before = path.stat()
        if not path.is_file():
            return {}
        # File replacement and in-place edits invalidate the fingerprint.
        key = [
            before.st_dev,
            before.st_ino,
            before.st_size,
            before.st_mtime_ns,
            before.st_ctime_ns,
        ]
        stored = cache.get(str(path), {})
        if stored.get("key") == key and matches_digest(stored.get("sha256")):
            return stored
        digest = file_hash(path)
        after = path.stat()
        if key != [
            after.st_dev,
            after.st_ino,
            after.st_size,
            after.st_mtime_ns,
            after.st_ctime_ns,
        ]:
            return {}
        record = {"key": key, "sha256": digest, "size": before.st_size}
        cache[str(path)] = record
        return record
    except OSError:
        return {}


def library(
    binding_file, sources_file=DEFAULT_SOURCES, cache=None, live=None, render_dir=None
):
    binding = document(binding_file)
    if not all(binding.get(k) for k in ("repo", "project", "version")):
        raise ValueError(f"Invalid Oracle binding: {binding_file}")
    cache = {} if cache is None else cache
    project = Path(binding["project"]).expanduser().resolve()
    descriptor = (
        project / "project.yaze"
        if project.is_dir() or project.suffix == ".yazeproj"
        else project
    )
    config = configparser.ConfigParser(interpolation=None, strict=False)
    project_available = False
    try:
        with descriptor.open(encoding="utf-8") as f:
            config.read_file(f)
        project_available = config.has_option("files", "rom_filename")
    except (OSError, ValueError, configparser.Error):
        config.clear()
    root = descriptor.parent
    repo = Path(binding["repo"]).expanduser().resolve()
    queue = (
        root
        / config.get("workspace", "proposal_folder", fallback=".workspace/proposals")
    ).resolve()
    anchor = next(
        (
            p.parent if p.name == ".workspace" else p
            for p in [queue, *queue.parents]
            if p.name == ".workspace"
            or p.suffix == ".yazeproj"
            or (p / "project.yaze").is_file()
        ),
        queue,
    )
    by_path = {}
    proposals = []

    def rom(path, role, name, expected="", source=None, attribution="", artwork=None):
        if not path:
            return None
        path = Path(path).resolve()
        item = by_path.get(str(path))
        if not item:
            identity = identify(path, cache)
            item = {
                "path": str(path),
                "sha256": identity.get("sha256", ""),
                "size": identity.get("size"),
                "roles": [],
                "titles": [],
                "records": [],
                "artwork": [],
                "offers": [],
                "live": [],
            }
            by_path[str(path)] = item
        for field, val in (("roles", role), ("titles", name)):
            if val not in item[field]:
                item[field].append(val)
        checked = matches_digest(expected) and expected == item["sha256"]
        record = {
            "source": str(source or ""),
            "expected_sha256": expected,
            "match": bool(checked),
        }
        if attribution:
            record["attribution"] = attribution
        item["records"].append(record)
        if checked and artwork:
            item["artwork"].append(artwork)
        return item

    rom(
        resolve_path(config.get("files", "rom_filename", fallback=""), root),
        "Editor base",
        "Oracle project",
        source=descriptor,
    )
    pinned = resolve_path(binding.get("main_test_rom"), Path(binding_file).parent)
    if pinned:
        rom(
            pinned,
            "Main test",
            "Main test",
            binding.get("main_test_rom_sha256", ""),
            binding_file,
        )
    version = int(binding["version"])
    for role, name in (
        ("Source base", f"oos{version}.sfc"),
        ("Patched development", f"oos{version}x.sfc"),
    ):
        path = repo / "Roms" / name
        receipt = path.with_suffix(".build.json")
        data = document(receipt)
        expected = (
            data.get("artifacts", {}).get("output_rom", {}).get("sha256", "")
            if role.startswith("Patched")
            else ""
        )
        rom(path, role, name, expected, receipt if receipt.is_file() else binding_file)

    parent = pinned.parent.parent if pinned else Path.home() / "Zelda/DevBuilds"
    devbuilds = Path(binding.get("devbuilds") or parent).expanduser()
    for folder in sorted(devbuilds.glob("oracle-beta-*"), reverse=True):
        if not folder.is_dir():
            continue
        manifest = next(iter(sorted(folder.glob("*.manifest.json"))), None)
        if manifest:
            data = document(manifest)
            target = data.get("target_rom", {})
            if not isinstance(target, dict):
                continue
            label = build_label(data.get("label"))
            filename = Path(
                str(target.get("source_path", "")).removeprefix("isolated:")
            ).name
            expected = target.get("sha256")
        else:
            # Older staged betas recorded their build number and output hash separately.
            build = document(folder / "version.json").get("build")
            if type(build) is not int:
                continue
            label = build_label(f"b{build}")
            filename = f"oos{version}x.sfc"
            manifest = folder / f"oos{version}x.build.json"
            expected = (
                document(manifest)
                .get("artifacts", {})
                .get("output_rom", {})
                .get("sha256")
            )
        if (
            not label
            or not matches_digest(expected)
            or not filename.lower().endswith((".sfc", ".smc"))
        ):
            continue
        row = rom(folder / filename, "Staged beta", filename, expected, manifest)
        if row["records"][-1]["match"]:
            if filename in row["titles"]:
                row["titles"].remove(filename)
            if label not in row["titles"]:
                row["titles"].append(label)
    registry = document(sources_file)
    roots = {
        "scratch": repo.parent / (repo.name + "-scratch"),
        "evidence": Path(
            binding.get("evidence")
            or Path.home() / ".context/projects/oracle-of-secrets/scratchpad"
        ).expanduser(),
    }
    for source in registry.get("sources", []):
        if not isinstance(source, dict):
            continue
        path = resolve_path(source.get("rom"), roots["scratch"])
        receipt = resolve_path(
            source.get("receipt"),
            roots.get(source.get("receipt_root"), roots["evidence"]),
        )
        img_spec = source.get("preview", {})
        img = (
            preview(
                img_spec.get("file"),
                roots[img_spec["root"]],
                img_spec.get("sha256"),
                img_spec.get("label") or "Author’s comparison",
            )
            if img_spec.get("root") in roots
            else None
        )
        row = rom(
            path,
            "Private handoff",
            source.get("title") or "Private ROM",
            source.get("sha256", ""),
            receipt,
            source.get("author", ""),
            img if receipt and receipt.is_file() else None,
        )
        if (
            row
            and row["records"][-1]["match"]
            and type(source.get("room")) is int
            and 0 <= source["room"] <= 0xFFFF
        ):
            row["preview_room"] = source["room"]
        base = resolve_path(source.get("baseline"), roots["scratch"])
        if (
            row
            and base
            and matches_digest(source.get("baseline_sha256"))
            and (identify(base, cache).get("sha256") == source["baseline_sha256"])
        ):
            row["baseline"] = str(base)

    qdoc = document(queue / "proposal-queue.json") if project_available else {}
    decisions, decision_error = merge_decisions(queue, descriptor) if project_available else ({}, False)
    for offer in (
        qdoc.get("entries", [])
        if qdoc.get("schema") == "yaze.proposal_queue.v1"
        else []
    ):
        if not isinstance(offer, dict):
            continue
        card = {
            k: offer.get(k, "")
            for k in (
                "id",
                "kind",
                "title",
                "author",
                "branch",
                "target",
                "state",
                "revision",
                "revision_sha256",
            )
        }
        identity = yaze_proposal_links.proposal_document(descriptor, card)
        card["merge_decision"] = decisions.get(
            (identity["kind"], identity["id"], identity["revision"], identity["sha256"])
        ) if identity else None
        card["artwork"] = queue_art(queue, card["revision_sha256"])
        candidate = resolve_path(offer.get("candidate_rom_path"), anchor)
        baseline = resolve_path(offer.get("baseline_rom_path"), anchor)
        card["packet"] = str(resolve_path(offer.get("packet_path"), anchor) or "")
        card["rom"] = str(candidate or "")
        if candidate:
            row = rom(
                candidate,
                "Private draft",
                card["title"],
                offer.get("candidate_sha256", ""),
                queue / "proposal-queue.json",
                card["author"],
            )
            if not row:
                continue
            row["offers"].append(card["id"])
            base = identify(baseline, cache) if baseline else {}
            b, c = base.get("sha256"), row["sha256"]
            if not b or not c:
                card["bytes"] = "ROM file unavailable"
            elif b != offer.get("baseline_sha256") or c != offer.get(
                "candidate_sha256"
            ):
                card["bytes"] = "Files differ from the offer"
            elif b == c:
                card["bytes"] = "Draft matches its baseline byte for byte"
            else:
                card["bytes"] = "Draft differs from its baseline"
        else:
            card["bytes"] = "Proposal packet without a ROM"
        proposals.append(card)

    live = live or {"status": "unavailable", "sessions": []}
    for session in live.get("sessions", []):
        if not session.get("loaded") or not session.get("rom_path"):
            continue
        path = Path(session["rom_path"]).expanduser()
        if not path.is_absolute():
            continue
        row = by_path.get(str(path.resolve()))
        if row:
            row["live"].append(
                {
                    "active": session.get("active"),
                    "unsaved": session.get("unsaved"),
                    "sha_matches_file": (
                        session.get("rom_sha256") == row["sha256"]
                        if session.get("rom_sha256")
                        else None
                    ),
                }
            )
    rows = list(by_path.values())
    checked_betas = [
        (tuple(map(int, t.removeprefix("OoS-b").split("."))), r)
        for r in rows
        for t in r["titles"]
        if re.fullmatch(r"OoS-b[0-9]+(?:\.[0-9]+)*", t)
    ]
    newest = max(checked_betas, key=lambda pair: pair[0])[1] if checked_betas else None
    for row in rows:
        if {"Editor base", "Main test"}.intersection(row["roles"]) or row is newest:
            row["preview_room"] = 0x36
        room = row.get("preview_room")
        if render_dir and room is not None and matches_digest(row["sha256"]):
            record = document(render_dir / f'{row["sha256"]}-{room:03x}.json')
            if record.get("rom_sha256") == row["sha256"] and record.get("room") == room:
                img = preview(
                    record.get("file"),
                    render_dir,
                    record.get("image_sha256"),
                    f"Room ${room:03X} · rendered from these ROM bytes",
                )
                if img:
                    row["artwork"].insert(0, img)
    for r in rows:
        r["same_bytes"] = [
            a["path"]
            for a in rows
            if r["sha256"] and a["sha256"] == r["sha256"] and a is not r
        ]
    return {
        "project": str(descriptor),
        "queue_directory": str(queue),
        "merge_decisions_unavailable": decision_error,
        "project_available": project_available,
        "project_open": any(
            s.get("project_path")
            and Path(s["project_path"]).expanduser().resolve()
            in (descriptor, descriptor.parent)
            for s in live.get("sessions", [])
            if s.get("loaded")
        ),
        "session_status": live.get("status"),
        "roms": rows,
        "proposals": proposals,
    }


def render_main(data, binding, render_dir):
    """Render the bound ROMs and explicitly identified handoff rooms from isolated copies."""
    render_dir.mkdir(parents=True, exist_ok=True)
    executable = Path(binding.get("z3ed") or "~/.local/bin/z3ed").expanduser()
    renderer_id = None
    for row in data["roms"]:
        room = row.get("preview_room")
        if room is None or row["artwork"] or not matches_digest(row["sha256"]):
            continue
        sha = row["sha256"]
        image = render_dir / f"{sha}-{room:03x}.png"
        if renderer_id is None:
            executable = executable.resolve(strict=True)
            st = executable.stat()
            renderer_id = [str(executable), st.st_dev, st.st_ino, st.st_size,
                           st.st_mtime_ns, st.st_ctime_ns]
        record_path = image.with_suffix(".json")
        unsupported = {"rom_sha256": sha, "room": room, "renderer_id": renderer_id,
                       "error": "unsupported_dungeon_descriptor"}
        missing = f"Room ${room:03X} preview unavailable with the current renderer"
        if document(record_path) == unsupported:
            row["preview_error"] = missing
            continue
        with tempfile.TemporaryDirectory(dir=render_dir) as temp:
            work = Path(temp)
            snapshot = work / "rom.sfc"
            out = work / "room.png"
            raw = Path(row["path"]).read_bytes()
            if hashlib.sha256(raw).hexdigest() != sha:
                raise ValueError("ROM changed during preview")
            snapshot.write_bytes(raw)
            result = subprocess.run(
                [
                    str(executable),
                    "dungeon-render",
                    f"--rom={snapshot}",
                    f"--room=0x{room:x}",
                    "--scale=0.5",
                    f"--output={out}",
                ],
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
                timeout=45,
                cwd=work,
            )
            if result.returncode and (
                "Unsupported or malformed expanded dungeon room metadata: unsupported descriptor version"
                in result.stdout
            ):
                write_atomic(record_path, json.dumps(unsupported))
                row["preview_error"] = missing
                continue
            if result.returncode or not out.is_file():
                raise ValueError(
                    f"Unable to render {row['path']}: {result.stdout[-400:]}"
                )
            digest = file_hash(out)
            out.replace(image)
            write_atomic(
                record_path,
                json.dumps(
                    {
                        "rom_sha256": sha,
                        "room": room,
                        "file": image.name,
                        "image_sha256": digest,
                        "renderer": str(executable.resolve()),
                    }
                ),
            )
            img = preview(image.name, render_dir, digest,
                          f"Room ${room:03X} · rendered from these ROM bytes")
            if img:
                row["artwork"].insert(0, img)


def files_url(path):
    return "barista-files://browse?" + urlencode({"path": str(path)}, quote_via=quote)


def links(path, hosted=False):
    if not path:
        return ""
    p = Path(path)
    native = files_url(p)
    folder_url = files_url(p.parent) if hosted else p.parent.as_uri()
    return f'<a href="{html.escape(native)}">Show in Files</a> · <a href="{html.escape(folder_url)}">Folder</a>'


def first_image(images, hosted=False, missing="No preview supplied"):
    if not images:
        return f'<div class="missing">{html.escape(missing)}</div>'
    img = images[0]
    u = html.escape(f"/roms/preview/{img['sha256']}.png" if hosted else Path(img["path"]).as_uri())
    return f'<a href="{u}"><img loading="lazy" src="{u}" alt="{html.escape(img["label"])}"></a><small>{html.escape(img["label"])}</small>'


def page(data, hosted=False):
    e = html.escape
    chunks = [
        """<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Oracle ROM library</title><style>:root{color-scheme:dark}*{box-sizing:border-box}body{font:15px system-ui;background:#211e24;color:#f0ecdf;max-width:1320px;margin:auto;padding:24px}header{display:flex;align-items:baseline;gap:20px;flex-wrap:wrap}input{padding:10px;width:min(100%,320px)}section{display:grid;grid-template-columns:repeat(auto-fill,minmax(270px,1fr));gap:12px}article{background:#312d33;border:1px solid #514a50;border-radius:8px;padding:12px;overflow-wrap:anywhere}article[hidden]{display:none}h2{color:#d6c6a3;margin-top:32px}h3{margin:7px 0}img{width:100%;height:155px;object-fit:contain;background:#19171b;image-rendering:pixelated}small,.missing{color:#c6bec7}.missing{padding:10px 0}a{color:#a9dfd1}code{font-size:12px}summary{cursor:pointer}p{margin:.6em 0}</style>
<header><h1>Oracle ROM library</h1><input type="search" aria-label="Filter ROMs and proposals" placeholder="Filter by build, proposal, author or hash"></header>"""
    ]
    if hosted:
        chunks[0] = chunks[0].replace("<header>", '<header class="top">', 1)
        chunks[0] += '<main class="rom-catalog">'
    session_label = {
        "closed": "Yaze is closed",
        "online": "Yaze is open",
        "partial": "Some editor sessions are unavailable",
        "unavailable": "Editor status unavailable",
    }.get(data["session_status"], "Editor status unavailable")
    chunks.append(f"<p><small>{e(session_label)}</small></p>")
    if not data["project_available"]:
        chunks.append(f'<p>Oracle project unavailable · {e(data["project"])}</p>')
    elif data.get("session_status") == "online":
        chunks.append(
            "<p>Oracle project open in Yaze.</p>"
            if data["project_open"]
            else "<p>Oracle project is not open in Yaze.</p>"
        )
    role_names = {
        "Editor base": "Editable project ROM",
        "Main test": "Pinned for play",
        "Source base": "Source ROM",
        "Patched development": "Development build",
        "Private handoff": "Agent handoff",
        "Private draft": "Proposal draft",
        "Staged beta": "Published beta",
    }
    def decision_label(offer):
        decision = offer.get("merge_decision")
        if not decision:
            return ""
        label = "Approved for merge" if decision["status"] == "approved_for_merge" else "Approval withdrawn"
        return f'<p title="{e(decision["decided_at"])}"><strong>{label}</strong> · Revision {decision["revision"]}</p>'

    offers = data["proposals"]
    def offer_anchor(p):
        # Preserve historical bookmarks when this ID belongs to a single kind.
        return p["id"] if sum(other["id"] == p["id"] for other in offers) == 1 else p["kind"] + "-" + p["id"]

    for heading, group in (
        (
            "Current project and playtest",
            ["Editor base", "Main test", "Source base", "Patched development"],
        ),
        ("Private drafts and agent handoffs", ["Private handoff", "Private draft"]),
        ("Published beta builds", ["Staged beta"]),
    ):
        chunks.append(f"<h2>{heading}</h2><section>")
        for row in data["roms"]:
            if not any(role in row["roles"] for role in group):
                continue
            if heading == "Published beta builds" and "Main test" in row["roles"]:
                continue
            images = row["artwork"]
            if not images and row["offers"]:
                offer = next((p for p in offers if p["rom"] == row["path"]), {})
                images = [
                    dict(a, label="Proposal artwork · " + a["label"])
                    for a in offer.get("artwork", [])[:1]
                ]
            title = " · ".join(row["titles"]) or Path(row["path"]).name
            if "Main test" in row["roles"]:
                title = next((name for name in row["titles"] if name.startswith("OoS-b")), title)
            elif "Source base" in row["roles"]:
                title = f"Oracle source base · {Path(row['path']).name}"
            elif "Patched development" in row["roles"]:
                title = f"Patched development ROM · {Path(row['path']).name}"
            tag = " · ".join(role_names.get(role, role) for role in row["roles"])
            state = "Missing file" if row["size"] is None else f'{row["size"]:,} bytes'
            if any(
                rec["expected_sha256"] and not rec["match"] for rec in row["records"]
            ):
                state += " · source hash mismatch"
            live = []
            for session in row["live"]:
                info = "Active in Yaze" if session["active"] else "Open in Yaze"
                if session["unsaved"] is True:
                    info += " · unsaved edits"
                if session["sha_matches_file"] is False:
                    info += " · memory differs from disk"
                live.append(info)
            chunks.append(
                f"<article><small>{e(tag)}</small><h3>{e(title)}</h3>"
                + first_image(images, hosted, row.get("preview_error", "No preview supplied"))
            )
            chunks.append(f"<p>{e(state)}</p>")
            if live:
                chunks.append(f'<p>{e(" · ".join(live))}</p>')
            for offer in (p for p in offers if p["rom"] == row["path"]):
                offer_id = offer["id"]
                chunks.append(f'<p><a href="#{e(offer_anchor(offer))}">{e(offer["title"])}</a> · {e(offer["bytes"])}</p>')
                chunks.append(decision_label(offer))
                chunks.append(yaze_proposal_links.anchor(data["project"], offer))
                step = "More → Compare ROMs" if offer["kind"] == "workbench" else "Compare ROMs"
                chunks.append(f'<details><summary>Compare in Yaze</summary><p>In the Oracle project, open Proposals, select <strong>{e(offer["title"])}</strong> and choose {step}. Select the changes you want, then choose Save merged copy…</p><code>{e(offer_id)}</code></details>')
            if "Private handoff" in row["roles"] and not row["offers"]:
                matches = all(
                    rec["match"] for rec in row["records"] if rec["expected_sha256"]
                )
                chunks.append("<details><summary>Compare in Yaze</summary>")
                if not matches:
                    chunks.append(
                        "<p>The current file differs from the handoff. Ask its owner for the current baseline and receipt before comparing.</p>"
                    )
                elif not row.get("baseline"):
                    chunks.append(
                        "<p>Ask the author for the original baseline ROM before comparing this private copy.</p>"
                    )
                else:
                    chunks.append(
                        "<p>In the Oracle project, open Proposals → Add private ROM… and paste these paths. Choose Add to inbox, then Compare ROMs. Use Save merged copy… to keep selected changes.</p>"
                    )
                    for key, label in (
                        ("baseline", "Baseline ROM"),
                        ("path", "Private ROM"),
                    ):
                        chunks.append(
                            f'<label>{label}<input readonly onclick="this.select()" value="{e(row[key])}"></label>'
                        )
                chunks.append("</details>")
            chunks.append(
                f'<details><summary>File and source</summary><p>{e(row["path"])}</p><code>{e(row["sha256"])}</code>'
            )
            if row["same_bytes"]:
                chunks.append(
                    f'<p>Same bytes at {len(row["same_bytes"])} other listed path(s)</p>'
                )
            for rec in row["records"]:
                if rec["source"]:
                    chunks.append(
                        f'<p><a href="{e(files_url(rec["source"]) if hosted else Path(rec["source"]).as_uri())}">{e(Path(rec["source"]).name)}</a> {e(rec.get("attribution",""))}</p>'
                    )
                if rec["expected_sha256"] and not rec["match"]:
                    chunks.append(
                        f'<p>Recorded SHA-256 <code>{e(rec["expected_sha256"])}</code></p>'
                    )
            chunks.append("</details><p>" + links(row["path"], hosted) + "</p></article>")
        chunks.append("</section>")
    chunks.append("<h2>Project proposals</h2>")
    if data.get("merge_decisions_unavailable"):
        chunks.append("<p>Merge decision records are unavailable.</p>")
    if any(p.get("link_current") for p in offers):
        chunks.append('<p>')
        if data.get("proposal_documents"):
            folder = Path(data["proposal_documents"])
            chunks.append(f' <a href="{e(files_url(folder) if hosted else folder.as_uri())}">Browse proposal documents</a>')
        chunks.append('</p>')
    chunks.append("<section>")
    for p in offers:
        meta = " · ".join(
            v for v in [p["target"], f'Revision {p["revision"]}' if type(p.get("revision")) is int else "",
                        p["state"], p["author"], p["branch"]] if v
        )
        chunks.append(
            f'<article id="{e(offer_anchor(p))}"><small>{e(meta)}</small><h3>{e(p["title"])}</h3>'
            + first_image(p["artwork"], hosted)
            + f'<p>{e(p["bytes"])}</p>'
            + decision_label(p)
            + yaze_proposal_links.anchor(data["project"], p)
            + "<p>" + links(p["packet"], hosted) + "</p>"
            + "</article>"
        )
    chunks.append(
        """</section><script>document.querySelector("input").oninput=e=>{let q=e.target.value.trim().toLowerCase();document.querySelectorAll("article").forEach(c=>c.hidden=!c.textContent.toLowerCase().includes(q))};</script></html>"""
    )
    result = "".join(chunks)
    if hosted:
        result = result.replace("</section><script>", "</section></main><script>", 1)
        result = result.replace("</html>", '<script src="/agents.js" defer></script></html>')
    return result


def write_atomic(path, text):
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(
        mode="w", encoding="utf-8", dir=path.parent, delete=False
    ) as f:
        try:
            f.write(text)
            f.flush()
            os.replace(f.name, path)
        finally:
            Path(f.name).unlink(missing_ok=True)


def main(args=None):
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument(
        "--binding",
        type=Path,
        default=Path(
            os.environ.get("BARISTA_ORACLE_BINDING") or "~/.config/barista/oracle.json"
        ).expanduser(),
    )
    ap.add_argument(
        "--render-main",
        action="store_true",
        help="Render room $036 once per ROM hash for the editor base and main test",
    )
    ap.add_argument("--sources", type=Path, default=DEFAULT_SOURCES)
    ap.add_argument("--cache", type=Path, default=DEFAULT_CACHE)
    group = ap.add_mutually_exclusive_group()
    for opt in ("open", "gallery", "json", "dashboard"):
        group.add_argument("--" + opt, action="store_true")
    args = ap.parse_args(args)
    # Custom fixtures and offline projects keep their own local inventory.
    if (args.open and args.cache == DEFAULT_CACHE and args.sources == DEFAULT_SOURCES
            and args.binding == Path.home() / ".config/barista/oracle.json"):
        url = "http://127.0.0.1:55260/roms"
        try:
            with urlopen(url, timeout=2) as response:
                online = b"<title>Oracle ROM library</title>" in response.read(1024)
        except OSError:
            online = False
        if online:
            return subprocess.run(["/usr/bin/open", url]).returncode
    cache_file = args.cache / "fingerprints.json"
    cache = document(cache_file)
    try:
        from yaze_live_status import yaze_live_status

        live = yaze_live_status()
    except ImportError:
        live = {"status": "unavailable", "sessions": []}
    render_dir = args.cache / "renders"
    data = library(args.binding, args.sources, cache, live, render_dir)
    if args.render_main or args.open or args.gallery:
        try:
            render_main(data, document(args.binding), render_dir)
        except (OSError, ValueError, subprocess.TimeoutExpired) as exc:
            print(f"Preview unavailable: {exc}", file=sys.stderr)
    if not args.json and not args.gallery:
        yaze_proposal_links.publish(data)
    write_atomic(cache_file, json.dumps(cache))
    if args.dashboard:
        previews = {image["sha256"]: image["path"]
                    for row in [*data["roms"], *data["proposals"]]
                    for image in row["artwork"]}
        print(json.dumps({"html": page(data, hosted=True), "previews": previews}))
        return 0
    if args.json:
        print(json.dumps(data, indent=2))
        return 0
    out = args.cache / "index.html"
    write_atomic(out, page(data))
    if args.open:
        return subprocess.run(["/usr/bin/open", str(out)]).returncode
    if args.gallery:
        paths = list(
            dict.fromkeys(
                i["path"]
                for r in [*data["roms"], *data["proposals"]]
                for i in r["artwork"]
            )
        )
        if not paths:
            print("No verified images in the library", file=sys.stderr)
            return 1
        agent = Path(
            os.environ.get("BARISTA_AGENT_BINARY")
            or "~/.cache/barista-agent/release/barista-agent"
        ).expanduser()
        return subprocess.run([str(agent), "view", *paths]).returncode
    print(out)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, configparser.Error) as exc:
        print(exc, file=sys.stderr)
        sys.exit(1)
