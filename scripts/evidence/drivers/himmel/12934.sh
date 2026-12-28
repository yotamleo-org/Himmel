#!/usr/bin/env bash
# evidence: tmp-reap keeps a temp dir that a systemd user unit or drop-in under XDG_DATA_HOME names, and still reads ~/.local/share/systemd/user drop-ins when XDG_DATA_HOME points elsewhere or at the same dir, while an unreferenced dead dir is reaped.
# not-shown: a real systemd user manager reading these units; the unit files are synthetic
# mutate: scripts/tmp-reap.sh:492
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/test-tmp-reap-budget.sh ] || fail "no tmp-reap budget suite at this ref"

echo "1. bash scripts/test-tmp-reap-budget.sh"
out="$(bash scripts/test-tmp-reap-budget.sh 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E 'XDG_DATA_HOME|local/share|^FAIL|^all passed|failed$|^SKIP'
echo "   exit $rc"

printf '%s\n' "$out" | grep -q '^SKIP' && fail "the suite skipped on this host, so nothing was checked"
[ "$rc" -eq 0 ] || fail "the tmp-reap budget suite failed"
for row in \
    'ok - a dir a .service under XDG_DATA_HOME names survives' \
    'ok - a dir a drop-in under XDG_DATA_HOME names survives' \
    'ok - a .local/share drop-in survives when XDG_DATA_HOME is elsewhere' \
    'ok - a .local/share drop-in survives when XDG_DATA_HOME equals it'; do
    printf '%s\n' "$out" | grep -qxF "$row" || fail "missing row: $row"
done
echo "EVIDENCE-CLAIM holds"
