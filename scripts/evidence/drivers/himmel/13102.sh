#!/usr/bin/env bash
# verify: feature
# evidence: builder-vm-loop.sh takes one lease, stages an unpushed worktree (edits and untracked files, never secrets) into a kept-alive guest, re-syncs only the delta, runs a failing then a passing command with the exact exit codes, and drops the lease on stop or a staging failure; it refuses the primary checkout and a worktree on main.
# mutate: scripts/vm/builder-vm-loop.sh:123
# not-shown: a real VirtualBox or Tart guest and the real vm-lease.sh, replaced by a fake lease, guest-exec and ssh that run the guest in a local folder (https://tart.run/).
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/vm/test-builder-vm-loop.sh ] || fail "no builder-vm-loop suite at this ref"

echo "1. bash scripts/vm/test-builder-vm-loop.sh"
out="$(bash scripts/vm/test-builder-vm-loop.sh 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^(FAIL|builder-vm-loop:)'
echo "   exit $rc"

[ "$rc" -eq 0 ] || fail "the builder-vm-loop suite failed"
printf '%s\n' "$out" | grep -q ' passed, 0 failed$' || fail "the suite did not report a clean pass"
echo "EVIDENCE-CLAIM holds"
