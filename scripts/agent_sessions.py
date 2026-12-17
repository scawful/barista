#!/usr/bin/env python3
"""Running coding-agent sessions for the Barista `agents` widget.

Sources (all local, no network; archived chats are skipped):
  Codex        ~/.codex/sessions/YYYY/MM/DD/*.jsonl written recently (Codex
               Desktop and CLI); names and the archived flag come from the
               `threads` table in ~/.codex/state_*.sqlite.
  Claude       ~/.claude/sessions/<pid>.json whose pid is alive (desktop and CLI);
               Claude Desktop's claude-code-sessions records give title/isArchived.
  Cursor       ~/.cursor/projects/*/agent-transcripts/**/*.jsonl written recently;
               Cursor's state.vscdb `composerData:<id>` gives name/isArchived.
  Antigravity  ~/.gemini/antigravity/conversation_summaries.db and brain/*/transcript.jsonl
               plus Antigravity SDK runs dispatched through Barista Hub.
  Local AI     Active LM Studio / Ollama models and dispatched local SDK runs.

A session needs you when it is blocked on an answer or waiting for follow-up
input inside a managed Barista Hub run (`tmux` + `agy-sdk` / CLIs).

Usage:
  agent_sessions.py json            print the snapshot
  agent_sessions.py apply           render into SketchyBar in one call, and write
                                    the sessions and per-app counts of those
                                    that need you for the Barista dock
                                    (BARISTA_AGENT_BADGES_FILE)
  agent_sessions.py badges          write only the dock's file; the dock runs
                                    this when it comes up, so its question
                                    card never waits on the bar's refresh
  agent_sessions.py focus <target>  jump to a session (app:<bundle>,
                                    pid:<pid>, cursor:<path>, agy:<id>, tmux:<name>)

Environment:
  BARISTA_AGENT_SESSION_ROOTS       optional `os.pathsep`-delimited (`:`) list
                                    of discovery roots overriding the defaults
                                    under BARISTA_AGENTS_HOME/HOME when set.
                                    Each entry may be `kind=path` (`codex`,
                                    `claude`, `cursor`, `agy`/`antigravity`,
                                    `runs`) or a plain `path` auto-detected
                                    from its on-disk layout.
"""

from __future__ import annotations

import datetime as dt
import json
import math
import os
import re
import shlex
import sqlite3
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from contextlib import closing
from pathlib import Path
from urllib.parse import unquote, urlparse

ACTIVE_SECONDS = int(os.environ.get("BARISTA_AGENTS_ACTIVE_SECONDS", "600"))
# A transcript written this recently means the agent is still producing output.
WORKING_SECONDS = int(os.environ.get("BARISTA_AGENTS_WORKING_SECONDS", "90"))
NEEDS_SECONDS = int(os.environ.get("BARISTA_AGENTS_NEEDS_SECONDS", "86400"))
# Codex files a rollout under the day the session started, so a resumed
# session keeps writing into an older day folder.
CODEX_SCAN_DAYS = int(os.environ.get("BARISTA_AGENTS_CODEX_SCAN_DAYS", "14"))
MAX_ROWS = int(os.environ.get("BARISTA_AGENTS_ROWS", "4"))
HOME = Path(os.environ.get("BARISTA_AGENTS_HOME", str(Path.home())))
SKETCHYBAR = os.environ.get("BARISTA_SKETCHYBAR_BIN") or "sketchybar"
YABAI = os.environ.get("BARISTA_YABAI_BIN") or "yabai"
ITEM = "agents"
APP_SUPPORT = HOME / "Library" / "Application Support"
CURSOR_DB = APP_SUPPORT / "Cursor" / "User" / "globalStorage" / "state.vscdb"
CLAUDE_DESKTOP_SESSIONS = APP_SUPPORT / "Claude" / "claude-code-sessions"
BADGES_FILE = Path(os.environ.get("BARISTA_AGENT_BADGES_FILE") or (
    Path(os.environ.get("BARISTA_CONFIG_DIR") or HOME / ".config" / "sketchybar")
    / "cache" / "agent_sessions.json"))

TOOLS = {
    "codex": {"label": "Codex", "color": "0xffa6e3a1", "open": "app:com.openai.codex"},
    "claude": {"label": "Claude", "color": "0xfffab387", "open": "app:com.anthropic.claudefordesktop"},
    "cursor": {"label": "Cursor", "color": "0xff89b4fa", "open": "app:com.todesktop.230313mzl4w4u92"},
    "agy": {"label": "Antigravity", "color": "0xff89dceb", "open": "app:com.google.antigravity"},
    "local": {"label": "Local AI", "color": "0xffcba6f7", "open": "app:ai.elementlabs.lmstudio"},
}
MUTED = "0xff6c7086"
TEXT = "0xffcdd6f4"
NEEDS = "0xfff38ba8"
CODEX_QUESTION = b'"request_user_input_async"'
USER_QUERY = re.compile(r"<user_query>\s*(.*?)\s*(?:</user_query>|$)", re.S)
SESSION_ROOT_KINDS = ("codex", "claude", "cursor", "agy", "runs")
SESSION_ROOT_ALIASES = {
    "codex": "codex",
    "claude": "claude",
    "cursor": "cursor",
    "agy": "agy",
    "antigravity": "agy",
    "runs": "runs",
}



def age(seconds: float) -> str:
    seconds = max(0, int(seconds))
    if seconds < 60:
        return "now"
    if seconds < 3600:
        return f"{seconds // 60}m"
    return f"{seconds // 3600}h"


def clip(text: str, limit: int = 40) -> str:
    text = " ".join(text.split())
    return text if len(text) <= limit else text[: limit - 1] + "…"


def first_json_line(path: Path, limit: int = 65536) -> dict:
    try:
        with path.open("rb") as handle:
            return json_record(handle.readline(limit))
    except OSError:
        return {}


def as_dict(value) -> dict:
    return value if isinstance(value, dict) else {}


def tail_lines(path: Path, size: int) -> list[bytes]:
    """Whole lines from the last `size` bytes of a transcript."""
    try:
        with path.open("rb") as handle:
            handle.seek(0, os.SEEK_END)
            start = max(0, handle.tell() - size)
            handle.seek(start)
            lines = handle.read().splitlines()
    except OSError:
        return []
    return lines[1:] if start else lines


def json_record(line: bytes) -> dict:
    try:
        record = json.loads(line)
    except ValueError:
        return {}
    return record if isinstance(record, dict) else {}


def codex_question(path: Path) -> str:
    """A request_user_input question that no later user message answered.
    The call returns at once and the agent may keep working, so the question
    stays open until you write back."""
    lines = tail_lines(path, 1 << 20)
    asked = next((i for i in range(len(lines) - 1, -1, -1) if CODEX_QUESTION in lines[i]), None)
    if asked is None:
        return ""
    question = ""
    for line in lines[asked:]:
        payload = json_record(line).get("payload") or {}
        if payload.get("type") == "message" and payload.get("role") == "user":
            question = ""
        elif payload.get("type") == "function_call" and payload.get("name") == "request_user_input_async":
            try:
                questions = json.loads(payload.get("arguments") or "{}").get("questions") or [{}]
            except (ValueError, AttributeError):
                questions = [{}]
            first = questions[0] if isinstance(questions[0], dict) else {}
            question = first.get("title") or "Question"
    return question


def cursor_plan(path: Path) -> str:
    """A plan a Cursor chat ended its turn on, from its transcript."""
    lines = [line for line in tail_lines(path, 1 << 18) if line.strip()]
    record = json_record(lines[-1]) if lines else {}
    if record.get("role") != "assistant":
        return ""
    content = as_dict(record.get("message")).get("content")
    blocks = [block for block in (content if isinstance(content, list) else []) if isinstance(block, dict)]
    if not blocks or blocks[-1].get("type") != "tool_use" or blocks[-1].get("name") != "CreatePlan":
        return ""
    return f"Plan ready: {as_dict(blocks[-1].get('input')).get('name') or 'review'}"


def sqlite_rows(path: Path, query: str, params: list[str]) -> list[tuple]:
    if not params or not path.is_file():
        return []
    try:
        with closing(sqlite3.connect(f"{path.as_uri()}?mode=ro", uri=True, timeout=0.5)) as db:
            return db.execute(query, params).fetchall()
    except sqlite3.Error:
        return []


def placeholders(values: list[str]) -> str:
    return ",".join("?" * len(values))


def recent_day_dirs(root: Path, now: float, days: int) -> list[Path]:
    today = dt.date.fromtimestamp(now)
    dirs = []
    for offset in range(days):
        day = today - dt.timedelta(days=offset)
        path = root / f"{day:%Y}" / f"{day:%m}" / f"{day:%d}"
        if path.is_dir():
            dirs.append(path)
    return dirs


def _looks_like_codex_sessions(path: Path) -> bool:
    if not path.is_dir():
        return False
    try:
        return any(child.is_dir() and len(child.name) == 4 and child.name.isdigit()
                   for child in path.iterdir())
    except OSError:
        return False


def _looks_like_claude_sessions(path: Path) -> bool:
    if not path.is_dir():
        return False
    try:
        return any("pid" in read_json(child) for child in path.glob("*.json"))
    except OSError:
        return False


def _looks_like_cursor_projects(path: Path) -> bool:
    if not path.is_dir():
        return False
    if (path / "agent-transcripts").is_dir():
        return True
    try:
        return any(child.is_dir() and (child / "agent-transcripts").is_dir()
                   for child in path.iterdir())
    except OSError:
        return False


def _looks_like_runs_dir(path: Path) -> bool:
    if not path.is_dir():
        return False
    try:
        return any(child.is_file() and not child.name.endswith(".tmp") and "run_id" in read_json(child)
                   for child in path.glob("*.json"))
    except OSError:
        return False


def detect_session_root_kinds(path: Path) -> list[str]:
    if not path.is_dir():
        return []
    kinds: list[str] = []
    if (path / "conversation_summaries.db").is_file():
        kinds.append("agy")
    projects = path / "projects"
    if (projects.is_dir() and (path.name == ".cursor" or _looks_like_cursor_projects(projects))) \
            or _looks_like_cursor_projects(path):
        kinds.append("cursor")
    if path.name == ".codex" or any(path.glob("state_*.sqlite")) \
            or _looks_like_codex_sessions(path) or _looks_like_codex_sessions(path / "sessions"):
        kinds.append("codex")
    if path.name == ".claude" or _looks_like_claude_sessions(path) \
            or _looks_like_claude_sessions(path / "sessions"):
        kinds.append("claude")
    if _looks_like_runs_dir(path):
        kinds.append("runs")
    return kinds


def parse_session_roots(raw: str | None = None) -> dict[str, list[Path]] | None:
    if raw is None:
        raw = os.environ.get("BARISTA_AGENT_SESSION_ROOTS")
    if not raw:
        return None
    entries = [part.strip() for part in raw.split(os.pathsep) if part.strip()]
    if not entries:
        return None
    roots: dict[str, list[Path]] = {kind: [] for kind in SESSION_ROOT_KINDS}
    seen: dict[str, set[str]] = {kind: set() for kind in SESSION_ROOT_KINDS}

    def add(kind: str, path: Path) -> None:
        try:
            key = str(path.resolve(strict=False))
        except OSError:
            key = str(path)
        if key not in seen[kind]:
            seen[kind].add(key)
            roots[kind].append(path)

    for entry in entries:
        if "=" in entry:
            prefix, _, remainder = entry.partition("=")
            canonical = SESSION_ROOT_ALIASES.get(prefix.strip().lower())
            if canonical and remainder.strip():
                add(canonical, Path(remainder.strip()).expanduser())
                continue
        path = Path(entry).expanduser()
        detected = detect_session_root_kinds(path)
        if not detected and "=" in entry and not path.exists():
            prefix = entry.partition("=")[0].strip()
            if prefix and prefix.replace("_", "").replace("-", "").isalnum():
                print(f"agent_sessions: ignoring unknown session root kind: {prefix}", file=sys.stderr)
                continue
        for kind in detected:
            add(kind, path)
    return roots


def session_roots(kind: str) -> list[Path]:
    configured = parse_session_roots()
    if configured is not None:
        return configured.get(kind, [])
    defaults = {
        "codex": HOME / ".codex",
        "claude": HOME / ".claude",
        "cursor": HOME / ".cursor" / "projects",
        "agy": antigravity_root(),
        "runs": runs_root(),
    }
    return [defaults[kind]]


def _codex_layout(root: Path) -> tuple[Path, Path]:
    if (root / "sessions").is_dir() or (root.name == ".codex" and not _looks_like_codex_sessions(root)):
        return root / "sessions", root
    state_dir = root.parent if root.name == "sessions" and any(root.parent.glob("state_*.sqlite")) else root
    return root, state_dir


def codex_threads(paths: list[str], base_dirs: list[Path] | None = None) -> dict[str, tuple[bool, str]]:
    if not paths:
        return {}

    def version(path: Path) -> int:
        suffix = path.stem.removeprefix("state_")
        return int(suffix) if suffix.isdigit() else -1

    dirs = [HOME / ".codex"] if base_dirs is None else base_dirs
    results: dict[str, tuple[bool, str]] = {}
    seen_dirs: set[str] = set()
    for base_dir in dirs:
        key = str(base_dir.resolve(strict=False))
        if key in seen_dirs:
            continue
        seen_dirs.add(key)
        databases = sorted(base_dir.glob("state_*.sqlite"), key=version)
        if not databases:
            continue
        rows = sqlite_rows(databases[-1],
                           "select rollout_path, archived, coalesce(name, '') from threads "
                           f"where rollout_path in ({placeholders(paths)})", paths)
        for path, archived, name in rows:
            results.setdefault(path, (bool(archived), name))
    return results


def codex_sessions(now: float) -> list[dict]:
    recent = []
    state_dirs: list[Path] = []
    for root in session_roots("codex"):
        sessions_dir, state_dir = _codex_layout(root)
        state_dirs.append(state_dir)
        for day in recent_day_dirs(sessions_dir, now, CODEX_SCAN_DAYS):
            for path in day.glob("*.jsonl"):
                try:
                    idle = now - path.stat().st_mtime
                except OSError:
                    continue
                if idle <= NEEDS_SECONDS:
                    question = codex_question(path)
                    if idle <= ACTIVE_SECONDS or question:
                        recent.append((path, idle, question))
    threads = codex_threads([str(path) for path, _, _ in recent], base_dirs=state_dirs)
    sessions = []
    seen_ids: set[str] = set()
    for path, idle, question in recent:
        archived, name = threads.get(str(path), (False, ""))
        if archived:
            continue
        meta = first_json_line(path).get("payload") or {}
        if meta.get("thread_source") == "subagent":
            continue
        session_id = f"codex:{path.stem}"
        if session_id in seen_ids:
            continue
        seen_ids.add(session_id)
        cwd = meta.get("cwd") or ""
        sessions.append({
            "id": session_id,
            "tool": "codex",
            "title": name or Path(cwd).name or "session",
            "detail": age(idle),
            "target": TOOLS["codex"]["open"],
            "cwd": cwd,
            "path": str(path),
            "idle": idle,
            "working": idle <= WORKING_SECONDS,
            "needs": question,
        })
    return sessions


def codex_quota(now: float) -> dict | None:
    """Use the latest dated plan event, including a resumed chat in an older folder."""
    modified = []
    for root in session_roots("codex"):
        sessions_dir, _ = _codex_layout(root)
        for day in recent_day_dirs(sessions_dir, now, CODEX_SCAN_DAYS):
            for path in day.glob("*.jsonl"):
                try:
                    stamp = path.stat().st_mtime
                except OSError:
                    continue
                if now - stamp <= 3600:
                    modified.append((stamp, path))
    newest = None
    for stamp, path in sorted(modified, reverse=True)[:8]:
        try:
            with path.open("rb") as handle:
                handle.seek(0, os.SEEK_END)
                handle.seek(max(0, handle.tell() - 65536))
                lines = handle.read().splitlines()
        except OSError:
            continue
        for line in reversed(lines):
            if b'"rate_limits"' not in line:
                continue
            try:
                event = json.loads(line)
                if not isinstance(event, dict) or event.get("type") != "event_msg":
                    continue
                raw = event.get("timestamp")
                observed = dt.datetime.fromisoformat(raw.replace("Z", "+00:00")).timestamp() if raw else stamp
            except (ValueError, OSError, OverflowError, AttributeError, TypeError):
                continue
            if not -60 <= now - observed <= 3600 or (newest and newest[0] >= observed):
                continue
            payload = event.get("payload")
            limits = payload.get("rate_limits") if isinstance(payload, dict) else None
            if not isinstance(limits, dict) or limits.get("limit_id") not in (None, "codex"):
                continue
            windows = []
            for slot in ("primary", "secondary"):
                row = limits.get(slot)
                if not isinstance(row, dict):
                    continue
                used = row.get("used_percent")
                if type(used) not in (int, float) or not 0 <= used <= 100:
                    continue
                reset = row.get("resets_at")
                if reset is not None and (type(reset) not in (int, float) or not now < reset < 253402300800):
                    continue
                minutes = row.get("window_minutes")
                windows.append({"id": slot, "minutes": minutes if type(minutes) is int and minutes > 0 else None,
                                "remaining": 100 - used, "reset": reset})
            if windows:
                newest = (observed, {"windows": windows, "updated_at": dt.datetime.fromtimestamp(
                    observed, dt.timezone.utc).isoformat(timespec="seconds")})
                break
    return newest[1] if newest else None


def format_quota(quota: dict | None) -> str:
    parts = []
    for window in (quota or {}).get("windows", []):
        minutes = window["minutes"]
        if not minutes:
            duration = "Plan" if window["id"] == "primary" else "Other"
        elif minutes % 1440 == 0:
            duration = f"{minutes // 1440}d"
        elif minutes % 60 == 0:
            duration = f"{minutes // 60}h"
        else:
            duration = f"{minutes}m"
        remaining = window["remaining"]
        percent = "<1" if 0 < remaining < 1 else str(math.floor(remaining))
        parts.append(f"{duration} {percent}% left")
    return " · ".join(parts)


def codex_usage(now: float) -> str:
    return format_quota(codex_quota(now))


def pid_alive(pid: int) -> bool:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


def read_json(path: Path) -> dict:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def mtime(path: Path) -> float:
    try:
        return path.stat().st_mtime
    except OSError:
        return 0.0


def claude_desktop_records(session_ids: set[str]) -> dict[str, dict]:
    records: dict[str, dict] = {}
    paths = sorted(CLAUDE_DESKTOP_SESSIONS.glob("*/*/local_*.json"), key=mtime, reverse=True)
    for path in paths:
        if len(records) == len(session_ids):
            break
        data = read_json(path)
        if data.get("cliSessionId") in session_ids:
            records[data["cliSessionId"]] = data
    return records


def claude_sessions(now: float) -> list[dict]:
    live = []
    for root in session_roots("claude"):
        sessions_dir = root / "sessions" if (root / "sessions").is_dir() or root.name == ".claude" else root
        for path in sessions_dir.glob("*.json"):
            data = read_json(path)
            pid = data.get("pid")
            # os.kill(0) and os.kill(-1) succeed, and bool is an int.
            if type(pid) is int and pid > 0 and pid_alive(pid):
                if not isinstance(data.get("sessionId"), str):
                    data["sessionId"] = None
                live.append(data)
    if not live:
        return []
    records = claude_desktop_records({data["sessionId"] for data in live} - {None})
    sessions = []
    seen_ids: set[str] = set()
    for data in live:
        pid = data["pid"]
        record = records.get(data.get("sessionId")) or {}
        if record.get("isArchived"):
            continue
        session_id = f"claude:{data.get('sessionId') or pid}"
        if session_id in seen_ids:
            continue
        seen_ids.add(session_id)
        desktop = data.get("entrypoint") == "claude-desktop"
        updated_ms = data.get("updatedAt")
        updated = updated_ms / 1000 if isinstance(updated_ms, (int, float)) else 0
        status = data.get("status") or ""
        waiting = status == "waiting"
        cwd = data.get("cwd") or ""
        sessions.append({
            "id": session_id,
            "tool": "claude",
            "title": (record.get("title") or data.get("name")
                      or Path(cwd).name or "session"),
            "detail": status or age(now - updated),
            "target": TOOLS["claude"]["open"] if desktop else f"pid:{pid}",
            "cwd": cwd,
            "path": "",
            "idle": 0 if status == "busy" else max(0, now - updated),
            "working": status == "busy",
            # Claude names what it waits on: a permission dialog, "input needed", ...
            "needs": (str(data.get("waitingFor") or "") or "Waiting for you").capitalize() if waiting else "",
        })
    return sessions


def decode_project(name: str) -> str:
    parts = name.split("-")
    path, index = "/", 0
    while index < len(parts):
        for end in range(len(parts), index, -1):
            candidate = os.path.join(path, "-".join(parts[index:end]))
            if os.path.isdir(candidate):
                path, index = candidate, end
                break
        else:
            return ""
    return path


def cursor_title(path: Path) -> str:
    content = as_dict(first_json_line(path).get("message")).get("content")
    for block in content if isinstance(content, list) else []:
        if isinstance(block, dict) and block.get("type") == "text":
            match = USER_QUERY.search(block.get("text") or "")
            if match:
                return clip(match.group(1))
    return ""


def cursor_composers(ids: list[str]) -> dict[str, tuple[bool, str]]:
    keys = [f"composerData:{composer}" for composer in ids]
    rows = sqlite_rows(CURSOR_DB,
                       "select substr(key, 14), json_extract(value, '$.isArchived'), "
                       "json_extract(value, '$.name') from cursorDiskKV "
                       f"where key in ({placeholders(keys)})", keys)
    return {composer: (bool(archived), name or "") for composer, archived, name in rows}


def cursor_sessions(now: float) -> list[dict]:
    recent = []
    for root in session_roots("cursor"):
        projects = root / "projects" if (root / "projects").is_dir() or root.name == ".cursor" else root
        if not projects.is_dir():
            continue
        project_dirs = [projects] if (projects / "agent-transcripts").is_dir() else list(projects.iterdir())
        for project in project_dirs:
            transcripts = project / "agent-transcripts"
            if not transcripts.is_dir():
                continue
            for path in list(transcripts.glob("*.jsonl")) + list(transcripts.glob("*/*.jsonl")):
                try:
                    idle = now - path.stat().st_mtime
                except OSError:
                    continue
                if idle <= NEEDS_SECONDS:
                    question = cursor_plan(path)
                    if idle <= ACTIVE_SECONDS or question:
                        recent.append((project, path, idle, question))
    if not recent:
        return []
    composers = cursor_composers([path.stem for _, path, _, _ in recent])
    sessions = []
    seen_ids: set[str] = set()
    for project, path, idle, question in recent:
        archived, name = composers.get(path.stem, (False, ""))
        if archived:
            continue
        session_id = f"cursor:{path.stem}"
        if session_id in seen_ids:
            continue
        seen_ids.add(session_id)
        root = decode_project(project.name)
        sessions.append({
            "id": session_id,
            "tool": "cursor",
            "title": name or cursor_title(path) or Path(root).name or project.name,
            "detail": age(idle),
            "target": f"cursor:{root}" if root else TOOLS["cursor"]["open"],
            "cwd": root,
            "path": str(path),
            "idle": idle,
            "working": idle <= WORKING_SECONDS and not question,
            "needs": question,
        })
    return sessions


def process_table() -> dict[int, tuple[int, str]]:
    try:
        output = subprocess.run(["ps", "-axo", "pid=,ppid=,args="], capture_output=True,
                                text=True, timeout=2).stdout
    except (OSError, subprocess.SubprocessError):
        return {}
    table = {}
    for line in output.splitlines():
        fields = line.split(None, 2)
        if len(fields) == 3 and fields[0].isdigit() and fields[1].isdigit():
            table[int(fields[0])] = (int(fields[1]), fields[2])
    return table


def runs_root() -> Path:
    override = os.environ.get("BARISTA_HUB_RUNS_DIR", "").strip()
    if override:
        return Path(override).expanduser()
    return HOME / ".local" / "state" / "barista" / "hub" / "runs"


def live_tmux_sessions() -> set[str]:
    tmux = shutil_which("tmux")
    if not tmux:
        return set()
    try:
        res = subprocess.run(
            [tmux, "list-sessions", "-F", "#{session_name}"],
            capture_output=True, text=True, timeout=0.5, check=False,
        )
        if res.returncode != 0:
            return set()
        return {line.strip() for line in res.stdout.splitlines() if line.strip()}
    except (OSError, subprocess.SubprocessError):
        return set()


def shutil_which(name: str) -> str:
    env_path = ":".join(["/opt/homebrew/bin", "/usr/local/bin", str(Path.home() / ".local" / "bin"), os.environ.get("PATH", "")])
    for folder in env_path.split(":"):
        if not folder:
            continue
        cand = Path(folder) / name
        if cand.is_file() and os.access(cand, os.X_OK):
            return str(cand)
    return ""


def managed_run_sessions(now: float) -> list[dict]:
    roots = [root for root in session_roots("runs") if root.is_dir()]
    if not roots:
        return []
    alive_tmux = live_tmux_sessions()
    provider_tool = {
        "agy-sdk": "agy",
        "agy": "agy",
        "claude": "claude",
        "codex": "codex",
        "cursor": "cursor",
        "local": "local",
    }
    sessions = []
    seen_ids: set[str] = set()
    for root in roots:
        for path in sorted(root.iterdir(), key=mtime, reverse=True):
            if not path.is_file() or path.suffix != ".json" or path.name.endswith(".tmp"):
                continue
            try:
                data = json.loads(path.read_text(encoding="utf-8"))
            except (OSError, ValueError):
                continue
            if not isinstance(data, dict) or not data.get("run_id"):
                continue
            session_id = f"run:{data['run_id']}"
            if session_id in seen_ids:
                continue
            status = str(data.get("status") or "")
            needs = str(data.get("needs") or "").strip()
            tmux_name = str(data.get("tmux") or "")
            tmux_on = bool(tmux_name and tmux_name in alive_tmux)
            updated = parse_agy_time(str(data.get("updated_at") or ""))
            if updated <= 0:
                try:
                    updated = path.stat().st_mtime
                except OSError:
                    updated = 0.0
            idle = max(0, int(now - updated)) if updated else 0
            if status in ("working", "waiting") and tmux_name and not tmux_on and idle > 5:
                status = "done"
                needs = ""
            if status not in ("working", "waiting"):
                if needs and idle <= NEEDS_SECONDS:
                    pass
                elif idle > ACTIVE_SECONDS:
                    continue
            provider = str(data.get("provider") or "agy-sdk")
            tool = provider_tool.get(provider, "agy")
            model = str(data.get("model") or "")
            if status == "waiting":
                detail = needs or "waiting"
            elif provider == "agy-sdk":
                detail = f"sdk · {model or 'gemini'}"
            elif provider == "local":
                detail = f"local · {model or str(data.get('backend') or 'lmstudio')}"
            elif status == "done":
                detail = "done"
            elif status == "failed":
                detail = "failed"
            else:
                detail = f"tmux · {age(idle)}"
            cwd = str(data.get("cwd") or "")
            log_path = str(data.get("log_path") or "")
            target = f"tmux:{tmux_name}" if tmux_on else TOOLS[tool]["open"]
            seen_ids.add(session_id)
            sessions.append({
                "id": session_id,
                "tool": tool,
                "title": clip(str(data.get("title") or data["run_id"]), 60),
                "detail": detail,
                "target": target,
                "cwd": cwd,
                "path": log_path if (log_path and Path(log_path).is_file()) else cwd,
                "idle": idle,
                "working": status == "working",
                "needs": needs if status == "waiting" else "",
                "run_id": str(data["run_id"]),
                "tmux": tmux_name,
            })
    return sessions


def local_model_sessions() -> list[dict]:
    if os.environ.get("BARISTA_AGENTS_NO_LOCAL_PROBE") == "1":
        return []
    if HOME != Path.home() and os.environ.get("BARISTA_AGENTS_FORCE_LOCAL_PROBE") != "1":
        return []
    sessions = []
    # LM Studio loaded models
    lm_base = os.environ.get("BARISTA_LMSTUDIO_URL", "http://127.0.0.1:1234").rstrip("/")
    try:
        with urllib.request.urlopen(f"{lm_base}/api/v0/models", timeout=0.25) as resp:
            payload = json.loads(resp.read().decode("utf-8", errors="replace"))
        for item in (payload.get("data") if isinstance(payload, dict) else None) or []:
            if isinstance(item, dict) and item.get("state") == "loaded" and item.get("id"):
                mid = str(item["id"])
                sessions.append({
                    "id": f"local:lmstudio:{mid}",
                    "tool": "local",
                    "title": clip(mid, 50),
                    "detail": "LM Studio",
                    "target": "app:ai.elementlabs.lmstudio",
                    "cwd": "",
                    "path": "",
                    "idle": 0,
                    "working": False,
                    "needs": "",
                })
    except (OSError, ValueError, urllib.error.URLError):
        pass
    # Ollama loaded models
    ol_base = os.environ.get("BARISTA_OLLAMA_URL", "http://127.0.0.1:11434").rstrip("/")
    try:
        with urllib.request.urlopen(f"{ol_base}/api/ps", timeout=0.25) as resp:
            payload = json.loads(resp.read().decode("utf-8", errors="replace"))
        for item in (payload.get("models") if isinstance(payload, dict) else None) or []:
            if isinstance(item, dict) and item.get("name"):
                mid = str(item["name"])
                sessions.append({
                    "id": f"local:ollama:{mid}",
                    "tool": "local",
                    "title": clip(mid, 50),
                    "detail": "Ollama",
                    "target": "app:com.electron.ollama",
                    "cwd": "",
                    "path": "",
                    "idle": 0,
                    "working": False,
                    "needs": "",
                })
    except (OSError, ValueError, urllib.error.URLError):
        pass
    return sessions


def antigravity_root() -> Path:
    override = os.environ.get("BARISTA_AGENTS_AGY", "").strip()
    if override:
        return Path(override).expanduser()
    return HOME / ".gemini" / "antigravity"


def parse_agy_time(raw: str) -> float:
    text = (raw or "").strip()
    if not text or text.startswith("0001-"):
        return 0.0
    if text.endswith("Z"):
        text = text[:-1] + "+00:00"
    text = text.replace(" ", "T", 1)
    text = re.sub(r"\.(\d+)", lambda m: "." + (m.group(1) + "000000")[:6], text, count=1)
    try:
        parsed = dt.datetime.fromisoformat(text)
    except ValueError:
        return 0.0
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=dt.timezone.utc)
    return parsed.timestamp()


def agy_annotation_title(root: Path, cid: str) -> str:
    pbtxt = root / "annotations" / f"{cid}.pbtxt"
    try:
        text = pbtxt.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return ""
    match = re.search(r'title:"((?:\\.|[^"\\])*)"', text)
    if not match:
        return ""
    return clip(match.group(1).replace('\\"', '"').replace("\\\\", "\\"), 60)


def agy_transcript_state(transcript: Path) -> tuple[float, str, bool]:
    file_mtime = mtime(transcript)
    if file_mtime <= 0:
        return 0.0, "", False
    lines = [line for line in tail_lines(transcript, 1 << 18) if line.strip()]
    if not lines:
        return file_mtime, "", False
    needs = ""
    last_active = False
    for index, raw in enumerate(reversed(lines)):
        step = json_record(raw)
        if not step:
            continue
        step_type = step.get("type") or ""
        if step_type == "USER_INPUT" or step.get("source") == "USER_EXPLICIT":
            break
        step_status = str(step.get("status") or "").upper()
        tool_calls = step.get("tool_calls")
        if not isinstance(tool_calls, list):
            tool_calls = []
        if index == 0:
            last_active = (step_status not in ("", "DONE")) or bool(tool_calls)
            if "WAITING" in step_status:
                needs = "Waiting for you"
        for tc in reversed(tool_calls):
            if not isinstance(tc, dict):
                continue
            name = tc.get("name") or ""
            raw_args = tc.get("args") if tc.get("args") is not None else tc.get("arguments")
            if isinstance(raw_args, str):
                try:
                    raw_args = json.loads(raw_args)
                except ValueError:
                    raw_args = {}
            args = as_dict(raw_args)
            if name == "ask_question":
                questions = args.get("questions")
                first = as_dict(questions[0]) if isinstance(questions, list) and questions else {}
                question = str(first.get("question") or first.get("title") or "").strip()
                return file_mtime, clip(question, 60) if question else "Question", False
            if name in ("write_file", "edit_file"):
                meta = as_dict(args.get("ArtifactMetadata"))
                if meta.get("RequestFeedback"):
                    needs = needs or "Review requested"
    return file_mtime, needs, last_active


def agy_workspace_cwd(raw_uris: str) -> str:
    if not raw_uris:
        return ""
    try:
        items = json.loads(raw_uris)
    except ValueError:
        return ""
    if not isinstance(items, list):
        return ""
    for item in items:
        if not isinstance(item, str):
            continue
        if item.startswith("file://"):
            path = unquote(urlparse(item).path)
            if path:
                return path
        elif item.startswith("/"):
            return item
    return ""


def _antigravity_sessions_from(root: Path, now: float) -> list[dict]:
    db_path = root / "conversation_summaries.db"
    if not db_path.is_file():
        return []
    rows: list[tuple] = []
    sub_rows: list[tuple] = []
    query_top = (
        "select conversation_id, coalesce(title, ''), coalesce(preview, ''), coalesce(status, ''), "
        "coalesce(not_fully_idle, 0), coalesce(last_modified_time, ''), coalesce(workspace_uris, '') "
        "from conversation_summaries "
        "where coalesce(parent_conversation_id, '') = '' "
        "and coalesce(nesting_depth, 0) = 0 "
        "and coalesce(killed, 0) = 0 "
        "order by last_modified_time desc limit 60"
    )
    query_sub = (
        "select parent_conversation_id, "
        "sum(case when status = 'CASCADE_RUN_STATUS_RUNNING' then 1 else 0 end) "
        "from conversation_summaries "
        "where coalesce(parent_conversation_id, '') != '' and coalesce(killed, 0) = 0 "
        "group by parent_conversation_id"
    )
    for suffix in ("?mode=ro", "?mode=ro&immutable=1"):
        try:
            with closing(sqlite3.connect(f"{db_path.resolve().as_uri()}{suffix}", uri=True, timeout=0.5)) as db:
                rows = db.execute(query_top).fetchall()
                sub_rows = db.execute(query_sub).fetchall()
            break
        except sqlite3.Error:
            rows = []
            sub_rows = []
    subagent_running = {str(parent): int(count or 0) for parent, count in sub_rows if parent}
    sessions = []
    for cid, raw_title, raw_preview, status, _nfi, raw_modified, raw_uris in rows:
        if not cid:
            continue
        transcript = root / "brain" / cid / ".system_generated" / "logs" / "transcript.jsonl"
        transcript_mtime, needs, last_active = agy_transcript_state(transcript)
        db_ts = parse_agy_time(str(raw_modified or ""))
        updated = max(db_ts, transcript_mtime)
        if updated <= 0:
            continue
        idle = max(0.0, now - updated)
        running_subagents = subagent_running.get(cid, 0)
        working = (
            status == "CASCADE_RUN_STATUS_RUNNING"
            or running_subagents > 0
            or (idle <= WORKING_SECONDS and not needs and last_active)
        )
        if not (working or idle <= ACTIVE_SECONDS or (needs and idle <= NEEDS_SECONDS)):
            continue
        cwd = agy_workspace_cwd(str(raw_uris or ""))
        preview_line = next((line.strip() for line in str(raw_preview or "").splitlines() if line.strip()), "")
        title = (
            str(raw_title or "").strip()
            or agy_annotation_title(root, cid)
            or (clip(preview_line, 48) if preview_line else "")
            or (Path(cwd).name if cwd else "")
            or "session"
        )
        if running_subagents > 0:
            noun = "subagent" if running_subagents == 1 else "subagents"
            detail = f"{running_subagents} {noun}"
        else:
            detail = age(idle)
        sessions.append({
            "id": f"agy:{cid}",
            "tool": "agy",
            "title": clip(title, 60),
            "detail": detail,
            "target": f"agy:{cid}",
            "cwd": cwd,
            "path": str(transcript) if transcript.is_file() else cwd,
            "idle": idle,
            "working": working,
            "needs": needs,
        })
    return sessions


def antigravity_sessions(now: float) -> list[dict]:
    sessions: list[dict] = []
    seen_ids: set[str] = set()
    for root in session_roots("agy"):
        for session in _antigravity_sessions_from(root, now):
            if session["id"] not in seen_ids:
                seen_ids.add(session["id"])
                sessions.append(session)
    return sessions


def guarded(source, *args, default):
    """Each tool's files change format under us; one bad record should cost
    that tool's sessions, not the whole snapshot."""
    try:
        return source(*args)
    except Exception as error:
        print(f"agent_sessions: {source.__name__} failed: {error!r}", file=sys.stderr)
        return default


def snapshot() -> dict:
    now = time.time()
    sessions = (guarded(codex_sessions, now, default=[]) + guarded(claude_sessions, now, default=[])
                + guarded(cursor_sessions, now, default=[])
                + guarded(antigravity_sessions, now, default=[])
                + guarded(managed_run_sessions, now, default=[])
                + guarded(local_model_sessions, default=[]))
    sessions.sort(key=lambda s: (not s["needs"], list(TOOLS).index(s["tool"]), s["idle"]))
    counts = {tool: sum(1 for s in sessions if s["tool"] == tool) for tool in TOOLS}
    needs = {tool: sum(1 for s in sessions if s["tool"] == tool and s["needs"]) for tool in TOOLS}
    quota = guarded(codex_quota, now, default=None)
    return {"sessions": sessions, "counts": counts, "needs": needs, "usage": {"codex": format_quota(quota)},
            "codex_quota": quota}


def focus_command(target: str) -> str:
    script = shlex.quote(str(Path(__file__).resolve()))
    return f"{script} focus {shlex.quote(target)}"


def apply(snap: dict) -> None:
    close = f"{shlex.quote(SKETCHYBAR)} --set {ITEM} popup.drawing=off"
    total = len(snap["sessions"])
    waiting = sum(snap["needs"].values())
    # The bar shows a number only when an agent waits on you; counts live in the menu.
    args = [SKETCHYBAR, "--set", ITEM, f"label={waiting or ''}", f"label.color={NEEDS}",
            f"label.padding_right={8 if waiting else 0}",
            f"icon.color={NEEDS if waiting else TEXT if total else MUTED}"]
    for tool, info in TOOLS.items():
        count = snap["counts"][tool]
        label = f"{info['label']} {count}" if count else info["label"]
        if snap["needs"][tool]:
            label += f" · {snap['needs'][tool]} need you"
        usage = snap["usage"].get(tool)
        if usage:
            label += f" · {usage}"
        args += ["--set", f"{ITEM}.tool.{tool}", f"label={label}",
                 f"icon.color={info['color'] if count else MUTED}"]
    rows = snap["sessions"][:MAX_ROWS]
    args += ["--set", f"{ITEM}.sessions.sep", f"drawing={'on' if rows else 'off'}"]
    for slot in range(1, MAX_ROWS + 1):
        name = f"{ITEM}.session.{slot}"
        if slot > len(rows):
            args += ["--set", name, "drawing=off"]
            continue
        session = rows[slot - 1]
        detail = clip(session["needs"], 32) if session["needs"] else session["detail"]
        args += ["--set", name, "drawing=on",
                 f"label={clip(session['title'], 22)} · {detail}",
                 f"label.color={NEEDS if session['needs'] else TEXT}",
                 f"icon.color={TOOLS[session['tool']]['color']}",
                 f"click_script={focus_command(session['target'])}; {close}"]
    subprocess.run(args, capture_output=True, timeout=5)


def write_badges(snap: dict) -> None:
    """By app bundle ID, how many sessions need you (the dock's badges), and
    each session for the dock's group callouts; `updated` lets the dock ignore
    a stale file."""
    needs = {}
    for tool, count in snap["needs"].items():
        target = TOOLS[tool]["open"]
        if count and target.startswith("app:"):
            needs[target[4:]] = count
    sessions = []
    for session in snap["sessions"]:
        info = TOOLS[session["tool"]]
        sessions.append({
            "id": session["id"],
            "app": info["open"][4:] if info["open"].startswith("app:") else "",
            "title": session["title"],
            "detail": session["detail"],
            "working": session["working"],
            "needs": session["needs"],
            "color": info["color"],
            "focus": focus_command(session["target"]),
        })
    usage = {TOOLS[tool]["open"][4:]: text for tool, text in snap["usage"].items()
             if text and TOOLS[tool]["open"].startswith("app:")}
    BADGES_FILE.parent.mkdir(parents=True, exist_ok=True)
    payload = json.dumps({"updated": int(time.time()), "needs": needs, "sessions": sessions,
                          "usage": usage, "codex_quota": snap.get("codex_quota")}) + "\n"
    fd, temp = tempfile.mkstemp(dir=BADGES_FILE.parent, prefix=f".{BADGES_FILE.name}.")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(payload)
        os.replace(temp, BADGES_FILE)
    except BaseException:
        Path(temp).unlink(missing_ok=True)
        raise


def window_for_pid(pid: int, processes: dict[int, tuple[int, str]]) -> int | None:
    try:
        windows = json.loads(subprocess.run([YABAI, "-m", "query", "--windows"], capture_output=True,
                                            text=True, timeout=2).stdout or "[]")
    except (OSError, ValueError, subprocess.SubprocessError):
        return None
    by_pid: dict[int, int] = {}
    for window in windows:
        by_pid.setdefault(window.get("pid"), window.get("id"))
    seen = set()
    while pid and pid not in seen:
        if pid in by_pid:
            return by_pid[pid]
        seen.add(pid)
        pid = processes.get(pid, (0, ""))[0]
    return None


def focus(target: str) -> int:
    kind, _, value = target.partition(":")
    if kind == "app" and value:
        return subprocess.run(["open", "-b", value]).returncode
    if kind == "cursor" and value:
        return subprocess.run(["open", "-b", TOOLS["cursor"]["open"][4:], value]).returncode
    if kind == "agy":
        result = subprocess.run(["open", "-b", "com.google.antigravity"], capture_output=True)
        if result.returncode == 0:
            return 0
        return subprocess.run(["open", "-b", "com.google.antigravity-ide"]).returncode
    if kind == "tmux" and value and re.match(r"^[A-Za-z0-9_.-]+$", value):
        attach_cmd = f"tmux attach -t {shlex.quote(value)}"
        if Path("/Applications/Ghostty.app").exists():
            return subprocess.run(["open", "-na", "Ghostty", "--args", "-e", "zsh", "-lc", attach_cmd]).returncode
        script = f'tell application "Terminal" to do script "{attach_cmd}"\ntell application "Terminal" to activate'
        return subprocess.run(["osascript", "-e", script]).returncode
    if kind == "pid" and value.isdigit():
        window = window_for_pid(int(value), process_table())
        if window is not None:
            return subprocess.run([YABAI, "-m", "window", "--focus", str(window)]).returncode
    return 1


def main(argv: list[str]) -> int:
    command = argv[1] if len(argv) > 1 else "apply"
    if command == "json":
        json.dump(snapshot(), sys.stdout, indent=2)
        print()
        return 0
    if command == "apply":
        snap = snapshot()
        # The dock's feed first: a hung or missing sketchybar must not cost it.
        try:
            write_badges(snap)
        except OSError as error:
            print(f"agent_sessions: could not write {BADGES_FILE}: {error}", file=sys.stderr)
        try:
            apply(snap)
        except (OSError, subprocess.SubprocessError) as error:
            print(f"agent_sessions: could not update the bar: {error}", file=sys.stderr)
        return 0
    if command == "badges":
        write_badges(snapshot())
        return 0
    if command == "focus" and len(argv) > 2:
        return focus(argv[2])
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
