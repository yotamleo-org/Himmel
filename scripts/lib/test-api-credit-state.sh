#!/usr/bin/env bash
# credit fixtures plus API bank integration, no secrets or network.
# Platform guard: local filesystem accounting; Linux verified.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
exec bash "$REPO/scripts/lib/js-tests-end.sh" -- node --test "$REPO/scripts/lib/api-credit-state.test.mjs" "$REPO/scripts/lib/api-roles.test.mjs"
