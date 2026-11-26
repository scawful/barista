#!/usr/bin/env python3
"""Provider-agnostic AI task dispatcher and tmux session controller for Barista Hub."""

from __future__ import annotations

import argparse
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import re
import secrets
import shlex
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request


ROOT = Path(__file__).resolve().parents[1]
SCRIPTS_DIR = Path(__file__).resolve().parent
BIN_PATHS = [
    "/opt/homebrew/bin",
    "/usr/local/bin",
    str(Path.home() / ".local" / "bin"),
    str(Path.home() / "src" / "config" / "dotfiles" / "bin"),
]
DEFAULT_ORDER = ("agy-sdk", "agy", "claude", "codex", "cursor", "local")
RUN_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.-]{0,80}$")
REQUEST_ID_RE = re.compile(r"^[A-Za-z0-9_.:-]{1,120}$")
LMSTUDIO_URL = os.environ.get("BARISTA_LMSTUDIO_URL", "http://127.0.0.1:1234").rstrip("/")
OLLAMA_URL = os.environ.get("BARISTA_OLLAMA_URL", "http://127.0.0.1:11434").rstrip("/")


def iso_now() -> str:
    return datetime.now(timezone.utc).astimezone().isoformat(timespec="seconds")


def home_dir() -> Path:
    override = os.environ.get("BARISTA_HUB_HOME", "").strip()
    return Path(override).expanduser() if override else Path.home()


def runs_root() -> Path:
    override = os.environ.get("BARISTA_HUB_RUNS_DIR", "").strip()
    if override:
        return Path(override).expanduser()
    return home_dir() / ".local" / "state" / "barista" / "hub" / "runs"


def handoffs_dir(cwd: str) -> Path:
    cwd_path = Path(cwd).expanduser()
    ctx_handoffs = cwd_path / ".context" / "handoffs"
    if (cwd_path / ".context").is_dir():
        return ctx_handoffs
    return runs_root().parent / "handoffs"


def find_bin(name: str) -> str:
    env_key = f"BARISTA_BIN_{name.upper().replace('-', '_')}"
    override = os.environ.get(env_key, "").strip()
    if override and os.access(override, os.X_OK):
        return override
    search_path = ":".join(BIN_PATHS + [os.environ.get("PATH", "")])
    found = shutil.which(name, path=search_path)
    return found or ""


def sdk_python_path() -> Path:
    override = os.environ.get("BARISTA_AGY_SDK_PYTHON", "").strip()
    if override:
        return Path(override).expanduser()
    return home_dir() / ".local" / "share" / "barista" / "agy-sdk-venv" / "bin" / "python"


def has_gemini_api_key() -> bool:
    if os.environ.get("GEMINI_API_KEY", "").strip():
        return True
    zshenv = home_dir() / ".zshenv"
    if zshenv.is_file():
        try:
            text = zshenv.read_text(encoding="utf-8", errors="replace")
            if re.search(r"^\s*(?:export\s+)?GEMINI_API_KEY\s*=\s*\S+", text, re.M):
                return True
        except OSError:
            pass
    return False


def http_json(url: str, timeout: float = 0.35):
    try:
        with urllib.request.urlopen(url, timeout=timeout) as resp:
            return json.loads(resp.read().decode("utf-8", errors="replace"))
    except (OSError, ValueError, urllib.error.URLError):
        return None


def probe_local_servers() -> dict:
    if os.environ.get("BARISTA_DISPATCH_NO_LOCAL_PROBE") == "1":
        return {"reachable": False, "backend": "lmstudio", "models": [], "loaded": [], "detail": "probe skipped"}

    lm_models = []
    lm_loaded = []
    v0 = http_json(f"{LMSTUDIO_URL}/api/v0/models", timeout=0.35)
    if isinstance(v0, dict) and isinstance(v0.get("data"), list):
        for item in v0["data"]:
            if not isinstance(item, dict):
                continue
            mid = str(item.get("id") or "")
            if not mid or "embed" in mid.lower():
                continue
            lm_models.append(mid)
            if item.get("state") == "loaded":
                lm_loaded.append(mid)
    elif isinstance(http_json(f"{LMSTUDIO_URL}/v1/models", timeout=0.35), dict):
        v1 = http_json(f"{LMSTUDIO_URL}/v1/models", timeout=0.35) or {}
        for item in v1.get("data") or []:
            if isinstance(item, dict) and item.get("id") and "embed" not in str(item["id"]).lower():
                lm_models.append(str(item["id"]))

    ol_models = []
    ol_loaded = []
    ps = http_json(f"{OLLAMA_URL}/api/ps", timeout=0.35)
    if isinstance(ps, dict) and isinstance(ps.get("models"), list):
        for item in ps["models"]:
            if isinstance(item, dict) and item.get("name"):
                ol_loaded.append(str(item["name"]))
    tags = http_json(f"{OLLAMA_URL}/api/tags", timeout=0.35)
    if isinstance(tags, dict) and isinstance(tags.get("models"), list):
        for item in tags["models"]:
            if isinstance(item, dict) and item.get("name"):
                ol_models.append(str(item["name"]))

    if lm_models or isinstance(v0, dict):
        backend = "lmstudio"
        models = lm_models
        loaded = lm_loaded
        detail = f"LM Studio · {loaded[0] if loaded else (models[0] if models else 'server online')}"
        return {"reachable": True, "backend": backend, "models": models, "loaded": loaded, "detail": detail}
    if isinstance(tags, dict) or isinstance(ps, dict):
        backend = "ollama"
        models = ol_models
        loaded = ol_loaded
        detail = f"Ollama · {loaded[0] if loaded else (models[0] if models else 'server online')}"
        return {"reachable": True, "backend": backend, "models": models, "loaded": loaded, "detail": detail}
    return {"reachable": False, "backend": "lmstudio", "models": [], "loaded": [], "detail": "Start LM Studio or Ollama"}


def probe_providers() -> list[dict]:
    sdk_ok = sdk_python_path().is_file()
    gemini_key = has_gemini_api_key()
    local_info = probe_local_servers()
    agy_bin = find_bin("agy")
    claude_bin = find_bin("claude")
    codex_bin = find_bin("codex")
    cursor_bin = find_bin("cursor-agent")

    return [
        {
            "id": "agy-sdk",
            "label": "Antigravity SDK",
            "available": bool(sdk_ok and gemini_key),
            "detail": "Ready (Gemini API)" if (sdk_ok and gemini_key) else (
                "Missing GEMINI_API_KEY" if sdk_ok else "Run agy_sdk_runner.py --setup"
            ),
            "kind": "sdk",
        },
        {
            "id": "agy",
            "label": "Antigravity",
            "available": bool(agy_bin),
            "detail": agy_bin or "agy not installed",
            "kind": "cli",
        },
        {
            "id": "claude",
            "label": "Claude",
            "available": bool(claude_bin),
            "detail": claude_bin or "claude not installed",
            "kind": "cli",
        },
        {
            "id": "codex",
            "label": "Codex",
            "available": bool(codex_bin),
            "detail": codex_bin or "codex not installed",
            "kind": "cli",
        },
        {
            "id": "cursor",
            "label": "Cursor",
            "available": bool(cursor_bin),
            "detail": cursor_bin or "cursor-agent not installed",
            "kind": "cli",
        },
        {
            "id": "local",
            "label": "Local AI",
            "available": bool(sdk_ok and local_info["reachable"]),
            "detail": local_info["detail"] if sdk_ok else "Install agy SDK for local tool execution",
            "kind": "local",
            "backend": local_info["backend"],
            "models": local_info["models"],
        },
    ]


def dispatch_order() -> list[str]:
    raw = os.environ.get("BARISTA_DISPATCH_ORDER", "").strip()
    if raw:
        order = [item.strip().lower() for item in raw.split(",") if item.strip()]
        if order:
            return order
    return list(DEFAULT_ORDER)


def resolve_provider(requested: str, providers: list[dict] | None = None) -> tuple[str, dict | None]:
    available_map = {item["id"]: item for item in (providers if providers is not None else probe_providers())}
    req = (requested or "auto").strip().lower()
    if req and req != "auto":
        return req, available_map.get(req)
    for candidate in dispatch_order():
        info = available_map.get(candidate)
        if info and info.get("available"):
            return candidate, info
    return "agy-sdk", available_map.get("agy-sdk")


def validate_run_id(run_id: str) -> str:
    value = (run_id or "").strip()
    if not RUN_ID_RE.match(value):
        raise ValueError(f"Invalid run_id: {run_id!r}")
    return value


def make_run_id(provider: str) -> str:
    stamp = datetime.now().strftime("%Y%m%d-%H%M%S")
    suffix = secrets.token_hex(3)
    slug = re.sub(r"[^a-z0-9]+", "-", provider.lower()).strip("-") or "agent"
    return f"{slug}-{stamp}-{suffix}"


def format_prompt_text(prompt: str, files: list[str] | None = None) -> str:
    text = (prompt or "").strip()
    cleaned = [str(f).strip() for f in (files or []) if str(f).strip()]
    if cleaned:
        listing = "\n".join(f"- {path}" for path in cleaned)
        text = f"{text}\n\nAttached files:\n{listing}".strip()
    return text


def build_command(
    provider: str,
    prompt: str,
    cwd: str,
    run_id: str,
    runs_dir: Path,
    model: str = "",
    mode: str = "interactive",
    files: list[str] | None = None,
    local_backend: str = "lmstudio",
) -> list[str]:
    """Build exact argv list for the selected provider adapter."""
    prov = provider.strip().lower()
    interactive = (mode or "interactive").strip().lower() != "oneshot"
    prompt_file = runs_dir / f"{run_id}.prompt.txt"
    full_prompt = format_prompt_text(prompt, files)

    if prov in ("agy-sdk", "local"):
        runner = str(SCRIPTS_DIR / "agy_sdk_runner.py")
        sdk_py = str(sdk_python_path())
        backend = "gemini" if prov == "agy-sdk" else (local_backend or "lmstudio")
        cmd = [
            sdk_py,
            runner,
            "--backend",
            backend,
            "--cwd",
            cwd,
            "--run-id",
            run_id,
            "--runs-dir",
            str(runs_dir),
            "--prompt-file",
            str(prompt_file),
            "--write",
        ]
        if interactive:
            cmd.append("--interactive")
        if model:
            cmd.extend(["--model", model])
        return cmd

    if prov == "agy":
        binary = find_bin("agy") or "agy"
        cmd = [binary]
        if model:
            cmd.extend(["--model", model])
        cmd.extend(["--prompt-interactive" if interactive else "--print", full_prompt])
        return cmd

    if prov == "claude":
        binary = find_bin("claude") or "claude"
        cmd = [binary]
        if model:
            cmd.extend(["--model", model])
        if not interactive:
            cmd.append("-p")
        cmd.append(full_prompt)
        return cmd

    if prov == "codex":
        binary = find_bin("codex") or "codex"
        cmd = [binary] if interactive else [binary, "exec"]
        if model:
            cmd.extend(["-m", model])
        cmd.append(full_prompt)
        return cmd

    if prov == "cursor":
        binary = find_bin("cursor-agent") or "cursor-agent"
        cmd = [binary]
        if not interactive:
            cmd.append("--print")
        if model:
            cmd.extend(["--model", model])
        cmd.append(full_prompt)
        return cmd

    raise ValueError(f"Unsupported provider: {provider}")


def read_run(run_id: str, runs_dir: Path | None = None) -> dict:
    rid = validate_run_id(run_id)
    path = (runs_dir or runs_root()) / f"{rid}.json"
    if not path.is_file():
        raise FileNotFoundError(f"Run not found: {rid}")
    data = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise ValueError(f"Invalid run record: {rid}")
    return data


def write_run(run_id: str, record: dict, runs_dir: Path | None = None) -> dict:
    rid = validate_run_id(run_id)
    target_dir = runs_dir or runs_root()
    target_dir.mkdir(parents=True, exist_ok=True)
    path = target_dir / f"{rid}.json"
    record["updated_at"] = iso_now()
    tmp = path.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(record, indent=2) + "\n", encoding="utf-8")
    os.replace(tmp, path)
    return record


def tmux_alive(session: str) -> bool:
    tmux = find_bin("tmux")
    if not tmux or not session:
        return False
    res = subprocess.run([tmux, "has-session", "-t", session], capture_output=True, text=True, check=False)
    return res.returncode == 0


def wrapper_shell_script(
    provider: str,
    cwd: str,
    run_id: str,
    runs_dir: Path,
    model: str,
    mode: str,
    files: list[str] | None,
    local_backend: str,
) -> str:
    prompt_file = runs_dir / f"{run_id}.prompt.txt"
    dispatcher = str(Path(__file__).resolve())
    path_prefix = ":".join(BIN_PATHS)

    if provider in ("agy-sdk", "local"):
        cmd = build_command(provider, "", cwd, run_id, runs_dir, model=model, mode=mode, files=files, local_backend=local_backend)
        exec_line = " ".join(shlex.quote(arg) for arg in cmd)
    else:
        cmd = build_command(provider, "__PROMPT_PLACEHOLDER__", cwd, run_id, runs_dir, model=model, mode=mode, files=files, local_backend=local_backend)
        parts = []
        for arg in cmd:
            if arg == "__PROMPT_PLACEHOLDER__":
                parts.append('"$PROMPT_TEXT"')
            else:
                parts.append(shlex.quote(arg))
        exec_line = " ".join(parts)

    lines = [
        "#!/usr/bin/env bash",
        "set -uo pipefail",
        f"export PATH={shlex.quote(path_prefix)}:$PATH",
        'if [ -z "${GEMINI_API_KEY:-}" ] && [ -f "$HOME/.zshenv" ]; then',
        "  set +u",
        '  . "$HOME/.zshenv" >/dev/null 2>&1 || true',
        "  set -u",
        "fi",
        f"cd {shlex.quote(cwd)} || exit 1",
        f"PROMPT_TEXT=\"$(cat {shlex.quote(str(prompt_file))})\"",
        exec_line,
        "rc=$?",
        f"/usr/bin/python3 {shlex.quote(dispatcher)} _finish {shlex.quote(run_id)} \"$rc\" >/dev/null 2>&1 || true",
        'exit "$rc"',
        "",
    ]
    return "\n".join(lines)


def dispatch(
    provider: str,
    prompt: str,
    cwd: str = "",
    title: str = "",
    model: str = "",
    mode: str = "interactive",
    files: list[str] | None = None,
    dry_run: bool = False,
    runs_dir: Path | None = None,
) -> dict:
    clean_prompt = (prompt or "").strip()
    if not clean_prompt:
        raise ValueError("Prompt cannot be empty")
    work_dir = str(Path(cwd or str(home_dir())).expanduser().resolve())
    if not Path(work_dir).is_dir():
        raise FileNotFoundError(f"Working directory does not exist: {work_dir}")

    providers = probe_providers()
    resolved, info = resolve_provider(provider, providers)
    if resolved not in ("agy-sdk", "agy", "claude", "codex", "cursor", "local"):
        raise ValueError(f"Unknown provider: {provider}")

    target_dir = runs_dir or runs_root()
    run_id = make_run_id(resolved)
    tmux_session = f"barista-{run_id}"
    prompt_file = target_dir / f"{run_id}.prompt.txt"
    log_file = target_dir / f"{run_id}.log"
    local_backend = (info or {}).get("backend") or "lmstudio"

    formatted_prompt = format_prompt_text(clean_prompt, files)
    cmd = build_command(
        resolved,
        formatted_prompt,
        work_dir,
        run_id,
        target_dir,
        model=model,
        mode=mode,
        files=files,
        local_backend=local_backend,
    )

    clean_title = (title or "").strip() or (clean_prompt.splitlines()[0][:64])
    app = "agy" if resolved == "agy-sdk" else resolved
    record = {
        "run_id": run_id,
        "provider": resolved,
        "app": app,
        "backend": "gemini" if resolved == "agy-sdk" else (local_backend if resolved == "local" else resolved),
        "model": model,
        "mode": mode or "interactive",
        "title": clean_title,
        "cwd": work_dir,
        "tmux": tmux_session,
        "log_path": str(log_file),
        "prompt_file": str(prompt_file),
        "files": list(files or []),
        "status": "planned" if dry_run else "working",
        "needs": "",
        "started_at": iso_now(),
        "updated_at": iso_now(),
        "command": cmd,
    }

    if dry_run:
        return {"ok": True, "dry_run": True, "run": record}

    target_dir.mkdir(parents=True, exist_ok=True)

    if info and not info.get("available"):
        raise RuntimeError(f"Provider {resolved} is unavailable: {info.get('detail')}")

    tmux = find_bin("tmux")
    if not tmux:
        raise RuntimeError("tmux is required to launch detached remote/interactive runs")

    prompt_file.write_text(formatted_prompt + "\n", encoding="utf-8")
    log_file.write_text(f"=== [{run_id}] {resolved} in {work_dir} ===\n", encoding="utf-8")
    wrapper_path = target_dir / f"{run_id}.sh"
    wrapper_text = wrapper_shell_script(
        resolved, work_dir, run_id, target_dir, model=model, mode=mode or "interactive", files=files, local_backend=local_backend
    )
    wrapper_path.write_text(wrapper_text, encoding="utf-8")
    wrapper_path.chmod(0o700)
    write_run(run_id, record, runs_dir=target_dir)

    res = subprocess.run(
        [tmux, "new-session", "-d", "-s", tmux_session, "-c", work_dir, "/bin/bash", str(wrapper_path)],
        capture_output=True,
        text=True,
        check=False,
    )
    if res.returncode != 0:
        record["status"] = "failed"
        record["error"] = (res.stderr or res.stdout or "tmux new-session failed").strip()
        record["finished_at"] = iso_now()
        write_run(run_id, record, runs_dir=target_dir)
        raise RuntimeError(record["error"])

    if resolved not in ("agy-sdk", "local"):
        pipe_cmd = f"cat >> {shlex.quote(str(log_file))}"
        subprocess.run([tmux, "pipe-pane", "-t", tmux_session, "-o", pipe_cmd], capture_output=True, check=False)

    return {"ok": True, "run": record}


def finish_run(run_id: str, exit_code: int, runs_dir: Path | None = None) -> dict:
    data = read_run(run_id, runs_dir=runs_dir)
    if data.get("status") not in ("stopped",):
        data["status"] = "done" if exit_code == 0 else "failed"
    data["needs"] = ""
    data["exit_code"] = int(exit_code)
    data["finished_at"] = iso_now()
    return write_run(run_id, data, runs_dir=runs_dir)


def list_runs(limit: int = 30, runs_dir: Path | None = None) -> list[dict]:
    root = runs_dir or runs_root()
    if not root.is_dir():
        return []
    files = sorted(
        (p for p in root.iterdir() if p.is_file() and p.suffix == ".json" and not p.name.endswith(".tmp")),
        key=lambda p: p.stat().st_mtime,
        reverse=True,
    )
    out = []
    for path in files[: max(limit * 2, limit)]:
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            continue
        if not isinstance(data, dict) or not data.get("run_id"):
            continue
        status = str(data.get("status") or "")
        tmux_name = str(data.get("tmux") or "")
        if status in ("working", "waiting") and tmux_name:
            alive = tmux_alive(tmux_name)
            data["alive"] = alive
            if not alive:
                # Reconcile dead tmux session if wrapper did not update cleanly.
                started = path.stat().st_mtime
                if time.time() - started > 3:
                    data["status"] = "done"
                    data["needs"] = ""
                    data["finished_at"] = data.get("finished_at") or iso_now()
                    try:
                        write_run(str(data["run_id"]), data, runs_dir=root)
                    except OSError:
                        pass
        else:
            data["alive"] = False
        out.append(data)
        if len(out) >= limit:
            break
    return out


def tail_run(run_id: str, lines: int = 120, runs_dir: Path | None = None) -> dict:
    data = read_run(run_id, runs_dir=runs_dir)
    tmux_name = str(data.get("tmux") or "")
    lines = max(10, min(int(lines), 1000))
    output = ""
    source = "log"
    if tmux_alive(tmux_name):
        tmux = find_bin("tmux")
        res = subprocess.run(
            [tmux, "capture-pane", "-p", "-t", tmux_name, "-S", f"-{lines}"],
            capture_output=True,
            text=True,
            check=False,
        )
        if res.returncode == 0:
            output = res.stdout
            source = "tmux"
    if not output:
        log_path = Path(str(data.get("log_path") or ""))
        if log_path.is_file():
            raw_lines = log_path.read_text(encoding="utf-8", errors="replace").splitlines()
            output = "\n".join(raw_lines[-lines:])
    return {"ok": True, "run_id": data["run_id"], "status": data.get("status"), "source": source, "output": output}


def reply_run(run_id: str, message: str, runs_dir: Path | None = None) -> dict:
    text = (message or "").strip()
    if not text:
        raise ValueError("Reply message cannot be empty")
    data = read_run(run_id, runs_dir=runs_dir)
    tmux_name = str(data.get("tmux") or "")
    tmux = find_bin("tmux")
    if not tmux or not tmux_alive(tmux_name):
        raise RuntimeError(f"Run {run_id} is no longer running in tmux")
    one_line = " ".join(text.splitlines())
    res1 = subprocess.run([tmux, "send-keys", "-t", tmux_name, "-l", "--", one_line], capture_output=True, text=True, check=False)
    res2 = subprocess.run([tmux, "send-keys", "-t", tmux_name, "Enter"], capture_output=True, text=True, check=False)
    if res1.returncode != 0 or res2.returncode != 0:
        raise RuntimeError((res1.stderr or res2.stderr or "tmux send-keys failed").strip())
    replies = list(data.get("replies") or [])
    replies.append({"time": iso_now(), "message": one_line})
    data["replies"] = replies[-20:]
    data["status"] = "working"
    data["needs"] = ""
    write_run(run_id, data, runs_dir=runs_dir)
    return {"ok": True, "run": data}


def stop_run(run_id: str, runs_dir: Path | None = None) -> dict:
    data = read_run(run_id, runs_dir=runs_dir)
    tmux_name = str(data.get("tmux") or "")
    tmux = find_bin("tmux")
    if tmux and tmux_alive(tmux_name):
        subprocess.run([tmux, "send-keys", "-t", tmux_name, "C-c"], capture_output=True, check=False)
        time.sleep(0.3)
        if tmux_alive(tmux_name):
            subprocess.run([tmux, "kill-session", "-t", tmux_name], capture_output=True, check=False)
    data["status"] = "stopped"
    data["needs"] = ""
    data["finished_at"] = iso_now()
    write_run(run_id, data, runs_dir=runs_dir)
    return {"ok": True, "run": data}


def handoff_run(
    run_id: str,
    to_provider: str,
    note: str = "",
    model: str = "",
    mode: str = "interactive",
    dry_run: bool = False,
    runs_dir: Path | None = None,
) -> dict:
    source = read_run(run_id, runs_dir=runs_dir)
    cwd = str(source.get("cwd") or str(home_dir()))
    tail = tail_run(run_id, lines=80, runs_dir=runs_dir).get("output") or ""
    git_status = ""
    if Path(cwd).is_dir() and (Path(cwd) / ".git").exists():
        res = subprocess.run(["git", "-C", cwd, "status", "--short"], capture_output=True, text=True, timeout=3, check=False)
        if res.returncode == 0:
            git_status = res.stdout.strip()

    target_slug = re.sub(r"[^a-z0-9-]+", "-", to_provider.lower()).strip("-") or "agent"
    h_dir = handoffs_dir(cwd)
    h_dir.mkdir(parents=True, exist_ok=True)
    h_file = h_dir / f"handoff-{source['run_id']}-to-{target_slug}.md"
    parts = [
        "---",
        f"created_at: {iso_now()}",
        f"from_run: {source['run_id']}",
        f"from_provider: {source.get('provider', '')}",
        f"to_provider: {to_provider}",
        f"cwd: {cwd}",
        "status: open",
        "---",
        f"# Handoff: {source.get('title') or source['run_id']}",
        "",
    ]
    if note.strip():
        parts.extend(["## Operator Note", "", note.strip(), ""])
    if git_status:
        parts.extend(["## Working Tree (`git status --short`)", "", "```", git_status, "```", ""])
    if tail.strip():
        parts.extend(["## Recent Output", "", "```", "\n".join(tail.splitlines()[-60:]), "```", ""])
    h_file.write_text("\n".join(parts) + "\n", encoding="utf-8")

    next_prompt = (
        f"Continue this task handed off from {source.get('provider')} run `{source['run_id']}`.\n"
        f"Read the handoff document first: {h_file}\n"
        + (f"\nPriority note: {note.strip()}" if note.strip() else "")
    )
    result = dispatch(
        provider=to_provider,
        prompt=next_prompt,
        cwd=cwd,
        title=f"Handoff: {source.get('title') or source['run_id']}",
        model=model,
        mode=mode,
        files=[str(h_file)],
        dry_run=dry_run,
        runs_dir=runs_dir,
    )
    result["handoff_path"] = str(h_file)
    return result


def decide_approval(request_id: str, decision: str, because: str) -> dict:
    rid = (request_id or "").strip()
    if not REQUEST_ID_RE.match(rid):
        raise ValueError(f"Invalid approval request_id: {request_id!r}")
    verb = (decision or "").strip().lower()
    if verb not in ("approve", "reject"):
        raise ValueError(f"Invalid decision: {decision!r}")
    rationale = (because or "").strip()
    if not rationale:
        raise ValueError("Rationale (--because) is required for approval decisions")

    afs = find_bin("afs")
    if not afs:
        raise RuntimeError("afs CLI not found")
    cmd = [afs, "approvals", verb, "--request-id", rid, "--because", rationale]
    db_override = os.environ.get("BARISTA_APPROVALS_DB") or os.environ.get("AFS_AGENT_APPROVALS_DB") or ""
    if db_override.strip():
        cmd = [afs, "approvals", verb, "--approvals-file", db_override.strip(), "--request-id", rid, "--because", rationale]
    res = subprocess.run(cmd, capture_output=True, text=True, timeout=15, check=False)
    if res.returncode != 0:
        raise RuntimeError((res.stderr or res.stdout or f"afs approvals {verb} failed").strip())
    return {"ok": True, "request_id": rid, "decision": verb, "output": res.stdout.strip()}


def list_projects() -> list[dict]:
    seen = {}
    home = home_dir()

    def add(path_str: str, name: str = "", source: str = ""):
        if not path_str:
            return
        try:
            resolved = Path(os.path.expanduser(path_str)).resolve()
        except OSError:
            return
        if not resolved.is_dir():
            return
        key = str(resolved)
        if key not in seen:
            seen[key] = {"name": name or resolved.name, "path": key, "source": source}

    dock_cfg = home / ".config" / "barista" / "dock.json"
    if dock_cfg.is_file():
        try:
            cfg = json.loads(dock_cfg.read_text(encoding="utf-8"))
            def walk_items(items):
                for item in items or []:
                    if not isinstance(item, dict):
                        continue
                    if item.get("kind") == "folder" and item.get("path"):
                        add(str(item["path"]), str(item.get("title") or ""), "dock")
                    if item.get("items"):
                        walk_items(item["items"])
            walk_items(cfg.get("pinned"))
            walk_items(cfg.get("others"))
        except (OSError, ValueError):
            pass

    src_root = Path(os.environ.get("BARISTA_HUB_SRC", "").strip() or (home / "src")).expanduser()
    if src_root.is_dir():
        try:
            for child in sorted(src_root.iterdir()):
                if not child.is_dir() or child.name.startswith("."):
                    continue
                if (child / ".git").exists() or (child / ".context").exists():
                    add(str(child), f"{child.name}", "src")
                    continue
                for grand in sorted(child.iterdir()):
                    if grand.is_dir() and not grand.name.startswith("."):
                        if (grand / ".git").exists() or (grand / ".context").exists():
                            add(str(grand), f"{child.name}/{grand.name}", "src")
        except OSError:
            pass

    return list(seen.values())


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Provider-agnostic agent dispatcher for Barista Hub.")
    sub = parser.add_subparsers(dest="cmd", required=True)

    sub.add_parser("providers")
    sub.add_parser("projects")

    p_runs = sub.add_parser("runs")
    p_runs.add_argument("--limit", type=int, default=30)

    p_disp = sub.add_parser("dispatch")
    p_disp.add_argument("--provider", default="auto")
    p_disp.add_argument("--prompt", required=True)
    p_disp.add_argument("--cwd", default="")
    p_disp.add_argument("--title", default="")
    p_disp.add_argument("--model", default="")
    p_disp.add_argument("--mode", choices=["interactive", "oneshot"], default="interactive")
    p_disp.add_argument("--files", default="")
    p_disp.add_argument("--dry-run", action="store_true")

    p_tail = sub.add_parser("tail")
    p_tail.add_argument("run_id")
    p_tail.add_argument("--lines", type=int, default=120)

    p_reply = sub.add_parser("reply")
    p_reply.add_argument("run_id")
    p_reply.add_argument("--message", required=True)

    p_stop = sub.add_parser("stop")
    p_stop.add_argument("run_id")

    p_handoff = sub.add_parser("handoff")
    p_handoff.add_argument("run_id")
    p_handoff.add_argument("--to", required=True)
    p_handoff.add_argument("--note", default="")
    p_handoff.add_argument("--model", default="")
    p_handoff.add_argument("--mode", choices=["interactive", "oneshot"], default="interactive")
    p_handoff.add_argument("--dry-run", action="store_true")

    for verb in ("approve", "reject"):
        p_dec = sub.add_parser(verb)
        p_dec.add_argument("request_id")
        p_dec.add_argument("--because", required=True)

    p_fin = sub.add_parser("_finish")
    p_fin.add_argument("run_id")
    p_fin.add_argument("exit_code", type=int)

    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(sys.argv[1:] if argv is None else argv)
    try:
        if args.cmd == "providers":
            payload = {"ok": True, "providers": probe_providers()}
        elif args.cmd == "projects":
            payload = {"ok": True, "projects": list_projects()}
        elif args.cmd == "runs":
            payload = {"ok": True, "runs": list_runs(limit=args.limit)}
        elif args.cmd == "dispatch":
            files = [f.strip() for f in args.files.split(",") if f.strip()] if args.files else None
            payload = dispatch(
                provider=args.provider,
                prompt=args.prompt,
                cwd=args.cwd,
                title=args.title,
                model=args.model,
                mode=args.mode,
                files=files,
                dry_run=args.dry_run,
            )
        elif args.cmd == "tail":
            payload = tail_run(args.run_id, lines=args.lines)
        elif args.cmd == "reply":
            payload = reply_run(args.run_id, args.message)
        elif args.cmd == "stop":
            payload = stop_run(args.run_id)
        elif args.cmd == "handoff":
            payload = handoff_run(
                args.run_id,
                to_provider=args.to,
                note=args.note,
                model=args.model,
                mode=args.mode,
                dry_run=args.dry_run,
            )
        elif args.cmd in ("approve", "reject"):
            payload = decide_approval(args.request_id, args.cmd, args.because)
        elif args.cmd == "_finish":
            payload = {"ok": True, "run": finish_run(args.run_id, args.exit_code)}
        else:
            payload = {"ok": False, "error": f"Unknown command: {args.cmd}"}
        json.dump(payload, sys.stdout, indent=2)
        sys.stdout.write("\n")
        return 0
    except Exception as exc:
        json.dump({"ok": False, "error": str(exc)}, sys.stdout, indent=2)
        sys.stdout.write("\n")
        return 1


if __name__ == "__main__":
    sys.exit(main())
