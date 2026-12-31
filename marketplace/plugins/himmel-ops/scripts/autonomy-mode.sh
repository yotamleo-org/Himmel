#!/usr/bin/env bash
# autonomy-mode.sh — print "autonomous" if any autonomy flag is set, else "interactive".
set -euo pipefail
active() { case "$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')" in ""|0|false|off|no) return 1;; *) return 0;; esac; }
if active "${HIMMEL_INITIATIVE:-}" || active "${HIMMEL_INITIATIVE_AFK:-}"; then
  echo "autonomous"
else
  echo "interactive"
fi
