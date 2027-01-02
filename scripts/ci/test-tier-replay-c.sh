#!/usr/bin/env bash
# selector: tree-scan
# Promise: every catch of the recorded runs is selected by the impacted list and the tree scans (a part of test-tier-replay.sh).
# feature: ci
set -uo pipefail
exec bash "$(dirname "$0")/test-tier-replay.sh" --part c
