#!/usr/bin/env bash
# evidence: close-sweep.sh and its suite run to a clean pass on a machine with no /proc and BSD seq/ps, because pid liveness and start time come from lib/proc-query.sh instead of /proc.
# not-shown: the close records' proc_start written by session-pid.sh and close-wrapped-worker.sh on a Mac (they still read /proc), and the sibling suites of this macOS port that stay for the next slice
# tools: bash
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../../../.." && pwd)"

echo "== proc-query helper, /proc forced off"
HIMMEL_FORCE_DARWIN=1 bash "$root/scripts/lib/test-proc-query.sh" > /dev/null 2>&1 || fail "test-proc-query.sh does not pass with the portable path forced"

echo "== close-sweep suite, /proc forced off for the helper"
out="$(HIMMEL_FORCE_DARWIN=1 bash "$root/scripts/handover/chief-kit/test-close-sweep.sh" 2>&1)" || true
summary="$(printf '%s\n' "$out" | grep '^test-close-sweep:' | tail -n 1)"
echo "  $summary"
case "$summary" in
    *" 0 failed") ;;
    *) fail "test-close-sweep.sh: ${summary:-no summary line}" ;;
esac
echo "EVIDENCE-CLAIM holds"
