#!/usr/bin/env bash
# verify: feature
# evidence: builder-vm-loop.sh start without --vm takes its own himmel-bvl clone, a second session takes the other slot, sync sends a mode change and a dangling link, a tracked secret name refuses, and sync past the session limit exits 4.
# mutate: scripts/vm/builder-vm-loop.sh::if slot_claim "himmel-bvl-$n" "$session" "$limit"; then vm="himmel-bvl-$n"; break; fi
# not-shown: a real VirtualBox or Tart guest and the real vm-lease.sh, replaced by a fake VBoxManage, lease, guest-exec and ssh that run the guest in a local folder (https://www.virtualbox.org/manual/).
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/vm/test-builder-vm-loop.sh ] || fail "no builder-vm-loop suite at this ref"

echo "1. bash scripts/vm/test-builder-vm-loop.sh"
out="$(bash scripts/vm/test-builder-vm-loop.sh 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^(FAIL|builder-vm-loop:)'
echo "   exit $rc"

for row in "start: the first clone is himmel-bvl-1" "start: second session takes the other slot" "sync: mode change is sent" \
    "sync: dangling link is sent as a link" "start: a tracked secret name refuses" "limit: sync after it exits 4"; do
    printf '%s\n' "$out" | grep -qxF "PASS $row" || fail "no passing row: $row"
done
[ "$rc" -eq 0 ] || fail "the builder-vm-loop suite failed"
echo "EVIDENCE-CLAIM holds"
