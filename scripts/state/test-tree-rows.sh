#!/usr/bin/env bash
# Promise: the branch and work tree rows (tree-rows.mjs) pass T1 to T15.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
if [ "$(uname -s)" != Linux ]; then
  echo "SKIP - the state DB needs flock and /proc (Linux)"
  exit 0
fi
exec node --test --test-concurrency=1 "$REPO/scripts/state/tests/tree-rows.test.mjs"
