#!/usr/bin/env bash
set -u
PY="$(command -v python3 || command -v python || true)"
[ -n "$PY" ] || { echo "SKIP - test-vmsdk-job (no python on PATH)"; exit 0; }
PYTHONUTF8=1 "$PY" "$(dirname "$0")/test-vmsdk-job.py"
