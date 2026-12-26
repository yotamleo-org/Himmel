#!/usr/bin/env bash
# Promise: the work lists reach the state database as rows, one way and again and again, without a double and without a secret.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
if [ "$(uname -s)" != Linux ]; then
  echo "SKIP - the state DB tests need flock and /proc (Linux)"
  exit 0
fi
command -v gitleaks >/dev/null 2>&1 || { echo "SKIP - gitleaks is not installed"; exit 0; }
exec node --test "$REPO/scripts/state/tests/import-work.test.mjs"
