#!/usr/bin/env bash
# Promise: a question is a row written without the feed's lease; export and rebuild agree; a worktree cannot migrate the live database.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
if [ "$(uname -s)" != Linux ]; then
  echo "SKIP - the state DB row tests need flock and /proc (Linux)"
  exit 0
fi
command -v gitleaks >/dev/null 2>&1 || { echo "SKIP - gitleaks is not installed"; exit 0; }
exec node --test "$REPO/scripts/state/tests/rows.test.mjs" "$REPO/scripts/state/tests/lines.test.mjs"
