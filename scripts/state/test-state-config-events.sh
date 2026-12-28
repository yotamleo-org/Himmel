#!/usr/bin/env bash
# Promise: every change of a station config file leaves one event in the state database, and no settings write ever fails because of that database.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
command -v node >/dev/null 2>&1 || { echo "SKIP - node is not installed"; exit 0; }
exec node --no-warnings --test "$REPO/scripts/state/tests/config-events.test.mjs"
