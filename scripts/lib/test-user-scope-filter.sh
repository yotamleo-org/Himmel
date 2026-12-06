#!/usr/bin/env bash
# user-scope-filter skill scan: dot-prefixed entries are ignored, no network.
# Platform guard: local filesystem only; Linux verified.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
exec node --test "$REPO/scripts/lib/user-scope-filter.test.mjs"
