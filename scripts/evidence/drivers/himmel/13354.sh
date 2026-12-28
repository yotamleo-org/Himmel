#!/usr/bin/env bash
# evidence: The pause test of the paid-call launcher passes when the call starts 7 seconds late.
# not-shown: a real busy computer, the other two repaired tests, whose ends changed after fa2c903d where they were shown, and the rest of the file, which run under https://nodejs.org/api/test.html
# verify: fix
# mutate: scripts/api-lane/testlib-claude-api.mjs::while (!ready() && child.exitCode === null
# billed-exempt: runs the launcher's own test against a stub; no model call is made
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "EVIDENCE-SETUP $1"; exit 2; }

cd "${EVIDENCE_REPO:?}" || setup "no checkout"
sh=scripts/api-lane/claude-api.sh
d="$(mktemp -d "${TMPDIR:?}/13354.XXXXXX")" || setup "no scratch" # prim-ok: the driver runs alone in the sandbox, without the shared lib
cp "$sh" "$d/sh" || setup "no copy"
trap 'cp "$d/sh" "$sh"; rm -rf "$d"' EXIT

awk 'index($0, "CADENCE_USAGE_LANE=api fleet_launch_commit") == 1 { print "sleep 7"; hit = 1 } { print }
    END { exit hit ? 0 : 1 }' "$d/sh" > "$sh" || setup "the line to change is gone"

node --test-name-pattern='managed API commitment is visible to pause' --test-reporter=tap scripts/api-lane/claude-api.test.mjs > "$d/out" 2>&1
rc=$?
grep -E "^(not )?ok |^ +error: 'stub call started" "$d/out" | head -n 2
grep -qE '^# (pass|fail) 1$' "$d/out" || setup "the test did not run"
if [ "$rc" -ne 0 ]; then
    grep -q 'stub call started only after commitment' "$d/out" || setup "the test is red for another reason"
    fail "the test is red when the call starts late"
fi
echo "EVIDENCE-CLAIM holds"
