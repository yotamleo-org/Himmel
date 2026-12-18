#!/usr/bin/env bash
# evidence: ship-loop-measure.py splits NO-GOs into pushed and unpushed heads and reports the per-rung waste figures M43, M44 and M47
# verify: feature
# mutate: scripts/ci/ship-loop-measure.py:877
# not-shown: the live GitHub read, stubbed by fixtures (https://cli.github.com/manual/gh_api)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
tool=scripts/ci/ship-loop-measure.py
[ -f "$tool" ] || fail "no ship-loop metric at this ref"

echo "1. the metric names the unpushed split and the M43, M44 and M47 keys"
for key in nogo_unpushed nogo_head_ci_runs critic_rounds_on_red fix_head_judge; do
    grep -qF "$key" "$tool" || fail "the metric has no $key"
done

echo "2. bash scripts/ci/test-ship-loop-measure.sh"
out="$(bash scripts/ci/test-ship-loop-measure.sh 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^FAIL' | head -5
echo "   exit $rc"
[ "$rc" -eq 0 ] || fail "the ship-loop-measure suite failed"
printf '%s\n' "$out" | grep -qE '^PASS M40 one PR with a NO-GO on a pushed head' || fail "the M40 row did not run"
echo "EVIDENCE-CLAIM holds"
