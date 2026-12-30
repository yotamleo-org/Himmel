#!/usr/bin/env bash
# Promise: both post-merge rows identify the repository and keep the remaining work, and a failed log write cannot fail a merge.
set -uo pipefail
export MOG_LIB_ONLY=1
# shellcheck source=scripts/handover/test-merge-on-green.sh
. "$(dirname "${BASH_SOURCE[0]}")/test-merge-on-green.sh" || exit 2
export HIMMEL_STATE_DB_DIR="$MOG_SUITE_TMP/db"
[[ "$HIMMEL_STATE_DB_DIR" == "${MOG_SUITE_TMP:?}/"* ]] || exit 2
export ARMAUTOMERGE=1 USER_SLUG=u STUB_JIRA_BUILD=1 STUB_NWO=Acme/Widget
export STUB_PR_TITLE='feat: [ACME-374] first slice'

check_rows() {
    if jq -es --arg text "$1" --arg contract "$2" '
        map(select(.event == "merge")) as $rows |
        ($rows | length == 3) and
        ($rows[0] | .stage == "pre-merge" and (has("remaining_text") | not)) and
        ($rows[1].stage == "pre-jira" and $rows[1].result == "pending") and
        ($rows[2].result == (if $contract == "yes" then "moved" else "noop" end)) and
        ($rows[1:] | all(.repo == "acme/widget" and .contract == $contract and
            (if $contract == "yes" then has("remaining_text") | not else .remaining_text == $text end)))' \
        "$LAST_TMP/ts/status-events.jsonl" >/dev/null; then pass
    else fail "$3 (rows: $(cat "$LAST_TMP/ts/status-events.jsonl"))"; fi
}

tail_text=$(python3 -I -c 'print("é" * 490)') || exit 2
STUB_PR_BODY=$'Remaining: check\t  "x"\xe2\x80\xa8'"${tail_text}end" run_mog 0 "partial merge"
check_rows "check \"x\" $tail_text" no "clean and cap both rows at 500 characters"
STUB_PR_BODY=$'## Ticket coverage\n- check the import: deferred -> ACME-374' run_mog 0 "deferred on this ticket"
check_rows "check the import: deferred -> ACME-374" no "keep deferred-only text"
due=$(python3 -I -c 'import datetime as d; print(d.datetime.now(d.timezone.utc).date() + d.timedelta(days=2))') || exit 2
owed="live proof: owed -> operator by $due"
STUB_PR_BODY=$'## Ticket coverage\n- '"$owed" run_mog 0 "owed work"
check_rows "$owed" no "keep the text after the owed owner and due date"
STUB_PR_BODY='Remaining: ignored' run_mog 0 "complete merge" -- --jira-transition
check_rows "" yes "complete merges have a repository and no remaining text"

mkdir -p "$MOG_SUITE_TMP/unwritable/status-events.jsonl" || exit 2
MOG_TS_DIR="$MOG_SUITE_TMP/unwritable" STUB_PR_BODY='Remaining: finish import' run_mog 0 "log write failure"
if [ "$(grep -c 'WARN status-log-unwritable' <<< "$LAST_ERR")" -ge 3 ]; then pass
else fail "expected warnings for the intent and both post-merge rows"; fi
assert_gh_has "the merge went through" "pr merge"
assert_jira_log_has "the Jira step still ran" "comment-body: Remaining: finish import"

echo "merge log: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
