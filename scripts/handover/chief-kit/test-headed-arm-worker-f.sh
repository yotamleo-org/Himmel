#!/usr/bin/env bash
# Promise: the launcher's brake, lane, profile and environment checks run on the pull request.
# selector: names headed-arm-worker.sh test-headed-arm-worker.sh testlib-headed-arm-worker.sh headed-arm.sh worker-claude-launcher.sh worker-start.sh plugin-profiles.mjs plugin-profiles.json chokepoint-seam-guard.sh chokepoints.json fleet-launch.sh usage-preflight.sh guard-worker-cache-ttl.sh guard-worker-context-handoff.sh check-ci.sh quiet-run.sh merge-fork-pr.sh merge-on-green.sh clear-review-marker.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-headed-arm-worker.sh" --part-f
