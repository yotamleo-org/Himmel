#!/usr/bin/env bash
# Promise: ready-check.sh names what blocks a merge and wants a ticket key in the title, never a signed plan.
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

reset_stubs
STUB_FILES="scripts/handover/chief-kit/worker-token.sh"
c23_before=$(cd "$REPO" && git status --porcelain --untracked-files=all)
out="$(run)" || true
contains "23 a core script, no signed plan: passes and names the key" "$out" "[PASS] 23. ticket key: $KP-100"
check "23 a core script: no file written" "$(cd "$REPO" && git status --porcelain --untracked-files=all)" "$c23_before"

reset_stubs
STUB_PR_TITLE="feat(x): [$KP-100] [$KP-200] two tickets"
out="$(run)" || true
contains "23 two keys: both are named" "$out" "[PASS] 23. ticket key: $KP-100 $KP-200"

reset_stubs
mkdir -p "$tmp/mirror-one"; printf '## Proof\n\nrun the suite\n' > "$tmp/mirror-one/$KP-100.md"
STUB_PR_TITLE="feat(x): [$KP-100] [$KP-909] one key is mistyped"
rc=0; out="$(RUN_JIRA_MIRROR="$tmp/mirror-one" run)" || rc=$?
contains "23 a key the Jira mirror does not hold: fails and names it" "$out" "[FAIL] 23. ticket key: $KP-909 is not in the Jira mirror"
check "23 a key the Jira mirror does not hold: exit 1" "$rc" "1"
printf -- '---\nkey: "%s"\n---\n' "$KP-908" > "$tmp/mirror-one/$KP-909.md"
out="$(RUN_JIRA_MIRROR="$tmp/mirror-one" run)" || true
contains "23 a ticket file that names another ticket: fails" "$out" "[FAIL] 23. ticket key: $KP-909 is not in the Jira mirror"

reset_stubs
STUB_AUTHOR=app/dependabot; STUB_FILES="package.json"; STUB_PR_TITLE='chore(deps): bump left-pad from 1.0.0 to 1.0.1'
out="$(run)" || true
contains "23 Dependabot dependency-only PR with no key: skips" "$out" "[PASS] 23. ticket key: skipped (dependency-only PR, no key)"

reset_stubs
STUB_PR_TITLE='chore: tidy with no key'
rc=0; out="$(run)" || rc=$?
contains "23 another keyless PR: fails" "$out" "[FAIL] 23. ticket key: no ticket key in the title"
check "23 another keyless PR: exit 1" "$rc" "1"

reset_stubs
out="$(RUN_MODE=only7 run)" || true
notcontains "23 is not part of --only 7" "$out" "] 23. "

echo "---"
if [ "$fails" -eq 0 ]; then
    echo "ALL PASS"
    exit 0
else
    echo "$fails FAILED"
    exit 1
fi
