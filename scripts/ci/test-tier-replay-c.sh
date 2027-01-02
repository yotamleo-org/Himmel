#!/usr/bin/env bash
# selector: tree-scan
# Promise: every catch of the recorded runs is selected by the impacted list and the tree scans (a part of test-tier-replay.sh).
# feature: ci
# selector: names test-tier-replay.sh tier-replay.sh scripts/ci/test-tier-replay.sh scripts/ci/tier-replay.sh suite-tiers.tsv test-ws5-invariants.sh test-run-shell-tests.sh test-mock-hook-smoke.sh tree-invariant-suites.txt scripts/ci/suite-tiers.tsv scripts/parity/test-ws5-invariants.sh scripts/ci/test-run-shell-tests.sh scripts/testing/test-mock-hook-smoke.sh scripts/ci/tree-invariant-suites.txt
set -uo pipefail
exec bash "$(dirname "$0")/test-tier-replay.sh" --part c
