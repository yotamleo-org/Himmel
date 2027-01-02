#!/usr/bin/env bash
# Promise: go.sh part b rows (handoff, configured root, repo mac, trust-reviewed, verdict parsing, fix-main-red and trust-path rows) hold as in test-go.sh.
# selector: names test-go.sh go.sh testlib-go.sh testlib-ready-pass.sh portable-timeout.sh testlib-stand-in-program.sh himmel-tmp.sh go-gate.sh go-deliver.sh write-verdict.sh ready-check.sh cr-disposition.sh chain-plan-core.sh delta-class.sh reply-readback.sh append-results.sh rulings-in-force.sh queue-lock.sh launch-record.sh set-impl-family.sh route.mjs deps.py anchor-handoff.sh impacted-suites.sh ledger-append.sh ledger-amend-auth.js clear-review-marker.sh claude-floor.mjs review-round.sh review-default-base.sh required.sh chokepoints.json ci-trust-paths.txt core-paths.txt ticket-id-internal-authors.txt himmel-adopted.json himmel-adapters.json
set -uo pipefail
exec bash "$(dirname "$0")/test-go.sh" --part b
