#!/bin/bash
set -euo pipefail

case "${1:-}" in
  "Workstation"|"Zelda Hacking"|"Studio"|"Dev Tools"|"Writing") action=$1 ;;
  workspaces|project-file|projects|recent-org|hydrasynth|studio-devices|motu-status) action=$1 ;;
  *) printf 'Unknown Emacs action: %s\n' "${1:-}" >&2; exit 2 ;;
esac

export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
client=$(command -v emacsclient) || {
  printf 'emacsclient was not found\n' >&2
  exit 1
}
request="(scawful-editor-dispatch \"$action\")"

if ! "$client" --eval '(emacs-pid)' >/dev/null 2>&1; then
  /usr/bin/open -a Emacs
  for attempt in {1..24}; do
    "$client" --eval '(emacs-pid)' >/dev/null 2>&1 && break
    sleep 0.25
  done
fi
exec "$client" --eval "$request"
