#!/usr/bin/env bash
# Promise: GO pipeline steps are recorded per PR head in the state DB, read back, replayed identically, and bad input is refused (GO1 to GO5).
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
if [ "$(uname -s)" != Linux ]; then
  echo "SKIP - the state DB go-step tests need flock and /proc (Linux)"
  exit 0
fi
exec node --test "$REPO/scripts/state/tests/go-pipeline.test.mjs"
