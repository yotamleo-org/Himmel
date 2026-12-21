#!/usr/bin/env bash
# Promise: the unified overlay reader keeps a differing config.json and legacy source loud instead of silently picking one.
# Platform guard: local filesystem reads only; Linux verified.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
exec node --test "$REPO/scripts/lib/unified-overlay.test.mjs"
