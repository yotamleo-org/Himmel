#!/usr/bin/env bash
# Promise: impacted-suites.sh part c rows (the record check, the record gate and the lock wait rows) hold exactly as in test-impacted-suites.sh.
# feature: ci
# selector: names test-impacted-suites.sh impacted-suites.sh anchor-handoff.sh impacted-selection.sh suite-coverage.sh timeout-bin.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-impacted-suites.sh" --part c
