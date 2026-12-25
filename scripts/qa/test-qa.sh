#!/usr/bin/env bash
# Blackbox check suites: selector, verdict contract, sandbox snapshot, model replay, ledger and scorecard. Fixtures only; no Java, no network.
set -uo pipefail
cd "$(dirname "$0")" || exit 1
exec node --test select-verdict.test.mjs model-replay.test.mjs snapshot.test.mjs scorecard.test.mjs reproduce.test.mjs report-registry.test.mjs
