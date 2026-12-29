#!/usr/bin/env bash
# Promise: the HB, TK, RD and PL rows of test-chief-wait-duty.sh keep running in CI, in their own suite so neither half nears the 600 s cap.
# selector: names chief-wait.sh chief-duty-sweep.sh wake-rules.tsv chief-wait-stream.py proof-launch.sh tick.sh waiter.md judge.md prs.json runs.json fleet.json
set -u
DUTY_PART=b
# shellcheck source=scripts/handover/chief-kit/test-chief-wait-duty.sh
. "$(cd "$(dirname "$0")" && pwd)/test-chief-wait-duty.sh"
