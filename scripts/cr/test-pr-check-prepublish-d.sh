#!/usr/bin/env bash
# Promise: what GitHub leaves out goes to a test machine, and nothing starts on this computer for it (rows LP of test-pr-check-prepublish.sh).
# selector: names test-pr-check-prepublish.sh pr-check-prepublish.sh tests-github.sh signed-yes-fixture.sh go-gate.sh write-verdict.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-pr-check-prepublish.sh" --part left-out
