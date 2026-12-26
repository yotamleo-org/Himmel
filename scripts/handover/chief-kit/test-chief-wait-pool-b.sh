#!/usr/bin/env bash
# Promise: the pool wake rows from the real dispatcher on hold exactly as in test-chief-wait-pool.sh.
# selector: names chief-wait.sh next-dispatchable.sh readiness.sh tick.sh test-chief-wait-pool.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-chief-wait-pool.sh" --part b
