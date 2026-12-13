#!/usr/bin/env bash
# billed-exempt: checks _suite_timeout_for entry for offline test-claude-api.sh, makes no billed call
# evidence: the suite runner gives four slow suites a per-attempt Linux cap of at least 900 seconds.
# not-shown: the Darwin doubling of each cap, and how long the four suites take on a hosted runner
set -u

runner=scripts/ci/run-shell-tests.sh
[ -f "$runner" ] || { echo "setup: $runner is absent"; exit 2; }
fn="$(awk '/^_suite_timeout_for\(\) \{/{f=1} f{print} f && /^}/{exit}' "$runner")"
[ -n "$fn" ] || { echo "setup: no _suite_timeout_for in $runner"; exit 2; }
eval "$fn"
# shellcheck disable=SC2329 # called by the eval-defined _suite_timeout_for
uname() { printf 'Linux\n'; }
export SUITE_TIMEOUT=600 SUITE_TIMEOUT_EXPLICIT=''

bad=""
for s in scripts/handover/chief-kit/test-gen-briefs.sh scripts/evidence/test-gate.sh \
    scripts/handover/test-merge-on-green-b.sh scripts/api-lane/test-claude-api.sh; do
    cap="$(_suite_timeout_for "$s")"
    echo "$s -> ${cap}s"
    [ "$cap" -ge 900 ] 2>/dev/null || bad="$bad ${s##*/}=${cap}s"
done

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
