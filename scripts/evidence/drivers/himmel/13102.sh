#!/usr/bin/env bash
# verify: feature
# evidence: A builder can try an install change from the unpushed worktree: the recipe is red when a first run stops halfway or a project's second run leaves files uncommitted, green when the installer refuses before it changes anything, puts the machine away, and the final check says whether the install files of a head were tried.
# mutate: scripts/vm/try-install-guest.sh::check "a first run that stops has changed nothing"
# not-shown: a real install on a real VirtualBox guest (https://www.virtualbox.org/manual/) with a real Claude Code from npm (https://docs.npmjs.com/cli/commands/npm-install); here npm, claude, the installer and the machine loop are stand-ins. The PR text has the real run.
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/vm/test-try-install.sh ] || fail "no install recipe at this ref"

echo "bash scripts/vm/test-try-install.sh"
out="$(bash scripts/vm/test-try-install.sh 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^(PASS|FAIL|try-install:)'
echo "exit $rc"
for row in "guest: an installer that refuses before it changes anything is green" "guest: an install that stops halfway is red" \
    "guest: a project left uncommitted by the second run is red" "host: the machine is started, used and put away" \
    "check: a run on the uncommitted edits counts for the commit of them" "check: a later install edit is not tried"; do
    printf '%s\n' "$out" | grep -qxF "PASS $row" || fail "no passing row: $row"
done
[ "$rc" -eq 0 ] || fail "the install recipe suite failed"

echo "EVIDENCE-CLAIM holds"
