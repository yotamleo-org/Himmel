#!/usr/bin/env bash
# Promise: the tick prints its tracker, plan-index, OpenRouter cost and READY!stale fields as in test-tick-b.sh.
# selector: names test-tick-b.sh test-tick.sh chokepoint-seam-guard.sh claude-sessions.sh orphan-loops.sh tick-test-fixture.sh portable-time.sh canon-path.sh board.mjs tick.sh queue-latency.sh tracker.py plan-index-launch.sh openrouter-cost.sh usage-monitor.sh chief-wait.sh live-state.sh owe.sh jira-comments-stub.sh pr_remainder.py owed-events.py ticket-status.sh HIMMEL.versions.tsv test-tick-fields.sh timeout-bin.sh queue-lock.sh context-fill.sh worker-burn.sh gh-read.sh ceiling-conformance.sh usage-preflight.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-tick-b.sh" --part b
