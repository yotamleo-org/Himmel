#!/usr/bin/env bash
# Promise: the waiter relays READY, MERGED and WRAPPED of a worker itself as in test-chief-wait-r0.sh (the rows with the auto GO switch).
# selector: names test-chief-wait-r0.sh chief-wait.sh worker-event.sh tick.sh flags.tsv append-results.sh board.mjs size-override.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-chief-wait-r0.sh" --part b
