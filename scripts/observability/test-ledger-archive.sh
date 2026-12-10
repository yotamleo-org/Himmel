#!/usr/bin/env bash
# Promise: archive cutover preserves every occurrence
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 1
exec node --test "$DIR/tests/ledger-archive.test.mjs"
