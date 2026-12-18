#!/usr/bin/env bash
# Promise: status-drift part c rows (the version drift and focus-refresh rows) hold exactly as in test-status-drift.sh.
# selector: names status-drift.sh status-sweep.sh worker-jira-status.sh ticket-hold.sh focus-refresh.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-status-drift.sh" --part c
