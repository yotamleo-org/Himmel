#!/usr/bin/env bash
# fetch-url.sh <url> — fetch a pasted link as text.
# Exit: 0 ok, 2 usage, 3 python or scrapling missing, 4 fetch failed.
# Platform guard: bash + python only.
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
py="${HOME}/.himmel/scrapling-venv/bin/python"
[ -x "$py" ] || py="$(command -v python3 || command -v python)" || { echo "python not found" >&2; exit 3; }
exec "$py" -I "$here/fetch_url.py" "$@"
