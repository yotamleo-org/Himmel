#!/usr/bin/env bash
# Promise: status-drift part b rows (the hold, release and mirror drift rows) hold exactly as in test-status-drift.sh.
# selector: names status-drift.sh status-sweep.sh worker-jira-status.sh ticket-hold.sh drift-summary.mjs
set -uo pipefail
exec bash "$(dirname "$0")/test-status-drift.sh" --part b
