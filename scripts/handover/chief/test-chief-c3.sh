#!/usr/bin/env bash
# Promise: the rows on carried worker tokens and the orphan scan, part 3 of test-chief-c.sh, hold as written.
set -uo pipefail
# shellcheck source=scripts/handover/chief/test-chief-c.sh
. "$(dirname "${BASH_SOURCE[0]}")/test-chief-c.sh" --part 3
