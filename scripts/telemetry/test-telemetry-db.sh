#!/usr/bin/env bash
# Platform guard (posix-bash): POSIX bash 3.2+.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
exec node --test tests/telemetry.test.mjs
