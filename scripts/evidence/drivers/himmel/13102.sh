#!/usr/bin/env bash
# verify: feature
# evidence: The live-target router names full_vm for a scripts/vm/ path whose ticket is recorded as sandbox, so a record cannot lower a change to a machine, and names nothing for a docs-only change.
# mutate: scripts/verify/live-target.mjs::for (const [name, paths] of found) add(name
# not-shown: the recorded target read from a real state database, replaced here by --recorded, and the machine pick (https://nodejs.org/api/child_process.html).
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/verify/live-target.mjs ] || fail "no live-target router at this ref"

echo "1. route a scripts/vm/ change on a ticket recorded as sandbox"
vm="$(node scripts/verify/live-target.mjs route --key DEMO-1 --recorded sandbox --changed-file scripts/vm/launch-guest.sh --json)"
rc=$?
echo "   exit $rc $vm"
[ "$rc" -eq 0 ] || fail "the router exited $rc on a scripts/vm/ path"
[ "$(printf '%s' "$vm" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>console.log(JSON.parse(s).required.map(r=>r.target).join(",")))')" = "full_vm" ] || fail "a scripts/vm/ path did not need full_vm"

echo "2. route a docs-only change on a ticket recorded as full_vm"
docs="$(node scripts/verify/live-target.mjs route --key DEMO-1 --recorded full_vm --changed-file docs/guide.md --json)"
rc=$?
echo "   exit $rc $docs"
[ "$rc" -eq 0 ] || fail "the router exited $rc on a docs-only change"
[ "$(printf '%s' "$docs" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>console.log(JSON.parse(s).required.length))')" = "0" ] || fail "a docs-only change needed a machine"

echo "EVIDENCE-CLAIM holds"
