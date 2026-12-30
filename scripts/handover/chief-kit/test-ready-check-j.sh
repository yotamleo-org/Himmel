#!/usr/bin/env bash
# Promise: ready-check.sh refuses a missing user summary, also under --only 7.
# shellcheck disable=SC2059  # the key prefix is spliced into printf format strings on purpose
# shellcheck disable=SC2015,SC2030,SC2031,SC2034,SC2153,SC2154
KP=HIMMEL
kp=$(printf '%s' "$KP" | tr '[:upper:]' '[:lower:]')
set -uo pipefail
# shellcheck source=tests/testlib-ready-check.sh
. "$(cd "$(dirname "$0")" && pwd)/tests/testlib-ready-check.sh"

reset_stubs
rc=0; out="$(run7)" || rc=$?
check "only 7 clean body: exit 0" "$rc" "0"
contains "only 7 clean body: says PASS" "$out" "COVERAGE-LINT PASS"
notcontains "only 7 clean body: runs no other check" "$out" "[PASS] 1."
contains "only 7 clean body: check 24 passes" "$out" "[PASS] 24. user summary: the body opens with a user summary"

reset_stubs
rc=0; out="$(run)" || rc=$?
contains "24 default summary: the item passes" "$out" "[PASS] 24. user summary: the body opens with a user summary"
notcontains "24 default summary: no failure" "$out" "[FAIL] 24."

reset_stubs
rc=0; out="$(STUB_SUMMARY='' run)" || rc=$?
check "24 no summary: exit 1" "$rc" "1"
contains "24 no summary: the item names the reason" "$out" "[FAIL] 24. user summary: no '## User summary' section"
contains "24 no summary: the template follows, indented seven spaces" "$out" "       ## User summary"
notcontains "24 no summary: the item does not pass" "$out" "[PASS] 24."

reset_stubs
rc=0; out="$(STUB_SUMMARY='' run7)" || rc=$?
check "24 only 7 no summary: exit 1" "$rc" "1"
contains "24 only 7 no summary: the item names the reason" "$out" "[FAIL] 24. user summary: no '## User summary' section"
contains "24 only 7 no summary: says FAIL" "$out" "COVERAGE-LINT FAIL"

reset_stubs
STUB_AUTHOR=app/dependabot; STUB_FILES="package.json"; STUB_PR_TITLE='chore(deps): bump left-pad from 1.0.0 to 1.0.1'
out="$(STUB_SUMMARY='' run)" || true
contains "24 Dependabot dependency-only PR with no summary: not needed" "$out" "[PASS] 24. user summary: not needed"
notcontains "24 Dependabot dependency-only PR with no summary: no failure" "$out" "[FAIL] 24."

reset_stubs
STUB_AUTHOR=yotamleo; STUB_FILES="package.json"
out="$(STUB_SUMMARY='' run)" || true
contains "24 another author's dependency-only PR with no summary: fails" "$out" "[FAIL] 24. user summary: no '## User summary' section"

reset_stubs
STUB_HEAD=deadbeefdeadbeefdeadbeefdeadbeefdeadbeef STUB_UNRESOLVED=3
rc=0; out="$(run7)" || rc=$?
check "only 7 ignores items 1-3: exit 0" "$rc" "0"

echo "---"
if [ "$fails" -eq 0 ]; then
    echo "ALL PASS"
    exit 0
else
    echo "$fails FAILED"
    exit 1
fi
