#!/usr/bin/env bash
# Promise: the state DB backup, export and rebuild ops (zero-diff rebuild, an edited export row named, a planted secret stops the export, keep-10 backups) pass LG1 to LG8.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
if [ "$(uname -s)" != Linux ]; then
  echo "SKIP - the state DB ledger needs flock and /proc (Linux)"
  exit 0
fi
exec node --test "$REPO/scripts/state/tests/ledger.test.mjs"
