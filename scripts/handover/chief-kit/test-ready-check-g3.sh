#!/usr/bin/env bash
# Promise: the rows on touched suites, model runs and the signed yes, part 3 of test-ready-check-g.sh, hold as written.
set -uo pipefail
# shellcheck source=scripts/handover/chief-kit/test-ready-check-g.sh
. "$(dirname "${BASH_SOURCE[0]}")/test-ready-check-g.sh" --part 3
