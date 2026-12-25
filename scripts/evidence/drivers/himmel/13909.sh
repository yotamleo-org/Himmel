#!/usr/bin/env bash
# evidence: A session start planned three days ahead as a crontab entry does not launch on day one or two, launches on the planned day and then removes its entry; a start planned within the next day launches at its time.
# not-shown: a real crontab or cron firing the entry, and a real session
# mutate: scripts/handover/arm-resume.sh::-ge $((TARGET_EPOCH - 2700))
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"

echo "1. bash scripts/handover/test-arm-resume-cron.sh"
out="$(bash scripts/handover/test-arm-resume-cron.sh 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^(FAIL|PASS u:|PASS all)'
echo "   exit $rc"

printf '%s\n' "$out" | grep -q '^FAIL u:' && fail "a planned-start row failed"
[ "$(printf '%s\n' "$out" | grep -c '^PASS u:')" -eq 6 ] || fail "the six planned-start rows did not all run"
echo "EVIDENCE-CLAIM holds"
