#!/usr/bin/env bash
# Promise: the waiter keeps its holds, sizes and re-arm rows as in test-chief-wait-r0.sh (the last rows).
# selector: names test-chief-wait-r0.sh chief-wait.sh worker-event.sh tick.sh flags.tsv append-results.sh board.mjs size-override.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-chief-wait-r0.sh" --part c
