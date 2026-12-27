#!/usr/bin/env bash
# evidence: the daily audit finds private account details in a made-up repository and its pull requests, reports only where they are, and never calls a short read clean.
# verify: feature
# mutate: scripts/audits/own-limits.py::return 2 if scan.missing else int(bool(new))
# not-shown: the real GitHub API (https://docs.github.com/en/rest), which a stand-in answers; a real rules file; the daily cron itself; the line on the Status page
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/audits/test-own-limits.sh ] || fail "no daily audit of private account details at this ref"
export HIMMEL_TMP_ROOT="$HOME/himmel_tmp"

if ! out="$(bash scripts/audits/test-own-limits.sh 2>&1)"; then
    printf '%s\n' "$out" | grep '^FAIL own-limits line' | head -n 3
    fail "a case of the audit fails"
fi
if ! out="$(bash scripts/audits/test-dropped-work.sh 2>&1)"; then
    printf '%s\n' "$out" | grep '^FAIL dropped-work line' | head -n 3
    fail "a case of the daily run and its notice to the chief fails"
fi
echo "1. matches in files, pull requests, discussions and history are counted by place, the words never printed"
echo "2. a delivered finding is not repeated; a missing or broken rules file and a short read are incomplete"
echo "3. with no rules file ever set up it says not set up"
echo "EVIDENCE-CLAIM holds"
