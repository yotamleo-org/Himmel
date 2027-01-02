#!/usr/bin/env bash
# Promise: impacted-suites.sh part d rows (the ranked queue, slot and head lock rows) hold exactly as in test-impacted-suites.sh.
# feature: ci
# selector: names test-impacted-suites.sh impacted-suites.sh anchor-handoff.sh impacted-selection.sh suite-coverage.sh timeout-bin.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-impacted-suites.sh" --part d
