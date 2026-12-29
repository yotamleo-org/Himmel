#!/usr/bin/env bash
# Promise: the check 19 rows on the fail ledger, the shard retry and the JS manifests, part 2 of test-ready-check-g.sh, hold as written.
# selector: names test-ready-check-g.sh test-ready-check-f.sh testlib-ready-check.sh ready-check.sh impacted-suites.sh signed-yes-fixture.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-ready-check-g.sh" --part 2
