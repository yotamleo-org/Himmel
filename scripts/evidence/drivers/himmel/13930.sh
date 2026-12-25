#!/usr/bin/env bash
# evidence: a fast-local run that ends red from the kept record names the result step, not the step that read the record.
# verify: fix
# mutate: scripts/cr/impacted-suites.sh::fl_result_rc "$work/fl.cached" || rc=$?
# not-shown: the other ways out of fast-local, which the same suite covers; the step text goes to stderr as the trap writes it, https://www.gnu.org/software/bash/manual/bash.html#Redirections
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
out=$(bash scripts/cr/test-impacted-suites.sh 2>&1) || true
grep -F 'FLW' <<< "$out" || fail "the suite printed no FLW row"
grep -qF 'FLW4 a red suite read from the earlier record is named as a result' <<< "$out" || fail "FLW4 did not pass"
echo "EVIDENCE-CLAIM holds"
