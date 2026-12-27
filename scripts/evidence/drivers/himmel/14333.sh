#!/usr/bin/env bash
# evidence: the daily audit names unowned work, unfinished branches, unsaved changes and unmoved steps in a made-up checkout, tells the registered chief, and keeps warning while a read fails.
# verify: feature
# mutate: scripts/audits/dropped-work.py::findings.append((2, where, "assign a role with a live holder"))
# not-shown: the real GitHub list (https://cli.github.com/manual/gh_pr_list) and thread census, which stand-ins answer; the daily cron itself; the line on the Status page
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/audits/test-dropped-work.sh ] || fail "no daily audit of dropped work at this ref"
export HIMMEL_TMP_ROOT="$HOME/himmel_tmp"

if ! out="$(bash scripts/audits/test-dropped-work.sh 2>&1)"; then
    printf '%s\n' "$out" | grep '^FAIL dropped-work line' | head -n 3
    fail "a case of the audit fails"
fi
if ! out="$(bash scripts/audits/test-own-limits.sh 2>&1)"; then
    printf '%s\n' "$out" | grep '^FAIL own-limits line' | head -n 3
    fail "a case of the daily run's other audit fails"
fi
echo "1. unowned rows, a pull request without a claim, a branch on no pull request and unsaved changes are counted"
echo "2. the registered chief is told once; a warning nobody received is told later"
echo "3. a failed read is incomplete and warns, and no settings file means not set up"
echo "EVIDENCE-CLAIM holds"
