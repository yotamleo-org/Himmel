#!/usr/bin/env bash
# Promise: the state DB store core (schema v1, transact fence, reducers, replay, containment) passes SC1 to SC23.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
if [ "$(uname -s)" != Linux ]; then
  echo "SKIP - the state DB core needs flock and /proc (Linux)"
  exit 0
fi
exec bash "$REPO/scripts/lib/js-tests-end.sh" -- node --test "$REPO/scripts/state/tests/core.test.mjs"
