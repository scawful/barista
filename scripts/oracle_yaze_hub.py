#!/usr/bin/env python3
"""Oracle yaze hub: the one sketchybar entry for Oracle design review and editing.

Commands:
  oracle_yaze_hub.py count [--long]  print "<n> pending" for the bar popup row
  oracle_yaze_hub.py index [--open]
                                  write the pending-proposals page and open it
  oracle_yaze_hub.py open-yaze [pinned|daily]
                                  open the real Oracle project (launcher default: Daily);
                                  focuses the editor already holding the ROM lock
  oracle_yaze_hub.py open-yaze-dev  open the real Oracle project in Yaze Dev
  oracle_yaze_hub.py open-path PATH...
                                  open .yazeproj bundles (Finder double-click via Open Oracle.app)
  oracle_yaze_hub.py lock-label     print the project-ROM editor-lock state

Sources for "pending design proposals" (read-only):
  1. Review dashboard (127.0.0.1:55250) media.json: review_queue items with no
     comment and not superseded.
  2. ~/src/hobby/oracle-of-secrets-scratch/design-proposals/<dir>: folders with a
     board PNG and no `landed` marker or RESULT.md.
  3. Claude side-session notes: *board*.md files from the last 3 days.
The page is written to oracle-of-secrets-scratch/proposals-index/index.html.
"""
from __future__ import annotations

import html
import json
import os
import subprocess
import sys
import time
from pathlib import Path

HOME = Path.home()


def _binding(key: str, default: str) -> str:
    """Read one value from ~/.config/barista/oracle.json, the Zelda menu source."""
    path = Path(os.environ.get("BARISTA_ORACLE_BINDING", HOME / ".config/barista/oracle.json"))
    try:
        value = json.loads(path.read_text()).get(key)
    except (OSError, ValueError):
        value = None
    return os.path.expanduser(value) if isinstance(value, str) and value else default


DASHBOARD_URL = _binding("review_url", "http://127.0.0.1:55250/")
DASHBOARD_DIR = HOME / ".codex/visualizations/2026/11/05/01a1ac8e-2f9e-7430-91df-76830933b1bf/oracle-progress-review"
PROPOSALS = HOME / "src/hobby/oracle-of-secrets-scratch/design-proposals"
SIDE_NOTES = HOME / "Library/Application Support/Claude/side-session-notes"
INDEX = HOME / "src/hobby/oracle-of-secrets-scratch/proposals-index/index.html"
PROJECT = Path(_binding("project", str(HOME / "Zelda/Projects/Oracle-of-Secrets/Oracle-of-Secrets.yazeproj")))
LAUNCHER = Path(_binding("project_launcher", str(HOME / "Zelda/Projects/Oracle-of-Secrets/Open Oracle.command")))
DEV_LAUNCHER = Path(_binding("dev_launcher", str(HOME / "Zelda/Projects/Oracle-of-Secrets/Open Oracle (Development).command")))
LOCK_TOOL = HOME / "src/hobby/oracle-of-secrets/Scripts/Agents/project_rom_lock.py"
LOG = HOME / "Library/Logs/sketchybar-barista/oracle-yaze-hub.log"
SIDE_NOTE_DAYS = 3


def dashboard_pending() -> list[dict]:
    try:
        media = json.loads((DASHBOARD_DIR / "media.json").read_text())
        comments = json.loads((DASHBOARD_DIR / "data/feedback.json").read_text()).get("comments", [])
    except (OSError, ValueError):
        return []
    commented = {c.get("media_id") for c in comments}
    superseded: set[str] = set()
    for item in media:
        for key in ("supersedes", "supersedes_media_id"):
            value = item.get(key)
            if isinstance(value, str):
                superseded.add(value)
            elif isinstance(value, list):
                superseded.update(v for v in value if isinstance(v, str))
    rows = [m for m in media
            if m.get("review_queue") is True and m.get("id") not in commented and m.get("id") not in superseded]
    rows.sort(key=lambda m: m.get("published_at") or "", reverse=True)
    return rows


def newest_board_png(folder: Path) -> Path | None:
    pngs = [p for p in folder.rglob("*.png") if "board" in str(p.relative_to(folder)).lower()]
    if not pngs:
        return None
    return max(pngs, key=lambda p: p.stat().st_mtime)


def proposal_folders() -> tuple[list[dict], list[dict]]:
    pending, settled = [], []
    if not PROPOSALS.is_dir():
        return pending, settled
    for folder in PROPOSALS.iterdir():
        if not folder.is_dir():
            continue
        board = newest_board_png(folder)
        if board is None:
            continue
        note = next((folder / n for n in ("BOARD.md", "NOTES.md", "README.md") if (folder / n).is_file()), None)
        row = {"name": folder.name, "path": folder, "board": board, "note": note,
               "mtime": max(board.stat().st_mtime, folder.stat().st_mtime)}
        done = (folder / "landed").exists() or (folder / "RESULT.md").exists()
        (settled if done else pending).append(row)
    for rows in (pending, settled):
        rows.sort(key=lambda r: r["mtime"], reverse=True)
    return pending, settled


def side_boards() -> list[Path]:
    if not SIDE_NOTES.is_dir():
        return []
    cutoff = time.time() - SIDE_NOTE_DAYS * 86400
    rows = [p for p in SIDE_NOTES.glob("*/*.md") if "board" in p.name.lower() and p.stat().st_mtime >= cutoff]
    return sorted(rows, key=lambda p: p.stat().st_mtime, reverse=True)


def counts() -> tuple[int, int, int]:
    return len(dashboard_pending()), len(proposal_folders()[0]), len(side_boards())


def file_url(path: Path) -> str:
    return "file://" + html.escape(str(path).replace(" ", "%20"))


def stamp(ts: float) -> str:
    return time.strftime("%b %d %H:%M", time.localtime(ts))


def write_index() -> Path:
    dash = dashboard_pending()
    pending, settled = proposal_folders()
    sides = side_boards()
    e = html.escape
    parts = [f"""<!doctype html><html><head><meta charset="utf-8"><title>Oracle proposals</title>
<style>
:root{{--bg:#1e1e2e;--fg:#cdd6f4;--muted:#a6adc8;--card:#313244;--acc:#f9e2af}}
body{{background:var(--bg);color:var(--fg);font:14px -apple-system,system-ui,sans-serif;margin:0;padding:16px 24px}}
h1{{font-size:20px}} h2{{font-size:16px;color:var(--acc);margin-top:28px}}
a{{color:#89b4fa}} .grid{{display:grid;grid-template-columns:repeat(auto-fill,minmax(260px,1fr));gap:12px}}
.card{{background:var(--card);border-radius:8px;padding:8px}} .card img{{width:100%;border-radius:4px;background:#000}}
.t{{font-weight:600;margin:6px 0 2px}} .m{{color:var(--muted);font-size:12px}}
details summary{{cursor:pointer;color:var(--muted)}}
</style></head><body>
<h1>Oracle pending proposals — {e(time.strftime('%Y-%m-%d %H:%M'))}</h1>
<p class="m">Dashboard {len(dash)} · design-proposals {len(pending)} · session boards {len(sides)}.
Comment on dashboard items at <a href="{DASHBOARD_URL}">{DASHBOARD_URL}</a>.</p>
<h2>Review dashboard queue ({len(dash)})</h2><div class="grid">"""]
    for m in dash:
        img = Path(m.get("path", ""))
        thumb = f'<img loading="lazy" src="{file_url(img)}">' if m.get("type", "image") != "video" and img.is_file() else ""
        parts.append(f'<div class="card"><a href="{DASHBOARD_URL}">{thumb}</a><div class="t">{e(m.get("title",""))}</div>'
                     f'<div class="m">{e(m.get("subject") or m.get("item_id",""))} · {e((m.get("published_at") or "")[:16])}</div></div>')
    parts.append(f'</div><h2>design-proposals folders ({len(pending)})</h2><div class="grid">')

    def folder_card(r: dict) -> str:
        note = f' · <a href="{file_url(r["note"])}">{e(r["note"].name)}</a>' if r["note"] else ""
        return (f'<div class="card"><a href="{file_url(r["board"])}"><img loading="lazy" src="{file_url(r["board"])}"></a>'
                f'<div class="t">{e(r["name"])}</div><div class="m">{stamp(r["mtime"])} · '
                f'<a href="{file_url(r["path"])}">folder</a>{note}</div></div>')

    parts += [folder_card(r) for r in pending]
    parts.append(f'</div><h2>Session boards, last {SIDE_NOTE_DAYS} days ({len(sides)})</h2><ul>')
    parts += [f'<li><a href="{file_url(p)}">{e(p.name)}</a> <span class="m">{stamp(p.stat().st_mtime)}</span></li>' for p in sides]
    parts.append(f'</ul><details><summary>Settled folders ({len(settled)}: landed or RESULT.md)</summary><div class="grid">')
    parts += [folder_card(r) for r in settled]
    parts.append("</div></details></body></html>")
    INDEX.parent.mkdir(parents=True, exist_ok=True)
    INDEX.write_text("".join(parts), encoding="utf-8")
    return INDEX


def lock_state() -> tuple[str, int]:
    """Return (label, exit code of `project_rom_lock.py status`); code -1 = no lock tool."""
    if not LOCK_TOOL.is_file():
        return "ROM lock: not installed", -1
    result = subprocess.run([sys.executable, str(LOCK_TOOL), "status", "--short"],
                            capture_output=True, text=True, timeout=10)
    return (result.stdout.strip() or result.stderr.strip() or "ROM lock: unknown"), result.returncode


LOCK_FILE = Path(os.environ.get("OOS_ROM_LOCK", str(PROJECT.parent / ".rom-editor.lock"))).expanduser()

# Runs the launcher, then posts a notification when it exits non-zero, so a
# failed dock/bar click is visible instead of only landing in LOG.
NOTIFY_ON_FAILURE = r'''
"$@"
rc=$?
if (( rc != 0 )); then
  msg=$(/usr/bin/grep -v '^[[:space:]]*$' "$HUB_LOG" 2>/dev/null | /usr/bin/tail -n 1)
  /usr/bin/osascript -e 'on run argv' \
    -e 'display notification (item 1 of argv) with title "Yaze did not open" subtitle (item 2 of argv)' \
    -e 'end run' "${msg:-exit code $rc}" "$HUB_LABEL (exit $rc) - log: $HUB_LOG" >/dev/null 2>&1
fi
exit $rc
'''


def notify(title: str, message: str) -> None:
    subprocess.run(["/usr/bin/osascript", "-e", "on run argv",
                    "-e", "display notification (item 2 of argv) with title (item 1 of argv)",
                    "-e", "end run", title, message], capture_output=True, check=False)


def running_editor_app() -> Path | None:
    """The .app of the live yaze holding the project ROM lock, if any."""
    try:
        pid = int(json.loads(LOCK_FILE.read_text()).get("pid"))
        os.kill(pid, 0)
    except (OSError, ValueError, TypeError):
        return None
    exe = subprocess.run(["/bin/ps", "-o", "comm=", "-p", str(pid)],
                         capture_output=True, text=True, check=False).stdout.strip()
    marker = ".app/Contents/MacOS/"
    return Path(exe.split(marker)[0] + ".app") if marker in exe else None


def open_yaze(launcher: Path = LAUNCHER, editor_mode: str | None = None, label: str = "Yaze OoS") -> int:
    """Open the Oracle project. editor_mode None keeps the launcher's own default (Daily)."""
    if not launcher.is_file():
        print(f"Oracle launcher missing: {launcher}", file=sys.stderr)
        notify("Yaze did not open", f"Launcher missing: {launcher}")
        return 1
    running = running_editor_app()
    if running is not None:
        # One editor owns the project ROM; a second click brings it forward.
        subprocess.run(["/usr/bin/open", "-a", str(running)], check=False)
        return 0
    if LOCK_TOOL.is_file():
        # The lock tool holds rom.editor-lock for the life of the yaze process.
        command = [sys.executable, str(LOCK_TOOL), "hold", "--owner", "scawful", "--", "/bin/zsh", str(launcher)]
    else:
        command = ["/bin/zsh", str(launcher)]
    env = {"ORACLE_BUNDLE": str(PROJECT), "OOS_PROJECT_BUNDLE": str(PROJECT)}
    if editor_mode:
        env["ORACLE_EDITOR"] = editor_mode
    spawn(command, env, label)
    return 0


def spawn(command: list[str], extra_env: dict[str, str], label: str) -> None:
    """Start command detached, logging to LOG and notifying if it exits non-zero."""
    LOG.parent.mkdir(parents=True, exist_ok=True)
    env = {**os.environ, "HUB_LOG": str(LOG), "HUB_LABEL": label}
    env.pop("ORACLE_EDITOR", None)
    env.update(extra_env)
    with LOG.open("w") as out:
        subprocess.Popen(["/bin/zsh", "-c", NOTIFY_ON_FAILURE, "oracle-yaze-hub", *command],
                         stdout=out, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL,
                         start_new_session=True, env=env)


def open_path(target: Path) -> int:
    """Open a .yazeproj the way Finder double-click should (Open Oracle.app calls this).

    The saved Oracle project goes through open_yaze (Daily, ROM lock, focus).
    Another Oracle-complete bundle (has compiler-source) uses Open Oracle.command
    with ORACLE_BUNDLE, like open-prototype-lab.sh. Anything else opens in the
    editor that launcher verifies, without the Oracle render/hash steps it needs.
    """
    target = target.expanduser().resolve()
    if target == PROJECT.expanduser().resolve():
        return open_yaze()
    label = f"Open {target.name}"
    if not target.exists():
        notify("Yaze did not open", f"Not found: {target}")
        return 1
    if not LAUNCHER.is_file():
        notify("Yaze did not open", f"Launcher missing: {LAUNCHER}")
        return 1
    if (target / "compiler-source").is_dir():
        spawn(["/bin/zsh", str(LAUNCHER)], {"ORACLE_BUNDLE": str(target)}, label)
        return 0
    probe = subprocess.run(["/bin/zsh", str(LAUNCHER)], capture_output=True, text=True, check=False,
                           env={**{k: v for k, v in os.environ.items() if k != "ORACLE_EDITOR"},
                                "ORACLE_DRY_RUN": "1"})
    editor = probe.stdout.strip().splitlines()[-1] if probe.stdout.strip() else ""
    if probe.returncode != 0 or not os.access(editor, os.X_OK):
        notify("Yaze did not open", (probe.stderr.strip() or "Open Oracle.command found no editor")[-200:])
        return 1
    spawn([editor, f"--rom_file={target}", "--startup_welcome=hide"], {}, label)
    return 0


def main(argv: list[str]) -> int:
    command = argv[1] if len(argv) > 1 else "count"
    if command == "count":
        d, p, s = counts()
        if "--long" in argv:
            print(f"{d + p + s} pending ({d} dashboard · {p} folders · {s} boards)")
        else:
            print(f"{d + p + s} pending")
        return 0
    if command == "index":
        path = write_index()
        print(path)
        if "--open" in argv:
            subprocess.run(["open", str(path)], check=False)
        return 0
    if command == "open-yaze":
        # Optional channel: `open-yaze pinned` reopens the qualified c3281ef0e fallback.
        mode = argv[2] if len(argv) > 2 else None
        return open_yaze(editor_mode=mode, label=f"Yaze OoS ({mode})" if mode else "Yaze OoS")
    if command == "open-yaze-dev":
        return open_yaze(DEV_LAUNCHER, label="Yaze Dev")
    if command == "open-path" and len(argv) > 2:
        return max(open_path(Path(p)) for p in argv[2:])
    if command == "lock-label":
        print(lock_state()[0])
        return 0
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
