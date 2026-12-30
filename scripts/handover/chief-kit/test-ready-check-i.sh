#!/usr/bin/env bash
# Promise: ready-check.sh refuses a bad call, a stale head or anchor, a red or pending check, an open thread and a PR with no review record.
# shellcheck disable=SC2059  # the key prefix is spliced into printf format strings on purpose
# shellcheck disable=SC2015,SC2030,SC2031,SC2034,SC2153,SC2154
KP=HIMMEL
kp=$(printf '%s' "$KP" | tr '[:upper:]' '[:lower:]')
set -uo pipefail

check_snapshot() (
# shellcheck source=tests/testlib-ready-check.sh
. "$(cd "$(dirname "$0")" && pwd)/tests/testlib-ready-check.sh"

for args in "" "77" "77 $SHA extra" "x1 $SHA" "077 $SHA" "77 ${SHA%?}" "77 ${SHA}0" \
            "77 0123456789ABCDEF0123456789abcdef01234567" "77 g123456789abcdef0123456789abcdef01234567"; do
  rc=0
  # shellcheck disable=SC2086  # word-splitting the args string IS the point
  bash "$SCRIPT" $args >/dev/null 2>&1 || rc=$?
  check "usage: [$args] -> exit 2" "$rc" "2"
done

for args in "" "77 ${SHA%?}"; do
  # shellcheck disable=SC2086  # word-splitting the args string IS the point
  uout="$(bash "$SCRIPT" $args 2>&1)" || true
  contains "usage [$args]: says it runs from any directory" "$uout" "from any directory"
  contains "usage [$args]: quotes the real primary checkout's script path, no cd" "$uout" "from any directory: bash '$test_primary/scripts/handover/chief-kit/ready-check.sh' <pr-number> <full-40-hex-head-sha>"
done

reset_stubs
: > "$GH_LOG"
rc=0; out="$(run)" || rc=$?
gql_calls=$(grep -Ec '^(repo view|pr view|api graphql)' "$GH_LOG")
check "green: at most two GraphQL calls" "$((gql_calls <= 2))" "1"
check "green: exit 0" "$rc" "0"
contains "green: overall verdict" "$out" "READY-CHECK PASS"
contains "green: check 1 passes" "$out" "[PASS] 1."
contains "green: check 2 passes" "$out" "[PASS] 2."
contains "green: check 3 passes" "$out" "[PASS] 3."
contains "green: check 4 passes" "$out" "[PASS] 4."
contains "green: check 5 passes" "$out" "[PASS] 5."
contains "green: check 6 passes" "$out" "[PASS] 6."
contains "green: names the diff read as the chief's job" "$out" "stays the chief's own judgement"
check "13869 green: one reading of the file list" "$(grep -c '^api --paginate repos/[^ ]*/pulls/77/files ' "$GH_LOG")" "1"

reset_stubs
STUB_HEAD_AFTER=deadbeefdeadbeefdeadbeefdeadbeefdeadbeef
: > "$GH_LOG"
rc=0; out="$(run)" || rc=$?
check "13869 head moves during the reading: exit 1" "$rc" "1"
contains "13869 head moves during the reading: the files count as unread" "$out" "[FAIL] 5. cannot read PR files"

reset_stubs
STUB_FILES_PARTIAL=1
rc=0; out="$(run)" || rc=$?
check "13869 the reading fails halfway: exit 1" "$rc" "1"
contains "13869 the reading fails halfway: the files count as unread" "$out" "[FAIL] 5. cannot read PR files"

reset_stubs
STUB_FILES="$GREEN_FILES"$'\nzz-last.md' STUB_FILES_SHORT=1
rc=0; out="$(run)" || rc=$?
check "13869 the listing comes back short: exit 1" "$rc" "1"
contains "13869 the listing comes back short: the files count as unread" "$out" "[FAIL] 5. cannot read PR files"

reset_stubs
STUB_SNAPSHOT_FAIL=1
rc=0; out="$(run)" || rc=$?
check "unreadable snapshot: exit 1" "$rc" "1"
for item in 1 2 3 5 6 7; do
    contains "unreadable snapshot: check $item fails" "$out" "[FAIL] $item."
done

reset_stubs
STUB_HEAD=deadbeefdeadbeefdeadbeefdeadbeefdeadbeef
rc=0; out="$(run)" || rc=$?
check "head-mismatch: exit 1" "$rc" "1"
contains "head-mismatch: check 1 fails" "$out" "[FAIL] 1."
contains "head-mismatch: overall verdict" "$out" "READY-CHECK FAIL"

reset_stubs
STUB_MSS=DIRTY
rc=0; out="$(run)" || rc=$?
check "dirty-merge: exit 1" "$rc" "1"
contains "dirty-merge: check 1 fails" "$out" "[FAIL] 1."

reset_stubs
STUB_MSS=BEHIND
rc=0; out="$(run)" || rc=$?
check "behind-main: exit 1 (verdict unchanged)" "$rc" "1"
contains "behind-main: check 1 still fails" "$out" "[FAIL] 1."
contains "behind-main: says merge origin/main into the branch" "$out" "git merge origin/main"
contains "behind-main: says to re-run at the new head" "$out" "re-run with the new head sha"
contains "behind-main: says nothing to do when CLEAN and the head matches" "$out" "nothing to do when mergeStateStatus is CLEAN and the head matches"

reset_stubs
STALE_ANCHOR="$tmp/tp-stale"
git clone -q "$TP_ANCHOR" "$STALE_ANCHOR"
git -C "$TP_ANCHOR" -c user.name=t -c user.email=t@t commit -q --allow-empty -m "newer"
STUB_FILES="scripts/handover/chief-kit/ready-check.sh"
rc=0; out="$(READY_CHECK_ANCHOR="$STALE_ANCHOR" run)" || rc=$?
check "stale-anchor: exit 1" "$rc" "1"
contains "stale-anchor: check 12 refuses" "$out" "[FAIL] 12."
contains "stale-anchor: names the cause" "$out" "behind origin"
contains "stale-anchor: says to pull the primary checkout" "$out" "pull the primary checkout"
notcontains "stale-anchor: never sends the worker out of its worktree" "$out" "not from a worktree"
notcontains "stale-anchor: the refusal prints no TRUST-PATH line" "$out" "TRUST-PATH:"

WT_PRIM="$tmp/wt-prim"; WT_LINKED="$tmp/wt-linked"
git init -q --bare "$tmp/wt-origin.git"
git init -q "$WT_PRIM"
mkdir -p "$WT_PRIM/scripts/lib"
cp "$HERE/../../lib/go-gate.sh" "$WT_PRIM/scripts/lib/go-gate.sh"
git -C "$WT_PRIM" add -A
git -C "$WT_PRIM" -c user.name=t -c user.email=t@t commit -q -m init
git -C "$WT_PRIM" remote add origin "$tmp/wt-origin.git"
git -C "$WT_PRIM" push -q origin HEAD:refs/heads/main 2>/dev/null
git -C "$tmp/wt-origin.git" symbolic-ref HEAD refs/heads/main
git -C "$WT_PRIM" worktree add -q -b wt-branch "$WT_LINKED"
git -C "$WT_PRIM" -c user.name=t -c user.email=t@t commit -q --allow-empty -m "main moved"
git -C "$WT_PRIM" push -q origin HEAD:refs/heads/main 2>/dev/null
mkdir -p "$WT_LINKED/scripts/handover/chief-kit"
cp "$SCRIPT" "$WT_LINKED/scripts/handover/chief-kit/ready-check.sh"
rm -rf "$WT_LINKED/scripts/lib"
cp -R "$HERE/../../lib" "$WT_LINKED/scripts/lib"
wt_run() { READY_CHECK_ANCHOR="" RUN_CWD="$WT_LINKED" RUN_SCRIPT=scripts/handover/chief-kit/ready-check.sh run; }

reset_stubs
STUB_FILES="scripts/handover/chief-kit/ready-check.sh"
out="$(wt_run)" || true
contains "worktree-run: a trust-path hit passes check 12 against the current primary" "$out" "[PASS] 12. trust path: hit scripts/handover/chief-kit/ready-check.sh"
contains "worktree-run: a trust-path hit prints TRUST-PATH: yes" "$out" "TRUST-PATH: yes"
notcontains "worktree-run: check 12 does not refuse the worktree run" "$out" "[FAIL] 12."

reset_stubs
out="$(wt_run)" || true
contains "worktree-run control: a file off the list passes check 12" "$out" "[PASS] 12. trust path: none"
contains "worktree-run control: prints TRUST-PATH: no" "$out" "TRUST-PATH: no"

reset_stubs
STUB_FILES="scripts/handover/chief-kit/ready-check.sh"
wt_ahead=$(git -C "$WT_PRIM" -c user.name=t -c user.email=t@t commit-tree "HEAD^{tree}" -p HEAD -m "origin moved past the primary")
git -C "$WT_PRIM" push -q origin "$wt_ahead:refs/heads/main" 2>/dev/null
out="$(wt_run)" || true
contains "worktree-run stale primary: check 12 still refuses" "$out" "[FAIL] 12."
contains "worktree-run stale primary: names the primary as the stale anchor" "$out" "the anchor $(cd "$WT_PRIM" && pwd -P) is behind origin"
notcontains "worktree-run stale primary: the refusal prints no TRUST-PATH line" "$out" "TRUST-PATH:"

reset_stubs
rm -f "$WT_LINKED/scripts/lib/pr_user_summary.py"
rc=0; out="$(wt_run)" || rc=$?
check "24 missing helper: exit 1" "$rc" "1"
contains "24 missing helper: the item fails closed" "$out" "[FAIL] 24. user summary: cannot run the check"
notcontains "24 missing helper: the item does not pass" "$out" "[PASS] 24."

reset_stubs
STUB_ROLLUP='[{"name":"build","status":"COMPLETED","conclusion":"FAILURE"}]'
rc=0; out="$(run)" || rc=$?
check "red-check: exit 1" "$rc" "1"
contains "red-check: check 2 fails" "$out" "[FAIL] 2."
contains "red-check: names the offender" "$out" "build=COMPLETED/FAILURE"

reset_stubs
STUB_ROLLUP='[]'
rc=0; out="$(run)" || rc=$?
check "empty-rollup: exit 1" "$rc" "1"
contains "empty-rollup: check 2 fails" "$out" "[FAIL] 2. statusCheckRollup: no checks reported yet"

reset_stubs
STUB_ROLLUP='[{"name":"pr-title-lint","status":"COMPLETED","conclusion":"CANCELLED","startedAt":"2026-01-01T08:15:00Z","completedAt":"2026-01-01T08:19:58Z"},{"name":"pr-title-lint","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-01-01T08:24:00Z","completedAt":"2026-01-01T08:26:47Z"}]'
rc=0; out="$(run)" || rc=$?
check "superseded-cancelled: exit 0" "$rc" "0"
contains "superseded-cancelled: check 2 passes on the later SUCCESS run" "$out" "[PASS] 2."

reset_stubs
STUB_ROLLUP='[{"name":"pr-title-lint","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-01-01T08:10:00Z","completedAt":"2026-01-01T08:12:00Z"},{"name":"pr-title-lint","status":"COMPLETED","conclusion":"CANCELLED","startedAt":"2026-01-01T08:20:00Z","completedAt":"2026-01-01T08:22:00Z"}]'
rc=0; out="$(run)" || rc=$?
check "later-cancelled: exit 1" "$rc" "1"
contains "later-cancelled: check 2 fails on the later run" "$out" "[FAIL] 2."
contains "later-cancelled: names the latest run's detail" "$out" "pr-title-lint=COMPLETED/CANCELLED"

reset_stubs
STUB_ROLLUP='[{"name":"build","status":"COMPLETED","conclusion":"SUCCESS"},{"name":"lint","status":"COMPLETED","conclusion":"FAILURE"}]'
rc=0; out="$(run)" || rc=$?
check "two-names-one-failure: exit 1" "$rc" "1"
contains "two-names-one-failure: check 2 fails" "$out" "[FAIL] 2."
contains "two-names-one-failure: names only the failing check" "$out" "lint=COMPLETED/FAILURE"

CRB_OK='{"name":"build","status":"COMPLETED","conclusion":"SUCCESS"}'
CRB_PEND='{"context":"CodeRabbit","state":"PENDING"}'
CRB_PROG='{"context":"CodeRabbit","state":"IN_PROGRESS"}'
for crb_row in "PENDING:$CRB_PEND" "IN_PROGRESS:$CRB_PROG"; do
    crb_name="${crb_row%%:*}"; crb_json="${crb_row#*:}"
    reset_stubs
    STUB_MSS=UNSTABLE
    STUB_ROLLUP="[$CRB_OK,$crb_json]"
    rc=0; out="$(STUB_CR_STATE=pending STUB_CR_DESC='Review in progress' run)" || rc=$?
    contains "cr-$crb_name: item 1 passes" "$out" "[PASS] 1."
    contains "cr-$crb_name: item 2 passes" "$out" "[PASS] 2."
    contains "cr-$crb_name: a WARN names CodeRabbit" "$out" "[WARN] 2. CodeRabbit"
    notcontains "cr-$crb_name: no FAIL on item 1 or 2" "$out" "[FAIL] 2."
    reset_stubs
    STUB_MSS=UNSTABLE
    STUB_ROLLUP="[$CRB_OK,$crb_json]"
    rc=0; out="$(STUB_CR_STATUSES='[{"context":"CodeRabbit","state":"pending","description":"Review in progress","created_at":"2026-11-02T18:44:07Z","creator":{"id":1,"login":"someone","type":"User"}}]' run)" || rc=$?
    contains "cr-$crb_name spoof: item 2 still fails" "$out" "[FAIL] 2."
    contains "cr-$crb_name spoof: item 1 still fails" "$out" "[FAIL] 1."
    reset_stubs
    STUB_MSS=UNSTABLE
    STUB_ROLLUP="[$CRB_OK,$crb_json]"
    out="$(run)" || true
    contains "cr-$crb_name unreadable statuses: item 2 still fails" "$out" "[FAIL] 2."
    reset_stubs
    STUB_MSS=UNSTABLE
    STUB_ROLLUP="[$CRB_OK,{\"name\":\"lint\",\"status\":\"IN_PROGRESS\",\"conclusion\":null},$crb_json]"
    out="$(STUB_CR_STATE=pending STUB_CR_DESC='Review in progress' run)" || true
    contains "cr-$crb_name + other pending: item 2 fails" "$out" "[FAIL] 2."
    contains "cr-$crb_name + other pending: names the other check" "$out" "lint="
    contains "cr-$crb_name + other pending: item 1 fails" "$out" "[FAIL] 1."
done
reset_stubs
STUB_MSS=UNSTABLE
STUB_ROLLUP="[$CRB_OK,{\"name\":\"lint\",\"status\":\"IN_PROGRESS\",\"conclusion\":null}]"
out="$(run)" || true
contains "other-pending alone: item 2 fails" "$out" "[FAIL] 2."
contains "other-pending alone: item 1 fails" "$out" "[FAIL] 1."
reset_stubs
STUB_MSS=UNSTABLE
STUB_ROLLUP="[$CRB_OK,{\"context\":\"CodeRabbit\",\"state\":\"FAILURE\"}]"
out="$(STUB_CR_STATE=failure STUB_CR_DESC='Review failed' run)" || true
contains "cr FAILURE control: item 2 fails" "$out" "[FAIL] 2."
contains "cr FAILURE control: names CodeRabbit" "$out" "CodeRabbit=FAILURE"
reset_stubs
STUB_MSS=UNSTABLE
STUB_ROLLUP="[$CRB_PEND]"
out="$(STUB_CR_STATE=pending STUB_CR_DESC='Review in progress' run)" || true
contains "cr-only rollup: item 2 fails as no checks" "$out" "[FAIL] 2. statusCheckRollup: no checks reported yet"
reset_stubs
STUB_MSS=UNSTABLE
STUB_ROLLUP="[$CRB_OK,{\"context\":\"ci/other\",\"state\":\"PENDING\"},$CRB_PEND]"
out="$(STUB_CR_STATE=pending STUB_CR_DESC='Review in progress' run)" || true
contains "name guard: item 1 fails with a pending non-CodeRabbit context" "$out" "[FAIL] 1."
contains "name guard: item 2 fails" "$out" "[FAIL] 2."
contains "name guard: names ci/other" "$out" "ci/other=PENDING"
reset_stubs
STUB_MSS=UNSTABLE
STUB_ROLLUP="[$CRB_OK,$CRB_PEND]"
crb_t0=$SECONDS
out="$(STUB_CR_SLEEP=1 STUB_CR_STATE=pending STUB_CR_DESC='Review in progress' run)" || true
crb_dt=$((SECONDS - crb_t0))
contains "deadline: a stalled confirmation fails item 2 closed" "$out" "[FAIL] 2."
notcontains "deadline: a stalled confirmation prints no CodeRabbit WARN" "$out" "[WARN] 2. CodeRabbit"
check "deadline: both stalled status reads are cut at 20 s each, run took ${crb_dt}s, under 50" "$((crb_dt < 50))" "1"

[ "$fails" -eq 0 ]
)

check_reviews() (
# shellcheck source=tests/testlib-ready-check.sh
. "$(cd "$(dirname "$0")" && pwd)/tests/testlib-ready-check.sh"

SNYK_ERR='{"context":"security/snyk (yotamleo)","state":"ERROR","createdAt":"2026-01-01T08:10:00Z"}'
BUILD_OK='{"name":"build","status":"COMPLETED","conclusion":"SUCCESS"}'
BUILD_RED='{"name":"build","status":"COMPLETED","conclusion":"FAILURE"}'
reset_stubs
STUB_ROLLUP="[$BUILD_OK,$SNYK_ERR]"
rc=0; out="$(run)" || rc=$?
check "nongating-error-only: exit 0" "$rc" "0"
contains "nongating-error-only: check 2 passes" "$out" "[PASS] 2."
contains "nongating-error-only: check 2 names the skipped context" "$out" "security/snyk (yotamleo)=ERROR"

reset_stubs
STUB_MSS=UNSTABLE
STUB_ROLLUP="[$BUILD_OK,$SNYK_ERR]"
rc=0; out="$(run)" || rc=$?
check "nongating-unstable: exit 0" "$rc" "0"
contains "nongating-unstable: check 1 passes" "$out" "[PASS] 1."
contains "nongating-unstable: check 1 names the context" "$out" "security/snyk (yotamleo)"

reset_stubs
STUB_ROLLUP="[$BUILD_RED,$SNYK_ERR]"
rc=0; out="$(run)" || rc=$?
check "nongating-plus-unlisted-red: exit 1" "$rc" "1"
contains "nongating-plus-unlisted-red: check 2 fails" "$out" "[FAIL] 2."
contains "nongating-plus-unlisted-red: names the unlisted offender" "$out" "build=COMPLETED/FAILURE"
fail2="$(printf '%s\n' "$out" | grep -F '[FAIL] 2.' || true)"
contains "nongating-plus-unlisted-red: the check 2 line was extracted" "$fail2" "[FAIL] 2."
notcontains "nongating-plus-unlisted-red: the listed context is not an offender" "$fail2" "security/snyk"

SNYK_CHECKRUN='{"name":"security/snyk (yotamleo)","status":"COMPLETED","conclusion":"FAILURE"}'
reset_stubs
STUB_ROLLUP="[$BUILD_OK,$SNYK_CHECKRUN]"
rc=0; out="$(run)" || rc=$?
check "nongating-checkrun-same-name: exit 1" "$rc" "1"
contains "nongating-checkrun-same-name: check 2 fails" "$out" "[FAIL] 2."
contains "nongating-checkrun-same-name: names the check run" "$out" "security/snyk (yotamleo)=COMPLETED/FAILURE"

reset_stubs
STUB_MSS=UNSTABLE
STUB_ROLLUP="[$BUILD_RED,$SNYK_ERR]"
rc=0; out="$(run)" || rc=$?
check "unstable-unlisted-red: exit 1" "$rc" "1"
contains "unstable-unlisted-red: check 1 fails" "$out" "[FAIL] 1."

reset_stubs
STUB_MSS=UNSTABLE
STUB_ROLLUP="[$BUILD_OK]"
rc=0; out="$(run)" || rc=$?
check "unstable-all-green: exit 1" "$rc" "1"
contains "unstable-all-green: check 1 fails" "$out" "[FAIL] 1."

for ctx in 'security/snyk (yotamleo) extra' 'security/snyk' 'x security/snyk (yotamleo)'; do
    reset_stubs
    STUB_MSS=UNSTABLE
    STUB_ROLLUP="[$BUILD_OK,{\"context\":\"$ctx\",\"state\":\"ERROR\"}]"
    rc=0; out="$(run)" || rc=$?
    check "lookalike [$ctx]: exit 1" "$rc" "1"
    contains "lookalike [$ctx]: check 1 fails" "$out" "[FAIL] 1."
    contains "lookalike [$ctx]: check 2 fails" "$out" "[FAIL] 2."
done

reset_stubs
STUB_ROLLUP="[$SNYK_ERR]"
rc=0; out="$(run)" || rc=$?
check "nongating-only-rollup: exit 1" "$rc" "1"
contains "nongating-only-rollup: check 2 fails" "$out" "[FAIL] 2."

reset_stubs
STUB_ROLLUP='[{"name":"test","workflowName":"CI-B","status":"COMPLETED","conclusion":"FAILURE","startedAt":"2026-01-01T08:00:00Z","completedAt":"2026-01-01T08:02:00Z"},{"name":"test","workflowName":"CI-A","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-01-01T08:05:00Z","completedAt":"2026-01-01T08:07:00Z"}]'
rc=0; out="$(run)" || rc=$?
check "same-name-two-workflows: exit 1" "$rc" "1"
contains "same-name-two-workflows: check 2 fails" "$out" "[FAIL] 2."
contains "same-name-two-workflows: names the failing workflow's run" "$out" "test=COMPLETED/FAILURE"

reset_stubs
STUB_ROLLUP='[{"name":"pr-title-lint","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-01-01T08:10:00Z","completedAt":"2026-01-01T08:12:00Z"},{"name":"pr-title-lint","status":"IN_PROGRESS","conclusion":null,"startedAt":"2026-01-01T08:20:00Z"}]'
rc=0; out="$(run)" || rc=$?
check "later-in-progress: exit 1" "$rc" "1"
contains "later-in-progress: check 2 fails on the still-running later run" "$out" "[FAIL] 2."
contains "later-in-progress: names the in-progress run" "$out" "pr-title-lint=IN_PROGRESS/null"

reset_stubs
STUB_ROLLUP='[{"name":"pr-title-lint","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-01-01T08:10:00Z","completedAt":"2026-01-01T08:12:00Z"},{"name":"pr-title-lint","status":"QUEUED","conclusion":null}]'
rc=0; out="$(run)" || rc=$?
check "later-queued-untimed: exit 1" "$rc" "1"
contains "later-queued-untimed: check 2 fails on the still-queued later run" "$out" "[FAIL] 2."
contains "later-queued-untimed: names the queued run" "$out" "pr-title-lint=QUEUED/null"

R4277='[{"completedAt":"2026-10-30T05:02:41Z","conclusion":"SUCCESS","detailsUrl":"https://github.com/acme/repo/actions/runs/41005958845/job/123900901871","name":"plan","startedAt":"2026-10-30T05:00:31Z","status":"COMPLETED","workflowName":"CI"},{"completedAt":"2026-10-30T12:42:09Z","conclusion":"SUCCESS","detailsUrl":"https://github.com/acme/repo/actions/runs/41057072476/job/124067191535","name":"plan","startedAt":"2026-10-30T12:40:12Z","status":"COMPLETED","workflowName":"CI"},{"completedAt":"2026-10-30T13:03:12Z","conclusion":"SUCCESS","detailsUrl":"https://github.com/acme/repo/actions/runs/41059698017/job/124076049152","name":"plan","startedAt":"2026-10-30T13:00:38Z","status":"COMPLETED","workflowName":"CI"},{"completedAt":"2026-10-30T05:12:41Z","conclusion":"FAILURE","detailsUrl":"https://github.com/acme/repo/actions/runs/41005958845/job/123900901660","name":"lint","startedAt":"2026-10-30T05:00:32Z","status":"COMPLETED","workflowName":"CI"},{"completedAt":"2026-10-30T12:55:10Z","conclusion":"FAILURE","detailsUrl":"https://github.com/acme/repo/actions/runs/41057072476/job/124067191570","name":"lint","startedAt":"2026-10-30T12:40:13Z","status":"COMPLETED","workflowName":"CI"},{"completedAt":"2026-10-30T13:15:56Z","conclusion":"SUCCESS","detailsUrl":"https://github.com/acme/repo/actions/runs/41059698017/job/124076049669","name":"lint","startedAt":"2026-10-30T13:00:39Z","status":"COMPLETED","workflowName":"CI"},{"completedAt":"2026-10-30T05:12:46Z","conclusion":"CANCELLED","detailsUrl":"https://github.com/acme/repo/actions/runs/41005958845/job/123904504863","name":"fail-fast-lint","startedAt":"2026-10-30T05:12:43Z","status":"COMPLETED","workflowName":"CI"},{"completedAt":"2026-10-30T12:55:16Z","conclusion":"CANCELLED","detailsUrl":"https://github.com/acme/repo/actions/runs/41057072476/job/124073676920","name":"fail-fast-lint","startedAt":"2026-10-30T12:55:12Z","status":"COMPLETED","workflowName":"CI"},{"completedAt":"2026-10-30T05:14:09Z","conclusion":"CANCELLED","detailsUrl":"https://github.com/acme/repo/actions/runs/41005958845/job/123904939618","name":"(!(github.event_name == '\''pull_request'\'' && github.event.action == '\''labeled'\'') || (github.event.label.name == (vars.CI_GO_LABEL || '\''ci:go'\'') && vars.CI_GO_GATE == '\''on'\'')) && '\''fail-fast-shell-unit-shard'\'' || '\''fail-fast-shell-unit-shard (deferred)'\''","startedAt":"2026-10-30T05:14:09Z","status":"COMPLETED","workflowName":"CI"},{"completedAt":"2026-10-30T12:56:15Z","conclusion":"CANCELLED","detailsUrl":"https://github.com/acme/repo/actions/runs/41057072476/job/124074152290","name":"(!(github.event_name == '\''pull_request'\'' && github.event.action == '\''labeled'\'') || (github.event.label.name == (vars.CI_GO_LABEL || '\''ci:go'\'') && vars.CI_GO_GATE == '\''on'\'')) && '\''fail-fast-shell-unit-shard'\'' || '\''fail-fast-shell-unit-shard (deferred)'\''","startedAt":"2026-10-30T12:56:16Z","status":"COMPLETED","workflowName":"CI"},{"completedAt":"2026-10-30T13:23:40Z","conclusion":"SKIPPED","detailsUrl":"https://github.com/acme/repo/actions/runs/41059698017/job/124086698085","name":"(!(github.event_name == '\''pull_request'\'' && github.event.action == '\''labeled'\'') || (github.event.label.name == (vars.CI_GO_LABEL || '\''ci:go'\'') && vars.CI_GO_GATE == '\''on'\'')) && '\''fail-fast-shell-unit-shard'\'' || '\''fail-fast-shell-unit-shard (deferred)'\''","startedAt":"2026-10-30T13:23:41Z","status":"COMPLETED","workflowName":"CI"},{"completedAt":"2026-10-30T05:14:22Z","conclusion":"FAILURE","detailsUrl":"https://github.com/acme/repo/actions/runs/41005958845/job/123904938080","name":"shell-unit (ubuntu-latest)","startedAt":"2026-10-30T05:14:10Z","status":"COMPLETED","workflowName":"CI"},{"completedAt":"2026-10-30T12:56:29Z","conclusion":"FAILURE","detailsUrl":"https://github.com/acme/repo/actions/runs/41057072476/job/124074150849","name":"shell-unit (ubuntu-latest)","startedAt":"2026-10-30T12:56:17Z","status":"COMPLETED","workflowName":"CI"},{"completedAt":"2026-10-30T13:25:17Z","conclusion":"SUCCESS","detailsUrl":"https://github.com/acme/repo/actions/runs/41059698017/job/124086694892","name":"shell-unit (ubuntu-latest)","startedAt":"2026-10-30T13:23:42Z","status":"COMPLETED","workflowName":"CI"}]'
FFL='fail-fast-lint=COMPLETED/CANCELLED'
reset_stubs
STUB_ROLLUP="$R4277"
rc=0; out="$(run)" || rc=$?
check "4277-real-rollup: exit 0" "$rc" "0"
contains "4277-real-rollup: check 2 passes" "$out" "[PASS] 2."
contains "4277-real-rollup: the snapshot query requests detailsUrl" "$(cat "$GH_LOG")" "completedAt detailsUrl checkSuite" # read-sink-ok: the call log this suite's own gh stand-in writes in its temp dir

reset_stubs
STUB_ROLLUP="$(jq -c 'map(if (.detailsUrl | contains("/runs/41059698017/")) then .conclusion = "SKIPPED" else . end)' <<< "$R4277")"
rc=0; out="$(run)" || rc=$?
check "newer-run-wholly-skipped: exit 1" "$rc" "1"
contains "newer-run-wholly-skipped: the old cancelled fail-fast row stays judged" "$out" "$FFL"

reset_stubs
STUB_ROLLUP="$(jq -c 'map(if (.detailsUrl | contains("/runs/41059698017/")) and .name == "lint" then .status = "IN_PROGRESS" | .conclusion = "" else . end)' <<< "$R4277")"
rc=0; out="$(run)" || rc=$?
check "newer-run-in-progress: exit 1" "$rc" "1"
contains "newer-run-in-progress: the old cancelled fail-fast row stays judged" "$out" "$FFL"

reset_stubs
STUB_ROLLUP="$(jq -c 'map(if (.detailsUrl | contains("/runs/41059698017/")) and .name == "plan" then .conclusion = "FAILURE" else . end)' <<< "$R4277")"
rc=0; out="$(run)" || rc=$?
check "newer-run-failed: exit 1" "$rc" "1"
contains "newer-run-failed: the old cancelled fail-fast row stays judged" "$out" "$FFL"

reset_stubs
STUB_ROLLUP="$(jq -c 'map(if .name == "fail-fast-lint" then del(.detailsUrl) else . end)' <<< "$R4277")"
rc=0; out="$(run)" || rc=$?
check "row-without-run-id: exit 1" "$rc" "1"
contains "row-without-run-id: the cancelled fail-fast row stays judged" "$out" "$FFL"

reset_stubs
STUB_ROLLUP="$(jq -c 'map(if (.detailsUrl | contains("/runs/41059698017/")) then .workflowName = "Other" else . end)' <<< "$R4277")"
rc=0; out="$(run)" || rc=$?
check "newer-run-other-workflow: exit 1" "$rc" "1"
contains "newer-run-other-workflow: the old cancelled fail-fast row stays judged" "$out" "$FFL"

reset_stubs
STUB_ROLLUP="$(jq -c 'map(if (.detailsUrl | contains("/runs/41005958845/")) and .name == "plan" then .startedAt = "2026-10-30T14:00:00Z" | .status = "IN_PROGRESS" | .conclusion = "" else . end)' <<< "$R4277")"
rc=0; out="$(run)" || rc=$?
check "lower-run-rerun-in-progress: exit 1" "$rc" "1"
contains "lower-run-rerun-in-progress: the running row stays judged" "$out" "plan=IN_PROGRESS"
reset_stubs
STUB_ROLLUP="$(jq -c 'map(if (.detailsUrl | contains("/runs/41005958845/")) and .name == "plan" then .startedAt = "2026-10-30T14:00:00Z" | .conclusion = "FAILURE" else . end)' <<< "$R4277")"
rc=0; out="$(run)" || rc=$?
check "lower-run-rerun-failure: exit 1" "$rc" "1"
contains "lower-run-rerun-failure: the failed row stays judged" "$out" "plan=COMPLETED/FAILURE"

reset_stubs
STUB_ROLLUP="$(jq -c 'map(select((.detailsUrl | contains("/runs/41059698017/")) and .name == "lint" | not))' <<< "$R4277")"
rc=0; out="$(run)" || rc=$?
check "newer-run-narrower-job-set: exit 1" "$rc" "1"
contains "newer-run-narrower-job-set: the older failed lint row stays judged" "$out" "lint=COMPLETED/FAILURE"

reset_stubs
STUB_ROLLUP="$(jq -c 'map(if .name == "fail-fast-lint" then .detailsUrl = "https://github.com/acme/repo/actions/runs/abc/job/1" else . end)' <<< "$R4277")"
rc=0; out="$(run)" || rc=$?
check "malformed-details-url: exit 1" "$rc" "1"
contains "malformed-details-url: the cancelled fail-fast row stays judged" "$out" "$FFL"

reset_stubs
STUB_UNRESOLVED=2
rc=0; out="$(run)" || rc=$?
check "unresolved-threads: exit 1" "$rc" "1"
contains "unresolved-threads: check 3 fails" "$out" "[FAIL] 3. unresolved review threads = 2"
contains "unresolved-threads: check 3b is unaffected" "$out" "[PASS] 3b."

cr_thread() {
    jq -cn --arg id "$1" --arg path "$2" --argjson line "$3" --arg logins "$4" '
        ($logins | split(",") | map(if . == "-" then {author:null} elif endswith(":Bot") then {author:{__typename:"Bot",login:.[:-4]}} else {author:{login:.}} end)) as $c
        | {id:$id,isResolved:true,resolvedBy:{login:"dev"},path:$path,line:$line,originalLine:$line,
           comments:{nodes:[$c[0]]},lastComments:{nodes:$c}}'
}

reset_stubs
STUB_THREADS_JSON="[$(cr_thread PRRT_silent src/a.sh 10 coderabbitai)]"
rc=0; out="$(run)" || rc=$?
check "silent-resolved: a resolved CodeRabbit thread with no reply exits 1" "$rc" "1"
contains "silent-resolved: check 3b fails" "$out" "[FAIL] 3b. 1 resolved CodeRabbit thread(s) with no reply"
contains "silent-resolved: names path, line and thread id" "$out" "src/a.sh:10 thread PRRT_silent"
contains "silent-resolved: check 3 itself still passes" "$out" "[PASS] 3. unresolved review threads = 0"

reset_stubs
STUB_THREADS_JSON="[$(cr_thread PRRT_chatter src/b.sh 20 coderabbitai,coderabbitai,github-actions[bot])]"
rc=0; out="$(run)" || rc=$?
check "silent-resolved: bot-only chatter is not a reply: exit 1" "$rc" "1"
contains "silent-resolved: bot-only chatter names the thread" "$out" "src/b.sh:20 thread PRRT_chatter"

reset_stubs
STUB_THREADS_JSON="[$(cr_thread PRRT_ghost src/g.sh 70 coderabbitai,-),$(cr_thread PRRT_app src/h.sh 80 coderabbitai,some-app:Bot)]"
rc=0; out="$(run)" || rc=$?
check "silent-resolved: a deleted-account reply and a typed-Bot reply are not replies: exit 1" "$rc" "1"
contains "silent-resolved: the deleted-account thread is named" "$out" "src/g.sh:70 thread PRRT_ghost"
contains "silent-resolved: the typed-Bot thread is named" "$out" "src/h.sh:80 thread PRRT_app"

reset_stubs
STUB_THREADS_JSON="[$(cr_thread PRRT_window src/i.sh 90 coderabbitai,github-actions[bot] | jq -c '.lastComments.totalCount = 12')]"
rc=0; out="$(run)" || rc=$?
check "silent-resolved: a window that cannot show a human reply fails closed: exit 1" "$rc" "1"
contains "silent-resolved: the window note says how much of the thread was read" "$out" "src/i.sh:90 thread PRRT_window (the last 2 of 12 comments show no reply)"

reset_stubs
STUB_THREADS_JSON="[$(cr_thread PRRT_replied src/c.sh 30 coderabbitai,dev),$(cr_thread PRRT_human src/d.sh 40 dev)]"
rc=0; out="$(run)" || rc=$?
check "silent-resolved control: a replied CodeRabbit thread and a human thread pass: exit 0" "$rc" "0"
contains "silent-resolved control: check 3b passes" "$out" "[PASS] 3b."

reset_stubs
RUN_CACHE=$(mktemp -d "$tmp/cache.XXXXXX") || exit 1
STUB_UNRESOLVED=1
rc=0; run >/dev/null 2>&1 || rc=$?
check "stale-cache-thread-resolved: warm-up exit 1" "$rc" "1"
check "stale-cache-thread-resolved: warm-up cached 1 thread" "$(jq -s -r '.[0].value.reviewThreads.nodes | length' "$RUN_CACHE"/*-"$PR".json 2>/dev/null)" "1"
STUB_UNRESOLVED=0
rc=0; out="$(run)" || rc=$?
check "stale-cache-thread-resolved: exit 0" "$rc" "0"
contains "stale-cache-thread-resolved: check 3 passes" "$out" "[PASS] 3."
reset_stubs
RUN_CACHE=$(mktemp -d "$tmp/cache.XXXXXX") || exit 1
rc=0; run >/dev/null 2>&1 || rc=$?
check "stale-cache-thread-opened: warm-up exit 0" "$rc" "0"
check "stale-cache-thread-opened: warm-up cached 0 threads" "$(jq -s -r '.[0].value.reviewThreads.nodes | length' "$RUN_CACHE"/*-"$PR".json 2>/dev/null)" "0"
STUB_UNRESOLVED=1
rc=0; out="$(run)" || rc=$?
check "stale-cache-thread-opened: exit 1" "$rc" "1"
contains "stale-cache-thread-opened: check 3 fails" "$out" "[FAIL] 3. unresolved review threads = 1"
RUN_CACHE=

reset_stubs
seed_ledger_missing
rc=0; out="$(run)" || rc=$?
check "no-ledger-row: exit 1" "$rc" "1"
contains "no-ledger-row: check 4 fails" "$out" "[FAIL] 4."
seed_ledger_ok

reset_stubs
saved_sha="$SHA"
SHA=$(git -C "$REPO" rev-parse HEAD)
for model in claude claude-floor codex-adv; do
    : > "$LEDGER"
    (cd "$REPO" && CR_LEDGER="$LEDGER" bash "$HERE/../../cr/ledger-append.sh" avail \
        --branch b --head "$SHA" --model "$model" --status ok) || exit 1
    rc=0; out="$(run)" || rc=$?
    check "$model session-avail: exit 1" "$rc" "1"
    contains "$model session-avail: check 4 fails" "$out" "[FAIL] 4."
done
SHA="$saved_sha"

for kind in finding score usage; do
    printf '{"kind":"%s","head":"%s","model":"codex","status":"ok"}\n' "$kind" "$SHA" > "$LEDGER"
    rc=0; out="$(run)" || rc=$?
    check "$kind-ok: exit 1" "$rc" "1"
    contains "$kind-ok: check 4 fails" "$out" "[FAIL] 4."
done

for kind in evidence judge-go; do
    for row_branch in feat/"$kp"-100-thing other-branch ''; do
        printf '{"kind":"%s","branch":"%s","head":"%s","status":"ok"}\n' "$kind" "$row_branch" "$SHA" > "$LEDGER"
        rc=0; out="$(run)" || rc=$?
        if [ "$kind:$row_branch" = judge-go:feat/"$kp"-100-thing ]; then
            check "$kind own-branch: exit 0" "$rc" "0"
            contains "$kind own-branch: check 4 passes" "$out" "[PASS] 4."
        else
            check "$kind on branch '$row_branch': exit 1" "$rc" "1"
            contains "$kind on branch '$row_branch': check 4 fails" "$out" "[FAIL] 4."
        fi
    done
    printf '{"kind":"%s","branch":"feat/'"$kp"'-100-thing","head":"%s","status":"ok"}\n' "$kind" "$SHA" > "$LEDGER"
    STUB_PR_BRANCH=''
    rc=0; out="$(run)" || rc=$?
    check "$kind unreadable-branch: exit 1" "$rc" "1"
    contains "$kind unreadable-branch: check 4 fails" "$out" "[FAIL] 4."
    unset STUB_PR_BRANCH
done

reset_stubs
printf '{"kind":"judge-go","ts":"2026-01-01T00:00:00Z","branch":"feat/'"$kp"'-100-thing","head":"%s","status":"ok","source":"judge:q1/judge"}\n' "$SHA" > "$LEDGER"
rc=0; out="$(run)" || rc=$?
check "judge-go-row: exit 0" "$rc" "0"
contains "judge-go-row: check 4 passes" "$out" "[PASS] 4. CR ledger: 1 row(s) for $SHA with status=ok"

printf '{"kind":"judge-go","ts":"2026-01-01T00:00:00Z","branch":"feat/'"$kp"'-100-thing","head":"%s","status":"ok","source":"judge:q1/delta-noop-%s"}\n' "$SHA" "$SHA" > "$LEDGER"
rc=0; out="$(run)" || rc=$?
check "13392 judge-go-row of a carry record: exit 1" "$rc" "1"
contains "13392 judge-go-row of a carry record: check 4 fails" "$out" "[FAIL] 4."

printf '{"kind":"judge-go","ts":"2026-01-01T00:00:00Z","branch":"b","head":"deadbeefdeadbeefdeadbeefdeadbeefdeadbeef","status":"ok","source":"judge:q1/judge"}\n' > "$LEDGER"
rc=0; out="$(run)" || rc=$?
check "judge-go-other-head: exit 1" "$rc" "1"
contains "judge-go-other-head: check 4 fails" "$out" "[FAIL] 4."
[ "$fails" -eq 0 ]
)

check_snapshot &
snapshot_pid=$!
status=0
check_reviews || status=1
wait "$snapshot_pid" || status=1
echo "---"
if [ "$status" -eq 0 ]; then
    echo "ALL PASS"
else
    echo "FAILED"
fi
exit "$status"
