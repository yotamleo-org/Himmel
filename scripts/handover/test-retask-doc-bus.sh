#!/usr/bin/env bash
# test-retask-doc-bus.sh — the RETASK doc says where a reader gets the token first. bash 3.2-safe.
# Run: bash scripts/handover/test-retask-doc-bus.sh
set -u
DOC="$(cd "$(dirname "$0")/../.." && pwd)/docs/internals/retask-channel.md"

if grep -Eqi -- 'worker-token\.sh current` first and falls back' "$DOC"; then
    echo "PASS: retask doc: the readers ask worker-token.sh current first and falls back only after it"
else
    echo "FAIL: retask doc: the readers ask worker-token.sh current first and falls back only after it"
    exit 1
fi
