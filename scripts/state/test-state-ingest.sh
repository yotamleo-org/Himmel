#!/usr/bin/env bash
# Promise: the state DB ingest library (sources, markers, observations, fences) passes IG1 to IG22.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
if [ "$(uname -s)" != Linux ]; then
  echo "SKIP - the state DB ingest library needs flock and /proc (Linux)"
  exit 0
fi
exec bash "$REPO/scripts/lib/js-tests-end.sh" -- node --test --test-concurrency=1 "$REPO/scripts/state/tests/ingest.test.mjs"
