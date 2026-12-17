#!/usr/bin/env python3
"""Antigravity SDK runner for Barista Agent Hub (cloud Gemini or local OpenAI/LiteRT)."""

from __future__ import annotations

import argparse
import asyncio
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import urllib.error
import urllib.request

SCRIPTS_DIR = Path(__file__).resolve().parent
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

import barista_gemini_auth


DEFAULT_VENV = Path(
    os.environ.get("BARISTA_AGY_SDK_VENV")
    or (Path.home() / ".local" / "share" / "barista" / "agy-sdk-venv")
).expanduser()
DEFAULT_RUNS_DIR = Path(
    os.environ.get("BARISTA_HUB_RUNS_DIR")
    or (Path.home() / ".local" / "state" / "barista" / "hub" / "runs")
).expanduser()
LMSTUDIO_BASE = os.environ.get("BARISTA_LMSTUDIO_URL", "http://127.0.0.1:1234").rstrip("/")
OLLAMA_BASE = os.environ.get("BARISTA_OLLAMA_URL", "http://127.0.0.1:11434").rstrip("/")


def iso_now() -> str:
    return datetime.now(timezone.utc).astimezone().isoformat(timespec="seconds")


def http_json(url: str, timeout: float = 0.5):
    try:
        with urllib.request.urlopen(url, timeout=timeout) as resp:
            return json.loads(resp.read().decode("utf-8", errors="replace"))
    except (OSError, ValueError, urllib.error.URLError):
        return None


def probe_local_models() -> dict:
    """Return loaded/available models from LM Studio and Ollama without blocking."""
    lm_models = []
    lm_loaded = []
    # LM Studio exposes /api/v0/models (with state=loaded) and /v1/models.
    v0 = http_json(f"{LMSTUDIO_BASE}/api/v0/models", timeout=0.4)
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
    else:
        v1 = http_json(f"{LMSTUDIO_BASE}/v1/models", timeout=0.4)
        if isinstance(v1, dict) and isinstance(v1.get("data"), list):
            for item in v1["data"]:
                if not isinstance(item, dict):
                    continue
                mid = str(item.get("id") or "")
                if mid and "embed" not in mid.lower():
                    lm_models.append(mid)

    ollama_loaded = []
    ollama_models = []
    ps = http_json(f"{OLLAMA_BASE}/api/ps", timeout=0.4)
    if isinstance(ps, dict) and isinstance(ps.get("models"), list):
        for item in ps["models"]:
            if isinstance(item, dict) and item.get("name"):
                ollama_loaded.append(str(item["name"]))
    tags = http_json(f"{OLLAMA_BASE}/api/tags", timeout=0.4)
    if isinstance(tags, dict) and isinstance(tags.get("models"), list):
        for item in tags["models"]:
            if isinstance(item, dict) and item.get("name"):
                ollama_models.append(str(item["name"]))

    return {
        "lmstudio": {
            "reachable": bool(lm_models or isinstance(v0, dict)),
            "loaded": lm_loaded,
            "models": lm_models,
        },
        "ollama": {
            "reachable": isinstance(tags, dict) or isinstance(ps, dict),
            "loaded": ollama_loaded,
            "models": ollama_models,
        },
    }


def pick_local_model(backend: str, probe: dict, explicit: str = "") -> str:
    if explicit:
        return explicit
    info = probe.get(backend) or {}
    loaded = info.get("loaded") or []
    if loaded:
        return str(loaded[0])
    models = [m for m in (info.get("models") or []) if m != "ollama"]
    if models:
        return str(models[0])
    models_all = info.get("models") or []
    return str(models_all[0]) if models_all else ""


def venv_python_path(venv: Path = DEFAULT_VENV) -> Path:
    return venv / "bin" / "python"


def find_modern_python() -> str:
    candidates = [
        "/opt/homebrew/opt/python@3.13/bin/python3.13",
        "/opt/homebrew/opt/python@3.14/bin/python3.14",
        "/opt/homebrew/opt/python@3.11/bin/python3.11",
        shutil.which("python3.13"),
        shutil.which("python3.14"),
        shutil.which("python3"),
    ]
    for candidate in candidates:
        if not candidate or not os.path.exists(candidate):
            continue
        try:
            out = subprocess.check_output(
                [candidate, "-c", "import sys; print(sys.version_info >= (3, 10))"],
                text=True,
                timeout=3,
            ).strip()
            if out == "True":
                return candidate
        except (OSError, subprocess.SubprocessError):
            continue
    return ""


def setup_venv(venv: Path = DEFAULT_VENV) -> int:
    py = find_modern_python()
    if not py:
        print(json.dumps({"ok": False, "error": "Python 3.10+ not found; install python@3.13 with Homebrew."}))
        return 1
    venv.parent.mkdir(parents=True, exist_ok=True)
    if not venv_python_path(venv).exists():
        subprocess.run([py, "-m", "venv", str(venv)], check=True)
    vpy = str(venv_python_path(venv))
    subprocess.run([vpy, "-m", "pip", "install", "--upgrade", "pip", "google-antigravity"], check=True)
    print(json.dumps({"ok": True, "venv": str(venv), "python": vpy}))
    return 0


def check_environment() -> dict:
    sdk_installed = False
    sdk_version = ""
    import_error = ""
    try:
        import google.antigravity as ga  # type: ignore
        sdk_installed = True
        sdk_version = str(getattr(ga, "__version__", "") or "")
    except Exception as exc:
        import_error = str(exc)

    vpy = venv_python_path(DEFAULT_VENV)
    if not sdk_installed and vpy.exists() and Path(sys.executable).resolve() != vpy.resolve():
        try:
            out = subprocess.check_output(
                [str(vpy), "-c", "import google.antigravity as ga; print(getattr(ga, '__version__', 'installed'))"],
                text=True,
                stderr=subprocess.STDOUT,
                timeout=5,
            ).strip()
            sdk_installed = True
            sdk_version = out
            import_error = ""
        except (OSError, subprocess.SubprocessError) as exc:
            import_error = str(exc)

    local = probe_local_models()
    return {
        "sdk_installed": sdk_installed,
        "sdk_version": sdk_version,
        "venv_python": str(vpy) if vpy.exists() else "",
        "gemini_api_key": barista_gemini_auth.available(),
        "local": local,
        "error": import_error,
    }


def write_state(state_path: Path, updates: dict) -> dict:
    state_path.parent.mkdir(parents=True, exist_ok=True)
    data = {}
    if state_path.is_file():
        try:
            loaded = json.loads(state_path.read_text(encoding="utf-8"))
            if isinstance(loaded, dict):
                data = loaded
        except (OSError, ValueError):
            data = {}
    data.update(updates)
    data["updated_at"] = iso_now()
    tmp = state_path.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
    os.replace(tmp, state_path)
    return data


def usage_dict(usage) -> dict:
    if usage is None:
        return {}
    prompt = int(getattr(usage, "prompt_token_count", None) or 0)
    candidates = int(getattr(usage, "candidates_token_count", None) or 0)
    thoughts = int(getattr(usage, "thoughts_token_count", None) or 0)
    cached = int(getattr(usage, "cached_content_token_count", None) or 0)
    total = int(getattr(usage, "total_token_count", None) or (prompt + candidates + thoughts))
    return {
        "prompt_token_count": prompt,
        "candidates_token_count": candidates,
        "thoughts_token_count": thoughts,
        "cached_content_token_count": cached,
        "total_token_count": total,
    }


def load_prompt(args: argparse.Namespace) -> str:
    base = ""
    if args.prompt_file:
        base = Path(args.prompt_file).read_text(encoding="utf-8").strip()
    elif args.prompt:
        base = args.prompt.strip()
    elif not sys.stdin.isatty():
        base = sys.stdin.read().strip()
    if args.files:
        paths = [p.strip() for p in args.files.split(",") if p.strip()]
        if paths:
            listing = "\n".join(f"- {p}" for p in paths)
            base = f"{base}\n\nAttached files:\n{listing}".strip()
    return base


async def run_agent(args: argparse.Namespace) -> int:
    try:
        from google.antigravity import (  # type: ignore
            Agent,
            CapabilitiesConfig,
            LiteRTAgentConfig,
            LocalAgentConfig,
            LocalOpenAIAgentConfig,
            types,
        )
        from google.antigravity.hooks import hooks, policy  # type: ignore
    except ImportError as exc:
        print(f"google-antigravity SDK is not installed: {exc}", file=sys.stderr)
        return 2

    cwd = str(Path(args.cwd).expanduser().resolve())
    runs_dir = Path(args.runs_dir).expanduser()
    state_path = runs_dir / f"{args.run_id}.json"
    log_path = runs_dir / f"{args.run_id}.log"
    runs_dir.mkdir(parents=True, exist_ok=True)
    initial_prompt = load_prompt(args)
    if not initial_prompt and not args.interactive:
        print("No prompt provided.", file=sys.stderr)
        return 2

    local_probe = probe_local_models() if args.backend in ("lmstudio", "ollama") else {}
    resolved_model = args.model
    if args.backend in ("lmstudio", "ollama"):
        resolved_model = pick_local_model(args.backend, local_probe, args.model)
        if not resolved_model:
            msg = f"No model found on {args.backend}. Load a model in {args.backend} first."
            write_state(state_path, {"status": "failed", "error": msg, "finished_at": iso_now()})
            print(msg, file=sys.stderr)
            return 1

    def log_line(text: str, append_newline: bool = True) -> None:
        chunk = text + ("\n" if append_newline and not text.endswith("\n") else "")
        sys.stdout.write(chunk)
        sys.stdout.flush()
        with log_path.open("a", encoding="utf-8") as handle:
            handle.write(chunk)

    @hooks.post_tool_call
    async def track_tool(data):
        name = getattr(data, "name", None) or getattr(data, "tool_name", None) or str(data)[:60]
        write_state(state_path, {"last_tool": str(name)})

    caps = CapabilitiesConfig() if args.write else None
    policies = [policy.allow_all()] if args.write else None

    paid_keychain = args.backend == "gemini" and barista_gemini_auth.uses_keychain()
    if args.backend != "gemini" or paid_keychain:
        os.environ.pop("GEMINI_API_KEY", None)
        os.environ.pop("GOOGLE_API_KEY", None)

    if args.backend == "gemini":
        try:
            key = barista_gemini_auth.sdk_key()
            config = LocalAgentConfig(
                api_key=key,
                vertex=False if paid_keychain else None,
                model=resolved_model or None,
                workspaces=[cwd],
                capabilities=caps,
                policies=policies,
                hooks=[track_tool],
            )
        except (RuntimeError, ValueError) as exc:
            error = f"Gemini configuration failed ({type(exc).__name__}). Check the selected credential."
            write_state(state_path, {"status": "failed", "error": error, "exit_code": 1})
            print(error, file=sys.stderr)
            return 1
    elif args.backend == "lmstudio":
        config = LocalOpenAIAgentConfig(
            model=resolved_model,
            base_url=f"{LMSTUDIO_BASE}/v1",
            workspaces=[cwd],
            capabilities=caps,
            policies=policies,
            hooks=[track_tool],
        ).lightweight()
    elif args.backend == "ollama":
        config = LocalOpenAIAgentConfig(
            model=resolved_model,
            base_url=f"{OLLAMA_BASE}/v1",
            workspaces=[cwd],
            capabilities=caps,
            policies=policies,
            hooks=[track_tool],
        ).lightweight()
    elif args.backend == "litert":
        if not args.model_path:
            print("--model-path is required for litert backend", file=sys.stderr)
            return 2
        config = LiteRTAgentConfig(
            model_path=os.path.expanduser(args.model_path),
            workspaces=[cwd],
            capabilities=caps,
            policies=policies,
            hooks=[track_tool],
        )
    else:
        print(f"Unsupported backend: {args.backend}", file=sys.stderr)
        return 2

    write_state(
        state_path,
        {
            "run_id": args.run_id,
            "provider": "agy-sdk" if args.backend in ("gemini", "litert") else "local",
            "backend": args.backend,
            "model": resolved_model or "gemini-3.8-flash",
            "cwd": cwd,
            "status": "working",
            "needs": "",
        },
    )

    interrupted = False

    def handle_sig(_signum, _frame):
        nonlocal interrupted
        interrupted = True
        raise KeyboardInterrupt()

    signal.signal(signal.SIGTERM, handle_sig)

    log_line(f"=== [{args.run_id}] agy-sdk ({args.backend}" + (f" · {resolved_model}" if resolved_model else "") + f") in {cwd} ===")

    exit_code = 0
    try:
        async with Agent(config=config) as agent:
            prompt = initial_prompt
            turn = 0
            while True:
                if prompt:
                    turn += 1
                    write_state(state_path, {"status": "working", "needs": ""})
                    log_line(f"\n[turn {turn}] > {prompt}")
                    response = await agent.chat(prompt)
                    tool_type = getattr(types, "ToolCall", None)
                    async for chunk in response.chunks:
                        if tool_type is not None and isinstance(chunk, tool_type):
                            log_line(f"\n[tool] {chunk.name}")
                            write_state(state_path, {"last_tool": str(chunk.name)})
                        elif hasattr(chunk, "text") and chunk.text:
                            cname = chunk.__class__.__name__.lower()
                            if "thought" in cname:
                                continue
                            log_line(chunk.text, append_newline=False)
                    log_line("", append_newline=True)
                    usage = usage_dict(getattr(agent.conversation, "total_usage", None))
                    write_state(state_path, {"usage": usage})
                if not args.interactive:
                    break
                write_state(
                    state_path,
                    {"status": "waiting", "needs": "Ready for follow-up prompt (/exit to finish)"},
                )
                log_line("\n[waiting] Send reply in Hub or type here (/exit to stop)> ", append_newline=False)
                line = await asyncio.get_event_loop().run_in_executor(None, sys.stdin.readline)
                if not line:
                    break
                prompt = line.strip()
                if prompt.lower() in ("/exit", "/quit", "exit", "quit"):
                    break
            final_usage = usage_dict(getattr(agent.conversation, "total_usage", None))
            write_state(
                state_path,
                {
                    "status": "stopped" if interrupted else "done",
                    "needs": "",
                    "usage": final_usage,
                    "finished_at": iso_now(),
                    "exit_code": 0,
                },
            )
    except KeyboardInterrupt:
        write_state(
            state_path,
            {"status": "stopped", "needs": "", "finished_at": iso_now(), "exit_code": 130},
        )
        exit_code = 130
    except Exception as exc:
        error = f"Gemini request failed ({type(exc).__name__})" if paid_keychain else str(exc)
        log_line(f"\n[error] {error}")
        write_state(
            state_path,
            {"status": "failed", "needs": "", "error": error, "finished_at": iso_now(), "exit_code": 1},
        )
        exit_code = 1
    return exit_code


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Run a Barista task via Google Antigravity SDK.")
    parser.add_argument("--setup", action="store_true", help="Create SDK venv and install google-antigravity")
    parser.add_argument("--check", action="store_true", help="Print JSON diagnostics for SDK + local models")
    parser.add_argument("--backend", choices=["gemini", "lmstudio", "ollama", "litert"], default="gemini")
    parser.add_argument("--cwd", default=os.getcwd())
    parser.add_argument("--run-id", default=datetime.now().strftime("sdk-%Y%m%d-%H%M%S"))
    parser.add_argument("--runs-dir", default=str(DEFAULT_RUNS_DIR))
    parser.add_argument("--prompt", default="")
    parser.add_argument("--prompt-file", default="")
    parser.add_argument("--files", default="", help="Comma-separated file paths to attach")
    parser.add_argument("--model", default="")
    parser.add_argument("--model-path", default="", help="Path to .litertlm model for litert backend")
    parser.add_argument("--title", default="")
    parser.add_argument("--write", action="store_true", help="Enable write tools and allow_all policy")
    parser.add_argument("--interactive", action="store_true", help="Stay alive waiting on stdin for follow-ups")
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(sys.argv[1:] if argv is None else argv)
    if args.setup:
        return setup_venv()
    if args.check:
        print(json.dumps(check_environment(), indent=2))
        return 0
    return asyncio.run(run_agent(args))


if __name__ == "__main__":
    sys.exit(main())
