#!/usr/bin/env bash
# verify: fix
# evidence: builder-vm-loop.sh sends the staged bytes it scanned, refuses to delete or copy through a guest link, gives a raced stale lock one owner, fences the clone source image, cleans a failed copy off a registered VM, and refuses a password inside a .npmrc registry URL.
# mutate: scripts/vm/builder-vm-loop.sh::PUSH_WROTE=1
# not-shown: a real VirtualBox or Tart guest and the real vm-lease.sh, replaced by a fake VBoxManage, lease, guest-exec and ssh that run the guest in a local folder (https://www.virtualbox.org/manual/).
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/vm/test-builder-vm-loop.sh ] || fail "no builder-vm-loop suite at this ref"
[ -f scripts/lib/test-vm-guest-excludes.sh ] || fail "no vm-guest-excludes suite at this ref"

echo "1. bash scripts/vm/test-builder-vm-loop.sh;"
out="$(bash scripts/vm/test-builder-vm-loop.sh 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^(FAIL |builder-vm-loop: [0-9]+ passed)' | sed 's/$/;/'
echo "   exit $rc;"

for row in "sync: a token typed in after the scan does not reach the guest" "sync: the guest holds the bytes that were scanned" \
    "sync: no delete goes through a guest folder swapped for a link" "sync: a guest link in place of a folder refuses the sync (exit 3)" \
    "lock: a stale lock reclaimed by racing verbs has one owner" "start: a source image missing from vms.json is refused (exit 3)" \
    "start: a clone made from another source is not reused (exit 3)" "start: a failed copy on a registered VM removes the partial copy" \
    "start: a failed cleanup on a registered VM keeps the session, slot and lease for stop" \
    "sync: a password inside a registry URL in a tracked .npmrc refuses" "lib: the header names every exit code"; do
    printf '%s\n' "$out" | grep -qxF "PASS $row" || fail "no passing row: $row"
done
[ "$rc" -eq 0 ] || fail "the builder-vm-loop suite failed"

echo "2. bash scripts/lib/test-vm-guest-excludes.sh;"
out="$(bash scripts/lib/test-vm-guest-excludes.sh 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^(FAIL|RESULT)' | sed '/^FAIL/s/ (rc=.*//; /^FAIL/s/:.*//; s/$/;/'
echo "   exit $rc;"
printf '%s\n' "$out" | grep -qF "PASS T8f loop profile: a password inside a registry URL in .npmrc is found (host and guest agree)" \
    || fail "no passing row: T8f"
bad="$(printf '%s\n' "$out" | grep -E '^FAIL ')"
if [ "$(ulimit -f)" != unlimited ]; then
    echo "   T7f and T7n write a tar of the whole checkout, over this sandbox's $(ulimit -f) KB file cap;"
    bad="$(printf '%s\n' "$bad" | grep -vE '^FAIL T7[fn] ')"
fi
[ -z "$bad" ] || fail "the vm-guest-excludes suite failed"
{ [ "$rc" -eq 0 ] || printf '%s\n' "$out" | grep -qxE 'RESULT: [12] failure\(s\)'; } || fail "the vm-guest-excludes suite failed"
echo "EVIDENCE-CLAIM holds"
