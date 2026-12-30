#!/usr/bin/env bash
# Promise: a suite no machine runs is skipped only with a judge's signed line for exactly that version (rows RS, RM, RE and RN of test-pr-check-prepublish.sh).
# selector: names test-pr-check-prepublish.sh pr-check-prepublish.sh tests-github.sh signed-yes-fixture.sh go-gate.sh write-verdict.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-pr-check-prepublish.sh" --part c
