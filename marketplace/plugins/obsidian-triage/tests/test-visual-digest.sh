#!/usr/bin/env bash
# Promise: a clipped video or slide deck keeps its transcript and local visual digest contract
set -u -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PY="$(command -v python3 || command -v python || true)"

if [ -z "$PY" ]; then
    echo "  SKIP  test-visual-digest (no python interpreter on PATH)"
    exit 0
fi

PYTHONUTF8=1 "$PY" "$SCRIPT_DIR/test-visual-digest.py"
