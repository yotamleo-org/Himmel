#!/usr/bin/env bash
# evidence: The worktree in-use probe puts the worktree back at its own path when a SIGTERM, SIGINT or SIGHUP lands between its two renames: the path exists, no probe path is left behind, the signal still ends the caller, and the caller's own traps are the same after a normal return.
# verify: fix
# mutate: scripts/lib/worktree-inuse.sh::_WORKTREE_INUSE_PROBE="$probe"::+1
# not-shown: the lsof answer for a real held directory on the Mac Mini, which needs the operator's station (lsof is documented at https://man.freebsd.org/cgi/man.cgi?query=lsof)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/lib/test-worktree-inuse.sh ] || fail "no worktree-inuse suite at this ref"

echo "1. bash scripts/lib/test-worktree-inuse.sh"
out="$(bash scripts/lib/test-worktree-inuse.sh 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^(FAIL|PASS: T1[23]|Results)' | sed "s#'/[^']*'#'<temp path>'#g"
echo "   exit $rc"

printf '%s\n' "$out" | grep -q '^PASS: T12: SIGTERM between the renames' || fail "the SIGTERM restore case did not run"
[ "$rc" -eq 0 ] || fail "the worktree-inuse suite failed"
printf '%s\n' "$out" | grep -q ' passed, 0 failed$' || fail "the suite did not report a clean pass"
echo "EVIDENCE-CLAIM holds"
