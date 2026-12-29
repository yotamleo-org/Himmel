#!/usr/bin/env bash
# Promise: the check 19 rows on touched suites, model runs and the signed yes, part 3 of test-ready-check-g.sh, hold as written.
# selector: names test-ready-check-g.sh test-ready-check-f.sh testlib-ready-check.sh ready-check.sh impacted-suites.sh signed-yes-fixture.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-ready-check-g.sh" --part 3
