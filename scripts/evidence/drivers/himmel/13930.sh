#!/usr/bin/env bash
# evidence: a fast-local run that ends red from the kept record names the result step, not the step that read the record.
# verify: fix
# mutate: scripts/cr/impacted-suites.sh::fl_result_rc "$work/fl.cached" || rc=$?
# not-shown: the other ways out of fast-local, which the same suite covers; the step text goes to stderr as the trap writes it, https://www.gnu.org/software/bash/manual/bash.html#Redirections
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
rc=0
out=$(bash scripts/cr/test-impacted-suites-b.sh 2>&1) || rc=$?
grep -F 'FLW' <<< "$out" || fail "the suite printed no FLW row"
grep -qF 'FLW4 a red suite read from the earlier record is named as a result' <<< "$out" || fail "FLW4 did not pass"
[ "$rc" -eq 0 ] || fail "the suite ended with $rc"
echo "EVIDENCE-CLAIM holds"
