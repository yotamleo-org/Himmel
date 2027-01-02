#!/usr/bin/env bash
# selector: tree-scan
# Promise: a demoted suite that CI skips anyway changes only the tier floor, and a relative --tiers path is read from the caller's folder (a part of test-tier-replay.sh).
# feature: ci
set -uo pipefail
exec bash "$(dirname "$0")/test-tier-replay.sh" --part b
