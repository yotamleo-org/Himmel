#!/usr/bin/env bash
# Promise: the rows on the fail ledger, the shard retry and the JS manifests, part 2 of test-ready-check-g.sh, hold as written.
set -uo pipefail
# shellcheck source=scripts/handover/chief-kit/test-ready-check-g.sh
. "$(dirname "${BASH_SOURCE[0]}")/test-ready-check-g.sh" --part 2
