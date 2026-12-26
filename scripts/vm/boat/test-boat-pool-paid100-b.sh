#!/usr/bin/env bash
# Promise: the 100 dollar plan rows for limits, day and waits hold exactly as in test-boat-pool.sh.
# selector: names boat-pool.sh boat-gates.sh boat-ledger.sh test-boat-pool.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-boat-pool.sh" paid100-b
