#!/usr/bin/env bash
# Promise: status-drift part d rows (the delivered-ticket and many-candidate rows) hold exactly as in test-status-drift.sh.
# selector: names status-drift.sh status-sweep.sh worker-jira-status.sh ticket-hold.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-status-drift.sh" --part d
