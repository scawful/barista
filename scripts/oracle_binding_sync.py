#!/usr/bin/env python3
"""Audit and refresh ~/.config/barista/oracle.json for SketchyBar + Barista dock.

Commands:
  oracle_binding_sync.py audit [--json]
      Report freshness of Main test ROM, Mesen app, project launcher / yaze pin,
      z3ed, and optional DevBuild drift. Exit 0 when healthy, 2 when stale/broken.
  oracle_binding_sync.py pin-latest [--apply] [--dock]
      Build a Main-test command for the newest ~/Zelda/DevBuilds/oracle-beta-b*
      package. Without --apply, print the candidate JSON. With --apply, write
      oracle.json (and optionally dock.json Main-test title) after a rollback copy.

  oracle_binding_sync.py editor-context --output PATH
      Write the publisher-verified Yaze status. An unavailable publication clears
      the descriptor and returns 4. The optional private lane is checked separately.

  oracle_binding_sync.py install-watch
      Register a background launchd directory watcher and 30-minute reconciliation.
  oracle_binding_sync.py launch-beta
      Verify the release manifest, reuse only the matching running ROM, or
      start the new build in its own Mesen profile with a snapshot of inputs/SRAM.

The automatic pin only updates beta fields and the matching dock row.
"""
from __future__ import annotations

import argparse
import fcntl
import hashlib
import json
import os
import re
import plistlib
import shlex
import shutil
import socket
import stat
import subprocess
import tempfile
import time
import sys
from dataclasses import asdict, dataclass
from datetime import datetime, timezone
from pathlib import Path

HOME = Path.home()
BINDING = Path(os.environ.get("BARISTA_ORACLE_BINDING") or (HOME / ".config/barista/oracle.json")).expanduser()
DOCK = Path(os.environ.get("BARISTA_DOCK_CONFIG") or (HOME / ".config/barista/dock.json")).expanduser()
DEVBUILDS = Path(os.environ.get("BARISTA_ORACLE_DEVBUILDS") or (HOME / "Zelda/DevBuilds")).expanduser()
ROLLBACK = BINDING.parent / "rollback"
DEFAULT_MESEN = Path("/Applications/Mesen2 OOS.app")
DEFAULT_PROFILE_HOME = HOME / "Zelda/DevBuilds/oracle-beta-experimental-20261105/profiles/experimental"
DEFAULT_INSTANCE = "user-oos-beta-experimental-20261105"
ORACLE_SYMLINK = HOME / ".yaze/oracle/yaze.app"
BETA_VERSION = r"\d+(?:\.\d+)*(?:-fix[1-9]\d*)?"
BETA_DIR_RE = re.compile(rf"^oracle-beta-b({BETA_VERSION})(?:-(?!fix)|$)")
TITLE_RE = re.compile(rf"v0\.9\.0-b({BETA_VERSION})(?![\d.]|-fix)")


@dataclass
class Check:
    id: str
    ok: bool
    title: str
    detail: str = ""
    tone: str = "ok"  # ok | warn | error


def sha256(path: Path) -> str | None:
    if not path.is_file():
        return None
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def load_binding(path: Path = BINDING) -> dict:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError as error:
        raise SystemExit(f"No Oracle binding at {path}") from error
    except (OSError, ValueError) as error:
        raise SystemExit(f"Unreadable Oracle binding {path}: {error}") from error
    if not isinstance(data, dict):
        raise SystemExit(f"Oracle binding {path} is not a JSON object")
    return data


def expand(value: str | None) -> Path | None:
    if not isinstance(value, str) or not value.strip():
        return None
    return Path(os.path.expanduser(value)).expanduser()


def parse_main_test(command: str) -> dict:
    """Pull ROM path, hashes, title, instance, app, and roots from the pinned shell."""
    out: dict[str, str] = {"command": command}
    rom_hash = re.search(r"shasum -a 256 ([^)]+)\)\" = '([0-9a-f]{64})  ", command)
    if rom_hash:
        out["rom_path"] = rom_hash.group(1).strip()
        out["rom_hash"] = rom_hash.group(2)
    launch_hash = re.search(
        r"shasum -a 256 (/[^'\"]+/mesen2_launch_instance\.sh)\)\" = '([0-9a-f]{64})  ",
        command,
    )
    if launch_hash:
        out["launcher_path"] = launch_hash.group(1)
        out["launcher_hash"] = launch_hash.group(2)
    for key, pattern in (
        ("title", r"--title '([^']*)'"),
        ("rom_flag", r"--rom (/[^ ]+\.sfc)"),
        ("home", r"--home (/[^ ]+)"),
        ("socket", r"--socket (/[^ ]+)"),
        ("app", r"--app '([^']+)'"),
        ("instance", r"--instance ([^ ]+)"),
        ("project_root", r"MESEN2_PROJECT_ROOT=([^ ]+)"),
        ("repo_root", r"ORACLE_OF_SECRETS_ROOT=([^ ]+)"),
    ):
        match = re.search(pattern, command)
        if match:
            out[key] = match.group(1)
    if "title" in out:
        version = TITLE_RE.search(out["title"])
        if version:
            out["beta"] = version.group(1)
    if "rom_path" in out:
        folder = Path(out["rom_path"]).parent.name
        beta = BETA_DIR_RE.match(folder)
        if beta:
            out["devbuild_beta"] = beta.group(1)
            out["devbuild_dir"] = str(Path(out["rom_path"]).parent)
    return out


def version_key(beta):
    # Order fixes numerically within a release, before the next decimal beta.
    release, _, fix = str(beta).partition("-fix")
    return tuple(int(n) for n in release.split(".")), int(fix or 0)


def list_devbuilds(root=None):
    root = root or DEVBUILDS
    if not root.is_dir():
        return []
    found = []
    for path in root.iterdir():
        match = BETA_DIR_RE.match(path.name)
        if match and path.is_dir():
            label = match.group(1)
            found.append((int(label) if label.isdecimal() else label, path))
    return sorted(found, key=lambda item: (version_key(item[0]), item[1].name), reverse=True)


def published_rom(beta, folder):
    """The publisher manifest attests the ROM hash, release label and patch."""
    rom = folder / "oos168x.sfc"
    for manifest in sorted(folder.glob(f"oracle-of-secrets-*-b{beta}.manifest.json")):
        try:
            release = json.loads(manifest.read_text())
            label = release["label"]
            target = release["target_rom"]
            patch = release["bps_patch"]
            if (not isinstance(label, str) or not label.endswith(f"-b{beta}") or
                manifest.name != f"oracle-of-secrets-{label}.manifest.json" or
                release.get("round_trip_verified") is not True or
                release.get("round_trip_sha256") != target["sha256"] or
                not re.fullmatch(r"[0-9a-f]{64}", target["sha256"]) or
                rom.stat().st_size != target["size"]):
                continue
            bps = folder / f"oracle-of-secrets-{label}.bps"
            if (patch["file"] != bps.name or bps.stat().st_size != patch["size"]
                or sha256(bps) != patch["sha256"] or sha256(rom) != target["sha256"]):
                continue
            return {"rom_path": str(rom), "rom_hash": target["sha256"], "manifest": str(manifest)}
        except (OSError, KeyError, TypeError, ValueError):
            continue
    return None


def parse_open_oracle_pin(launcher: Path) -> dict:
    """Return the hash-checked qualified yaze binary from Open Oracle.command."""
    out: dict[str, str] = {}
    if not launcher.is_file():
        return out
    text = launcher.read_text(encoding="utf-8", errors="replace")
    path_match = re.search(r"oracle_app=\$HOME(/\.yaze/qualified/[0-9a-f]+/yaze\.app/Contents/MacOS/yaze)", text)
    hash_match = re.search(r'oracle_actual" != ([0-9a-f]{64})', text) or re.search(
        r'!= ([0-9a-f]{64})', text
    )
    if path_match:
        binary = Path(str(HOME) + path_match.group(1))
        # .../qualified/<sha>/yaze.app/Contents/MacOS/yaze
        out["binary"] = str(binary)
        out["app"] = str(binary.parents[2])  # .../yaze.app
        out["qualified"] = binary.parents[3].name
    if hash_match:
        out["expected_sha256"] = hash_match.group(1)
    return out


def shell_single(value: str) -> str:
    """Wrap value in single quotes for /bin/bash -c consumption."""
    return "'" + value.replace("'", "'\"'\"'") + "'"


def build_main_test_command(
    *,
    rom: Path,
    rom_hash: str,
    launcher: Path,
    launcher_hash: str,
    repo: Path,
    title: str,
    instance: str = DEFAULT_INSTANCE,
    profile_home: Path = DEFAULT_PROFILE_HOME,
    mesen_app: Path = DEFAULT_MESEN,
    socket_path: Path | None = None,
) -> str:
    socket_path = socket_path or Path(f"/tmp/mesen2-{instance}.sock")
    rom_s = str(rom)
    launch_s = str(launcher)
    # Keep the same guarded one-liner shape the dock already executes.
    return (
        f"[ \"$(/usr/bin/shasum -a 256 {rom_s})\" = '{rom_hash}  {rom_s}' ] || "
        "{ printf '%s\\n' 'Experimental ROM changed; see its README.' >&2; exit 1; }; "
        f"[ \"$(/usr/bin/shasum -a 256 {launch_s})\" = '{launcher_hash}  {launch_s}' ] || "
        "{ printf '%s\\n' 'Oracle launcher changed; refresh this menu binding.' >&2; exit 1; }; "
        "r=--reuse; /usr/bin/python3 -c 'import socket,sys; s=socket.socket(socket.AF_UNIX); "
        "s.settimeout(1); s.connect(sys.argv[1])' "
        f"{socket_path} 2>/dev/null || r=; "
        f"exec /usr/bin/env ORACLE_OF_SECRETS_ROOT={repo} MESEN2_PROJECT_ROOT={rom.parent} "
        f"/bin/bash {launch_s} $r --instance {instance} --owner scawful --source user "
        f"--title {shell_single(title)} --rom {rom_s} --home {profile_home} "
        f"--socket {socket_path} --app {shell_single(str(mesen_app))} "
        "--no-copy-settings --no-state-set --no-seed-project-states"
    )


def audit(binding: dict) -> list[Check]:
    checks: list[Check] = []
    repo = expand(binding.get("repo"))
    project = expand(binding.get("project"))
    project_launcher = expand(binding.get("project_launcher"))
    mesen_app = expand(binding.get("mesen_app")) or DEFAULT_MESEN
    z3ed = expand(binding.get("z3ed"))
    main_cmd = binding.get("main_test_command") if isinstance(binding.get("main_test_command"), str) else ""
    parsed = binding.get("main_test_pin") or (parse_main_test(main_cmd) if main_cmd else {})

    # Project / Edit path
    if project and project.is_dir() and (project / "project.yaze").is_file():
        checks.append(Check("project", True, f"Project · {project.name}", str(project)))
    else:
        checks.append(Check("project", False, "Project missing", str(project or "(unset)"), "error"))

    pin = parse_open_oracle_pin(project_launcher) if project_launcher else {}
    if project_launcher and project_launcher.is_file():
        binary = Path(pin["binary"]) if pin.get("binary") else None
        actual = sha256(binary) if binary else None
        if binary and binary.is_file() and actual and actual == pin.get("expected_sha256"):
            checks.append(
                Check(
                    "editor",
                    True,
                    f"Editor · qualified {pin.get('qualified', '?')[:12]}",
                    f"Open Oracle.command → {binary}",
                )
            )
        else:
            checks.append(
                Check(
                    "editor",
                    False,
                    "Editor pin broken or missing",
                    f"launcher={project_launcher}; binary={binary}; actual={actual}",
                    "error",
                )
            )
    else:
        checks.append(Check("editor", False, "project_launcher missing", str(project_launcher), "error"))

    # Keep ~/.yaze/oracle in sync with the project launcher so Apple-menu fallbacks
    # do not silently open an older Wave build or Nightly.
    if pin.get("app"):
        expected_app = Path(pin["app"])
        current = ORACLE_SYMLINK.resolve() if ORACLE_SYMLINK.exists() else None
        if current == expected_app.resolve():
            checks.append(Check("oracle_symlink", True, "oracle yaze.app symlink current", str(ORACLE_SYMLINK)))
        else:
            checks.append(
                Check(
                    "oracle_symlink",
                    False,
                    "oracle yaze.app symlink stale",
                    f"{ORACLE_SYMLINK} -> {current} (want {expected_app})",
                    "warn",
                )
            )

    nightly = HOME / ".local/yaze/nightly/current/yaze.app"
    if nightly.exists():
        age_days = (datetime.now().timestamp() - nightly.stat().st_mtime) / 86400
        if age_days > 7:
            checks.append(
                Check(
                    "nightly",
                    True,
                    f"Nightly present but {age_days:.0f}d old (not used for Edit)",
                    str(nightly),
                    "warn",
                )
            )

    # Mesen app
    if mesen_app.is_dir() and (mesen_app / "Contents/MacOS").exists():
        preview = Path("/Applications/Mesen2 OOS Preview.app")
        detail = str(mesen_app)
        if preview.is_dir():
            detail += " (Preview.app also installed; binding uses OOS.app)"
        checks.append(Check("mesen_app", True, "Mesen2 OOS.app", detail))
    else:
        checks.append(Check("mesen_app", False, "Mesen2 OOS.app missing", str(mesen_app), "error"))

    # z3ed
    if z3ed and z3ed.is_file() and os.access(z3ed, os.X_OK):
        checks.append(Check("z3ed", True, "z3ed", str(z3ed)))
    else:
        checks.append(Check("z3ed", False, "z3ed missing", str(z3ed or "(unset)"), "error"))

    # Main test ROM pin
    if not parsed.get("rom_path"):
        checks.append(Check("main_test", False, "main_test_command missing ROM pin", "", "error"))
    else:
        rom = Path(parsed["rom_path"])
        actual = sha256(rom)
        expected = parsed.get("rom_hash")
        title = parsed.get("title") or rom.parent.name
        if actual and expected and actual == expected:
            tone = "ok"
            label = f"Main test · {title}"
            detail = str(rom)
            # Drift vs newest DevBuild
            newest = next(((b, p) for b, p in list_devbuilds() if published_rom(b, p)), None)
            if newest:
                newest_beta, newest_dir = newest
                pinned_beta = parsed.get("devbuild_beta") or parsed.get("beta") or 0
                if version_key(newest_beta) > version_key(pinned_beta):
                    tone = "warn"
                    label = f"Main test stale · pinned b{pinned_beta or '?'} · newest b{newest_beta}"
                    detail = f"pinned {rom.parent.name}; newest {newest_dir.name}"
                    checks.append(Check("main_test", False, label, detail, tone))
                else:
                    checks.append(Check("main_test", True, label, detail, tone))
            else:
                checks.append(Check("main_test", True, label, detail, tone))
        else:
            checks.append(
                Check(
                    "main_test",
                    False,
                    "Main test ROM hash mismatch or missing",
                    f"path={rom} expected={expected} actual={actual}",
                    "error",
                )
            )

    if parsed.get("launcher_path"):
        launch = Path(parsed["launcher_path"])
        actual = sha256(launch)
        expected = parsed.get("launcher_hash")
        if actual and expected and actual == expected:
            checks.append(Check("mesen_launcher", True, "mesen2_launch_instance.sh pin", str(launch)))
        else:
            checks.append(
                Check(
                    "mesen_launcher",
                    False,
                    "mesen2_launch_instance.sh pin stale",
                    f"expected={expected} actual={actual}",
                    "error",
                )
            )

    label = binding.get("main_test_label")
    if isinstance(label, str) and label.strip():
        checks.append(Check("main_test_label", True, f"Accessible label · {label}", label))
    else:
        checks.append(
            Check(
                "main_test_label",
                False,
                "main_test_label missing (dock/VoiceOver title)",
                "Add main_test_label like 'Main test · b67'",
                "warn",
            )
        )

    return checks


def print_audit(checks: list[Check], as_json: bool) -> int:
    if as_json:
        print(
            json.dumps(
                {"binding": str(BINDING), "checks": [asdict(c) for c in checks]},
                indent=2,
            )
        )
    else:
        print(f"Oracle binding: {BINDING}")
        for check in checks:
            mark = "OK" if check.ok else check.tone.upper()
            line = f"[{mark}] {check.title}"
            if check.detail:
                line += f" — {check.detail}"
            print(line)
    # Exit 2 when any error, 1 when only warns, 0 when clean.
    if any(not c.ok and c.tone == "error" for c in checks):
        return 2
    if any(not c.ok for c in checks):
        return 1
    return 0


def verified_pin(binding):
    previous = binding.get("main_test_pin", {})
    repo = expand(binding.get("repo")) or HOME / "src/hobby/oracle-of-secrets"
    launcher = repo / "Scripts/Mesen2/mesen2_launch_instance.sh"
    launcher_hash = sha256(launcher)
    if not launcher_hash:
        raise ValueError(f"Missing Mesen launcher: {launcher}")
    old = (
        parse_main_test(binding.get("main_test_command", ""))
        if not previous
        else previous
    )
    if old.get("launcher_hash") and old["launcher_hash"] != launcher_hash:
        raise ValueError(
            "Mesen launcher changed; review its pinned SHA-256 before launching."
        )
    beta, rom = latest_publication(previous)
    label = f"OoS-b{beta}"
    instance = f"user-oos-b{beta}-{rom['rom_hash'][:16]}"
    profile = BINDING.parent / "mesen-beta-profiles" / instance
    seed = Path(old.get("seed_home") or DEFAULT_PROFILE_HOME)
    old_home = expand(old.get("home"))
    if old_home and old_home != profile and (old_home / "settings.json").is_file():
        seed = old_home
    return dict(
        rom,
        beta=str(beta),
        title=label,
        instance=instance,
        home=str(profile),
        seed_home=str(seed),
        socket=f"/tmp/mesen2-{instance}.sock",
        launcher_path=str(launcher),
        launcher_hash=launcher_hash,
    )


def latest_publication(previous):
    for beta, folder in list_devbuilds():
        rom = published_rom(beta, folder)
        if not rom:
            continue
        if previous and version_key(beta) < version_key(previous["beta"]):
            raise ValueError(
                f"Published pin b{previous['beta']} unavailable; refusing downgrade"
            )
        return beta, rom
    raise ValueError(
        f"No complete published beta with a verified ROM and patch in {DEVBUILDS}"
    )


def editor_candidate(binding):
    lane = "beta2-current-cumulative"
    registry = Path(os.environ.get("OOS_GAMEPLAY_SELECTION") or
                    HOME / ".context/projects/oracle-of-secrets/scratchpad/operations/gameplay_cartridge.json")
    repo = expand(binding.get("repo")) or HOME / "src/hobby/oracle-of-secrets"
    try:
        row = json.loads(registry.read_text())["lanes"][lane]
        check = subprocess.run(
            [sys.executable, str(repo / "Scripts/Agents/rom_guard.py"), "current"],
            env={**os.environ, "OOS_GAMEPLAY_LANE": lane, "OOS_GAMEPLAY_SELECTION": str(registry)},
            capture_output=True, text=True, check=True, timeout=10,
        )
        path = Path(check.stdout.strip())
        if path.is_absolute() and str(path) == row["playable"] and sha256(path) == row["playable_sha256"]:
            return {"label": lane, "rom_path": str(path), "rom_hash": row["playable_sha256"]}
    except (OSError, KeyError, TypeError, ValueError, subprocess.SubprocessError):
        pass
    return None


def editor_context(output):
    output.parent.mkdir(parents=True, exist_ok=True)
    with output.with_suffix(".lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            binding = load_binding(BINDING)
            beta, rom = latest_publication(binding.get("main_test_pin") or {})
            context = {"label": f"b{beta}", **rom}
            candidate = editor_candidate(binding)
            if candidate:
                context["candidate"] = candidate
        except (OSError, ValueError, KeyError, TypeError, SystemExit) as error:
            atomic_json(output, {"error": str(error)})
            print(f"Oracle beta unavailable: {error}", file=sys.stderr)
            return 4
        atomic_json(output, context)
        return 0


def atomic_json(path, value):
    mode = stat.S_IMODE(path.stat().st_mode) if path.exists() else 0o600
    with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as stream:
        tmp = Path(stream.name)
        try:
            os.fchmod(stream.fileno(), mode)
            json.dump(value, stream, indent=2, ensure_ascii=False)
            stream.write("\n")
            stream.flush()
            os.fsync(stream.fileno())
            os.replace(tmp, path)
        finally:
            tmp.unlink(missing_ok=True)


def update_document(path, value, beta):
    current = load_binding(path)
    if current == value:
        return False
    ROLLBACK.mkdir(parents=True, exist_ok=True)
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S%fZ")
    shutil.copy2(path, ROLLBACK / f"{path.name}.pre-pin-b{beta}-{stamp}")
    atomic_json(path, value)
    return True


def refresh(binding, apply, update_dock):
    pin = verified_pin(binding)
    cmd = shlex.join(["/usr/bin/python3", str(Path(__file__).resolve()), "launch-beta"])
    candidate = dict(
        binding,
        main_test_pin=pin,
        main_test_command=cmd,
        main_test_label=pin["title"],
        main_test_devbuild=str(Path(pin["rom_path"]).parent),
        main_test_rom=pin["rom_path"],
        main_test_rom_sha256=pin["rom_hash"],
    )
    if not apply:
        print(json.dumps(candidate, indent=2))
        return pin
    changed = update_document(BINDING, candidate, pin["beta"])
    if update_dock and DOCK.is_file():
        dock = load_binding(DOCK)

        def update_rows(rows):
            for row in rows:
                if row.get(
                    "kind"
                ) == "action" and "oracle_triforce.sh launch_main_test" in row.get(
                    "command", ""
                ):
                    row["title"] = pin["title"]
                if isinstance(row.get("items"), list):
                    update_rows(row["items"])

        update_rows(dock.get("pinned", []))
        changed |= update_document(DOCK, dock, pin["beta"])
    if changed:
        print(f"{pin['title']} · {pin['rom_hash']} · {pin['rom_path']}")
        bar = shutil.which("sketchybar") or "/opt/homebrew/bin/sketchybar"
        if (
            BINDING == Path.home() / ".config/barista/oracle.json"
            and Path(bar).exists()
        ):
            subprocess.run(
                [
                    bar,
                    "--set",
                    "oracle.triforce.play.launch_main_test",
                    f"label={pin['title']}",
                ],
                capture_output=True,
                timeout=3,
                check=False,
            )
    return pin


def pin_latest(binding, apply, update_dock):
    if not apply:
        refresh(binding, False, update_dock)
        return 0
    with (BINDING.parent / ".oracle-beta.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        refresh(load_binding(BINDING), True, update_dock)
    return 0


def live_socket_matches(path, rom):
    """Return False for an absent socket; refuse an occupied unverified socket."""
    if not os.path.lexists(path):
        return False
    with socket.socket(socket.AF_UNIX) as client:
        client.settimeout(1)
        try:
            client.connect(str(path))
        except ConnectionRefusedError:
            # Recover only an old socket left on this user's filesystem that
            # has no open kernel handle and did not change during inspection.
            original = path.lstat()
            if (
                not stat.S_ISSOCK(original.st_mode)
                or original.st_uid != os.getuid()
                or time.time() - original.st_mtime < 120
            ):
                raise
            check = subprocess.run(
                ["/usr/sbin/lsof", "-nP", "-U", "-Fpn"],
                capture_output=True,
                text=True,
                timeout=3,
            )
            if (
                check.returncode != 0
                or check.stderr
                or any(str(alias) in check.stdout for alias in (path, path.resolve()))
            ):
                raise ValueError(f"Cannot verify stale socket ownership: {path}")
            current = path.lstat()
            if (current.st_dev, current.st_ino, current.st_ctime_ns) != (
                original.st_dev,
                original.st_ino,
                original.st_ctime_ns,
            ):
                raise ValueError(f"The socket changed during verification: {path}")
            path.unlink()
            return False
        client.sendall(b'{"type":"ROMINFO"}\n')
        with client.makefile("rb") as channel:
            reply = json.loads(channel.readline(8192))
    expected = hashlib.sha1(rom.read_bytes()).hexdigest()
    if (
        reply.get("success") is not True
        or reply.get("data", {}).get("sha1", "").lower() != expected
    ):
        raise ValueError(
            "The existing Mesen session is running a different or unverified ROM."
        )
    return True


def seed_profile(target, source):
    """Seed user input and last persisted SRAM once. Never replace existing saves."""
    target.mkdir(parents=True, exist_ok=True)
    for name in ("settings.json", "Input.xml", "Saves/oos168x.srm"):
        original = source / name
        dest = target / name
        if not original.is_file() or dest.exists():
            continue
        dest.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.NamedTemporaryFile(dir=dest.parent, delete=False) as tmp:
            temp = Path(tmp.name)
            try:
                shutil.copyfile(original, temp)
                os.link(temp, dest)
            finally:
                temp.unlink(missing_ok=True)


def launch_beta():
    # Serialize selection and startup. A second click sees the first process's
    # socket after its launcher has finished registering the instance.
    with (BINDING.parent / ".oracle-beta.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        binding = load_binding(BINDING)
        pin = refresh(binding, True, True)
        rom = Path(pin["rom_path"])
        sock = Path(pin["socket"])
        if live_socket_matches(sock, rom):
            print(f"{pin['title']} is already running using {sock}")
            return 0
        home = Path(pin["home"])
        seed_profile(home, Path(pin["seed_home"]))
        env = dict(
            os.environ,
            ORACLE_OF_SECRETS_ROOT=str(expand(binding["repo"])),
            MESEN2_PROJECT_ROOT=str(rom.parent),
        )
        command = [
            "/bin/bash",
            pin["launcher_path"],
            "--instance",
            pin["instance"],
            "--owner",
            "scawful",
            "--source",
            "user",
            "--title",
            pin["title"],
            "--rom",
            str(rom),
            "--home",
            str(home),
            "--socket",
            str(sock),
            "--app",
            str(expand(binding.get("mesen_app")) or DEFAULT_MESEN),
            "--no-copy-settings",
            "--no-state-set",
            "--no-seed-project-states",
        ]
        return subprocess.run(command, env=env, check=False).returncode


def install_watch():
    name = "dev.barista.oracle-beta-pin"
    target = Path.home() / "Library/LaunchAgents" / (name + ".plist")
    domain = f"gui/{os.getuid()}"
    plist = {
        "Label": name,
        "ProgramArguments": [
            "/usr/bin/python3",
            str(Path(__file__).resolve()),
            "pin-latest",
            "--apply",
            "--dock",
        ],
        "RunAtLoad": True,
        "WatchPaths": [str(DEVBUILDS)],
        "StartInterval": 1800,
        "ProcessType": "Background",
        "ThrottleInterval": 10,
    }
    new = plistlib.dumps(plist)
    loaded = (
        subprocess.run(
            ["/bin/launchctl", "print", f"{domain}/{name}"], capture_output=True
        ).returncode
        == 0
    )
    if not target.exists() or target.read_bytes() != new:
        if loaded:
            subprocess.run(
                ["/bin/launchctl", "bootout", f"{domain}/{name}"], check=True
            )
            loaded = False
        target.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.NamedTemporaryFile(dir=target.parent, delete=False) as stream:
            stream.write(new)
            stream.flush()
            os.replace(stream.name, target)
    if not loaded:
        subprocess.run(["/bin/launchctl", "bootstrap", domain, str(target)], check=True)
    return 0


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("audit").add_argument("--json", action="store_true")
    pin = sub.add_parser("pin-latest")
    pin.add_argument("--apply", action="store_true")
    pin.add_argument("--dock", action="store_true")
    editor = sub.add_parser("editor-context")
    editor.add_argument("--output", type=Path, required=True)
    sub.add_parser("launch-beta")
    sub.add_parser("install-watch")
    args = parser.parse_args(argv)
    try:
        if args.command == "editor-context":
            return editor_context(args.output)
        if args.command == "install-watch":
            return install_watch()
        if args.command == "launch-beta":
            return launch_beta()
        binding = load_binding(BINDING)
        if args.command == "audit":
            return print_audit(audit(binding), args.json)
        return pin_latest(binding, args.apply, args.dock)
    except (OSError, ValueError, subprocess.SubprocessError) as exc:
        print(f"Oracle beta: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
