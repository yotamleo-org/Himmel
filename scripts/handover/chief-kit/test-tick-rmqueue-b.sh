#!/usr/bin/env bash
# Promise: the tick names replayed and blocked rulings and reads the release of the chief doc as in test-tick-rmqueue.sh.
# selector: names test-tick-rmqueue.sh tick.sh portable-time.sh testlib-config-isolation.sh queue-lock.sh context-fill.sh ceiling-conformance.sh claude-sessions.sh usage-preflight.sh wake-rules.py state-golden.json chief-wait.sh wake-rules.tsv prim.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-tick-rmqueue.sh" --part b
