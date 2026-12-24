#!/usr/bin/env bash
# evidence: The lifecycle harness fails a second himmel-update.sh run that overruns its wall-clock budget and passes one that meets it.
# verify: feature
# mutate: scripts/vm/lifecycle-update-e2e.sh::lc_fail update-2 budget
# not-shown: A live VirtualBox guest run (https://www.virtualbox.org/manual/), the files vm_stage_tree does not carry, sanity and residue verdicts on a real guest, the release-tarball update route, the macOS lifecycle, the Arch guest and guard enforcement inside a live Claude Code session.
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

[ -f scripts/vm/test-lifecycle-update-e2e.sh ] || fail "scripts/vm/test-lifecycle-update-e2e.sh is absent"
[ -f scripts/vm/lifecycle-update-e2e.sh ] || fail "scripts/vm/lifecycle-update-e2e.sh is absent"
out=$(bash scripts/vm/test-lifecycle-update-e2e.sh 2>&1); rc=$?
printf '%s\n' "$out" | grep -E '^(PASS|FAIL) L4 |^RESULT:'
[ "$rc" -eq 0 ] || fail "the lifecycle suite exited $rc"
printf '%s\n' "$out" | grep -q '^RESULT: 0 failed$' || fail "the suite did not end RESULT: 0 failed"
printf '%s\n' "$out" | grep -q '^PASS L4 budget: elapsed 301 over budget 300 fails' || fail "the over-budget row did not pass"
printf '%s\n' "$out" | grep -q '^PASS L4 budget: elapsed 300 under budget 300 passes' || fail "the within-budget row did not pass"
echo 'EVIDENCE-CLAIM holds'
