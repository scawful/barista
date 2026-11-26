"""Take one read-only Yaze editor-control snapshot when the ROM library opens."""

from __future__ import annotations

import http.client
import json
import os
import re
import subprocess
import sys
import time

_PROTOCOL = "yaze-editor-control/v1"
_MAX_BYTES = 1024 * 1024


def _process_ids(timeout):
    proc = subprocess.run(
        ["/usr/bin/pgrep", "-i", "-x", "-U", str(os.getuid()), "yaze"],
        capture_output=True,
        text=True,
        timeout=timeout,
        check=False,
    )
    if proc.returncode == 1 and not proc.stderr:
        return []
    proc.check_returncode()
    return sorted({int(pid) for pid in proc.stdout.split()})


def _listeners(pids, timeout):
    proc = subprocess.run(
        [
            "/usr/sbin/lsof",
            "-nP",
            "-a",
            "-p",
            ",".join(map(str, pids)),
            "-i4TCP",
            "-sTCP:LISTEN",
            "-Fpn",
        ],
        capture_output=True,
        text=True,
        timeout=timeout,
        check=False,
    )
    if proc.returncode not in (0, 1):
        proc.check_returncode()
    ports = {pid: set() for pid in pids}
    pid = None
    for line in proc.stdout.splitlines():
        if re.fullmatch(r"p[0-9]+", line):
            pid = int(line[1:])
        elif pid in ports and (match := re.fullmatch(r"n127\.0\.0\.1:([0-9]+)", line)):
            port = int(match[1])
            if 0 < port <= 65535:
                ports[pid].add(port)
    return ports


def _snapshot(port, timeout):
    # A direct connection avoids proxies and redirects. Status is the only
    # editor-control command emitted by this adapter.
    connection = http.client.HTTPConnection("127.0.0.1", port, timeout=timeout)
    try:
        connection.request(
            "POST",
            "/api/v1/editor/control",
            b'{"command":"status"}',
            {"Content-Type": "application/json", "X-Yaze-Control": "1"},
        )
        response = connection.getresponse()
        if response.status != 200:
            raise ValueError("Editor control status unavailable")
        payload = response.read(_MAX_BYTES + 1)
        if len(payload) > _MAX_BYTES:
            raise ValueError("Editor control response too large")
        return json.loads(payload)
    finally:
        connection.close()


def _sessions(reply, pid):
    if not isinstance(reply, dict) or (
        reply.get("protocol"),
        reply.get("command"),
        reply.get("status"),
    ) != (_PROTOCOL, "status", "ok"):
        raise ValueError("Expected Yaze editor status")
    state = reply.get("state")
    if (
        not isinstance(state, dict)
        or type(state.get("pid")) is not int
        or state["pid"] != pid
    ):
        raise ValueError("Editor process identity mismatch")
    rows = state.get("sessions")
    if not isinstance(rows, list) or state.get("session_count") != len(rows):
        raise ValueError("Incomplete session list")

    result = []
    active_count = 0
    seen = set()
    for row in rows:
        if not isinstance(row, dict):
            raise ValueError("Invalid session")
        sid = row.get("session_id")
        if type(sid) is not int or sid < 0 or sid in seen:
            raise ValueError("Invalid session identity")
        seen.add(sid)
        if any(type(row.get(key)) is not bool for key in ("active", "loaded")):
            raise ValueError("Invalid session state")
        active, loaded = row["active"], row["loaded"]
        path, project = row.get("rom_path"), row.get("project_path")
        if loaded and not (isinstance(path, str) and path):
            raise ValueError("Missing loaded ROM path")
        if project is not None and not isinstance(project, str):
            raise ValueError("Invalid project path")
        digest = None
        room = None
        if active:
            active_count += 1
            if sid != state.get("session_id") or (
                loaded and state.get("rom_path") != path
            ):
                raise ValueError("Inconsistent active session")
            value = state.get("rom_sha256")
            if (
                loaded
                and isinstance(value, str)
                and re.fullmatch(r"[0-9a-f]{64}", value)
            ):
                digest = value
            value = state.get("room")
            if loaded and type(value) is int and value >= 0:
                room = value
        result.append(
            {
                "pid": pid,
                "session_id": sid,
                "active": active,
                "loaded": loaded,
                "project_path": project or None,
                "rom_path": path if loaded else None,
                "rom_sha256": digest,
                "rom_dirty": row.get("rom_dirty")
                if type(row.get("rom_dirty")) is bool
                else None,
                "unsaved": row.get("unsaved")
                if type(row.get("unsaved")) is bool
                else None,
                "editor": None,
                "room": room,
            }
        )
    if rows and active_count != 1:
        raise ValueError("Could not identify active session")
    return result


def yaze_live_status():
    """Return verified process/session identities, including incomplete coverage."""
    result = {"status": "unavailable", "sessions": [], "unavailable_instances": 0}
    if sys.platform != "darwin":
        return result
    deadline = time.monotonic() + 0.9
    try:
        pids = _process_ids(0.25)
        if not pids:
            result["status"] = "closed"
            return result
        result["unavailable_instances"] = len(pids)
        listeners = _listeners(pids, max(0.01, deadline - time.monotonic()))
    except (OSError, ValueError, subprocess.SubprocessError):
        return result
    for pid in pids:
        for port in sorted(listeners.get(pid, ()), key=lambda p: (p != 8080, p)):
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                break
            try:
                rows = _sessions(_snapshot(port, min(remaining, 0.45)), pid)
            except (OSError, ValueError, http.client.HTTPException):
                continue
            result["sessions"].extend(rows)
            result["unavailable_instances"] -= 1
            break
    missing = result["unavailable_instances"]
    if missing == 0:
        result["status"] = "online"
    elif missing < len(pids):
        result["status"] = "partial"
    return result


if __name__ == "__main__":
    print(json.dumps(yaze_live_status(), indent=2))
