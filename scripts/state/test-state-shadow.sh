#!/usr/bin/env bash
# Promise: the state DB CLI, lifecycle, shadow assessors, roster, clock and metrics pass LC1 to LC12 and SD1 to SD22.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
if [ "$(uname -s)" != Linux ]; then
  echo "SKIP - the state DB CLI needs flock and /proc (Linux)"
  exit 0
fi
exec node --test --test-concurrency=1 "$REPO/scripts/state/tests/shadow.test.mjs"
