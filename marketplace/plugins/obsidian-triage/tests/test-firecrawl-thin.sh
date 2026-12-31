#!/usr/bin/env bash
# Wrapper for the --firecrawl-thin escalation unit tests.
set -u -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PY="$(command -v python || command -v python3 || true)"
LUNA_STATE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/luna-state.XXXXXX")" || exit 1
export LUNA_STATE_DIR
trap 'rm -rf "$LUNA_STATE_DIR"' EXIT

if [ -z "$PY" ]; then
    echo "  SKIP  test-firecrawl-thin (no python interpreter on PATH)"
    exit 0
fi

PYTHONUTF8=1 "$PY" "$SCRIPT_DIR/test-firecrawl-thin.py"
