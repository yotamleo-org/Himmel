#!/usr/bin/env bash
# Promise: the real helper ends at the deadline and its evidence says how far it came (a part of test-interaction-call.sh).
# feature: ci
# selector: names test-interaction-call.sh interaction-call.sh interaction-gate.sh himmel-tmp.sh portable-time.sh handover-path.sh timeout-bin.sh flock.sh current-base-interaction.sh scripts/lib/test-interaction-call.sh scripts/lib/interaction-call.sh scripts/lib/interaction-gate.sh scripts/lib/himmel-tmp.sh scripts/lib/portable-time.sh scripts/lib/handover-path.sh scripts/lib/timeout-bin.sh scripts/lib/flock.sh scripts/handover/chief-kit/current-base-interaction.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-interaction-call.sh" --part c
