#!/usr/bin/env bash
# Promise: the second service and the system Bash 3 pool cases run in their own suite.
# selector: names boat-pool.sh test-boat-pool.sh fake-boat-cli.sh fake-instabox.sh .gitleaks.toml test-canon-path.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-boat-pool.sh" compat
