#!/usr/bin/env bash
# Tests: scripts/state/import-runs.mjs
# Promise: test runs from rows.jsonl become rows of type run in the state database, idempotently and without secrets, and export and rebuild agree.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
if [ "$(uname -s)" != Linux ]; then
  echo "SKIP - the state DB tests need flock and /proc (Linux)"
  exit 0
fi
command -v gitleaks >/dev/null 2>&1 || { echo "SKIP - gitleaks is not installed"; exit 0; }
exec node --test "$REPO/scripts/state/tests/import-runs.test.mjs"
