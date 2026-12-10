#!/usr/bin/env bash
# standalone-cli: chief — auditable QMD and Hermes SQLite maintenance exclusion fence and backup/rollback runner
# Platform guard (posix-bash): POSIX bash 3.2+.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)" || exit 2
exec python3 -I "$HERE/../lib/index-maintenance-lock.py" "$@"
