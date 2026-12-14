#!/usr/bin/env bash
# Wrapper for the thin-body scrape backend chain + ledger unit tests
# Delegates to the hermetic python test (no network, no
# FIRECRAWL_API_KEY, no credits). Matches the repo's <name>.sh + <name>.py
# test-pair convention.
set -u -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PY="$(command -v python || command -v python3 || true)"
LUNA_STATE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/luna-state.XXXXXX")" || exit 1
export LUNA_STATE_DIR
trap 'rm -rf "$LUNA_STATE_DIR"' EXIT

if [ -z "$PY" ]; then
    echo "  SKIP  test-scrape-backends (no python interpreter on PATH)"
    exit 0
fi

PYTHONUTF8=1 "$PY" "$SCRIPT_DIR/test-scrape-backends.py"
