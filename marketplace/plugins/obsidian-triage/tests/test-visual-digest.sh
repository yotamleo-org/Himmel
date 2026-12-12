#!/usr/bin/env bash
# Wrapper for the frame sampler / visual digest tests (hermetic: lavfi clips, stub providers).
set -u -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PY="$(command -v python3 || command -v python || true)"

if [ -z "$PY" ]; then
    echo "  SKIP  test-visual-digest (no python interpreter on PATH)"
    exit 0
fi

PYTHONUTF8=1 "$PY" "$SCRIPT_DIR/test-visual-digest.py"
