#!/usr/bin/env bash
# Promise: the paid plan driver cases hold, apart from test-boat-run.sh so that each suite stays inside the runner's cap.
# selector: names boat-run.sh boat-gates.sh boat-ledger.sh driver-cases.sh test-boat-run.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-boat-run.sh" paid
