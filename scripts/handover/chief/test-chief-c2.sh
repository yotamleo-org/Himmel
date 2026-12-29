#!/usr/bin/env bash
# Promise: the rows on the load row and the carried manifest, part 2 of test-chief-c.sh, hold as written.
set -uo pipefail
# shellcheck source=scripts/handover/chief/test-chief-c.sh
. "$(dirname "${BASH_SOURCE[0]}")/test-chief-c.sh" --part 2
