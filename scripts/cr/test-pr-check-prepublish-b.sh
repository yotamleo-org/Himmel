#!/usr/bin/env bash
# Promise: a change to protected files is left to GitHub only with a judge's signed yes for exactly that version (rows PG of test-pr-check-prepublish.sh).
# selector: names test-pr-check-prepublish.sh pr-check-prepublish.sh tests-github.sh signed-yes-fixture.sh go-gate.sh write-verdict.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-pr-check-prepublish.sh" --part b
