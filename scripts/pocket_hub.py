#!/usr/bin/env python3
"""Tailscale-bound Pocket Hub web server for remote Barista agent triage & dispatch."""

from __future__ import annotations

import argparse
import base64
import fcntl
import html
import http.cookies
import ipaddress
import json
import mimetypes
import os
import re
import secrets
import shutil
import signal
import socket
import stat
import subprocess
import sys
import threading
import time
from datetime import datetime, timezone
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, quote, unquote, urlparse

SCRIPTS_DIR = Path(__file__).resolve().parent
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

import agent_dispatch  # noqa: E402
import agent_hub  # noqa: E402

DEFAULT_PORT = 55270
COOKIE_NAME = "barista_hub"
MAX_JSON_BODY = 256 * 1024
MAX_UPLOAD_BODY = 50 * 1024 * 1024
MAX_DOWNLOAD_BODY = 100 * 1024 * 1024
MAX_TEXT_PREVIEW = 256 * 1024
MAX_IMAGE_PREVIEW = 5 * 1024 * 1024
FS_LIST_LIMIT = 500
PRUNE_DIRS = {".git", "node_modules", ".build", "__pycache__", ".cache", "DerivedData", ".swiftpm"}
IMAGE_EXTS = {".png", ".jpg", ".jpeg", ".gif", ".webp", ".heic", ".tiff", ".tif", ".bmp", ".svg", ".icns"}
VIDEO_EXTS = {".mov", ".mp4", ".m4v", ".mkv", ".webm", ".avi"}
CODE_EXTS = {
    ".swift", ".py", ".lua", ".sh", ".bash", ".zsh", ".js", ".ts", ".tsx", ".jsx",
    ".c", ".h", ".cpp", ".hpp", ".m", ".mm", ".rs", ".go", ".rb", ".asm", ".s",
    ".json", ".yaml", ".yml", ".toml", ".plist", ".xml", ".sql", ".css", ".html",
}
DOC_EXTS = {".md", ".markdown", ".txt", ".org", ".pdf", ".rtf", ".csv", ".log"}
RASTER_IMAGE_MIME = {
    ".png": "image/png",
    ".jpg": "image/jpeg",
    ".jpeg": "image/jpeg",
    ".gif": "image/gif",
    ".webp": "image/webp",
}
TAILSCALE_BINS = (
    "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
    "/opt/homebrew/bin/tailscale",
    "/usr/local/bin/tailscale",
)
IPV4_RE = re.compile(r"\b(\d{1,3}(?:\.\d{1,3}){3})\b")


def home_dir() -> Path:
    override = os.environ.get("BARISTA_HUB_HOME", "").strip()
    return Path(override).expanduser() if override else Path.home()


def state_dir() -> Path:
    override = os.environ.get("XDG_STATE_HOME", "").strip()
    if override:
        return Path(override).expanduser() / "barista"
    return home_dir() / ".local" / "state" / "barista"


def token_file_path() -> Path:
    override = os.environ.get("BARISTA_POCKET_TOKEN_FILE", "").strip()
    return Path(override).expanduser() if override else state_dir() / "pocket_hub.token"


def url_file_path() -> Path:
    override = os.environ.get("BARISTA_POCKET_URL_FILE", "").strip()
    return Path(override).expanduser() if override else state_dir() / "pocket_hub.url"


def shown_file_path() -> Path:
    override = os.environ.get("BARISTA_SHOWN_FILE", "").strip()
    return Path(override).expanduser() if override else state_dir() / "shown.json"


def tailscale_ip() -> str:
    env_ip = os.environ.get("BARISTA_POCKET_TAILSCALE_IP", "").strip()
    if env_ip.lower() == "none":
        return ""
    if env_ip:
        try:
            addr = ipaddress.IPv4Address(env_ip)
            if not addr.is_unspecified:
                return str(addr)
        except ValueError:
            return ""
    candidates = [b for b in TAILSCALE_BINS if Path(b).is_file()]
    which = shutil.which("tailscale")
    if which and which not in candidates:
        candidates.append(which)
    for binary in candidates:
        try:
            res = subprocess.run([binary, "ip", "-4"], capture_output=True, text=True, timeout=2.5, check=False)
        except (OSError, subprocess.SubprocessError):
            continue
        candidates_ips: list[str] = []
        for line in (res.stdout + "\n" + res.stderr).splitlines():
            clean = line.strip()
            if not IPV4_RE.fullmatch(clean):
                continue
            try:
                addr = ipaddress.IPv4Address(clean)
                if not addr.is_loopback and not addr.is_unspecified:
                    candidates_ips.append(str(addr))
            except ValueError:
                continue
        cgnat = ipaddress.IPv4Network("100.64.0.0/10")
        for ip_str in candidates_ips:
            if ipaddress.IPv4Address(ip_str) in cgnat:
                return ip_str
        if candidates_ips:
            return candidates_ips[0]
    return ""


def tailscale_magic_dns() -> str:
    env_ip = os.environ.get("BARISTA_POCKET_TAILSCALE_IP", "").strip()
    if env_ip.lower() == "none":
        return ""
    env_dns = os.environ.get("BARISTA_POCKET_MAGIC_DNS", "").strip().rstrip(".")
    if env_dns:
        return env_dns
    candidates = [b for b in TAILSCALE_BINS if Path(b).is_file()]
    which = shutil.which("tailscale")
    if which and which not in candidates:
        candidates.append(which)
    for binary in candidates:
        try:
            res = subprocess.run(
                [binary, "status", "--self", "--json"],
                capture_output=True,
                text=True,
                timeout=2.5,
                check=False,
            )
        except (OSError, subprocess.SubprocessError):
            continue
        if res.returncode != 0 or not res.stdout.strip():
            continue
        try:
            payload = json.loads(res.stdout)
        except ValueError:
            continue
        dns_name = str((payload.get("Self") or {}).get("DNSName") or "").strip().rstrip(".")
        if dns_name:
            return dns_name
    return ""


def pair_uri(port: int, token: str, ts_ip: str = "", magic_dns: str = "") -> str:
    host = magic_dns or ts_ip or "127.0.0.1"
    parts = [
        f"host={quote(host, safe='')}",
        f"port={int(port)}",
        f"token={quote(token, safe='')}",
    ]
    if ts_ip:
        parts.insert(1, f"ip={quote(ts_ip, safe='')}")
    return "barista://pair?" + "&".join(parts)


def load_or_create_token(path: Path | None = None) -> str:
    target = path or token_file_path()
    target.parent.mkdir(parents=True, exist_ok=True)
    if target.is_file():
        existing = target.read_text(encoding="utf-8", errors="replace").strip()
        if len(existing) >= 24:
            try:
                os.chmod(target, 0o600)
            except OSError:
                pass
            return existing
    token = secrets.token_urlsafe(32)
    tmp = target.with_suffix(".token.tmp")
    tmp.write_text(token + "\n", encoding="utf-8")
    os.chmod(tmp, 0o600)
    os.replace(tmp, target)
    return token


def build_bind_hosts(ts_ip: str = "", extra_hosts: list[str] | None = None, local_only: bool = False) -> list[str]:
    hosts: list[str] = ["127.0.0.1"]
    candidates = []
    if not local_only and ts_ip:
        candidates.append(ts_ip)
    if not local_only and extra_hosts:
        candidates.extend(extra_hosts)
    for raw in candidates:
        host = (raw or "").strip()
        if not host or host in ("0.0.0.0", "::", "*"):
            continue
        if host not in hosts:
            hosts.append(host)
    return hosts


def write_url_file(port: int, token: str, ts_ip: str = "", path: Path | None = None) -> str:
    target = path or url_file_path()
    target.parent.mkdir(parents=True, exist_ok=True)
    host = ts_ip or "127.0.0.1"
    url = f"http://{host}:{port}/?token={token}"
    tmp = target.with_suffix(".url.tmp")
    tmp.write_text(url + "\n", encoding="utf-8")
    os.chmod(tmp, 0o600)
    os.replace(tmp, target)
    return url


def _load_shown_unlocked(path: Path) -> list[dict]:
    if not path.is_file():
        return []
    try:
        raw = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return []
    if not isinstance(raw, list):
        return []
    out = []
    for item in raw:
        if not isinstance(item, dict):
            continue
        p = str(item.get("path") or "").strip()
        if not p:
            continue
        resolved = str(Path(os.path.expanduser(p)).resolve(strict=False))
        t = str(item.get("time") or "")
        item_id = str(item.get("id") or "") or f"{resolved}|{t}"
        out.append({
            "id": item_id,
            "path": resolved,
            "name": Path(resolved).name,
            "note": str(item.get("note") or ""),
            "from": str(item.get("from") or ""),
            "time": t,
        })
    return out


def load_shown(path: Path | None = None) -> list[dict]:
    return _load_shown_unlocked(path or shown_file_path())


def dismiss_shown(item_id: str, path: Path | None = None) -> dict:
    target = path or shown_file_path()
    target.parent.mkdir(parents=True, exist_ok=True)
    lock_fd = os.open(str(target) + ".lock", os.O_CREAT | os.O_RDWR, 0o644)
    try:
        fcntl.flock(lock_fd, fcntl.LOCK_EX)
        items = _load_shown_unlocked(target)
        kept = [
            {
                "id": item["id"],
                "time": item["time"],
                "path": item["path"],
                "note": item["note"],
                "from": item["from"],
            }
            for item in items
            if item["id"] != item_id
        ]
        removed = len(kept) != len(items)
        tmp = target.with_suffix(".json.tmp")
        tmp.write_text(json.dumps(kept[:100], indent=2, sort_keys=True) + "\n", encoding="utf-8")
        os.replace(tmp, target)
    finally:
        fcntl.flock(lock_fd, fcntl.LOCK_UN)
        os.close(lock_fd)
    return {"ok": True, "removed": removed, "id": item_id}


def record_shown(file_path: str, note: str = "", sender: str = "Barista iOS", path: Path | None = None) -> dict:
    target = path or shown_file_path()
    target.parent.mkdir(parents=True, exist_ok=True)
    resolved = str(Path(os.path.expanduser(file_path)).resolve())
    now_str = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%f")[:-3] + "Z"
    new_item = {
        "id": secrets.token_hex(8),
        "time": now_str,
        "path": resolved,
        "note": (note or "").strip(),
        "from": (sender or "Barista iOS").strip(),
    }
    lock_fd = os.open(str(target) + ".lock", os.O_CREAT | os.O_RDWR, 0o644)
    try:
        fcntl.flock(lock_fd, fcntl.LOCK_EX)
        items = [
            {
                "id": item["id"],
                "time": item["time"],
                "path": item["path"],
                "note": item["note"],
                "from": item["from"],
            }
            for item in _load_shown_unlocked(target)
            if item["path"] != resolved
        ]
        items.insert(0, new_item)
        tmp = target.with_suffix(".json.tmp")
        tmp.write_text(json.dumps(items[:100], indent=2, sort_keys=True) + "\n", encoding="utf-8")
        os.replace(tmp, target)
    finally:
        fcntl.flock(lock_fd, fcntl.LOCK_UN)
        os.close(lock_fd)
    return new_item


def _dock_pinned_dirs() -> list[tuple[str, Path]]:
    home = home_dir().resolve()
    dock_cfg = Path(os.environ.get("BARISTA_DOCK_CONFIG", "").strip() or (home / ".config" / "barista" / "dock.json"))
    if not dock_cfg.is_file():
        return []
    try:
        cfg = json.loads(dock_cfg.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return []
    found: list[tuple[str, Path]] = []

    def walk(items):
        for item in items or []:
            if not isinstance(item, dict):
                continue
            if item.get("kind") == "folder" and item.get("path"):
                try:
                    resolved = Path(os.path.expanduser(str(item["path"]))).resolve()
                except OSError:
                    continue
                if resolved.is_dir() and resolved != Path("/") and resolved != home:
                    found.append((str(item.get("title") or resolved.name), resolved))
            if item.get("items"):
                walk(item["items"])

    walk(cfg.get("pinned"))
    walk(cfg.get("others"))
    return found


def allowed_file_roots(extra_paths: list[str] | None = None) -> tuple[list[Path], set[Path]]:
    home = home_dir().resolve()
    src_env = os.environ.get("BARISTA_HUB_SRC", "").strip()
    ctx_env = os.environ.get("BARISTA_HUB_CONTEXT", "").strip()
    roots = [
        (Path(src_env).expanduser() if src_env else home / "src").resolve(),
        (Path(ctx_env).expanduser() if ctx_env else home / ".context").resolve(),
        (home / "Downloads").resolve(),
        state_dir().resolve(),
        agent_dispatch.runs_root().resolve(),
        shown_file_path().resolve().parent,
    ]
    for _, folder in _dock_pinned_dirs():
        if folder not in roots:
            roots.append(folder)
    exact_files: set[Path] = set()
    for item in load_shown():
        try:
            exact_files.add(Path(item["path"]).resolve())
        except OSError:
            pass
    for raw in extra_paths or []:
        if raw:
            try:
                exact_files.add(Path(os.path.expanduser(raw)).resolve())
            except OSError:
                pass
    return roots, exact_files


def is_path_allowed(target: Path, extra_paths: list[str] | None = None) -> bool:
    try:
        resolved = target.resolve()
    except OSError:
        return False
    roots, exact_files = allowed_file_roots(extra_paths)
    if resolved in exact_files:
        return True
    for root in roots:
        if resolved == root or root in resolved.parents:
            return True
    return False


def classify_file(path: Path, is_dir: bool) -> str:
    if is_dir:
        return "folders"
    ext = path.suffix.lower()
    if ext in IMAGE_EXTS:
        return "images"
    if ext in VIDEO_EXTS:
        return "video"
    if ext in CODE_EXTS:
        return "code"
    if ext in DOC_EXTS:
        return "docs"
    return "other"


def fs_roots() -> list[dict]:
    home = home_dir().resolve()
    src_env = os.environ.get("BARISTA_HUB_SRC", "").strip()
    ctx_env = os.environ.get("BARISTA_HUB_CONTEXT", "").strip()
    candidates: list[tuple[str, Path, str, str]] = [
        ("src", (Path(src_env).expanduser() if src_env else home / "src").resolve(), "folder.badge.gearshape", "core"),
        (".context", (Path(ctx_env).expanduser() if ctx_env else home / ".context").resolve(), "brain.head.profile", "core"),
        ("Downloads", (home / "Downloads").resolve(), "arrow.down.circle", "core"),
    ]
    for title, folder in _dock_pinned_dirs():
        candidates.append((title, folder, "pin", "dock"))
    seen: set[str] = set()
    out: list[dict] = []
    for name, path, icon, source in candidates:
        key = str(path)
        if key in seen or not path.is_dir():
            continue
        seen.add(key)
        out.append({"name": name, "path": key, "icon": icon, "source": source})
    return out


def _entry_dict(path: Path, stat_res: os.stat_result | None, is_dir: bool) -> dict:
    mtime = datetime.fromtimestamp(stat_res.st_mtime, tz=timezone.utc).isoformat(timespec="seconds") if stat_res else ""
    size = 0 if is_dir or stat_res is None else int(stat_res.st_size)
    return {
        "name": path.name,
        "path": str(path),
        "is_dir": is_dir,
        "size": size,
        "modified": mtime,
        "stamp": float(stat_res.st_mtime) if stat_res else 0.0,
        "kind": classify_file(path, is_dir),
        "ext": path.suffix.lower().lstrip("."),
        "is_hidden": path.name.startswith("."),
    }


def _sanitized_single_name(raw_name: str) -> str:
    cleaned = Path((raw_name or "").replace("\\", "/").strip()).name
    if not cleaned or cleaned in (".", "..") or "\x00" in cleaned:
        raise ValueError(f"Invalid filename: {raw_name!r}")
    return cleaned


def fs_list(raw_path: str, include_hidden: bool = False, sort_by: str = "name", kind: str = "all") -> dict:
    if not raw_path:
        raise ValueError("Missing path parameter")
    target = Path(os.path.expanduser(raw_path)).resolve()
    if not is_path_allowed(target):
        raise PermissionError("Path outside allowed roots")
    if not target.is_dir():
        raise FileNotFoundError(f"Directory not found: {target}")

    kind_norm = (kind or "all").strip().lower()
    rows: list[dict] = []
    with os.scandir(target) as it:
        for entry in it:
            if not include_hidden and entry.name.startswith("."):
                continue
            try:
                is_dir = entry.is_dir(follow_symlinks=False)
                st = entry.stat(follow_symlinks=False)
            except OSError:
                continue
            item = _entry_dict(Path(entry.path), st, is_dir)
            if kind_norm != "all" and item["kind"] != kind_norm:
                continue
            rows.append(item)

    sort_norm = (sort_by or "name").strip().lower()
    if sort_norm == "modified":
        rows.sort(key=lambda r: (not r["is_dir"], -r["stamp"], r["name"].lower()))
    elif sort_norm == "size":
        rows.sort(key=lambda r: (not r["is_dir"], -r["size"], r["name"].lower()))
    else:
        rows.sort(key=lambda r: (not r["is_dir"], r["name"].lower()))

    truncated = len(rows) > FS_LIST_LIMIT
    rows = rows[:FS_LIST_LIMIT]
    for r in rows:
        r.pop("stamp", None)

    parent = target.parent
    parent_str = str(parent) if (parent != target and is_path_allowed(parent)) else ""
    crumbs: list[dict] = []
    cur = target
    while True:
        crumbs.append({"name": cur.name or "/", "path": str(cur)})
        if cur.parent == cur or not is_path_allowed(cur.parent):
            break
        cur = cur.parent
    crumbs.reverse()

    return {
        "ok": True,
        "path": str(target),
        "parent": parent_str,
        "breadcrumbs": crumbs,
        "truncated": truncated,
        "entries": rows,
    }


def fs_search(query_text: str, raw_root: str = "", limit: int = 60) -> dict:
    needle = (query_text or "").strip().lower()
    if not needle:
        return {"ok": True, "query": "", "entries": [], "timed_out": False}
    limit = max(1, min(int(limit), 150))

    if raw_root:
        target = Path(os.path.expanduser(raw_root)).resolve()
        if not is_path_allowed(target):
            raise PermissionError("Search root outside allowed roots")
        roots = [target] if target.is_dir() else []
    else:
        roots = [Path(r["path"]) for r in fs_roots()]

    results: list[dict] = []
    seen_paths: set[str] = set()
    deadline = time.monotonic() + 1.5
    timed_out = False

    for root in roots:
        if time.monotonic() >= deadline or len(results) >= limit:
            break
        for dirpath, dirnames, filenames in os.walk(root):
            dirnames[:] = [d for d in dirnames if d not in PRUNE_DIRS and not d.startswith(".")]
            if time.monotonic() >= deadline:
                timed_out = True
                break
            cur_dir = Path(dirpath)
            for name in dirnames + filenames:
                if name.startswith("."):
                    continue
                if needle not in name.lower():
                    continue
                full = cur_dir / name
                key = str(full)
                if key in seen_paths:
                    continue
                try:
                    st = full.lstat()
                except OSError:
                    continue
                is_dir = stat.S_ISDIR(st.st_mode)
                seen_paths.add(key)
                item = _entry_dict(full, st, is_dir)
                item.pop("stamp", None)
                results.append(item)
                if len(results) >= limit:
                    break
            if len(results) >= limit:
                break

    return {"ok": True, "query": query_text, "entries": results, "timed_out": timed_out}


def fs_save_upload(dest_dir: Path, raw_name: str, payload: bytes, overwrite: bool = False) -> dict:
    if not is_path_allowed(dest_dir):
        raise PermissionError("Upload destination outside allowed roots")
    if not dest_dir.is_dir():
        raise FileNotFoundError(f"Destination folder not found: {dest_dir}")
    if len(payload) > MAX_UPLOAD_BODY:
        raise ValueError("Upload exceeds 50 MB limit")
    name = _sanitized_single_name(raw_name)
    target = dest_dir / name
    if target.exists() and not overwrite:
        stem, suffix = target.stem, target.suffix
        idx = 1
        while (dest_dir / f"{stem} ({idx}){suffix}").exists():
            idx += 1
        target = dest_dir / f"{stem} ({idx}){suffix}"
    if not is_path_allowed(target.parent):
        raise PermissionError("Upload target outside allowed roots")
    tmp = dest_dir / f".{target.name}.{secrets.token_hex(4)}.tmp"
    try:
        tmp.write_bytes(payload)
        os.replace(tmp, target)
    finally:
        if tmp.exists():
            tmp.unlink(missing_ok=True)
    return {"ok": True, "path": str(target), "name": target.name, "size": len(payload)}


def fs_mkdir(raw_parent: str, raw_name: str) -> dict:
    if not raw_parent:
        raise ValueError("Missing parent folder")
    parent = Path(os.path.expanduser(raw_parent)).resolve()
    if not is_path_allowed(parent):
        raise PermissionError("Parent folder outside allowed roots")
    if not parent.is_dir():
        raise FileNotFoundError(f"Parent folder not found: {parent}")
    name = _sanitized_single_name(raw_name)
    target = parent / name
    if target.exists():
        raise FileExistsError(f"Already exists: {name}")
    target.mkdir()
    return {"ok": True, "path": str(target), "name": target.name}


def fs_rename(raw_path: str, raw_new_name: str) -> dict:
    if not raw_path:
        raise ValueError("Missing path")
    src = Path(os.path.expanduser(raw_path)).resolve()
    if not is_path_allowed(src):
        raise PermissionError("Source outside allowed roots")
    if not src.exists():
        raise FileNotFoundError(f"Not found: {src}")
    new_name = _sanitized_single_name(raw_new_name)
    dest = src.parent / new_name
    if not is_path_allowed(dest.parent):
        raise PermissionError("Destination outside allowed roots")
    if dest.exists():
        raise FileExistsError(f"Already exists: {new_name}")
    src.rename(dest)
    return {"ok": True, "path": str(dest), "name": dest.name}


def fs_trash(raw_path: str) -> dict:
    if not raw_path:
        raise ValueError("Missing path")
    src = Path(os.path.expanduser(raw_path)).resolve()
    if not is_path_allowed(src):
        raise PermissionError("Path outside allowed roots")
    if not src.exists():
        raise FileNotFoundError(f"Not found: {src}")
    roots, _ = allowed_file_roots()
    if src in roots:
        raise PermissionError("Cannot trash a protected root folder")
    trash_dir = home_dir().resolve() / ".Trash"
    trash_dir.mkdir(parents=True, exist_ok=True)
    dest = trash_dir / src.name
    if dest.exists():
        stamp = datetime.now().strftime("%Y%m%d-%H%M%S")
        dest = trash_dir / f"{src.stem}-{stamp}-{secrets.token_hex(2)}{src.suffix}"
    shutil.move(str(src), str(dest))
    return {"ok": True, "trashed_from": str(src), "trash_path": str(dest)}


def _is_loopback_ip(ip_str: str) -> bool:
    clean = (ip_str or "").split("%", 1)[0].strip()
    try:
        return ipaddress.ip_address(clean).is_loopback
    except ValueError:
        return False


class PocketHubState:
    def __init__(self, token: str, tailscale_addr: str = "", magic_dns: str = "",
                 port: int = DEFAULT_PORT, require_token_local: bool = True):
        self.token = token
        self.tailscale_ip = tailscale_addr
        self.magic_dns = magic_dns
        self.port = port
        self.require_token_local = require_token_local
        self.hostname = socket.gethostname().split(".")[0]
        self.build_lock = threading.Lock()
        self._lock = threading.Lock()
        self._known_files: list[str] = []

    def update_known_files(self, report: dict) -> None:
        paths: list[str] = []
        for section in ("review", "handoffs", "afs", "agents", "runs"):
            for item in report.get(section) or []:
                if isinstance(item, dict):
                    p = item.get("path") or item.get("log_path")
                    if p:
                        paths.append(str(p))
        with self._lock:
            self._known_files = paths[-250:]

    def known_files(self) -> list[str]:
        with self._lock:
            return list(self._known_files)


def _extract_request_token(handler: BaseHTTPRequestHandler, query: dict[str, list[str]]) -> str:
    auth = handler.headers.get("Authorization") or ""
    if auth.lower().startswith("bearer "):
        return auth[7:].strip()
    cookie_header = handler.headers.get("Cookie") or ""
    if cookie_header:
        jar = http.cookies.SimpleCookie()
        try:
            jar.load(cookie_header)
            if COOKIE_NAME in jar:
                return jar[COOKIE_NAME].value.strip()
        except http.cookies.CookieError:
            pass
    tok_list = query.get("token") or []
    if tok_list:
        return tok_list[0].strip()
    return ""


def _render_login_html(error_msg: str = "") -> bytes:
    err_block = f'<p class="err">{html.escape(error_msg)}</p>' if error_msg else ""
    body = f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<title>Pocket Hub · Sign In</title>
<style>
:root {{ color-scheme: dark; }}
body {{ margin:0; min-height:100dvh; display:grid; place-items:center; background:#0d1016; color:#e6ebf2; font:15px/1.5 -apple-system,BlinkMacSystemFont,"SF Pro Text",sans-serif; padding:20px; }}
.card {{ width:100%; max-width:380px; background:#151a24; border:1px solid #262e3d; border-radius:14px; padding:20px; }}
h1 {{ margin:0 0 8px; font-size:18px; font-weight:600; }}
p {{ margin:0 0 14px; color:#96a2b4; font-size:13px; }}
.err {{ color:#ff7b72; margin-bottom:10px; }}
input {{ width:100%; box-sizing:border-box; padding:11px 12px; border-radius:10px; border:1px solid #2c3547; background:#0d1016; color:#fff; font-size:16px; margin-bottom:12px; }}
button {{ width:100%; padding:11px 14px; border:0; border-radius:10px; background:#3b82f6; color:#fff; font-weight:600; font-size:15px; cursor:pointer; }}
</style>
</head>
<body>
<form class="card" method="POST" action="/auth">
  <h1>Pocket Hub</h1>
  <p>Enter your Barista Pocket Hub token or open the URL saved in <code>pocket_hub.url</code>.</p>
  {err_block}
  <input name="token" type="password" autocomplete="current-password" placeholder="Access token" required autofocus>
  <button type="submit">Unlock</button>
</form>
</body>
</html>"""
    return body.encode("utf-8")


INDEX_HTML = r"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<title>Barista Pocket Hub</title>
<style>
:root {
  color-scheme: dark;
  --bg: #0c0f15;
  --card: #141923;
  --card2: #19202d;
  --border: #252e3e;
  --text: #e6ebf2;
  --muted: #8b97aa;
  --accent: #4c8dff;
  --ok: #3fb950;
  --warn: #d29922;
  --danger: #f85149;
}
* { box-sizing: border-box; }
body {
  margin: 0;
  background: var(--bg);
  color: var(--text);
  font: 14px/1.45 -apple-system, BlinkMacSystemFont, "SF Pro Text", system-ui, sans-serif;
  padding-bottom: calc(28px + env(safe-area-inset-bottom));
}
header.topbar {
  position: sticky;
  top: 0;
  z-index: 20;
  background: rgba(12, 15, 21, 0.92);
  backdrop-filter: blur(14px);
  border-bottom: 1px solid var(--border);
  padding: 10px 14px;
  display: flex;
  align-items: center;
  gap: 8px;
  flex-wrap: wrap;
}
.brand { font-weight: 700; font-size: 16px; display: flex; align-items: center; gap: 8px; }
.dot { width: 8px; height: 8px; border-radius: 99px; background: var(--ok); display: inline-block; }
.meta { color: var(--muted); font-size: 12px; }
.spacer { flex: 1; }
button, .btn {
  appearance: none;
  border: 1px solid var(--border);
  background: var(--card2);
  color: var(--text);
  border-radius: 9px;
  padding: 7px 11px;
  font-size: 13px;
  font-weight: 500;
  cursor: pointer;
  display: inline-flex;
  align-items: center;
  gap: 6px;
}
button.primary { background: var(--accent); border-color: var(--accent); color: #fff; }
button.danger { border-color: rgba(248, 81, 73, 0.45); color: #ff8e88; }
button.ok { border-color: rgba(63, 185, 80, 0.45); color: #6ee787; }
button:disabled { opacity: 0.5; cursor: default; }
main {
  max-width: 980px;
  margin: 0 auto;
  padding: 12px;
  display: grid;
  gap: 12px;
}
.card {
  background: var(--card);
  border: 1px solid var(--border);
  border-radius: 12px;
  padding: 12px;
}
.card-head {
  display: flex;
  align-items: center;
  gap: 8px;
  margin-bottom: 10px;
}
.card-head h2 { margin: 0; font-size: 14px; font-weight: 600; }
.badge {
  font-size: 11px;
  font-weight: 600;
  padding: 2px 7px;
  border-radius: 999px;
  background: #222b3a;
  color: var(--muted);
}
.badge.warn { background: rgba(210, 153, 34, 0.2); color: #f0be4a; }
.badge.ok { background: rgba(63, 185, 80, 0.16); color: #6ee787; }
.list { display: grid; gap: 8px; }
.row {
  background: var(--card2);
  border: 1px solid var(--border);
  border-radius: 10px;
  padding: 10px;
  display: grid;
  gap: 6px;
}
.row-top { display: flex; align-items: flex-start; gap: 8px; }
.row-title { font-weight: 600; font-size: 14px; word-break: break-word; }
.row-sub { color: var(--muted); font-size: 12px; display: flex; flex-wrap: wrap; gap: 8px; }
.pill {
  font-size: 11px;
  padding: 2px 7px;
  border-radius: 999px;
  background: rgba(255,255,255,0.06);
  color: var(--muted);
}
.pill.working { background: rgba(63, 185, 80, 0.16); color: #6ee787; }
.pill.waiting { background: rgba(210, 153, 34, 0.2); color: #f0be4a; }
.pill.failed { background: rgba(248, 81, 73, 0.18); color: #ff8e88; }
.actions { display: flex; flex-wrap: wrap; gap: 6px; margin-top: 2px; }
input, select, textarea {
  background: #0d1118;
  color: var(--text);
  border: 1px solid var(--border);
  border-radius: 9px;
  padding: 8px 10px;
  font: inherit;
  font-size: 16px;
}
textarea { width: 100%; min-height: 80px; resize: vertical; }
.inline-form { display: flex; gap: 6px; align-items: center; margin-top: 4px; }
.inline-form input { flex: 1; min-width: 0; font-size: 16px; padding: 7px 10px; }
.provider-pills { display: flex; flex-wrap: wrap; gap: 6px; }
.provider-pill.selected { background: rgba(76, 141, 255, 0.22); border-color: var(--accent); color: #fff; }
.stats-grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(120px, 1fr)); gap: 8px; }
.stat { background: var(--card2); border: 1px solid var(--border); border-radius: 10px; padding: 8px 10px; }
.stat .k { color: var(--muted); font-size: 11px; }
.stat .v { font-size: 17px; font-weight: 700; margin-top: 2px; }
details summary { cursor: pointer; font-weight: 600; font-size: 14px; list-style: none; display: flex; align-items: center; gap: 8px; }
dialog {
  width: min(94vw, 760px);
  max-height: 86dvh;
  background: var(--card);
  color: var(--text);
  border: 1px solid var(--border);
  border-radius: 14px;
  padding: 0;
}
dialog::backdrop { background: rgba(0, 0, 0, 0.65); }
.modal-head { padding: 12px 14px; border-bottom: 1px solid var(--border); display: flex; align-items: center; gap: 8px; }
.modal-body { padding: 12px 14px; overflow: auto; max-height: 68dvh; }
pre.logbox {
  margin: 0;
  white-space: pre-wrap;
  word-break: break-word;
  font: 12px/1.45 ui-monospace, SFMono-Regular, Menlo, monospace;
  background: #0b0e14;
  padding: 10px;
  border-radius: 8px;
  border: 1px solid var(--border);
}
.toast {
  position: fixed;
  bottom: calc(16px + env(safe-area-inset-bottom));
  left: 50%;
  transform: translateX(-50%);
  background: #1d2534;
  border: 1px solid var(--border);
  padding: 8px 14px;
  border-radius: 999px;
  font-size: 13px;
  z-index: 40;
  display: none;
}
.hidden { display: none !important; }
</style>
</head>
<body>
<header class="topbar">
  <div class="brand"><span class="dot" id="liveDot"></span> Pocket Hub</div>
  <span class="meta" id="hostMeta">connecting…</span>
  <div class="spacer"></div>
  <button class="primary" id="btnToggleDispatch">+ Dispatch</button>
  <button id="btnRefresh">Refresh</button>
</header>

<main>
  <section class="card hidden" id="dispatchCard">
    <div class="card-head">
      <h2>Dispatch Agent</h2>
      <div class="spacer"></div>
      <button id="btnCloseDispatch">Close</button>
    </div>
    <div class="list">
      <div style="display:grid; grid-template-columns: 1fr auto; gap:8px;">
        <select id="dispProject"></select>
        <select id="dispMode">
          <option value="interactive">Interactive</option>
          <option value="oneshot">One-shot</option>
        </select>
      </div>
      <div class="provider-pills" id="dispProviders"></div>
      <input id="dispModel" placeholder="Optional model override (blank = provider default)">
      <textarea id="dispPrompt" placeholder="Task prompt…"></textarea>
      <div class="actions">
        <button class="primary" id="btnSendDispatch">Send to Agent</button>
      </div>
    </div>
  </section>

  <section class="card hidden" id="needsCard">
    <div class="card-head">
      <h2>Needs You</h2>
      <span class="badge warn" id="needsCount">0</span>
    </div>
    <div class="list" id="needsList"></div>
  </section>

  <section class="card" id="agentsCard">
    <div class="card-head">
      <h2>Agents &amp; Runs</h2>
      <span class="badge" id="agentsCount">0</span>
    </div>
    <div class="list" id="agentsList"></div>
  </section>

  <section class="card hidden" id="shownCard">
    <div class="card-head">
      <h2>Shown to You</h2>
      <span class="badge" id="shownCount">0</span>
    </div>
    <div class="list" id="shownList"></div>
  </section>

  <section class="card">
    <div class="card-head"><h2>Tokens</h2></div>
    <div class="stats-grid" id="tokensGrid"></div>
  </section>

  <section class="card">
    <details id="secondaryDetails">
      <summary>Handoffs, Docs &amp; AFS Activity <span class="badge" id="secondaryCount">0</span></summary>
      <div class="list" id="secondaryList" style="margin-top:10px;"></div>
    </details>
  </section>
</main>

<dialog id="modalDialog">
  <div class="modal-head">
    <strong id="modalTitle" style="font-size:14px;">Log</strong>
    <div class="spacer"></div>
    <button id="modalRefreshBtn" class="hidden">Reload</button>
    <button id="modalCloseBtn">Close</button>
  </div>
  <div class="modal-body" id="modalBody"></div>
</dialog>

<div class="toast" id="toast"></div>

<script>
let state = null;
let selectedProvider = localStorage.getItem('pocket_provider') || 'auto';
let activeLogRun = null;

function esc(s) {
  return String(s ?? '').replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
}
function toast(msg) {
  const el = document.getElementById('toast');
  el.textContent = msg;
  el.style.display = 'block';
  clearTimeout(window._toastTimer);
  window._toastTimer = setTimeout(() => { el.style.display = 'none'; }, 2800);
}
function fmtNum(n) {
  n = Number(n || 0);
  if (n >= 1e6) return (n / 1e6).toFixed(1) + 'M';
  if (n >= 1e3) return (n / 1e3).toFixed(1) + 'k';
  return String(n);
}
async function api(url, opts) {
  const res = await fetch(url, opts);
  const data = await res.json().catch(() => ({}));
  if (!res.ok || data.ok === false) throw new Error(data.error || ('HTTP ' + res.status));
  return data;
}

function renderProviders() {
  const wrap = document.getElementById('dispProviders');
  const providers = (state?.report?.providers || []);
  const all = [{id:'auto', label:'Auto', available:true, detail:'best available'}, ...providers];
  wrap.innerHTML = all.map(p => {
    const cls = p.id === selectedProvider ? 'provider-pill selected' : 'provider-pill';
    const dot = p.available ? '●' : '○';
    const name = p.label || p.title || p.id;
    return `<button type="button" class="${cls}" data-prov="${esc(p.id)}" title="${esc(p.detail||'')}">${dot} ${esc(name)}</button>`;
  }).join('');
  wrap.querySelectorAll('button').forEach(btn => {
    btn.onclick = () => {
      selectedProvider = btn.dataset.prov;
      localStorage.setItem('pocket_provider', selectedProvider);
      renderProviders();
    };
  });
}

function renderProjects() {
  const sel = document.getElementById('dispProject');
  const saved = localStorage.getItem('pocket_cwd') || '';
  const projects = state?.projects || [];
  if (!projects.length) {
    sel.innerHTML = `<option value="">Home directory</option>`;
    return;
  }
  sel.innerHTML = projects.map(p => `<option value="${esc(p.path)}">${esc(p.name)}</option>`).join('');
  if (saved && projects.some(p => p.path === saved)) sel.value = saved;
  sel.onchange = () => localStorage.setItem('pocket_cwd', sel.value);
}

function renderNeeds() {
  const agents = state?.report?.agents || [];
  const review = state?.report?.review || [];
  const needAgents = agents.filter(a => a.needs);
  const items = [];

  for (const r of review) {
    const isApproval = (r.reason || '').toLowerCase().startsWith('approval pending');
    items.push({type: isApproval ? 'approval' : 'review', data: r});
  }
  for (const a of needAgents) {
    items.push({type: 'agent', data: a});
  }

  const card = document.getElementById('needsCard');
  document.getElementById('needsCount').textContent = String(items.length);
  card.classList.toggle('hidden', items.length === 0);
  const list = document.getElementById('needsList');
    list.innerHTML = items.map((entry, idx) => {
    if (entry.type === 'agent') {
      const a = entry.data;
      const replyBox = (a.run_id && a.tmux)
        ? `<div class="inline-form">
             <input id="need-reply-${idx}" placeholder="Reply to ${esc(a.title || a.run_id)}…">
             <button class="primary" data-action="reply" data-run-id="${esc(a.run_id)}" data-input="need-reply-${idx}">Send</button>
           </div>`
        : '';
      const logBtn = a.run_id ? `<button data-action="log" data-run-id="${esc(a.run_id)}" data-title="${esc(a.title)}">Log</button>` : '';
      const handoffBtn = a.run_id ? `<button data-action="handoff" data-run-id="${esc(a.run_id)}">Hand Off</button>` : '';
      return `<div class="row">
        <div class="row-top">
          <div style="flex:1">
            <div class="row-title">${esc(a.title)}</div>
            <div class="row-sub"><span class="pill waiting">${esc(a.app)}</span><span>${esc(a.needs)}</span><span>${esc(a.cwd ? a.cwd.split('/').pop() : '')}</span></div>
          </div>
          ${logBtn}${handoffBtn}
        </div>
        ${replyBox}
      </div>`;
    }
    const r = entry.data;
    if (entry.type === 'approval') {
      const actions = r.request_id
        ? `<div class="actions">
             <button class="ok" data-action="approval" data-request-id="${esc(r.request_id)}" data-decision="approve">Approve</button>
             <button class="danger" data-action="approval" data-request-id="${esc(r.request_id)}" data-decision="reject">Reject</button>
           </div>`
        : `<div class="row-sub">No request_id recorded</div>`;
      return `<div class="row">
        <div class="row-title">${esc(r.title)}</div>
        <div class="row-sub"><span class="pill waiting">${esc(r.reason)}</span><span>${esc(r.project)}</span></div>
        ${actions}
      </div>`;
    }
    return `<div class="row" data-action="file" data-path="${esc(r.path)}" data-title="${esc(r.title)}" style="cursor:pointer">
      <div class="row-title">${esc(r.title)}</div>
      <div class="row-sub"><span class="pill">${esc(r.reason)}</span><span>${esc(r.project)}</span></div>
    </div>`;
  }).join('');
}

function renderAgents() {
  const agents = state?.report?.agents || [];
  const runsById = {};
  for (const run of (state?.report?.runs || [])) runsById[run.run_id] = run;
  document.getElementById('agentsCount').textContent = String(agents.length);
  const list = document.getElementById('agentsList');
  if (!agents.length) {
    list.innerHTML = `<div class="meta">No active sessions or recent runs.</div>`;
    return;
  }
  list.innerHTML = agents.map((a, idx) => {
    const st = a.needs ? 'waiting' : (a.status === 'working' ? 'working' : '');
    const run = a.run_id ? runsById[a.run_id] : null;
    const isInteractive = Boolean(a.run_id && a.tmux && run?.alive);
    const controls = [];
    if (a.run_id) {
      controls.push(`<button data-action="log" data-run-id="${esc(a.run_id)}" data-title="${esc(a.title)}">Log</button>`);
      if (isInteractive) {
        controls.push(`<button data-action="toggle-reply" data-idx="${idx}">Reply</button>`);
        controls.push(`<button class="danger" data-action="stop" data-run-id="${esc(a.run_id)}">Stop</button>`);
      }
      controls.push(`<button data-action="handoff" data-run-id="${esc(a.run_id)}">Hand Off</button>`);
    } else if (a.path) {
      controls.push(`<button data-action="file" data-path="${esc(a.path)}" data-title="${esc(a.title)}">Transcript</button>`);
    }
    return `<div class="row">
      <div class="row-top">
        <div style="flex:1">
          <div class="row-title">${esc(a.title)}</div>
          <div class="row-sub">
            <span class="pill ${st}">${esc(a.app)}${a.run_id ? ' · managed' : ''}</span>
            <span>${esc(a.needs || a.status)}</span>
            ${a.cwd ? `<span>${esc(a.cwd.split('/').pop())}</span>` : ''}
          </div>
        </div>
      </div>
      <div class="actions">${controls.join('')}</div>
      <div class="inline-form hidden" id="reply-wrap-${idx}">
        <input id="run-reply-${idx}" placeholder="Send follow-up to tmux…">
        <button class="primary" data-action="reply" data-run-id="${esc(a.run_id)}" data-input="run-reply-${idx}">Send</button>
      </div>
    </div>`;
  }).join('');
}

function renderShown() {
  const shown = state?.shown || [];
  const card = document.getElementById('shownCard');
  document.getElementById('shownCount').textContent = String(shown.length);
  card.classList.toggle('hidden', shown.length === 0);
  document.getElementById('shownList').innerHTML = shown.map(item => `
    <div class="row">
      <div class="row-top">
        <div style="flex:1; cursor:pointer" data-action="file" data-path="${esc(item.path)}" data-title="${esc(item.name)}">
          <div class="row-title">${esc(item.name)}</div>
          <div class="row-sub">${item.from ? `<span class="pill">${esc(item.from)}</span>` : ''}<span>${esc(item.note || item.path)}</span></div>
        </div>
        <button data-action="file" data-path="${esc(item.path)}" data-title="${esc(item.name)}">Open</button>
        <button data-action="dismiss" data-shown-id="${esc(item.id)}">Dismiss</button>
      </div>
    </div>`).join('');
}

function renderTokens() {
  const tok = state?.report?.tokens || {};
  const today = tok.today || {};
  const week = tok.week || {};
  const topApp = (tok.by_app || [])[0];
  document.getElementById('tokensGrid').innerHTML = `
    <div class="stat"><div class="k">Today Total</div><div class="v">${fmtNum(today.total)}</div></div>
    <div class="stat"><div class="k">In / Out</div><div class="v">${fmtNum(today.input)} / ${fmtNum(today.output)}</div></div>
    <div class="stat"><div class="k">7-Day Total</div><div class="v">${fmtNum(week.total)}</div></div>
    <div class="stat"><div class="k">Top App Today</div><div class="v">${topApp ? esc(topApp.app) : '—'}</div></div>`;
}

function renderSecondary() {
  const handoffs = (state?.report?.handoffs || []).slice(0, 8);
  const afs = (state?.report?.afs || []).slice(0, 12);
  const rows = [...handoffs.map(h => ({kind:'handoff', ...h})), ...afs.map(a => ({kind: a.kind || 'afs', ...a}))];
  document.getElementById('secondaryCount').textContent = String(rows.length);
  document.getElementById('secondaryList').innerHTML = rows.map(r => `
    <div class="row" data-action="file" data-path="${esc(r.path)}" data-title="${esc(r.title)}" style="cursor:pointer">
      <div class="row-title">${esc(r.title)}</div>
      <div class="row-sub"><span class="pill">${esc(r.kind)}</span><span>${esc(r.project)}</span><span>${esc(r.summary || r.status || '')}</span></div>
    </div>`).join('');
}

async function refresh(force=false) {
  try {
    state = await api('/api/snapshot' + (force ? '?force=1' : ''));
    document.getElementById('hostMeta').textContent = `${state.hostname || 'mac'} · updated ${new Date().toLocaleTimeString([], {hour:'2-digit', minute:'2-digit'})}`;
    document.getElementById('liveDot').style.background = 'var(--ok)';
    renderProviders();
    renderProjects();
    renderNeeds();
    renderAgents();
    renderShown();
    renderTokens();
    renderSecondary();
  } catch (err) {
    document.getElementById('liveDot').style.background = 'var(--danger)';
    document.getElementById('hostMeta').textContent = err.message;
  }
}

function toggleRunReply(idx) {
  const el = document.getElementById('reply-wrap-' + idx);
  el.classList.toggle('hidden');
  if (!el.classList.contains('hidden')) document.getElementById('run-reply-' + idx)?.focus();
}

async function sendReply(runId, inputId) {
  const input = document.getElementById(inputId);
  const msg = (input?.value || '').trim();
  if (!msg) return;
  try {
    await api(`/api/run/${encodeURIComponent(runId)}/reply`, {
      method: 'POST', headers: {'Content-Type':'application/json'}, body: JSON.stringify({message: msg}),
    });
    input.value = '';
    toast('Reply sent');
    setTimeout(() => refresh(true), 600);
  } catch (err) { toast(err.message); }
}

async function stopRun(runId) {
  if (!confirm(`Stop run ${runId}?`)) return;
  try {
    await api(`/api/run/${encodeURIComponent(runId)}/stop`, {method:'POST', headers:{'Content-Type':'application/json'}, body:'{}'});
    toast('Stopped ' + runId);
    refresh(true);
  } catch (err) { toast(err.message); }
}

async function decideApproval(requestId, decision) {
  const because = prompt(`Reason to ${decision} (${requestId}):`);
  if (!because || !because.trim()) return;
  try {
    await api(`/api/approval/${encodeURIComponent(requestId)}`, {
      method: 'POST', headers:{'Content-Type':'application/json'}, body: JSON.stringify({decision, because}),
    });
    toast(`${decision}d ${requestId}`);
    refresh(true);
  } catch (err) { toast(err.message); }
}

async function dismissShown(id) {
  try {
    await api('/api/shown/dismiss', {method:'POST', headers:{'Content-Type':'application/json'}, body: JSON.stringify({id})});
    toast('Dismissed');
    refresh(false);
  } catch (err) { toast(err.message); }
}

async function openLog(runId, title) {
  activeLogRun = runId;
  const dlg = document.getElementById('modalDialog');
  document.getElementById('modalTitle').textContent = `Log · ${title || runId}`;
  const rel = document.getElementById('modalRefreshBtn');
  rel.classList.remove('hidden');
  rel.onclick = () => loadLogBody(runId);
  await loadLogBody(runId);
  if (!dlg.open) dlg.showModal();
}

async function loadLogBody(runId) {
  const body = document.getElementById('modalBody');
  body.innerHTML = `<div class="meta">Loading…</div>`;
  try {
    const data = await api(`/api/run/${encodeURIComponent(runId)}/tail?lines=160`);
    body.innerHTML = `<div class="meta" style="margin-bottom:8px;">Source: ${esc(data.source)} · Status: ${esc(data.status)}</div><pre class="logbox">${esc(data.output || '(no output yet)')}</pre>`;
  } catch (err) { body.innerHTML = `<div class="meta">${esc(err.message)}</div>`; }
}

async function openFile(filePath, title) {
  activeLogRun = null;
  document.getElementById('modalRefreshBtn').classList.add('hidden');
  const dlg = document.getElementById('modalDialog');
  document.getElementById('modalTitle').textContent = title || filePath.split('/').pop();
  const body = document.getElementById('modalBody');
  body.innerHTML = `<div class="meta">Loading file…</div>`;
  dlg.showModal();
  try {
    const data = await api(`/api/file?path=${encodeURIComponent(filePath)}`);
    if (data.kind === 'image') {
      body.innerHTML = `<img src="/api/file?path=${encodeURIComponent(filePath)}&raw=1" style="max-width:100%; border-radius:8px;">`;
    } else {
      body.innerHTML = `<div class="meta" style="margin-bottom:8px;">${esc(data.path)}${data.truncated ? ' (truncated)' : ''}</div><pre class="logbox">${esc(data.content)}</pre>`;
    }
  } catch (err) { body.innerHTML = `<div class="meta">${esc(err.message)}</div>`; }
}

function promptHandoff(runId) {
  const providers = (state?.report?.providers || []).filter(p => p.available).map(p => p.id);
  const to = prompt(`Hand off ${runId} to provider (${providers.join(', ')}):`, providers[0] || 'claude');
  if (!to || !to.trim()) return;
  const note = prompt('Optional handoff note:', '') || '';
  api(`/api/run/${encodeURIComponent(runId)}/handoff`, {
    method:'POST', headers:{'Content-Type':'application/json'}, body: JSON.stringify({to: to.trim(), note}),
  }).then(res => {
    toast(`Handed off -> ${res.run?.run_id || to}`);
    refresh(true);
  }).catch(err => toast(err.message));
}

document.getElementById('btnToggleDispatch').onclick = () => document.getElementById('dispatchCard').classList.toggle('hidden');
document.getElementById('btnCloseDispatch').onclick = () => document.getElementById('dispatchCard').classList.add('hidden');
document.getElementById('btnRefresh').onclick = () => refresh(true);
document.getElementById('modalCloseBtn').onclick = () => document.getElementById('modalDialog').close();
document.getElementById('btnSendDispatch').onclick = async () => {
  const btn = document.getElementById('btnSendDispatch');
  const promptText = document.getElementById('dispPrompt').value.trim();
  const cwd = document.getElementById('dispProject').value;
  const model = document.getElementById('dispModel').value.trim();
  const mode = document.getElementById('dispMode').value;
  if (!promptText) return toast('Enter a prompt first');
  btn.disabled = true;
  try {
    const res = await api('/api/dispatch', {
      method:'POST', headers:{'Content-Type':'application/json'},
      body: JSON.stringify({provider: selectedProvider, prompt: promptText, cwd, model, mode}),
    });
    document.getElementById('dispPrompt').value = '';
    document.getElementById('dispatchCard').classList.add('hidden');
    toast(`Launched ${res.run?.run_id || 'agent'}`);
    refresh(true);
  } catch (err) { toast(err.message); }
  finally { btn.disabled = false; }
};

document.querySelector('main').addEventListener('click', (ev) => {
  const target = ev.target.closest('[data-action]');
  if (!target) return;
  const action = target.dataset.action;
  if (action === 'reply') {
    ev.stopPropagation();
    sendReply(target.dataset.runId, target.dataset.input);
  } else if (action === 'toggle-reply') {
    ev.stopPropagation();
    toggleRunReply(target.dataset.idx);
  } else if (action === 'log') {
    ev.stopPropagation();
    openLog(target.dataset.runId, target.dataset.title);
  } else if (action === 'stop') {
    ev.stopPropagation();
    stopRun(target.dataset.runId);
  } else if (action === 'handoff') {
    ev.stopPropagation();
    promptHandoff(target.dataset.runId);
  } else if (action === 'approval') {
    ev.stopPropagation();
    decideApproval(target.dataset.requestId, target.dataset.decision);
  } else if (action === 'file') {
    openFile(target.dataset.path, target.dataset.title);
  } else if (action === 'dismiss') {
    ev.stopPropagation();
    dismissShown(target.dataset.shownId);
  }
});

refresh(false);
setInterval(() => refresh(false), 15000);
</script>
</body>
</html>
"""


class BoundHTTPServer(ThreadingHTTPServer):
    allow_reuse_address = True

    def __init__(self, server_address, RequestHandlerClass, state: PocketHubState):
        self.hub_state = state
        super().__init__(server_address, RequestHandlerClass)


class PocketHubHandler(BaseHTTPRequestHandler):
    server_version = "BaristaPocketHub/1.0"

    def log_message(self, fmt: str, *args) -> None:  # quiet access log except stderr errors
        return

    def _bound_is_loopback(self) -> bool:
        addr = self.server.server_address[0]
        return _is_loopback_ip(addr)

    def _client_is_loopback(self) -> bool:
        return _is_loopback_ip(self.client_address[0])

    def _is_authorized(self, query: dict[str, list[str]]) -> bool:
        state: PocketHubState = self.server.hub_state
        if not state.require_token_local and self._bound_is_loopback() and self._client_is_loopback():
            return True
        supplied = _extract_request_token(self, query)
        return bool(supplied) and secrets.compare_digest(supplied, state.token)

    def _send_json(self, code: int, payload: dict) -> None:
        raw = json.dumps(payload, indent=2).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(raw)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(raw)

    def _send_bytes(self, code: int, body: bytes, content_type: str, extra_headers: dict[str, str] | None = None) -> None:
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        if extra_headers:
            for k, v in extra_headers.items():
                self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def _read_json_body(self) -> dict:
        length = int(self.headers.get("Content-Length") or "0")
        if length <= 0:
            return {}
        if length > MAX_JSON_BODY:
            raise ValueError("Request body too large")
        raw = self.rfile.read(length)
        data = json.loads(raw.decode("utf-8"))
        if not isinstance(data, dict):
            raise ValueError("JSON object expected")
        return data

    def do_GET(self) -> None:
        parsed = urlparse(self.path)
        path = parsed.path or "/"
        query = parse_qs(parsed.query)
        state: PocketHubState = self.server.hub_state

        if path == "/" and "token" in query:
            supplied = (query.get("token") or [""])[0].strip()
            if supplied and secrets.compare_digest(supplied, state.token):
                self.send_response(HTTPStatus.FOUND)
                self.send_header("Location", "/")
                self.send_header("Set-Cookie", f"{COOKIE_NAME}={state.token}; Path=/; HttpOnly; SameSite=Lax")
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
                return
            self._send_bytes(HTTPStatus.UNAUTHORIZED, _render_login_html("Invalid token"), "text/html; charset=utf-8")
            return

        if not self._is_authorized(query):
            if path.startswith("/api/"):
                self._send_json(HTTPStatus.UNAUTHORIZED, {"ok": False, "error": "Unauthorized"})
            else:
                self._send_bytes(HTTPStatus.UNAUTHORIZED, _render_login_html(), "text/html; charset=utf-8")
            return

        if path == "/":
            self._send_bytes(HTTPStatus.OK, INDEX_HTML.encode("utf-8"), "text/html; charset=utf-8")
            return

        if path == "/api/snapshot":
            force = (query.get("force") or ["0"])[0] == "1"
            with state.build_lock:
                report = agent_hub.build(use_cache=not force)
                state.update_known_files(report)
            self._send_json(HTTPStatus.OK, {
                "ok": True,
                "hostname": state.hostname,
                "magic_dns": state.magic_dns,
                "tailscale_ip": state.tailscale_ip,
                "port": state.port,
                "report": report,
                "shown": load_shown(),
                "projects": agent_dispatch.list_projects(),
            })
            return

        if path == "/api/pair":
            self._send_json(HTTPStatus.OK, {
                "ok": True,
                "hostname": state.hostname,
                "magic_dns": state.magic_dns,
                "tailscale_ip": state.tailscale_ip,
                "port": state.port,
            })
            return

        if path == "/api/fs/roots":
            self._send_json(HTTPStatus.OK, {"ok": True, "roots": fs_roots()})
            return

        if path == "/api/fs/list":
            try:
                payload = fs_list(
                    raw_path=(query.get("path") or [""])[0],
                    include_hidden=(query.get("hidden") or ["0"])[0] == "1",
                    sort_by=(query.get("sort") or ["name"])[0],
                    kind=(query.get("kind") or ["all"])[0],
                )
                self._send_json(HTTPStatus.OK, payload)
            except PermissionError as exc:
                self._send_json(HTTPStatus.FORBIDDEN, {"ok": False, "error": str(exc)})
            except FileNotFoundError as exc:
                self._send_json(HTTPStatus.NOT_FOUND, {"ok": False, "error": str(exc)})
            except Exception as exc:
                self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": str(exc)})
            return

        if path == "/api/fs/search":
            try:
                payload = fs_search(
                    query_text=(query.get("q") or [""])[0],
                    raw_root=(query.get("root") or [""])[0],
                    limit=int((query.get("limit") or ["60"])[0]),
                )
                self._send_json(HTTPStatus.OK, payload)
            except PermissionError as exc:
                self._send_json(HTTPStatus.FORBIDDEN, {"ok": False, "error": str(exc)})
            except Exception as exc:
                self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": str(exc)})
            return

        if path == "/api/fs/download":
            raw_path = (query.get("path") or [""])[0]
            if not raw_path:
                self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": "Missing path parameter"})
                return
            try:
                target = Path(os.path.expanduser(raw_path)).resolve()
            except OSError:
                self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": "Invalid path"})
                return
            if not is_path_allowed(target, state.known_files()):
                self._send_json(HTTPStatus.FORBIDDEN, {"ok": False, "error": "Path outside allowed roots"})
                return
            if not target.is_file():
                self._send_json(HTTPStatus.NOT_FOUND, {"ok": False, "error": "File not found"})
                return
            size = target.stat().st_size
            if size > MAX_DOWNLOAD_BODY:
                self._send_json(HTTPStatus.REQUEST_ENTITY_TOO_LARGE, {"ok": False, "error": "File exceeds 100 MB limit"})
                return
            mime, _ = mimetypes.guess_type(target.name)
            safe_name = target.name.replace('"', "")
            self.send_response(HTTPStatus.OK)
            self.send_header("Content-Type", mime or "application/octet-stream")
            self.send_header("Content-Length", str(size))
            self.send_header("Content-Disposition", f'inline; filename="{safe_name}"')
            self.send_header("X-Content-Type-Options", "nosniff")
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            with target.open("rb") as handle:
                while True:
                    chunk = handle.read(64 * 1024)
                    if not chunk:
                        break
                    self.wfile.write(chunk)
            return

        m_tail = re.fullmatch(r"/api/run/([A-Za-z0-9._-]+)/tail", path)
        if m_tail:
            try:
                lines = int((query.get("lines") or ["120"])[0])
                payload = agent_dispatch.tail_run(m_tail.group(1), lines=lines)
                self._send_json(HTTPStatus.OK, payload)
            except FileNotFoundError as exc:
                self._send_json(HTTPStatus.NOT_FOUND, {"ok": False, "error": str(exc)})
            except Exception as exc:
                self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": str(exc)})
            return

        if path == "/api/file":
            raw_path = (query.get("path") or [""])[0]
            if not raw_path:
                self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": "Missing path parameter"})
                return
            try:
                target = Path(os.path.expanduser(raw_path)).resolve()
            except OSError:
                self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": "Invalid path"})
                return
            if not is_path_allowed(target, state.known_files()):
                self._send_json(HTTPStatus.FORBIDDEN, {"ok": False, "error": "Path outside allowed roots"})
                return
            if not target.is_file():
                self._send_json(HTTPStatus.NOT_FOUND, {"ok": False, "error": "File not found"})
                return
            suffix = target.suffix.lower()
            raw_mode = (query.get("raw") or ["0"])[0] == "1"
            if raw_mode and suffix in RASTER_IMAGE_MIME:
                size = target.stat().st_size
                if size > MAX_IMAGE_PREVIEW:
                    self._send_json(HTTPStatus.REQUEST_ENTITY_TOO_LARGE, {"ok": False, "error": "Image too large"})
                    return
                self._send_bytes(
                    HTTPStatus.OK,
                    target.read_bytes(),
                    RASTER_IMAGE_MIME[suffix],
                    {"X-Content-Type-Options": "nosniff"},
                )
                return
            if suffix in RASTER_IMAGE_MIME:
                self._send_json(HTTPStatus.OK, {"ok": True, "kind": "image", "path": str(target), "name": target.name})
                return
            with target.open("rb") as handle:
                blob = handle.read(MAX_TEXT_PREVIEW + 1)
            truncated = len(blob) > MAX_TEXT_PREVIEW
            content = blob[:MAX_TEXT_PREVIEW].decode("utf-8", errors="replace")
            self._send_json(HTTPStatus.OK, {
                "ok": True,
                "kind": "text",
                "path": str(target),
                "name": target.name,
                "truncated": truncated,
                "content": content,
            })
            return

        self._send_json(HTTPStatus.NOT_FOUND, {"ok": False, "error": "Not found"})

    def do_POST(self) -> None:
        parsed = urlparse(self.path)
        path = parsed.path or "/"
        query = parse_qs(parsed.query)
        state: PocketHubState = self.server.hub_state

        if path == "/auth":
            length = min(int(self.headers.get("Content-Length") or "0"), 4096)
            raw = self.rfile.read(length).decode("utf-8", errors="replace") if length > 0 else ""
            form = parse_qs(raw)
            supplied = (form.get("token") or [""])[0].strip()
            if supplied and secrets.compare_digest(supplied, state.token):
                self.send_response(HTTPStatus.FOUND)
                self.send_header("Location", "/")
                self.send_header("Set-Cookie", f"{COOKIE_NAME}={state.token}; Path=/; HttpOnly; SameSite=Lax")
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
            else:
                self._send_bytes(HTTPStatus.UNAUTHORIZED, _render_login_html("Invalid token"), "text/html; charset=utf-8")
            return

        if not self._is_authorized(query):
            self._send_json(HTTPStatus.UNAUTHORIZED, {"ok": False, "error": "Unauthorized"})
            return

        origin = (self.headers.get("Origin") or "").strip()
        if origin:
            orig_host = (urlparse(origin).hostname or "").strip().lower()
            allowed_hosts = {"127.0.0.1", "localhost"}
            if state.tailscale_ip:
                allowed_hosts.add(state.tailscale_ip.lower())
            if state.magic_dns:
                allowed_hosts.add(state.magic_dns.lower())
            if orig_host not in allowed_hosts:
                self._send_json(HTTPStatus.FORBIDDEN, {"ok": False, "error": "Cross-origin request forbidden"})
                return

        if path == "/api/fs/upload":
            try:
                content_type = (self.headers.get("Content-Type") or "").lower()
                length = int(self.headers.get("Content-Length") or "0")
                if length < 0 or length > MAX_UPLOAD_BODY + 65536:
                    self._send_json(HTTPStatus.REQUEST_ENTITY_TOO_LARGE, {"ok": False, "error": "Upload exceeds limit"})
                    return
                if "application/json" in content_type:
                    body = json.loads((self.rfile.read(length) if length else b"{}").decode("utf-8"))
                    dest_dir = Path(os.path.expanduser(str(body.get("dir") or ""))).resolve()
                    raw_name = str(body.get("name") or "")
                    payload = base64.b64decode(str(body.get("content_base64") or ""), validate=True)
                    overwrite = bool(body.get("overwrite", False))
                else:
                    raw_dir = (query.get("dir") or [""])[0]
                    if not raw_dir:
                        raise ValueError("Missing dir parameter")
                    dest_dir = Path(os.path.expanduser(raw_dir)).resolve()
                    raw_name = unquote((query.get("name") or [self.headers.get("X-Filename") or ""])[0])
                    payload = self.rfile.read(length) if length else b""
                    overwrite = (query.get("overwrite") or ["0"])[0] == "1"
                res = fs_save_upload(dest_dir, raw_name, payload, overwrite=overwrite)
                self._send_json(HTTPStatus.OK, res)
            except PermissionError as exc:
                self._send_json(HTTPStatus.FORBIDDEN, {"ok": False, "error": str(exc)})
            except FileNotFoundError as exc:
                self._send_json(HTTPStatus.NOT_FOUND, {"ok": False, "error": str(exc)})
            except Exception as exc:
                self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": str(exc)})
            return

        try:
            body = self._read_json_body()
        except Exception as exc:
            self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": str(exc)})
            return

        try:
            if path == "/api/dispatch":
                files = body.get("files") if isinstance(body.get("files"), list) else None
                res = agent_dispatch.dispatch(
                    provider=str(body.get("provider") or "auto"),
                    prompt=str(body.get("prompt") or ""),
                    cwd=str(body.get("cwd") or ""),
                    title=str(body.get("title") or ""),
                    model=str(body.get("model") or ""),
                    mode=str(body.get("mode") or "interactive"),
                    files=files,
                    dry_run=bool(body.get("dry_run", False)),
                )
                self._send_json(HTTPStatus.OK, res)
                return

            m_reply = re.fullmatch(r"/api/run/([A-Za-z0-9._-]+)/reply", path)
            if m_reply:
                res = agent_dispatch.reply_run(m_reply.group(1), str(body.get("message") or ""))
                self._send_json(HTTPStatus.OK, res)
                return

            m_handoff = re.fullmatch(r"/api/run/([A-Za-z0-9._-]+)/handoff", path)
            if m_handoff:
                res = agent_dispatch.handoff_run(
                    m_handoff.group(1),
                    to_provider=str(body.get("to") or ""),
                    note=str(body.get("note") or ""),
                    model=str(body.get("model") or ""),
                    mode=str(body.get("mode") or "interactive"),
                    dry_run=bool(body.get("dry_run", False)),
                )
                self._send_json(HTTPStatus.OK, res)
                return

            m_stop = re.fullmatch(r"/api/run/([A-Za-z0-9._-]+)/stop", path)
            if m_stop:
                res = agent_dispatch.stop_run(m_stop.group(1))
                self._send_json(HTTPStatus.OK, res)
                return

            m_app = re.fullmatch(r"/api/approval/([A-Za-z0-9._:-]+)", path)
            if m_app:
                res = agent_dispatch.decide_approval(
                    m_app.group(1),
                    str(body.get("decision") or ""),
                    str(body.get("because") or ""),
                )
                self._send_json(HTTPStatus.OK, res)
                return

            if path == "/api/shown/dismiss":
                item_id = str(body.get("id") or "")
                if not item_id:
                    self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": "Missing item id"})
                    return
                self._send_json(HTTPStatus.OK, dismiss_shown(item_id))
                return

            m_dismiss = re.fullmatch(r"/api/shown/(.+)/dismiss", path)
            if m_dismiss:
                item_id = unquote(m_dismiss.group(1))
                self._send_json(HTTPStatus.OK, dismiss_shown(item_id))
                return

            if path == "/api/fs/mkdir":
                self._send_json(HTTPStatus.OK, fs_mkdir(str(body.get("parent") or ""), str(body.get("name") or "")))
                return

            if path == "/api/fs/rename":
                self._send_json(HTTPStatus.OK, fs_rename(str(body.get("path") or ""), str(body.get("new_name") or "")))
                return

            if path == "/api/fs/trash":
                self._send_json(HTTPStatus.OK, fs_trash(str(body.get("path") or "")))
                return

            if path == "/api/fs/show":
                raw_path = str(body.get("path") or "")
                resolved = Path(os.path.expanduser(raw_path)).resolve()
                if not is_path_allowed(resolved):
                    raise PermissionError("Path outside allowed roots")
                if not resolved.exists():
                    raise FileNotFoundError(f"Not found: {resolved}")
                item = record_shown(
                    str(resolved),
                    note=str(body.get("note") or ""),
                    sender=str(body.get("from") or "Barista iOS"),
                )
                self._send_json(HTTPStatus.OK, {"ok": True, "item": item})
                return

            self._send_json(HTTPStatus.NOT_FOUND, {"ok": False, "error": "Not found"})
        except PermissionError as exc:
            self._send_json(HTTPStatus.FORBIDDEN, {"ok": False, "error": str(exc)})
        except FileNotFoundError as exc:
            self._send_json(HTTPStatus.NOT_FOUND, {"ok": False, "error": str(exc)})
        except Exception as exc:
            self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": str(exc)})


def start_servers(
    port: int,
    token: str,
    ts_ip: str = "",
    magic_dns: str = "",
    extra_hosts: list[str] | None = None,
    local_only: bool = False,
    require_token_local: bool = True,
) -> tuple[list[BoundHTTPServer], list[threading.Thread], PocketHubState]:
    state = PocketHubState(
        token=token,
        tailscale_addr=ts_ip,
        magic_dns=magic_dns,
        port=port,
        require_token_local=require_token_local,
    )
    hosts = build_bind_hosts(ts_ip=ts_ip, extra_hosts=extra_hosts, local_only=local_only)
    servers: list[BoundHTTPServer] = []
    threads: list[threading.Thread] = []
    for host in hosts:
        try:
            srv = BoundHTTPServer((host, port), PocketHubHandler, state)
        except OSError as exc:
            print(f"pocket_hub: could not bind {host}:{port}: {exc}", file=sys.stderr)
            if host == "127.0.0.1":
                for prev in servers:
                    prev.server_close()
                raise
            continue
        servers.append(srv)
        t = threading.Thread(target=srv.serve_forever, daemon=True)
        t.start()
        threads.append(t)
    return servers, threads, state


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Barista Pocket Hub server")
    parser.add_argument("--port", type=int, default=int(os.environ.get("BARISTA_POCKET_PORT", DEFAULT_PORT)))
    parser.add_argument("--local-only", action="store_true")
    parser.add_argument("--require-token-local", action="store_true", default=True)
    parser.add_argument("--print-url", action="store_true")
    parser.add_argument("--pair-uri", action="store_true")
    args = parser.parse_args(argv)

    ts_ip = "" if args.local_only else tailscale_ip()
    magic_dns = "" if args.local_only else tailscale_magic_dns()
    token = load_or_create_token()
    url = write_url_file(args.port, token, ts_ip=ts_ip)
    if args.pair_uri:
        print(pair_uri(args.port, token, ts_ip=ts_ip, magic_dns=magic_dns))
        return 0
    if args.print_url:
        print(url)
        return 0

    servers, _, _ = start_servers(
        port=args.port,
        token=token,
        ts_ip=ts_ip,
        magic_dns=magic_dns,
        local_only=args.local_only,
        require_token_local=True,
    )
    bound_desc = ", ".join(f"http://{srv.server_address[0]}:{srv.server_address[1]}" for srv in servers)
    print(f"pocket_hub listening on {bound_desc}", flush=True)
    print(f"pocket_hub url: {url}", flush=True)

    stop_event = threading.Event()

    def _stop(_sig, _frame):
        stop_event.set()

    signal.signal(signal.SIGINT, _stop)
    signal.signal(signal.SIGTERM, _stop)

    while not stop_event.is_set():
        time.sleep(0.4)

    for srv in servers:
        srv.shutdown()
        srv.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
