#!/usr/bin/env bash
# Promise: Telemetry database regressions propagate a failing suite exit status.
# Platform guard (posix-bash): POSIX bash 3.2+.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
exec node --test tests/telemetry.test.mjs tests/backup.test.mjs tests/ingest-jsonl.test.mjs tests/read-ui.test.mjs
