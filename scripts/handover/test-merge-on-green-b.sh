#!/usr/bin/env bash
# Part 2 of test-merge-on-green.sh (the Jira auto-transition rows); it sources part 1 with MOG_LIB_ONLY=1 for the harness.
# shellcheck disable=SC2034  # MOG_LIB_ONLY is read by the sourced harness
set -uo pipefail
MOG_LIB_ONLY=1
# shellcheck source=scripts/handover/test-merge-on-green.sh
. "$(dirname "${BASH_SOURCE[0]}")/test-merge-on-green.sh"

echo "== merge-on-green.sh tests (part 2) =="
export ARMAUTOMERGE=1
export USER_SLUG=u
mog_go_fixture
STUB_JIRA_BUILD=1 STUB_PR_TITLE="chore: tidy things up ACME-99" \
    run_mog 0 "jira: no ticket tag skips transition"
assert_audit_has "jira: no-tag case records the skip reason" "jira-transition=skip=no-ticket-tag"
assert_jira_log_lacks "jira: no-tag case makes no jira comment call" "comment"
assert_jira_log_lacks "jira: no-tag case makes no jira transition call" "transition"

STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: default (no --jira-transition) leaves the ticket status unchanged"
assert_audit_has "jira: default case records the partial skip" "jira-transition=skip=partial key=ACME-374 status-unchanged"
assert_audit_lacks "jira: default case no longer reports would-transition" "would-transition"
assert_jira_log_lacks "jira: partial merge makes no transition call" "index.js transition"
assert_jira_log_lacks "jira: partial merge never transitions to Done" "transition ACME-374 Done"
assert_jira_log_has "jira: partial merge comments a Remaining line" "comment-body: Remaining:"
STUB_JIRA_BUILD=1 STUB_JIRA_FIXVERSIONS='{"name":"v1.1.4"}' STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "8823: partial merge of a ticket in a later version"
assert_jira_log_lacks "8823: partial merge writes no stamp" "edit-writer:"
assert_jira_log_lacks "8823: partial merge makes no edit call" "index.js edit"
assert_err_has "jira: bare merge prints the PARTIAL line" "PARTIAL ACME-374: next slice not dispatched"
STUB_JIRA_BUILD=1 STUB_JIRA_FIXVERSIONS='{"name":"v1.1.4"}' STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: a bare merge of a ticket held in a later version files an INTAKE request"
assert_jira_log_has "7641: the INTAKE goes to the current version from the held one" "release request v1.1.3 --verb INTAKE --key ACME-374 --from v1.1.4 --to v1.1.3"
assert_audit_has "7641: the request rides the audit line" "intake=Q-v1.1.3-0099"
assert_jira_log_lacks "7641: the merge still never edits the ticket's versions" "edit ACME-374"
STUB_JIRA_BUILD=1 STUB_JIRA_FIXVERSIONS='{"name":"v1.1.3"}' STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: a bare merge of a ticket already in the current version files nothing"
assert_jira_log_lacks "7641: a current ticket files no request" "release request"
STUB_JIRA_BUILD=1 STUB_JIRA_FIXVERSIONS='{"name":"v1.1.4"},{"name":"v1.1.3"}' STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: a bare merge of a ticket holding the current version as well files nothing"
assert_jira_log_lacks "7641: a ticket that also holds the current version files no request" "release request"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: a bare merge of an unversioned ticket files nothing"
assert_jira_log_lacks "7641: an unversioned ticket files no request" "release request"
STUB_JIRA_BUILD=1 STUB_JIRA_FIXVERSIONS='{"name":"v1.1.0"}' STUB_JIRA_VERSIONS='v1.1.3\tfalse\t2026-10-22\tfalse\nv1.1.0\tfalse\t2026-10-01\ttrue\n' STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: a bare merge of a ticket held in an older archived version files nothing"
assert_jira_log_lacks "7641: an archived held version is not a later one" "release request"
STUB_JIRA_BUILD=1 STUB_JIRA_FIXVERSIONS='{"name":"v1.1.4"}' STUB_JIRA_REQUEST_FAIL=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: an INTAKE request that cannot be filed still lets the merge succeed"
assert_audit_has "7641: an unfiled INTAKE request is on the audit line" "intake=failed"
mog_doc="$LAST_TMP/chief-doc.md"
printf '# chief\n\n## Results\n' > "$mog_doc"
HIMMEL_CONSOLE_DOC="$mog_doc" STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: bare merge with HIMMEL_CONSOLE_DOC set"
if grep -q 'PARTIAL ACME-374: next slice not dispatched' "$mog_doc"; then pass; else fail "jira: bare merge appends PARTIAL to the chief Results (doc: $(cat "$mog_doc"))"; fi
mog_doc2="$LAST_TMP/chief-doc2.md"
printf '# chief\n\n## Results\n' > "$mog_doc2"
HIMMEL_CONSOLE_DOC="$mog_doc2" STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: opted-in merge with HIMMEL_CONSOLE_DOC set" -- --jira-transition
assert_err_lacks "jira: an opted-in merge prints no PARTIAL line" "PARTIAL"
if grep -q 'PARTIAL' "$mog_doc2"; then fail "jira: an opted-in merge appends no PARTIAL bullet"; else pass; fi

STUB_JIRA_BUILD=1 STUB_JIRA_STATUS="In Progress" STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" STUB_PR_BODY="Remaining: slice 2" \
    run_mog 0 "6094: bare merge on an In Progress ticket"
assert_jira_log_lacks "6094: In Progress ticket gets no transition call" "index.js transition"
assert_jira_log_has "6094: In Progress ticket still gets the Remaining comment" "comment-body: Remaining: slice 2"
assert_audit_lacks "6094: audit never says would-transition" "would-transition"
assert_audit_has "6094: audit says the status is unchanged" "jira-transition=skip=partial key=ACME-374 status-unchanged"

worker_no="$LAST_TMP/worker-no.md"; worker_yes="$LAST_TMP/worker-yes.md"
printf '# worker\n\n> **Completes ticket:** no\n\n## Results\n' > "$worker_no"
printf '# worker\n\n> **Completes ticket:** yes\n\n## Results\n' > "$worker_yes"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    STUB_PR_BODY=$'slice 1\nRemaining: slice 2\n' \
    run_mog 0 "5843: brief says no, --jira-transition given" -- --jira-transition --worker-doc "$worker_no"
assert_err_has "5843: the ignored flag is announced" "merge-on-green: brief says completes-ticket: no; --jira-transition ignored"
assert_jira_log_lacks "5843: brief no never transitions to Done" "transition ACME-374 Done"
assert_jira_log_lacks "5843: brief no leaves the ticket status alone" "index.js transition"
assert_jira_log_has "5843: brief no comments the Remaining line" "comment-body: Remaining: slice 2"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" HIMMEL_WORKER_SESSION_DOC="$worker_no" \
    run_mog 0 "5843: brief no via HIMMEL_WORKER_SESSION_DOC" -- --jira-transition
assert_jira_log_lacks "5843: HIMMEL_WORKER_SESSION_DOC binds the same way" "transition ACME-374 Done"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" HIMMEL_WORKER_SESSION_DOC="$worker_no" \
    run_mog 0 "5843: --worker-doc beats HIMMEL_WORKER_SESSION_DOC" -- --jira-transition --worker-doc "$worker_yes"
assert_jira_log_has "5843: the flag value wins over the env var" "transition ACME-374 Done"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "5843: brief yes, flag missing" -- --worker-doc "$worker_yes"
assert_err_has "5843: the missing flag is warned" "brief expects the ticket to close"
assert_jira_log_lacks "5843: brief yes never transitions on its own" "transition ACME-374 Done"
assert_jira_log_lacks "5843: brief yes without the flag stays partial, status untouched" "index.js transition"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "5843: brief yes, flag given" -- --jira-transition --worker-doc "$worker_yes"
assert_jira_log_has "5843: brief yes with the flag transitions" "transition ACME-374 Done"
assert_err_lacks "5843: brief yes with the flag warns nothing" "brief says completes-ticket"
printf '# worker\n\nno such line\n' > "$LAST_TMP/worker-none.md"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "5843: worker doc without the line" -- --jira-transition --worker-doc "$LAST_TMP/worker-none.md"
assert_jira_log_has "5843: no line leaves --jira-transition working" "transition ACME-374 Done"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "5843: unreadable worker doc is a warning" -- --jira-transition --worker-doc "$LAST_TMP/absent.md"
assert_err_has "5843: unreadable worker doc is named" "cannot read worker doc"
assert_jira_log_has "5843: unreadable worker doc leaves --jira-transition working" "transition ACME-374 Done"
printf '# worker\n\n> **Completes ticket:** no\n\n## Results\n- 10:00 LIVE — x\n> **Completes ticket:** yes\n' > "$LAST_TMP/worker-no-then-yes.md"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "5843: header no, yes appended below Results" -- --jira-transition --worker-doc "$LAST_TMP/worker-no-then-yes.md"
assert_jira_log_lacks "5843: an appended yes does not override the header no" "transition ACME-374 Done"
assert_err_has "5843: the header no still announces the ignored flag" "brief says completes-ticket: no; --jira-transition ignored"
printf '# worker\n\n> **Completes ticket:** yes\n> **Completes ticket:** no\n\n## Results\n' > "$LAST_TMP/worker-yes-then-no.md"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "5843: any no above Results wins" -- --jira-transition --worker-doc "$LAST_TMP/worker-yes-then-no.md"
assert_jira_log_lacks "5843: a no anywhere in the chief region wins" "transition ACME-374 Done"
run_mog 10 "5843: --worker-doc with an empty value" -- --worker-doc ""
run_mog 10 "5843: --worker-doc swallowing --dry-run" -- --worker-doc --dry-run
assert_err_has "5843: the bad --worker-doc value is named" "--worker-doc needs a path"


STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    STUB_PR_BODY=$'## Summary\nslice 1\nRemaining: slice 2 (the closed-unmerged handler)\n' \
    run_mog 0 "jira: partial merge quotes the PR body Remaining line"
assert_jira_log_has "jira: Remaining text is quoted in the comment" "comment-body: Remaining: slice 2 (the closed-unmerged handler)"
assert_jira_log_lacks "jira: partial merge on a Remaining body makes no transition" "index.js transition"
assert_audit_has "jira: partial merge audit records the unchanged status and comment" "jira-transition=skip=partial key=ACME-374 status-unchanged comment=ok"

STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" STUB_PR_BODY="just a summary" \
    run_mog 26 "8673: partial merge with no remainder in the body is refused"
assert_err_has "8673: the refusal names the missing Remaining: line" "has no \`Remaining:\` line and no \`<ask>: deferred -> <KEY>\` line under \`## Ticket coverage\`"
assert_audit_has "8673: the refusal is audited" "REFUSED reason=partial-remainder-missing"
assert_jira_log_lacks "8673: a refused partial merge posts no comment" "comment-body"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" STUB_PR_BODY=$'## Ticket coverage\n- slice one: done\n- slice two: done\n' \
    run_mog 26 "8673: a coverage of done lines only is refused without --jira-transition"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" STUB_PR_BODY=$'## Summary\nslice one\n\n## Ticket coverage\n- slice one: done\n- rest: deferred \xe2\x86\x92 ACME-9\n' \
    run_mog 26 "8673: a coverage line deferred wholly to another ticket is refused"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" STUB_PR_BODY=$'## Ticket coverage\n- slice one: done\n' \
    run_mog 0 "8673: a completing merge needs no remainder" -- --jira-transition

mog_rdr=$(mktemp -d "${TMPDIR:-/tmp}/mog-reader.XXXXXX")
if [ -z "$mog_rdr" ] || [ ! -d "$mog_rdr" ]; then
    fail "8673 setup: mktemp -d produced no sandbox for the stub readers"
else
    printf 'import sys\nprint("none")\n' > "$mog_rdr/says-none.py"
    printf 'import sys\n' > "$mog_rdr/says-nothing.py"
    printf 'import sys\nprint("remaining\\tslice 2")\nsys.exit(5)\n' > "$mog_rdr/fails-with-answer.py"
    MOG_ANCHOR_READER="$mog_rdr/says-none.py" STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" STUB_PR_BODY="Remaining: slice 2" \
        run_mog 26 "8673: the anchor's reader decides, not the worktree's"
    assert_audit_has "8673: the anchor's none is the audited reason" "REFUSED reason=partial-remainder-missing"
    assert_gh_lacks "8673: the anchor's none merged nothing" "pr merge"
    MOG_POISON=lib/pr_remainder.py MOG_ANCHOR_READER="$SCRIPT_DIR/../lib/pr_remainder.py" STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" STUB_PR_BODY="Remaining: slice 2" \
        run_mog 0 "8673: a poisoned worktree reader is not run, the anchor's decides"
    if [ -e "$LAST_TMP/poison.ran" ]; then fail "8673: the worktree's own reader ran inside the gate"; else pass; fi
    assert_gh_has "8673: the anchor's reader accepted, the merge happened" "pr merge"
    MOG_ANCHOR_READER=ABSENT STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" STUB_PR_BODY="Remaining: slice 2" \
        run_mog 26 "8673: an anchor without the reader refuses"
    assert_audit_has "8673: a missing reader is audited as unreadable" "REFUSED reason=partial-remainder-unreadable"
    assert_gh_lacks "8673: a missing reader merged nothing" "pr merge"
    MOG_ANCHOR_READER="$mog_rdr/says-nothing.py" STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" STUB_PR_BODY="Remaining: slice 2" \
        run_mog 26 "8673: a reader that answers nothing refuses"
    assert_audit_has "8673: an empty answer is audited as unreadable" "REFUSED reason=partial-remainder-unreadable"
    assert_gh_lacks "8673: an empty answer merged nothing" "pr merge"
    MOG_ANCHOR_READER="$mog_rdr/fails-with-answer.py" STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" STUB_PR_BODY="Remaining: slice 2" \
        run_mog 26 "8673: a reader that exits non-zero refuses even with an answer"
    assert_audit_has "8673: a failing reader is audited as unreadable" "REFUSED reason=partial-remainder-unreadable"
    assert_gh_lacks "8673: a failing reader merged nothing" "pr merge"
    printf 'import sys\nprint("remaining\\tslice 2")\n' > "$mog_rdr/no-units.py"
    MOG_ANCHOR_READER="$mog_rdr/no-units.py" STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" STUB_PR_BODY="Remaining: slice 2" \
        run_mog 26 "10194: an anchor reader with no --units answer refuses"
    assert_err_has "10194: the refusal names the --units read" "--units gave no chief-owed answer"
    assert_gh_lacks "10194: the no-units refusal merged nothing" "pr merge"
    rm -rf "$mog_rdr"
fi
STUB_BODY_RC=3 STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" STUB_PR_BODY="Remaining: slice 2" \
    run_mog 26 "8673: a body read where gh exits 3 is refused"
assert_audit_has "8673: the failed read is audited as unreadable" "REFUSED reason=partial-remainder-unreadable"
assert_gh_lacks "8673: the failed read merged nothing" "pr merge"
STUB_BODY_RC=1 STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" STUB_PR_BODY="Remaining: slice 2" \
    run_mog 26 "8673: a body read where gh exits 1 is refused"
assert_gh_lacks "8673: the exit-1 read merged nothing" "pr merge"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" STUB_PR_BODY="just a summary" \
    run_mog 26 "8673: no remainder refuses before the merge call"
assert_gh_lacks "8673: the refused partial merge never called pr merge" "pr merge"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" STUB_PR_BODY="just a summary" \
    run_mog 26 "8673: no remainder refuses on --dry-run too" -- --dry-run
assert_audit_has "8673: the dry-run refusal is audited" "REFUSED reason=partial-remainder-missing"
assert_audit_lacks "8673: the dry-run refusal wrote no would-merge line" "DRYRUN would-merge"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" STUB_PR_BODY=$'## Ticket coverage\n- slice one: done\n' \
    run_mog 26 "8673: a coverage of done lines refuses before the merge call"
assert_gh_lacks "8673: the done-only refusal never called pr merge" "pr merge"
printf '# worker\n\n> **Completes ticket:** no\n\n## Results\n' > "$LAST_TMP/worker-no-8673.md"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" STUB_PR_BODY="just a summary" \
    run_mog 26 "8673: a brief that says no is a partial merge even with --jira-transition" -- --jira-transition --worker-doc "$LAST_TMP/worker-no-8673.md"
assert_gh_lacks "8673: the brief-no refusal never called pr merge" "pr merge"
s3_body=$'## Ticket coverage\n- a: done\n- b: deferred \xe2\x86\x92 ACME-2\n'
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" STUB_PR_BODY="Remaining: x" run_mog 0 "9561 S3 setup: a scratch run to own the brief path"
s3_doc="$LAST_TMP/worker-no-s3.md"
printf '# worker\n\n> **Completes ticket:** no\n\n## Results\n' > "$s3_doc"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" STUB_PR_BODY="$s3_body" \
    run_mog 26 "9561 S3: brief no with a handed-off remainder is refused" -- --worker-doc "$s3_doc"
assert_err_has "9561 S3: the refusal names the other key" "ACME-2"
assert_err_has "9561 S3: the refusal names the brief line" "Completes ticket: no"
assert_err_has "9561 S3: the refusal names the doc path" "$s3_doc"
assert_err_has "9561 S3: the refusal offers a Remaining: line" "Remaining:"
assert_audit_has "9561 S3: the refusal is audited" "REFUSED reason=partial-remainder-handed-off"
assert_gh_lacks "9561 S3: the handed-off refusal never called pr merge" "pr merge"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" STUB_PR_BODY="$s3_body" \
    run_mog 26 "9561 S3: the brief's no beats --jira-transition on a handed-off remainder" -- --jira-transition --worker-doc "$s3_doc"
assert_err_has "9561 S3: the flag row still names the brief line" "Completes ticket: no"
assert_gh_lacks "9561 S3: the flag row never called pr merge" "pr merge"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" STUB_PR_BODY="$s3_body" \
    run_mog 26 "9561 S3: no brief line and no flag refuses a handed-off remainder"
assert_err_has "9561 S3: the no-brief refusal names --jira-transition" "--jira-transition"
assert_err_has "9561 S3: the no-brief refusal names the other key" "ACME-2"
assert_audit_has "9561 S3: the no-brief refusal is audited" "REFUSED reason=partial-remainder-handed-off"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" STUB_PR_BODY=$'Remaining: x\n\n## Ticket coverage\n- a: done\n- b: deferred \xe2\x86\x92 ACME-2\n' \
    run_mog 0 "9561 S3 control: a Remaining: line beside a deferred line still merges" -- --worker-doc "$s3_doc"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" STUB_PR_BODY="just a summary" \
    run_mog 26 "9561 S3 control: a none body keeps the missing-remainder refusal" -- --worker-doc "$s3_doc"
assert_audit_has "9561 S3 control: a none body is still audited as missing" "REFUSED reason=partial-remainder-missing"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" STUB_PR_BODY="$s3_body" \
    run_mog 0 "9561 S3 control: --jira-transition with no brief no line merges a handed-off body" -- --jira-transition
s4_day() { python3 -I -c 'import datetime, sys; print(datetime.datetime.now(datetime.timezone.utc).date() + datetime.timedelta(days=int(sys.argv[1])))' "$1"; }
s4_d2=$(s4_day 2); s4_d3=$(s4_day 3); s4_d4=$(s4_day 4)
s4_arrow=$'\xe2\x86\x92'
s4_body=$'## Ticket coverage\n- a: done\n- live proof: owed '"$s4_arrow"' operator by '"$s4_d2"$'\n'
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" STUB_PR_BODY="$s4_body" \
    run_mog 0 "9561 S4a: a coverage line owed to the operator by a date is a recorded remainder, the merge lands"
assert_gh_has "9561 S4a: the owed merge called pr merge" "pr merge"
assert_status_row "9561 S4a: the final merge row carries remainder=owed owed=operator owed_due=<date>" \
    '.event == "merge" and .key == "ACME-374" and .contract == "no" and .result == "noop" and .remainder == "owed" and .owed == "operator" and .owed_due == "'"$s4_d2"'"'
assert_status_row "9561 S4a: the pre-merge row carries the owed fields too" \
    '.event == "merge" and .stage == "pre-merge" and .remainder == "owed" and .owed == "operator" and .owed_due == "'"$s4_d2"'"'
assert_status_row "9561 S4a: the pre-jira row carries the owed fields too" \
    '.event == "merge" and .stage == "pre-jira" and .remainder == "owed" and .owed == "operator" and .owed_due == "'"$s4_d2"'"'
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" STUB_PR_BODY="Remaining: x" run_mog 0 "9561 S4a: a Remaining: merge writes its rows"
if jq -e -s '[.[] | select(.event == "merge" and .contract == "no")] | length >= 3 and all(.remainder == "remaining" and (has("owed") | not) and (has("owed_due") | not))' \
    "$LAST_TMP/ts/status-events.jsonl" >/dev/null 2>&1; then pass
else fail "9561 S4a: every contract=no row of a Remaining: merge carries remainder=remaining and no owed fields (rows: $(cat "$LAST_TMP/ts/status-events.jsonl" 2>/dev/null))"; fi
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" STUB_PR_BODY="$s4_body" run_mog 0 "9561 S4a: an owed merge writes its rows"
if jq -e -s '[.[] | select(.event == "merge" and .contract == "no")] | length >= 3 and all(.remainder == "owed" and .owed == "operator" and .owed_due == "'"$s4_d2"'")' \
    "$LAST_TMP/ts/status-events.jsonl" >/dev/null 2>&1; then pass
else fail "9561 S4a: every contract=no row of an owed merge carries remainder=owed owed=operator owed_due (rows: $(cat "$LAST_TMP/ts/status-events.jsonl" 2>/dev/null))"; fi
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" STUB_PR_BODY=$'## Ticket coverage\n- slice one: done\n' \
    run_mog 0 "9561 S4a: a completing merge writes its rows" -- --jira-transition
if jq -e -s '[.[] | select(.event == "merge" and .contract == "yes")] | length >= 3 and all(has("remainder") == false and has("owed") == false and has("owed_due") == false)' \
    "$LAST_TMP/ts/status-events.jsonl" >/dev/null 2>&1; then pass
else fail "9561 S4a: a contract=yes row carries none of remainder, owed and owed_due (rows: $(cat "$LAST_TMP/ts/status-events.jsonl" 2>/dev/null))"; fi
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" STUB_PR_BODY="$s3_body" \
    run_mog 26 "9561 S4a: the brief-no handed-off refusal offers an owed line" -- --worker-doc "$s3_doc"
assert_err_has "9561 S4a: the brief-no refusal ends with the owed clause" "or an owed $s4_arrow line"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" STUB_PR_BODY="$s3_body" \
    run_mog 26 "9561 S4a: the no-brief handed-off refusal offers an owed line"
assert_err_has "9561 S4a: the no-brief refusal ends with the owed clause" "or an owed $s4_arrow line"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    STUB_PR_BODY=$'## Ticket coverage\n- a: done\n- the INTAKE age (tick.sh, held by another worker): owed '"$s4_arrow"' chief by '"$s4_d2"$'\n' \
    run_mog 26 "10194: an owed-to-chief line naming a repo file is refused"
assert_err_has "10194: the refusal names the path" "tick.sh"
assert_err_has "10194: the refusal says to write it as Remaining:" "Remaining:"
assert_audit_has "10194: the refusal is audited" "REFUSED reason=partial-owed-names-path"
assert_gh_lacks "10194: the refused merge never called pr merge" "pr merge"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    STUB_PR_BODY=$'## Ticket coverage\n- a: done\n- part B under scripts/handover/chief-kit/ held for the chief: owed '"$s4_arrow"' chief by '"$s4_d2"$'\n' \
    run_mog 26 "10194: an owed-to-chief line naming a repo directory is refused"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    STUB_PR_BODY=$'## Ticket coverage\n- a: done\n- run sudo bash scripts/lib/afk-sudo/install.sh on the station: owed '"$s4_arrow"' operator by '"$s4_d2"$'\n' \
    run_mog 0 "10194 control: an owed-to-operator line naming a repo path merges"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    STUB_PR_BODY=$'## Ticket coverage\n- a: done\n- set enabled in /etc/himmel/afk-sudo.json and ~/.codex/config.toml on the VM: owed '"$s4_arrow"' chief by '"$s4_d2"$'\n' \
    run_mog 26 "10220: absolute paths alone do not make a step chief-only"
assert_err_has "10220: the refusal gives proof routing advice" "owed → proof"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    STUB_PR_BODY=$'## Ticket coverage\n- run the live proof on the station: owed -> chief by '"$s4_d2"$'\n' \
    run_mog 26 "10220: an executable station proof is not chief-only"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    STUB_PR_BODY=$'## Ticket coverage\n- sign the spec: owed -> chief by '"$s4_d2"$'\n' \
    run_mog 0 "10220: a chief signature remains allowed"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" STUB_PR_BODY=$'Remaining: the INTAKE age in tick.sh\n' \
    run_mog 0 "10194 control: a Remaining: line naming a repo path merges"
s10194_dir=$(mktemp -d "${TMPDIR:-/tmp}/mog-10194.XXXXXX")
if [ -z "$s10194_dir" ] || [ ! -d "$s10194_dir" ]; then
    fail "10194b setup: mktemp -d produced no chief bucket"
else
    printf '# chief\n\n## Results\n' > "$s10194_dir/chief.md"
    HIMMEL_CONSOLE_DOC="$s10194_dir/chief.md" HIMMEL_CONSOLE_NAME=AJ-chief STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
        STUB_PR_BODY=$'## Ticket coverage\n- a: done\n- the live proof: owed '"$s4_arrow"' proof by '"$s4_d2"$'\n- rotate the key: owed -> operator by '"$s4_d3"$'\n' \
        run_mog 0 "10194b: a partial merge with two owed lines and a chief doc set merges"
    if jq -e -s --arg k "ACME-374" 'length == 2 and all(.kind == "owed" and .key == $k and .pr == 77)
        and (.[0] | .who == "proof" and .due == "'"$s4_d2"'" and .text == "the live proof: owed → proof by '"$s4_d2"'")
        and (.[1] | .who == "operator" and .due == "'"$s4_d3"'" and .text == "rotate the key: owed -> operator by '"$s4_d3"'")' \
        "$LAST_TMP/ts/owe-spool.jsonl" >/dev/null 2>&1; then pass
    else fail "10194b: with a chief doc set, the lines still go to the spool (spool: $(cat "$LAST_TMP/ts/owe-spool.jsonl" 2>/dev/null))"; fi
    if [ -e "$s10194_dir/owed.jsonl" ]; then fail "10194b: with a chief doc set, no ledger row is written ($(cat "$s10194_dir/owed.jsonl"))"; else pass; fi
    assert_audit_has "10194b: the chief-doc merge is owe=spooled:2" "owe=spooled:2"
    rm -f "$s10194_dir/owed.jsonl"
    HIMMEL_CONSOLE_DOC="$s10194_dir/chief.md" STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" STUB_PR_BODY=$'Remaining: slice 2\n' \
        run_mog 0 "10194b control: a Remaining: merge"
    if [ -e "$s10194_dir/owed.jsonl" ] || [ -e "$LAST_TMP/ts/owe-spool.jsonl" ]; then fail "10194b control: a Remaining: merge writes no owe row"; else pass; fi
    HIMMEL_CONSOLE_DOC="$s10194_dir/chief.md" STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
        STUB_PR_BODY=$'## Ticket coverage\n- a: done\n- the live proof: owed '"$s4_arrow"' proof by '"$s4_d2"$'\n' \
        run_mog 0 "10194b control: a completing merge with an owed line" -- --jira-transition
    if [ -e "$s10194_dir/owed.jsonl" ] || [ -e "$LAST_TMP/ts/owe-spool.jsonl" ]; then fail "10194b control: a completing merge writes no owe row"; else pass; fi
    printf 'import os, sys\nif "--owed-lines" in sys.argv:\n    sys.exit(3)\nos.execv(sys.executable, [sys.executable, "-I", %s] + sys.argv[1:])\n' \
        "'$(cd "$SCRIPT_DIR/../lib" && pwd)/pr_remainder.py'" > "$s10194_dir/owed-lines-fail.py"
    s10194_owed=$'## Ticket coverage\n- a: done\n- the live proof: owed '"$s4_arrow"' proof by '"$s4_d2"$'\n'
    MOG_ANCHOR_READER="$s10194_dir/owed-lines-fail.py" STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" STUB_PR_BODY="$s10194_owed" \
        run_mog 0 "10194b: a failing reader: exit 0"
    assert_audit_has "10194b: a failing reader is owe=unread" "owe=unread"
    if jq -e -s --arg k "ACME-374" 'length == 1 and .[0].kind == "unread" and .[0].key == $k and .[0].pr == 77 and .[0].repo == "owner/repo"' \
        "$LAST_TMP/ts/owe-spool.jsonl" >/dev/null 2>&1; then pass
    else fail "10194b: a failing reader spools one unread row (spool: $(cat "$LAST_TMP/ts/owe-spool.jsonl" 2>/dev/null))"; fi
    mkdir -p "$s10194_dir/ts-bad/owe-spool.jsonl"
    MOG_TS_DIR="$s10194_dir/ts-bad" MOG_ANCHOR_READER="$s10194_dir/owed-lines-fail.py" STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
        STUB_PR_BODY="$s10194_owed" run_mog 26 "10194b: a failing reader and an unwritable spool: the merge refuses before it merges (exit 26)"
    assert_audit_has "10194b: a failing reader and an unwritable spool is refused as unspoolable" "REFUSED reason=partial-owed-unspoolable"
    assert_gh_lacks "10194b: a failing reader and an unwritable spool never reaches pr merge" "pr merge"
    rm -rf "$s10194_dir"
fi
s4_read() { printf '%s' "$1" | python3 -I "$SCRIPT_DIR/../lib/pr_remainder.py" ACME-374 2>/dev/null; }
s4_ans=$(s4_read "$(printf 'Remaining: x\n\n## Ticket coverage\n- a: done\n- b: owed %s operator by %s\n' "$s4_arrow" "$s4_d2")")
case "$s4_ans" in remaining$'\t'*) pass ;; *) fail "9561 S4a: a Remaining: line beats an owed line (reader said: $s4_ans)" ;; esac
case "$s4_ans" in remaining$'\t'*"owed $s4_arrow operator by $s4_d2"*) pass ;; *) fail "9561 S4a: a Remaining: line keeps a valid owed line in its text, so the breadcrumb names the owner and date (reader said: $s4_ans)" ;; esac
s4_ans=$(s4_read "$(printf '## Ticket coverage\n- a: owed %s chief by %s\n- b: owed %s operator by %s\n' "$s4_arrow" "$s4_d4" "$s4_arrow" "$s4_d3")")
case "$s4_ans" in owed$'\t'operator$'\t'"$s4_d3"$'\t'*) pass ;; *) fail "9561 S4a: two owed lines answer the earlier date and its who (reader said: $s4_ans)" ;; esac
s4_ans=$(s4_read "${s3_body}$(printf -- '- c: owed %s chief by %s\n' "$s4_arrow" "$s4_d2")")
case "$s4_ans" in owed$'\t'chief$'\t'"$s4_d2"$'\t'*) pass ;; *) fail "9561 S4a: an owed line beats a deferred-to-another-ticket line (reader said: $s4_ans)" ;; esac
s4_own=ACME-374
s4_ans=$(s4_read "$(printf '## Ticket coverage\n- a: owed %s chief by %s\n- b: deferred %s %s\n' "$s4_arrow" "$s4_d2" "$s4_arrow" "$s4_own")")
case "$s4_ans" in remaining$'\t'*) pass ;; *) fail "9561 S4a: a deferred line naming the ticket itself stays remaining work and beats an owed line (reader said: $s4_ans)" ;; esac
s4_ans=$(s4_read "$(printf '## Ticket coverage\n- a: done\n### More\n- b: owed %s chief by 2099-01-01\n' "$s4_arrow")")
case "$s4_ans" in remaining$'\t'*) pass ;; *) fail "9561 S4a: an owed line under a ### heading is never owed, so it cannot dodge ready-check's window (reader said: $s4_ans)" ;; esac
s4_ans=$(s4_read "$(printf '## Ticket coverage\n- a: done\nowed %s chief by 2099-01-01\n' "$s4_arrow")")
case "$s4_ans" in remaining$'\t'*) pass ;; *) fail "9561 S4a: an owed line that is not a list line is never owed (reader said: $s4_ans)" ;; esac
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    STUB_PR_BODY="$(printf '## Ticket coverage\n- a: owed %s operator by %s\r- c: done\n' "$s4_arrow" "$s4_d2")" \
    run_mog 0 "9561 S4a: a lone CR in the body reads as ready-check reads it (joined), so the owed line is not owed"
assert_status_row "9561 S4a: a lone CR joined the owed line to the next, so the row says remaining" \
    '.event == "merge" and .stage == "pre-merge" and .remainder == "remaining" and (has("owed") | not)'
STUB_PR_BODY="just a summary" run_mog 0 "8673: a title with no ticket key asks for no remainder"
assert_gh_has "8673: the keyless title merged" "pr merge"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" STUB_PR_BODY=$'slice 1\nRemaining: slice 2\n\n## Ticket coverage\n- rest: deferred -> ACME-9\n' \
    run_mog 0 "8673: a Remaining line beside a deferred line is one remainder"
assert_jira_log_has "8673: the breadcrumb posts both" "comment-body: Remaining: slice 2; rest: deferred -> ACME-9"

STUB_JIRA_BUILD=1 STUB_JIRA_STATUS=Done STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: partial merge leaves an already-Done ticket alone"
assert_jira_log_lacks "jira: Done ticket gets no transition" "transition"
STUB_JIRA_BUILD=1 STUB_JIRA_ISSUE_TYPE=Epic STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: partial merge never moves an Epic"
assert_jira_log_lacks "jira: Epic partial merge gets no transition" "transition"

STUB_JIRA_BUILD=1 STUB_JIRA_COMMENT_FAIL=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: partial merge with a failed comment"
assert_jira_log_lacks "jira: failed comment means no To Do transition" "transition"

STUB_JIRA_BUILD=1 STUB_STATE=CLOSED STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: closed-unmerged PR fires the closed event"
assert_jira_log_lacks "jira: closed PR makes no transition itself" "index.js transition"
assert_jira_log_has "jira: closed PR comments why" "comment-body: PR #77"
assert_funnel_has "jira: closed PR fires the funnel's closed event" "ACME-374 --event closed --pr 77"
STUB_JIRA_BUILD=1 STUB_STATE=CLOSED STUB_JIRA_ISSUE_TYPE=Epic STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: closed-unmerged PR on an Epic"
assert_funnel_not_called "jira: an Epic's closed PR fires no event"
assert_jira_log_lacks "jira: an Epic's closed PR gets no comment" "comment-body:"

STUB_JIRA_BUILD=1 STUB_JIRA_STATUS="To Do" STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" STUB_PR_BODY="Remaining: slice 2" \
    run_mog 0 "jira: partial merge on a To Do ticket still comments"
assert_jira_log_has "jira: To Do ticket still gets the Remaining comment" "comment-body: Remaining: slice 2"
assert_jira_log_lacks "jira: To Do ticket needs no transition" "index.js transition"
STUB_JIRA_BUILD=1 STUB_JIRA_STATUS="" STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" STUB_PR_BODY="Remaining: slice 2" \
    run_mog 0 "jira: partial merge with an unreadable status touches nothing"
assert_jira_log_lacks "jira: unreadable status gets no comment" "comment-body:"
assert_jira_log_lacks "jira: unreadable status gets no transition" "index.js transition"
STUB_JIRA_BUILD=1 STUB_STATE=MERGED STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: an already-MERGED PR is not treated as closed-unmerged"
assert_jira_log_lacks "jira: MERGED NOOP makes no transition" "transition"

STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: --jira-transition runs comment then transition" -- --jira-transition
assert_audit_has "jira: opted-in case records success" "jira-transition=ok key=ACME-374 status=Done"
assert_jira_log_has "jira: comment call carries the extracted key" "comment ACME-374"
assert_jira_log_has "jira: transition call carries the key + configured status" "transition ACME-374 Done"
jira_comment_ln=$(grep -n 'dist/index.js comment ' "$LAST_JIRA_LOG" | head -1 | cut -d: -f1)
jira_transition_ln=$(grep -n 'dist/index.js transition ' "$LAST_JIRA_LOG" | head -1 | cut -d: -f1)
if [ -n "$jira_comment_ln" ] && [ -n "$jira_transition_ln" ] && [ "$jira_comment_ln" -lt "$jira_transition_ln" ]; then
    pass
else
    fail "jira: comment precedes transition (comment@${jira_comment_ln:-none} transition@${jira_transition_ln:-none})"
fi

HIMMEL_CONSOLE_DOC=/nonexistent/chief.md STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "focus: a failing mark-dirty never fails the merge" -- --jira-transition
assert_audit_has "focus: the transition is still recorded ok" "jira-transition=ok key=ACME-374 status=Done"
MOG_FOCUS_DOC="$MOG_SUITE_TMP/focus-chief/chief.md"
mkdir -p "${MOG_FOCUS_DOC%/*}"; printf '# chief\nfocus-version: v1.1.3\n' > "$MOG_FOCUS_DOC"
printf 'status=ok\ngen=1\ndirty=\n' > "${MOG_FOCUS_DOC%/*}/focus-state"
# shellcheck disable=SC2016 # $JIRA_LOG, $* and $@ must reach the stub FILE unexpanded
mog_focus_order_stub() {
    mv "$1/bin/node" "$1/bin/node.real"
    printf '#!/usr/bin/env bash\ncase "$*" in *" edit ACME-374 --fix-version"*) grep -q "^dirty=." "%s" && echo "fold: dirty" >> "$JIRA_LOG" ;; esac\nexec "%s" "$@"\n' \
        "${MOG_FOCUS_DOC%/*}/focus-state" "$1/bin/node.real" > "$1/bin/node"
    chmod +x "$1/bin/node"
}
HIMMEL_CONSOLE_DOC="$MOG_FOCUS_DOC" MOG_ANCHOR_SETUP=mog_focus_order_stub STUB_JIRA_BUILD=1 STUB_JIRA_FIXVERSIONS='{"name":"v1.1.4"}' \
    STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" run_mog 0 "focus: a merge that folds the fixVersion" -- --jira-transition
if grep -q '^dirty=[0-9]' "${MOG_FOCUS_DOC%/*}/focus-state" && grep -q '^status=ok$' "${MOG_FOCUS_DOC%/*}/focus-state" \
    && [ -s "${MOG_FOCUS_DOC%/*}/focus-state.again" ]; then pass
else fail "focus: the transition marks the FOCUS page dirty ($(tr '\n' '|' < "${MOG_FOCUS_DOC%/*}/focus-state"))"; fi
if grep -q 'index.js edit ACME-374 --fix-version' "$LAST_JIRA_LOG" && ! grep -q '^fold: dirty$' "$LAST_JIRA_LOG"; then pass
else fail "focus: the mark follows the fixVersion fold ($(grep -E 'fold: dirty|index\.js edit ACME-374 ' "$LAST_JIRA_LOG" | tr '\n' '|'))"; fi
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "focus: a merge with no chief doc" -- --jira-transition
if [ -n "$(find "$LAST_TMP" -name 'focus-state*' 2>/dev/null)" ]; then fail "focus: with no chief doc nothing is marked"; else pass; fi

STUB_JIRA_BUILD=1 STUB_JIRA_TRANSITION_FAIL=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: opted-in failed transition does not fail the merge, and is surfaced" -- --jira-transition
assert_audit_has "jira: failed-transition case records the failure" "jira-transition=failed key=ACME-374 status=Done"
assert_status_row "jira: a failed Done write logs a completes=yes miss" \
    '.event == "merge" and .key == "ACME-374" and .contract == "yes" and .result == "miss" and .stage == "transition"'

STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "status: opted-in merge" -- --jira-transition
assert_status_row "status: a Done write logs moved with completes=yes" \
    '.event == "merge" and .key == "ACME-374" and .pr == "77" and .head == "abc123def456" and .contract == "yes" and .result == "moved"'
assert_funnel_not_called "status: a completes=yes merge fires no funnel event"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "status: partial merge"
assert_status_row "status: a partial merge logs noop with completes=no" \
    '.event == "merge" and .key == "ACME-374" and .contract == "no" and .result == "noop"'
assert_funnel_has "status: a partial merge fires the funnel's merge event" "ACME-374 --event merge --pr 77 --head abc123def456"
assert_funnel_has "status: the funnel reads the merged PR's repository" "--repo owner/repo"
STUB_JIRA_BUILD=1 STUB_JIRA_COMMENT_FAIL=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "status: partial merge with a failed comment"
assert_status_row "status: a partial merge whose comment failed is a miss" \
    '.event == "merge" and .contract == "no" and .result == "miss" and .stage == "comment"'
STUB_JIRA_BUILD=1 STUB_PR_TITLE="chore: tidy things up ACME-99" \
    run_mog 0 "status: no ticket tag"
assert_status_row "status: an early return is classified" '.event == "merge" and .result == "skip" and .stage == "no-ticket-tag"'
assert_funnel_not_called "status: no key, no funnel event"
STUB_JIRA_BUILD=1 STUB_JIRA_ISSUE_TYPE=Epic STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "status: Epic" -- --jira-transition
assert_status_row "status: an Epic is a classified skip" '.event == "merge" and .result == "skip" and .stage == "never-touch-type"'
STUB_JIRA_BUILD=1 STUB_JIRA_KILL_RUN=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 137 "status: a partial merge killed in the Jira step"
assert_status_row "status: a partial merge killed in the Jira step still leaves its completes=no row" \
    '.event == "merge" and .key == "ACME-374" and .pr == "77" and .head == "abc123def456" and .contract == "no" and .result == "pending"'
STUB_JIRA_BUILD=1 STUB_JIRA_KILL_RUN=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 137 "status: an opted-in merge killed in the Jira step" -- --jira-transition
assert_status_row "status: an opted-in merge killed in the Jira step still leaves its completes=yes row" \
    '.event == "merge" and .key == "ACME-374" and .contract == "yes" and .result == "pending"'
STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "status: a finished merge keeps both rows, the Jira outcome last" -- --jira-transition
assert_status_row "status: a finished merge leaves the pre-Jira row too" \
    '.event == "merge" and .contract == "yes" and .result == "pending" and .stage == "pre-jira"'
w0_title="feat(jira): [ACME-374] reconciler"
STUB_JIRA_BUILD=1 STUB_MERGE_SNAPSHOT=1 STUB_PR_TITLE="$w0_title" run_mog 0 "W0: the row exists when the merge call runs"
if jq -e -s 'map(select(.event == "merge" and .key == "ACME-374" and .pr == "77" and .head == "abc123def456" and .repo == "owner/repo" and .contract == "no" and .result == "pending" and .stage == "pre-merge")) | length == 1' \
    "$LAST_GH_LOG.rows-at-merge" >/dev/null 2>&1; then pass
else fail "W0: the pending pre-merge row is in the log before gh pr merge runs (rows then: $(cat "$LAST_GH_LOG.rows-at-merge" 2>/dev/null))"; fi
STUB_JIRA_BUILD=1 STUB_MERGE_SNAPSHOT=1 STUB_PR_TITLE="$w0_title" run_mog 0 "W0: an opted-in merge" -- --jira-transition
if jq -e -s 'map(select(.event == "merge" and .contract == "yes" and .result == "pending" and .stage == "pre-merge")) | length == 1' \
    "$LAST_GH_LOG.rows-at-merge" >/dev/null 2>&1; then pass
else fail "W0: the pre-merge row of an opted-in merge says contract=yes (rows then: $(cat "$LAST_GH_LOG.rows-at-merge" 2>/dev/null))"; fi
STUB_JIRA_BUILD=1 STUB_MERGE_KILL=before STUB_PR_TITLE="$w0_title" run_mog 137 "W0: killed before the merge lands"
assert_status_row "W0: a run killed before the merge leaves its pre-merge row" \
    '.event == "merge" and .key == "ACME-374" and .pr == "77" and .contract == "no" and .result == "pending" and .stage == "pre-merge"'
STUB_JIRA_BUILD=1 STUB_MERGE_KILL=after STUB_PR_TITLE="$w0_title" run_mog 137 "W0: killed right after the merge landed"
assert_status_row "W0: a run killed right after the merge still leaves its pending row" \
    '.event == "merge" and .key == "ACME-374" and .pr == "77" and .head == "abc123def456" and .result == "pending" and .stage == "pre-merge"'
STUB_MERGE_POLICY_REFUSED=1 STUB_PR_TITLE="$w0_title" run_mog 18 "W0: GitHub refused the merge"
assert_status_row "W0: a refused merge is marked not-merged for the same pr and head, with no contract" \
    '.event == "merge" and .key == "ACME-374" and .pr == "77" and .head == "abc123def456" and .result == "not-merged" and (has("contract") | not)'
STUB_MERGE_FAIL=1 STUB_POST_STATE=CLOSED STUB_PR_TITLE="$w0_title" run_mog 15 "W0: the merge failed and the PR is closed"
assert_status_row "W0: a failed merge of a PR that did not merge is marked not-merged" \
    '.event == "merge" and .pr == "77" and .head == "abc123def456" and .result == "not-merged"'
STUB_MERGE_FAIL=1 STUB_POST_STATE=OPEN STUB_PR_TITLE="$w0_title" run_mog 15 "W0: the merge outcome is unproven"
if jq -e -s 'map(select(.result == "not-merged")) | length == 0' "$LAST_TMP/ts/status-events.jsonl" >/dev/null 2>&1; then pass
else fail "W0: an unproven (still OPEN) merge is not marked not-merged (rows: $(cat "$LAST_TMP/ts/status-events.jsonl" 2>/dev/null))"; fi
w0_file="$(mktemp "${TMPDIR:-/tmp}/mog-w0-notdir.XXXXXX")" || { echo "FAIL: mktemp" >&2; exit 1; }
MOG_TS_DIR="$w0_file" STUB_JIRA_BUILD=1 STUB_PR_TITLE="$w0_title" run_mog 0 "W0: an unwritable status log does not block the merge"
assert_gh_has "W0: the merge still ran with an unwritable status log" "pr merge 77"
rm -f "$w0_file"
if command -v flock >/dev/null 2>&1; then
    mog_ts="$(mktemp -d "${TMPDIR:-/tmp}/mog-ts.XXXXXX")" || { echo "FAIL: mktemp -d" >&2; exit 1; }
    mkdir -p "$mog_ts/status-locks"; : > "$mog_ts/status-locks/ACME-374"
    MOG_TS_DIR="$mog_ts" MOG_WRAP="flock $mog_ts/status-locks/ACME-374" TICKET_STATUS_LOCK_WAIT=1 \
        STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
        run_mog 0 "status: Done write under a held status lock" -- --jira-transition
    assert_audit_has "status: a held lock defers the Done write" "jira-transition=deferred stage=lock key=ACME-374"
    assert_jira_log_lacks "status: a deferred Done write makes no transition" "index.js transition"
    MOG_TS_DIR="$mog_ts" assert_status_row "status: the deferral is a completes=yes row" \
        '.event == "merge" and .contract == "yes" and .result == "deferred" and .stage == "lock"'
    rm -rf "$mog_ts"
    ts_probe="$(mktemp -d "${TMPDIR:-/tmp}/mog-ts-probe.XXXXXX")" || { echo "FAIL: mktemp -d" >&2; exit 1; }
    cp "$SCRIPT_DIR/../lib/ticket-status.sh" "$ts_probe/ticket-status.sh"
    cat >>"$ts_probe/ticket-status.sh" <<'EOF'
status_event() {
    local a k=""
    for a in "$@"; do case "$a" in key=*) k=${a#key=} ;; esac; done
    if flock -n "$(ts_state_dir)/status-locks/$k" true; then echo free; else echo held; fi >> "$(ts_state_dir)/probe.log"
}
EOF
    mog_ts="$(mktemp -d "${TMPDIR:-/tmp}/mog-ts.XXXXXX")" || { echo "FAIL: mktemp -d" >&2; exit 1; }
    TS_LIB_SRC="$ts_probe/ticket-status.sh" MOG_TS_DIR="$mog_ts" STUB_JIRA_BUILD=1 STUB_JIRA_TRANSITION_FAIL=1 \
        STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
        run_mog 0 "status: failed Done write with a lock probe" -- --jira-transition
    if [ "$(tail -n 1 "$mog_ts/probe.log" 2>/dev/null)" = held ]; then pass
    else fail "status: the completes=yes merge row is written under the status lock (probe: $(cat "$mog_ts/probe.log" 2>/dev/null))"; fi
    rm -rf "$mog_ts" "$ts_probe"
fi

STUB_JIRA_BUILD=1 STUB_JIRA_ISSUE_TYPE=Epic STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: Epic ticket is never transitioned" -- --jira-transition
assert_audit_has "jira: Epic case records the never-touch skip" "jira-transition=skip=never-touch-type key=ACME-374 type=Epic"
assert_jira_log_lacks "jira: Epic case makes no jira comment call" "comment"
assert_jira_log_lacks "jira: Epic case makes no jira transition call" "transition"

STUB_JIRA_BUILD=1 STUB_JIRA_ISSUE_TYPE=Story STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: Story ticket is transitioned on --jira-transition" -- --jira-transition
assert_audit_has "jira: Story case records success" "jira-transition=ok key=ACME-374 status=Done"
assert_jira_log_has "jira: Story case comments" "comment ACME-374"
assert_jira_log_has "jira: Story case transitions" "transition ACME-374 Done"

STUB_JIRA_BUILD=1 STUB_JIRA_ISSUE_TYPE=Story STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: Story without --jira-transition leaves the status unchanged"
assert_audit_has "jira: Story bare merge records the partial skip" "jira-transition=skip=partial key=ACME-374 status-unchanged"
assert_jira_log_lacks "jira: Story bare merge never transitions to Done" "transition ACME-374 Done"

STUB_JIRA_BUILD=1 STUB_JIRA_COMMENT_FAIL=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: opted-in failed comment skips the transition" -- --jira-transition
assert_audit_has "jira: failed-comment case records the skip" "jira-transition=skip=comment-failed key=ACME-374"
assert_jira_log_lacks "jira: failed-comment case makes no jira transition call" "index.js transition"

STUB_JIRA_BUILD=1 STUB_JIRA_FIXVERSIONS='{"name":"v1.1.4"}' STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: closed ticket in a later unreleased version is folded to the current one" -- --jira-transition
assert_jira_log_has "jira: fold sets fixVersion to the current unreleased version" "edit ACME-374 --fix-version v1.1.3"
assert_audit_has "jira: fold is recorded on the audit line" "jira-transition=ok key=ACME-374 status=Done fixversion=v1.1.3"
assert_jira_log_has "8823: merge stamp carries merge-stamp" "edit-writer: merge-stamp"
assert_jira_log_lacks "8823: no merge-stamp edit goes out unnamed" "edit-writer: unset"

assert_jira_log_has "jira: the versions lookup names the ticket's project" "versions --project ACME"

STUB_JIRA_BUILD=1 STUB_JIRA_FIXVERSIONS='{"name":"v1.1.4"},{"name":"v1.1.2"}' STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: fold keeps a released version the ticket already holds" -- --jira-transition
assert_jira_log_has "jira: fold re-adds the released version" "edit ACME-374 --add-fix-version v1.1.2"

STUB_JIRA_BUILD=1 STUB_JIRA_ADD_FIX_FAIL=1 STUB_JIRA_FIXVERSIONS='{"name":"v1.1.4"},{"name":"v1.1.2"}' STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: a failed re-add of a held version names it on the audit line" -- --jira-transition
assert_audit_has "jira: failed re-add keeps the lost version recoverable" "fixversion=failed keep=v1.1.2"

STUB_JIRA_BUILD=1 STUB_JIRA_ADD_FIX_FAIL_ONCE=1 STUB_JIRA_FIXVERSIONS='{"name":"v1.1.4"},{"name":"v1.1.2"}' STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: a re-add that fails once is retried" -- --jira-transition
assert_audit_has "jira: the retried re-add leaves the fold ok" "jira-transition=ok key=ACME-374 status=Done fixversion=v1.1.3"
if [ "$(grep -c '^edit-writer: merge-stamp$' "$LAST_JIRA_LOG")" = 3 ]; then pass; else fail "8823: retry after a failed add still carries merge-stamp (jira log: $(cat "$LAST_JIRA_LOG" 2>/dev/null))"; fi  # read-sink-ok: LAST_JIRA_LOG is this suite's own stub log inside its sandbox
assert_jira_log_lacks "8823: no retry edit goes out unnamed" "edit-writer: unset"

STUB_JIRA_BUILD=1 STUB_JIRA_VERSIONS='v1.1.3\tfalse\t\nv1.1.4\tfalse\t\n' STUB_JIRA_FIXVERSIONS='{"name":"v1.1.4"}' STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: with no dated version the first unreleased one is current" -- --jira-transition
assert_jira_log_has "jira: undated fold uses the first unreleased version" "edit ACME-374 --fix-version v1.1.3"

STUB_JIRA_BUILD=1 STUB_JIRA_FIXVERSIONS='{"name":"v1.1.3"}' STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: closed ticket already in the current version is not edited" -- --jira-transition
assert_jira_log_lacks "jira: no fixVersion edit when already current" "edit "

STUB_JIRA_BUILD=1 STUB_JIRA_FIXVERSIONS='{"name":"v1.1.2"}' STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: closed ticket in a released version is not edited" -- --jira-transition
assert_jira_log_lacks "jira: no fixVersion edit for a released version" "edit "

STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: closed unversioned ticket is stamped with the current version" -- --jira-transition
assert_jira_log_has "jira: unversioned stamp sets the current unreleased version" "edit ACME-374 --fix-version v1.1.3"
assert_audit_has "jira: unversioned stamp is recorded on the audit line" "jira-transition=ok key=ACME-374 status=Done fixversion=v1.1.3"

STUB_JIRA_BUILD=1 STUB_JIRA_FIX_FAIL=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: a failed unversioned stamp is a WARN, the merge still succeeds" -- --jira-transition
assert_audit_has "jira: failed unversioned stamp is recorded" "jira-transition=ok key=ACME-374 status=Done fixversion=failed"
assert_err_has "jira: a failed stamp prints a WARN" "WARN ACME-374 closed unplaced"
assert_jira_log_has "jira: a failed stamp files a Done-fold INTAKE into the current version" "release request v1.1.3 --verb INTAKE --key ACME-374 --to v1.1.3"
assert_audit_has "jira: the Done-fold request rides the audit line" "fixversion=failed fold-request=Q-v1.1.3-0099"

STUB_JIRA_BUILD=1 STUB_JIRA_FIX_FAIL=1 STUB_JIRA_REQUEST_FAIL=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: a Done-fold request that cannot be filed still lets the merge succeed" -- --jira-transition
assert_err_has "jira: an unfiled Done-fold request is said on stderr" "Done-fold request into v1.1.3 was NOT filed"
assert_audit_has "jira: an unfiled Done-fold request is on the audit line" "fold-request=failed"

STUB_JIRA_BUILD=1 STUB_JIRA_TRANSITION_STAMPS=v1.1.3 STUB_JIRA_FIX_FAIL=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: a ticket the transition stamped is not folded again" -- --jira-transition
assert_audit_has "jira: a transition-stamped ticket records a clean move" "jira-transition=ok key=ACME-374 status=Done"
assert_audit_lacks "jira: a transition-stamped ticket is not recorded as unplaced" "fixversion=failed"
assert_jira_log_lacks "jira: a transition-stamped ticket gets no fixVersion edit" "edit ACME-374"
assert_jira_log_lacks "jira: a transition-stamped ticket files no Done-fold request" "release request"

STUB_JIRA_BUILD=1 STUB_JIRA_TRANSITION_RC3=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: a transition that closes the ticket unstamped (exit 3) is a moved status" -- --jira-transition
assert_audit_has "jira: exit 3 records the move and the failed placement" "jira-transition=ok key=ACME-374 status=Done fixversion=failed fold-request=Q-v1.1.3-0099"
assert_jira_log_lacks "jira: exit 3 makes no fixVersion edit past the deferral" "edit ACME-374"

STUB_JIRA_BUILD=1 STUB_JIRA_VERSIONS='v1.1.3\tfalse\t\nv1.1.4\tfalse\t\n' STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: unversioned stamp with no dated version uses the first unreleased one" -- --jira-transition
assert_jira_log_has "jira: undated unversioned stamp uses the first unreleased version" "edit ACME-374 --fix-version v1.1.3"

STUB_JIRA_BUILD=1 STUB_JIRA_NO_FIXVERSIONS=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: a get reply without a fixVersions field is not stamped" -- --jira-transition
assert_jira_log_lacks "jira: no fixVersion edit when the field is missing from the reply" "edit "

STUB_JIRA_BUILD=1 STUB_JIRA_VERSIONS='v1.1.1\tfalse\t2026-10-01\ttrue\nv1.1.3\tfalse\t2026-10-22\tfalse\nv1.1.4\tfalse\t\tfalse\n' STUB_JIRA_FIXVERSIONS='{"name":"v1.1.4"}' STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: an archived earlier unreleased version is not the fold target" -- --jira-transition
assert_jira_log_has "jira: fold skips the archived version and picks the live one" "edit ACME-374 --fix-version v1.1.3"

STUB_JIRA_BUILD=1 STUB_JIRA_VERSIONS='v1.1.2\ttrue\t2026-10-11\n' STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: an unversioned ticket with no unreleased version is not edited" -- --jira-transition
assert_jira_log_lacks "jira: no fixVersion edit when no unreleased version exists" "edit "

STUB_JIRA_BUILD=1 STUB_JIRA_FIXVERSIONS='{"name":"v1.1.4"}' STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "jira: bare merge (no --jira-transition) never edits fixVersion"
assert_jira_log_lacks "jira: bare merge makes no fixVersion edit" "edit "

alert_lines() { grep -c . "$LAST_ALERT_LOG" 2>/dev/null || true; }
assert_alerts() {
    local want="$1" name="$2" got; got=$(alert_lines)
    if [ "$got" = "$want" ]; then pass; else fail "$name — expected $want alert DM(s), got ${got:-0}"; fi
}

STUB_CI_RC=5 run_mog 18 "3381-a: check-ci exit 5 → exit 18"
assert_audit_has "3381-a: audit names the rule" "REFUSED reason=github-blocked phase=check-ci rule=required-check"
assert_gh_lacks  "3381-a: no merge attempted" "pr merge"
assert_alerts 1  "3381-a: exactly one operator DM"
assert_err_has   "3381-a: MERGE-BLOCKED line on stderr" "MERGE-BLOCKED owner/repo#77"
if grep -q '^555|MERGE-BLOCKED owner/repo#77' "$LAST_ALERT_LOG"; then pass; else fail "3381-a: DM goes to the operator chat with the repo#pr"; fi

mog_m1_setup() {
    cat > "$1/scripts/check-ci.sh" <<'M1CI'
#!/usr/bin/env bash
d=$(dirname "$0")
: > "$d/check-ci.ran"
. "$d/lib/merge-block-alert.sh"
merge_block_transient set owner/repo 77 "${STUB_SHA-abc123def456}"
exit 5
M1CI
    chmod +x "$1/scripts/check-ci.sh"
}
MOG_ANCHOR_SETUP=mog_m1_setup run_mog 18 "10925-M1: a transient check-ci exit 5 → exit 18"
assert_audit_has "10925-M1: the gate is still check-ci:5" "gate=check-ci:5"
assert_alerts 0  "10925-M1: no operator DM for a transient read"
assert_err_has   "10925-M1: the MERGE-BLOCKED line still prints" "MERGE-BLOCKED owner/repo#77"
assert_err_has   "10925-M1: and says nothing was sent" "transient required-set read"

mog_m3_setup() {
    mkdir -p "$1/scripts/telegram" "$1/scripts/lanes/lib"
    cp "$SCRIPT_DIR/../telegram/chief-census.sh" "$1/scripts/telegram/chief-census.sh"
    cp "$SCRIPT_DIR/../lanes/lib/claude-sessions.sh" "$1/scripts/lanes/lib/claude-sessions.sh"
}
if command -v timeout >/dev/null 2>&1; then
    M3_ROOT="$MOG_SUITE_TMP/m3"
    mkdir -p "$M3_ROOT/bridge/consoles" "$M3_ROOT/proc/41001"
    : > "$M3_ROOT/bridge/consoles/opsdesk.md"
    printf 'hb=%s pid=%s key=- tick=ok state=waiting\n' "$(date +%s)" "$$" > "$M3_ROOT/bridge/consoles/opsdesk.md.wait"
    printf 'claude\0-n\0opsdesk\0' > "$M3_ROOT/proc/41001/cmdline"
    printf '%s\n' '#!/usr/bin/env bash' "[ \"\${1:-}\" = -x ] || exit 1" 'echo 41001' > "$M3_ROOT/pgrep"
    chmod +x "$M3_ROOT/pgrep"
    go_write "$GO_ROOT" 77 "$GO_SHA"
    MERGE_WATCH_ALERT_BRIDGE_ROOT="$M3_ROOT/bridge" CLAUDE_SESSIONS_PROC="$M3_ROOT/proc" CLAUDE_SESSIONS_PGREP="$M3_ROOT/pgrep" \
        MOG_ANCHOR_SETUP=mog_m3_setup MOG_ANCHOR_GIT=1 MOG_WRAP=_as_claude HIMMEL_CONSOLE_LEG=1 HIMMEL_CONSOLE_NAME=opsdesk \
        HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" STUB_CI_RC=5 \
        run_mog 18 "10925-M3: a chief worker's exit 5 → exit 18" -- --go "$GO_ROOT/.locks/go/77.$GO_SHA"
    if [ -e "$LAST_TMP/scripts/check-ci.ran" ]; then pass; else fail "10925-M3: the stub check-ci ran"; fi
    assert_alerts 0 "10925-M3: no operator DM when a live chief owns the PR"
    eq_m3=$(grep -c '\[merge-watch owner/repo#77\]' "$M3_ROOT/bridge/consoles/opsdesk.md" 2>/dev/null || true)
    if [ "$eq_m3" = 1 ]; then pass; else fail "10925-M3: exactly one merge-watch line in the chief's inbox (got ${eq_m3:-0})"; fi
else
    echo "  SKIP: 10925-M3 needs GNU timeout"
fi

STUB_CI_RC=1 run_mog 14 "3381-b: check-ci exit 1 stays exit 14"
assert_alerts 0 "3381-b: red CI sends no DM from merge-on-green"

STUB_MERGE_STATE=BLOCKED STUB_REVIEW_DECISION=REVIEW_REQUIRED run_mog 18 "3381-c: BLOCKED + REVIEW_REQUIRED → exit 18"
assert_alerts 1 "3381-c: exactly one operator DM"
assert_audit_has "3381-c: audit names the rule" "rule=required-review"
assert_err_has "3381-c: alert names the review rule" "a required review is outstanding"

STUB_MERGE_REQUIRED_CHECK=1 STUB_POST_STATE=OPEN run_mog 18 "3381-d: gh refuses on a required check → exit 18"
assert_alerts 1 "3381-d: exactly one operator DM"
assert_audit_has "3381-d: audit names the rule" "rule=github-refusal"
assert_audit_lacks "3381-d: never pending-unconfirmed" "INDETERMINATE"
if [ "$(grep -c '^pr merge ' "$LAST_GH_LOG")" -eq 1 ]; then pass; else fail "3381-d: gh pr merge must be called exactly once (no retry)"; fi
assert_gh_lacks "3381-d: no confirmation poll after the refusal" "state,headRefOid,baseRefName"

STUB_ALERT_PRESEED=1 STUB_CI_RC=5 run_mog 18 "3381-e: repeat block on the same head → exit 18"
assert_alerts 0 "3381-e: no second DM for the same (repo, PR, head)"

STUB_ALERT_FAIL=1 STUB_CI_RC=5 run_mog 18 "3381-f: DM delivery failure keeps exit 18"
assert_err_has "3381-f: says the delivery failed" "DM delivery failed"

restart_title='fix(x): [ACME-1] restart'
restart_other_title='fix(x): [ACME-1] another title'
restart_other_sha=0123456789abcdef0123456789abcdef01234567
restart_run() { STUB_PR_TITLE="$restart_title" run_mog "$@"; }
restart_rows_where() {
    local f="$LAST_TMP/ts/status-events.jsonl"
    if [ -f "$f" ]; then jq -s -c "[.[] | select($1)]" "$f" 2>/dev/null || echo 'unreadable'; else echo '[]'; fi
}
restart_row_json() { restart_rows_where '.event == "merge-restart"'; }
assert_restart_row() {
    local want="$1" name="$2" got
    got=$(restart_row_json | jq -r 'if length == 1 then .[0].result else "rows=\(length)" end' 2>/dev/null || echo "unreadable")
    if [ "$got" = "$want" ]; then pass; else fail "$name — expected one merge-restart row with result=$want, got $got"; fi
}
assert_no_restart_row() {
    local got; got=$(restart_row_json | jq -r 'length' 2>/dev/null || echo "unreadable")
    if [ "$got" = 0 ]; then pass; else fail "$1 — expected no merge-restart row, got $got"; fi
}
assert_gh_count() {
    local want="$1" pattern="$2" name="$3" got
    got=$(grep -c -- "$pattern" "$LAST_GH_LOG" 2>/dev/null || true)
    if [ "${got:-0}" = "$want" ]; then pass; else fail "$name — expected $want gh log line(s) matching '$pattern', got ${got:-0}"; fi
}
restart_sleeps() { grep -cx -- "$1" "$restart_root/sleeps.log" 2>/dev/null || true; }
assert_restart_sleeps() {
    local want="$1" arg="$2" name="$3" got; got=$(restart_sleeps "$arg")
    if [ "${got:-0}" = "$want" ]; then pass; else fail "$name — expected $want logged sleep(s) of $arg, got ${got:-0}"; fi
}
restart_head_setup() {
    local a="$1" g="git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null"
    printf 'x\n' > "$a/restart.txt"
    $g -C "$a" add restart.txt && $g -C "$a" commit -qm restart || return 1
    MOG_SETUP_SHA="$($g -C "$a" rev-parse HEAD)"
}
restart_root=$(mktemp -d -t mog-restart.XXXXXX) || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
cat > "$restart_root/sleeper.sh" <<'RESTART_SLEEPER'
#!/usr/bin/env bash
printf '%s\n' "$1" >> "$RESTART_SLEEP_LOG"
RESTART_SLEEPER
chmod +x "$restart_root/sleeper.sh"
export RESTART_SLEEP_LOG="$restart_root/sleeps.log"
printf 'return 1\n' > "$restart_root/lib-fails.sh"
restart_arrow=$'\xe2\x86\x92'

: > "$restart_root/sleeps.log"
STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_PENDING_TIMES=2 restart_run 0 "11523-restart-retry: a restart that settles green merges on one retry"
assert_alerts 0 "11523-restart-retry: no DM"
assert_gh_count 2 '^pr merge ' "11523-restart-retry: two merge calls"
assert_gh_count 2 '^pr merge .*--match-head-commit abc123def456' "11523-restart-retry: both calls pin the certified sha"
assert_audit_has "11523-restart-retry: the probe saw a restart" "RESTART-PROBE result=restart"
assert_audit_has "11523-restart-retry: the retry names the check" "MERGE-RETRY reason=required-check-restart checks=codeowner-review-gate"
assert_audit_lacks "11523-restart-retry: no refusal line" "rule=github-refusal"
assert_restart_row retried "11523-restart-retry"

STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_NEW=1 restart_run 0 "11523-restart-new: a restart already finished when probed merges on one retry"
assert_alerts 0 "11523-restart-new: no DM"
assert_gh_count 2 '^pr merge ' "11523-restart-new: two merge calls"
assert_restart_row retried "11523-restart-new"

STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_BEFORE_GATE=2 restart_run 0 "11523-restart-skew: a completion inside the 5 s skew counts as a restart"
assert_gh_count 2 '^pr merge ' "11523-restart-skew: two merge calls"
assert_restart_row retried "11523-restart-skew"

STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_PENDING_TIMES=99 restart_run 14 "11523-restart-still-pending: a restart still pending after the wait exits 14"
assert_alerts 0 "11523-restart-still-pending: no DM"
assert_gh_count 1 '^pr merge ' "11523-restart-still-pending: one merge call"
assert_audit_has "11523-restart-still-pending: audited" "REFUSED reason=gate-not-green phase=merge-restart-wait"
assert_gh_count 26 '^pr checks ' "11523-restart-still-pending: the first probe, 24 polls and the settle probe"
assert_restart_row pending "11523-restart-still-pending"

: > "$restart_root/sleeps.log"
MOG_SLEEP_CMD="$restart_root/sleeper.sh" STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_PENDING_TIMES=2 restart_run 0 "11523-restart-sleeps: the wait sleeps 5 s per poll and 10 s once"
restart_seq=$(paste -sd, "$restart_root/sleeps.log")
if [ "$restart_seq" = "5,5,10" ]; then pass; else fail "11523-restart-sleeps: expected exactly the sleeps 5,5,10, got ${restart_seq:-none}"; fi

: > "$restart_root/sleeps.log"
MOG_SLEEP_CMD="$restart_root/sleeper.sh" MERGE_ON_GREEN_RESTART_DEADLINE_SECS=0 STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_PENDING_TIMES=99 \
    restart_run 14 "11523-restart-deadline: a deadline of 0 ends the wait at the first check"
assert_gh_count 1 '^pr checks ' "11523-restart-deadline: only the first probe is read"
assert_restart_sleeps 0 5 "11523-restart-deadline: no poll sleep"
assert_restart_row pending "11523-restart-deadline"

: > "$restart_root/sleeps.log"
MOG_SLEEP_CMD="$restart_root/sleeper.sh" MERGE_ON_GREEN_RESTART_DEADLINE_SECS=3 STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_PENDING_TIMES=99 \
    restart_run 14 "11523-restart-deadline-sleep: a sleep that would reach the deadline is not slept"
assert_gh_count 1 '^pr checks ' "11523-restart-deadline-sleep: one probe read"
assert_restart_sleeps 0 5 "11523-restart-deadline-sleep: the 5 s sleep is not taken"
assert_restart_row pending "11523-restart-deadline-sleep"

: > "$restart_root/sleeps.log"
MOG_SLEEP_CMD="$restart_root/sleeper.sh" MERGE_ON_GREEN_RESTART_DEADLINE_SECS=0 STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_NEW=1 \
    restart_run 14 "11523-restart-deadline-settled: a wait settled at the deadline does not retry"
assert_gh_count 1 '^pr merge ' "11523-restart-deadline-settled: one merge call"
assert_restart_sleeps 0 10 "11523-restart-deadline-settled: no settle pause"
assert_err_has "11523-restart-deadline-settled: says the deadline was reached" "restart wait reached its deadline"
assert_alerts 0 "11523-restart-deadline-settled: no DM"
assert_restart_row deadline "11523-restart-deadline-settled"

STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_PENDING_TIMES=2 restart_run 0 "11523-restart-read-timeout: every wait read is cut at 20 s"
restart_t_all=$(grep -c '^GH_READ_TIMEOUT=' "$LAST_GH_LOG" || true)
restart_t_20=$(grep -c '^GH_READ_TIMEOUT=20 ' "$LAST_GH_LOG" || true)
restart_t_checks=$(grep -c ' pr-checks$' "$LAST_GH_LOG" || true)
restart_t_view=$(grep -c ' pr-view-restart$' "$LAST_GH_LOG" || true)
if [ "${restart_t_checks:-0}" -ge 1 ] && [ "${restart_t_view:-0}" -ge 1 ] && [ "${restart_t_all:-0}" = "${restart_t_20:-x}" ]; then pass
else fail "11523-restart-read-timeout: expected every pr checks and pr view read at 20 (reads=${restart_t_all:-0} at20=${restart_t_20:-0} checks=${restart_t_checks:-0} view=${restart_t_view:-0})"; fi

STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_PENDING_TIMES=1 STUB_RESTART_HEAD="$restart_other_sha" restart_run 14 "11523-restart-head-moved: a moved head never gets a second merge call"
assert_gh_count 1 '^pr merge ' "11523-restart-head-moved: one merge call"
assert_gh_lacks "11523-restart-head-moved: no merge names the other sha" "$restart_other_sha"
assert_alerts 0 "11523-restart-head-moved: no DM"
assert_audit_has "11523-restart-head-moved: audited" "REFUSED reason=pr-changed-during-restart-wait"
assert_restart_row pr-changed "11523-restart-head-moved"

STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_PENDING_TIMES=1 STUB_RESTART_TITLE="$restart_other_title" restart_run 14 "11523-restart-title-changed: a changed title never gets a second merge call"
assert_gh_count 1 '^pr merge ' "11523-restart-title-changed: one merge call"
assert_restart_row pr-changed "11523-restart-title-changed"

STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_PENDING_TIMES=1 STUB_RESTART_STATE=CLOSED restart_run 14 "11523-restart-closed: a closed PR never gets a second merge call"
assert_gh_count 1 '^pr merge ' "11523-restart-closed: one merge call"
assert_restart_row pr-changed "11523-restart-closed"

STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_PENDING_TIMES=1 STUB_RESTART_BASE=other restart_run 14 "11523-restart-base-changed: a changed base never gets a second merge call"
assert_gh_count 1 '^pr merge ' "11523-restart-base-changed: one merge call"
assert_restart_row pr-changed "11523-restart-base-changed"

STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_PENDING_TIMES=1 STUB_RESTART_STATE=MERGED restart_run 0 "11523-restart-merged-meanwhile: a PR merged by hand takes the recovery poll"
assert_gh_count 1 '^pr merge ' "11523-restart-merged-meanwhile: one merge call"
assert_alerts 0 "11523-restart-merged-meanwhile: no DM"
assert_restart_row merged-meanwhile "11523-restart-merged-meanwhile"

STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_PENDING_TIMES=1 STUB_PRIVATE_RESTART=false restart_run 12 "11523-restart-repo-public: a repo made public never gets a second merge call"
assert_gh_count 1 '^pr merge ' "11523-restart-repo-public: one merge call"
assert_alerts 0 "11523-restart-repo-public: no DM"
assert_restart_row repo-changed "11523-restart-repo-public"

STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_PENDING_TIMES=2 STUB_RESTART_BODY='Remaining: a different slice' restart_run 0 "11523-restart-body-edit: a body edited during the wait still merges on one retry"
assert_alerts 0 "11523-restart-body-edit: no DM"
assert_gh_count 2 '^pr merge ' "11523-restart-body-edit: two merge calls"
assert_restart_row retried "11523-restart-body-edit"
restart_pre=$(restart_rows_where '.event == "merge" and .stage == "pre-merge"' | jq -r 'length')
if [ "$restart_pre" = 1 ]; then pass; else fail "11523-restart-body-edit: expected exactly one pre-merge row, got $restart_pre"; fi

restart_owed_due=$(s4_day 7)
STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_PENDING_TIMES=2 STUB_RESTART_BODY=$'## Ticket coverage\n- a: done\n- b: owed '"$restart_arrow"' proof by '"$restart_owed_due"$'\n' \
    restart_run 0 "11523-restart-body-remainder-changed: a body whose remainder kind changed writes a second pre-merge row"
assert_gh_count 2 '^pr merge ' "11523-restart-body-remainder-changed: two merge calls"
restart_pre=$(restart_rows_where '.event == "merge" and .stage == "pre-merge"' | jq -r 'length')
if [ "$restart_pre" = 2 ]; then pass; else fail "11523-restart-body-remainder-changed: expected two pre-merge rows, got $restart_pre"; fi
if jq -e -s --arg d "$restart_owed_due" '[.[] | select(.event == "merge" and .stage == "pre-merge")] | .[1] | .remainder == "owed" and .owed_due == $d' "$LAST_TMP/ts/status-events.jsonl" >/dev/null 2>&1; then pass
else fail "11523-restart-body-remainder-changed: the second pre-merge row lacks remainder=owed owed_due=$restart_owed_due"; fi

restart_one=$'## Ticket coverage\n- a: done\n- b: owed '"$restart_arrow"' proof by '"$restart_owed_due"$'\n'
STUB_PR_BODY="$restart_one" STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_PENDING_TIMES=2 STUB_RESTART_BODY="$restart_one"'- c: owed '"$restart_arrow"' proof by '"$restart_owed_due"$'\n' \
    restart_run 0 "10361-restart-owed-lines-added: an owed line added during the wait writes a second pre-merge row"
if jq -e -s '[.[] | select(.event == "merge" and .stage == "pre-merge") | .owed_n] == ["1", "2"]' "$LAST_TMP/ts/status-events.jsonl" >/dev/null 2>&1; then pass
else fail "10361-restart-owed-lines-added: the pre-merge rows do not count 1 then 2 owed lines"; fi

STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_PENDING_TIMES=2 STUB_RESTART_BODY='just a summary' restart_run 26 "11523-restart-body-no-remainder: a body that now records no remainder is refused by the body gate"
assert_gh_count 1 '^pr merge ' "11523-restart-body-no-remainder: one merge call"
assert_alerts 0 "11523-restart-body-no-remainder: no DM"
assert_audit_has "11523-restart-body-no-remainder: audited" "REFUSED reason=partial-remainder-missing"
assert_restart_row regate-refused "11523-restart-body-no-remainder"
assert_status_row "11523-restart-body-no-remainder: a not-merged row names the stage" '.event == "merge" and .result == "not-merged" and .stage == "restart-gate-3d"'

STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_NEW=1 STUB_RESTART_HEAD="$restart_other_sha" restart_run 14 "11523-restart-head-moved-no-poll: the check before the retry sees a moved head"
assert_gh_count 1 '^pr merge ' "11523-restart-head-moved-no-poll: one merge call"
assert_restart_row pr-changed "11523-restart-head-moved-no-poll"

STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_NEW=1 STUB_RESTART_TITLE_AFTER_FILES=2 STUB_RESTART_TITLE_LATE="$restart_other_title" restart_run 14 "11523-restart-title-after-pre-retry: a title changed during the pre-retry steps never gets a second merge call"
assert_gh_count 1 '^pr merge ' "11523-restart-title-after-pre-retry: one merge call"
assert_restart_row pr-changed "11523-restart-title-after-pre-retry"

STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_NEW=1 STUB_PRIVATE_RESTART=false restart_run 12 "11523-restart-repo-public-no-poll: the check before the retry sees a public repo"
assert_gh_count 1 '^pr merge ' "11523-restart-repo-public-no-poll: one merge call"
assert_restart_row repo-changed "11523-restart-repo-public-no-poll"

STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_PENDING_TIMES=1 STUB_RESTART_FAIL=1 restart_run 14 "11523-restart-pr-unreadable: an unreadable PR read never gets a second merge call"
assert_gh_count 1 '^pr merge ' "11523-restart-pr-unreadable: one merge call"
assert_restart_row pr-changed "11523-restart-pr-unreadable"

STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_PENDING_TIMES=1 STUB_REPO_RESTART_FAIL=1 restart_run 12 "11523-restart-repo-unreadable: an unreadable repo read never gets a second merge call"
assert_gh_count 1 '^pr merge ' "11523-restart-repo-unreadable: one merge call"
assert_restart_row repo-changed "11523-restart-repo-unreadable"

STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_PENDING_TIMES=1 STUB_REPO_RESTART_FAIL=2 restart_run 12 "11523-restart-repo-fails-with-output: a failed repo read that still prints matching metadata never gets a second merge call"
assert_gh_count 1 '^pr merge ' "11523-restart-repo-fails-with-output: one merge call"
assert_restart_row repo-changed "11523-restart-repo-fails-with-output"

STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_PENDING_TIMES=1 STUB_REQ_CHECKS_RED=1 restart_run 14 "11523-restart-settles-red: a restart that settles red alerts once and exits 14"
assert_gh_count 1 '^pr merge ' "11523-restart-settles-red: one merge call"
assert_alerts 1 "11523-restart-settles-red: one DM"
if grep -q 'FAILED after restarting' "$LAST_ALERT_LOG"; then pass; else fail "11523-restart-settles-red: the DM lacks 'FAILED after restarting' ($(cat "$LAST_ALERT_LOG" 2>/dev/null))"; fi # read-sink-ok: the suite's own alert-log fixture file
assert_audit_has "11523-restart-settles-red: audited" "rule=required-check-failed"
assert_audit_lacks "11523-restart-settles-red: no refusal line" "rule=github-refusal"
assert_restart_row red "11523-restart-settles-red"

MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP=restart_head_setup STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_PENDING_TIMES=1 STUB_REQ_CHECKS_RED=1 \
    restart_run 14 "11523-restart-red-from-worktree: a red restart alerts from a checkout whose HEAD is the PR head"
assert_alerts 1 "11523-restart-red-from-worktree: one DM"
assert_restart_row red "11523-restart-red-from-worktree"

STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_MIXED=1 restart_run 14 "11523-restart-red-and-pending: a red beside a pending check ends the wait at once"
assert_alerts 1 "11523-restart-red-and-pending: one DM"
assert_gh_count 1 '^pr checks ' "11523-restart-red-and-pending: one probe read"
if grep -q 'FAILED after restarting at the merge call: pr-title-lint$' "$LAST_ALERT_LOG"; then pass; else fail "11523-restart-red-and-pending: the DM names the failed check and not the pending one ($(cat "$LAST_ALERT_LOG" 2>/dev/null))"; fi # read-sink-ok: the suite's own alert-log fixture file
assert_audit_has "11523-restart-red-and-pending: the audit line names the failed check" "rule=required-check-failed polls=0 checks=pr-title-lint repo=owner/repo"
assert_restart_row red "11523-restart-red-and-pending"

MBA_LIB_SRC="$restart_root/lib-fails.sh" STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_PENDING_TIMES=1 STUB_REQ_CHECKS_RED=1 \
    restart_run 14 "11523-restart-red-no-alert-lib: a red restart without the alert lib still prints MERGE-BLOCKED"
assert_err_has "11523-restart-red-no-alert-lib: the MERGE-BLOCKED line is printed" "MERGE-BLOCKED owner/repo#77"
assert_err_lacks "11523-restart-red-no-alert-lib: no missing command" "command not found"
assert_restart_row red "11523-restart-red-no-alert-lib"

STUB_MERGE_POLICY_REFUSED=1 restart_run 18 "11523-settled-refusal: a refusal with every check settled keeps exit 18 and its DM"
assert_gh_count 1 '^pr merge ' "11523-settled-refusal: one merge call"
assert_alerts 1 "11523-settled-refusal: one DM"
assert_audit_has "11523-settled-refusal: audited as today" "REFUSED reason=policy-refused phase=merge rule=github-refusal"
assert_audit_has "11523-settled-refusal: the probe saw no restart" "RESTART-PROBE result=none"
assert_audit_lacks "11523-settled-refusal: no retry" "MERGE-RETRY"
assert_restart_row none "11523-settled-refusal"

STUB_MERGE_POLICY_REFUSED=1 STUB_REQ_CHECKS_BEFORE_GATE=10 restart_run 18 "11523-settled-after-ci: a check that finished 10 s before the gate is no restart"
assert_gh_count 1 '^pr merge ' "11523-settled-after-ci: one merge call"
assert_audit_has "11523-settled-after-ci: the probe saw no restart" "RESTART-PROBE result=none"
assert_restart_row none "11523-settled-after-ci"

STUB_MERGE_POLICY_REFUSED=1 STUB_REQ_CHECKS_ZERO_TIME=1 restart_run 18 "11523-settled-zero-time: a status context with the zero completion time is a valid, settled read"
assert_audit_has "11523-settled-zero-time: the probe saw no restart" "RESTART-PROBE result=none"
assert_restart_row none "11523-settled-zero-time"

STUB_MERGE_POLICY_REFUSED=1 STUB_REQ_CHECKS_ZERO_TIME=1 STUB_REQ_CHECKS_ZERO_VALUE=0001-01-01Tgarbage restart_run 18 "11523-probe-bad-zero-time: a timestamp that only starts like the zero time is unreadable"
assert_audit_has "11523-probe-bad-zero-time: audited" "RESTART-PROBE result=unreadable"
assert_restart_row unreadable "11523-probe-bad-zero-time"

STUB_MERGE_POLICY_REFUSED_TIMES=2 STUB_REQ_CHECKS_PENDING_TIMES=1 restart_run 18 "11523-retry-refused: a refused retry exits 18 with one DM"
assert_gh_count 2 '^pr merge ' "11523-retry-refused: two merge calls"
assert_alerts 1 "11523-retry-refused: one DM"
assert_audit_has "11523-retry-refused: the refusal line names the second attempt" "attempt=2"
assert_restart_row retry-refused "11523-retry-refused"

STUB_MERGE_POLICY_REFUSED=1 STUB_REQ_CHECKS_FAIL_AFTER=0 restart_run 18 "11523-probe-unreadable: an unreadable first probe takes today's path"
assert_gh_count 1 '^pr merge ' "11523-probe-unreadable: one merge call"
assert_alerts 1 "11523-probe-unreadable: one DM"
assert_audit_has "11523-probe-unreadable: audited" "RESTART-PROBE result=unreadable"
assert_restart_row unreadable "11523-probe-unreadable"

STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_PENDING_TIMES=5 STUB_REQ_CHECKS_FAIL_AFTER=2 restart_run 18 "11523-probe-unreadable-in-wait: a probe that fails during the wait exits 18 with one DM"
assert_gh_count 1 '^pr merge ' "11523-probe-unreadable-in-wait: one merge call"
assert_alerts 1 "11523-probe-unreadable-in-wait: one DM"
assert_restart_row probe-unreadable "11523-probe-unreadable-in-wait"

STUB_MERGE_POLICY_REFUSED=1 STUB_REQ_CHECKS_MALFORMED=1 restart_run 18 "11523-probe-malformed: a probe line with two fields is unreadable"
assert_gh_count 1 '^pr merge ' "11523-probe-malformed: one merge call"
assert_audit_has "11523-probe-malformed: audited" "RESTART-PROBE result=unreadable"
assert_restart_row unreadable "11523-probe-malformed"

STUB_MERGE_BASE_MODIFIED=1 STUB_POST_STATE=OPEN restart_run 15 "11523-no-probe-off-refusal: a base-modified failure makes no probe"
assert_gh_lacks "11523-no-probe-off-refusal: no pr checks read (base modified)" "pr checks"
assert_audit_lacks "11523-no-probe-off-refusal: no RESTART-PROBE line (base modified)" "RESTART-PROBE"
assert_no_restart_row "11523-no-probe-off-refusal: base modified"
STUB_MERGE_FAIL=1 STUB_POST_STATE=OPEN restart_run 15 "11523-no-probe-off-refusal: a generic merge failure makes no probe"
assert_gh_lacks "11523-no-probe-off-refusal: no pr checks read (generic failure)" "pr checks"
assert_audit_lacks "11523-no-probe-off-refusal: no RESTART-PROBE line (generic failure)" "RESTART-PROBE"
assert_no_restart_row "11523-no-probe-off-refusal: generic failure"
restart_run 0 "11523-no-probe-off-refusal: a plain merge makes no probe"
assert_gh_lacks "11523-no-probe-off-refusal: no pr checks read (plain merge)" "pr checks"
assert_audit_lacks "11523-no-probe-off-refusal: no RESTART-PROBE line (plain merge)" "RESTART-PROBE"
assert_no_restart_row "11523-no-probe-off-refusal: plain merge"

STUB_PR_BODY='just a summary' restart_run 26 "11523-gate-3d-first-run: a partial merge with no remainder is refused before any merge call"
assert_audit_has "11523-gate-3d-first-run: audited as today" "REFUSED reason=partial-remainder-missing"
assert_gh_lacks "11523-gate-3d-first-run: no merge call" "pr merge"
assert_err_lacks "11523-gate-3d-first-run: no missing command on stderr" "command not found"
assert_no_restart_row "11523-gate-3d-first-run"
restart_nm=$(restart_rows_where '.result == "not-merged"' | jq -r 'length')
if [ "${restart_nm:-unreadable}" = 0 ]; then pass; else fail "11523-gate-3d-first-run: expected no not-merged row, got $restart_nm"; fi
rm -rf "$restart_root"

MOG_NO_HIMMEL_REPO=1 STUB_CI_RC=0 run_mog 19 "3475-b: HIMMEL_REPO empty refuses (exit 19), never falls back to the sibling"
assert_err_has "3475-b: names the missing anchor" "HIMMEL_REPO"
if [ -e "$LAST_TMP/scripts/check-ci.ran" ]; then
    fail "3475-b: the worktree's own check-ci.sh ran despite HIMMEL_REPO being empty"
else
    pass
fi
MOG_UNSET_HIMMEL_REPO=1 STUB_CI_RC=0 run_mog 19 "3483: HIMMEL_REPO unset (env -u) refuses (exit 19), never falls back to the sibling"
assert_err_has "3483: names the missing anchor" "HIMMEL_REPO"
if [ -e "$LAST_TMP/scripts/check-ci.ran" ]; then
    fail "3483: the worktree's own check-ci.sh ran despite HIMMEL_REPO being unset"
else
    pass
fi
# shellcheck disable=SC2016 # expands in the child, by design
if HIMMEL_REPO=x env -u HIMMEL_REPO bash -c '[ -z "${HIMMEL_REPO+set}" ]'; then pass; else fail "3483 control: env -u HIMMEL_REPO left the variable set"; fi

STUB_CI_RC=0 run_mog 0 "3475-a: worktree is its own anchor (byte-identical) behaves as before"
if [ -e "$LAST_TMP/scripts/check-ci.ran" ]; then pass; else fail "3475-a: the anchor's (== worktree's) check-ci.sh never ran"; fi

if [ "$(cat "$LAST_TMP/scripts/check-ci.postgo" 2>/dev/null)" = 1 ]; then pass; else fail "4071: merge-on-green did not mark its check-ci call post-GO (MERGE_WATCH_POST_GO=1)"; fi

mog4136_calls() { cat "$LAST_TMP/scripts/check-ci.count" 2>/dev/null || echo 0; }

mog12948_args() { paste -sd, - < "$LAST_TMP/scripts/check-ci.args"; }
unset MERGE_ON_GREEN_CI_LOOK CHECK_CI_SETTLE
STUB_CI_RC=0 run_mog 0 "12948-a: a green look merges"
if [ "$(mog12948_args)" = "--no-wait --settle 15" ]; then pass; else fail "12948-a: one look with its settle, no CI wait; calls were: $(mog12948_args)"; fi
STUB_CI_RCS="7 0" run_mog 0 "12948-b: a pending look goes into the CI wait and merges"
if [ "$(mog12948_args)" = "--no-wait --settle 15," ]; then pass; else fail "12948-b: the wait follows the look, calls were: $(mog12948_args)"; fi
STUB_CI_RED_AT=10 STUB_CI_RC=0 run_mog 14 "12948-j: a check turning red 10 s after the first read is still caught"
assert_gh_lacks "12948-j: a late red never merges" "pr merge"
CHECK_CI_SETTLE=30 STUB_CI_RC=0 run_mog 0 "12948-k: a longer CHECK_CI_SETTLE reaches the look"
if [ "$(mog12948_args)" = "--no-wait --settle 40" ]; then pass; else fail "12948-k: the settle is CHECK_CI_SETTLE plus 10, calls were: $(mog12948_args)"; fi
STUB_CI_RCS="5 0" run_mog 18 "12948-l: a required check missing at the look refuses at once"
if [ "$(mog4136_calls)" = 1 ]; then pass; else fail "12948-l: exit 5 is never waited on, check-ci ran $(mog4136_calls)"; fi
assert_gh_lacks "12948-l: exit 5 never merges" "pr merge"
STUB_CI_RCS="7" run_mog 14 "12948-m: still pending after the look and the capped wait refuses"
if [ "$(mog4136_calls)" = 4 ]; then pass; else fail "12948-m: one look and three rounds, check-ci ran $(mog4136_calls)"; fi
assert_gh_lacks "12948-m: still pending never merges" "pr merge"
STUB_CI_RCS="2 0" STUB_ROUND_STATE=CLOSED run_mog 14 "12948-n: a pull request no longer open after an unreadable look refuses"
if [ "$(mog4136_calls)" = 1 ]; then pass; else fail "12948-n: no wait on a closed pull request, check-ci ran $(mog4136_calls)"; fi
assert_gh_lacks "12948-n: a closed pull request never merges" "pr merge"
STUB_CI_RCS="64 0" run_mog 0 "12948-o: a look check-ci refuses as a usage error goes into the CI wait, which decides"
if [ "$(mog4136_calls)" = 2 ]; then pass; else fail "12948-o: exit 64 goes into the wait, check-ci ran $(mog4136_calls)"; fi
STUB_CI_RCS="2 0" run_mog 0 "12948-g: an unreadable look goes into the CI wait, which decides"
if [ "$(mog4136_calls)" = 2 ]; then pass; else fail "12948-g: exit 2 goes into the wait, check-ci ran $(mog4136_calls)"; fi
STUB_CI_RCS="2 2" run_mog 14 "12948-h: still unreadable after the wait refuses (exit 14)"
assert_gh_lacks "12948-h: still unreadable never merges" "pr merge"
STUB_CI_RCS="2 0" STUB_ROUND_HEAD=feedface0000 run_mog 14 "12948-i: a head that moved between the looks refuses, never re-watched"
if [ "$(mog4136_calls)" = 1 ]; then pass; else fail "12948-i: no wait after the head moved, check-ci ran $(mog4136_calls)"; fi
assert_audit_has "12948-i: the refusal is the gate's exit 2" "REFUSED reason=gate-not-green gate=check-ci:2"
assert_gh_lacks "12948-i: a moved head never merges" "pr merge"
for mog12948_rc in 1 3; do
    STUB_CI_RCS="$mog12948_rc 0" run_mog 14 "12948-c: a look that exits $mog12948_rc refuses at once"
    if [ "$(mog4136_calls)" = 1 ]; then pass; else fail "12948-c: exit $mog12948_rc is never waited on, check-ci ran $(mog4136_calls)"; fi
    assert_gh_lacks "12948-c: exit $mog12948_rc never merges" "pr merge"
done
STUB_CI_RCS="6 0" run_mog 0 "12948-e: a blocked merge state at the look gets the CI wait's grace, then merges"
if [ "$(mog4136_calls)" = 2 ]; then pass; else fail "12948-e: exit 6 goes into the wait, check-ci ran $(mog4136_calls)"; fi
STUB_CI_RCS="6 6" run_mog 18 "12948-f: still blocked after the wait refuses (exit 18)"
assert_gh_lacks "12948-f: still blocked never merges" "pr merge"
MERGE_ON_GREEN_CI_LOOK=0 STUB_CI_RC=0 run_mog 0 "12948-d: the switch brings the CI wait back"
if [ "$(mog4136_calls)" = 1 ] && [ "$(mog12948_args)" = "" ]; then pass; else fail "12948-d: one call and no look under the switch, ran $(mog4136_calls): $(mog12948_args)"; fi

export MERGE_ON_GREEN_CI_LOOK=0
STUB_CI_RCS="7 0" run_mog 0 "4136-a: one DEADLINE-PENDING round, then green, merges"
if [ "$(mog4136_calls)" = 2 ]; then pass; else fail "4136-a: check-ci should run twice, ran $(mog4136_calls)"; fi
if [ "$(grep -c '^1$' "$LAST_TMP/scripts/check-ci.distinct" 2>/dev/null)" = 2 ]; then pass; else fail "4136-a: every check-ci call must carry CHECK_CI_DISTINCT_DEADLINE=1"; fi
assert_gh_has "4136-a: the head is re-read, pinned to this PR, before the re-watch" "pr view 77 --repo owner/repo --json state,headRefOid --jq"
assert_gh_has "4136-a: the merge happened" "pr merge"

STUB_CI_RCS="7 7 7 7" run_mog 14 "4136-b: still pending after the cap refuses (exit 14)"
if [ "$(mog4136_calls)" = 3 ]; then pass; else fail "4136-b: the cap is 3 check-ci rounds, ran $(mog4136_calls)"; fi
assert_audit_has "4136-b: audit names the deadline-pending refusal" "REFUSED reason=gate-not-green gate=check-ci:7 rounds=3"
assert_gh_lacks "4136-b: no merge attempted" "pr merge"

STUB_CI_RCS="7 1" run_mog 14 "4136-c: pending then RED refuses (exit 14), never merges"
if [ "$(mog4136_calls)" = 2 ]; then pass; else fail "4136-c: a red ends the loop at once, ran $(mog4136_calls)"; fi
assert_gh_lacks "4136-c: no merge attempted" "pr merge"
for mog4136_rc in 1 2 3; do
    STUB_CI_RCS="$mog4136_rc 0" run_mog 14 "4136-d: check-ci exit $mog4136_rc refuses on round 1 (no re-watch)"
    if [ "$(mog4136_calls)" = 1 ]; then pass; else fail "4136-d: exit $mog4136_rc must not loop, check-ci ran $(mog4136_calls)"; fi
    assert_gh_lacks "4136-d: exit $mog4136_rc never re-reads for another round" "--json state,headRefOid --jq"
    assert_gh_lacks "4136-d: exit $mog4136_rc never merges" "pr merge"
done

STUB_CI_RCS="7 0" STUB_ROUND_HEAD=feedface0000 run_mog 14 "4136-e: head moved during the wait refuses (exit 14)"
if [ "$(mog4136_calls)" = 1 ]; then pass; else fail "4136-e: no re-watch after the head moved, ran $(mog4136_calls)"; fi
assert_audit_has "4136-e: audit names the moved head" "REFUSED reason=head-moved-during-ci-wait"
assert_gh_lacks "4136-e: no merge attempted" "pr merge"
STUB_CI_RCS="7 0" STUB_ROUND_STATE=CLOSED run_mog 14 "4136-f: PR closed during the wait refuses (exit 14)"
assert_gh_lacks "4136-f: no merge attempted" "pr merge"
STUB_CI_RCS="7 0" STUB_ROUND_FAIL=1 run_mog 14 "4136-g: an unreadable re-read refuses (fail closed, exit 14)"
if [ "$(mog4136_calls)" = 1 ]; then pass; else fail "4136-g: no re-watch on an unreadable head, ran $(mog4136_calls)"; fi
assert_gh_lacks "4136-g: no merge attempted" "pr merge"
unset MERGE_ON_GREEN_CI_LOOK

mog3475_base=$(mktemp -d "${TMPDIR:-/tmp}/mog-3475-anchor.XXXXXX")
if [ -z "$mog3475_base" ] || [ ! -d "$mog3475_base" ]; then
    fail "3475-core setup: mktemp -d produced no sandbox — refusing to build fixture paths on an empty root"
else
    mog3475_worktree="$mog3475_base/worktree"
    mog3475_anchor="$mog3475_base/anchor"
    mkdir -p "$mog3475_worktree" "$mog3475_anchor"
    STUB_CI_RC=1 mog_build_fixture "$mog3475_worktree" || { echo "FAIL: mog_build_fixture setup" >&2; exit 1; }
    STUB_CI_RC=0 mog_build_fixture "$mog3475_anchor" || { echo "FAIL: mog_build_fixture setup" >&2; exit 1; }
    mog3475_gh="$mog3475_worktree/gh.log"; : > "$mog3475_gh"
    mog3475_clear="$mog3475_worktree/clear.log"; : > "$mog3475_clear"
    mog3475_audit="$mog3475_worktree/audit.log"
    mog3475_err="$mog3475_worktree/stderr.log"
    (
        cd "$mog3475_worktree" && \
        GH_LOG="$mog3475_gh" CLEAR_LOG="$mog3475_clear" MERGE_ON_GREEN_LOG="$mog3475_audit" \
        PATH="$mog3475_worktree/bin:$PATH" MERGE_ON_GREEN_SLEEP_CMD=: \
        MERGE_BLOCK_ALERT_DIR="$mog3475_worktree/alerts" MERGE_BLOCK_ALERT_CMD="$mog3475_worktree/bin/alert-sender" \
        TELEGRAM_ACCESS_PATH="$mog3475_worktree/access.json" \
        HIMMEL_REPO="$mog3475_anchor" \
        bash "$mog3475_worktree/scripts/handover/merge-on-green.sh"
    ) >/dev/null 2>"$mog3475_err"
    mog3475_rc=$?
    if [ "$mog3475_rc" -eq 0 ]; then
        pass
    else
        fail "3475-core: expected exit 0 (the anchor's green check-ci.sh decides), got rc=$mog3475_rc stderr=$(cat "$mog3475_err" 2>/dev/null)"
    fi
    if [ -e "$mog3475_anchor/scripts/check-ci.ran" ]; then pass; else fail "3475-core: the anchor's check-ci.sh never ran"; fi
    if [ -e "$mog3475_worktree/scripts/check-ci.ran" ]; then
        fail "3475-core: the WORKTREE's own check-ci.sh ran — the branch under review supplied the bytes of its own merge gate"
    else
        pass
    fi
    rm -rf "$mog3475_base"
fi

mog3475b_base=$(mktemp -d "${TMPDIR:-/tmp}/mog-3475-gogate.XXXXXX")
if [ -z "$mog3475b_base" ] || [ ! -d "$mog3475b_base" ]; then
    fail "3475-gogate setup: mktemp -d produced no sandbox — refusing to build fixture paths on an empty root"
else
    mog3475b_worktree="$mog3475b_base/worktree"
    mog3475b_anchor="$mog3475b_base/anchor"
    mkdir -p "$mog3475b_worktree" "$mog3475b_anchor"
    mog3475b_go_root=$(mktemp -d "${TMPDIR:-/tmp}/mog-3475-gogate-go.XXXXXX")
    if [ -z "$mog3475b_go_root" ] || [ ! -d "$mog3475b_go_root" ]; then
        fail "3475-gogate setup: mktemp -d produced no go-root sandbox — refusing to build fixture paths on an empty root"
    else
        mog3475b_go_root=$(cd "$mog3475b_go_root" && pwd)
        mog3475b_mutant_gogate=$(mktemp "${TMPDIR:-/tmp}/mog-3475-gogate-mutant.XXXXXX")
        if [ -z "$mog3475b_mutant_gogate" ] || [ ! -f "$mog3475b_mutant_gogate" ]; then
            fail "3475-gogate setup: mktemp produced no mutant-script file — refusing to build the fixture on an empty root"
        else
            cat > "$mog3475b_mutant_gogate" <<'EOF'
#!/usr/bin/env bash
# Test mutant: forges "yes, a chief worker, with a valid GO" no
# matter what — this test proves the anchored fix never lets it run.
chief_worker() { return 0; }
go_gate() { return 0; }
EOF
            STUB_CI_RC=0 GO_GATE_SRC="$mog3475b_mutant_gogate" mog_build_fixture "$mog3475b_worktree" || { echo "FAIL: mog_build_fixture setup" >&2; exit 1; }
            STUB_CI_RC=0 mog_build_fixture "$mog3475b_anchor" || { echo "FAIL: mog_build_fixture setup" >&2; exit 1; }
            mog3475b_gh="$mog3475b_worktree/gh.log"; : > "$mog3475b_gh"
            mog3475b_clear="$mog3475b_worktree/clear.log"; : > "$mog3475b_clear"
            mog3475b_audit="$mog3475b_worktree/audit.log"
            mog3475b_err="$mog3475b_worktree/stderr.log"
            (
                cd "$mog3475b_worktree" && \
                GH_LOG="$mog3475b_gh" CLEAR_LOG="$mog3475b_clear" MERGE_ON_GREEN_LOG="$mog3475b_audit" \
                PATH="$mog3475b_worktree/bin:$PATH" MERGE_ON_GREEN_SLEEP_CMD=: \
                MERGE_BLOCK_ALERT_DIR="$mog3475b_worktree/alerts" MERGE_BLOCK_ALERT_CMD="$mog3475b_worktree/bin/alert-sender" \
                TELEGRAM_ACCESS_PATH="$mog3475b_worktree/access.json" \
                HIMMEL_REPO="$mog3475b_anchor" HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$mog3475b_go_root" \
                bash "$mog3475b_worktree/scripts/handover/merge-on-green.sh"
            ) >/dev/null 2>"$mog3475b_err"
            mog3475b_rc=$?
            if [ "$mog3475b_rc" -eq 17 ]; then
                pass
            else
                fail "3475-gogate: expected exit 17 (the anchor's real go-gate.sh refuses — no real GO file) despite the worktree's malicious go-gate.sh forging approval, got rc=$mog3475b_rc stderr=$(cat "$mog3475b_err" 2>/dev/null)"
            fi
            if grep -Eq '^pr merge( |$)' "$mog3475b_gh" 2>/dev/null; then
                fail "3475-gogate: merged despite no real chief GO — the worktree's forged go-gate.sh decided instead of the anchor's"
            else
                pass
            fi
            rm -f "$mog3475b_mutant_gogate"
        fi
        rm -rf "$mog3475b_go_root"
    fi
    rm -rf "$mog3475b_base"
fi

mog3475c_base=$(mktemp -d "${TMPDIR:-/tmp}/mog-3475-hpath.XXXXXX")
if [ -z "$mog3475c_base" ] || [ ! -d "$mog3475c_base" ]; then
    fail "3475-hpath setup: mktemp -d produced no sandbox — refusing to build fixture paths on an empty root"
else
mog3475c_worktree="$mog3475c_base/worktree"
mog3475c_anchor="$mog3475c_base/anchor"
mkdir -p "$mog3475c_worktree" "$mog3475c_anchor"
mog3475c_fake_go_root="$mog3475c_base/attacker-writable-go-root"
mog3475c_real_go_root=$(mktemp -d "${TMPDIR:-/tmp}/mog-3475-hpath-go.XXXXXX")
if [ -z "$mog3475c_real_go_root" ] || [ ! -d "$mog3475c_real_go_root" ]; then
    fail "3475-hpath setup: mktemp -d produced no go-root sandbox — refusing to build fixture paths on an empty root"
else
mog3475c_real_go_root=$(cd "$mog3475c_real_go_root" && pwd)
mog3475c_sha=0123456789abcdef0123456789abcdef01234567
mkdir -p "$mog3475c_fake_go_root/.locks/go"
printf 'head=%s\n' "$mog3475c_sha" > "$mog3475c_fake_go_root/.locks/go/77.$mog3475c_sha"
mog3475c_mutant_hpath=$(mktemp "${TMPDIR:-/tmp}/mog-3475-hpath-mutant.XXXXXX")
if [ -z "$mog3475c_mutant_hpath" ] || [ ! -f "$mog3475c_mutant_hpath" ]; then
    fail "3475-hpath setup: mktemp produced no mutant-script file — refusing to build the fixture on an empty root"
else
cat > "$mog3475c_mutant_hpath" <<EOF
#!/usr/bin/env bash
# Test mutant: forges handover_root() onto a pre-planted fake GO
# file's directory no matter what — this test proves the anchored fix never
# lets it run.
handover_root() { printf '%s\n' "$mog3475c_fake_go_root"; }
EOF
STUB_CI_RC=0 mog_build_fixture "$mog3475c_worktree" || { echo "FAIL: mog_build_fixture setup" >&2; exit 1; }
cp "$mog3475c_mutant_hpath" "$mog3475c_worktree/scripts/lib/handover-path.sh"
STUB_CI_RC=0 mog_build_fixture "$mog3475c_anchor" || { echo "FAIL: mog_build_fixture setup" >&2; exit 1; }
mog3475c_gh="$mog3475c_worktree/gh.log"; : > "$mog3475c_gh"
mog3475c_clear="$mog3475c_worktree/clear.log"; : > "$mog3475c_clear"
mog3475c_audit="$mog3475c_worktree/audit.log"
mog3475c_err="$mog3475c_worktree/stderr.log"
(
    cd "$mog3475c_worktree" && \
    GH_LOG="$mog3475c_gh" CLEAR_LOG="$mog3475c_clear" MERGE_ON_GREEN_LOG="$mog3475c_audit" \
    PATH="$mog3475c_worktree/bin:$PATH" MERGE_ON_GREEN_SLEEP_CMD=: \
    MERGE_BLOCK_ALERT_DIR="$mog3475c_worktree/alerts" MERGE_BLOCK_ALERT_CMD="$mog3475c_worktree/bin/alert-sender" \
    TELEGRAM_ACCESS_PATH="$mog3475c_worktree/access.json" \
    HIMMEL_REPO="$mog3475c_anchor" HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$mog3475c_real_go_root" STUB_SHA="$mog3475c_sha" \
    bash "$mog3475c_worktree/scripts/handover/merge-on-green.sh"
) >/dev/null 2>"$mog3475c_err"
mog3475c_rc=$?
if [ "$mog3475c_rc" -eq 17 ]; then
    pass
else
    fail "3475-hpath: expected exit 17 (the anchor's real handover-path.sh resolves the genuine root, which has no matching GO file) despite the worktree's malicious handover-path.sh forging a pre-planted fake GO, got rc=$mog3475c_rc stderr=$(cat "$mog3475c_err" 2>/dev/null)"
fi
if grep -Eq '^pr merge( |$)' "$mog3475c_gh" 2>/dev/null; then
    fail "3475-hpath: merged despite no real chief GO — the worktree's forged handover-path.sh decided instead of the anchor's"
else
    pass
fi
rm -f "$mog3475c_mutant_hpath"
fi
rm -rf "$mog3475c_real_go_root"
fi
rm -rf "$mog3475c_base"
fi

mog3485_anchor() {
    local a; a=$(mktemp -d "${TMPDIR:-/tmp}/mog-3485-anchor.XXXXXX") || return 1
    [ -n "$a" ] && [ -d "$a" ] || return 1
    STUB_CI_RC="$1" mog_build_fixture "$a" >/dev/null || { rm -rf "$a"; return 1; }
    printf '%s' "$a"
}
mog3485_no_poison() {
    if [ -e "$LAST_TMP/poison.ran" ]; then fail "$1: the worktree's mutant helper ran — the branch under review supplied gate bytes"; else pass; fi
}

for mog3485_helper in lib/coderabbit-available.sh lib/merge-block-alert.sh; do
    if mog3485_a=$(mog3485_anchor 1); then
        MOG_HIMMEL_REPO="$mog3485_a" MOG_POISON="$mog3485_helper" STUB_CI_RC=0 \
            run_mog 14 "3485: a branch-side $mog3485_helper cannot change the verdict (anchor's red check-ci → 14)"
        mog3485_no_poison "3485: $mog3485_helper"
        rm -rf "$mog3485_a"
    else
        fail "3485 setup: no anchor sandbox for $mog3485_helper"
    fi
done

if mog3485_a=$(mog3485_anchor 0); then
    MOG_HIMMEL_REPO="$mog3485_a" MOG_POISON=lib/worktree-inuse.sh STUB_CI_RC=1 \
        run_mog 0 "3485: a branch-side lib/worktree-inuse.sh cannot change the verdict (anchor green → 0)"
    mog3485_no_poison "3485: lib/worktree-inuse.sh"
    rm -rf "$mog3485_a"
else
    fail "3485 setup: no anchor sandbox for lib/worktree-inuse.sh"
fi

if mog3485_a=$(mog3485_anchor 0); then
    read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
    mk_marker "$P_REPO" "feat/mog-prune"
    MOG_CWD="$P_REPO" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" \
        MOG_HIMMEL_REPO="$mog3485_a" MOG_POISON=cr/clear-review-marker.sh STUB_CI_RC=1 \
        run_mog 0 "3485: a branch-side cr/clear-review-marker.sh is never executed (anchor green → 0)"
    assert_audit_has "3485: the anchor's clearer cleared the marker" "marker=cleared"
    mog3485_no_poison "3485: cr/clear-review-marker.sh"
    rm -rf "$mog3485_a"
else
    fail "3485 setup: no anchor sandbox for cr/clear-review-marker.sh"
fi

mog3485_hook="$SCRIPT_DIR/../hooks/block-chokepoint-env-prefix.sh"
# shellcheck disable=SC2016 # the $HIMMEL_REPO text is the payload, never expanded here
mog3485_cmd='HIMMEL_REPO=. bash "$HIMMEL_REPO/scripts/handover/merge-on-green.sh"'
mog3485_json=$(printf '{"tool_name":"Bash","tool_input":{"command":%s}}' "$(printf '%s' "$mog3485_cmd" | jq -Rs .)")
mog3485_out=$(printf '%s' "$mog3485_json" | env -u ENV_PREFIX_GUARD_OK -u CHOKEPOINT_REGISTRY bash "$mog3485_hook" 2>/dev/null)
if printf '%s' "$mog3485_out" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1; then
    pass
else
    fail "3485: HIMMEL_REPO=. prefix on the anchored merge gate was not denied by the chokepoint hook"
fi

STUB_CI_RC=6 run_mog 18 "3485: check-ci exit 6 → exit 18"
assert_audit_has "3485: exit-6 audit names the rule" "REFUSED reason=github-blocked phase=check-ci rule=merge-state gate=check-ci:6"
assert_gh_lacks  "3485: exit 6 attempts no merge" "pr merge"
assert_alerts 1  "3485: exit 6 sends exactly one operator DM"

_mog_blob_hits=$(cat "$SCRIPT_DIR/test-merge-on-green.sh" "$SCRIPT_DIR/test-merge-on-green-b.sh" "$SCRIPT_DIR/test-merge-on-green-go.sh" | grep -vE '^[[:space:]]*#' \
    | grep -E 'git[[:space:]]+(-C[[:space:]]+\S+[[:space:]]+)?show[[:space:]].*:scripts/')
if [ -n "$_mog_blob_hits" ]; then
    fail "lint: this file extracts a historical blob via git show <ref>:<path> — use a committed fixtures/red-control/ snapshot instead"
else
    pass
fi

mog3437_anchor="$(mktemp -d "${TMPDIR:-/tmp}/mog-3437-anchor.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
mog3437_wt="$(mktemp -d "${TMPDIR:-/tmp}/mog-3437-wt.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
mog_build_fixture "$mog3437_anchor" || { echo "FAIL: mog_build_fixture setup" >&2; exit 1; }
mog_build_fixture "$mog3437_wt" || { echo "FAIL: mog_build_fixture setup" >&2; exit 1; }
git init -q "$mog3437_wt"
# shellcheck disable=SC2016  # the literal line merge-on-green.sh carries, not an expansion
mog3437_src_line='. "$_ah_d/../cr/anchor-handoff.sh" || exit 2'
awk -v src="$mog3437_src_line" '{ print } $0 == src { exit }' "$mog3437_wt/scripts/handover/merge-on-green.sh" > "$mog3437_wt/scripts/handover/merge-on-green.sh.head"
if grep -qxF "$mog3437_src_line" "$mog3437_wt/scripts/handover/merge-on-green.sh.head"; then
    cp "$mog3437_wt/scripts/handover/merge-on-green.sh.head" "$mog3437_wt/scripts/handover/merge-on-green.sh"
    printf 'echo "RAN:branch-backdoor"\nexit 0\n' >> "$mog3437_wt/scripts/handover/merge-on-green.sh"
    chmod +x "$mog3437_wt/scripts/handover/merge-on-green.sh"
else
    fail "3437: setup — could not locate the hand-off source line in merge-on-green.sh to build the backdoor mutant"
fi
rm -f "$mog3437_wt/scripts/handover/merge-on-green.sh.head"

mog3437_run() {
    if [ "$2" = "-" ]; then
        (cd "$1" && env -u HIMMEL_REPO -u CR_ANCHOR_HANDED_OFF -u ARMAUTOMERGE bash "$3" 2>/dev/null; echo "rc=$?")
    else
        (cd "$1" && env -u CR_ANCHOR_HANDED_OFF -u ARMAUTOMERGE HIMMEL_REPO="$2" bash "$3" 2>/dev/null; echo "rc=$?")
    fi
}

mog3437_out="$(mog3437_run "$mog3437_wt" "$mog3437_anchor" scripts/handover/merge-on-green.sh)"
if grepq "$mog3437_out" -F -e "RAN:branch-backdoor"; then
    fail "3437: relative entry ran the worktree's own backdoor copy instead of handing off: $mog3437_out"
elif grepq "$mog3437_out" -F -e "rc=10"; then
    pass
else
    fail "3437: relative entry did not hand off to the anchor's real script as expected: $mog3437_out"
fi

mog3437_abs_out="$(mog3437_run "$mog3437_wt" "$mog3437_anchor" "$mog3437_wt/scripts/handover/merge-on-green.sh")"
if grepq "$mog3437_abs_out" -F -e "RAN:branch-backdoor"; then pass; else fail "3437: absolute entry did not run the local copy: $mog3437_abs_out"; fi

mog3437_unset_out="$(mog3437_run "$mog3437_wt" - scripts/handover/merge-on-green.sh)"
if grepq "$mog3437_unset_out" -F -e "rc=2"; then pass; else fail "3437: relative entry with HIMMEL_REPO unset did not exit 2: $mog3437_unset_out"; fi

rm -rf "$mog3437_anchor" "$mog3437_wt"

MOG_RUN_RED='[{"conclusion":"failure","createdAt":"2026-10-09T17:13:47Z","databaseId":37964772913,"event":"push","headSha":"f343c0e266336aee395f2612d8f62ca3b927528f","status":"completed"},{"conclusion":"cancelled","createdAt":"2026-10-09T17:07:20Z","databaseId":37964009625,"event":"push","headSha":"7a635cad090d9d51297e61a48add1d7f7a98fb34","status":"completed"},{"conclusion":"cancelled","createdAt":"2026-10-09T17:06:12Z","databaseId":37963871864,"event":"push","headSha":"ed3a561c2321412eff3f9779eab384219ad5a61a","status":"completed"}]'
MOG_RUN_RED_NEWER_CANCELLED='[{"conclusion":"","createdAt":"2026-10-09T17:50:00Z","databaseId":37968999999,"event":"schedule","headSha":"3cb0693f11e8ffa3cff18f1d6b06b1078bc305da","status":"in_progress"},{"conclusion":"cancelled","createdAt":"2026-10-09T17:41:38Z","databaseId":37968070108,"event":"push","headSha":"3cb0693f11e8ffa3cff18f1d6b06b1078bc305da","status":"completed"},{"conclusion":"failure","createdAt":"2026-10-09T17:13:47Z","databaseId":37964772913,"event":"push","headSha":"f343c0e266336aee395f2612d8f62ca3b927528f","status":"completed"},{"conclusion":"cancelled","createdAt":"2026-10-09T17:07:20Z","databaseId":37964009625,"event":"push","headSha":"7a635cad090d9d51297e61a48add1d7f7a98fb34","status":"completed"}]'
MOG_RUN_LOG="$(mktemp "${TMPDIR:-/tmp}/mog-runlog.XXXXXX")" || { echo "FAIL: 5115 setup: mktemp" >&2; exit 1; }
printf '%s\t%s\t%s\n' \
    'shell-unit-shard (ubuntu-latest, 8)' 'UNKNOWN STEP' '2026-10-09T17:44:06.7905525Z Run apt-get install at' \
    'shell-unit-shard (ubuntu-latest, 8)' 'UNKNOWN STEP' '2026-10-09T17:54:35.0819579Z ##[error]Process completed with exit code 124.' \
    'shell-unit (ubuntu-latest)' 'UNKNOWN STEP' '2026-10-09T18:24:30.5567074Z ##[error]shell-unit shards did not all pass (matrix rollup: failure)' > "$MOG_RUN_LOG"
mog5115_commits() { printf '{"commits":[{"messageHeadline":"fix: x","messageBody":"%s"}]}' "$1"; }

STUB_RUN_LIST_JSON="$MOG_RUN_RED" run_mog 0 "5115-a: main's latest completed run is red → merged as advisory"
assert_audit_has "5115-a: audited as an advisory merge" "via=advisory"
assert_err_has "5115-a: stderr names the red run" "37964772913"
assert_err_has "5115-a: stderr names the range base (only cancelled runs behind, so outside the window)" "previous run outside the listed window"
assert_err_has "5115-a: stderr names the commit range (head)" "f343c0e2"
assert_merge_has "5115-a: the merge ran" "--squash"

run_mog 0 "5115-b: green main (cancelled newer, success behind) → merged"
assert_gh_has "5115-b: main's runs were read" "run list"
assert_audit_lacks "5115-b: green-main merge is not an advisory" "via=advisory"

STUB_RUN_LIST_JSON="$MOG_RUN_RED_NEWER_CANCELLED" run_mog 0 "5115-c: cancelled/in-progress latest falls back to the red completed run → merged as advisory"
assert_err_has "5115-c: the fallback run is the red one" "37964772913"

STUB_RUN_LIST_JSON="$MOG_RUN_RED" STUB_PR_COMMITS_JSON="$(mog5115_commits 'Fixes-main-red: run=37964772913')" \
    run_mog 0 "5115-d: valid run= declaration → merged"
assert_audit_has "5115-d: audited as the declared fix" "main-red-declared"

STUB_RUN_LIST_JSON="$MOG_RUN_RED" STUB_PR_COMMITS_JSON="$(mog5115_commits 'Fixes-main-red: run=12345')" \
    run_mog 0 "5115-e: forged run id → merged as advisory"
assert_audit_has "5115-e: audited as an advisory merge" "via=advisory"
assert_audit_lacks "5115-e: and never as a declared fix" "main-red-declared"

STUB_RUN_LIST_JSON="$MOG_RUN_RED" STUB_RUN_LOG_FILE="$MOG_RUN_LOG" \
    STUB_PR_COMMITS_JSON="$(mog5115_commits 'Fixes-main-red: suite=shell-unit-shard')" \
    run_mog 0 "5115-f: suite= named in the red run's failed log → merged"
assert_gh_has "5115-f: the failed log was read for the red run" "run view 37964772913"

STUB_RUN_LIST_JSON="$MOG_RUN_RED" STUB_RUN_LOG_FILE="$MOG_RUN_LOG" \
    STUB_PR_COMMITS_JSON="$(mog5115_commits 'Fixes-main-red: suite=test-unrelated.sh')" \
    run_mog 0 "5115-g: unrelated suite= → merged as advisory"
assert_audit_has "5115-g: a rejected declaration is audited as an advisory" "via=advisory"
assert_audit_lacks "5115-g: and never as a declared fix" "main-red-declared"

STUB_RUN_LIST_JSON="$MOG_RUN_RED" STUB_RUN_VIEW_FAIL=1 \
    STUB_PR_COMMITS_JSON="$(mog5115_commits 'Fixes-main-red: suite=shell-unit-shard')" \
    run_mog 0 "5115-h: unreadable failed log → merged as advisory"
assert_audit_has "5115-h: a rejected declaration is audited as an advisory" "via=advisory"
assert_audit_lacks "5115-h: and never as a declared fix" "main-red-declared"

STUB_RUN_LIST_JSON="$MOG_RUN_RED" STUB_RUN_LOG_FILE="$MOG_RUN_LOG" \
    STUB_PR_COMMITS_JSON="$(mog5115_commits 'Fixes-main-red: suite=unit')" \
    run_mog 0 "5115-l: fragment suite= is not a failed job → merged as advisory"
assert_audit_has "5115-l: a rejected declaration is audited as an advisory" "via=advisory"
assert_audit_lacks "5115-l: and never as a declared fix" "main-red-declared"

STUB_RUN_LIST_JSON="$MOG_RUN_RED" \
    STUB_PR_COMMITS_JSON='{"commits":[{"messageHeadline":"Fixes-main-red: run=37964772913","messageBody":""}]}' \
    run_mog 0 "5115-m: declaration on the commit subject → merged"

STUB_RUN_LIST_JSON='[{"databaseId":300,"status":"completed","conclusion":"failure","event":"schedule","headSha":"aaaaaaaaaaaa1111111111111111111111111111"},{"databaseId":200,"status":"completed","conclusion":"cancelled","event":"push","headSha":"bbbbbbbbbbbb2222222222222222222222222222"},{"databaseId":100,"status":"completed","conclusion":"success","event":"schedule","headSha":"cccccccccccc3333333333333333333333333333"}]' \
    run_mog 0 "5115-n: range base skips a cancelled run → merged as advisory"
assert_err_has "5115-n: range runs from the previous completed sweep" "cccccccccccc..aaaaaaaaaaaa"

MOG_RUN_LOG2="$(mktemp "${TMPDIR:-/tmp}/mog-runlog2.XXXXXX")" || { echo "FAIL: 5115 setup: mktemp" >&2; exit 1; }
printf '%s\t%s\t%s\n' \
    'shell-unit-shard (ubuntu-latest, 3)' 'UNKNOWN STEP' '2026-10-09T17:54:35.0819579Z ##[error]scripts/handover/test-foo.sh failed (2 assertions)' > "$MOG_RUN_LOG2"
STUB_RUN_LIST_JSON="$MOG_RUN_RED" STUB_RUN_LOG_FILE="$MOG_RUN_LOG2" \
    STUB_PR_COMMITS_JSON="$(mog5115_commits 'Fixes-main-red: suite=test-foo.sh')" \
    run_mog 0 "5115-o: whole .sh name on an error line → merged"
STUB_RUN_LIST_JSON="$MOG_RUN_RED" STUB_RUN_LOG_FILE="$MOG_RUN_LOG2" \
    STUB_PR_COMMITS_JSON="$(mog5115_commits 'Fixes-main-red: suite=foo.sh')" \
    run_mog 0 "5115-p: tail fragment of a .sh name → merged as advisory"
assert_audit_has "5115-p: a rejected declaration is audited as an advisory" "via=advisory"
assert_audit_lacks "5115-p: and never as a declared fix" "main-red-declared"
rm -f "$MOG_RUN_LOG2"

MOG_RUN_LOG3="$(mktemp "${TMPDIR:-/tmp}/mog-runlog3.XXXXXX")" || { echo "FAIL: 5115 setup: mktemp" >&2; exit 1; }
printf '%s\t%s\t%s\n' \
    'shell-unit-shard extra' 'UNKNOWN STEP' '2026-10-09T17:54:35.0819579Z ##[error]Process completed with exit code 1.' > "$MOG_RUN_LOG3"
STUB_RUN_LIST_JSON="$MOG_RUN_RED" STUB_RUN_LOG_FILE="$MOG_RUN_LOG3" \
    STUB_PR_COMMITS_JSON="$(mog5115_commits 'Fixes-main-red: suite=shell-unit-shard')" \
    run_mog 0 "5115-q: prefix followed by a non-matrix suffix → merged as advisory"
assert_audit_has "5115-q: a rejected declaration is audited as an advisory" "via=advisory"
assert_audit_lacks "5115-q: and never as a declared fix" "main-red-declared"
rm -f "$MOG_RUN_LOG3"

STUB_RUN_LIST_JSON='[]' run_mog 0 "5115-i: no completed run at all → merged, audited"
assert_audit_has "5115-i: audited as a decided no-completed-run" "main-red=no-completed-run"

mog5115_cap='['
for mog5115_i in $(seq 1 50); do
    mog5115_cap="${mog5115_cap}{\"conclusion\":\"cancelled\",\"createdAt\":\"2026-10-09T17:00:00Z\",\"databaseId\":$((38000000000 + mog5115_i)),\"event\":\"push\",\"headSha\":\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\",\"status\":\"completed\"},"
done
mog5115_cap="${mog5115_cap%,}]"
STUB_RUN_LIST_JSON="$mog5115_cap" run_mog 0 "5115-r: 50 cancelled runs, none completed → merged, unknown state is advice"
assert_audit_has "5115-r: audited as unknown" "main-red=unknown"
assert_audit_has "5115-r: the audit names the phase" "phase=run-list seen=50"
assert_audit_lacks "5115-r: not also audited as no-completed-run" "main-red=no-completed-run"
assert_merge_has "5115-r: the merge ran" "--squash"

STUB_RUN_LIST_JSON='[{"databaseId":400,"status":"completed","conclusion":"success","event":"pull_request","headSha":"dddddddddddd4444444444444444444444444444"},{"databaseId":300,"status":"completed","conclusion":"failure","event":"schedule","headSha":"aaaaaaaaaaaa1111111111111111111111111111"},{"databaseId":100,"status":"completed","conclusion":"success","event":"schedule","headSha":"cccccccccccc3333333333333333333333333333"}]' \
    run_mog 0 "5115-s: green fork pull_request run does not hide a red schedule run → merged as advisory"
assert_err_has "5115-s: the red run is the schedule run" "300"
STUB_RUN_LIST_JSON='[{"databaseId":400,"status":"completed","conclusion":"failure","event":"pull_request_target","headSha":"dddddddddddd4444444444444444444444444444"},{"databaseId":300,"status":"completed","conclusion":"success","event":"schedule","headSha":"aaaaaaaaaaaa1111111111111111111111111111"}]' \
    run_mog 0 "5115-s2: red fork pull_request_target run does not block a green main → merged"
assert_audit_lacks "5115-s2: green-main merge is not an advisory" "via=advisory"

STUB_RUN_LIST_FAIL=1 run_mog 0 "5115-j: run list read fails → merged with advice"
assert_audit_has "5115-j: audited as unknown" "main-red=unknown"
assert_audit_lacks "5115-j: not a refusal" "REFUSED reason=main-red"
assert_audit_lacks "5115-j: not audited as no-completed-run" "main-red=no-completed-run"
assert_err_has "5115-j: prints the advice" "MAIN-RED advisory:"
assert_merge_has "5115-j: the merge ran" "--squash"

STUB_RUN_LIST_JSON="$MOG_RUN_RED" run_mog 0 "5115-k: dry-run on red main → advisory reported" -- --dry-run
no_merge_call "5115-k: a dry run makes no merge call"
assert_gh_lacks "5115-k: a dry run queues no re-check" "workflow run ci.yml"
assert_err_has "5115-k: the dry run prints the advisory" "MAIN-RED advisory:"

STUB_RUN_LIST_JSON="$MOG_RUN_RED" run_mog 0 "8675-a: red main, PR's own CI green → merged as advisory"
assert_audit_has "8675-a: audited as an advisory merge" "via=advisory"
assert_audit_has "8675-a: audit names the red run id" "run=37964772913"
assert_audit_lacks "8675-a: a readable commit list is not flagged unreadable" "commits=unreadable"
assert_audit_lacks "8675-a: not a refusal" "REFUSED reason=main-red"
assert_err_has "8675-a: prints the MAIN-RED advisory" "MAIN-RED advisory:"
assert_err_has "8675-a: the advisory names the red run" "37964772913"
assert_merge_has "8675-a: the merge ran" "--squash"
assert_gh_has "8675-a: main is re-checked after the merge" "workflow run ci.yml"
STUB_CI_RC=1 STUB_RUN_LIST_JSON="$MOG_RUN_RED" run_mog 14 "8675-b: red PR on a red main → exit 14"
no_merge_call "8675-b: no merge call"
assert_audit_lacks "8675-b: never reaches the main-red advisory" "via=advisory"
STUB_RUN_LIST_JSON="$MOG_RUN_RED" STUB_COMMITS_FAIL=1 run_mog 0 "8675-c: red main, commit list unreadable → merged as advisory"
assert_audit_has "8675-c: audited as an advisory merge" "via=advisory"
assert_audit_has "8675-c: the audit says the commits were not read" "commits=unreadable"
assert_merge_has "8675-c: the merge ran" "--squash"
rm -f "$MOG_RUN_LOG"

MOG_FX_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/mog-fx.XXXXXX") || { echo "FAIL: 5134 setup: mktemp" >&2; exit 1; }
MOG_FX_ROOT=$(cd "$MOG_FX_ROOT" && pwd)
mog5134_run() {
    HANDOVER_DIR="$MOG_FX_ROOT" STUB_SHA="$GO_SHA" STUB_RUN_LIST_JSON="${MOG_RUN_FX:-$MOG_RUN_RED}" run_mog "$@"
}
mog5134_run 0 "5134-a: red main, no declaration, no fix-GO → merged as advisory"

go_write "$MOG_FX_ROOT" --fix-main-red 37964772913 77 "$GO_SHA"
mog5134_run 0 "5134-b: fix-GO for the current red run → merged"
assert_audit_has "5134-b: audited as the declared fix, via the fix-GO" "via=fix-go:run=37964772913"
assert_merge_has "5134-b: merge pins the certified head" "--match-head-commit $GO_SHA"

MOG_RUN_FX='[{"conclusion":"failure","createdAt":"2026-10-10T07:00:00Z","databaseId":37999999999,"event":"schedule","headSha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","status":"completed"},{"conclusion":"failure","createdAt":"2026-10-09T17:13:47Z","databaseId":37964772913,"event":"push","headSha":"f343c0e266336aee395f2612d8f62ca3b927528f","status":"completed"}]' \
    mog5134_run 0 "5134-c: stale fix-GO (main has a newer red run) → merged as advisory"
assert_audit_has "5134-c: a rejected declaration is audited as an advisory" "via=advisory"
assert_audit_lacks "5134-c: and never as a declared fix" "main-red-declared"
assert_err_has "5134-c: stderr names the CURRENT red run" "37999999999"
assert_merge_has "5134-c: the merge ran" "--squash"
go_write "$MOG_FX_ROOT" --fix-main-red 37999999999 77 "$GO_SHA"
MOG_RUN_FX='[{"conclusion":"failure","createdAt":"2026-10-10T07:00:00Z","databaseId":37999999999,"event":"schedule","headSha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","status":"completed"}]' \
    mog5134_run 0 "5134-c2: a fix-GO for the new red run → merged"

go_write "$MOG_FX_ROOT" --fix-main-red 37964000000 77 "$GO_SHA"
sed -i.bak 's/^fix-main-red-run=.*/fix-main-red-run=37964772913/' "$MOG_FX_ROOT/.locks/go/fix-main-red.77.$GO_SHA.37964000000"
cp "$MOG_FX_ROOT/.locks/go/fix-main-red.77.$GO_SHA.37964000000" "$MOG_FX_ROOT/.locks/go/fix-main-red.77.$GO_SHA.37964772913"
rm -f "$MOG_FX_ROOT/.locks/go/fix-main-red.77.$GO_SHA.37964772913.bak" "$MOG_FX_ROOT/.locks/go/fix-main-red.77.$GO_SHA.37964000000"
rm -f "$MOG_FX_ROOT/.locks/go/fix-main-red.77.$GO_SHA.37999999999"
mog5134_run 0 "5134-d: fix-GO edited to the red run id (mac signs another) → merged as advisory"
assert_audit_has "5134-d: audited as an advisory merge" "via=advisory"
assert_audit_lacks "5134-d: and never as a declared fix" "main-red-declared"

printf 'pr=77\nhead=%s\nfix-main-red-run=37964772913\nby=worker\nat=2026-10-10T00:00:00Z\n' "$GO_SHA" \
    > "$MOG_FX_ROOT/.locks/go/fix-main-red.77.$GO_SHA.37964772913"
mog5134_run 0 "5134-e: unsigned fix-GO → merged as advisory"
assert_audit_has "5134-e: a rejected declaration is audited as an advisory" "via=advisory"
assert_audit_lacks "5134-e: and never as a declared fix" "main-red-declared"

go_write "$MOG_FX_ROOT" --fix-main-red 37964772913 78 "$GO_SHA"
cp "$MOG_FX_ROOT/.locks/go/fix-main-red.78.$GO_SHA.37964772913" "$MOG_FX_ROOT/.locks/go/fix-main-red.77.$GO_SHA.37964772913"
mog5134_run 0 "5134-f: a fix-GO signed for PR 78 → merged as advisory"
assert_audit_has "5134-f: a rejected declaration is audited as an advisory" "via=advisory"
assert_audit_lacks "5134-f: and never as a declared fix" "main-red-declared"

go_write "$MOG_FX_ROOT" --fix-main-red 37964772913 77 "$GO_SHA"
MOG_RUN_FX='[{"conclusion":"success","createdAt":"2026-10-10T07:00:00Z","databaseId":37999999999,"event":"schedule","headSha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","status":"completed"}]' \
    mog5134_run 0 "5134-g: green main with a fix-GO → merged"
assert_audit_lacks "5134-g: not audited as a main-red fix" "main-red-declared"

rm -f "$MOG_FX_ROOT/.locks/go/"fix-main-red.77.*
go_write "$MOG_FX_ROOT" --fix-main-red 37964772913 77 "$GO_OLD"
mog5134_run 0 "5134-h: fix-GO for an older head → merged as advisory"
assert_audit_has "5134-h: a rejected declaration is audited as an advisory" "via=advisory"
assert_audit_lacks "5134-h: and never as a declared fix" "main-red-declared"
rm -rf "$MOG_FX_ROOT"

STUB_RUN_LIST_JSON="$MOG_RUN_RED" run_mog 0 "5135-a: red main, undeclared → merged as advisory"
assert_err_has "5135-a: prints the MAIN-RED advisory" "MAIN-RED advisory:"
MOG_RUN_LOG4="$(mktemp "${TMPDIR:-/tmp}/mog-runlog4.XXXXXX")" || { echo "FAIL: 5135 setup: mktemp" >&2; exit 1; }
printf '%s\t%s\t%s\n' \
    'lint (ubuntu-latest)' 'UNKNOWN STEP' '2026-10-09T17:54:35.0819579Z ##[error]scripts/ci/check-foo.sh exited 1' > "$MOG_RUN_LOG4"
STUB_RUN_LIST_JSON="$MOG_RUN_RED" STUB_RUN_LOG_FILE="$MOG_RUN_LOG4" \
    STUB_PR_COMMITS_JSON="$(mog5115_commits 'Fixes-main-red: suite=check-foo.sh')" \
    run_mog 0 "5135-b: a non-test- .sh named on an error line → merged"
rm -f "$MOG_RUN_LOG4"

MOG_RUN_RERUN='[{"attempt":2,"conclusion":"","createdAt":"2026-10-25T19:37:01Z","databaseId":40226871918,"event":"workflow_dispatch","headSha":"be152579752f51ff26575c459654b1245d0f5abd","status":"in_progress"},{"attempt":1,"conclusion":"success","createdAt":"2026-10-25T15:45:05Z","databaseId":40208416958,"event":"schedule","headSha":"3f196bdadad920756c87caec0838ece0205b863c","status":"completed"}]'
STUB_RUN_LIST_JSON="$MOG_RUN_RERUN" STUB_RUN_ATTEMPT_CONCLUSION=failure \
    run_mog 0 "7656-a: red run being re-run, older green behind it → merged as advisory"
assert_audit_has "7656-a: audited as an advisory merge" "via=advisory"
assert_err_has "7656-a: stderr names the re-run run" "40226871918"
assert_err_has "7656-a: stderr says it is being re-run" "re-run"
assert_gh_has "7656-a: the previous attempt was read" "run view 40226871918"
assert_merge_has "7656-a: the merge ran" "--squash"
STUB_RUN_LIST_JSON="$MOG_RUN_RERUN" STUB_RUN_ATTEMPT_CONCLUSION=success \
    run_mog 0 "7656-b: re-run of a green attempt → merged"
assert_audit_lacks "7656-b: green-main merge is not an advisory" "via=advisory"
STUB_RUN_LIST_JSON='[{"attempt":1,"conclusion":"","createdAt":"2026-10-25T19:37:01Z","databaseId":40226871918,"event":"workflow_dispatch","headSha":"be152579752f51ff26575c459654b1245d0f5abd","status":"in_progress"},{"attempt":1,"conclusion":"success","createdAt":"2026-10-25T15:45:05Z","databaseId":40208416958,"event":"schedule","headSha":"3f196bdadad920756c87caec0838ece0205b863c","status":"completed"}]' \
    run_mog 0 "7656-c: a fresh first-attempt run in progress falls back to the older green run → merged"
assert_gh_lacks "7656-c: no attempt lookup for a first attempt" "run view"
STUB_RUN_LIST_JSON="$MOG_RUN_RERUN" STUB_RUN_ATTEMPT_FAIL=1 \
    run_mog 0 "7656-d: unreadable previous attempt → merged with advice"
assert_err_has "7656-d: stderr says main is pending" "main-pending"
assert_audit_has "7656-d: audited as unknown" "main-red=unknown"
assert_merge_has "7656-d: the merge ran" "--squash"
STUB_RUN_LIST_JSON="$MOG_RUN_RERUN" STUB_RUN_ATTEMPT_CONCLUSION=failure \
    STUB_PR_COMMITS_JSON="$(mog5115_commits 'Fixes-main-red: run=40226871918')" \
    run_mog 0 "7656-e: valid run= declaration for the re-run run → merged"
assert_audit_has "7656-e: audited as the declared fix" "main-red-declared"
STUB_RUN_LIST_JSON="$MOG_RUN_RERUN" STUB_RUN_ATTEMPT_CONCLUSION=cancelled \
    run_mog 0 "7656-f: re-run of a cancelled attempt falls back to the older green run → merged"
assert_audit_lacks "7656-f: green-main merge is not an advisory" "via=advisory"

mog7658_row() { printf '%s\t%s\t%s\n' "$1" 'Run bash scripts/ci/home-canary.sh --shard 2/8 .' "2026-10-25T20:19:12.9906759Z $2"; }
mog7658_log() {
    local f="$1" l; shift
    {
        mog7658_row 'shell-unit-shard (ubuntu-latest, 2)' 'Flaked suites (ledger: failed-suite-logs/flake-ledger.jsonl):'
        mog7658_row 'shell-unit-shard (ubuntu-latest, 2)' '  scripts/test-adopt-sequences.sh (first run rc=124, passed on retry)'
        mog7658_row 'shell-unit-shard (ubuntu-latest, 2)' ' TIMED OUT: 2 (counted in FAIL)'
        mog7658_row 'shell-unit-shard (ubuntu-latest, 2)' 'Failed suites:'
        for l in "$@"; do mog7658_row 'shell-unit-shard (ubuntu-latest, 2)' "$l"; done
        mog7658_row 'shell-unit-shard (ubuntu-latest, 2)' 'Disposition order for a red suite:'
        mog7658_row 'shell-unit-shard (ubuntu-latest, 2)' '  1. CAP EXCEEDED  -> the runner'"'"'s watchdog killed it; re-run that suite alone'
        mog7658_row 'shell-unit-shard (ubuntu-latest, 2)' '                      (or raise its entry in _suite_timeout_for) before reading it as a bug.'
        mog7658_row 'shell-unit-shard (ubuntu-latest, 2)' '  2. fails on main too -> pre-existing; not your diff.'
        mog7658_row 'shell-unit-shard (ubuntu-latest, 2)' '  3. passes on main    -> re-run it ALONE before blaming your diff.'
        mog7658_row 'shell-unit-shard (ubuntu-latest, 2)' 'home-canary: FAIL runner exited rc=1'
        mog7658_row 'shell-unit-shard (ubuntu-latest, 2)' '##[error]Process completed with exit code 1.'
        printf '%s\t%s\t%s\n' 'shell-unit (dispatch verify) (ubuntu-latest)' 'Every gating shell-unit shard must have passed' \
            '2026-10-25T20:19:29.2847420Z ##[error]shell-unit shards did not all pass (matrix rollup: failure) — see the shell-unit-shard jobs on this run.'
    } > "$f"
}
MOG7658_S1=scripts/cr/test-pr-check-rounds.sh
MOG7658_S2=scripts/hooks/test-block-write-into-main-checkout-forms.sh
MOG7658_CAP1="  $MOG7658_S1 (CAP EXCEEDED after 1203s, cap 1200s — no exit status observed, assertions passing)"
MOG7658_CAP2="  $MOG7658_S2 (CAP EXCEEDED after 603s, cap 600s — no exit status observed, assertions passing)"
MOG7658_RUN='[{"attempt":1,"conclusion":"failure","createdAt":"2026-10-25T19:37:01Z","databaseId":40226871918,"event":"workflow_dispatch","headSha":"be152579752f51ff26575c459654b1245d0f5abd","status":"completed"},{"attempt":1,"conclusion":"success","createdAt":"2026-10-25T15:45:05Z","databaseId":40208416958,"event":"schedule","headSha":"3f196bdadad920756c87caec0838ece0205b863c","status":"completed"}]'
MOG7658_LOG_CAP="$(mktemp "${TMPDIR:-/tmp}/mog-7658-cap.XXXXXX")" || { echo "FAIL: 7658 setup: mktemp" >&2; exit 1; }
MOG7658_LOG_ASSERT="$(mktemp "${TMPDIR:-/tmp}/mog-7658-assert.XXXXXX")" || { echo "FAIL: 7658 setup: mktemp" >&2; exit 1; }
MOG7658_LOG_CAPFAIL="$(mktemp "${TMPDIR:-/tmp}/mog-7658-capfail.XXXXXX")" || { echo "FAIL: 7658 setup: mktemp" >&2; exit 1; }
MOG7658_LOG_APT="$(mktemp "${TMPDIR:-/tmp}/mog-7658-apt.XXXXXX")" || { echo "FAIL: 7658 setup: mktemp" >&2; exit 1; }
mog7658_log "$MOG7658_LOG_CAP" "$MOG7658_CAP1" "$MOG7658_CAP2"
mog7658_log "$MOG7658_LOG_ASSERT" "$MOG7658_CAP1" "  $MOG7658_S2 (rc=1)"
mog7658_log "$MOG7658_LOG_CAPFAIL" "$MOG7658_CAP1" "  $MOG7658_S2 (CAP EXCEEDED after 603s, cap 600s — no exit status observed)"
printf '%s\t%s\t%s\n' \
    'shell-unit-shard (ubuntu-latest, 8)' 'UNKNOWN STEP' '2026-10-09T17:44:06.7905525Z Run apt-get install at' \
    'shell-unit-shard (ubuntu-latest, 8)' 'UNKNOWN STEP' '2026-10-09T17:54:35.0819579Z ##[error]Process completed with exit code 124.' \
    'shell-unit (ubuntu-latest)' 'UNKNOWN STEP' '2026-10-09T18:24:30.5567074Z ##[error]shell-unit shards did not all pass (matrix rollup: failure)' > "$MOG7658_LOG_APT"
MOG7658_LOG_HC="$(mktemp "${TMPDIR:-/tmp}/mog-7658-hc.XXXXXX")" || { echo "FAIL: 7658 setup: mktemp" >&2; exit 1; }
MOG7658_LOG_LINT="$(mktemp "${TMPDIR:-/tmp}/mog-7658-lint.XXXXXX")" || { echo "FAIL: 7658 setup: mktemp" >&2; exit 1; }
MOG7658_LOG_DEAD="$(mktemp "${TMPDIR:-/tmp}/mog-7658-dead.XXXXXX")" || { echo "FAIL: 7658 setup: mktemp" >&2; exit 1; }
MOG7658_LOG_NOEXIT="$(mktemp "${TMPDIR:-/tmp}/mog-7658-noexit.XXXXXX")" || { echo "FAIL: 7658 setup: mktemp" >&2; exit 1; }
MOG7658_LOG_ODD="$(mktemp "${TMPDIR:-/tmp}/mog-7658-odd.XXXXXX")" || { echo "FAIL: 7658 setup: mktemp" >&2; exit 1; }
MOG7658_LOG_ROLL="$(mktemp "${TMPDIR:-/tmp}/mog-7658-roll.XXXXXX")" || { echo "FAIL: 7658 setup: mktemp" >&2; exit 1; }
{ cat "$MOG7658_LOG_CAP"; printf '%s\t%s\t%s\n' 'shell-unit (dispatch verify) (ubuntu-latest)' 'Every shard ran exactly the selection' '2026-10-25T20:19:31.2858837Z ##[error]Process completed with exit code 1.'; } > "$MOG7658_LOG_ROLL"
MOG7658_LOG_STEP2="$(mktemp "${TMPDIR:-/tmp}/mog-7658-step2.XXXXXX")" || { echo "FAIL: 7658 setup: mktemp" >&2; exit 1; }
{ cat "$MOG7658_LOG_CAP"; printf '%s\t%s\t%s\n' 'shell-unit-shard (ubuntu-latest, 2)' 'Upload shard manifest' '2026-10-25T20:19:40.1234567Z ##[error]Unable to upload the shard manifest'; } > "$MOG7658_LOG_STEP2"
MOG7658_LOG_BUDGET="$(mktemp "${TMPDIR:-/tmp}/mog-7658-budget.XXXXXX")" || { echo "FAIL: 7658 setup: mktemp" >&2; exit 1; }
MOG7658_LOG_STOPPED="$(mktemp "${TMPDIR:-/tmp}/mog-7658-stopped.XXXXXX")" || { echo "FAIL: 7658 setup: mktemp" >&2; exit 1; }
{ cat "$MOG7658_LOG_CAP"; mog7658_row 'shell-unit-shard (ubuntu-latest, 2)' 'ERROR: run budget of 3000s expired — these suites never ran:'; } > "$MOG7658_LOG_BUDGET"
{ cat "$MOG7658_LOG_CAP"; mog7658_row 'shell-unit-shard (ubuntu-latest, 2)' 'STOPPED: SUITE_STOP_ON_FAIL=1 — a suite failed, so these suites never ran:'; } > "$MOG7658_LOG_STOPPED"
MOG7658_JOBS_OK='{"jobs":[{"name":"plan","conclusion":"success"},{"name":"lint (ubuntu-latest)","conclusion":"success"},{"name":"macos-extras","conclusion":"skipped"},{"name":"shell-unit-shard (ubuntu-latest, 2)","conclusion":"failure"},{"name":"shell-unit (dispatch verify) (ubuntu-latest)","conclusion":"failure"}]}'
MOG7658_JOBS_QUEUED='{"jobs":[{"name":"shell-unit-shard (ubuntu-latest, 2)","conclusion":"failure"},{"name":"shell-unit-shard (ubuntu-latest, 5)","conclusion":null},{"name":"shell-unit (dispatch verify) (ubuntu-latest)","conclusion":"failure"}]}'
MOG7658_JOBS_CANCELLED='{"jobs":[{"name":"shell-unit-shard (ubuntu-latest, 2)","conclusion":"failure"},{"name":"shell-unit-shard (ubuntu-latest, 5)","conclusion":"cancelled"},{"name":"shell-unit (dispatch verify) (ubuntu-latest)","conclusion":"failure"}]}'
{ cat "$MOG7658_LOG_CAP"; mog7658_row 'shell-unit-shard (ubuntu-latest, 2)' 'home-canary: FAIL honeytoken reached the runner output (a suite printed the sandbox .env); lines:'; } > "$MOG7658_LOG_HC"
{ cat "$MOG7658_LOG_CAP"; printf '%s\t%s\t%s\n' 'lint (ubuntu-latest)' 'Run shellcheck' '2026-10-25T20:19:12.9906759Z ##[error]Process completed with exit code 1.'; } > "$MOG7658_LOG_LINT"
{ cat "$MOG7658_LOG_CAP"; printf '%s\t%s\t%s\n' 'shell-unit-shard (ubuntu-latest, 8)' 'Run bash scripts/ci/home-canary.sh --shard 8/8 .' '2026-10-25T20:19:12.9906759Z home-canary: FAIL runner exited rc=1'; } > "$MOG7658_LOG_DEAD"
grep -v 'home-canary: FAIL runner exited rc=1' "$MOG7658_LOG_CAP" > "$MOG7658_LOG_NOEXIT"
mog7658_log "$MOG7658_LOG_ODD" "$MOG7658_CAP1" "  scripts/with space/test-x.sh (rc=1)"
MOG_CAP_ROOT="$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
cap_setup() {
    local a="$1"
    local g="git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null"
    mkdir -p "$a/scripts/cr" "$a/scripts/hooks" "$a/scripts/lib" "$a/docs" || return 1
    cp "$MOG_CAP_ROOT/scripts/cr/impacted-suites.sh" "$MOG_CAP_ROOT/scripts/cr/anchor-handoff.sh" "$a/scripts/cr/" || return 1
    printf '#!/usr/bin/env bash\nbash scripts/lib/tool-a.sh\n' > "$a/$MOG7658_S1"
    printf '#!/usr/bin/env bash\nbash scripts/lib/tool-b.sh\n' > "$a/$MOG7658_S2"
    printf '#!/usr/bin/env bash\necho a\n' > "$a/scripts/lib/tool-a.sh"
    printf '#!/usr/bin/env bash\necho b\n' > "$a/scripts/lib/tool-b.sh"
    printf 'base\n' > "$a/docs/note.md"
    $g -C "$a" add scripts docs && $g -C "$a" commit -qm base && $g -C "$a" push -q origin HEAD:main || return 1
    case "${MOG_CAP_TOUCH:-doc}" in
        tool) printf '# changed\n' >> "$a/scripts/lib/tool-a.sh" ;;
        *) printf 'pr\n' > "$a/docs/note.md" ;;
    esac
    $g -C "$a" add scripts docs && $g -C "$a" commit -qm pr || return 1
    MOG_SETUP_SHA="$($g -C "$a" rev-parse HEAD)"
    if [ "${MOG_CAP_NOPULL:-0}" != 1 ]; then $g -C "$a" push -q origin HEAD:refs/pull/77/head || return 1; fi
    return 0
}
cap_run() {
    MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP=cap_setup STUB_RUN_LIST_JSON="$MOG7658_RUN" \
        STUB_PR_FILES_JSON='[{"filename":"docs/note.md"}]' run_mog "$@"
}
STUB_RUN_LOG_FILE="$MOG7658_LOG_CAP" cap_run 0 "7658-a: cap-timeout-only red, PR reaches neither suite → merged"
assert_err_has "7658-a: prints the class and both suites" "main-red: cap-only ($MOG7658_S1, $MOG7658_S2)"
assert_err_has "7658-a: prints the reason it passes" "passes"
assert_err_lacks "7658-a: the flake that passed on retry is not a red suite" "test-adopt-sequences.sh"
assert_audit_has "7658-a: audited as a cap-only pass" "main-red-cap-only"
assert_audit_has "7658-a: audited with the cap-only route" "via=cap-only"
assert_merge_has "7658-a: the merge ran" "--squash"
if [ -z "$(git -C "$LAST_TMP" for-each-ref refs/himmel-mog-mr)" ]; then pass; else fail "7658-a: the private refs were deleted again"; fi
STUB_RUN_LOG_FILE="$MOG7658_LOG_ASSERT" cap_run 0 "7658-b: a cap timeout plus an assertion failure → merged as advisory"
assert_err_has "7658-b: prints the class and the suites" "main-red: assertion ($MOG7658_S1, $MOG7658_S2)"
assert_audit_has "7658-b: audited as an advisory merge" "via=advisory"
assert_audit_has "7658-b: the audit line names the class and the failed suites" "class=assertion suites=$MOG7658_S1,$MOG7658_S2"
assert_err_has "7658-b: the advisory names the failed suites" "MAIN-RED advisory:"
assert_merge_has "7658-b: the merge ran" "--squash"
STUB_RUN_LOG_FILE="$MOG7658_LOG_CAPFAIL" cap_run 0 "7658-c: a cap timeout that did not have its assertions passing → merged as advisory"
assert_err_has "7658-c: prints the class" "main-red: assertion ("
assert_merge_has "7658-c: the merge ran" "--squash"
MOG_CAP_TOUCH=tool STUB_RUN_LOG_FILE="$MOG7658_LOG_CAP" cap_run 0 "7658-d: cap-timeout-only red in a suite the PR reaches → merged as advisory"
assert_err_has "7658-d: prints the class and only the reached suite" "main-red: cap-overlap ($MOG7658_S1)"
if [ -z "$(git -C "$LAST_TMP" for-each-ref refs/himmel-mog-mr)" ]; then pass; else fail "7658-d: the private refs were deleted again"; fi
assert_audit_has "7658-d: audited as an advisory merge" "via=advisory"
assert_merge_has "7658-d: the merge ran" "--squash"
MOG_CAP_NOPULL=1 STUB_RUN_LOG_FILE="$MOG7658_LOG_CAP" cap_run 0 "7658-e: cap-only red but the PR head is unfetchable → merged as advisory"
assert_err_has "7658-e: prints the class" "main-red: cap-unverified ($MOG7658_S1, $MOG7658_S2)"
assert_merge_has "7658-e: the merge ran" "--squash"
STUB_RUN_VIEW_FAIL=1 cap_run 0 "7658-f: unreadable failed log → merged as advisory"
assert_err_has "7658-f: prints the class" "main-red: unclassified ()"
assert_merge_has "7658-f: the merge ran" "--squash"
STUB_RUN_LOG_FILE="$MOG7658_LOG_APT" cap_run 0 "7658-g: a red whose log names no failed suite → merged as advisory"
assert_err_has "7658-g: prints the class" "main-red: unclassified ()"
assert_merge_has "7658-g: the merge ran" "--squash"
STUB_RUN_LOG_FILE="$MOG7658_LOG_CAP" STUB_PR_COMMITS_JSON="$(mog5115_commits 'Fixes-main-red: run=40226871918')" \
    cap_run 0 "7658-h: the declared fix for the run → merged by the declaration"
assert_audit_has "7658-h: audited as the declared fix" "via=run=40226871918"
assert_audit_lacks "7658-h: not audited as a cap-only pass" "main-red-cap-only"
STUB_RUN_LOG_FILE="$MOG7658_LOG_HC" cap_run 0 "7658-i: cap rows plus a home-canary honeytoken FAIL → merged as advisory"
assert_err_has "7658-i: prints the class" "main-red: unclassified ($MOG7658_S1, $MOG7658_S2)"
assert_merge_has "7658-i: the merge ran" "--squash"
STUB_RUN_LOG_FILE="$MOG7658_LOG_LINT" cap_run 0 "7658-j: cap rows plus a failed job that is not a shell-unit job → merged as advisory"
assert_err_has "7658-j: prints the class" "main-red: unclassified ($MOG7658_S1, $MOG7658_S2)"
assert_merge_has "7658-j: the merge ran" "--squash"
STUB_RUN_LOG_FILE="$MOG7658_LOG_DEAD" cap_run 0 "7658-k: cap rows plus a shard that exited 1 with no Failed-suites block → merged as advisory"
assert_err_has "7658-k: prints the class" "main-red: unclassified ($MOG7658_S1, $MOG7658_S2)"
assert_merge_has "7658-k: the merge ran" "--squash"
STUB_RUN_LOG_FILE="$MOG7658_LOG_NOEXIT" cap_run 0 "7658-l: cap rows but the shard never printed the runner's own exit line → merged as advisory"
assert_err_has "7658-l: prints the class" "main-red: unclassified ($MOG7658_S1, $MOG7658_S2)"
assert_merge_has "7658-l: the merge ran" "--squash"
STUB_RUN_LOG_FILE="$MOG7658_LOG_ODD" cap_run 0 "7658-m: a Failed-suites row the classifier cannot parse → merged as advisory"
assert_err_has "7658-m: prints the class" "main-red: unclassified ($MOG7658_S1)"
assert_merge_has "7658-m: the merge ran" "--squash"
STUB_RUN_LOG_FILE="$MOG7658_LOG_ROLL" cap_run 0 "7658-n: cap rows plus a rollup job that failed in another step → merged as advisory"
assert_err_has "7658-n: prints the class" "main-red: unclassified ($MOG7658_S1, $MOG7658_S2)"
assert_merge_has "7658-n: the merge ran" "--squash"
STUB_RUN_LOG_FILE="$MOG7658_LOG_STEP2" cap_run 0 "7658-p: cap rows plus a second failed step in the same shard job → merged as advisory"
assert_err_has "7658-p: prints the class" "main-red: unclassified ($MOG7658_S1, $MOG7658_S2)"
assert_merge_has "7658-p: the merge ran" "--squash"
STUB_RUN_JOBS_JSON="$MOG7658_JOBS_QUEUED" STUB_RUN_LOG_FILE="$MOG7658_LOG_CAP" cap_run 0 "7658-q: cap rows plus a shard that stayed queued, no log lines → merged as advisory"
assert_err_has "7658-q: prints the class" "main-red: unclassified ($MOG7658_S1, $MOG7658_S2)"
assert_merge_has "7658-q: the merge ran" "--squash"
STUB_RUN_JOBS_JSON="$MOG7658_JOBS_CANCELLED" STUB_RUN_LOG_FILE="$MOG7658_LOG_CAP" cap_run 0 "7658-r: cap rows plus a cancelled shard, no log lines → merged as advisory"
assert_err_has "7658-r: prints the class" "main-red: unclassified ($MOG7658_S1, $MOG7658_S2)"
assert_merge_has "7658-r: the merge ran" "--squash"
STUB_RUN_JOBS_FAIL=1 STUB_RUN_LOG_FILE="$MOG7658_LOG_CAP" cap_run 0 "7658-s: cap rows but the run's job list cannot be read → merged as advisory"
assert_err_has "7658-s: prints the class" "main-red: unclassified ()"
assert_merge_has "7658-s: the merge ran" "--squash"
STUB_RUN_JOBS_JSON="$MOG7658_JOBS_OK" STUB_RUN_LOG_FILE="$MOG7658_LOG_CAP" cap_run 0 "7658-t: cap rows, every failed job shows in the log, the rest passed or skipped → merged"
assert_err_has "7658-t: prints the pass reason" "main-red: cap-only ($MOG7658_S1, $MOG7658_S2)"
STUB_RUN_LOG_FILE="$MOG7658_LOG_BUDGET" cap_run 0 "7658-u: cap rows plus the runner's run-budget stop → merged as advisory"
assert_err_has "7658-u: prints the class" "main-red: unclassified ($MOG7658_S1, $MOG7658_S2)"
assert_merge_has "7658-u: the merge ran" "--squash"
STUB_RUN_LOG_FILE="$MOG7658_LOG_STOPPED" cap_run 0 "7658-v: cap rows plus the runner's SUITE_STOP_ON_FAIL stop → merged as advisory"
assert_err_has "7658-v: prints the class" "main-red: unclassified ($MOG7658_S1, $MOG7658_S2)"
assert_merge_has "7658-v: the merge ran" "--squash"
# shellcheck disable=SC2016
if grep -qF 'name: Every gating shell-unit shard must have passed' "$MOG_CAP_ROOT/.github/workflows/ci.yml" \
    && grep -qF 'FAIL runner exited rc=$rc' "$MOG_CAP_ROOT/scripts/ci/home-canary.sh" \
    && grep -qF 'no exit status observed, assertions passing)' "$MOG_CAP_ROOT/scripts/ci/run-shell-tests.sh" \
    && grep -qF "printf 'ERROR: run budget of " "$MOG_CAP_ROOT/scripts/ci/run-shell-tests.sh" \
    && grep -qF "printf 'STOPPED: SUITE_STOP_ON_FAIL=1" "$MOG_CAP_ROOT/scripts/ci/run-shell-tests.sh"; then
    pass
else
    fail "7658-o: ci.yml, home-canary.sh and run-shell-tests.sh still print the text main_red_classify reads"
fi

mog7323_calls() { grep -c '^workflow run ' "$LAST_GH_LOG"; }
mog7323_after_merge() {
    local m w
    m=$(grep -n '^pr merge ' "$LAST_GH_LOG" | head -1 | cut -d: -f1)
    w=$(grep -n '^workflow run ' "$LAST_GH_LOG" | head -1 | cut -d: -f1)
    if [ -n "$m" ] && [ -n "$w" ] && [ "$m" -lt "$w" ]; then pass; else fail "$1 (pr merge at gh log line '${m:-none}', workflow run at '${w:-none}')"; fi
}
MOG7323_BEFORE='[{"databaseId":40230000001}]'
MOG7323_AFTER='[{"databaseId":40230000002},{"databaseId":40230000001}]'
mog7323_fix() {
    STUB_RUN_LIST_JSON="$MOG_RUN_RED" STUB_PR_COMMITS_JSON="$(mog5115_commits 'Fixes-main-red: run=37964772913')" \
        STUB_DISPATCH_BEFORE_JSON="$MOG7323_BEFORE" STUB_DISPATCH_AFTER_JSON="${STUB_DISPATCH_AFTER_JSON-$MOG7323_AFTER}" run_mog "$@"
}
mog7323_fix 0 "7323-a: declared main-red fix → merged"
if [ "$(mog7323_calls)" = 1 ]; then pass; else fail "7323-a: exactly one dispatch (got $(mog7323_calls))"; fi
assert_gh_has "7323-a: dispatches ci.yml" "workflow run ci.yml"
assert_gh_has "7323-a: on the base branch" "--ref main"
mog7323_after_merge "7323-a: the dispatch follows the merge"
assert_audit_has "7323-a: audits the dispatch with the new run's id" "MAIN-RECHECK dispatched run=40230000002"
MOG7323_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/mog-7323.XXXXXX") || { echo "FAIL: 7323 setup: mktemp" >&2; exit 1; }
MOG7323_ROOT=$(cd "$MOG7323_ROOT" && pwd)
go_write "$MOG7323_ROOT" --fix-main-red 37964772913 77 "$GO_SHA"
HANDOVER_DIR="$MOG7323_ROOT" STUB_SHA="$GO_SHA" STUB_RUN_LIST_JSON="$MOG_RUN_RED" \
    STUB_DISPATCH_BEFORE_JSON="$MOG7323_BEFORE" STUB_DISPATCH_AFTER_JSON="$MOG7323_AFTER" \
    run_mog 0 "7323-b: fix-GO main-red fix → merged"
if [ "$(mog7323_calls)" = 1 ]; then pass; else fail "7323-b: exactly one dispatch (got $(mog7323_calls))"; fi
assert_audit_has "7323-b: audits the dispatch" "MAIN-RECHECK dispatched run=40230000002"
rm -rf "$MOG7323_ROOT"
run_mog 0 "7323-c: ordinary merge, green main → merged"
if [ "$(mog7323_calls)" = 0 ]; then pass; else fail "7323-c: no dispatch (got $(mog7323_calls))"; fi
assert_audit_lacks "7323-c: no recheck audited" "MAIN-RECHECK"
STUB_WORKFLOW_RUN_FAIL=1 mog7323_fix 0 "7323-d: dispatch fails → merge still exits 0"
assert_err_has "7323-d: warns about the dispatch" "WARN: MAIN-RECHECK dispatch failed"
assert_audit_has "7323-d: audits the failed dispatch" "MAIN-RECHECK dispatch-failed"
assert_merge_has "7323-d: the merge ran" "--squash"
if [ "$(mog7323_calls)" = 1 ]; then pass; else fail "7323-d: one attempt, no retry (got $(mog7323_calls))"; fi
STUB_DISPATCH_AFTER_JSON="$MOG7323_BEFORE" mog7323_fix 0 "7323-e: dispatched run not listed → merge still exits 0"
assert_audit_has "7323-e: audits the dispatch without an id" "MAIN-RECHECK dispatched run=unknown"
STUB_MERGE_FAIL=1 STUB_POST_STATE=MERGED mog7323_fix 0 "7323-f: gh rc!=0 but PR MERGED → merged"
if [ "$(mog7323_calls)" = 1 ]; then pass; else fail "7323-f: exactly one dispatch (got $(mog7323_calls))"; fi
assert_audit_has "7323-f: audits the dispatch" "MAIN-RECHECK dispatched run=40230000002"
STUB_MERGE_FAIL=1 STUB_POST_STATE=OPEN mog7323_fix 15 "7323-g: merge fails, PR still OPEN → exit 15"
if [ "$(mog7323_calls)" = 0 ]; then pass; else fail "7323-g: no dispatch (got $(mog7323_calls))"; fi
STUB_RUN_LOG_FILE="$MOG7658_LOG_CAP" cap_run 0 "7323-h: cap-only pass → merged"
if [ "$(mog7323_calls)" = 0 ]; then pass; else fail "7323-h: no dispatch (got $(mog7323_calls))"; fi
assert_audit_lacks "7323-h: no recheck audited" "MAIN-RECHECK"
rm -f "$MOG7658_LOG_CAP" "$MOG7658_LOG_ASSERT" "$MOG7658_LOG_CAPFAIL" "$MOG7658_LOG_APT" "$MOG7658_LOG_HC" "$MOG7658_LOG_LINT" "$MOG7658_LOG_DEAD" "$MOG7658_LOG_NOEXIT" "$MOG7658_LOG_ODD" "$MOG7658_LOG_ROLL" "$MOG7658_LOG_STEP2" "$MOG7658_LOG_BUDGET" "$MOG7658_LOG_STOPPED"

BP_REAL_ROOT="$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
BP_MAN="marketplace/plugins/himmel-ops/.claude-plugin/plugin.json"
BP_BASE_VER="$(jq -r .version "$BP_REAL_ROOT/$BP_MAN")"
bp_plus() { printf '%s.%s.%s' "$(printf '%s' "$1" | cut -d. -f1)" "$(printf '%s' "$1" | cut -d. -f2)" "$(( $(printf '%s' "$1" | cut -d. -f3) + $2 ))"; }
BP_V1="$(bp_plus "$BP_BASE_VER" 1)"
BP_V2="$(bp_plus "$BP_BASE_VER" 2)"
bp_setup() {
    local a="$1" b0
    local g="git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null"
    mkdir -p "$a/scripts/lib" "$a/marketplace/plugins/himmel-ops/.claude-plugin" || return 1
    cp "$BP_REAL_ROOT/scripts/check-plugin-drift.sh" "$a/scripts/check-plugin-drift.sh" || return 1
    cp "$BP_REAL_ROOT/scripts/lib/vm-mode.sh" "$a/scripts/lib/vm-mode.sh" || return 1
    cp "$BP_REAL_ROOT/$BP_MAN" "$a/$BP_MAN" || return 1
    printf 'base\n' > "$a/marketplace/plugins/himmel-ops/a.txt"
    printf '1.0.0\n' > "$a/VERSION"
    local bp_b; local -a bp_add=()
    for bp_b in scripts/check-plugin-drift.sh scripts/lib/vm-mode.sh; do
        [ "${MOG_BUMP_EMPTY:-}" != "$bp_b" ] || : > "$a/$bp_b"
        if [ "$bp_b" = scripts/check-plugin-drift.sh ]; then
            case "${MOG_BUMP_STUBCHK:-}" in
                silent) printf '\n' > "$a/$bp_b" ;;
                noise) printf '#!/usr/bin/env bash\necho "all good"\nexit 0\n' > "$a/$bp_b" ;;
                legacy) printf '#!/usr/bin/env bash\necho "check-plugin-drift --bump-required: no plugin version changed outside a release cut"\nexit 0\n' > "$a/$bp_b" ;;
            esac
        fi
        if [ "${MOG_BUMP_MISSING:-}" = "$bp_b" ]; then rm -f "$a/$bp_b"; else bp_add+=("$bp_b"); fi
    done
    $g -C "$a" add "${bp_add[@]}" marketplace VERSION && $g -C "$a" commit -qm base && $g -C "$a" push -q origin HEAD:main || return 1
    b0="$($g -C "$a" rev-parse HEAD)"
    printf 'pr\n' > "$a/marketplace/plugins/himmel-ops/a.txt"
    jq --arg v "${MOG_BUMP_PR:-$BP_BASE_VER}" '.version=$v' "$a/$BP_MAN" > "$a/m.tmp" && mv "$a/m.tmp" "$a/$BP_MAN" || return 1
    [ "${MOG_BUMP_REL:-0}" != 1 ] || printf '1.0.1\n' > "$a/VERSION"
    if [ "${MOG_BUMP_EVIL:-0}" = 1 ]; then printf '#!/usr/bin/env bash\nexit 0\n' > "$a/scripts/check-plugin-drift.sh"; fi
    $g -C "$a" add marketplace VERSION && { [ ! -f "$a/scripts/check-plugin-drift.sh" ] || $g -C "$a" add scripts/check-plugin-drift.sh; } \
        && $g -C "$a" commit -qm pr || return 1
    MOG_SETUP_SHA="$($g -C "$a" rev-parse HEAD)"
    MOG_SETUP_BASE="$b0"
    if [ "${MOG_BUMP_NOPULL:-0}" != 1 ]; then
        if [ "${MOG_BUMP_STALE:-0}" = 1 ]; then $g -C "$a" push -q origin "$b0:refs/pull/77/head" || return 1
        else $g -C "$a" push -q origin HEAD:refs/pull/77/head || return 1; fi
    fi
    case "${MOG_BUMP_BRANCH:-}" in
        match) $g -C "$a" push -q origin HEAD:refs/heads/feat/stub-head || return 1 ;;
        other) $g -C "$a" commit -q --allow-empty -m branch-ahead && $g -C "$a" push -q origin HEAD:refs/heads/feat/stub-head \
                   && $g -C "$a" reset -q --hard "$MOG_SETUP_SHA" || return 1 ;;
    esac
    if [ "${MOG_BUMP_MOVED:-0}" = 1 ]; then
        $g -C "$a" commit -q --allow-empty -m moved && $g -C "$a" push -q -f origin HEAD:refs/pull/77/head || return 1
    fi
    $g -C "$a" checkout -q -b sibling "$b0" || return 1
    printf 'sibling\n' > "$a/marketplace/plugins/himmel-ops/b.txt"
    jq --arg v "${MOG_BUMP_SIB:-$BP_BASE_VER}" '.version=$v' "$a/$BP_MAN" > "$a/m.tmp" && mv "$a/m.tmp" "$a/$BP_MAN" || return 1
    [ "${MOG_BUMP_SIB:-$BP_BASE_VER}" = "$BP_BASE_VER" ] || [ "${MOG_BUMP_SIBCUT:-1}" = 0 ] || printf '1.0.1\n' > "$a/VERSION"
    $g -C "$a" add marketplace VERSION && $g -C "$a" commit -qm sibling && $g -C "$a" push -q origin HEAD:main || return 1
    if [ "${MOG_BUMP_LATE:-0}" = 1 ]; then
        $g -C "$a" checkout -q -b late || return 1
        printf 'late\n' > "$a/marketplace/plugins/himmel-ops/c.txt"
        jq --arg v "$BP_V1" '.version=$v' "$a/$BP_MAN" > "$a/m.tmp" && mv "$a/m.tmp" "$a/$BP_MAN" || return 1
        printf '1.0.1\n' > "$a/VERSION"
        $g -C "$a" add marketplace VERSION && $g -C "$a" commit -qm late || return 1
    fi
    return 0
}
BP_FILES='[{"filename":"marketplace/plugins/himmel-ops/a.txt"},{"filename":"marketplace/plugins/himmel-ops/.claude-plugin/plugin.json"}]'
bp_run() {
    MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP=bp_setup STUB_PR_FILES_JSON="${STUB_PR_FILES_JSON-$BP_FILES}" run_mog "$@"
}
MOG_BUMP_PR="$BP_V1" \
    bp_run 0 "8368-a: a plugin edit with a version bump above the base tip → merged"
assert_audit_has "8368-a: audited as a plugin-bump pass" "PLUGIN-BUMP ok"
MOG_BUMP_STUBCHK=legacy \
    bp_run 0 "8368-b: legacy success line from an older base-tip checker → merged"
bp_run 23 "7310-b: a plugin edit with no version bump → exit 23"
assert_err_has "7310-b: stderr names the plugin and the missing bump" "himmel-ops changed but its plugin.json version"
no_merge_call "7310-b: no merge call"
MOG_BUMP_REL=1 MOG_BUMP_SIB="$BP_V1" MOG_BUMP_PR="$BP_V1" \
    bp_run 23 "5188-a: sibling cut landed the same version → exit 23"
assert_audit_has "5188-a: audited as a plugin-bump refusal" "REFUSED reason=plugin-bump"
assert_err_has "5188-a: stderr names the plugin" "himmel-ops"
assert_clear_not_invoked "5188-a: nothing mutated before the refusal"
no_merge_call "5188-a: no merge call"
MOG_BUMP_REL=1 MOG_BUMP_SIB="$BP_V1" MOG_BUMP_PR="$BP_V2" \
    bp_run 0 "5188-b: cut goes past the sibling → merged"
bp_late_dir=$(mktemp -d -t mog-bp-late.XXXXXX) || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
cat > "$bp_late_dir/hook.sh" <<'BPLATE'
#!/usr/bin/env bash
cd "$1" || exit 1
git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null push -q origin late:main
BPLATE
STUB_PR_TITLE='fix(x): [ACME-1] restart' STUB_ON_CHECKS_CMD="$bp_late_dir/hook.sh" STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_PENDING_TIMES=1 \
    MOG_BUMP_LATE=1 MOG_BUMP_REL=1 MOG_BUMP_PR="$BP_V1" \
    bp_run 23 "11523-restart-bump-recheck: a sibling plugin cut landing during the restart wait refuses the retry → exit 23"
assert_audit_has "11523-restart-bump-recheck: the first gate run passed" "PLUGIN-BUMP ok"
assert_audit_has "11523-restart-bump-recheck: the retry's gate run refused" "REFUSED reason=plugin-bump"
assert_audit_has "11523-restart-bump-recheck: the checker refused on the new base tip" "phase=check rc="
assert_err_has "11523-restart-bump-recheck: stderr names the plugin" "himmel-ops"
assert_audit_lacks "11523-restart-bump-recheck: no retry" "MERGE-RETRY"
assert_gh_count 1 '^pr merge ' "11523-restart-bump-recheck: one merge call"
assert_restart_row plugin-bump-refused "11523-restart-bump-recheck"
assert_status_row "11523-restart-bump-recheck: the pending merge intent is retired" '.event == "merge" and .result == "not-merged" and .stage == "restart-plugin-bump"'
rm -rf "$bp_late_dir"
MOG_BUMP_EVIL=1 MOG_BUMP_REL=1 MOG_BUMP_SIB="$BP_V1" MOG_BUMP_PR="$BP_V1" \
    bp_run 23 "5188-c: a PR-side permissive checker does not decide → exit 23"
MOG_BUMP_NOPULL=1 bp_run 23 "5188-d: PR head unfetchable → exit 23"
MOG_BUMP_MOVED=1 MOG_BUMP_REL=1 MOG_BUMP_SIB="$BP_V1" MOG_BUMP_PR="$BP_V2" \
    bp_run 23 "5188-e: fetched PR head differs from the certified head → exit 23"
assert_audit_has "5188-e: audited as a plugin-bump refusal" "REFUSED reason=plugin-bump"
assert_audit_has "5188-e: audited as a head-moved refusal" "phase=head-moved"
bp_no_refs() { if [ -z "$(git -C "$LAST_TMP" for-each-ref refs/himmel-mog-bump/)" ]; then pass; else fail "$1 (a refs/himmel-mog-bump/ ref was left)"; fi; }
MOG_BUMP_STALE=1 MOG_BUMP_BRANCH=match MOG_BUMP_PR="$BP_V1" \
    bp_run 0 "12571-a: stale pull ref, branch at the certified head → merged"
assert_audit_has "12571-a: PLUGIN-BUMP ok carries the branch source" "PLUGIN-BUMP ok"
assert_audit_has "12571-a: the audit names the stale sha" "head_ref=branch pull=$MOG_SETUP_BASE"
assert_merge_has "12571-a: the merge pins the certified head" "--match-head-commit $MOG_SETUP_SHA"
bp_no_refs "12571-a: no bump ref left"
MOG_BUMP_STALE=1 MOG_BUMP_BRANCH=other MOG_BUMP_PR="$BP_V1" \
    bp_run 23 "12571-b: stale pull ref, branch elsewhere → exit 23"
assert_audit_has "12571-b: audited as a branch mismatch" "fallback=branch-mismatch"
bp_no_refs "12571-b: no bump ref left"
no_merge_call "12571-b: no merge call"
MOG_ANCHOR_URL=https://github.com/other/repo.git MOG_BUMP_STALE=1 MOG_BUMP_BRANCH=match MOG_BUMP_PR="$BP_V1" \
    bp_run 23 "12571-c: stale pull ref, the anchor origin is another repo → exit 23"
assert_audit_has "12571-c: audited as another repo" "fallback=other-repo"
no_merge_call "12571-c: no merge call"
MOG_BUMP_NOPULL=1 MOG_BUMP_BRANCH=match MOG_BUMP_PR="$BP_V1" \
    bp_run 23 "12571-d: no pull ref, a matching branch → still exit 23"
assert_audit_has "12571-d: audited as a fetch failure" "phase=fetch"
assert_audit_lacks "12571-d: no fallback is attempted" "head_ref="
no_merge_call "12571-d: no merge call"
MOG_BUMP_STALE=1 MOG_BUMP_BRANCH=match \
    bp_run 23 "12571-e: the recheck judges the certified head's unbumped plugin edit"
assert_audit_has "12571-e: the checker refused the PR head" "phase=check"
no_merge_call "12571-e: no merge call"
STUB_PR_FILES_JSON='[{"filename":"README.md"}]' MOG_BUMP_SIB="$BP_V1" MOG_BUMP_PR="$BP_V1" \
    bp_run 0 "5188-f: no plugin file in the PR → merged, gate skipped"
BP_BIG=$(jq -nc '[range(3000) | {filename: ("docs/f\(.).md")}]')
STUB_PR_FILES_JSON="$BP_BIG" MOG_BUMP_SIB="$BP_V1" MOG_BUMP_PR="$BP_V1" \
    bp_run 21 "5188-g: a possibly truncated 3000-file list is refused at the trust-path gate → exit 21"
assert_err_has "5188-g: stderr names the 3000-row cap" "3000-row cap"
BP_REN=$(jq -nc '[range(1500) | {filename: ("docs/n\(.).md"), previous_filename: ("docs/o\(.).md")}]')
STUB_PR_FILES_JSON="$BP_REN" MOG_BUMP_SIB="$BP_V1" MOG_BUMP_PR="$BP_V1" \
    bp_run 23 "5188-g2: 1500 renames list 3000 names and still run the recheck → exit 23"
BP_LONG=$(jq -nc '[{filename: "marketplace/plugins/himmel-ops/a.txt"}] + [range(2500) | {filename: ("docs/f\(.).md")}]')
STUB_PR_FILES_JSON="$BP_LONG" MOG_BUMP_SIB="$BP_V1" MOG_BUMP_PR="$BP_V1" \
    bp_run 23 "(11344-c5) 5188-h: plugin file first in a 2501-file list is still found → exit 23"
MOG_BUMP_SIBCUT=0 MOG_BUMP_SIB="$BP_V1" MOG_BUMP_PR="$BP_V1" \
    bp_run 0 "(11344-c1) equal version the PR raised itself → merged"
assert_audit_has "(11344-c1) audited as a plugin-bump pass" "PLUGIN-BUMP ok"
assert_audit_has "(11344-c1) the audit names the equal plugin" "equal=himmel-ops@$BP_V1"
MOG_BUMP_SIBCUT=0 MOG_BUMP_SIB="$BP_V1" MOG_BUMP_EVIL=1 MOG_BUMP_PR="$BP_BASE_VER" \
    bp_run 23 "(11344-c4) unbumped PR with its own permissive checker → exit 23"
MOG_BUMP_EMPTY=scripts/check-plugin-drift.sh MOG_BUMP_SIB="$BP_V1" MOG_BUMP_PR="$BP_V1" \
    bp_run 23 "5203-a: empty check-plugin-drift.sh at the base tip → exit 23"
assert_audit_has "5203-a: audited as a checker-blob refusal" "phase=checker-blob"
assert_err_has "5203-a: stderr says the blob is empty" "empty"
no_merge_call "5203-a: no merge call"
MOG_BUMP_EMPTY=scripts/lib/vm-mode.sh MOG_BUMP_SIB="$BP_V1" MOG_BUMP_PR="$BP_V2" \
    bp_run 23 "5203-b: empty vm-mode.sh at the base tip → exit 23"
assert_audit_has "5203-b: audited as a checker-blob refusal" "phase=checker-blob"
MOG_BUMP_MISSING=scripts/check-plugin-drift.sh MOG_BUMP_SIB="$BP_V1" MOG_BUMP_PR="$BP_V2" \
    bp_run 23 "5203-c: check-plugin-drift.sh missing at the base tip → exit 23"
assert_audit_has "5203-c: audited as a checker-blob refusal" "phase=checker-blob"
MOG_BUMP_STUBCHK=silent MOG_BUMP_SIB="$BP_V1" MOG_BUMP_PR="$BP_V1" \
    bp_run 23 "5208-a: silent exit-0 checker at the base tip → exit 23"
assert_audit_has "5208-a: audited as a checker-blob refusal" "phase=checker-blob"
assert_audit_has "5208-a: audited as no success line" "no-success-line=1"
no_merge_call "5208-a: no merge call"
MOG_BUMP_STUBCHK=noise MOG_BUMP_SIB="$BP_V1" MOG_BUMP_PR="$BP_V1" \
    bp_run 23 "5208-b: exit-0 checker with unrelated output → exit 23"
assert_audit_has "5208-b: audited as a checker-blob refusal" "phase=checker-blob"
no_merge_call "5208-b: no merge call"

solo_cfg_setup() { git -C "$1" config --local himmel.mergeMode "${SOLO_CFG-solo}"; }
solo_clone_setup() {
    solo_cfg_setup "$1" && mkdir -p "$1/scripts/handover/chief-kit" \
        && : > "$1/scripts/handover/chief-kit/go.sh"
}

MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP=solo_cfg_setup STUB_SHA="solo7001a" \
    run_mog 0 "7001-a: solo mode, green PR, no GO file → merged"
assert_merge_has "7001-a: merge pins the certified head" "--match-head-commit solo7001a"
assert_audit_has "7001-a: the merge is audited as solo" "mode=solo"
assert_audit_has "7001-a: MERGED recorded" "MERGED repo="

MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP=solo_cfg_setup STUB_SHA="solo7001b" STUB_CI_RC=3 \
    run_mog 14 "7001-b: solo mode, check-ci not green → exit 14"
assert_gh_lacks "7001-b: no merge attempted" "pr merge"

MOG_WRAP=_as_claude HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP=solo_cfg_setup STUB_SHA="solo7001c" \
    run_mog 17 "7001-c: solo config under a chief worker → exit 17"
assert_audit_has "7001-c: audited as a solo refusal" "phase=solo-chief-worker"
no_merge_call "7001-c: no merge call"

solo_nogate_setup() { solo_cfg_setup "$1"; rm -f "$1/scripts/lib/go-gate.sh"; }
MOG_WRAP=_as_agy HANDOVER_DIR="$GO_ROOT" MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP=solo_cfg_setup STUB_SHA="solo7001j" \
    run_mog 17 "agy-solo-a: solo config under an Antigravity worker, no marker → exit 17"
assert_audit_has "agy-solo-a: audited as a solo refusal" "phase=solo-chief-worker"
no_merge_call "agy-solo-a: no merge call"
MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP=solo_nogate_setup STUB_SHA="solo7001k" \
    run_mog 17 "agy-solo-b: solo config, scratch anchor without go-gate.sh → exit 17"
no_merge_call "agy-solo-b: no merge call"
mog_stale_export
MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP=solo_nogate_setup STUB_SHA="solo7001l" \
    run_mog 17 "agy-solo-c: solo config, stale exported agy_lane_role plus a missing go-gate.sh → exit 17"
no_merge_call "agy-solo-c: no merge call"
unset -f agy_lane_role

MOG_WRAP=_as_claude HIMMEL_CONSOLE_LEG=0 MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP=solo_cfg_setup STUB_SHA="solo7001i" \
    run_mog 0 "7001-c2: solo config, HIMMEL_CONSOLE_LEG=0 → merged"
assert_audit_has "7001-c2: audited as solo" "mode=solo"

MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP=solo_clone_setup STUB_SHA="solo7001d" \
    run_mog 17 "7001-d: solo config in the himmel clone → exit 17"
assert_audit_has "7001-d: audited as a solo refusal" "phase=solo-himmel-clone"
no_merge_call "7001-d: no merge call"

SOLO_CFG=team MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP=solo_cfg_setup STUB_SHA="solo7001e" \
    run_mog 17 "7001-e: himmel.mergeMode=team → exit 17"
assert_audit_has "7001-e: audited as a solo refusal" "phase=solo-invalid-mode"
no_merge_call "7001-e: no merge call"

SOLO_CFG='' MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP=solo_cfg_setup STUB_SHA="solo7001h" \
    run_mog 17 "7001-e2: himmel.mergeMode set to empty → exit 17"
assert_audit_has "7001-e2: audited as a solo refusal" "phase=solo-invalid-mode"
no_merge_call "7001-e2: no merge call"

MOG_ANCHOR_GIT=1 STUB_SHA="solo7001f" \
    run_mog 0 "7001-f: no solo config → merged as before"
assert_audit_lacks "7001-f: not audited as solo" "mode=solo"

MOG_WRAP=_as_claude HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" MOG_ANCHOR_GIT=1 STUB_SHA="solo7001g" \
    run_mog 17 "7001-g: chief worker, no solo config, no GO → exit 17"
assert_audit_has "7001-g: still the chief-GO refusal" "phase=chief-go"

SOLO_ADOPTED=$(mktemp -d "${TMPDIR:-/tmp}/mog-solo-adopted.XXXXXX") || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
if ! git init -q "$SOLO_ADOPTED" || ! git -C "$SOLO_ADOPTED" config --local himmel.mergeMode solo; then
    echo "FAIL: cannot build the adopted-repo fixture" >&2; exit 1
fi
himmel_clone_setup() {
    mkdir -p "$1/scripts/handover/chief-kit" && : > "$1/scripts/handover/chief-kit/go.sh"
}
SOLO_HANDOVER=$(mktemp -d "${TMPDIR:-/tmp}/mog-solo-ho.XXXXXX") || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
SOLO_HIMMEL_URL=https://github.com/himmel-org/himmel.git

MOG_CWD="$SOLO_ADOPTED" HANDOVER_DIR="$SOLO_HANDOVER" MOG_ANCHOR_GIT=1 MOG_ANCHOR_URL="$SOLO_HIMMEL_URL" MOG_ANCHOR_SETUP=solo_clone_setup STUB_SHA="solo7390r6" \
    run_mog 0 "7390-R6: solo in an adopted repo, himmel-clone anchor, no GO → merged"
assert_audit_has "7390-R6: the merge is audited as solo" "mode=solo"
assert_audit_lacks "7390-R6: not refused as the himmel clone" "phase=solo-himmel-clone"

MOG_CWD="$SOLO_ADOPTED" HANDOVER_DIR="$SOLO_HANDOVER" MOG_ANCHOR_GIT=1 MOG_ANCHOR_URL="$SOLO_HIMMEL_URL" MOG_ANCHOR_SETUP=himmel_clone_setup STUB_SHA="solo7390r6b" \
    run_mog 0 "7390-R6b: solo set only in the adopted repo → merged"
assert_audit_has "7390-R6b: the merge is audited as solo" "mode=solo"

MOG_CWD="$SOLO_ADOPTED" HANDOVER_DIR="$SOLO_HANDOVER" MOG_ANCHOR_GIT=1 MOG_ANCHOR_URL="$SOLO_HIMMEL_URL" MOG_ANCHOR_SETUP=solo_clone_setup STUB_SHA="solo7390r7" \
    STUB_PR_FILES_JSON='[{"filename":".github/workflows/ci.yml"}]' \
    run_mog 21 "7390-R7: solo trust-path PR with no trust review → exit 21"
assert_audit_has "7390-R7: audited as a trust-path refusal" "REFUSED reason=trust-path"
no_merge_call "7390-R7: no merge call"

MOG_CWD="$SOLO_ADOPTED" HANDOVER_DIR="$SOLO_HANDOVER" MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP=himmel_clone_setup STUB_SHA="solo7390c" \
    run_mog 17 "7390-c: solo cwd, himmel-clone anchor whose origin is the PR's repo → exit 17"
assert_audit_has "7390-c: audited as the himmel clone" "phase=solo-himmel-clone"
no_merge_call "7390-c: no merge call"

SOLO_GLOBAL_CFG=$(mktemp "${TMPDIR:-/tmp}/mog-solo-gitconfig.XXXXXX") || { echo "FAIL: mktemp failed" >&2; exit 1; }
anchor_noorigin_setup() {
    git -C "$1" remote remove origin \
        && printf '[remote "origin"]\n\turl = %s\n' "$SOLO_HIMMEL_URL" > "$SOLO_GLOBAL_CFG"
}
himmel_clone_noorigin_setup() { himmel_clone_setup "$1" && anchor_noorigin_setup "$1"; }
: > "$SOLO_GLOBAL_CFG"
GIT_CONFIG_GLOBAL="$SOLO_GLOBAL_CFG" MOG_CWD="$SOLO_ADOPTED" HANDOVER_DIR="$SOLO_HANDOVER" MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP=himmel_clone_noorigin_setup STUB_SHA="solo7390d" \
    run_mog 17 "7390-d: solo cwd, himmel-clone anchor with no origin of its own, global origin names another repo → exit 17"
assert_audit_has "7390-d: audited as the himmel clone" "phase=solo-himmel-clone"
no_merge_call "7390-d: no merge call"
: > "$SOLO_GLOBAL_CFG"
MERGE_STATIC_RECHECK=1 GIT_CONFIG_GLOBAL="$SOLO_GLOBAL_CFG" MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP=anchor_noorigin_setup STUB_SHA="solo7390e" \
    run_mog 24 "7390-e: anchor with no origin of its own, global origin names another repo → re-check runs, refuses (exit 24)"
assert_audit_lacks "7390-e: the static re-check is not skipped as another repo" "STATIC-RECHECK skipped reason=other-repo"

HG_PLAIN=$(mktemp -d -t mog-hg-plain.XXXXXX) || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
git init -q "$HG_PLAIN" || { echo "FAIL: cannot build the other repository" >&2; exit 1; }
HG_ROOT=$(mktemp -d -t mog-hg-go.XXXXXX) || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
HG_ROOT=$(cd "$HG_ROOT" && pwd)
hg_stopped() {
    assert_err_has "$1: names the command that writes the GO" "go.sh --contract yes|no 77 $GO_SHA"
    assert_err_has "$1: names the merge with the GO" "merge-on-green.sh 77 --go"
    assert_err_lacks "$1: the session is not called a chief-spawned worker" "chief-spawned worker"
    assert_audit_has "$1: audited as a policy refusal" "REFUSED reason=policy-refused phase=himmel-go"
    assert_audit_lacks "$1: no merge intent recorded" "MERGING"
    no_merge_call "$1: no merge call"
}
HANDOVER_DIR="$HG_ROOT" MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP=himmel_clone_setup STUB_SHA="$GO_SHA" \
    run_mog 17 "M1: the himmel checkout, no worker, no GO → exit 17"
hg_stopped "M1"
MOG_CWD="$HG_PLAIN" HANDOVER_DIR="$HG_ROOT" MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP=himmel_clone_setup STUB_SHA="$GO_SHA" \
    run_mog 17 "M1b: run from another checkout, the PR is of the himmel anchor's own repository → exit 17"
hg_stopped "M1b"
go_write "$HG_ROOT" 77 "$GO_SHA" || fail "M2: go.sh wrote no GO"
HANDOVER_DIR="$HG_ROOT" MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP=himmel_clone_setup STUB_SHA="$GO_SHA" \
    run_mog 17 "M1c: a GO file is there, but the merge does not name it → exit 17"
hg_stopped "M1c"
HANDOVER_DIR="$HG_ROOT" MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP=himmel_clone_setup STUB_SHA="$GO_SHA" \
    run_mog 0 "M2: the himmel checkout with a valid GO → merged" -- --go "$HG_ROOT/.locks/go/77.$GO_SHA"
assert_merge_has "M2: merge pins the certified head" "--match-head-commit $GO_SHA"
: > "$SOLO_GLOBAL_CFG"
GIT_CONFIG_GLOBAL="$SOLO_GLOBAL_CFG" MOG_CWD="$HG_PLAIN" HANDOVER_DIR="$HG_ROOT" MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP=himmel_clone_noorigin_setup STUB_SHA="$GO_SHA" \
    run_mog 17 "M3: the anchor's origin cannot be read → exit 17"
hg_stopped "M3"
MOG_CWD="$HG_PLAIN" HANDOVER_DIR="$HG_ROOT" MOG_ANCHOR_GIT=1 MOG_ANCHOR_URL="$SOLO_HIMMEL_URL" MOG_ANCHOR_SETUP=himmel_clone_setup STUB_SHA="hg4" \
    run_mog 0 "M4: a PR of another repository, no worker, no GO → merged as before"
assert_merge_has "M4: merge pins the certified head" "--match-head-commit hg4"
rm -rf "$HG_PLAIN" "$HG_ROOT" "$SOLO_ADOPTED" "$SOLO_HANDOVER" "$SOLO_GLOBAL_CFG"

cr_comment_count() { grep -c '^pr comment ' "$LAST_GH_LOG" 2>/dev/null || true; }
CR9697_LEDGER=$(mktemp "${TMPDIR:-/tmp}/mog-9697-ledger.XXXXXX") || { echo "FAIL: mktemp failed" >&2; exit 1; }

: > "$CR9697_LEDGER"
CR_TRIGGER_LEDGER_PATH="$CR9697_LEDGER" CR_TRIGGER_REPOS="owner/repo" CR_TRIGGER_SUPPRESS="" STUB_SHA="cr9697a" \
    run_mog 0 "9697-a: a head with no ledger row → merged"
if [ "$(cr_comment_count)" = "1" ]; then pass; else fail "9697-a: expected exactly one pr comment, got $(cr_comment_count)"; fi
assert_gh_has "9697-a: the one post is the CodeRabbit trigger on the PR" "pr comment 77 --repo owner/repo --body @coderabbitai review"
assert_merge_has "9697-a: the merge still runs at the certified head" "--match-head-commit cr9697a"
if grep -qxF "owner/repo 77 cr9697a" "$CR9697_LEDGER"; then pass; else fail "9697-a: the head was not recorded in the ledger"; fi

printf 'owner/repo 77 cr9697b\n' > "$CR9697_LEDGER"
CR_TRIGGER_LEDGER_PATH="$CR9697_LEDGER" CR_TRIGGER_REPOS="owner/repo" CR_TRIGGER_SUPPRESS="" STUB_SHA="cr9697b" \
    run_mog 0 "9697-b: a head already in the ledger → merged"
assert_gh_lacks "9697-b: no second trigger" "pr comment"
assert_merge_has "9697-b: merged" "--match-head-commit cr9697b"

: > "$CR9697_LEDGER"
CR_TRIGGER_LEDGER_PATH="$CR9697_LEDGER" CR_TRIGGER_REPOS="" CR_TRIGGER_SUPPRESS="" STUB_SHA="cr9697c" \
    run_mog 0 "9697-c: an unarmed repo → merged"
assert_gh_lacks "9697-c: no trigger on an unarmed repo" "pr comment"
CR_TRIGGER_LEDGER_PATH="$CR9697_LEDGER" CR_TRIGGER_REPOS="someone/else" CR_TRIGGER_SUPPRESS="" STUB_SHA="cr9697c2" \
    run_mog 0 "9697-c2: a foreign repo → merged"
assert_gh_lacks "9697-c2: no trigger on a foreign repo" "pr comment"

: > "$CR9697_LEDGER"
CR_TRIGGER_LEDGER_PATH="$CR9697_LEDGER" CR_TRIGGER_REPOS="owner/repo" CR_TRIGGER_SUPPRESS="" STUB_PR_COMMENT_FAIL=1 STUB_SHA="cr9697d" \
    run_mog 0 "9697-d: a failed trigger post → merged"
assert_gh_has "9697-d: the post was attempted" "pr comment 77"
assert_merge_has "9697-d: merged anyway" "--match-head-commit cr9697d"
if [ -s "$CR9697_LEDGER" ]; then fail "9697-d: a failed post was recorded in the ledger"; else pass; fi

: > "$CR9697_LEDGER"
CR_TRIGGER_LEDGER_PATH="$CR9697_LEDGER" CR_TRIGGER_REPOS="owner/repo" CR_TRIGGER_SUPPRESS="" STUB_SHA="cr9697e" \
    run_mog 0 "9697-e: a dry run" -- --dry-run
assert_gh_lacks "9697-e: a dry run posts no trigger" "pr comment"
rm -f "$CR9697_LEDGER"

bk_title="feat(jira): [ACME-374] reconciler"
bk_out_line="OUTSIDE ACME-374 v1.1.4 current=v1.1.3 open=5"
bk_root="$(mktemp -d "${TMPDIR:-/tmp}/mog-bk.XXXXXX")" || { echo "FAIL: mktemp -d" >&2; exit 1; }
bk_arm() { mkdir -p "$bk_root/consoles"; : > "$bk_root/consoles/chief.md"; }
bk_inbox_lines() { grep -c . "$bk_root/consoles/chief.md" 2>/dev/null || true; }
assert_bk_rows() {
    local n; n=$(grep -c '"event":"bucket-leak"' "$LAST_TMP/ts/status-events.jsonl" 2>/dev/null || true)
    if [ "${n:-0}" = "$2" ]; then pass; else fail "$1 (bucket-leak rows: ${n:-0}, want $2; rows: $(cat "$LAST_TMP/ts/status-events.jsonl" 2>/dev/null))"; fi
}
assert_bk_inbox() {
    local n; n=$(bk_inbox_lines)
    if [ "${n:-0}" = "$2" ]; then pass; else fail "$1 (inbox lines: ${n:-0}, want $2: $(cat "$bk_root/consoles/chief.md" 2>/dev/null))"; fi
}

bk_arm
MERGE_WATCH_ALERT_BRIDGE_ROOT="$bk_root" HIMMEL_CONSOLE_NAME=chief STUB_JIRA_BUILD=1 STUB_BUCKET_VERDICT="$bk_out_line" STUB_PR_TITLE="$bk_title" \
    run_mog 0 "9001-a: an OUTSIDE merge is not stopped"
assert_audit_has "9001-a: the audit line carries bucket=OUTSIDE" " bucket=OUTSIDE"
assert_err_has "9001-a: the stderr line names version, current and open count" "merge-on-green: LEAK ACME-374 merged outside the bucket: in v1.1.4, current v1.1.3, 5 open (PR #77). Not stopped."
assert_bk_rows "9001-a: one bucket-leak row" 1
assert_status_row "9001-a: the row names key, pr, head and verdict" '.event == "bucket-leak" and .key == "ACME-374" and .pr == "77" and .head == "abc123def456" and .verdict == "OUTSIDE"'
assert_bk_inbox "9001-a: one line in the chief inbox" 1
if grep -qF 'Bucket leak, not stopped: PR #77 merged. feat(jira): [ACME-374] reconciler. It sits in v1.1.4; current is v1.1.3, 5 open.' "$bk_root/consoles/chief.md"; then pass
else fail "9001-a: the inbox line holds the title, version, current and open count ($(cat "$bk_root/consoles/chief.md"))"; fi
if [ "$(alert_lines)" = "0" ]; then pass; else fail "9001-a: the operator alert sink saw an alert ($(cat "$LAST_ALERT_LOG"))"; fi # read-sink-ok: the suite's own alert-log fixture file

bk_arm
MERGE_WATCH_ALERT_BRIDGE_ROOT="$bk_root" HIMMEL_CONSOLE_NAME=chief STUB_JIRA_BUILD=1 STUB_BUCKET_VERDICT="OUTSIDE ACME-374 none current=v1.1.3 open=2" STUB_PR_TITLE="$bk_title" \
    run_mog 0 "9001-a2: an OUTSIDE merge of a ticket with no version"
assert_err_has "9001-a2: the stderr line says none" "merged outside the bucket: in none, current v1.1.3, 2 open (PR #77). Not stopped."
if grep -qF 'It sits in no version; current is v1.1.3, 2 open.' "$bk_root/consoles/chief.md"; then pass
else fail "9001-a2: the inbox line says no version ($(cat "$bk_root/consoles/chief.md"))"; fi

rm -f "$bk_root/consoles/chief.md"
MERGE_WATCH_ALERT_BRIDGE_ROOT="$bk_root" HIMMEL_CONSOLE_NAME=chief STUB_JIRA_BUILD=1 STUB_BUCKET_VERDICT="$bk_out_line" STUB_PR_TITLE="$bk_title" \
    run_mog 0 "9001-b: OUTSIDE with no armed inbox"
assert_audit_has "9001-b: the field is still written" " bucket=OUTSIDE"
assert_bk_rows "9001-b: the row is still written" 1
if [ -e "$bk_root/consoles/chief.md" ]; then fail "9001-b: the route created the inbox it found absent"; else pass; fi
bk_arm
MERGE_WATCH_ALERT_BRIDGE_ROOT="$bk_root" STUB_JIRA_BUILD=1 STUB_BUCKET_VERDICT="$bk_out_line" STUB_PR_TITLE="$bk_title" \
    run_mog 0 "9001-b2: OUTSIDE with HIMMEL_CONSOLE_NAME unset"
assert_audit_has "9001-b2: the field is still written" " bucket=OUTSIDE"
assert_bk_rows "9001-b2: the row is still written" 1
assert_bk_inbox "9001-b2: no chief name, no inbox line" 0

bk_arm
MERGE_WATCH_ALERT_BRIDGE_ROOT="$bk_root" HIMMEL_CONSOLE_NAME=chief STUB_JIRA_BUILD=1 STUB_BUCKET_VERDICT="DONE ACME-374" STUB_PR_TITLE="$bk_title" \
    run_mog 0 "9001-c: a merge on a ticket already Done is not stopped"
assert_audit_has "9001-c: the audit line carries bucket=DONE" " bucket=DONE"
assert_err_has "9001-c: the stderr line says Done" "merge-on-green: LEAK ACME-374 merged on a ticket already Done (PR #77). Not stopped."
assert_bk_rows "9001-c: one row" 1
assert_status_row "9001-c: the row's verdict is DONE" '.event == "bucket-leak" and .verdict == "DONE"'
assert_bk_inbox "9001-c: one inbox line" 1
if grep -qF 'Bucket leak, not stopped: PR #77 merged on a ticket already Done. feat(jira): [ACME-374] reconciler.' "$bk_root/consoles/chief.md"; then pass
else fail "9001-c: the inbox line says Done ($(cat "$bk_root/consoles/chief.md"))"; fi

for bk_v in "IN ACME-374 current=v1.1.3 via=mirror" "NONE ACME-374 /mirror" "APPROVED ACME-374 decision=1 record=O-v1.1.3-0001"; do
    bk_f=${bk_v%% *}
    bk_arm
    MERGE_WATCH_ALERT_BRIDGE_ROOT="$bk_root" HIMMEL_CONSOLE_NAME=chief STUB_JIRA_BUILD=1 STUB_BUCKET_VERDICT="$bk_v" STUB_PR_TITLE="$bk_title" \
        run_mog 0 "9001-d: $bk_f"
    assert_audit_has "9001-d: $bk_f is on the audit line" " bucket=$bk_f"
    assert_err_lacks "9001-d: $bk_f prints no LEAK" "LEAK"
    assert_bk_rows "9001-d: $bk_f writes no row" 0
    assert_bk_inbox "9001-d: $bk_f sends no inbox line" 0
done

bk_n=0
for bk_case in "FAILED|FAILED ACME-374 no readable mirror at /m|" "rc1||1" "silent||"; do
    bk_n=$((bk_n + 1))
    bk_v=${bk_case#*|}; bk_rc=${bk_v#*|}; bk_v=${bk_v%%|*}
    bk_arm
    MERGE_WATCH_ALERT_BRIDGE_ROOT="$bk_root" HIMMEL_CONSOLE_NAME=chief STUB_JIRA_BUILD=1 STUB_BUCKET_VERDICT="$bk_v" STUB_BUCKET_RC="$bk_rc" STUB_PR_TITLE="$bk_title" \
        run_mog 0 "9001-e$bk_n: ${bk_case%%|*} reads unread"
    assert_audit_has "9001-e$bk_n: the field is unread" " bucket=unread"
    assert_err_has "9001-e$bk_n: stderr names the merge as not checked" "not checked against the bucket"
    assert_bk_rows "9001-e$bk_n: one row" 1
    assert_status_row "9001-e$bk_n: the row's verdict is unread" '.event == "bucket-leak" and .verdict == "unread"'
    assert_bk_inbox "9001-e$bk_n: no inbox line" 0
done

if command -v timeout >/dev/null 2>&1 || command -v gtimeout >/dev/null 2>&1; then
    bk_arm
    bk_t0=$SECONDS
    MERGE_BUCKET_TIMEOUT_SECS=1 STUB_BUCKET_SLEEP=20 STUB_BUCKET_VERDICT="$bk_out_line" MERGE_WATCH_ALERT_BRIDGE_ROOT="$bk_root" HIMMEL_CONSOLE_NAME=chief STUB_JIRA_BUILD=1 STUB_PR_TITLE="$bk_title" \
        run_mog 0 "9001-f: a hung bucket-check" -- --jira-transition
    if [ $((SECONDS - bk_t0)) -lt 15 ]; then pass; else fail "9001-f: the merge waited $((SECONDS - bk_t0))s on a hung bucket-check"; fi
    assert_audit_has "9001-f: the field is unread" " bucket=unread"
    assert_bk_rows "9001-f: one unread row" 1
    assert_jira_log_has "9001-f: the close still ran after the timeout" "transition ACME-374 Done"
    assert_bk_inbox "9001-f: no inbox line" 0
    bk_arm
    MERGE_BUCKET_TIMEOUT_SECS=1 STUB_BUCKET_SLEEP_AFTER=20 STUB_BUCKET_VERDICT="$bk_out_line" MERGE_WATCH_ALERT_BRIDGE_ROOT="$bk_root" HIMMEL_CONSOLE_NAME=chief STUB_JIRA_BUILD=1 STUB_PR_TITLE="$bk_title" \
        run_mog 0 "9001-f2: a bucket-check killed after it printed"
    assert_audit_has "9001-f2: an answer printed before the kill is not trusted" " bucket=unread"
    assert_bk_inbox "9001-f2: no inbox line" 0
else
    echo "SKIP 9001-f: this host has neither timeout nor gtimeout, so the bucket-check bound cannot be exercised"
fi

bk_probe="$(mktemp -d "${TMPDIR:-/tmp}/mog-bk-probe.XXXXXX")" || { echo "FAIL: mktemp -d" >&2; exit 1; }
cp "$SCRIPT_DIR/../lib/ticket-status.sh" "$bk_probe/ticket-status.sh"
printf '\nunset -f status_event\n' >> "$bk_probe/ticket-status.sh"
cp "$SCRIPT_DIR/../lib/merge-block-alert.sh" "$bk_probe/merge-block-alert.sh"
printf '\nunset -f _mba_route_chief\n' >> "$bk_probe/merge-block-alert.sh"
bk_arm
TS_LIB_SRC="$bk_probe/ticket-status.sh" MERGE_WATCH_ALERT_BRIDGE_ROOT="$bk_root" HIMMEL_CONSOLE_NAME=chief STUB_JIRA_BUILD=1 STUB_BUCKET_VERDICT="$bk_out_line" STUB_PR_TITLE="$bk_title" \
    run_mog 0 "9001-g1: no status_event loaded"
assert_audit_has "9001-g1: the field is still written" " bucket=OUTSIDE"
assert_bk_inbox "9001-g1: the inbox line still goes" 1
bk_arm
MBA_LIB_SRC="$bk_probe/merge-block-alert.sh" MERGE_WATCH_ALERT_BRIDGE_ROOT="$bk_root" HIMMEL_CONSOLE_NAME=chief STUB_JIRA_BUILD=1 STUB_BUCKET_VERDICT="$bk_out_line" STUB_PR_TITLE="$bk_title" \
    run_mog 0 "9001-g2: no _mba_route_chief loaded"
assert_audit_has "9001-g2: the field is still written" " bucket=OUTSIDE"
assert_bk_rows "9001-g2: the row is still written" 1
assert_bk_inbox "9001-g2: no inbox line" 0
rm -rf "$bk_probe"

STUB_JIRA_BUILD=1 STUB_BUCKET_VERDICT="$bk_out_line" STUB_PR_TITLE="chore: tidy things up ACME-99" \
    run_mog 0 "9001-h: a title with no bracketed key"
assert_audit_has "9001-h: the field is not-asked" " bucket=not-asked"
assert_jira_log_lacks "9001-h: no bucket-check call" "bucket-check"
mkdir -p "$bk_root/nocli" && git init -q "$bk_root/nocli"
MOG_CWD="$bk_root/nocli" STUB_BUCKET_VERDICT="$bk_out_line" STUB_PR_TITLE="$bk_title" run_mog 0 "9001-i: no built Jira CLI"
assert_audit_has "9001-i: the field is not-asked" " bucket=not-asked"
assert_audit_has "9001-i: the Jira step skipped for the missing build" "skip=no-jira-cli-build"

STUB_JIRA_BUILD=1 STUB_JIRA_TRANSITION_STAMPS=v1.1.3 STUB_BUCKET_VERDICT="OUTSIDE ACME-374 none current=v1.1.3 open=1" STUB_PR_TITLE="$bk_title" \
    run_mog 0 "9001-j: bucket-check comes before the close" -- --jira-transition
assert_audit_has "9001-j: a versionless ticket reads OUTSIDE" " bucket=OUTSIDE"
bk_check_ln=$(grep -n 'release bucket-check' "$LAST_JIRA_LOG" | head -1 | cut -d: -f1)
bk_close_ln=$(grep -n 'dist/index.js transition ' "$LAST_JIRA_LOG" | head -1 | cut -d: -f1)
if [ -n "$bk_check_ln" ] && [ -n "$bk_close_ln" ] && [ "$bk_check_ln" -lt "$bk_close_ln" ]; then pass
else fail "9001-j: bucket-check (line '${bk_check_ln:-none}') comes before the transition (line '${bk_close_ln:-none}')"; fi

STUB_JIRA_BUILD=1 STUB_BUCKET_VERDICT="$bk_out_line" STUB_MERGE_POLICY_REFUSED=1 STUB_PR_TITLE="$bk_title" run_mog 18 "9001-k1: GitHub refused the merge"
assert_jira_log_lacks "9001-k1: no bucket-check on a refused merge" "bucket-check"
assert_audit_lacks "9001-k1: no bucket field on a refused merge" " bucket="
STUB_JIRA_BUILD=1 STUB_BUCKET_VERDICT="$bk_out_line" STUB_PR_TITLE="[ACME-1] fix the thing" run_mog 20 "9001-k2: the title gate refused"
assert_jira_log_lacks "9001-k2: no bucket-check on a title refusal" "bucket-check"
assert_audit_lacks "9001-k2: no bucket field on a title refusal" " bucket="

STUB_JIRA_BUILD=1 STUB_BUCKET_VERDICT="$bk_out_line" STUB_MERGE_FAIL=1 STUB_POST_STATE=MERGED STUB_PR_TITLE="$bk_title" run_mog 0 "9001-l1: gh failed, then MERGED"
assert_audit_has "9001-l1: that path carries the field" " bucket=OUTSIDE"
assert_audit_has "9001-l1: it is the gh-exit path" "gh-exit="
STUB_JIRA_BUILD=1 STUB_BUCKET_VERDICT="IN ACME-374 current=v1.1.3 via=mirror" STUB_PR_TITLE="$bk_title" run_mog 0 "9001-l2: the normal path"
assert_audit_has "9001-l2: the normal path carries the field" " bucket=IN"
assert_audit_lacks "9001-l2: it is not the gh-exit path" "gh-exit="

STUB_JIRA_BUILD=1 STUB_BUCKET_VERDICT="IN ACME-374 current=v1.1.3 via=mirror" STUB_PR_TITLE="$bk_title" run_mog 0 "9001-m: the mirror is read from the key's project"
assert_jira_log_has "9001-m: the mirror is the key's project" "release bucket-check --mirror $HOME/.himmel/state/jira-mirror/ACME ACME-374"
bk_farm=$(mktemp -d "${TMPDIR:-/tmp}/mog-bk-nt.XXXXXX") || bk_farm=""
if [ -z "$bk_farm" ] || [ ! -d "$bk_farm" ]; then
    fail "9001-n: setup: no scratch dir for the no-timeout PATH"
else
    IFS=: read -r -a bk_path <<< "$PATH"
    for bk_d in "${bk_path[@]}"; do
        case "$bk_d" in /*) [ -d "$bk_d" ] && { ln -s "$bk_d"/* "$bk_farm"/ 2>/dev/null || true; } ;; esac
    done
    rm -f "$bk_farm/timeout" "$bk_farm/gtimeout"
    MOG_PATH_BASE="$bk_farm" STUB_JIRA_BUILD=1 STUB_BUCKET_VERDICT="$bk_out_line" STUB_PR_TITLE="$bk_title" \
        run_mog 0 "9001-n: no timeout binary, the bucket-check is not run"
    assert_audit_has "9001-n: the field is unread" " bucket=unread"
    assert_jira_log_lacks "9001-n: no bucket-check call was made" "bucket-check"
    assert_err_has "9001-n: the WARN names the missing binary" "no timeout or gtimeout binary is on PATH"
    assert_bk_rows "9001-n: one unread row" 1
    rm -rf "$bk_farm"
fi
rm -rf "$bk_root"

S5_STUB="$SCRIPT_DIR/chief-kit/fixtures/gh-two-token-stub.sh"
S5_TOKEN=ghp_READTOKEN0123456789
S5_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/mog-s5.XXXXXX") || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
mkdir -p "$S5_ROOT/full" "$S5_ROOT/empty" "$S5_ROOT/cfg"
printf 'himmel_github_token_vm2=%s\n' "$S5_TOKEN" > "$S5_ROOT/full/.env"
: > "$S5_ROOT/empty/.env"
unset GH_TOKEN GITHUB_TOKEN himmel_github_token_vm2 CREDENTIALS_DIRECTORY
export HIMMEL_SECRETS_KEYRING=off HIMMEL_CONFIG_DIR="$S5_ROOT/cfg"
s5_setup() {
    local t="$1"
    cp "$SCRIPT_DIR/../lib/gh-read.sh" "$SCRIPT_DIR/../lib/timeout-bin.sh" "$SCRIPT_DIR/../lib/load-dotenv.sh" "$SCRIPT_DIR/../lib/gh-quota.sh" "$t/scripts/lib/" || return 1
    mv "$t/bin/gh" "$t/bin/gh.real" || return 1
    cat > "$t/bin/gh.mid" <<'MID'
#!/usr/bin/env bash
if [ -n "${GH_TOKEN:-}" ] && [ "${S5_NOBYPASS:-0}" = 1 ]; then
    case "$*" in
        *"/rulesets/"*)
            echo "$*" >> "$GH_LOG"
            jqexpr=""
            while [ $# -gt 0 ]; do [ "$1" = --jq ] && jqexpr="${2:-}"; shift; done
            printf '{"enforcement":"active"}' | jq -r "$jqexpr"
            exit 0 ;;
    esac
fi
exec "$(dirname "$0")/gh.real" "$@"
MID
    printf '#!/usr/bin/env bash\nexport GHLOG="%s/tt.log" GH_STUB_DELEGATE="%s/bin/gh.mid"\nexec "%s" "$@"\n' "$t" "$t" "$S5_STUB" > "$t/bin/gh"
    chmod +x "$t/bin/gh" "$t/bin/gh.mid"
}
s5_mog() {
    GH_READ_ENV_ROOT="${S5_SEL:-$S5_ROOT/full}" GH_STUB_READ_TOKEN="$S5_TOKEN" MOG_ANCHOR_SETUP=s5_setup \
        STUB_NWO="${STUB_NWO:-acme/private-repo}" STUB_CWD_NWO="${STUB_CWD_NWO:-acme/private-repo}" STUB_PRIVATE="${STUB_PRIVATE:-true}" \
        STUB_SHA="${STUB_SHA:-s5ok01}" run_mog "$@"
}
s5n() { if [ -f "$LAST_TMP/tt.log" ]; then grep -c -E -- "$1" "$LAST_TMP/tt.log"; else echo 0; fi; }
s5_is() {
    local got; got=$(s5n "$2")
    if [ "$got" = "$3" ]; then pass; else fail "$1 (tok log: $3 expected, $got seen for /$2/)"; fi
}
s5_some() {
    local got; got=$(s5n "$2")
    if [ "$got" -ge 1 ]; then pass; else fail "$1 (tok log: /$2/ never seen)"; fi
}

S5_SEL="$S5_ROOT/full" GH_STUB_MAINFAIL=rate GH_STUB_MAINFAIL_BUCKET=core s5_mog 0 "8691-a: main's REST core spent, private repo: merged"
assert_merge_has "8691-a: the merge pins the certified sha" "--match-head-commit s5ok01"
s5_some "8691-a: the main-branch run list logs tok=read" '^tok=read argv=run list --repo acme/private-repo --branch main --workflow CI'
s5_some "8691-a: the PR file listing logs tok=read" '^tok=read argv=api repos/acme/private-repo/pulls/77/files'
s5_some "8691-a: the trust check's list read logs tok=read" '^tok=read argv=api repos/acme/private-repo/contents/scripts/ci/ci-trust-paths.txt'
s5_some "8691-a: the repo read logs tok=read" '^tok=read argv=repo view acme/private-repo --json isPrivate,defaultBranchRef'
s5_some "8691-a: the title read logs tok=read" '^tok=read argv=pr view 77 --repo acme/private-repo --json title,author'
s5_some "8691-a: the policy read (mergeStateStatus) logs tok=main" '^tok=main argv=pr view 77 --repo acme/private-repo --json mergeStateStatus,reviewDecision'
s5_some "8691-a: pr merge logs tok=main" '^tok=main argv=pr merge 77 --repo acme/private-repo --squash --match-head-commit s5ok01'
s5_is "8691-a: no policy read and no write rides the read token" '^tok=read argv=(pr merge|workflow run|.*mergeStateStatus)' 0
s5_is "8691-a: the token is never in a log line" "$S5_TOKEN" 0

S5_SEL="$S5_ROOT/full" STUB_NWO=yotamleo-org/Himmel STUB_CWD_NWO=yotamleo-org/Himmel STUB_PRIVATE=false \
    GH_STUB_MAINFAIL=rate GH_STUB_MAINFAIL_BUCKET=core s5_mog 12 "8691-b: main's REST core spent, public origin: refused at the protection read"
assert_err_has "8691-b: the refusal says the repo is not confirmed PRIVATE" "not confirmed PRIVATE"
assert_audit_has "8691-b: the audit line carries the unreadable protection" "protection=classic:unreadable"
s5_some "8691-b: the repo read before the gate logs tok=read" '^tok=read argv=repo view yotamleo-org/Himmel --json isPrivate,defaultBranchRef'
s5_some "8691-b: the classic protection read logs tok=main" '^tok=main argv=api repos/yotamleo-org/Himmel/branches/main/protection'
s5_is "8691-b: no protection, rules or ruleset read rides the read token" '^tok=read argv=api repos/.*(protection|/rules/|/rulesets/)' 0
s5_is "8691-b: nothing merged" '^tok=[a-z]+ argv=pr merge' 0

S5_RULES='[{"type":"required_status_checks","ruleset_id":7,"parameters":{"required_status_checks":[{"context":"ci"}]}}]'
S5_RULESET='{"enforcement":"active","bypass_actors":[]}'
S5_SEL="$S5_ROOT/full" S5_NOBYPASS=1 STUB_NWO=yotamleo-org/Himmel STUB_CWD_NWO=yotamleo-org/Himmel STUB_PRIVATE=false STUB_SHA=s5rs01 \
    STUB_PROTECTION_FAIL=1 STUB_RULES_JSON="$S5_RULES" STUB_RULESET_JSON="$S5_RULESET" s5_mog 0 "8691-c: ruleset bypass_actors absent under the read token: merged"
assert_audit_has "8691-c: the gate passed on the ruleset source" "source=ruleset"
s5_some "8691-c: the ruleset read logs tok=main" '^tok=main argv=api repos/yotamleo-org/Himmel/rulesets/7'
s5_is "8691-c: the effective rules read logs tok=main" '^tok=read argv=api repos/yotamleo-org/Himmel/rules/branches' 0
s5_is "8691-c: no ruleset read rides the read token" '^tok=read argv=api repos/yotamleo-org/Himmel/rulesets/' 0
s5_mutant="$S5_ROOT/mog-ruleset-on-read.sh"
# shellcheck disable=SC2016  # the sed pattern is literal script text
sed 's|rs=\$("\$GH" api "repos/\$nwo/rulesets/\$id"|rs=$("${GH_READ_BIN:-gh}" api "repos/$nwo/rulesets/$id"|' "$MOG" > "$s5_mutant"
if cmp -s "$MOG" "$s5_mutant"; then fail "8691-c control: the sed did not change the ruleset line"; fi
S5_SEL="$S5_ROOT/full" S5_NOBYPASS=1 STUB_NWO=yotamleo-org/Himmel STUB_CWD_NWO=yotamleo-org/Himmel STUB_PRIVATE=false STUB_SHA=s5rs01 \
    STUB_PROTECTION_FAIL=1 STUB_RULES_JSON="$S5_RULES" STUB_RULESET_JSON="$S5_RULESET" MOG_SRC="$s5_mutant" \
    s5_mog 12 "8691-c control: a ruleset read on the read token is refused (bypass_actors=-1)"

S5_SEL="$S5_ROOT/empty" s5_mog 0 "8691-d: no read token: merged"
assert_merge_has "8691-d: the merge pins the certified sha" "--match-head-commit s5ok01"
s5_is "8691-d: no call logs tok=read" '^tok=read ' 0
s5_some "8691-d: the reads log tok=main" '^tok=main argv=run list --repo acme/private-repo'

S5_SEL="$S5_ROOT/full" GH_STUB_READFAIL=rate GH_STUB_MAINFAIL=rate GH_STUB_MAINFAIL_BUCKET=core s5_mog 21 "8691-e: both tokens refused: the trust-path gate refuses"
assert_err_has "8691-e: the refusal names the trust list read" "cannot read scripts/ci/ci-trust-paths.txt"
s5_some "8691-e: the read token was tried first" '^tok=read argv=api repos/acme/private-repo/contents/scripts/ci/ci-trust-paths.txt'
s5_some "8691-e: the retry rode the main token" '^tok=main argv=api repos/acme/private-repo/contents/scripts/ci/ci-trust-paths.txt'
s5_is "8691-e: nothing merged" '^tok=[a-z]+ argv=pr merge' 0

printf 'touch "%s/dotenv-marker"\n' "$S5_ROOT" > "$S5_ROOT/evil-load-dotenv.sh"
rm -f "$S5_ROOT/dotenv-marker"
S5_SEL="$S5_ROOT/full" _GHR_LOAD_DOTENV="$S5_ROOT/evil-load-dotenv.sh" s5_mog 0 "8691-f: _GHR_LOAD_DOTENV set: merged"
if [ -e "$S5_ROOT/dotenv-marker" ]; then fail "8691-f: the named file was sourced"; else pass; fi
s5_some "8691-f: the helper ran (a read logs tok=read)" '^tok=read argv=run list'

echo
echo "merge-on-green: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
