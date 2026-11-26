#!/usr/bin/env python3
"""Read-only JSON feed for the Barista Files Hub page.

One object on stdout. Missing or unreadable sources become an empty list and a
short string in ``errors``; the process still exits 0.

Expensive work is cached under ``${TMPDIR}/barista_agent_hub`` (override with
``BARISTA_HUB_CACHE``). Context-root discovery is reused while the directories
that were listed keep the same mtimes. Token scans keep a per-file byte offset
plus partial sums, and a fresh summary is reused for about 60 seconds.

The walk does not descend into handoff build trees (anything two levels under
a ``handoffs`` directory) or into dependency, embedding, and payload folders.
Those trees are not the notes the Hub is meant to show, and on this machine a
single handoff folder can hold hundreds of thousands of files.
"""

from __future__ import annotations

import argparse
import hashlib
import importlib.util
import json
import os
import re
import sqlite3
import sys
import time
from datetime import datetime, timedelta
from pathlib import Path

DOC_SUFFIXES = {".md", ".org", ".txt", ".json", ".toml", ".yml", ".yaml"}
SKIP_DIRS = {
    ".git", ".hg", ".svn", "__pycache__", "node_modules", "embeddings",
    "payloads", "patches", "archive", "build", "dist", ".build",
    "DerivedData", "datasets", "models", "site-packages",
}
KINDS = ("note", "scratchpad", "handoff", "memory", "board", "inbox", "knowledge", "other")
SECTIONS = ("afs", "handoffs", "review", "agents", "tokens")
APPS = ("agy", "claude", "codex", "cursor", "local", "other")
AGENT_NAMES = ("agy", "claude", "codex", "cursor", "local")
COUNT_KEYS = ("input", "output", "cache_read", "cache_write")
TOKEN_TTL = 60.0
REPORT_TTL = 60.0
HEAD_BYTES = 8192
MAX_DOC_BYTES = 1_000_000

# USD per 1,000,000 tokens: (input, output, cache_read, cache_write).
# Keys must be the exact model id from the transcript. This table is empty
# because the model ids on this machine are not in a price list this script
# can stand behind. cost_usd stays null until a row matches every model that
# contributed tokens. Do not put guessed prices here.
PRICE_PER_MILLION: dict[str, tuple[float, float, float, float]] = {}

HEADING = re.compile(r"(?m)^#\s+(.+?)\s*$")
FIELD = re.compile(r"(?im)^(?:%s)\s*[:=]\s*\"?([^\"\n]+?)\"?\s*$")
AGENT_FIELD = re.compile(
    r"(?im)^(?:agent_name|agent|author)\s*[:=]\s*\"?([A-Za-z0-9_.:@/-]+)\"?"
)
TIME_FIELD = re.compile(
    r"(?im)^(?:created_at|timestamp|updated|time)\s*[:=]\s*\"?([^\"\n]+?)\"?\s*$"
)
ACK_LIST = re.compile(r"(?is)acknowledged_by\s*[:=]\s*\[([^\]]*)\]")
REVIEW_SUFFIXES = {".md", ".markdown", ".org", ".txt"}
DRAFT_MARKER = re.compile(r"(?im)^(?:status|state)\s*[:=]\s*\"?draft\b")

STATS = {
    "token_files_opened": 0,
    "token_ttl": "",
    "report_cache": "",
    "roots_cache": "",
}

_AGENT_SESSIONS = None


def iso_now() -> str:
    return datetime.now().astimezone().isoformat(timespec="seconds")


def iso_from_epoch(ts: float) -> str:
    return datetime.fromtimestamp(ts, datetime.now().astimezone().tzinfo).isoformat(timespec="seconds")


def parse_time(value: str) -> datetime | None:
    raw = (value or "").strip().strip('"').strip("'")
    if not raw:
        return None
    if raw.endswith("Z"):
        raw = raw[:-1] + "+00:00"
    try:
        parsed = datetime.fromisoformat(raw)
    except ValueError:
        parsed = None
        for fmt in ("%Y-%m-%d %H:%M:%S", "%Y-%m-%d"):
            try:
                parsed = datetime.strptime(raw[:19] if " " in fmt else raw[:10], fmt)
                break
            except ValueError:
                continue
        if parsed is None:
            return None
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=datetime.now().astimezone().tzinfo)
    return parsed


def local_day(moment: datetime) -> str:
    return moment.astimezone().date().isoformat()


def empty_counts() -> dict:
    return {"input": 0, "output": 0, "cache_read": 0, "cache_write": 0, "total": 0, "cost_usd": None}


def fresh_counts() -> dict:
    return {"input": 0, "output": 0, "cache_read": 0, "cache_write": 0}


def finalize_counts(counts: dict, model_totals: dict[str, dict] | None = None) -> dict:
    total = sum(int(counts.get(key) or 0) for key in COUNT_KEYS)
    shaped = {key: int(counts.get(key) or 0) for key in COUNT_KEYS}
    shaped["total"] = total
    shaped["cost_usd"] = cost_for(model_totals or {})
    return shaped


def cost_for(model_totals: dict[str, dict]) -> float | None:
    """Price ``model_totals`` from ``PRICE_PER_MILLION``. Null when any token is unpriced."""
    if not model_totals or not any(sum(bucket.values()) for bucket in model_totals.values()):
        return None
    if not PRICE_PER_MILLION:
        return None
    cost = 0.0
    for model, counts in model_totals.items():
        price = PRICE_PER_MILLION.get(model)
        if price is None:
            return None
        for key, rate in zip(COUNT_KEYS, price):
            cost += (int(counts.get(key) or 0) / 1_000_000) * rate
    return round(cost, 6)


def daily_skeleton(today: datetime | None = None) -> list[dict]:
    end = (today or datetime.now().astimezone()).date()
    start = end - timedelta(days=13)
    days = []
    cursor = start
    while cursor <= end:
        days.append({"date": cursor.isoformat(), "total": 0})
        cursor += timedelta(days=1)
    return days


def empty_tokens() -> dict:
    return {
        "today": empty_counts(),
        "week": empty_counts(),
        "by_app": [],
        "by_model": [],
        "daily": daily_skeleton(),
    }


def empty_report() -> dict:
    return {
        "generated_at": iso_now(),
        "afs": [],
        "handoffs": [],
        "review": [],
        "agents": [],
        "runs": [],
        "providers": [],
        "tokens": empty_tokens(),
        "errors": [],
    }


def cache_dir() -> Path:
    override = os.environ.get("BARISTA_HUB_CACHE", "").strip()
    if override:
        root = Path(override).expanduser()
    else:
        tmp = os.environ.get("TMPDIR") or os.environ.get("TEMP") or "/tmp"
        root = Path(tmp) / "barista_agent_hub"
    root.mkdir(parents=True, exist_ok=True)
    return root.resolve()


def cache_file(name: str) -> Path:
    root = cache_dir()
    path = (root / name).resolve()
    if path != root and root not in path.parents:
        raise RuntimeError("refusing to write outside the hub cache")
    return path


def read_json(path: Path):
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None


def write_json(path: Path, payload) -> None:
    path = cache_file(path.name) if path.parent == cache_dir() else path
    # ``path`` is already inside the cache when callers use cache_file().
    blob = json.dumps(payload, separators=(",", ":"))
    temporary = path.with_suffix(path.suffix + ".tmp")
    temporary.write_text(blob, encoding="utf-8")
    os.replace(temporary, path)


def cache_is_fresh(payload, ttl: float) -> bool:
    if not isinstance(payload, dict):
        return False
    saved = payload.get("saved_at")
    if not isinstance(saved, (int, float)):
        return False
    return (time.time() - float(saved)) <= ttl


class Roots:
    def __init__(self) -> None:
        home = Path(os.environ.get("BARISTA_HUB_HOME", "").strip() or Path.home()).expanduser()
        self.home = home
        self.src = Path(os.environ.get("BARISTA_HUB_SRC", "").strip() or (home / "src")).expanduser()
        self.context = Path(
            os.environ.get("BARISTA_HUB_CONTEXT", "").strip() or (home / ".context")
        ).expanduser()
        self.claude = Path(os.environ.get("BARISTA_HUB_CLAUDE", "").strip() or (home / ".claude")).expanduser()
        self.codex = Path(os.environ.get("BARISTA_HUB_CODEX", "").strip() or (home / ".codex")).expanduser()
        self.antigravity = Path(
            os.environ.get("BARISTA_HUB_ANTIGRAVITY", "").strip() or (home / ".gemini" / "antigravity")
        ).expanduser()
        self.runs = Path(
            os.environ.get("BARISTA_HUB_RUNS_DIR", "").strip()
            or (home / ".local" / "state" / "barista" / "hub" / "runs")
        ).expanduser()
        plans = os.environ.get("BARISTA_HUB_PLANS", "").strip()
        self.plans = Path(plans).expanduser() if plans else (self.claude / "plans")
        self.approvals = approvals_path(home)
        self.cursor_usage = optional_usage(
            "BARISTA_HUB_CURSOR_USAGE",
            [home / ".cursor" / "usage.json", home / ".cursor" / "token_usage.json"],
        )


def approvals_path(home: Path) -> Path:
    for env_name in ("BARISTA_HUB_APPROVALS", "AFS_AGENT_APPROVALS_DB"):
        value = os.environ.get(env_name, "").strip()
        if value:
            return Path(value).expanduser()
    legacy = os.environ.get("AFS_AGENT_APPROVALS_PATH", "").strip()
    if legacy:
        path = Path(legacy).expanduser()
        if path.suffix in {".sqlite3", ".sqlite", ".db", ".json"}:
            sibling = path.with_suffix(".sqlite3")
            if path.suffix == ".json" and sibling.is_file():
                return sibling
            return path
    sqlite_path = home / ".config" / "afs" / "agents" / "approvals.sqlite3"
    json_path = home / ".config" / "afs" / "agents" / "approvals.json"
    if sqlite_path.is_file():
        return sqlite_path
    return json_path


def optional_usage(env_name: str, defaults: list[Path]) -> Path | None:
    value = os.environ.get(env_name, "").strip()
    if value:
        return Path(value).expanduser()
    for path in defaults:
        if path.is_file():
            return path
    return None


def note_error(errors: list[str], message: str) -> None:
    text = " ".join(str(message).split())
    if len(text) > 180:
        text = text[:177] + "..."
    if text and text not in errors:
        errors.append(text)


def discover_src_contexts(src: Path, errors: list[str]) -> tuple[list[Path], list]:
    """Find ``.context`` directories at depth <= 4 and record directory mtimes."""
    found: list[Path] = []
    signature: list[list] = []
    if not src.is_dir():
        note_error(errors, f"src root missing: {src}")
        return found, signature

    def walk(path: Path, depth: int) -> None:
        try:
            stat = path.stat()
            entries = list(os.scandir(path))
        except OSError:
            note_error(errors, f"unreadable directory: {path}")
            return
        signature.append([str(path), stat.st_mtime_ns])
        for entry in entries:
            try:
                is_dir = entry.is_dir(follow_symlinks=False)
            except OSError:
                continue
            if not is_dir:
                continue
            child_depth = depth + 1
            if entry.name == ".context" and child_depth <= 4:
                found.append(Path(entry.path))
                continue
            if entry.name.startswith(".") or entry.name in SKIP_DIRS:
                continue
            if child_depth < 4:
                walk(Path(entry.path), child_depth)

    walk(src, 0)
    return found, signature


def signature_matches(saved, src: Path) -> bool:
    """True when every listed directory still has the mtime from the last walk."""
    if not isinstance(saved, list):
        return False
    if not saved:
        return not src.is_dir()
    for item in saved:
        if not isinstance(item, list) or len(item) != 2:
            return False
        path, mtime_ns = item
        try:
            if Path(path).stat().st_mtime_ns != mtime_ns:
                return False
        except OSError:
            return False
    return True


def context_roots(roots: Roots, errors: list[str], use_cache: bool) -> list[Path]:
    projects = roots.context / "projects"
    global_root = roots.context / "global"
    if not roots.context.exists():
        note_error(errors, f"afs context missing: {roots.context}")
    elif not projects.is_dir():
        note_error(errors, f"afs projects missing: {projects}")
    if roots.context.exists() and not global_root.is_dir():
        note_error(errors, f"afs global missing: {global_root}")

    cache_path = cache_file("context_roots.json")
    cached = read_json(cache_path) if use_cache else None
    src_contexts: list[Path] = []
    if (
        isinstance(cached, dict)
        and cached.get("src") == str(roots.src)
        and signature_matches(cached.get("signature"), roots.src)
    ):
        STATS["roots_cache"] = "hit"
        src_contexts = [Path(item) for item in cached.get("contexts") or [] if Path(item).is_dir()]
    else:
        STATS["roots_cache"] = "miss"
        src_contexts, signature = discover_src_contexts(roots.src, errors)
        if use_cache:
            try:
                write_json(cache_path, {
                    "src": str(roots.src),
                    "signature": signature,
                    "contexts": [str(path) for path in src_contexts],
                })
            except OSError as exc:
                note_error(errors, f"cache write failed: {exc}")

    ordered: list[Path] = []
    if projects.is_dir():
        try:
            for entry in os.scandir(projects):
                if entry.is_dir(follow_symlinks=False):
                    ordered.append(Path(entry.path))
        except OSError:
            note_error(errors, f"unreadable directory: {projects}")
    if global_root.is_dir():
        ordered.append(global_root)
    ordered.extend(src_contexts)
    unique = []
    seen = set()
    for path in ordered:
        key = str(path)
        if key not in seen:
            seen.add(key)
            unique.append(path)
    return unique


def project_name(root: Path) -> str:
    if root.name == "global" and root.parent.name == ".context":
        return "global"
    if root.parent.name == "projects":
        return root.name
    if root.name == ".context":
        return root.parent.name or "context"
    return root.name


def kind_for(path: Path) -> str:
    parts = {part.lower() for part in path.parts}
    name = path.name.lower()
    if "handoffs" in parts or "handoff" in name:
        return "handoff"
    if "inbox" in parts or name.startswith("inbox"):
        return "inbox"
    if "board" in parts or name.startswith("board"):
        return "board"
    if "items" in parts and path.suffix.lower() in {".md", ".org", ".txt"}:
        return "board"
    if "memory" in parts:
        return "memory"
    if "knowledge" in parts:
        return "knowledge"
    if "notes" in parts or name.startswith("note"):
        return "note"
    if "scratchpad" in parts:
        return "scratchpad"
    return "other"


def walk_docs(root: Path, errors: list[str]) -> list[tuple[float, Path]]:
    found: list[tuple[float, Path]] = []
    stack = [root]
    while stack:
        current = stack.pop()
        try:
            entries = list(os.scandir(current))
        except OSError:
            note_error(errors, f"unreadable directory: {current}")
            continue
        for entry in entries:
            name = entry.name
            if name.startswith("."):
                continue
            try:
                is_dir = entry.is_dir(follow_symlinks=False)
            except OSError:
                continue
            if is_dir:
                if name in SKIP_DIRS:
                    continue
                # A handoff folder often contains ROM copies and build output.
                # Keep the session directory itself (depth 1) and skip whatever
                # it unpacked underneath.
                if name != "handoffs":
                    parts = Path(entry.path).parts
                    if "handoffs" in parts:
                        depth = len(parts) - 1 - parts.index("handoffs")
                        if depth >= 2:
                            continue
                stack.append(Path(entry.path))
                continue
            if Path(name).suffix.lower() not in DOC_SUFFIXES:
                continue
            try:
                stat = entry.stat(follow_symlinks=False)
            except OSError:
                continue
            if stat.st_size > MAX_DOC_BYTES:
                continue
            found.append((stat.st_mtime, Path(entry.path)))
    return found


def read_head(path: Path, errors: list[str] | None = None) -> str:
    try:
        with path.open("rb") as handle:
            return handle.read(HEAD_BYTES).decode("utf-8", "replace")
    except OSError:
        if errors is not None:
            note_error(errors, f"unreadable file: {path}")
        return ""


def first_field(text: str, names: str) -> str:
    match = re.search(FIELD.pattern % names, text, re.I | re.M)
    return match.group(1).strip() if match else ""


def title_of(text: str, path: Path) -> str:
    match = HEADING.search(text)
    title = match.group(1).strip() if match else path.stem
    return " ".join(title.split())[:160]


def agent_of(text: str, path: Path) -> str:
    match = AGENT_FIELD.search(text)
    if match:
        return match.group(1).strip()
    for part in path.parts:
        lowered = part.lower()
        if lowered in AGENT_NAMES:
            return lowered
        for name in AGENT_NAMES:
            if lowered.startswith(name + "-") or lowered.startswith(name + "_"):
                return name
    return ""


def time_of(text: str, mtime: float) -> tuple[str, float]:
    match = TIME_FIELD.search(text)
    parsed = parse_time(match.group(1)) if match else None
    if parsed is None:
        return iso_from_epoch(mtime), mtime
    return parsed.astimezone().isoformat(timespec="seconds"), parsed.timestamp()


def marker_reason(text: str) -> str:
    if re.search(r"(?i)needs review", text):
        return "needs review"
    if re.search(r"(?i)review requested", text):
        return "review requested"
    if DRAFT_MARKER.search(text[:1500]):
        return "draft"
    return ""


def status_of(text: str) -> str:
    if re.search(r"(?i)\b(?:closed)\s*[:=]\s*true\b", text) or re.search(
        r"(?i)^(?:status|state)\s*[:=]\s*\"?(?:done|closed)\b", text, re.M
    ):
        return "done"
    if re.search(r"(?i)^(?:status|state)\s*[:=]\s*\"?(?:acked|acknowledged)\b", text, re.M):
        return "acked"
    acknowledged = ACK_LIST.search(text)
    if acknowledged and acknowledged.group(1).strip():
        return "acked"
    if re.search(r"(?i)^(?:status|state)\s*[:=]\s*\"?open\b", text, re.M):
        return "open"
    return ""


_EVENT_CACHE: dict[str, list] = {}


def events_for(path: Path) -> list[dict]:
    for parent in path.parents:
        if parent.name != "handoffs":
            if parent.name == ".context":
                break
            continue
        events_path = parent / "_events.jsonl"
        key = str(events_path)
        if key in _EVENT_CACHE:
            return _EVENT_CACHE[key]
        events = []
        try:
            with events_path.open("r", encoding="utf-8", errors="replace") as handle:
                for line in handle:
                    if "acknowledged" not in line and "closed" not in line:
                        continue
                    try:
                        record = json.loads(line)
                    except ValueError:
                        continue
                    if isinstance(record, dict):
                        events.append(record)
        except OSError:
            events = []
        _EVENT_CACHE[key] = events
        return events
    return []


def apply_events(path: Path, text: str, status: str) -> str:
    if status in {"acked", "done"}:
        return status
    revision = first_field(text, "revision_id")
    stream = first_field(text, "stream_id")
    if not revision and not stream:
        return status
    found = ""
    for event in events_for(path):
        kind = str(event.get("kind") or "")
        revision_id = str(event.get("revision_id") or "")
        stream_id = str(event.get("stream_id") or "")
        matches_revision = bool(revision) and revision_id == revision
        matches_stream = bool(stream) and stream_id == stream
        if kind == "closed" and (matches_revision or matches_stream):
            return "done"
        if kind == "acknowledged" and matches_revision:
            found = "acked"
    return found or status


def describe(path: Path, mtime: float, project: str, errors: list[str]) -> dict:
    text = read_head(path, errors)
    when, stamp = time_of(text, mtime)
    kind = kind_for(path)
    status = apply_events(path, text, status_of(text)) if kind == "handoff" else ""
    return {
        "time": when,
        "stamp": stamp,
        "project": project,
        "kind": kind,
        "title": title_of(text, path),
        "path": str(path.resolve()),
        "agent": agent_of(text, path),
        "status": status,
        "reason": marker_reason(text),
        "sender": agent_of(text, path),
    }


def collect_documents(roots: Roots, errors: list[str], use_cache: bool, limit: int) -> tuple[list[dict], list[Path]]:
    """Stat context files, then read only the newest notes and handoffs.

    The full tree can be huge (handoff build folders, hivemind logs). Kind comes
    from the path, so the expensive head-read is limited to the rows the feed
    can actually return plus a small pool of recent docs for review markers.
    """
    contexts = context_roots(roots, errors, use_cache)
    files: list[tuple[float, Path, str]] = []
    for root in contexts:
        project = project_name(root)
        try:
            for mtime, path in walk_docs(root, errors):
                files.append((mtime, path, project))
        except OSError:
            note_error(errors, f"unreadable context: {root}")
    files.sort(key=lambda item: item[0], reverse=True)
    other_cap = max(200, limit)
    handoff_cap = 40
    other_n = 0
    handoff_n = 0
    chosen: list[tuple[float, Path, str]] = []
    for mtime, path, project in files:
        if kind_for(path) == "handoff":
            if handoff_n >= handoff_cap:
                continue
            handoff_n += 1
        else:
            if other_n >= other_cap:
                if handoff_n >= handoff_cap:
                    break
                continue
            other_n += 1
        chosen.append((mtime, path, project))
    _EVENT_CACHE.clear()
    found = []
    for mtime, path, project in chosen:
        try:
            found.append(describe(path, mtime, project, errors))
        except OSError:
            note_error(errors, f"unreadable file: {path}")
    found.sort(key=lambda item: item.get("stamp") or 0, reverse=True)
    return found, contexts


def afs_rows(docs: list[dict], limit: int) -> list[dict]:
    rows = []
    for item in docs[:limit]:
        kind = item.get("kind") if item.get("kind") in KINDS else "other"
        rows.append({
            "time": item.get("time") or "",
            "project": item.get("project") or "",
            "kind": kind,
            "title": item.get("title") or "",
            "path": item.get("path") or "",
            "agent": item.get("agent") or "",
        })
    return rows


def handoff_rows(docs: list[dict], limit: int) -> list[dict]:
    rows = []
    for item in docs:
        if item.get("kind") != "handoff" or Path(item.get("path") or "").suffix.lower() not in REVIEW_SUFFIXES:
            continue
        rows.append({
            "time": item.get("time") or "",
            "project": item.get("project") or "",
            "title": item.get("title") or "",
            "path": item.get("path") or "",
            "from": item.get("sender") or "",
            "status": item.get("status") if item.get("status") in {"open", "acked", "done"} else "",
        })
        if len(rows) >= limit:
            break
    return rows


def review_rows(docs: list[dict], extras: list[dict], limit: int) -> list[dict]:
    rows = []
    seen = set()
    for item in docs:
        # Only documents a person reads; receipts and manifests are not review.
        if Path(item.get("path") or "").suffix.lower() not in REVIEW_SUFFIXES:
            continue
        reason = ""
        # A handoff with no recorded status is listed under handoffs, not here:
        # most handoff files never record one, and they would fill the badge.
        if item.get("kind") == "handoff" and item.get("status") == "open":
            reason = "handoff open"
        elif item.get("reason"):
            reason = item["reason"]
        if not reason:
            continue
        key = (item.get("path"), reason)
        if key in seen:
            continue
        seen.add(key)
        rows.append({
            "time": item.get("time") or "",
            "stamp": item.get("stamp") or 0,
            "project": item.get("project") or "",
            "title": item.get("title") or "",
            "path": item.get("path") or "",
            "reason": reason,
        })
    rows.extend(extras)
    rows.sort(key=lambda item: item.get("stamp") or 0, reverse=True)
    trimmed = []
    for item in rows[:limit]:
        trimmed.append({
            "time": item.get("time") or "",
            "project": item.get("project") or "",
            "title": item.get("title") or "",
            "path": item.get("path") or "",
            "reason": item.get("reason") or "",
            "request_id": item.get("request_id") or "",
        })
    return trimmed


def connect_ro(path: Path):
    return sqlite3.connect(f"{path.resolve().as_uri()}?mode=ro", uri=True, timeout=0.5)


def approval_rows(roots: Roots, context_list: list[Path], errors: list[str]) -> list[dict]:
    rows = []
    path = roots.approvals
    if path is None or not path.is_file():
        note_error(errors, f"afs approvals missing: {path}")
    else:
        rows.extend(read_gate(path, errors))
    for root in context_list:
        for relative in ("global/work_assistant.sqlite3", ".afs/compat/global/work_assistant.sqlite3"):
            database = root / relative
            if database.is_file():
                rows.extend(read_work_approvals(database, project_name(root), errors))
    return rows


def read_gate(path: Path, errors: list[str]) -> list[dict]:
    if path.suffix == ".json":
        return read_gate_json(path, errors)
    try:
        with connect_ro(path) as db:
            records = db.execute(
                "SELECT request_id, agent, action, detail, created_at FROM approval_requests "
                "WHERE status = 'pending' ORDER BY created_at DESC LIMIT 20"
            ).fetchall()
    except sqlite3.Error:
        note_error(errors, f"unreadable approvals: {path}")
        return []
    rows = []
    for request_id, agent, action, detail, created in records:
        parsed = parse_time(str(created or ""))
        stamp = parsed.timestamp() if parsed else 0
        rows.append({
            "time": parsed.astimezone().isoformat(timespec="seconds") if parsed else "",
            "stamp": stamp,
            "project": "afs",
            "title": " ".join(str(detail or action or "approval").split())[:160],
            "path": str(path.resolve()),
            "reason": f"approval pending: {action or agent or 'request'}",
            "request_id": str(request_id or ""),
        })
    return rows


def read_gate_json(path: Path, errors: list[str]) -> list[dict]:
    try:
        payload = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        note_error(errors, f"unreadable approvals: {path}")
        return []
    if isinstance(payload, list):
        records = payload
    elif isinstance(payload, dict):
        records = payload.get("approvals") or []
    else:
        records = []
    rows = []
    for record in records:
        if not isinstance(record, dict) or str(record.get("status") or "pending") != "pending":
            continue
        created = str(record.get("created_at") or record.get("timestamp") or "")
        parsed = parse_time(created)
        rows.append({
            "time": parsed.astimezone().isoformat(timespec="seconds") if parsed else "",
            "stamp": parsed.timestamp() if parsed else 0,
            "project": "afs",
            "title": " ".join(str(record.get("detail") or record.get("action") or "approval").split())[:160],
            "path": str(path.resolve()),
            "reason": f"approval pending: {record.get('action') or record.get('agent') or 'request'}",
            "request_id": str(record.get("request_id") or ""),
        })
    return rows


def read_work_approvals(path: Path, project: str, errors: list[str]) -> list[dict]:
    try:
        with connect_ro(path) as db:
            records = db.execute(
                "SELECT action, summary, created_at, requested_by FROM approvals "
                "WHERE status = 'pending' ORDER BY created_at DESC LIMIT 20"
            ).fetchall()
    except sqlite3.Error:
        note_error(errors, f"unreadable work approvals: {path}")
        return []
    rows = []
    for action, summary, created, _requested in records:
        parsed = parse_time(str(created or ""))
        rows.append({
            "time": parsed.astimezone().isoformat(timespec="seconds") if parsed else "",
            "stamp": parsed.timestamp() if parsed else 0,
            "project": project,
            "title": " ".join(str(summary or action or "approval").split())[:160],
            "path": str(path.resolve()),
            "reason": f"approval pending: {action or 'work'}",
        })
    return rows


def plan_rows(roots: Roots, errors: list[str]) -> list[dict]:
    # Claude Code makes this folder only once plan mode has been used, so a
    # missing one is normal and not worth a warning on the hub.
    if not roots.plans.is_dir():
        return []
    cutoff = time.time() - 7 * 86400
    rows = []
    try:
        entries = list(os.scandir(roots.plans))
    except OSError:
        note_error(errors, f"unreadable directory: {roots.plans}")
        return []
    for entry in entries:
        if not entry.is_file(follow_symlinks=False):
            continue
        if Path(entry.name).suffix.lower() not in DOC_SUFFIXES:
            continue
        try:
            stat = entry.stat(follow_symlinks=False)
        except OSError:
            continue
        if stat.st_mtime < cutoff:
            continue
        path = Path(entry.path)
        text = read_head(path, errors)
        rows.append({
            "time": iso_from_epoch(stat.st_mtime),
            "stamp": stat.st_mtime,
            "project": "claude",
            "title": title_of(text, path),
            "path": str(path.resolve()),
            "reason": "plan from the last 7 days",
        })
    rows.sort(key=lambda item: item["stamp"], reverse=True)
    return rows


def import_agent_sessions():
    global _AGENT_SESSIONS
    if _AGENT_SESSIONS is not None:
        return _AGENT_SESSIONS
    script = Path(__file__).resolve().parent / "agent_sessions.py"
    spec = importlib.util.spec_from_file_location("barista_agent_sessions", script)
    if spec is None or spec.loader is None:
        raise ImportError(script)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    _AGENT_SESSIONS = module
    return module


_AGENT_DISPATCH = None


def import_agent_dispatch():
    global _AGENT_DISPATCH
    if _AGENT_DISPATCH is not None:
        return _AGENT_DISPATCH
    script = Path(__file__).resolve().parent / "agent_dispatch.py"
    spec = importlib.util.spec_from_file_location("barista_agent_dispatch", script)
    if spec is None or spec.loader is None:
        raise ImportError(script)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    _AGENT_DISPATCH = module
    return module


def map_sessions(sessions: list, now: float | None = None, focus_fn=None) -> list[dict]:
    moment = time.time() if now is None else now
    if focus_fn is None:
        try:
            focus_fn = import_agent_sessions().focus_command
        except Exception:
            focus_fn = None
    rows = []
    for session in sessions:
        if not isinstance(session, dict):
            continue
        tool = str(session.get("tool") or "other")
        app = tool if tool in APPS else "other"
        needs_text = " ".join(str(session.get("needs") or "").split())
        if needs_text:
            status = "waiting"
        elif session.get("working"):
            status = "working"
        elif str(session.get("detail") or "").lower() in {"done", "complete", "completed"}:
            status = "done"
        else:
            status = "idle"
        try:
            idle = float(session.get("idle") or 0)
        except (TypeError, ValueError):
            idle = 0
        target = str(session.get("target") or "")
        cwd = str(session.get("cwd") or "")
        if not cwd and target.startswith("cursor:"):
            cwd = target.split(":", 1)[1]
        path = str(session.get("path") or "") or cwd
        title = " ".join(str(session.get("title") or "session").split())
        focus = focus_fn(target) if (target and focus_fn is not None) else ""
        rows.append({
            "name": title,
            "app": app,
            "status": status,
            "title": needs_text or title,
            "needs": needs_text,
            "cwd": cwd,
            "updated": iso_from_epoch(max(0, moment - idle)),
            "path": path,
            "focus": focus,
            "run_id": str(session.get("run_id") or ""),
            "tmux": str(session.get("tmux") or ""),
        })
    return rows


def collect_dispatch_state(roots: Roots, errors: list[str], limit: int = 20) -> tuple[list[dict], list[dict]]:
    prior_no_probe = os.environ.get("BARISTA_DISPATCH_NO_LOCAL_PROBE")
    isolated = roots.home != Path.home() and os.environ.get("BARISTA_DISPATCH_FORCE_LOCAL_PROBE") != "1"
    if isolated:
        os.environ["BARISTA_DISPATCH_NO_LOCAL_PROBE"] = "1"
    try:
        dispatch = import_agent_dispatch()
        providers = dispatch.probe_providers()
        runs = dispatch.list_runs(limit=limit, runs_dir=roots.runs)
        return providers, runs
    except Exception as exc:
        note_error(errors, f"dispatch: {exc.__class__.__name__}")
        return [], []
    finally:
        if isolated:
            if prior_no_probe is None:
                os.environ.pop("BARISTA_DISPATCH_NO_LOCAL_PROBE", None)
            else:
                os.environ["BARISTA_DISPATCH_NO_LOCAL_PROBE"] = prior_no_probe


def collect_agents(roots: Roots, errors: list[str], limit: int) -> list[dict]:
    try:
        module = import_agent_sessions()
        home = roots.home
        module.HOME = home
        module.APP_SUPPORT = home / "Library" / "Application Support"
        module.CURSOR_DB = module.APP_SUPPORT / "Cursor" / "User" / "globalStorage" / "state.vscdb"
        module.CLAUDE_DESKTOP_SESSIONS = module.APP_SUPPORT / "Claude" / "claude-code-sessions"
        module.BADGES_FILE = home / ".config" / "sketchybar" / "cache" / "agent_sessions.json"
        snapshot = module.snapshot()
        sessions = snapshot.get("sessions") if isinstance(snapshot, dict) else []
        focus_fn = module.focus_command
    except Exception as exc:
        note_error(errors, f"agents: {exc.__class__.__name__}")
        return []
    return map_sessions(sessions or [], focus_fn=focus_fn)[:limit]


def add_usage(buckets: dict, day: str, model: str, counts: dict) -> None:
    if not any(counts.values()):
        return
    day_bucket = buckets.setdefault(day, {})
    current = day_bucket.setdefault(model or "unknown", fresh_counts())
    for key in COUNT_KEYS:
        current[key] += int(counts.get(key) or 0)


def extract_str(blob: bytes, key: bytes) -> str:
    """Read a JSON string after ``key`` (``b'"model":"'``). A single space after the colon is allowed."""
    spaced = key.replace(b'":"', b'": "', 1)
    for token in (key, spaced):
        index = blob.find(token)
        if index < 0:
            continue
        start = index + len(token)
        end = blob.find(b'"', start)
        if end < 0:
            continue
        return blob[start:end].decode("utf-8", "replace")
    return ""


def is_assistant(line: bytes) -> bool:
    return (
        b'"type":"assistant"' in line
        or b'"type": "assistant"' in line
        or b'"role":"assistant"' in line
        or b'"role": "assistant"' in line
    )


def claude_usage(line: bytes):
    if b'"usage":' not in line or not is_assistant(line):
        return None
    decoder = json.JSONDecoder()
    index = 0
    usage = None
    brace = 0
    while True:
        found = line.find(b'"usage":', index)
        if found < 0:
            break
        brace = line.find(b"{", found, found + 40)
        if brace < 0:
            break
        window = line[brace:brace + 8192].decode("utf-8", "replace")
        try:
            obj, _end = decoder.raw_decode(window)
        except ValueError:
            index = found + 7
            continue
        if isinstance(obj, dict) and "input_tokens" in obj:
            usage = obj
            break
        index = found + 7
    if usage is None:
        return None
    head = line[:4096]
    tail = line[-4096:]
    pre = line[max(0, brace - 2500):brace]
    model = extract_str(pre, b'"model":"') or extract_str(head, b'"model":"') or extract_str(tail, b'"model":"') or "unknown"
    message_id = extract_str(head, b'"id":"')
    if not message_id.startswith("msg_"):
        message_id = extract_str(pre, b'"id":"')
    if not message_id.startswith("msg_"):
        message_id = extract_str(tail, b'"uuid":"') or extract_str(head, b'"uuid":"')
    request_id = extract_str(tail, b'"requestId":"') or extract_str(head, b'"requestId":"')
    timestamp = extract_str(tail, b'"timestamp":"') or extract_str(head, b'"timestamp":"')
    counts = {
        "input": int(usage.get("input_tokens") or 0),
        "output": int(usage.get("output_tokens") or 0),
        "cache_read": int(usage.get("cache_read_input_tokens") or 0),
        "cache_write": int(usage.get("cache_creation_input_tokens") or 0),
    }
    return message_id, request_id, timestamp, model, counts


def consume_claude_line(line: bytes, state: dict, mtime: float) -> None:
    parsed = claude_usage(line)
    if parsed is None:
        return
    message_id, request_id, timestamp, model, counts = parsed
    if not message_id and not request_id:
        message_id = hashlib.sha1(line[:200]).hexdigest()
    key = f"{message_id}|{request_id}"
    seen = state["seen"]
    seen_counts = state.setdefault("seen_counts", {})
    moment = parse_time(timestamp) or datetime.fromtimestamp(mtime, datetime.now().astimezone().tzinfo)
    day = local_day(moment)
    if key in seen_counts:
        prev_day, prev_model, prev_counts = seen_counts[key]
        delta = {k: max(0, int(counts.get(k) or 0) - int(prev_counts.get(k) or 0)) for k in COUNT_KEYS}
        if not any(delta.values()):
            return
        use_model = prev_model or model
        add_usage(state["buckets"], prev_day, use_model, delta)
        seen_counts[key] = [
            prev_day,
            use_model,
            {k: max(int(counts.get(k) or 0), int(prev_counts.get(k) or 0)) for k in COUNT_KEYS},
        ]
        return
    if key in seen:
        return
    seen.add(key)
    seen_counts[key] = [day, model, dict(counts)]
    add_usage(state["buckets"], day, model, counts)


def consume_codex_line(line: bytes, state: dict, mtime: float) -> None:
    if b"turn_context" in line[:600] and b'"model"' in line[:4000]:
        model = extract_str(line[:4000], b'"model":"')
        if model and model not in {"", "null"}:
            state["model"] = model
    if b"token_count" not in line or b"last_token_usage" not in line or len(line) > 65536:
        return
    try:
        record = json.loads(line)
    except ValueError:
        return
    payload = record.get("payload") if isinstance(record, dict) else None
    if not isinstance(payload, dict) or payload.get("type") != "token_count":
        return
    info = payload.get("info") if isinstance(payload.get("info"), dict) else {}
    total_obj = info.get("total_token_usage")
    if isinstance(total_obj, dict) and total_obj:
        sig = [int(total_obj.get(k) or 0) for k in ("input_tokens", "cached_input_tokens", "output_tokens", "total_tokens")]
        if state.get("last_codex_total") == sig:
            return
        state["last_codex_total"] = sig
    last = info.get("last_token_usage") if isinstance(info.get("last_token_usage"), dict) else {}
    raw_input = int(last.get("input_tokens") or 0)
    cache_read = int(last.get("cached_input_tokens") or 0)
    cache_write = int(last.get("cache_write_input_tokens") or 0)
    output = int(last.get("output_tokens") or 0)
    counts = {
        "input": max(0, raw_input - cache_read - cache_write),
        "output": output,
        "cache_read": cache_read,
        "cache_write": cache_write,
    }
    moment = parse_time(str(record.get("timestamp") or "")) or datetime.fromtimestamp(
        mtime, datetime.now().astimezone().tzinfo
    )
    add_usage(state["buckets"], local_day(moment), state.get("model") or "unknown", counts)


def consume_agy_line(line: bytes, state: dict, mtime: float) -> None:
    if b'"input_tokens"' not in line or b'"PLANNER_RESPONSE"' not in line:
        return
    try:
        record = json.loads(line)
    except ValueError:
        return
    if not isinstance(record, dict) or record.get("type") != "PLANNER_RESPONSE":
        return
    step_index = record.get("step_index")
    key = f"step:{step_index}" if step_index is not None else hashlib.sha1(line[:200]).hexdigest()
    seen = state["seen"]
    if key in seen:
        return
    seen.add(key)
    counts = {
        "input": max(0, int(record.get("input_tokens") or 0)),
        "output": max(0, int(record.get("output_tokens") or 0)),
        "cache_read": max(0, int(record.get("cache_read_tokens") or 0)),
        "cache_write": 0,
    }
    model = str(record.get("model") or "unknown")
    moment = parse_time(str(record.get("created_at") or "")) or datetime.fromtimestamp(
        mtime, datetime.now().astimezone().tzinfo
    )
    add_usage(state["buckets"], local_day(moment), model, counts)


def scan_jsonl(path: Path, state: dict, kind: str) -> None:
    STATS["token_files_opened"] += 1
    start = int(state.get("offset") or 0)
    size = path.stat().st_size
    if start < 0 or start > size:
        start = 0
        state["buckets"] = {}
        state["seen"] = set()
        state["seen_counts"] = {}
        state["last_codex_total"] = None
    mtime = path.stat().st_mtime
    consumer = consume_claude_line if kind == "claude" else (consume_agy_line if kind == "agy" else consume_codex_line)
    with path.open("rb") as handle:
        handle.seek(start)
        pending = b""
        while True:
            chunk = handle.read(1024 * 1024)
            if not chunk:
                break
            pending += chunk
            parts = pending.split(b"\n")
            pending = parts.pop()
            for line in parts:
                consumer(line, state, mtime)
        if pending.strip() and pending.rstrip().endswith(b"}"):
            consumer(pending, state, mtime)
            start_after = size
        else:
            start_after = size - len(pending)
    state["offset"] = start_after
    state["size"] = size
    state["mtime_ns"] = path.stat().st_mtime_ns


def iter_recent_agy_files(brain_root: Path) -> list[Path]:
    if not brain_root.is_dir():
        return []
    cutoff = time.time() - 14 * 86400
    found = []
    try:
        entries = list(os.scandir(brain_root))
    except OSError:
        return found
    for entry in entries:
        try:
            if not entry.is_dir(follow_symlinks=False):
                continue
            transcript = Path(entry.path) / ".system_generated" / "logs" / "transcript.jsonl"
            if transcript.is_file() and not transcript.is_symlink() and transcript.stat().st_mtime >= cutoff:
                found.append(transcript)
        except OSError:
            continue
    return found


def iter_recent_files(root: Path, pattern_days: bool) -> list[Path]:
    if not root.is_dir():
        return []
    cutoff = time.time() - 14 * 86400
    found = []
    if pattern_days:
        today = datetime.now().astimezone().date()
        for offset in range(14):
            day = today - timedelta(days=offset)
            folder = root / f"{day:%Y}" / f"{day:%m}" / f"{day:%d}"
            if not folder.is_dir():
                continue
            try:
                entries = list(os.scandir(folder))
            except OSError:
                continue
            for entry in entries:
                if entry.name.endswith(".jsonl") and entry.is_file(follow_symlinks=False):
                    found.append(Path(entry.path))
        return found
    try:
        projects = list(os.scandir(root))
    except OSError:
        return found
    for project in projects:
        try:
            if not project.is_dir(follow_symlinks=False):
                continue
            for entry in os.scandir(project.path):
                if not entry.name.endswith(".jsonl") or not entry.is_file(follow_symlinks=False):
                    continue
                if entry.stat(follow_symlinks=False).st_mtime >= cutoff:
                    found.append(Path(entry.path))
        except OSError:
            continue
    return found


def blank_file_state(app: str) -> dict:
    return {
        "app": app,
        "size": -1,
        "mtime_ns": -1,
        "offset": 0,
        "model": "",
        "buckets": {},
        "seen": set(),
        "seen_counts": {},
        "last_codex_total": None,
    }


def restore_seen(state: dict) -> dict:
    state["seen"] = set(state.get("seen") or [])
    state["seen_counts"] = state.get("seen_counts") or {}
    state["buckets"] = state.get("buckets") or {}
    return state


def persist_state(state: dict) -> dict:
    saved = dict(state)
    seen = state.get("seen") or set()
    saved["seen"] = list(seen)
    return saved


def update_transcript(path: Path, previous: dict | None, app: str, kind: str) -> dict:
    stat = path.stat()
    state = restore_seen(previous) if isinstance(previous, dict) else blank_file_state(app)
    state["app"] = app
    same = state.get("size") == stat.st_size and state.get("mtime_ns") == stat.st_mtime_ns
    if same and int(state.get("offset") or 0) == stat.st_size:
        return state
    if stat.st_size < int(state.get("offset") or 0) or (
        state.get("mtime_ns") not in (-1, stat.st_mtime_ns) and stat.st_size == state.get("size")
    ):
        state = blank_file_state(app)
    scan_jsonl(path, state, kind)
    return state


def consume_usage_file(path: Path, app: str, state: dict) -> dict:
    STATS["token_files_opened"] += 1
    try:
        payload = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return state
    records = payload.get("records") if isinstance(payload, dict) else payload
    if not isinstance(records, list):
        return state
    buckets: dict = {}
    for record in records:
        if not isinstance(record, dict):
            continue
        moment = parse_time(str(record.get("time") or record.get("timestamp") or ""))
        if moment is None:
            continue
        counts = {
            "input": int(record.get("input") or 0),
            "output": int(record.get("output") or 0),
            "cache_read": int(record.get("cache_read") or 0),
            "cache_write": int(record.get("cache_write") or 0),
        }
        add_usage(buckets, local_day(moment), str(record.get("model") or "unknown"), counts)
    stat = path.stat()
    state["buckets"] = buckets
    state["size"] = stat.st_size
    state["mtime_ns"] = stat.st_mtime_ns
    state["offset"] = stat.st_size
    state["app"] = app
    return state


def window_days(today: datetime.date) -> tuple[str, set[str], set[str]]:
    today_key = today.isoformat()
    week = {(today - timedelta(days=offset)).isoformat() for offset in range(7)}
    fortnight = {(today - timedelta(days=offset)).isoformat() for offset in range(14)}
    return today_key, week, fortnight


def assemble_tokens(file_states: dict[str, dict]) -> dict:
    today = datetime.now().astimezone().date()
    today_key, week_keys, fortnight = window_days(today)
    today_counts = fresh_counts()
    week_counts = fresh_counts()
    today_models: dict[str, dict] = {}
    week_models: dict[str, dict] = {}
    app_today: dict[str, dict] = {}
    app_week: dict[str, dict] = {}
    daily = {row["date"]: 0 for row in daily_skeleton()}
    for state in file_states.values():
        app = state.get("app") or "other"
        if app not in APPS:
            app = "other"
        for day, models in (state.get("buckets") or {}).items():
            if day not in fortnight:
                continue
            for model, counts in models.items():
                if day == today_key:
                    for key in COUNT_KEYS:
                        today_counts[key] += int(counts.get(key) or 0)
                        today_models.setdefault(model, fresh_counts())[key] += int(counts.get(key) or 0)
                        app_today.setdefault(app, fresh_counts())[key] += int(counts.get(key) or 0)
                if day in week_keys:
                    for key in COUNT_KEYS:
                        week_counts[key] += int(counts.get(key) or 0)
                        week_models.setdefault(model, fresh_counts())[key] += int(counts.get(key) or 0)
                        app_week.setdefault(app, fresh_counts())[key] += int(counts.get(key) or 0)
                if day in daily:
                    daily[day] += sum(int(counts.get(key) or 0) for key in COUNT_KEYS)
    by_app = []
    for app in sorted(set(app_today) | set(app_week)):
        by_app.append({
            "app": app,
            "today": finalize_counts(app_today.get(app, fresh_counts())),
            "week": finalize_counts(app_week.get(app, fresh_counts())),
        })
    # Per-app cost stays null unless the price table can see model ids. The
    # aggregate below is the one that knows models. Rebuild app costs only
    # when every token for that app shares the priced model set — skipped
    # here on purpose so a mixed app does not look priced.
    by_model = []
    for model, counts in sorted(week_models.items(), key=lambda item: -sum(item[1].values())):
        by_model.append({"model": model, "week": finalize_counts(counts, {model: counts})})
    return {
        "today": finalize_counts(today_counts, today_models),
        "week": finalize_counts(week_counts, week_models),
        "by_app": by_app,
        "by_model": by_model,
        "daily": [{"date": day, "total": daily[day]} for day in sorted(daily)],
    }


def collect_tokens(roots: Roots, errors: list[str], use_cache: bool) -> dict:
    STATS["token_files_opened"] = 0
    summary_path = cache_file("token_summary.json")
    files_path = cache_file("token_files.json")
    home_key = str(roots.home)
    if use_cache:
        summary = read_json(summary_path)
        if (
            cache_is_fresh(summary, TOKEN_TTL)
            and isinstance(summary, dict)
            and summary.get("home") in (None, home_key)
            and isinstance(summary.get("tokens"), dict)
        ):
            STATS["token_ttl"] = "hit"
            return summary["tokens"]
    STATS["token_ttl"] = "miss"
    saved = read_json(files_path) if use_cache else None
    previous = (
        saved.get("files")
        if isinstance(saved, dict) and saved.get("home") in (None, home_key)
        else {}
    )
    if not isinstance(previous, dict):
        previous = {}
    states: dict[str, dict] = {}

    claude_root = roots.claude / "projects"
    if not claude_root.is_dir():
        note_error(errors, f"claude transcripts missing: {claude_root}")
    else:
        for path in iter_recent_files(claude_root, pattern_days=False):
            key = str(path)
            try:
                states[key] = update_transcript(path, previous.get(key), "claude", "claude")
            except OSError:
                note_error(errors, f"unreadable transcript: {path}")

    codex_root = roots.codex / "sessions"
    if not codex_root.is_dir():
        note_error(errors, f"codex sessions missing: {codex_root}")
    else:
        for path in iter_recent_files(codex_root, pattern_days=True):
            key = str(path)
            try:
                states[key] = update_transcript(path, previous.get(key), "codex", "codex")
            except OSError:
                note_error(errors, f"unreadable transcript: {path}")

    agy_brain = roots.antigravity / "brain"
    if agy_brain.is_dir():
        for path in iter_recent_agy_files(agy_brain):
            key = str(path)
            try:
                states[key] = update_transcript(path, previous.get(key), "agy", "agy")
            except OSError:
                note_error(errors, f"unreadable transcript: {path}")

    if roots.cursor_usage is not None:
        path = roots.cursor_usage
        if not path.is_file():
            note_error(errors, f"cursor usage missing: {path}")
        else:
            try:
                stat = path.stat()
                prior = previous.get(str(path))
                if (
                    isinstance(prior, dict)
                    and prior.get("size") == stat.st_size
                    and prior.get("mtime_ns") == stat.st_mtime_ns
                ):
                    states[str(path)] = restore_seen(prior)
                else:
                    states[str(path)] = consume_usage_file(path, "cursor", blank_file_state("cursor"))
            except OSError:
                note_error(errors, f"unreadable cursor usage: {path}")

    if roots.runs.is_dir():
        try:
            for path in roots.runs.iterdir():
                if not path.is_file() or path.suffix != ".json" or path.name.endswith(".tmp"):
                    continue
                key = f"run:{path}"
                try:
                    stat = path.stat()
                    prior = previous.get(key)
                    if (
                        isinstance(prior, dict)
                        and prior.get("size") == stat.st_size
                        and prior.get("mtime_ns") == stat.st_mtime_ns
                    ):
                        states[key] = restore_seen(prior)
                        continue
                    data = json.loads(path.read_text(encoding="utf-8"))
                except (OSError, ValueError):
                    continue
                if not isinstance(data, dict):
                    continue
                usage = data.get("usage")
                if not isinstance(usage, dict) or not any(usage.values()):
                    continue
                provider = str(data.get("provider") or "agy-sdk")
                app = "agy" if provider == "agy-sdk" else (provider if provider in APPS else "other")
                moment = parse_time(str(data.get("updated_at") or data.get("started_at") or ""))
                if moment is None:
                    moment = datetime.fromtimestamp(stat.st_mtime).astimezone()
                counts = {
                    "input": int(usage.get("prompt_token_count") or 0),
                    "output": int(usage.get("candidates_token_count") or 0) + int(usage.get("thoughts_token_count") or 0),
                    "cache_read": int(usage.get("cached_content_token_count") or 0),
                    "cache_write": 0,
                }
                if not any(counts.values()):
                    continue
                run_state = blank_file_state(app)
                add_usage(run_state["buckets"], local_day(moment), str(data.get("model") or "unknown"), counts)
                run_state["size"] = stat.st_size
                run_state["mtime_ns"] = stat.st_mtime_ns
                run_state["offset"] = stat.st_size
                states[key] = run_state
        except OSError:
            note_error(errors, f"unreadable runs dir: {roots.runs}")

    tokens = assemble_tokens(states)
    if use_cache:
        try:
            write_json(summary_path, {"saved_at": time.time(), "home": home_key, "tokens": tokens})
            write_json(files_path, {
                "saved_at": time.time(),
                "home": home_key,
                "files": {key: persist_state(value) for key, value in states.items()},
            })
        except OSError as exc:
            note_error(errors, f"cache write failed: {exc}")
    return tokens


def wanted(section: str, name: str) -> bool:
    return section in ("", name)


def build(section: str = "", limit: int = 30, use_cache: bool = True) -> dict:
    STATS["token_files_opened"] = 0
    STATS["token_ttl"] = ""
    STATS["report_cache"] = "miss"
    STATS["roots_cache"] = ""
    section = (section or "").strip().lower()
    limit = max(0, int(limit))
    roots = Roots()
    home_key = str(roots.home)
    report_name = f"report_{section or 'all'}_{limit}.json"
    report_path = cache_file(report_name)
    if use_cache:
        cached = read_json(report_path)
        if (
            cache_is_fresh(cached, REPORT_TTL)
            and isinstance(cached, dict)
            and cached.get("home") in (None, home_key)
            and isinstance(cached.get("report"), dict)
        ):
            report = dict(cached["report"])
            live_errors: list[str] = []
            if wanted(section, "agents"):
                report["agents"] = collect_agents(roots, live_errors, max(limit, 1) if section == "agents" else 100)
            if section in ("", "agents", "runs", "providers"):
                providers, runs = collect_dispatch_state(roots, live_errors)
                report["providers"] = providers
                report["runs"] = runs
            if live_errors:
                report["errors"] = list(report.get("errors") or []) + [
                    err for err in live_errors if err not in (report.get("errors") or [])
                ]
            STATS["report_cache"] = "hit"
            return report

    errors: list[str] = []
    if section and section not in SECTIONS:
        note_error(errors, f"unknown section: {section}")
        report = empty_report()
        report["errors"] = errors
        return report

    handoff_limit = min(20, limit)
    review_limit = min(20, limit)
    docs: list[dict] = []
    context_list: list[Path] = []
    if wanted(section, "afs") or wanted(section, "handoffs") or wanted(section, "review"):
        docs, context_list = collect_documents(roots, errors, use_cache, limit)
    extras: list[dict] = []
    if wanted(section, "review"):
        extras.extend(approval_rows(roots, context_list, errors))
        extras.extend(plan_rows(roots, errors))
    report = empty_report()
    if wanted(section, "afs"):
        report["afs"] = afs_rows(docs, limit)
    if wanted(section, "handoffs"):
        report["handoffs"] = handoff_rows(docs, handoff_limit)
    if wanted(section, "review"):
        report["review"] = review_rows(docs, extras, review_limit)
    if wanted(section, "agents"):
        report["agents"] = collect_agents(roots, errors, max(limit, 1) if section == "agents" else 100)
    if section in ("", "agents"):
        providers, runs = collect_dispatch_state(roots, errors)
        report["providers"] = providers
        report["runs"] = runs
    if wanted(section, "tokens") or section == "":
        if section == "" or section == "tokens":
            report["tokens"] = collect_tokens(roots, errors, use_cache)
    report["errors"] = errors
    if use_cache:
        try:
            write_json(report_path, {"saved_at": time.time(), "home": home_key, "report": report})
        except OSError as exc:
            note_error(report["errors"], f"cache write failed: {exc}")
    return report


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Print the Barista agent hub feed as one JSON object.")
    parser.add_argument("--section", default="", help="afs, handoffs, review, agents, or tokens")
    parser.add_argument("--limit", type=int, default=30, help="max afs rows (handoffs and review stay at most 20)")
    parser.add_argument("--no-cache", action="store_true", help="ignore cached discovery and token sums")
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    try:
        args = parse_args(sys.argv[1:] if argv is None else argv)
        report = build(section=args.section, limit=args.limit, use_cache=not args.no_cache)
    except SystemExit:
        raise
    except Exception as exc:
        report = empty_report()
        report["errors"] = [f"agent_hub failed: {exc.__class__.__name__}"]
    json.dump(report, sys.stdout, ensure_ascii=False, indent=2)
    sys.stdout.write("\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
