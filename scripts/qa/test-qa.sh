#!/usr/bin/env bash
# Blackbox check suites: selector, verdict contract, sandbox snapshot, model replay, ledger and scorecard. Fixtures only; no Java, no network.
set -uo pipefail
cd "$(dirname "$0")" || exit 1
set -- *.test.mjs
[ -e "$1" ] || { echo "FAIL no *.test.mjs file in $PWD"; exit 1; }
exec node --test "$@"
