#!/usr/bin/env bash
# Promise: the waiter wraps and wakes as in test-chief-wait-r0.sh (the rows 10901-r2 and r0a to r0e).
# selector: names test-chief-wait-r0.sh chief-wait.sh worker-event.sh tick.sh flags.tsv append-results.sh board.mjs size-override.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-chief-wait-r0.sh" --part c
