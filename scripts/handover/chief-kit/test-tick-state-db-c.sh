#!/usr/bin/env bash
# Promise: the state DB hook keeps its markers, its deadline and its gaps as in test-tick-state-db.sh (rows TK12, TK11, TK13, TK15, TK14).
# selector: names test-tick-state-db.sh observe.sh himmel-tmp.sh portable-time.sh tick-test-fixture.sh tick.sh himmel-state.mjs orphan-scan.sh chief-wait.sh owe.sh wake-rules.tsv next-dispatchable.sh gh-quota.sh worktree.sh flock.sh test-upstream-watch.sh status-way.ts himmel-doctor.sh prs.tsv test-tick.sh test-tick-fields.sh timeout-bin.sh queue-lock.sh context-fill.sh worker-burn.sh gh-read.sh ceiling-conformance.sh claude-sessions.sh usage-preflight.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-tick-state-db.sh" --part c
