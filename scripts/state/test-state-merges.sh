#!/usr/bin/env bash
# Promise: migration 003 keeps rows working and folds each merge just once across feed, backfill and replay.
set -uo pipefail
if [ "$(uname -s)" != Linux ]; then
    echo "SKIP - the state database needs flock and /proc"
    exit 0
fi
exec node --test "$(dirname "$0")/tests/merges.test.mjs"
