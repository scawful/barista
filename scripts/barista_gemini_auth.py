"""Gemini authentication shared by the Hub and its paid SDK worker."""
import base64
import os
from pathlib import Path
import subprocess


def uses_keychain():
    home = Path(os.environ.get("BARISTA_HUB_HOME") or Path.home())
    return (home / ".config/barista/use-gemini-api-keychain").is_file()


def keychain_item(*, read_password=False):
    command = ["/usr/bin/security", "find-generic-password", "-s", "gemini-api", "-a", "api-key"]
    if read_password:
        command.append("-w")
    return subprocess.run(command, capture_output=True, timeout=8, check=True)


def available():
    if not uses_keychain():
        return bool(os.environ.get("GEMINI_API_KEY", "").strip())
    try:
        keychain_item()
        return True
    except (OSError, subprocess.SubprocessError):
        return False


def sdk_key():
    if not uses_keychain():
        return os.environ.get("GEMINI_API_KEY")
    try:
        raw = keychain_item(read_password=True).stdout.strip()
        # gemini-api uses go-keyring. Older items may be hex or plain text.
        if raw.startswith(b"go-keyring-base64:"):
            raw = base64.b64decode(raw.split(b":", 1)[1], validate=True)
        elif raw.startswith(b"go-keyring-encoded:"):
            raw = bytes.fromhex(raw.split(b":", 1)[1].decode("ascii"))
        key = raw.decode("ascii")
    except (OSError, ValueError, subprocess.SubprocessError):
        key = ""
    if not key:
        raise RuntimeError("Unlock the Gemini API Keychain entry for Barista.")
    return key
