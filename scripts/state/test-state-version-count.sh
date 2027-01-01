#!/usr/bin/env bash
# Promise: the hourly version count passes VC1 to VC8 with their lettered rows: feed, database, reader and the import of the old trend file.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
for tool in flock timeout bun; do
  command -v "$tool" >/dev/null 2>&1 || { echo "SKIP - the version count tests need $tool"; exit 0; }
done
[ "${HIMMEL_JS_JOBS_RUN:-}" = 1 ] || exec bash "$REPO/scripts/lib/js-tests-end.sh" -- node --test --test-concurrency=1 "$REPO/scripts/state/tests/version-count.test.mjs"
echo "SKIP - version-count.test.mjs runs in the JS job"
