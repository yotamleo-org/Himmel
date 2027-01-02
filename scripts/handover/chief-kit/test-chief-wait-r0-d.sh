#!/usr/bin/env bash
# Promise: the waiter keeps its holds, reviews and sizes as in test-chief-wait-r0.sh (the rows from r0f on).
# selector: names test-chief-wait-r0.sh chief-wait.sh worker-event.sh tick.sh flags.tsv append-results.sh board.mjs size-override.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-chief-wait-r0.sh" --part d
