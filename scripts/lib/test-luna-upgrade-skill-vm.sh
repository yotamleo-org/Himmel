#!/usr/bin/env bash
set -u
PY="$(command -v python3 || command -v python || true)"
[ -n "$PY" ] || { echo "SKIP: python not on PATH"; echo "test-luna-upgrade-skill-vm.sh: SKIPPED — 0 cases ran (python not on PATH)"; exit 0; }
PYTHONUTF8=1 "$PY" "$(dirname "$0")/test-luna-upgrade-skill-vm.py"
