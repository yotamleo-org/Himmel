#!/usr/bin/env bash
# Promise: ready-check.sh names what blocks a merge and refuses an unsigned core change.
# shellcheck disable=SC2059  # the key prefix is spliced into printf format strings on purpose
# shellcheck disable=SC2015,SC2030,SC2031,SC2034,SC2153,SC2154
KP=HIMMEL
kp=$(printf '%s' "$KP" | tr '[:upper:]' '[:lower:]')
set -uo pipefail
# shellcheck source=tests/testlib-ready-check.sh
. "$(cd "$(dirname "$0")" && pwd)/tests/testlib-ready-check.sh"

rc=0; out="$(cd "$REPO" && HIMMEL_REPO="$REPO" bash "$SCRIPT" --only 6 "$PR" 2>&1)" || rc=$?
check "only 6 refused: exit 2" "$rc" "2"

adopter_checks='{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"build","integration_id":15368},{"context":"deploy-gate","integration_id":999}]}}'
reset_stubs
STUB_MSS=BLOCKED
rc=0; out="$(STUB_REQ_RULES="[$adopter_checks]" run)" || rc=$?
check "11356-names-missing-required: exit 1" "$rc" "1"
contains "11356-names-missing-required: item 1 fails" "$out" "[FAIL] 1."
contains "11356-names-missing-required: names the check that never reported" "$out" "blocked by: required check deploy-gate never reported at the head"
notcontains "11356-names-missing-required: a green required check is not named" "$out" "blocked by: required check build"

reset_stubs
STUB_MSS=BLOCKED
rc=0; out="$(STUB_OR_RD=REVIEW_REQUIRED STUB_REQ_RULES="[$adopter_checks,{\"type\":\"pull_request\",\"parameters\":{\"required_approving_review_count\":2,\"require_code_owner_review\":true,\"require_last_push_approval\":false,\"required_review_thread_resolution\":false}}]" \
    STUB_ROLLUP='[{"name":"build","status":"COMPLETED","conclusion":"SUCCESS"},{"name":"deploy-gate","status":"COMPLETED","conclusion":"SUCCESS"}]' run)" || rc=$?
check "11356-names-owed-review: exit 1" "$rc" "1"
contains "11356-names-owed-review: names the owed review and its rule" "$out" "blocked by: review owed (reviewDecision=REVIEW_REQUIRED; main requires 2 approving reviews, a code-owner review)"
notcontains "11356-names-owed-review: green required checks are not named" "$out" "blocked by: required check"

reset_stubs
STUB_MSS=BLOCKED
rc=0; out="$(STUB_REQ_RULES='[{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"build"},{"context":"security/snyk (yotamleo)"}]}}]' \
    STUB_ROLLUP='[{"name":"build","status":"COMPLETED","conclusion":"SUCCESS"},{"context":"security/snyk (yotamleo)","state":"ERROR"}]' run)" || rc=$?
check "11356-names-nongating-required: exit 1" "$rc" "1"
contains "11356-names-nongating-required: names the required non-gating context" "$out" "blocked by: required check security/snyk (yotamleo)=ERROR — listed non-gating, but main requires it"

reset_stubs
STUB_MSS=BLOCKED
rc=0; out="$(STUB_OR_BASE_HEAD=0000000000000000000000000000000000000001 STUB_REQ_RULES="[$adopter_checks]" run)" || rc=$?
check "11356-head-moved: exit 1" "$rc" "1"
contains "11356-head-moved: a moved head names no blocker" "$out" "blocked by: unknown (the PR head moved during the read)"
notcontains "11356-head-moved: no check is attributed" "$out" "blocked by: required check"

reset_stubs
STUB_MSS=BLOCKED
rc=0; out="$(STUB_OR_BASE_HEAD='' STUB_REQ_RULES="[$adopter_checks]" run)" || rc=$?
check "11356-head-unreadable: exit 1" "$rc" "1"
contains "11356-head-unreadable: an empty head reads as unreadable, not moved" "$out" "blocked by: unknown (the PR head is unreadable)"

reset_stubs
STUB_MSS=BLOCKED
rc=0; out="$(STUB_OR_RULES_FAIL=1 STUB_OR_RD=REVIEW_REQUIRED STUB_UNRESOLVED=2 run)" || rc=$?
check "11356-set-unreadable: exit 1" "$rc" "1"
contains "11356-set-unreadable: says the required set is unreadable" "$out" "blocked by: unknown (the required checks of main are unreadable"
contains "11356-set-unreadable: still names the owed review" "$out" "blocked by: review owed (reviewDecision=REVIEW_REQUIRED"
contains "11356-set-unreadable: still names the threads, as a possible blocker" "$out" "may block: 2 unresolved review thread(s)"

reset_stubs
STUB_MSS=BLOCKED
rc=0; out="$(STUB_UNRESOLVED=1 STUB_REQ_RULES='[{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"build"}]}}]' run)" || rc=$?
check "11356-threads-only: exit 1" "$rc" "1"
contains "11356-threads-only: the thread is a possible blocker" "$out" "may block: 1 unresolved review thread(s)"
contains "11356-threads-only: the unexplained BLOCKED still gets the fallback" "$out" "blocked by: no unmet required check or review found"

C23_LIST="$tmp/core23-list"
printf '%s\n' scripts/handover/chief-kit/go.sh > "$C23_LIST"
C23_P=HIMMEL; K1="$C23_P-100"; K2="$C23_P-200"
C23_LOG="$tmp/core23.log"
export HIMMEL_JIRA_MIRROR="$tmp/mirror23"
mkdir -p "$HIMMEL_JIRA_MIRROR"
c23() { STUB_CORE_LIST="$C23_LIST" STUB_CORE_LOG="$C23_LOG" run; }

reset_stubs; : > "$C23_LOG"
STUB_FILES="scripts/handover/chief-kit/go.sh"
rc=0; out="$(c23)" || rc=$?
contains "23 core path, no spec: the item fails and names the path" "$out" "[FAIL] 23. core: $K1 scripts/handover/chief-kit/go.sh has no signed spec"
check "23 core path, no spec: --observe does not demote it" "$rc" "1"
contains "23 core path, no spec: core-check gets the checkout's core list and the project's mirror" "$(cat "$C23_LOG")" "release core-check --paths scripts/handover/chief-kit/go.sh --key $K1 --core-paths $REPO_ROOT/scripts/ci/core-paths.txt --mirror $tmp/mirror23"
contains "23 core path, no spec: spec-check runs for the core key" "$(cat "$C23_LOG")" "release spec-check --mirror $tmp/mirror23 $K1"
notcontains "23 core path, no spec: no change class is passed" "$(cat "$C23_LOG")" "--change-class"

reset_stubs
STUB_FILES="scripts/handover/chief-kit/go.sh"
out="$(STUB_SPEC_ANSWERS="$K1|SPEC ok $K1 specs/designs/x.md O-1" c23)" || true
contains "23 core path, signed spec: the item passes" "$out" "[PASS] 23. core: $K1 signed spec"

reset_stubs
STUB_FILES="scripts/handover/chief-kit/go-renamed.sh"
STUB_RENAMES="scripts/handover/chief-kit/go-renamed.sh scripts/handover/chief-kit/go.sh"
out="$(c23)" || true
contains "23 go.sh renamed out of the core list: judged by its old name" "$out" "[FAIL] 23. core: $K1 scripts/handover/chief-kit/go.sh has no signed spec"

reset_stubs
out="$(STUB_CORE_ANSWERS="$K1|CORE $K1 label core" c23)" || true
contains "23 core label, no core path, no spec: fails and names the label" "$out" "[FAIL] 23. core: $K1 label core has no signed spec"

reset_stubs
out="$(STUB_CORE_ANSWERS="$K1|BYPASS-NEEDS-SPEC $K1 bug no reviewed spec (bypass: bug $K1)" c23)" || true
contains "23 BYPASS-NEEDS-SPEC: fails as a core key with no signed spec" "$out" "[FAIL] 23. core: $K1 BYPASS-NEEDS-SPEC has no signed spec"

reset_stubs
out="$(STUB_CORE_ANSWERS="$K1|BYPASS $K1 operator O-9 decision 77" c23)" || true
contains "23 BYPASS: passes with its note" "$out" "[PASS] 23. core: BYPASS $K1 operator O-9 decision 77"

reset_stubs
out="$(c23)" || true
contains "23 no core path, no label: passes" "$out" "[PASS] 23. core: NOT-CORE"

reset_stubs
out="$(STUB_CORE_ANSWERS="$K1|UNKNOWN $K1" c23)" || true
contains "23 UNKNOWN: fails as unread" "$out" "[FAIL] 23. core: unread ($K1"
contains "23 UNKNOWN: names jira mirror, then ready-check again" "$out" "run jira mirror, then ready-check again"

reset_stubs
out="$(STUB_CORE_FAIL='the mirror cannot be read: EACCES' c23)" || true
contains "23 an erroring core-check: fails as unread with its own message" "$out" "[FAIL] 23. core: unread (release core-check for $K1 exited 1: error: the mirror cannot be read: EACCES)"

reset_stubs
STUB_PR_TITLE="feat(x): [$K1] [$K2] two tickets"
out="$(STUB_CORE_ANSWERS="$(printf '%s\n%s' "$K1|CORE $K1 label core" "$K2|BYPASS $K2 operator O-9 decision 77")" c23)" || true
contains "23 two keys: the worse answer wins" "$out" "[FAIL] 23. core: $K1 label core has no signed spec"
notcontains "23 two keys: the passing key does not pass the item" "$out" "[PASS] 23."

reset_stubs; : > "$C23_LOG"
STUB_PR_TITLE="feat(x): [$K1] [$K2] two tickets"
out="$(STUB_CORE_ANSWERS="$K2|CORE $K2 label core" c23)" || true
contains "23 two keys, second core: the item fails and names the second key" "$out" "[FAIL] 23. core: $K2 label core has no signed spec"
contains "23 two keys, second core: the first key was judged too" "$(cat "$C23_LOG")" "--key $K1"

reset_stubs
STUB_AUTHOR=app/dependabot; STUB_FILES="package.json"; STUB_PR_TITLE='chore(deps): bump left-pad from 1.0.0 to 1.0.1'
out="$(c23)" || true
contains "23 Dependabot dependency-only PR with no key: skips" "$out" "[PASS] 23. core: skipped (dependency-only PR, no key)"

reset_stubs
STUB_PR_TITLE='chore: tidy with no key'
out="$(c23)" || true
contains "23 another keyless PR: fails" "$out" "[FAIL] 23. core: no ticket key in the title"

reset_stubs
STUB_FILES="scripts/odd[1].sh"
out="$(c23)" || true
contains "23 a path core-check refuses as a glob: named in the FAIL" "$out" "[FAIL] 23. core: unread (release core-check for $K1 exited 1: error: release core-check: --paths takes file or directory paths; scripts/odd[1].sh is a glob)"

reset_stubs
STUB_FILES="scripts/handover/chief-kit/go.sh"
out="$(STUB_SPEC_ANSWERS="$K1|SPEC ok $K1 specs/designs/x.md O-1" STUB_SPEC_RC=1 c23)" || true
contains "23 spec-check says SPEC ok but exits 1: fails as unread" "$out" "[FAIL] 23. core: unread (release spec-check for $K1 exited 1: SPEC ok $K1"
notcontains "23 spec-check says SPEC ok but exits 1: never the signed-spec PASS" "$out" "[PASS] 23."

reset_stubs
STUB_FILES="$(printf '%s\n' scripts/x/run.sh 'scripts/handover/chief-kit/go.sh,x')"
out="$(c23)" || true
contains "23 a path with a comma: fails as unread and names it" "$out" "[FAIL] 23. core: unread (a PR path holds a comma, which --paths cannot carry: scripts/handover/chief-kit/go.sh,x)"

reset_stubs
out="$(STUB_CORE_LIST="$C23_LIST" RUN_MODE=only7 run)" || true
notcontains "23 is not part of --only 7" "$out" "23. core"

reset_stubs
STUB_FILES="scripts/handover/chief-kit/go.sh"
C23_CORE_FILE="$REPO_ROOT/scripts/ci/core-paths.txt"
c23_tree() {
    (cd "$REPO" && git status --porcelain --untracked-files=all)
    find "$HIMMEL_JIRA_MIRROR" -print | sort
    cksum < "$C23_CORE_FILE"
}
c23_before=$(c23_tree)
out="$(c23)" || true
contains "23 write-set control: the item ran" "$out" "[FAIL] 23. core:"
check "23 write-set control: no file written" "$(c23_tree)" "$c23_before"

C23_T="$tmp/core23-tree"
mkdir -p "$C23_T/scripts/handover" "$C23_T/scripts/ci"
cp -R "$HERE" "$C23_T/scripts/handover/chief-kit"
cp -R "$HERE/../../lib" "$C23_T/scripts/lib"
cp "$HERE/../../ci/core-paths.txt" "$C23_T/scripts/ci/core-paths.txt"
C23_H="$C23_T/scripts/lib/core-spec-lines.sh"
c23_copy() { RUN_SCRIPT="$C23_T/scripts/handover/chief-kit/ready-check.sh" c23; }
c23_helper() { cp "$HERE/../../lib/core-spec-lines.sh" "$C23_H"; printf '%s\n' "$1" >> "$C23_H"; }

reset_stubs; c23_helper 'core_spec_lines() { echo "PASS shared-gate-mark"; }'
out="$(c23_copy)" || true
contains "23 calls the shared gate" "$out" "[PASS] 23. core: shared-gate-mark"

reset_stubs; c23_helper 'core_spec_lines() { :; }'
out="$(c23_copy)" || true
contains "23 an empty core gate fails as unread" "$out" "[FAIL] 23. core: unread (the core gate gave no result)"

reset_stubs; printf '%s\n' 'return 1' > "$C23_H"
out="$(c23_copy)" || true
contains "23 a broken core-spec-lines.sh fails as unread" "$out" "[FAIL] 23. core: unread (cannot run the core gate with "

reset_stubs; rm -f "$C23_H"
out="$(c23_copy)" || true
contains "23 no core-spec-lines.sh: fails as unread" "$out" "[FAIL] 23. core: unread (no core-spec-lines.sh at "

reset_stubs; c23_helper "core_key() { [ \"\$1\" = $K2 ] || echo 'PASS NOT-CORE'; }"
STUB_PR_TITLE="feat(x): [$K1] [$K2] two tickets"
out="$(c23_copy)" || true
contains "23 one of two keys gives no result: fails as unread" "$out" "[FAIL] 23. core: unread (no core result for $K2)"
notcontains "23 one of two keys gives no result: no PASS" "$out" "[PASS] 23."
unset HIMMEL_JIRA_MIRROR

echo "---"
if [ "$fails" -eq 0 ]; then
    echo "ALL PASS"
    exit 0
else
    echo "$fails FAILED"
    exit 1
fi
