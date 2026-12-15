"""Run BaristaAgent tests only in a dedicated, throwaway macOS login."""

import os
from pathlib import Path
import pwd
import subprocess
import sys
import tempfile


LOGIN = "baristatests"
HOME = Path("/Users") / LOGIN
REFUSAL = ("BaristaAgent tests need a fresh macOS login 'baristatests' "
           "in a disposable account or VM. Changing HOME is not isolation.")


def check_login():
    # UserDefaults(suiteName:) is shared per user, not per build directory.
    if sys.platform != "darwin" or os.getuid() == 0 or os.getuid() != os.geteuid():
        raise SystemExit(REFUSAL)
    try:
        account = pwd.getpwuid(os.getuid())
        if (account.pw_name != LOGIN or account.pw_dir != str(HOME)
                or os.environ.get("HOME") != str(HOME)
                or any(key in os.environ for key in ("SUDO_UID", "CFFIXED_USER_HOME"))
                or HOME.resolve(strict=True) != HOME or HOME.stat().st_uid != os.getuid()
                or not HOME.is_dir()):
            raise SystemExit(REFUSAL)
    except (KeyError, OSError, RuntimeError):
        raise SystemExit(REFUSAL) from None


def main(args):
    if args not in (["--check"], ["--finder"], ["--all"]):
        raise SystemExit("usage: check_barista_agent.py --check | --finder | --all")
    check_login()
    if args == ["--check"]:
        return 0

    # Do not inherit paths from a parent shell. Discard the login after review;
    # asynchronous zoxide writes can outlive the test process.
    root = Path(tempfile.mkdtemp(prefix=".barista-tests-", dir=HOME))
    env = {"HOME": str(HOME), "USER": LOGIN, "LOGNAME": LOGIN,
           "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"}
    for key in ("TMPDIR", "XDG_CACHE_HOME", "XDG_CONFIG_HOME", "XDG_DATA_HOME",
                "XDG_STATE_HOME", "_ZO_DATA_DIR"):
        local = root / key
        local.mkdir(mode=0o700)
        env[key] = str(local)
    package = Path(__file__).resolve().parents[1] / "native" / "BaristaAgent"
    command = ["/usr/bin/swift", "test", "--package-path", str(package),
               "--scratch-path", str(root / "build"),
               "-Xswiftc", "-DBARISTA_DISPOSABLE_TESTS"]
    if args == ["--finder"]:
        command.extend(["--filter", "FinderParityTests"])
    return subprocess.run(command, cwd=package, env=env, check=False).returncode


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
