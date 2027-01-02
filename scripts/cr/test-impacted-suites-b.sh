#!/usr/bin/env bash
# Promise: impacted-suites.sh part b rows (the fast-local plan, runner and record rows) hold exactly as in test-impacted-suites.sh.
# selector: names test-impacted-suites.sh impacted-suites.sh anchor-handoff.sh impacted-selection.sh suite-coverage.sh timeout-bin.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-impacted-suites.sh" --part b
