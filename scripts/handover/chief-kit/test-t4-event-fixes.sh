#!/usr/bin/env bash
# Offline regressions; helpers use fixture state and no remote transport.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
python3 -I "$HERE/test-owed-service.py" || exit "$?"
source "$HERE/test-chief-wait-stream.sh" || exit "$?"
run_stream_tests "$HERE/test-t4-event-fixes.py" "$@"
