#!/usr/bin/env bash
# shellcheck disable=SC2059  # the key prefix is spliced into printf format strings on purpose
# scripts/handover/chief-kit/test-ready-check.sh — suite for ready-check.sh
# `gh` is a PATH stub (contract requirement — not GH_CMD, even
# though the script also honors that override); `jq` and `git` are real.
#
# Covers: usage (arg count / bad PR / bad sha), one all-green PR, and one
# failing case per check (1..6).
#
# Platform guard: POSIX bash 3.2+.
# shellcheck disable=SC2015,SC2030,SC2031,SC2034,SC2153,SC2154
KP=HIMMEL
kp=$(printf '%s' "$KP" | tr '[:upper:]' '[:lower:]')
set -uo pipefail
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
contains "4277-real-rollup: the snapshot query requests detailsUrl" "$(cat "$GH_LOG")" "completedAt detailsUrl checkSuite"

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
        if [ "$row_branch" = feat/"$kp"-100-thing ]; then
            check "$kind own-branch: exit 0" "$rc" "0"
            contains "$kind own-branch: check 4 passes" "$out" "[PASS] 4."
        else
            check "$kind wrong-or-missing-branch: exit 1" "$rc" "1"
            contains "$kind wrong-or-missing-branch: check 4 fails" "$out" "[FAIL] 4."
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

printf '{"kind":"judge-go","ts":"2026-01-01T00:00:00Z","branch":"b","head":"deadbeefdeadbeefdeadbeefdeadbeefdeadbeef","status":"ok","source":"judge:q1/judge"}\n' > "$LEDGER"
rc=0; out="$(run)" || rc=$?
check "judge-go-other-head: exit 1" "$rc" "1"
contains "judge-go-other-head: check 4 fails" "$out" "[FAIL] 4."

cf_hd="$tmp/cf-handover"; cf_home="$tmp/cf-home"; cf_sup_go="$cf_hd/tester/tp-anchor/verdicts/q1"
mkdir -p "$cf_hd" "$cf_home" "$cf_sup_go" || exit 1
HOME="$cf_home" bash -c '. "$1"; go_key_ensure' _ "$TP_ANCHOR/scripts/lib/go-gate.sh" || exit 1
# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
printf '# VERDICT q1 - judge\n\nwriter-session: t3:cf-go-1\nwritten-at: 2026-11-28T10:00:00Z\n\n## Verdict\n\n**GO** for head `%s`.\n\npr: %s\nbranch: feat/himmel-100-thing\nmodel: gemini-4-carbon\neffort: high\nprovider: antigravity\nroute_id: 0123456789ab\n\nverified green\n' "$SHA" "$PR" > "$cf_sup_go/judge.md" || exit 1
cf_plain_mac="$(HOME="$cf_home" bash -c '. "$1"; go_verdict_mac "tester/tp-anchor" "q1" "judge"' _ "$TP_ANCHOR/scripts/lib/go-gate.sh" < "$cf_sup_go/judge.md")" || exit 1
printf 'mac: %s\n' "$cf_plain_mac" >> "$cf_sup_go/judge.md" || exit 1
cf_ledger_admit() {
    local digest
    digest="$(HOME="$cf_home" bash -c '. "$1"; go_record_sha256' _ "$TP_ANCHOR/scripts/lib/go-gate.sh" < "$cf_sup_go/judge.md")" || return 1
    jq -cn --argjson pr "$1" --arg repo "$2" --arg source "$3" --arg head "$SHA" --arg digest "$digest" \
        '{kind:"judge-go",cross_family:true,ts:"2026-01-01T00:00:00Z",repo:$repo,pr:$pr,branch:"feat/himmel-100-thing",head:$head,status:"ok",source:$source,source_sha256:$digest,judge_provider:"antigravity",judge_model:"gemini-4-carbon",judge_family:"google"}' > "$LEDGER"
}
cf_ledger_admit "$PR" acme/repo judge:q1/judge || exit 1
rc=0; out="$(RUN_HOME="$cf_home" HANDOVER_DIR="$cf_hd" USER_SLUG=tester run)" || rc=$?
check "cross-family-judge-go exact match: exit 0" "$rc" "0"
contains "cross-family-judge-go exact match: check 4 passes" "$out" "[PASS] 4."
contains "cross-family-judge-go only: the suffix says the judge is local" "$out" "[PASS] 4. CR ledger: 1 row(s) for $SHA with status=ok; judge: local"
cp "$cf_sup_go/judge.md" "$tmp/cf-ordinary.md" || exit 1
awk '/^mac: / { next } { print } /^route_id: / { print "delta: no-op" }' "$tmp/cf-ordinary.md" > "$cf_sup_go/judge.md" || exit 1
cf_derivative_mac="$(HOME="$cf_home" bash -c '. "$1"; go_verdict_mac "tester/tp-anchor" "q1" "judge"' _ "$TP_ANCHOR/scripts/lib/go-gate.sh" < "$cf_sup_go/judge.md")" || exit 1
printf 'mac: %s\n' "$cf_derivative_mac" >> "$cf_sup_go/judge.md" || exit 1
cf_ledger_admit "$PR" acme/repo judge:q1/judge || exit 1
rc=0; out="$(RUN_HOME="$cf_home" HANDOVER_DIR="$cf_hd" USER_SLUG=tester run)" || rc=$?
check "cross-family-judge-go derivative is not independent proof: exit 1" "$rc" "1"
contains "cross-family-judge-go derivative: check 4 fails" "$out" "[FAIL] 4."
cp "$tmp/cf-ordinary.md" "$cf_sup_go/judge.md" || exit 1
cf_ledger_admit "$PR" acme/repo judge:missing/judge || exit 1
rc=0; out="$(RUN_HOME="$cf_home" HANDOVER_DIR="$cf_hd" USER_SLUG=tester run)" || rc=$?
check "cross-family-judge-go missing source verdict fails closed: exit 1" "$rc" "1"
contains "cross-family-judge-go missing source verdict: check 4 fails" "$out" "[FAIL] 4."
cf_ledger_admit "$PR" acme/repo judge:q1/judge || exit 1
cp "$cf_sup_go/judge.md" "$tmp/cf-q1-valid.md" || exit 1
sed 's/^mac: .*/mac: 0000000000000000000000000000000000000000000000000000000000000000/' "$tmp/cf-q1-valid.md" > "$cf_sup_go/judge.md" || exit 1
rc=0; out="$(RUN_HOME="$cf_home" HANDOVER_DIR="$cf_hd" USER_SLUG=tester run)" || rc=$?
check "cross-family-judge-go stale source digest fails closed: exit 1" "$rc" "1"
contains "cross-family-judge-go stale source digest: check 4 fails" "$out" "[FAIL] 4."
cf_ledger_admit "$PR" acme/repo judge:q1/judge || exit 1
rc=0; out="$(RUN_HOME="$cf_home" HANDOVER_DIR="$cf_hd" USER_SLUG=tester run)" || rc=$?
check "cross-family-judge-go invalid MAC fails closed: exit 1" "$rc" "1"
contains "cross-family-judge-go invalid MAC: check 4 fails" "$out" "[FAIL] 4."
cp "$tmp/cf-q1-valid.md" "$cf_sup_go/judge.md" || exit 1
cf_ledger_admit "$PR" acme/repo judge:q1/judge || exit 1
: > "$tmp/cf-not-a-dir" || exit 1
rc=0; out="$(RUN_HOME="$cf_home" HANDOVER_DIR="$tmp/cf-not-a-dir" USER_SLUG=tester run)" || rc=$?
check "cross-family-judge-go unresolvable handover root fails closed: exit 1" "$rc" "1"
contains "cross-family-judge-go unresolvable handover root: check 4 fails" "$out" "[FAIL] 4."
cf_vdir="$cf_hd/tester/tp-anchor/verdicts/q-veto"
mkdir -p "$cf_vdir" || exit 1
# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
printf '# VERDICT q-veto - judge\n\n## Verdict\n\n**NO-GO** for head `%s`.\n\npr: %s\nmodel: gemini-4-carbon\neffort: high\n\nblocking defect\n' "$SHA" "$PR" > "$cf_vdir/judge.md" || exit 1
rc=0; out="$(RUN_HOME="$cf_home" HANDOVER_DIR="$cf_hd" USER_SLUG=tester run)" || rc=$?
check "cross-family-judge-go NO-GO at head vetoes check 4: exit 1" "$rc" "1"
contains "cross-family-judge-go NO-GO at head: check 4 fails" "$out" "[FAIL] 4."
rm -rf "$cf_vdir" || exit 1
cf_sup_nogo="$cf_hd/tester/tp-anchor/verdicts/q-ci-nogo"
mkdir -p "$cf_sup_nogo" || exit 1
# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
printf '# VERDICT q-ci-nogo - judge\n\nwriter-session: t3:cf-nogo-1\nwritten-at: 2026-11-28T09:00:00Z\n\n## Verdict\n\n**NO-GO** for head `%s`.\n\npr: %s\nbranch: feat/himmel-100-thing\nmodel: gemini-4-carbon\neffort: high\nprovider: antigravity\nnogo-cause: ci\n\nci red only\n' "$SHA" "$PR" > "$cf_sup_nogo/judge.md" || exit 1
cf_nogo_mac="$(HOME="$cf_home" bash -c '. "$1"; go_verdict_mac "tester/tp-anchor" "q-ci-nogo" "judge"' _ "$TP_ANCHOR/scripts/lib/go-gate.sh" < "$cf_sup_nogo/judge.md")" || exit 1
printf 'mac: %s\n' "$cf_nogo_mac" >> "$cf_sup_nogo/judge.md" || exit 1
cf_nogo_sha="$(HOME="$cf_home" bash -c '. "$1"; go_record_sha256' _ "$TP_ANCHOR/scripts/lib/go-gate.sh" < "$cf_sup_nogo/judge.md")" || exit 1
# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
printf '# VERDICT q1 - judge\n\nwriter-session: t3:cf-go-1\nwritten-at: 2026-11-28T10:00:00Z\n\n## Verdict\n\n**GO** for head `%s`.\n\npr: %s\nbranch: feat/himmel-100-thing\nmodel: gemini-4-carbon\neffort: high\nprovider: antigravity\nroute_id: 0123456789ab\nsupersedes: q-ci-nogo/judge:%s\n\nverified green\n' "$SHA" "$PR" "$cf_nogo_sha" > "$cf_sup_go/judge.md" || exit 1
cf_go_mac="$(HOME="$cf_home" bash -c '. "$1"; go_verdict_mac "tester/tp-anchor" "q1" "judge"' _ "$TP_ANCHOR/scripts/lib/go-gate.sh" < "$cf_sup_go/judge.md")" || exit 1
printf 'mac: %s\n' "$cf_go_mac" >> "$cf_sup_go/judge.md" || exit 1
cf_ledger_admit "$PR" acme/repo judge:q1/judge || exit 1
rc=0; out="$(RUN_HOME="$cf_home" HANDOVER_DIR="$cf_hd" USER_SLUG=tester run)" || rc=$?
check "cross-family-judge-go validly superseding CI-only NO-GO passes check 4: exit 0" "$rc" "0"
contains "cross-family-judge-go validly superseding CI-only NO-GO: check 4 passes" "$out" "[PASS] 4."
cf_sup_def="$cf_hd/tester/tp-anchor/verdicts/q-def-nogo"
mkdir -p "$cf_sup_def" || exit 1
# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
printf '# VERDICT q-def-nogo - judge\n\nwriter-session: t3:cf-def-1\nwritten-at: 2026-11-28T09:05:00Z\n\n## Verdict\n\n**NO-GO** for head `%s`.\n\npr: %s\nbranch: feat/himmel-100-thing\nmodel: gemini-4-carbon\neffort: high\nprovider: antigravity\n\nblocking defect\n' "$SHA" "$PR" > "$cf_sup_def/judge.md" || exit 1
rc=0; out="$(RUN_HOME="$cf_home" HANDOVER_DIR="$cf_hd" USER_SLUG=tester run)" || rc=$?
check "cross-family-judge-go with unrelated defect NO-GO still vetoes check 4: exit 1" "$rc" "1"
contains "cross-family-judge-go with unrelated defect NO-GO: check 4 fails" "$out" "[FAIL] 4."
rm -rf "$cf_sup_nogo" "$cf_sup_def" || exit 1
cp "$tmp/cf-q1-valid.md" "$cf_sup_go/judge.md" || exit 1
cf_ledger_admit 999999 acme/repo judge:q1/judge || exit 1
rc=0; out="$(RUN_HOME="$cf_home" HANDOVER_DIR="$cf_hd" USER_SLUG=tester run)" || rc=$?
check "cross-family-judge-go wrong pr: exit 1" "$rc" "1"
contains "cross-family-judge-go wrong pr: check 4 fails" "$out" "[FAIL] 4."
cf_ledger_admit "$PR" other/repo judge:q1/judge || exit 1
rc=0; out="$(RUN_HOME="$cf_home" HANDOVER_DIR="$cf_hd" USER_SLUG=tester run)" || rc=$?
check "cross-family-judge-go wrong repo: exit 1" "$rc" "1"
contains "cross-family-judge-go wrong repo: check 4 fails" "$out" "[FAIL] 4."
rm -rf "$cf_sup_go" || exit 1

rc_reviewed=1111111111111111111111111111111111111111
carry_row() { printf '{"kind":"avail","branch":"%s","head":"%s","model":"claude","status":"ok","detail":"trivial-descendant of reviewed head %s (carried by clear-cr-marker)"}\n' "$1" "$SHA" "$rc_reviewed"; }
{ printf '{"kind":"avail","head":"%s","model":"codex","status":"ok"}\n' "$rc_reviewed"; carry_row feat/"$kp"-100-thing; } > "$LEDGER"
rc=0; out="$(run)" || rc=$?
check "carry-row: exit 0" "$rc" "0"
contains "carry-row: check 4 passes" "$out" "[PASS] 4."
carry_row feat/"$kp"-100-thing > "$LEDGER"
rc=0; out="$(run)" || rc=$?
check "carry-row-unreviewed: exit 1" "$rc" "1"
contains "carry-row-unreviewed: check 4 fails" "$out" "[FAIL] 4."
{ printf '{"kind":"avail","head":"%s","model":"codex","status":"ok"}\n' "$rc_reviewed"; carry_row other-branch; } > "$LEDGER"
rc=0; out="$(run)" || rc=$?
check "carry-row-other-branch: exit 1" "$rc" "1"
contains "carry-row-other-branch: check 4 fails" "$out" "[FAIL] 4."
seed_ledger_ok

reset_stubs
: > "$LEDGER"
(cd "$REPO" && CR_LEDGER="$LEDGER" bash "$HERE/../../cr/ledger-append.sh" avail \
    --branch feat/"$kp"-100-thing --head "$SHA" --model claude --status ok) || exit 1
(cd "$REPO" && CR_LEDGER="$LEDGER" bash "$HERE/../../cr/ledger-append.sh" avail \
    --branch feat/"$kp"-100-thing --head "$SHA" --model codex --status ok) || exit 1
rc=0; out="$(run)" || rc=$?
check "docs-audit critic-row: exit 0" "$rc" "0"
contains "docs-audit critic-row: check 4 passes" "$out" "[PASS] 4."

: > "$LEDGER"
rc=0; out="$(run)" || rc=$?
check "no-review-record: exit 1" "$rc" "1"
contains "no-review-record: check 4 fails" "$out" "[FAIL] 4."

(cd "$REPO" && CR_LEDGER="$LEDGER" bash "$HERE/../../cr/ledger-append.sh" avail \
    --branch feat/"$kp"-100-thing --head "$SHA" --model claude --status ok) || exit 1
(cd "$REPO" && CR_LEDGER="$LEDGER" bash "$HERE/../../cr/ledger-append.sh" avail \
    --branch feat/"$kp"-100-thing --head "$SHA" --model codex --status unavailable --reason rate-limit) || exit 1
rc=0; out="$(run)" || rc=$?
check "docs-audit critic-unavailable: exit 1" "$rc" "1"
contains "docs-audit critic-unavailable: check 4 fails" "$out" "[FAIL] 4."
seed_ledger_ok

fl_home="$tmp/fl-home"; fl_off_home="$tmp/fl-off-home"; fl_keys="$tmp/fl-keys"
mkdir -p "$fl_home/.himmel" "$fl_off_home/.himmel" || exit 1
printf '{"policy":{"CR_FLOOR_FALLBACK":"claude-only"}}\n' > "$fl_home/.himmel/config.json"
printf '{"policy":{"CR_FLOOR_FALLBACK":""}}\n' > "$fl_off_home/.himmel/config.json"
fl_nokey_home="$tmp/fl-nokey-home"
mkdir -p "$fl_nokey_home/.himmel" || exit 1
printf '{"policy":{}}\n' > "$fl_nokey_home/.himmel/config.json"
export HIMMEL_POLICY_FOLLOWS_HOME=1 CR_FLOOR_KEY_DIR="$fl_keys"
node "$HERE/../../cr/claude-floor.mjs" init-key >/dev/null 2>&1 || exit 1
fl_head="$(git -C "$REPO" rev-parse HEAD)"
saved_sha="$SHA"; SHA="$fl_head"
fl_row() {
    (cd "$REPO" && CR_LEDGER="$LEDGER" bash "$HERE/../../cr/ledger-append.sh" avail \
        --branch feat/"$kp"-100-thing --head "$SHA" --model "$1" --status "$2" ${3:+--reason "$3"}) || exit 1
}
fl_artifact() {
    local base diff
    base=$(git -C "$REPO" rev-parse refs/remotes/origin/main) || exit 1
    diff=$(git -C "$REPO" diff --no-color --no-ext-diff "$base...$SHA" | git -C "$REPO" hash-object --stdin) || exit 1
    mkdir -p "$REPO/.git/cr-floor"
    printf '{"schema":2,"head":"%s","base":"%s","diff_hash":"%s","session_id":"s1","dispatch_id":"d1","findings":[]}\n' "$SHA" "$base" "$diff" > "$tmp/fl-art.json"
    printf '{"id":"d1","status":"completed","outcome":{"is_error":false,"session_id":"s1"}}\n' > "$tmp/fl-reg.json"
    node "$HERE/../../cr/claude-floor.mjs" sign "$tmp/fl-art.json" "$tmp/fl-reg.json" > "$REPO/.git/cr-floor/$SHA.json" || exit 1
}
fl_exhausted_ledger() {
    : > "$LEDGER"
    fl_row claude-floor ok
    fl_row codex unavailable quota-long
    fl_row gemini-api unavailable quota-5h
}
fl_artifact
export HANDOVER_DIR="$cf_hd" USER_SLUG=tester

reset_stubs
RUN_HOME="$fl_off_home"
fl_exhausted_ledger
rc=0; out="$(run)" || rc=$?
check "floor-fallback empty policy: exit 1" "$rc" "1"
contains "floor-fallback empty policy: check 4 fails" "$out" "[FAIL] 4."
notcontains "floor-fallback empty policy: no same-model floor line" "$out" "ON THE SAME-MODEL FLOOR"

CR_FLOOR_FALLBACK=claude-only
export CR_FLOOR_FALLBACK
rc=0; out="$(run)" || rc=$?
unset CR_FLOOR_FALLBACK
check "floor-fallback process env cannot loosen: exit 1" "$rc" "1"
contains "floor-fallback process env cannot loosen: check 4 fails" "$out" "[FAIL] 4."
notcontains "floor-fallback process env cannot loosen: no same-model floor line" "$out" "ON THE SAME-MODEL FLOOR"

RUN_HOME="$fl_nokey_home"
CR_FLOOR_FALLBACK=claude-only
export CR_FLOOR_FALLBACK
rc=0; out="$(run)" || rc=$?
unset CR_FLOOR_FALLBACK
check "floor-fallback policy key absent + inherited env cannot loosen: exit 1" "$rc" "1"
contains "floor-fallback policy key absent + inherited env: check 4 fails" "$out" "[FAIL] 4."
notcontains "floor-fallback policy key absent + inherited env: no same-model floor line" "$out" "ON THE SAME-MODEL FLOOR"
notcontains "floor-fallback policy key absent + inherited env: no false is-set diagnostic" "$out" "CR_FLOOR_FALLBACK=claude-only is set"

RUN_HOME="$fl_home"
rc=0; out="$(run)" || rc=$?
check "floor-fallback operator claude-only, lanes exhausted: exit 0" "$rc" "0"
contains "floor-fallback operator claude-only: audited PASS line" "$out" "[PASS] 4. CR ledger (ON THE SAME-MODEL FLOOR via policy.CR_FLOOR_FALLBACK=claude-only; exhausted: codex(reason=quota-long), gemini-api(reason=quota-5h))"

: > "$LEDGER"
fl_row claude-floor ok
fl_row gemini-api unavailable quota-5h
rc=0; out="$(run)" || rc=$?
check "floor-fallback a configured lane (codex) with no row at all: exit 1" "$rc" "1"
contains "floor-fallback unrecorded configured lane: check 4 fails" "$out" "[FAIL] 4."
contains "floor-fallback unrecorded configured lane: names the lane" "$out" "configured non-Claude lane codex has no exhausted avail row"

fl_exhausted_ledger
fl_nogo="$cf_hd/tester/tp-anchor/verdicts/q-fl-veto"
mkdir -p "$fl_nogo" || exit 1
# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
printf '# VERDICT q-fl-veto - judge\n\n## Verdict\n\n**NO-GO** for head `%s`.\n\npr: %s\nmodel: gemini-4-carbon\neffort: high\n\nblocking defect\n' "$SHA" "$PR" > "$fl_nogo/judge.md" || exit 1
rc=0; out="$(HANDOVER_DIR="$cf_hd" USER_SLUG=tester run)" || rc=$?
check "floor-fallback a NO-GO verdict at the head vetoes the floor: exit 1" "$rc" "1"
contains "floor-fallback NO-GO at head: check 4 fails" "$out" "[FAIL] 4."
contains "floor-fallback NO-GO at head: names the veto" "$out" "never overrides it"
notcontains "floor-fallback NO-GO at head: no same-model floor line" "$out" "ON THE SAME-MODEL FLOOR"
rm -rf "$fl_nogo" || exit 1
rc=0; out="$(HANDOVER_DIR="$tmp/cf-not-a-dir" USER_SLUG=tester run)" || rc=$?
check "floor-fallback an unresolvable verdict store fails closed: exit 1" "$rc" "1"
contains "floor-fallback unresolvable verdict store: check 4 fails" "$out" "[FAIL] 4."
contains "floor-fallback unresolvable verdict store: names the resolution failure" "$out" "verdict store unreadable / unresolvable"
notcontains "floor-fallback unresolvable verdict store: no same-model floor line" "$out" "ON THE SAME-MODEL FLOOR"

: > "$LEDGER"
fl_row claude-floor ok
rc=0; out="$(run)" || rc=$?
check "floor-fallback a non-empty panel with no non-Claude row: exit 1" "$rc" "1"
contains "floor-fallback no non-Claude row: check 4 fails" "$out" "[FAIL] 4."
contains "floor-fallback no non-Claude row: names silence" "$out" "silence is not exhaustion"

fl_exhausted_ledger
fl_row codex unavailable timeout
rc=0; out="$(run)" || rc=$?
check "floor-fallback timeout lane: exit 1" "$rc" "1"
contains "floor-fallback timeout lane: check 4 fails" "$out" "[FAIL] 4."
contains "floor-fallback timeout lane: names the lane" "$out" "codex(status=unavailable,reason=timeout)"

: > "$LEDGER"
fl_row claude-floor ok
fl_row codex unavailable timeout
rc=0; out="$(run)" || rc=$?
check "floor-fallback the only non-Claude lane timed out: exit 1" "$rc" "1"
contains "floor-fallback only lane timed out: names the lane" "$out" "codex(status=unavailable,reason=timeout)"

fl_exhausted_ledger
fl_row gemini-api unavailable auth
rc=0; out="$(run)" || rc=$?
check "floor-fallback auth lane: exit 1" "$rc" "1"
contains "floor-fallback auth lane: check 4 fails" "$out" "[FAIL] 4."

fl_exhausted_ledger
fl_row coderabbit unavailable vacuous
rc=0; out="$(run)" || rc=$?
check "floor-fallback vacuous coderabbit counts as exhausted: exit 0" "$rc" "0"
contains "floor-fallback vacuous coderabbit: audited PASS line" "$out" "ON THE SAME-MODEL FLOOR"

fl_exhausted_ledger
fl_row codex unavailable vacuous
rc=0; out="$(run)" || rc=$?
check "floor-fallback vacuous on a non-coderabbit lane: exit 1" "$rc" "1"

: > "$LEDGER"
fl_row codex unavailable quota-long
rc=0; out="$(run)" || rc=$?
check "floor-fallback no claude-floor row: exit 1" "$rc" "1"
contains "floor-fallback no claude-floor row: check 4 fails" "$out" "[FAIL] 4."

: > "$LEDGER"
fl_row claude ok
fl_row codex unavailable quota-long
rc=0; out="$(run)" || rc=$?
check "floor-fallback a session-written claude row is not the floor: exit 1" "$rc" "1"

fl_exhausted_ledger
cp "$REPO/.git/cr-floor/$SHA.json" "$tmp/fl-art.good"
rm -f "$REPO/.git/cr-floor/$SHA.json"
rc=0; out="$(run)" || rc=$?
check "floor-fallback missing provenance: exit 1" "$rc" "1"
contains "floor-fallback missing provenance: check 4 fails" "$out" "[FAIL] 4."
contains "floor-fallback missing provenance: names the artifact" "$out" "no floor artifact"
jq 'del(.stamp)' "$tmp/fl-art.good" > "$REPO/.git/cr-floor/$SHA.json"
rc=0; out="$(run)" || rc=$?
check "floor-fallback unsigned provenance: exit 1" "$rc" "1"
contains "floor-fallback unsigned provenance: check 4 fails" "$out" "[FAIL] 4."
jq '.diff_hash = "0000000000000000000000000000000000000000"' "$tmp/fl-art.good" > "$tmp/fl-art.forged"
node "$HERE/../../cr/claude-floor.mjs" sign "$tmp/fl-art.forged" "$tmp/fl-reg.json" > "$REPO/.git/cr-floor/$SHA.json" || exit 1
rc=0; out="$(run)" || rc=$?
check "floor-fallback forged diff hash: exit 1" "$rc" "1"
contains "floor-fallback forged diff hash: check 4 fails" "$out" "[FAIL] 4."
contains "floor-fallback forged diff hash: names the diff-hash mismatch" "$out" "floor artifact diff hash does not match the diff"
cp "$tmp/fl-art.good" "$REPO/.git/cr-floor/$SHA.json"

fl_exhausted_ledger
printf '{"kind":"finding","ts":"2026-01-01T00:00:01Z","branch":"feat/%s-100-thing","head":"%s","model":"codex","finding_id":"codex-1","severity":"crit","verdict":"agreed","artifact":"diff","perspective":"off"}\n' "$kp" "$SHA" >> "$LEDGER"
rc=0; out="$(run)" || rc=$?
check "floor-fallback open blocking finding: exit 1" "$rc" "1"
contains "floor-fallback open blocking finding: check 4 fails" "$out" "[FAIL] 4."
contains "floor-fallback open blocking finding: names the refusal" "$out" "open finding(s) at the head"

RUN_HOME=
SHA="$saved_sha"
unset HIMMEL_POLICY_FOLLOWS_HOME CR_FLOOR_KEY_DIR HANDOVER_DIR USER_SLUG
seed_ledger_ok

reset_stubs
STUB_COMMITS='[{"messageHeadline":"feat(x): ['"$KP"'-1] add thing","messageBody":"Security reviewed: manual"},{"messageHeadline":"fix(x): ['"$KP"'-2] tweak","messageBody":""}]'
rc=0; out="$(run)" || rc=$?
check "missing-platforms: exit 1" "$rc" "1"
contains "missing-platforms: check 5 fails" "$out" "missing 'Platforms tested:'"

reset_stubs
STUB_COMMITS='[{"messageHeadline":"feat(x): ['"$KP"'-1] add thing","messageBody":"Platforms tested: linux"},{"messageHeadline":"fix(x): ['"$KP"'-2] tweak","messageBody":""}]'
rc=0; out="$(run)" || rc=$?
check "missing-security: exit 1" "$rc" "1"
contains "missing-security: check 5 fails" "$out" "missing 'Security reviewed:'"

reset_stubs
STUB_FILES="docs/handover/running-a-chief.md"
STUB_COMMITS='[{"messageHeadline":"docs: ['"$KP"'-1] note","messageBody":""}]'
rc=0; out="$(run)" || rc=$?
check "docs-only: exit 0" "$rc" "0"
contains "docs-only: check 5 passes" "$out" "[PASS] 5."

reset_stubs
STUB_FILES="scripts/telegram/README.md"
STUB_COMMITS='[{"messageHeadline":"docs: ['"$KP"'-1] note","messageBody":""}]'
rc=0; out="$(run)" || rc=$?
check "scripts-readme-only: exit 0" "$rc" "0"
contains "scripts-readme-only: check 5 passes" "$out" "[PASS] 5."
contains "scripts-readme-only: platforms not needed" "$out" "Platforms tested (needed=0)"

reset_stubs
STUB_FILES="scripts/x/run.sh"
STUB_COMMITS='[{"messageHeadline":"fix(x): ['"$KP"'-1] tweak","messageBody":"Security reviewed: manual"}]'
rc=0; out="$(run)" || rc=$?
check "scripts-sh-only: exit 1" "$rc" "1"
contains "scripts-sh-only: check 5 fails" "$out" "missing 'Platforms tested:'"

reset_stubs
STUB_FILES="scripts/telegram/README.md
scripts/x/run.sh"
STUB_COMMITS='[{"messageHeadline":"fix(x): ['"$KP"'-1] tweak","messageBody":"Security reviewed: manual"}]'
rc=0; out="$(run)" || rc=$?
check "scripts-mixed: exit 1" "$rc" "1"
contains "scripts-mixed: check 5 fails" "$out" "missing 'Platforms tested:'"

reset_stubs
STUB_FILES_FAIL=1
rc=0; out="$(run)" || rc=$?
check "files-unreadable: exit 1" "$rc" "1"
contains "files-unreadable: check 5 fails" "$out" "[FAIL] 5. cannot read PR files"

reset_stubs
STUB_COMMITS='[{"messageHeadline":"docs: ['"$KP"'-1] note","messageBody":""},{"messageHeadline":"fix(x): ['"$KP"'-2] code","messageBody":"Platforms tested: linux\nSecurity reviewed: manual"}]'
rc=0; out="$(run)" || rc=$?
check "later-commit-trailers: exit 0" "$rc" "0"
contains "later-commit-trailers: check 5 passes" "$out" "[PASS] 5."

reset_stubs
STUB_COMMITS='[{"messageHeadline":"docs: ['"$KP"'-1] note","messageBody":""},{"messageHeadline":"fix(x): ['"$KP"'-2] code","messageBody":""}]'
rc=0; out="$(run)" || rc=$?
check "no-trailer-anywhere: exit 1" "$rc" "1"
contains "no-trailer-anywhere: check 5 fails" "$out" "[FAIL] 5."
contains "no-trailer-anywhere: names platforms" "$out" "missing 'Platforms tested:'"
contains "no-trailer-anywhere: names security" "$out" "missing 'Security reviewed:'"

reset_stubs
M5=5555555555555555555555555555555555555555
L5=6666666666666666666666666666666666666666
STUB_MERGE_OIDS="$M5"
STUB_COMMITS='[{"oid":"'"$M5"'","messageHeadline":"chore(x): ['"$KP"'-1] merge main","messageBody":"Platforms tested: linux\nSecurity reviewed: manual"},{"oid":"'"$L5"'","messageHeadline":"fix(x): ['"$KP"'-2] tweak","messageBody":""}]'
rc=0; out="$(run)" || rc=$?
check "merge-only-trailer: exit 1" "$rc" "1"
contains "merge-only-trailer: check 5 fails" "$out" "[FAIL] 5."


reset_stubs
STUB_COMMITS='[{"messageHeadline":"docs: ['"$KP"'-1] note","messageBody":"Platforms tested: Linux\nSecurity reviewed: Manual — x"},{"messageHeadline":"fix(x): ['"$KP"'-2] code","messageBody":""}]'
rc=0; out="$(run)" || rc=$?
check "mixed-case-trailers: exit 0" "$rc" "0"
contains "mixed-case-trailers: check 5 passes" "$out" "[PASS] 5."

reset_stubs
STUB_COMMITS='[{"messageHeadline":"feat(x): ['"$KP"'-1] add thing","messageBody":"Platforms tested: linux\nSecurity reviewed: outbound write is one PR comment"},{"messageHeadline":"fix(x): ['"$KP"'-2] tweak","messageBody":"Security reviewed: ad-hoc — reason"}]'
rc=0; out="$(run)" || rc=$?
check "split-verdict-security: exit 0" "$rc" "0"
contains "split-verdict-security: check 5 passes" "$out" "[PASS] 5."

reset_stubs
STUB_COMMITS='[{"messageHeadline":"feat(x): ['"$KP"'-1] add thing","messageBody":"Platforms tested: yes\nSecurity reviewed: ad-hoc — reason"},{"messageHeadline":"fix(x): ['"$KP"'-2] tweak","messageBody":"Platforms tested: linux"}]'
rc=0; out="$(run)" || rc=$?
check "split-verdict-platforms: exit 0" "$rc" "0"
contains "split-verdict-platforms: check 5 passes" "$out" "[PASS] 5."

reset_stubs
I1=7777777777777777777777777777777777777777
I2=8888888888888888888888888888888888888888
I3=9999999999999999999999999999999999999999
STUB_MERGE_OIDS="$I2"
STUB_COMMITS='[{"oid":"'"$I1"'","messageHeadline":"feat(x): ['"$KP"'-1] add thing","messageBody":"Platforms tested: linux\nSecurity reviewed: outbound write is one PR comment"},{"oid":"'"$I2"'","messageHeadline":"chore(x): ['"$KP"'-1] merge main","messageBody":"Security reviewed: ad-hoc — reason"},{"oid":"'"$I3"'","messageHeadline":"fix(x): ['"$KP"'-2] tweak","messageBody":""}]'
rc=0; out="$(run)" || rc=$?
check "incident-shape: exit 1" "$rc" "1"
contains "incident-shape: check 5 names security" "$out" "missing 'Security reviewed:'"

reset_stubs
STUB_COMMITS='[{"messageHeadline":"feat(x): ['"$KP"'-1] add thing","messageBody":"Platforms tested: linux\nSecurity reviewed: manual"},{"messageHeadline":"fix(x): tweak with no ticket","messageBody":""}]'
rc=0; out="$(run)" || rc=$?
check "missing-ticket: exit 1" "$rc" "1"
contains "missing-ticket: check 6 fails" "$out" "[FAIL] 6."
contains "missing-ticket: names the offending subject" "$out" "tweak with no ticket"

reset_stubs
STUB_COMMITS='[{"messageHeadline":"feat(x): add a long subject that runs past the seventy character mark…","messageBody":"… and ends with ('"$KP"'-1)\n\nPlatforms tested: linux\nSecurity reviewed: manual"}]'
rc=0; out="$(run)" || rc=$?
contains "truncated-subject: ticket in body remainder passes check 6" "$out" "[PASS] 6."

STUB_COMMITS='[{"messageHeadline":"feat(x): add a long subject that runs past the seventy character mark…","messageBody":"… and ends with no id at all\n\nPlatforms tested: linux\nSecurity reviewed: manual"}]'
rc=0; out="$(run)" || rc=$?
contains "truncated-subject: no ticket anywhere fails check 6" "$out" "[FAIL] 6."
contains "truncated-subject: FAIL names the rebuilt subject" "$out" "mark and ends with no id at all"

STUB_COMMITS='[{"messageHeadline":"feat(x): add a long subject that runs past the seventy character mark…","messageBody":""}]'
rc=0; out="$(run)" || rc=$?
contains "truncated-subject: empty body still fails check 6, never a silent pass" "$out" "[FAIL] 6."

STUB_COMMITS='[{"messageHeadline":"feat(x): a genuine subject that really ends in an ellipsis…","messageBody":"see ('"$KP"'-1) in the body\n\nPlatforms tested: linux\nSecurity reviewed: manual"}]'
rc=0; out="$(run)" || rc=$?
contains "truncated-subject: a body without the continuation marker is not joined" "$out" "[FAIL] 6."

reset_stubs
MERGE_OID=deadbeefdeadbeefdeadbeefdeadbeefdeadbeef
STUB_FILES="docs/handover/running-a-chief.md"
STUB_COMMITS='[{"oid":"'"$MERGE_OID"'","messageHeadline":"Merge remote-tracking branch '"'"'origin/main'"'"' into fix/x","messageBody":""},{"oid":"111111111111111111111111111111111111111a","messageHeadline":"fix(x): ['"$KP"'-1] tweak","messageBody":""}]'
rc=0; out="$(run)" || rc=$?
check "merge-commit unexempt (no STUB_MERGE_OIDS): exit 1" "$rc" "1"
contains "merge-commit unexempt: check 6 fails at base" "$out" "[FAIL] 6."

STUB_MERGE_OIDS="$MERGE_OID"
rc=0; out="$(run)" || rc=$?
check "merge-commit exempt: exit 0" "$rc" "0"
contains "merge-commit exempt: check 6 passes" "$out" "[PASS] 6."

reset_stubs
STUB_MERGE_OIDS="$MERGE_OID"
STUB_COMMITS='[{"oid":"'"$MERGE_OID"'","messageHeadline":"Merge remote-tracking branch '"'"'origin/main'"'"' into fix/x","messageBody":""},{"oid":"111111111111111111111111111111111111111a","messageHeadline":"fix(x): tweak with no ticket","messageBody":"Platforms tested: linux\nSecurity reviewed: manual"}]'
rc=0; out="$(run)" || rc=$?
check "merge-plus-unticketed: exit 1" "$rc" "1"
contains "merge-plus-unticketed: check 6 fails" "$out" "[FAIL] 6."
contains "merge-plus-unticketed: names the offending subject, not the merge" "$out" "tweak with no ticket"

EXT_ALLOW="$tmp/ticket-id-internal-authors.txt"
printf '# test allowlist\nyotamleo\n' > "$EXT_ALLOW"
export TICKET_ID_INTERNAL_AUTHORS_FILE="$EXT_ALLOW"
EXT_COMMITS='[{"oid":"111111111111111111111111111111111111111a","messageHeadline":"fix(hooks): [SCRUM-1] [#4078] one","messageBody":"Platforms tested: linux\nSecurity reviewed: manual"},{"oid":"222222222222222222222222222222222222222b","messageHeadline":"fix(hooks): [SCRUM-1] [#4078] two","messageBody":""},{"oid":"333333333333333333333333333333333333333c","messageHeadline":"test(hooks): [SCRUM-1] [#4079] three","messageBody":""}]'

reset_stubs
STUB_AUTHOR=Goomal STUB_PR_TITLE='fix(hooks): ['"$KP"'-100] thing' STUB_COMMITS="$EXT_COMMITS"
rc=0; out="$(run)" || rc=$?
contains "external-author keyed title: check 6 passes" "$out" "[PASS] 6."
contains "external-author keyed title: exemption line is not silent" "$out" "external contributor and the PR title carries a ticket ID"
contains "external-author keyed title: names the author" "$out" "PR author Goomal"

STUB_PR_TITLE='fix(hooks): a title with no ticket'
rc=0; out="$(run)" || rc=$?
contains "external-author unkeyed title: check 6 fails" "$out" "[FAIL] 6."

STUB_AUTHOR=yotamleo STUB_PR_TITLE='fix(hooks): ['"$KP"'-100] thing'
rc=0; out="$(run)" || rc=$?
contains "internal-author keyed title: check 6 fails" "$out" "[FAIL] 6."
contains "internal-author keyed title: names the subject" "$out" "[#4078] one"

MERGE_OID=deadbeefdeadbeefdeadbeefdeadbeefdeadbeef
STUB_AUTHOR=Goomal STUB_MERGE_OIDS="$MERGE_OID"
STUB_COMMITS='[{"oid":"'"$MERGE_OID"'","messageHeadline":"Merge remote-tracking branch '"'"'origin/main'"'"' into fix/x","messageBody":"Platforms tested: linux\nSecurity reviewed: manual"},{"oid":"111111111111111111111111111111111111111a","messageHeadline":"fix(x): ['"$KP"'-1] tweak","messageBody":""}]'
rc=0; out="$(run)" || rc=$?
contains "external-author merge + keyed: check 6 passes" "$out" "[PASS] 6. every commit subject carries a ticket ID"

STUB_COMMITS="$EXT_COMMITS"; unset STUB_MERGE_OIDS
rc=0; out="$(STUB_AUTHOR_EMPTY=1 run)" || rc=$?
contains "empty author: check 6 fails closed" "$out" "[FAIL] 6."
rc=0; out="$(TICKET_ID_INTERNAL_AUTHORS_FILE="$tmp/no-such-allowlist" run)" || rc=$?
contains "unreadable allowlist: check 6 fails closed" "$out" "[FAIL] 6."

STUB_AUTHOR=dependabot
rc=0; out="$(run)" || rc=$?
contains "bot author: check 6 fails" "$out" "[FAIL] 6."
STUB_AUTHOR=app/dependabot
rc=0; out="$(run)" || rc=$?
contains "app/ bot author: check 6 fails" "$out" "[FAIL] 6."
unset TICKET_ID_INTERNAL_AUTHORS_FILE

reset_stubs
rc=0; out="$(run)" || rc=$?
contains "coverage all-done: check 7 passes" "$out" "[PASS] 7."

reset_stubs
STUB_BODY='## Summary\nthing\n'
rc=0; out="$(run)" || rc=$?
check "coverage missing section: exit 1" "$rc" "1"
contains "coverage missing section: check 7 fails" "$out" "[FAIL] 7."
notcontains "coverage missing section: check 24 is not the failure" "$out" "[FAIL] 24."

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: deferred -> '"$KP"'-99999\n'
rc=0; out="$(run)" || rc=$?
check "coverage deferred to nonexistent key: exit 1" "$rc" "1"
contains "coverage nonexistent key: check 7 fails" "$out" "[FAIL] 7."
contains "coverage nonexistent key: names the key" "$out" "$KP-99999"

for st in 51 52 53; do
    reset_stubs
    STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: deferred \xe2\x86\x92 HIMMEL-'"$st"'\n'
    seed_deferral "HIMMEL-$st"
    rc=0; out="$(run)" || rc=$?
    check "coverage deferred to closed key HIMMEL-$st: exit 1" "$rc" "1"
    contains "coverage closed key HIMMEL-$st: check 7 fails" "$out" "[FAIL] 7."
    contains "coverage closed key HIMMEL-$st: names the closed status" "$out" "HIMMEL-$st already"
done

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: deferred \xe2\x86\x92 '"$KP"'-50\n'
seed_deferral $KP-50
rc=0; out="$(run)" || rc=$?
check "coverage deferred to open key: exit 0" "$rc" "0"
contains "coverage open key: check 7 passes" "$out" "[PASS] 7."

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: deferred -> '"$KP"'-200\n'
rc=0; out="$(run)" || rc=$?
check "coverage deferred to a raw-created newer ticket: exit 1" "$rc" "1"
contains "coverage raw-created ticket: check 7 fails" "$out" "[FAIL] 7."
contains "coverage raw-created ticket: names the key and the residual verb" "$out" "$KP-200 was made by a raw jira create"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: deferred -> '"$KP"'-201\n'
seed_deferral $KP-201
rc=0; out="$(run)" || rc=$?
check "coverage deferred to a residual-labelled newer ticket: exit 0" "$rc" "0"
contains "coverage residual-labelled ticket: check 7 passes" "$out" "[PASS] 7."

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: deferred -> '"$KP"'-202\n'
seed_deferral $KP-202
rc=0; out="$(run)" || rc=$?
check "coverage deferred to a residual-depth-only label: exit 1" "$rc" "1"
contains "coverage residual-depth-only label: names the raw-create refusal" "$out" "$KP-202 was made by a raw jira create"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: deferred -> '"$KP"'-200\n'
STUB_PR_BRANCH='feat/'"$kp"'-300-later-ticket'
seed_deferral $KP-200
rc=0; out="$(run)" || rc=$?
check "coverage deferred to a ticket older than the PR's own: exit 0" "$rc" "0"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: deferred -> '"$KP"'-200\n'
STUB_PR_TITLE='feat(x): ['"$KP"'-300] a title that names a newer key'
rc=0; out="$(run)" || rc=$?
check "coverage: a PR title naming a newer key does not make an older raw ticket pass: exit 1" "$rc" "1"
contains "coverage title key ignored: names the raw-create refusal" "$out" "$KP-200 was made by a raw jira create"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: deferred -> '"$KP"'-200\n'
STUB_PR_TITLE='feat(x): ['"$KP"'-300] a title that names a newer key'
STUB_PR_BRANCH=''
seed_deferral $KP-200
rc=0; out="$(run)" || rc=$?
check "coverage: an empty branch name leaves no own key, only the residual label passes: exit 1" "$rc" "1"
contains "coverage empty branch: names the raw-create refusal" "$out" "$KP-200 was made by a raw jira create"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: deferred -> '"$KP"'-203\n'
rc=0; out="$(run)" || rc=$?
check "coverage: a description line reading 'Labels: residual' is not the label: exit 1" "$rc" "1"
contains "coverage fake label line: names the raw-create refusal" "$out" "$KP-203 was made by a raw jira create"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: deferred -> '"$KP"'-50\n'
STUB_JIRA_DOWN=1
rc=0; out="$(run)" || rc=$?
check "coverage jira unreachable: exit 1" "$rc" "1"
contains "coverage jira unreachable: reads UNKNOWN" "$out" "UNKNOWN"
case "$out" in *"[PASS] 7."*) echo "FAIL - coverage jira unreachable: must not PASS"; fails=$((fails+1)) ;; *) echo "ok - coverage jira unreachable: no PASS" ;; esac

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: maybe later\n'
rc=0; out="$(run)" || rc=$?
check "coverage unmarked line: exit 1" "$rc" "1"
contains "coverage unmarked line: check 7 fails" "$out" "[FAIL] 7."

reset_stubs
STUB_BODY='## Ticket coverage\n'
rc=0; out="$(run)" || rc=$?
check "coverage empty section: exit 1" "$rc" "1"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: not done\n'
rc=0; out="$(run)" || rc=$?
check "coverage 'not done': exit 1" "$rc" "1"
contains "coverage 'not done': check 7 fails" "$out" "[FAIL] 7."

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done pending verification\n'
rc=0; out="$(run)" || rc=$?
check "coverage 'done pending verification': exit 1" "$rc" "1"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done.\n- ask two: **done**\n'
rc=0; out="$(run)" || rc=$?
check "coverage 'done.' / bold done: exit 0" "$rc" "0"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-54\n'
rc=0; out="$(run)" || rc=$?
check "coverage blank jira status: exit 1" "$rc" "1"
contains "coverage blank jira status: reads UNKNOWN" "$out" "UNKNOWN"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50 pending verification\n'
seed_deferral $KP-50
rc=0; out="$(run)" || rc=$?
check "coverage deferral with trailing prose: exit 1" "$rc" "1"
contains "coverage deferral with trailing prose: names the unmarked line" "$out" "unmarked line"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50.\n- ask two: deferred \xe2\x86\x92 **'"$KP"'-50**\n'
seed_deferral $KP-50
rc=0; out="$(run)" || rc=$?
check "coverage deferral with trailing punctuation/bold: exit 0" "$rc" "0"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-55\n'
rc=0; out="$(run)" || rc=$?
check "coverage malformed jira reply: exit 1" "$rc" "1"
contains "coverage malformed jira reply: reads UNKNOWN" "$out" "UNKNOWN"


reset_stubs
rc=0; out="$(run7)" || rc=$?
check "only 7 clean body: exit 0" "$rc" "0"
contains "only 7 clean body: check 7 passes" "$out" "[PASS] 7."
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
check "only 7 ignores items 1-6: exit 0" "$rc" "0"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: done pending verification\n- ask three: deferred -> '"$KP"'-50 (see thread)\n'
rc=0; out="$(run7)" || rc=$?
check "only 7 trailing text: exit 1" "$rc" "1"
contains "only 7 trailing text: names the failing line" "$out" "ask two: done pending verification"
contains "only 7 trailing text: names the second failing line" "$out" "ask three: deferred -> $KP-50 (see thread)"
contains "only 7 trailing text: prints the done shape" "$out" "- <ask>: done"
contains "only 7 trailing text: prints the deferred shape" "$out" "- <ask>: deferred → HIMMEL-<n>"
contains "only 7 trailing text: says marker LAST" "$out" "marker LAST"
contains "only 7 trailing text: says FAIL" "$out" "COVERAGE-LINT FAIL"

O_READER="$(cd "$(dirname "$SCRIPT")/../../.." && pwd)/scripts/lib/pr_remainder.py"
o_ar='\xe2\x86\x92'
o_body() { printf '## Ticket coverage\\n- ask one: done\\n- %s\\n' "$1"; }
o_bsdpath=$PATH
if date -u -d 2026-01-01 +%s >/dev/null 2>&1; then # gnu-ok: the probe itself, the shim below needs a GNU date
    mkdir -p "$tmp/bsd"
    cat >"$tmp/bsd/date" <<'EOS'
#!/usr/bin/env bash
real=$BSD_SHIM_REAL_DATE
orig=("$@")
j=0 r="" v="" out="" fmt="" str=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        -d) echo "date: illegal option -- d" >&2; exit 1 ;;
        -j) j=1; shift ;;
        -f) fmt=${2:-}; str=${3:-}; shift 3 ;;
        -r) r=${2:-}; shift 2 ;;
        -v*) v=${1#-v-}; v=${v%d}; shift ;;
        +*) out=$1; shift ;;
        *) shift ;;
    esac
done
if [ "$j" = 1 ]; then
    case "$fmt" in
        %Y-%m-%d)
            base=$("$real" -u -d "${str:0:7}-01" +%s) || exit 1
            e=$((base + (10#${str:8:2} - 1) * 86400)) ;;
        *) e=$("$real" -u -d "$str" +%s) || exit 1 ;;
    esac
    exec "$real" -u -d "@$e" "$out"
fi
[ -z "$r" ] || exec "$real" -u -d "@$r" "$out"
[ -z "$v" ] || exec "$real" -u -d "$v days ago" "$out"
exec "$real" "${orig[@]}"
EOS
    chmod +x "$tmp/bsd/date"
    BSD_SHIM_REAL_DATE=$(command -v date)
    export BSD_SHIM_REAL_DATE
    o_bsdpath="$tmp/bsd:$PATH"
fi
o7() {
    reset_stubs
    STUB_BODY="$(o_body "$3")"
    rc=0; out="$(TICKET_STATUS_NOW=${O_NOW_ROW:-$O_NOW} PATH="${4:-$PATH}" run7)" || rc=$?
    check "$1: exit $2" "$rc" "$2"
    if [ "$2" = 0 ]; then contains "$1: says PASS" "$out" "COVERAGE-LINT PASS"; else contains "$1: says FAIL" "$out" "COVERAGE-LINT FAIL"; fi
}
o7 "9561 S4a 7c: an owed line to the operator two days out passes" 0 "live proof: owed $o_ar operator by $(o_day 2)"
o7 "9561 S4a 7c: an owed line passes under the BSD date shim (the control)" 0 "live proof: owed $o_ar operator by $(o_day 2)" "$o_bsdpath"
o7 "9561 S4a 7c: a -> arrow, chief and today itself pass" 0 "x: owed -> chief by $(o_day 0)"
o7 "9561 S4a 7c: the day 14 days out passes" 0 "x: owed $o_ar chief by $(o_day 14)"
o7 "9561 S4a 7c: a who other than chief or operator fails" 1 "x: owed $o_ar bob by $(o_day 2)"
o7 "9561 S4a 7c: no date fails" 1 "x: owed $o_ar chief"
o7 "9561 S4a 7c: an impossible month fails" 1 "x: owed $o_ar chief by 2026-13-40"
o7 "9561 S4a 7c: 2026-02-30 fails" 1 "x: owed $o_ar chief by 2026-02-30"
o7 "9561 S4a 7c: 2026-02-30 fails under the BSD date shim" 1 "x: owed $o_ar chief by 2026-02-30" "$o_bsdpath"
o7 "9561 S4a 7c: yesterday fails" 1 "x: owed $o_ar chief by $(o_day -1)"
o7 "9561 S4a 7c: 15 days out fails" 1 "x: owed $o_ar chief by $(o_day 15)"
o7 "9561 S4a 7c: 15 days out fails under the BSD date shim" 1 "x: owed $o_ar chief by $(o_day 15)" "$o_bsdpath"
contains "9561 S4a 7c: a failing owed line prints the owed shape" "$out" "owed → chief|operator|proof by YYYY-MM-DD"
TICKET_STATUS_AWAIT_MAX=7d o7 "9561 S4a 7c: AWAIT_MAX=7d does not shrink the window (10 days out passes)" 0 "x: owed $o_ar chief by $(o_day 10)"
TICKET_STATUS_AWAIT_MAX=30d o7 "9561 S4a 7c: AWAIT_MAX=30d does not widen the window (15 days out fails)" 1 "x: owed $o_ar chief by $(o_day 15)"
O_NOW_ROW=$((O_NOW - 20 * 86400)) o7 "9561 S4a 7c: item 7 reads TICKET_STATUS_NOW, not the wall clock" 1 "x: owed $o_ar chief by $(o_day 2)"
O_NOW_ROW=$((O_NOW - 20 * 86400)) o7 "9561 S4a 7c: the seam row's control: a date inside the seam window passes" 0 "x: owed $o_ar chief by $(o_day -19)"
O_NOW_ROW="0$O_NOW" o7 "9561 S4a 7c: a clock with a leading zero is read as decimal, so a date 20 days out still fails" 1 "x: owed $o_ar chief by $(o_day 20)"
O_NOW_ROW="0$O_NOW" o7 "9561 S4a 7c: a clock with a leading zero is read as decimal, so a date 2 days out passes" 0 "x: owed $o_ar chief by $(o_day 2)"
mkdir -p "$tmp/nodate"
printf '#!/usr/bin/env bash\ncase "$*" in *+%%s*) exit 0 ;; esac\nexec %s "$@"\n' "$(command -v date)" > "$tmp/nodate/date"
chmod +x "$tmp/nodate/date"
O_NOW_ROW=x o7 "9561 S4a 7c: a date that prints no epoch fails item 7 closed" 1 "x: owed $o_ar chief by $(o_day 2)" "$tmp/nodate:$PATH"
contains "9561 S4a 7c: the no-epoch failure says the window cannot be computed" "$out" "cannot compute the owed window"
o_d=$(o_day 3)
for o_pair in "owed $o_ar operator by $o_d|operator" "owed -> operator by $o_d|operator" "owed  $o_ar  operator  by  $o_d|operator" \
    "owed $o_ar\\toperator by $o_d|operator" "OWED $o_ar Operator By $o_d|operator" "Owed->chief by $o_d|chief"; do
    o_line=${o_pair%|*}; o_who=${o_pair##*|}
    o7 "9561 S4a 7c agree: item 7 accepts '$o_line'" 0 "x: $o_line"
    o_ans=$(printf '%b' "$(o_body "$o_line")" | python3 -I "$O_READER" $KP-100)
    case "$o_ans" in owed$'\t'"$o_who"$'\t'"$o_d"$'\t'*) o_said=ok ;; *) o_said="$o_ans" ;; esac
    check "9561 S4a 7c agree: the reader reads '$o_line' as owed<TAB>$o_who<TAB>$o_d" "$o_said" ok
done
for o_pair in "owed $o_ar bob by $o_d|remaining" "owed $o_ar chief by 2026-02-30|remaining" "owed chief by $o_d|none"; do
    o_line=${o_pair%|*}; o_kind=${o_pair##*|}
    o7 "9561 S4a 7c agree: item 7 refuses '$o_line'" 1 "x: $o_line"
    o_ans=$(printf '%b' "$(o_body "$o_line")" | python3 -I "$O_READER" $KP-100)
    case "$o_ans" in "$o_kind"|"$o_kind"$'\t'*) o_said=ok ;; *) o_said="$o_ans" ;; esac
    check "9561 S4a 7c agree: the reader reads '$o_line' as $o_kind, never owed" "$o_said" ok
done

o7raw() {
    reset_stubs
    STUB_BODY="$3"
    rc=0; out="$(TICKET_STATUS_NOW=$O_NOW run7)" || rc=$?
    check "$1: exit $2" "$rc" "$2"
    if [ "$2" = 0 ]; then contains "$1: says PASS" "$out" "COVERAGE-LINT PASS"; else contains "$1: says FAIL" "$out" "COVERAGE-LINT FAIL"; fi
}
o7raw "9561 S4a 7c: an owed line in a second coverage section is window-checked (2099 fails)" 1 "## Ticket coverage\\n- ask one: done\\n## Notes\\nx\\n## Ticket coverage\\n- b: owed $o_ar chief by 2099-01-01\\n"
o7raw "9561 S4a 7c: an owed line behind a form feed is window-checked (2099 fails)" 1 "## Ticket coverage\\n- ask one: done\\n## Notes\\n## x\\f## Ticket coverage\\f- b: owed $o_ar chief by 2099-01-01\\n"
o7raw "9561 S4a 7c: a second coverage section's owed line inside the window passes" 0 "## Ticket coverage\\n- ask one: done\\n## Notes\\nx\\n## Ticket coverage\\n- b: owed $o_ar chief by $(o_day 2)\\n"
o7raw "9561 S4a 7c: a second-section deferral to the branch's own key does not hide a 2000 owed line" 1 "## Ticket coverage\\n- ask one: owed $o_ar chief by $(o_day 2)\\n## Notes\\n## Ticket coverage\\n- y: deferred $o_ar $KP-100\\n- z: owed $o_ar chief by 2000-01-01\\n"

o_cnt() { printf '%s' "$out" | grep -oF -e "$1" | wc -l | tr -d ' '; }
o_d2=$(o_day 2); o_d30=$(o_day 30); o_d31=$(o_day 31); o_past=$(o_day -3)
o_judge="## Ticket coverage\\n- a: done\\n- sign the spec: owed $o_ar chief by $o_d2\\n"
o7raw "10656 R1: a + proof line 30 days out beside an in-window chief line fails" 1 "${o_judge}+ run the live proof: owed $o_ar proof by $o_d30\\n"
contains "10656 R1: names the 30-day date" "$out" "owed date $o_d30 is outside the window"
contains "10656 R1: names the 30-day line" "$out" "run the live proof"
o7raw "10656 R2: a second section's proof line 30 days out beside an in-window chief line fails" 1 "${o_judge}## Notes\\nx\\n## Ticket coverage\\n- run the live proof: owed $o_ar proof by $o_d30\\n"
contains "10656 R2: names the 30-day line" "$out" "owed date $o_d30 is outside the window"
o7raw "10656 R3: the judge's body, a past-dated + proof line, fails" 1 "${o_judge}+ run the live proof: owed $o_ar proof by $o_past\\n"
contains "10656 R3: names the past date" "$out" "owed date $o_past is outside the window"
o7raw "10656 R4: an owed line after an indented heading is window-checked" 1 "## Ticket coverage\\n- a: done\\n  ## Notes\\n- x: owed $o_ar proof by $o_d30\\n"
contains "10656 R4: names the 30-day line" "$out" "owed date $o_d30 is outside the window"
o7raw "10656 R5: the judge's body with its chief line 30 days out fails" 1 "## Ticket coverage\\n- a: done\\n- sign the spec: owed $o_ar chief by $o_d30\\n+ run the live proof: owed $o_ar proof by $o_past\\n"
check "10656 R5: the 30-day line is reported once" "$(o_cnt "owed date $o_d30 is outside")" "1"
check "10656 R5: the past line is reported once" "$(o_cnt "owed date $o_past is outside")" "1"
o7raw "10656 R6: two owed lines with tabs in their asks fail" 1 "## Ticket coverage\\n- a: done\\n- a\\tb: owed $o_ar proof by $o_d30\\n- c\\t\\td: owed $o_ar proof by $o_d31\\n"
check "10656 R6: the 30-day line is reported once" "$(o_cnt "owed date $o_d30 is outside")" "1"
check "10656 R6: the 31-day line is reported once" "$(o_cnt "owed date $o_d31 is outside")" "1"
o_long=$(printf 'l%.0s' $(seq 1 170))
o7raw "10656 R7: an owed line over 160 characters with a tab in its ask fails" 1 "## Ticket coverage\\n- a: done\\n- long\\t$o_long: owed $o_ar proof by $o_d30\\n"
check "10656 R7: the long line is reported once" "$(o_cnt "owed date $o_d30 is outside")" "1"
o7raw "10656 E1: a + done line passes" 0 "## Ticket coverage\\n- a: done\\n+ x: done\\n"
o7raw "10656 E2: a + not done line fails as unmarked" 1 "## Ticket coverage\\n- a: done\\n+ x: not done\\n"
contains "10656 E2: names the unmarked line" "$out" "unmarked line: + x: not done"
o7raw "10656 E3: a + deferral to a Done key fails" 1 "## Ticket coverage\\n- a: done\\n+ x: deferred $o_ar $KP-51\\n"
contains "10656 E3: names the Done key" "$out" "$KP-51 already Done"
o7raw "10656 F1a: a body whose only owed line is invalid fails on that line alone" 1 "## Ticket coverage\\n- a: done\\n- x: owed $o_ar bob by $o_d2\\n"
contains "10656 F1a: says the owed line is not accepted" "$out" "owed line is not accepted"
notcontains "10656 F1a: no whole-body read failure" "$out" "cannot read the body's owed line"
o7raw "10656 F1b: owed prose outside the coverage section passes" 0 "## Summary\\nowed $o_ar chief by 2000-01-01\\n\\n## Ticket coverage\\n- a: done\\n"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done pending verification\n'
rc=0; out="$(run)" || rc=$?
contains "full run trailing text: prints the accepted shape" "$out" "- <ask>: done"

rc=0; out="$(cd "$REPO" && HIMMEL_REPO="$REPO" bash "$SCRIPT" --only 6 "$PR" 2>&1)" || rc=$?
check "only 6 refused: exit 2" "$rc" "2"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: deferred -> '"$KP"'-200\n'
seed_deferral $KP-200
printf ''"$KP"'-100\t'"$KP"'-200\n' > "$tmp/links.db"; STUB_LINKS_DB="$tmp/links.db"
rc=0; out="$(run)" || rc=$?
check "links: a linked, higher-numbered, unlabelled target passes: exit 0" "$rc" "0"
contains "links: linked target: check 7 passes" "$out" "[PASS] 7."

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: deferred -> '"$KP"'-200\n'
seed_deferral $KP-200
printf ''"$KP"'-200\t'"$KP"'-100\n' > "$tmp/links.db"; STUB_LINKS_DB="$tmp/links.db"
rc=0; out="$(run)" || rc=$?
check "links: the link counts in the other direction: exit 0" "$rc" "0"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: deferred -> '"$KP"'-200\n'
seed_deferral $KP-200
rc=0; out="$(run)" || rc=$?
check "links: an unlinked, higher-numbered, unlabelled target is still refused: exit 1" "$rc" "1"
contains "links: unlinked target: names the raw-create refusal" "$out" "$KP-200 was made by a raw jira create"
contains "links: unlinked target: hint offers linking a plain ticket" "$out" "jira link $KP-100 $KP-200"
contains "links: unlinked target: hint names only the filed classes" "$out" "--fu-class escape|hardening"
notcontains "links: unlinked target: hint no longer offers --fu-class <c>" "$out" "--fu-class <c>"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: deferred -> '"$KP"'-200\n'
seed_deferral $KP-200
printf ''"$KP"'-300\t'"$KP"'-200\n' > "$tmp/links.db"; STUB_LINKS_DB="$tmp/links.db"
rc=0; out="$(run)" || rc=$?
check "links: a link from some other ticket does not count: exit 1" "$rc" "1"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: deferred -> '"$KP"'-200\n'
seed_deferral $KP-200
printf ''"$KP"'-100\t'"$KP"'-2000\n' > "$tmp/links.db"; STUB_LINKS_DB="$tmp/links.db"
rc=0; out="$(run)" || rc=$?
check "links: a link to a key sharing the target's prefix does not count: exit 1" "$rc" "1"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: deferred -> '"$KP"'-51\n'
seed_deferral $KP-51
printf ''"$KP"'-100\t'"$KP"'-51\n' > "$tmp/links.db"; STUB_LINKS_DB="$tmp/links.db"
rc=0; out="$(run)" || rc=$?
check "links: a linked but Done target is still refused: exit 1" "$rc" "1"
contains "links: linked Done target: names the status" "$out" "$KP-51 already Done"

s2() {
    reset_stubs
    STUB_BODY="$3"
    if [ "$4" != - ]; then printf '%b' "$4" > "$tmp/links.db"; STUB_LINKS_DB="$tmp/links.db"; fi
    [ "$5" = - ] || seed_deferral "$5"
    STUB_LINKS_FAIL="${6:-}"
    rc=0; out="$(run)" || rc=$?
    check "$1: exit $2" "$rc" "$2"
}
s2 "10657 G1: an open unlabelled key linked from the PR's ticket needs no ledger row" 0 '## Ticket coverage\n- a: done\n- b: deferred -> '"$KP"'-200\n' ''"$KP"'-100\t'"$KP"'-200\n' -
contains "10657 G1: check 7 passes" "$out" "[PASS] 7."
s2 "10657 G2: an open residual key linked from the PR's ticket needs no ledger row" 0 '## Ticket coverage\n- a: done\n- b: deferred -> '"$KP"'-201\n' ''"$KP"'-100\t'"$KP"'-201\n' -
contains "10657 G2: check 7 passes" "$out" "[PASS] 7."
s2 "10657 G3: an open older key linked from the PR's ticket needs no ledger row" 0 '## Ticket coverage\n- a: done\n- b: deferred -> '"$KP"'-50\n' ''"$KP"'-100\t'"$KP"'-50\n' -
contains "10657 G3: check 7 passes" "$out" "[PASS] 7."
s2 "10657 C1: a linked Done key fails" 1 '## Ticket coverage\n- a: done\n- b: deferred -> '"$KP"'-51\n' ''"$KP"'-100\t'"$KP"'-51\n' -
contains "10657 C1: names the status" "$out" "$KP-51 already Done"
notcontains "10657 C1: no second message" "$out" "has no deferred_to row"
s2 "10657 C2: an unlinked unlabelled newer key fails" 1 '## Ticket coverage\n- a: done\n- b: deferred -> '"$KP"'-200\n' - -
contains "10657 C2: names the raw-create refusal" "$out" "$KP-200 was made by a raw jira create"
notcontains "10657 C2: no second message" "$out" "has no deferred_to row"
s2 "10657 C3: the PR's own key fails" 1 '## Ticket coverage\n- a: done\n- b: deferred -> '"$KP"'-100\n' ''"$KP"'-100\t'"$KP"'-100\n' -
contains "10657 C3: names the own ticket" "$out" "$KP-100 is the PR's own ticket"
notcontains "10657 C3: no second message" "$out" "has no deferred_to row"
s2 "10657 C4: an unlinked older key with no ledger row fails" 1 '## Ticket coverage\n- a: done\n- b: deferred -> '"$KP"'-50\n' - -
contains "10657 C4: names the missing row" "$out" "$KP-50 is deferred in the body but has no deferred_to row"
s2 "10657 C5: a links failure for an older key with no ledger row fails closed" 1 '## Ticket coverage\n- a: done\n- b: deferred -> '"$KP"'-50\n' - - 1
contains "10657 C5: says UNKNOWN" "$out" "$KP-50 UNKNOWN (jira links failed for $KP-100"
check "10657 C5: the UNKNOWN is printed once" "$(o_cnt "$KP-50 UNKNOWN (jira links failed")" "1"
notcontains "10657 C5: no missing-row message" "$out" "$KP-50 is deferred in the body"
s2 "10657 C6: a non-strict deferral to a linked key fails as unmarked" 1 '## Ticket coverage\n- a: done\n- b: deferred -> '"$KP"'-200 (later)\n' ''"$KP"'-100\t'"$KP"'-200\n' -
contains "10657 C6: names the unmarked line" "$out" "unmarked line: - b: deferred -> $KP-200 (later)"
s2 "10657 C7: an unlinked residual key with no ledger row fails" 1 '## Ticket coverage\n- a: done\n- b: deferred -> '"$KP"'-201\n' - -
contains "10657 C7: names the missing row" "$out" "$KP-201 is deferred in the body but has no deferred_to row"
contains "10657 C7: names the link to make" "$out" "jira link $KP-100 $KP-201"
s2 "10657 C8: a links failure for a newer key with no ledger row fails" 1 '## Ticket coverage\n- a: done\n- b: deferred -> '"$KP"'-200\n' - - 1
check "10657 C8: the UNKNOWN is printed once" "$(o_cnt "$KP-200 UNKNOWN (jira links failed")" "1"
s2_n=$(o_cnt "$KP-200 is deferred in the body")
check "10657 C8: no missing-row message" "$s2_n" "0"
s2 "10657 O1: a ledger-backed older key passes with links failing" 0 '## Ticket coverage\n- a: done\n- b: deferred -> '"$KP"'-50\n' - $KP-50 1
contains "10657 O1: check 7 passes" "$out" "[PASS] 7."
s2 "10657 O2: an older key on two lines with no ledger row fails" 1 '## Ticket coverage\n- a: deferred -> '"$KP"'-50\n- b: deferred -> '"$KP"'-50\n' - -
s2_n=$(o_cnt "$KP-50 is deferred in the body")
check "10657 O2: the missing row is reported once" "$s2_n" "1"
cat > "$tmp/jira-count" <<EOS
#!/usr/bin/env bash
printf '%s %s\n' "\$1" "\${2:-}" >> "$tmp/jira-calls.log"
exec "$tmp/bin/jira-stub" "\$@"
EOS
chmod +x "$tmp/jira-count"
: > "$tmp/jira-calls.log"
RUN_JIRA_CMD="$tmp/jira-count" s2 "10657 L1: a linked newer key on two lines passes" 0 '## Ticket coverage\n- a: deferred -> '"$KP"'-200\n- b: deferred -> '"$KP"'-200\n' ''"$KP"'-100\t'"$KP"'-200\n' -
check "10657 L1: one links call per line and none more" "$(grep -c '^links ' "$tmp/jira-calls.log")" "2"
: > "$tmp/jira-calls.log"
RUN_JIRA_CMD="$tmp/jira-count" s2 "10657 L2: a linked older key on two lines passes" 0 '## Ticket coverage\n- a: deferred -> '"$KP"'-50\n- b: deferred -> '"$KP"'-50\n' ''"$KP"'-100\t'"$KP"'-50\n' -
check "10657 L2: one links call for the key" "$(grep -c '^links ' "$tmp/jira-calls.log")" "1"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: done\n'
seed_deferral $KP-50
rc=0; out="$(run)" || rc=$?
check "ledger: a ledger deferral absent from the body: exit 1" "$rc" "1"
contains "ledger: absent from body: names the key" "$out" "$KP-50 is deferred in the CR ledger"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: deferred -> '"$KP"'-50\n'
rc=0; out="$(run)" || rc=$?
check "ledger: a body deferral with no ledger row: exit 1" "$rc" "1"
contains "ledger: no row: names the key" "$out" "$KP-50 is deferred in the body but has no deferred_to row"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n- ask two: deferred -> '"$KP"'-201\n- ask three: deferred -> '"$KP"'-50\n- ask four: done\n'
seed_deferral $KP-201; seed_deferral $KP-50
rc=0; out="$(run)" || rc=$?
check "ledger: matching sets pass: exit 0" "$rc" "0"
contains "ledger: matching sets: check 7 passes" "$out" "[PASS] 7."

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
seed_deferral $KP-50 deadbeefdeadbeefdeadbeefdeadbeefdeadbeef
rc=0; out="$(run)" || rc=$?
check "ledger: a deferral recorded at another head does not count: exit 1" "$rc" "1"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
seed_deferral $KP-50 "${SHA:0:12}"
rc=0; out="$(run)" || rc=$?
check "ledger: an abbreviated head spelling matches: exit 0" "$rc" "0"

REVHEAD=cafebabecafebabecafebabecafebabecafebabe
SEED_BRANCH=feat/"$kp"-100-thing

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
seed_deferral $KP-50 "$REVHEAD"; seed_descendant "$REVHEAD"
rc=0; out="$(run)" || rc=$?
check "descendant: a deferral at the reviewed head counts at a trivial-descendant PR head: exit 0" "$rc" "0"
contains "descendant: reviewed-head deferral: check 7 passes" "$out" "[PASS] 7."

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n'
seed_deferral $KP-50 "$REVHEAD"; seed_descendant "$REVHEAD"
rc=0; out="$(run)" || rc=$?
check "descendant: a reviewed-head deferral absent from the body: exit 1" "$rc" "1"
contains "descendant: absent from body: names the key" "$out" "$KP-50 is deferred in the CR ledger"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
seed_deferral $KP-50 "$REVHEAD"; seed_descendant "$REVHEAD" other
rc=0; out="$(run)" || rc=$?
check "descendant: a descendant row of another branch does not reach the deferral: exit 1" "$rc" "1"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
SEED_BRANCH=b seed_deferral $KP-50 "$REVHEAD"; SEED_BRANCH=b seed_descendant "$REVHEAD"
rc=0; out="$(run)" || rc=$?
check "descendant: a descendant row of a branch other than the PR's does not count, though the finding shares it: exit 1" "$rc" "1"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
SEED_BRANCH=other seed_deferral $KP-50 "$REVHEAD"; seed_descendant "$REVHEAD"
rc=0; out="$(run)" || rc=$?
check "descendant: a finding of another branch at the reviewed head does not count through the PR branch's row: exit 1" "$rc" "1"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
seed_deferral $KP-50 deadbeefdeadbeefdeadbeefdeadbeefdeadbeef; seed_descendant "$REVHEAD"
rc=0; out="$(run)" || rc=$?
check "descendant: a deferral at a head the descendant row does not name does not count: exit 1" "$rc" "1"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
seed_deferral $KP-50 "$REVHEAD"
rc=0; out="$(run)" || rc=$?
check "descendant: no trivial-descendant row, the reviewed-head deferral does not count: exit 1" "$rc" "1"
contains "descendant: no row: names the key" "$out" "$KP-50 is deferred in the body but has no deferred_to row"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
printf '{"kind":"finding","ts":"t","branch":"%s","head":"%s","model":"codex","finding_id":"codex-9","severity":"sug","verdict":"agreed","artifact":"diff","perspective":"off"}\n{"kind":"amend","ts":"t","branch":"%s","target_head":"%s","finding_id":"codex-9","artifact":"diff","perspective":"off","set":{"verdict":"deferred","deferred_to":"'"$KP"'-50","fu_class":"polish"}}\n' "$SEED_BRANCH" "$REVHEAD" "$SEED_BRANCH" "$REVHEAD" >> "$LEDGER"
seed_descendant "$REVHEAD"
rc=0; out="$(run)" || rc=$?
check "descendant: an amend-made deferral at the reviewed head counts: exit 0" "$rc" "0"

TS_ROOT="$tmp/ts-handovers"; TS_CACHE="$tmp/ts-cache"
TS_STEM="$KP-100-N100-thing-2026-11-24"
TS_DOC="$TS_ROOT/u/himmel/$TS_STEM.md"; TS_LOG="$TS_CACHE/launch-logs/$TS_STEM.log"
mkdir -p "$TS_ROOT/u/himmel" "$TS_CACHE/launch-logs"
ts_fixture() {
    printf '# brief\n\n## Results (newest at the bottom)\n- 10:00 LIVE — started\n' > "$TS_DOC"
    printf 'headed-arm-worker: profile=worker-impl lane=native model=m role=worker session=%s launched=2026-11-24T10:00:00Z\n' "$TS_STEM" > "$TS_LOG"
}
cat > "$tmp/bin/jira-comments-stub" <<'STUB'
#!/usr/bin/env bash
if [ "$1" = "comments" ] && [ "${3:-}" = "--json" ]; then
    [ -z "${STUB_COMMENTS_FAIL:-}" ] || { echo "jira: comments @@KP@@-100 failed: HTTP 500" >&2; exit 1; }
    printf '%s' "${STUB_COMMENTS:-[]}"
    exit 0
fi
exec "$STUB_JIRA_BASE" "$@"
STUB
sed "s/@@KP@@/$KP/g" "$tmp/bin/jira-comments-stub" > "$tmp/bin/jira-comments-stub.tmp" && mv "$tmp/bin/jira-comments-stub.tmp" "$tmp/bin/jira-comments-stub"
chmod +x "$tmp/bin/jira-comments-stub"
ts_run() {
    rc=0
    out="$(
        export HANDOVER_DIR="$TS_ROOT" STUB_JIRA_BASE="$tmp/bin/jira-stub" STUB_COMMENTS="$1" STUB_COMMENTS_FAIL="${TS_FAIL:-}"
        RUN_LAUNCH_CACHE="$TS_CACHE" RUN_JIRA_CMD="$tmp/bin/jira-comments-stub" run
    )" || rc=$?
}
TS_NEW='[{"id":"10001","created":"2026-11-24T12:30:00.000+0100","author":"Yotam","body":"steer: widen the Writes"}]'
TS_OLD='[{"id":"10002","created":"2026-11-24T10:30:00.000+0100","author":"Yotam","body":"older steer"}]'
TS_MACHINE='[{"id":"10003","created":"2026-11-24T12:30:00.000+0100","author":"Yotam","body":"WORKER N100 (live)\nPRs: none"},{"id":"10004","created":"2026-11-24T12:31:00.000+0100","author":"Yotam","body":"[release-ruling R-1] RULING audit copy"}]'

reset_stubs; ts_fixture
ts_run "$TS_NEW"
check "21: a comment newer than the launch with no TICKET-SEEN line: exit 1" "$rc" "1"
contains "21: it names the comment id" "$out" "[FAIL] 21."
contains "21: it quotes the comment" "$out" "steer: widen the Writes"
contains "21: it names the doc to put the line in" "$out" "$TS_DOC"

reset_stubs; ts_fixture
printf -- '- 12:00 LIVE — TICKET-SEEN 10001 widened Writes\n' >> "$TS_DOC"
ts_run "$TS_NEW"
check "21: the same comment with its TICKET-SEEN line: exit 0" "$rc" "0"
contains "21: the same comment with its TICKET-SEEN line passes" "$out" "[PASS] 21."

reset_stubs; ts_fixture
ts_run '[{"id":"10005","created":"2026-11-24T12:30:00.000+0100","author":"","body":"steer without an author"}]'
contains "21: a comment with no author still prints its text, not a shifted field" "$out" "by unknown at 2026-11-24T12:30:00.000+0100"
contains "21: a comment with no author keeps its quoted text" "$out" "\"steer without an author\""

reset_stubs; ts_fixture
printf -- '- 12:00 LIVE — TICKET-SEEN 99999 some other comment\n' >> "$TS_DOC"
ts_run "$TS_NEW"
check "21: a TICKET-SEEN line for another id does not acknowledge it: exit 1" "$rc" "1"

reset_stubs; ts_fixture
ts_run "$TS_OLD"
check "21: a comment older than the launch needs no line: exit 0" "$rc" "0"
contains "21: a comment older than the launch passes" "$out" "[PASS] 21."

reset_stubs; ts_fixture
ts_run "$TS_MACHINE"
check "21: a worker status comment and a release-ruling audit copy need no line: exit 0" "$rc" "0"

reset_stubs; ts_fixture; rm -f "$TS_LOG"
ts_run "$TS_NEW"
check "21: no launch record says so and does not fail on that alone: exit 0" "$rc" "0"
contains "21: no launch record is a WARN naming it" "$out" "[WARN] 21."
contains "21: no launch record is named" "$out" "no launch record"

reset_stubs; ts_fixture; rm -f "$TS_DOC"
ts_run "$TS_NEW"
check "21: no worker doc says so and does not fail on that alone: exit 0" "$rc" "0"
contains "21: no worker doc is a WARN naming it" "$out" "no worker handover doc"

reset_stubs; ts_fixture
STUB_PR_TITLE="chore: a title with no key"
ts_run "$TS_NEW"
contains "21: no ticket key in the title says so" "$out" "[WARN] 21. ticket comments not checked"
notcontains "21: no ticket key in the title never fails check 21" "$out" "[FAIL] 21."

reset_stubs; ts_fixture
TS_FAIL=1 ts_run "$TS_NEW"
check "21: an unreadable comment list does not fail the run on its own: exit 0" "$rc" "0"
contains "21: an unreadable comment list is a WARN" "$out" "[WARN] 21."

reset_stubs; ts_fixture
RUN_MODE=only7 ts_run "$TS_NEW"
check "21: --only 7 runs it too, so a worker sees it before READY: exit 1" "$rc" "1"
contains "21: --only 7 prints the FAIL" "$out" "[FAIL] 21."
contains "21: --only 7 ends COVERAGE-LINT FAIL" "$out" "COVERAGE-LINT FAIL"
reset_stubs; ts_fixture
printf -- '- 12:00 LIVE — TICKET-SEEN 10001 widened Writes\n' >> "$TS_DOC"
RUN_MODE=only7 ts_run "$TS_NEW"
check "21: --only 7 with the TICKET-SEEN line: exit 0" "$rc" "0"
contains "21: --only 7 with the TICKET-SEEN line ends COVERAGE-LINT PASS" "$out" "COVERAGE-LINT PASS"
unset RUN_MODE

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

(
rn_f0=$fails

rn_real="$(cd "$HERE/../../.." && pwd)"
rn_bucket_dir="$(basename "$(dirname "$(git -C "$rn_real" rev-parse --path-format=absolute --git-common-dir)")")"
# shellcheck source=scripts/lib/himmel-tmp.sh
. "$HERE/../../lib/himmel-tmp.sh" || exit 1
rn_tmp="$(himmel_tmp_mkdir test-ready-check-rc)" || exit 1
trap 'rm -rf "$rn_tmp"' EXIT
rn_own="$rn_tmp/own/$rn_bucket_dir"; rn_repo="$rn_tmp/repo"
mkdir -p "$rn_tmp/bin" "$rn_tmp/handover" "$rn_tmp/cache/launch-logs" "$rn_tmp/disktmp" "$rn_tmp/t3" "$rn_tmp/home/.config/himmel" "$rn_tmp/home/.claude/projects/nat" || exit 1
printf '%s\n' "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" > "$rn_tmp/home/.config/himmel/go-hmac.key"
chmod 600 "$rn_tmp/home/.config/himmel/go-hmac.key"
rn_url="$(git -C "$rn_real" remote get-url origin)"
rn_g() { git -c user.email=t@t.test -c user.name=t -c commit.gpgsign=false "$@"; }
mkdir -p "$rn_own/scripts/lib" "$rn_own/scripts/cr" "$rn_own/scripts/handover/chief-kit" "$rn_own/scripts/ci" || exit 1
for rn_sub in lib cr handover/chief-kit; do
    for rn_f in "$rn_real/scripts/$rn_sub"/*; do ln -s "$rn_f" "$rn_own/scripts/$rn_sub/${rn_f##*/}"; done
done
for rn_f in "$rn_real/scripts/handover"/*; do [ "${rn_f##*/}" = chief-kit ] || ln -s "$rn_f" "$rn_own/scripts/handover/${rn_f##*/}"; done
for rn_f in "$rn_real/scripts"/*; do [ -e "$rn_own/scripts/${rn_f##*/}" ] || [ -L "$rn_own/scripts/${rn_f##*/}" ] || ln -s "$rn_f" "$rn_own/scripts/${rn_f##*/}"; done
for rn_f in lib/go-gate.sh lib/git-clean.sh lib/load-dotenv.sh lib/user-slug.sh lib/handover-path.sh lib/version-bump-only.sh cr/review-round.sh handover/chief-kit/delta-class.sh handover/chief-kit/ready-check.sh; do
    rm -f "$rn_own/scripts/$rn_f"; cp "$rn_real/scripts/$rn_f" "$rn_own/scripts/$rn_f"
done
rn_g init -q -b main "$rn_own"
printf '^trusted/\n' > "$rn_own/scripts/ci/ci-trust-paths.txt"
printf 'base\n' > "$rn_own/a.txt"
rn_g -C "$rn_own" add scripts/ci/ci-trust-paths.txt a.txt && rn_g -C "$rn_own" commit -q -m base || exit 1
rn_base="$(rn_g -C "$rn_own" rev-parse HEAD)"
rn_g -C "$rn_own" remote add origin "$rn_url"
rn_g -C "$rn_own" update-ref refs/remotes/origin/main HEAD
rn_g clone -q "$rn_own" "$rn_repo" && rn_g -C "$rn_repo" remote set-url origin "$rn_url" && rn_g -C "$rn_repo" checkout -q -b feat/cn-demo || exit 1
rn_commit() {
    mkdir -p "$rn_repo/$(dirname "$1")"
    if [ "$2" = first ]; then { printf '%s\n' "$3"; tail -n +2 "$rn_repo/$1"; } > "$rn_repo/$1.new" && mv "$rn_repo/$1.new" "$rn_repo/$1"; else printf '%s\n' "$3" >> "$rn_repo/$1"; fi
    rn_g -C "$rn_repo" add -A && rn_g -C "$rn_repo" commit -q -m "c $1 $3" && rn_g -C "$rn_repo" rev-parse HEAD
}
rn_J=$(rn_commit a.txt append j)
rn_H1=$(rn_commit a.txt first base1)
rn_g -C "$rn_repo" checkout -q -b cn-trust "$rn_J"; rn_HT=$(rn_commit trusted/x.txt append t)
rn_g -C "$rn_repo" checkout -q feat/cn-demo
rn_led="$rn_repo/.git/cr-critic-scores.jsonl"
rn_x() {
    ( cd "$rn_repo" && env PATH="$rn_tmp/bin:$PATH" HOME="$rn_tmp/home" HANDOVER_DIR="$rn_tmp/handover" USER_SLUG=tuser HIMMEL_TMP_ROOT="$rn_tmp/disktmp" \
        HIMMELCTL_CACHE_DIR="$rn_tmp/cache" HIMMEL_ROUTE_LEDGER="$rn_tmp/route-ledger.jsonl" T3_SEND_BIN="$rn_tmp/bin/t3" T3_FIXTURE_DIR="$rn_tmp/t3" \
        CR_LEDGER="$rn_led" HIMMEL_REPO="$rn_repo" CF_PR_SHA="${RN_SHA:-}" CLAUDE_CODE_SESSION_ID="" "$@" )
}
cat > "$rn_tmp/bin/t3" <<'RNT3'
#!/usr/bin/env bash
if [ "${1:-}" = thread ] && [ "${2:-}" = show ]; then
    case "${3:-}" in ""|*/*|*..*) exit 1 ;; esac
    [ -f "$T3_FIXTURE_DIR/${3}.json" ] || exit 1
    cat "$T3_FIXTURE_DIR/${3}.json"
    exit 0
fi
exit 2
RNT3
cat > "$rn_tmp/bin/gh" <<'RNGH'
#!/usr/bin/env bash
if [ "${1:-}" = pr ] && [ "${2:-}" = view ]; then
    printf '{"state":"OPEN","headRefName":"feat/cn-demo","headRefOid":"%s","url":"https://github.com/acme/himmel/pull/%s"}\n' "${CF_PR_SHA:-}" "${3:-77}"
    exit 0
fi
if [ "${1:-}" = api ] && [ "${2:-}" = graphql ]; then printf '0 false null\n'; exit 0; fi
exit 1
RNGH
chmod +x "$rn_tmp/bin/t3" "$rn_tmp/bin/gh"
rn_x bash "$rn_real/scripts/cr/set-impl-family.sh" --model gpt-6.2-sol --source "t3:cn-author" --actor launcher --worktree "$rn_repo" >/dev/null || { echo "FAIL - RC.N fixture: set-impl-family"; exit 1; }
rn_prov="$(cat "$rn_led")"
rn_setled() { { printf '%s\n' "$rn_prov"; [ "$#" -eq 0 ] || printf '%s\n' "$1"; } > "$rn_led"; }
# shellcheck disable=SC2016  # the bash -c body is single-quoted on purpose; its own shell expands it
rn_gg() { rn_x bash -c '. "$1"; . "${1%/*}/handover-path.sh"; shift; "$@"' _ "$rn_own/scripts/lib/go-gate.sh" "$@"; }
rn_SC="$(rn_gg go_verdict_scope "$rn_own" "")"
rn_HR="$(rn_gg go_resolve_root "$rn_own")"
rn_ask() {
    jq -nc --arg r "$1" --arg c "$2" --arg ph "$3" --arg dc "$4" --arg h "$5" \
        '{v:1,event:"ask",kind:"ask",route_id:$r,rule:"J2",class:$c,asked:{kind:"judge",phase:$ph,delta_class:$dc,head:$h}}' >> "$rn_tmp/route-ledger.jsonl"
}
rn_n=0; rn_RID=; rn_newrid() { rn_n=$((rn_n + 1)); rn_RID="$(printf 'cd%010x' "$rn_n")"; }
rn_t=0
rn_t3v() {
    local qid=$1 ans=$2 head=$3 route=$4 name=$5 tid jd ev
    rn_t=$((rn_t + 1)); tid="rnt$rn_t"
    printf '{"thread":{"threadId":"%s","providerInstanceId":"claudeAgent","model":"claude-opus-5-5","options":[{"id":"reasoningEffort","value":"high"}],"createdBy":"agent"},"error":null}\n' "$tid" > "$rn_tmp/t3/$tid.json"
    rn_x bash "$rn_real/scripts/handover/launch-record.sh" "rnl-$tid" bare claude-t3 judge "t3:$tid" claude-opus-5-5 "$route" high --provider claudeAgent --head "$head" --branch feat/cn-demo --pr 77 >/dev/null || return 1
    jd="$(rn_x bash "$rn_real/scripts/judge-dir.sh" --t3 "$tid")" || return 1
    ev="$jd/ev-$rn_t.md"
    if [ "$ans" = NO-GO ]; then printf 'class: other\nclass-reason: test veto\n\nchecked diff at %s\n' "$head" > "$ev"; else printf 'checked diff at %s\n' "$head" > "$ev"; fi
    rn_x bash "$rn_real/scripts/handover/chief-kit/write-verdict.sh" "$qid" "$ans" "$head" --pr 77 --branch feat/cn-demo --evidence-file "$ev" \
        --model claude-opus-5-5 --effort high --provider claudeAgent --thread-id "$tid" --route-id "$route" --judge "$name" >/dev/null || return 1
}
rn_resign() {
    local dst="$rn_HR/$rn_SC/verdicts/$2/$3.md" mac
    mkdir -p "${dst%/*}"
    sed '$d' "$1" > "$rn_tmp/rs.tmp"
    if [ -n "${4:-}" ]; then sed -E "$4" "$rn_tmp/rs.tmp" > "$rn_tmp/rs.tmp2" && mv "$rn_tmp/rs.tmp2" "$rn_tmp/rs.tmp"; fi
    # shellcheck disable=SC2016  # the bash -c body is single-quoted on purpose; its own shell expands it
    mac="$(rn_x bash -c '. "$1"; . "${1%/*}/handover-path.sh"; go_verdict_mac "$2" "$3" "$4"' _ "$rn_own/scripts/lib/go-gate.sh" "$rn_SC" "$2" "$3" < "$rn_tmp/rs.tmp")" || return 1
    { cat "$rn_tmp/rs.tmp"; printf 'mac: %s\n' "$mac"; } > "$dst"
}
rn_noop() {
    local jd; jd="$(rn_x bash "$rn_real/scripts/judge-dir.sh" 77 p)" || return 1
    printf 'no-op over %s\n' "$3" > "$jd/ev.md"
    rn_x bash "$rn_real/scripts/handover/chief-kit/write-verdict.sh" "$1" GO "$2" --pr 77 --delta-noop "$3" --evidence-file "$jd/ev.md" --model claude-opus-5-5 --effort high >/dev/null
}
rn_check4() {
    local PR=77 SHA="$1" NWO=acme/himmel
    RUN_CWD="$rn_repo" RUN_SCRIPT="$rn_own/scripts/handover/chief-kit/ready-check.sh" READY_CHECK_ANCHOR="$rn_own" RUN_HOME="$rn_tmp/home" \
        RUN_HIMMEL_REPO="$rn_repo" RUN_LAUNCH_CACHE="$rn_tmp/cache" STUB_HEAD="$1" STUB_PR_BRANCH=feat/cn-demo \
        GIT_ALLOW_PROTOCOL=file CR_LEDGER="$rn_led" HANDOVER_DIR="$rn_tmp/handover" USER_SLUG=tuser HIMMEL_ROUTE_LEDGER="$rn_tmp/route-ledger.jsonl" T3_SEND_BIN="$rn_tmp/bin/t3" T3_FIXTURE_DIR="$rn_tmp/t3" \
        run 2>&1 | grep -E -A1 '^\[(PASS|FAIL)\] 4\.' || true
    git -C "$rn_repo" update-ref refs/remotes/origin/main "$rn_base"
}
rn_row() {
    jq -nc --arg h "$1" --arg s "$2" --arg d "$3" --arg rn "$4" --arg rd "$5" --arg rh "$6" \
        '{kind:"judge-go",cross_family:true,ts:"2026-01-01T00:00:00Z",repo:"acme/himmel",pr:77,branch:"feat/cn-demo",head:$h,status:"ok",source:("judge:rn1/" + $s),source_sha256:$d,delta:"no-op",root_head:$rh,root_source:("judge:rn1/" + $rn),root_source_sha256:$rd,manifest_sha256:("0" * 64)}'
}
rn_newrid; rn_ask "$rn_RID" deep first trust "$rn_J"
rn_t3v rn1 GO "$rn_J" "$rn_RID" root || { echo "FAIL - RC.N fixture: root"; exit 1; }
rn_nq1="$rn_HR/$rn_SC/verdicts/rn1"
rn_noop rn1 "$rn_H1" "$rn_J" || { echo "FAIL - RC.N fixture: no-op"; exit 1; }
rn_nfile="$rn_nq1/delta-noop-$rn_H1.md"
[ -f "$rn_nfile" ] || { echo "FAIL - RC.N fixture: the no-op record is missing"; exit 1; }
rn_proof="$(rn_gg go_cf_noop_root "$rn_HR" rn1 77 feat/cn-demo "$rn_repo" "$rn_H1" "$rn_own")" || { echo "FAIL - RC.N fixture: proof"; exit 1; }
read -r _ rn_p_n rn_p_rn rn_p_rs rn_p_rh _ <<< "$rn_proof"
rn_good_row="$(rn_row "$rn_H1" "delta-noop-$rn_H1" "$rn_p_n" "$rn_p_rn" "$rn_p_rs" "$rn_p_rh")"

rn_setled "$rn_good_row"
rn_out="$(rn_check4 "$rn_H1")"
contains "RC.N1 a valid no-op row passes check 4" "$rn_out" "[PASS] 4."

cp "$rn_nfile" "$rn_tmp/noop.orig"
rn_resign "$rn_nfile" rn1 "delta-noop-$rn_H1" 's/^written-at: .*/written-at: 2026-01-02T00:00:00Z/'
rn_out="$(rn_check4 "$rn_H1")"
contains "RC.N2 a no-op record changed after the row was written fails check 4" "$rn_out" "[FAIL] 4."
contains "RC.N2 names the digest" "$rn_out" "no-op digest differs"
cp "$rn_tmp/noop.orig" "$rn_nfile"

rn_resign "$rn_nfile" rn1 "delta-noop-$rn_HT" "s/for head \`$rn_H1\`/for head \`$rn_HT\`/"
rn_ht_digest="$(rn_gg go_record_sha256 < "$rn_nq1/delta-noop-$rn_HT.md")"
rn_setled "$(rn_row "$rn_HT" "delta-noop-$rn_HT" "$rn_ht_digest" "$rn_p_rn" "$rn_p_rs" "$rn_p_rh")"
rn_out="$(rn_check4 "$rn_HT")"
contains "RC.N3 a trust file in root..H fails check 4" "$rn_out" "[FAIL] 4."
contains "RC.N3 names the carry's trust reason" "$rn_out" "classifies trust"

for rn_tamper in "name:other-root:$rn_p_rs:$rn_p_rh" "digest:$rn_p_rn:$(printf '0%.0s' $(seq 1 64)):$rn_p_rh" "head:$rn_p_rn:$rn_p_rs:$rn_H1"; do
    IFS=: read -r rn_lbl rn_tn rn_td rn_th <<< "$rn_tamper"
    rn_setled "$(rn_row "$rn_H1" "delta-noop-$rn_H1" "$rn_p_n" "$rn_tn" "$rn_td" "$rn_th")"
    rn_out="$(rn_check4 "$rn_H1")"
    contains "RC.N4 a differing root $rn_lbl fails check 4" "$rn_out" "[FAIL] 4."
    contains "RC.N4 a differing root $rn_lbl names the binding" "$rn_out" "root binding differs"
done

rn_setled
rn_rr_out="$(RN_SHA="$rn_H1" rn_x bash "$rn_own/scripts/cr/review-round.sh" judge-go --cross-family --pr 77 --branch feat/cn-demo --head "$rn_H1" --verdict "$rn_nfile" 2>&1)"; rn_rr_rc=$?
check "RC.N5 the real review-round admits the no-op chain (rc 0: $rn_rr_out)" "$rn_rr_rc" "0"
rn_out="$(rn_check4 "$rn_H1")"
contains "RC.N5 the real ready-check consumes the row review-round wrote" "$rn_out" "[PASS] 4."

rn_newrid; rn_ask "$rn_RID" deep first trust "$rn_H1"
rn_t3v rn6 NO-GO "$rn_H1" "$rn_RID" veto || { echo "FAIL - RC.N fixture: NO-GO"; exit 1; }
rn_out="$(rn_check4 "$rn_H1")"
contains "RC.N6 a NO-GO written after the row fails check 4" "$rn_out" "[FAIL] 4."
contains "RC.N6 names the NO-GO" "$rn_out" "NO-GO"
[ "$fails" -eq "$rn_f0" ]
) || fails=$((fails + 1))


reset_stubs
oo_mir="$tmp/optout-mirror"
mkdir -p "$oo_mir" "$tmp/optout-bin"
cat > "$tmp/optout-bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in "api repos/"*"/issues/"*"/comments"*) echo '[]'; exit 0 ;; esac
exec "$OO_NEXT" "$@"
STUB
chmod +x "$tmp/optout-bin/gh"
oo_next="$(command -v gh)"
oo_row() {
    printf '## Proof\n\n%s\n' "$1" > "$oo_mir/$KP-100.md"
    PATH="$tmp/optout-bin:$PATH" OO_NEXT="$oo_next" RUN_JIRA_MIRROR="$oo_mir" run 2>&1 | grep -F ' 25. ' || true
}
oo_fail="[FAIL] 25. evidence: FAIL no trusted before/after evidence for head "
contains "25 opt-out: a unit-tests-only line is refused and named" \
    "$(oo_row 'Evidence: none - unit tests are full proof')" "(opt-out refused, $KP-100: no class and paths scope"
check "25 opt-out: a scope covering the PR passes" \
    "$(oo_row 'Evidence: none (class: macos; paths: scripts/x/run.sh) - macOS-only keychain path')" \
    "[PASS] 25. evidence: not required (opt-out: macOS-only keychain path)"
oo_out="$(oo_row 'Evidence: none (class: macos; paths: scripts/earlier/) - macOS-only keychain path')"
contains "25 opt-out: a slice scoped elsewhere does not exempt this PR" "$oo_out" "$oo_fail"
contains "25 opt-out: and the row names the uncovered path" \
    "$oo_out" "(opt-out refused, $KP-100: no scope covers scripts/x/run.sh)"
oo_two="$(oo_row "Evidence: none - unit tests are full proof"$'\n'"Evidence: none (class: macos; paths: scripts/earlier/) - macOS-only keychain path")"
contains "25 opt-out: the row keeps the first refusal note" "$oo_two" "no class and paths scope"
contains "25 opt-out: and the second one" "$oo_two" "; no scope covers scripts/x/run.sh)"

reset_stubs
sf_home="$tmp/sf-home"; sf_keys="$tmp/sf-keys"
mkdir -p "$sf_home/.himmel" "$sf_keys" || exit 1
printf '{"policy":{"CR_SINGLE_FAMILY":"claude"}}\n' > "$sf_home/.himmel/config.json" || exit 1
HOME="$sf_home" CR_FLOOR_KEY_DIR="$sf_keys" node "$HERE/../../cr/claude-floor.mjs" init-key >/dev/null || exit 1
sf_head=$(git -C "$REPO" rev-parse --verify HEAD) || exit 1
sf_base=$(git -C "$REPO" rev-parse --verify refs/remotes/origin/main) || exit 1
sf_hash=$(git -C "$REPO" diff --no-color --no-ext-diff "$sf_base...$sf_head" | git -C "$REPO" hash-object --stdin) || exit 1
sf_art="$REPO/.git/cr-floor/$sf_head.json"
mkdir -p "$REPO/.git/cr-floor" || exit 1
printf '{"schema":2,"head":"%s","base":"%s","diff_hash":"%s","session_id":"00000000-0000-4000-8000-000000000001","dispatch_id":"00000000-0000-4000-8000-0000000000d1","model":"claude-floor","family":"claude","same_model":true,"context_free":true,"findings":[]}\n' \
    "$sf_head" "$sf_base" "$sf_hash" > "$sf_art" || exit 1
printf '{"id":"00000000-0000-4000-8000-0000000000d1","status":"completed","outcome":{"is_error":false,"session_id":"00000000-0000-4000-8000-000000000001"}}\n' > "$tmp/sf-row.json" || exit 1
HOME="$sf_home" CR_FLOOR_KEY_DIR="$sf_keys" node "$HERE/../../cr/claude-floor.mjs" sign "$sf_art" "$tmp/sf-row.json" > "$sf_art.signed" && mv "$sf_art.signed" "$sf_art" || exit 1
export CR_FLOOR_KEY_DIR="$sf_keys" HIMMEL_POLICY_FOLLOWS_HOME=1
RUN_HOME="$sf_home"
: > "$LEDGER"
rc=0; out="$(run)" || rc=$?
check "declared claude floor, signed artifact but no ledger avail row: exit 1" "$rc" "1"
contains "declared claude floor, signed artifact but no ledger avail row: check 4 fails closed" "$out" "[FAIL] 4. CR ledger: no critic avail"
printf '{"kind":"avail","branch":"b","head":"%s","model":"claude-floor","status":"ok"}\n{"kind":"avail","branch":"b","head":"%s","model":"claude-floor","status":"unavailable","reason":"record-failed"}\n' "$sf_head" "$sf_head" > "$LEDGER"
rc=0; out="$(run)" || rc=$?
check "declared claude floor, signed artifact but record-failed after ok: exit 1" "$rc" "1"
contains "declared claude floor, signed artifact but record-failed after ok: check 4 fails closed" "$out" "[FAIL] 4. CR ledger: no critic avail"
printf '{"kind":"avail","branch":"b","head":"%s","model":"claude-floor","status":"ok"}\n' "$sf_head" > "$LEDGER"
rc=0; out="$(run)" || rc=$?
check "declared claude floor, signed artifact: exit 0" "$rc" "0"
contains "declared claude floor, signed artifact: check 4 passes on the declared floor" "$out" "[PASS] 4. CR ledger: signed claude floor review for $sf_head ON THE DECLARED SINGLE-FAMILY FLOOR"
rm -f "$sf_art"
rc=0; out="$(run)" || rc=$?
check "declared claude floor, no artifact: exit 1" "$rc" "1"
contains "declared claude floor, no artifact: check 4 fails closed" "$out" "[FAIL] 4. CR ledger: no critic avail"
unset CR_FLOOR_KEY_DIR HIMMEL_POLICY_FOLLOWS_HOME RUN_HOME
seed_ledger_ok

reset_stubs
rs_home="$tmp/rs-home"; rs_mk="$tmp/rs-mac-keys"; rs_ok="$tmp/rs-ov-keys"; rs_mac="$tmp/rs-mac"
mkdir -p "$rs_home/.himmel" "$rs_mac" || exit 1
FL="$HERE/../../cr/claude-floor.mjs"; LAR="$HERE/../../cr/ledger-append.sh"
export HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_TEST_FIXTURE=1
rs_st() { printf '{"station":{"id":"%s"},"policy":{%s}}\n' "$1" "${2:-}" > "$rs_home/.himmel/config.json"; }
rs_st overlord
HOME="$rs_home" CR_FLOOR_KEY_DIR="$rs_ok" node "$FL" init-key >/dev/null || exit 1
rs_st mac-mini; HOME="$rs_home" CR_FLOOR_KEY_DIR="$rs_mk" node "$FL" init-key >/dev/null || exit 1
rs_st overlord
mkdir -p "$rs_ok/trusted"; cp "$rs_mk/signing.pub" "$rs_ok/trusted/mac-mini.pub"
export CR_FLOOR_KEY_DIR="$rs_ok"
RUN_HOME="$rs_home"
rs_git="$REPO/.git"
rs_clear() { rm -rf "$rs_git/cr-station" "$rs_git/cr-station.readers" "$rs_git/cr-station.import.lock" "$rs_git/cr-floor" "$rs_mac"; mkdir -p "$rs_mac"; : > "$LEDGER"; }
rs_row() { printf '{"kind":"avail","branch":"%s","head":"%s","model":"%s","status":"ok"%s}\n' "$1" "$2" "$3" "${4:+,\"station_id\":\"$4\"}"; }
rs_export() {
    rs_st mac-mini
    HOME="$rs_home" CR_FLOOR_KEY_DIR="$rs_mk" node "$FL" bundle-export "$1" "$2" "$rs_mac/cr-critic-scores.jsonl" "$rs_mac/$3" 2>/dev/null || { echo "FAIL - export $3"; fails=$((fails+1)); }
    rs_st overlord
}
rs_import() { (cd "$REPO" && HOME="$rs_home" CR_LEDGER="$LEDGER" bash "$LAR" station-import --bundle "$rs_mac/$1" >"$tmp/rs-imp.out" 2>&1); }
rs_key() { jq -r .stamp.key_id "$rs_mac/$1"; }
BR=feat/"$kp"-100-thing

rs_clear; { rs_row "$BR" "$SHA" codex overlord; rs_row "$BR" deadbeefdeadbeefdeadbeefdeadbeefdeadbeef glm mac-mini; } > "$LEDGER"
rc=0; out="$(run)" || rc=$?
check "uncovered branch-only foreign row: exit 1" "$rc" "1"
contains "uncovered foreign row: check 4 names the station and cause" "$out" "mac-mini: 1 row(s), no stored bundle"
notcontains "uncovered foreign row: no item-4 PASS" "$out" "[PASS] 4."
contains "uncovered foreign row: item 5 still prints" "$out" "] 5."

rs_clear; rs_row "$BR" "$SHA" codex overlord > "$LEDGER"
rs_row "$BR" "$SHA" glm mac-mini > "$rs_mac/cr-critic-scores.jsonl"
rs_export "$SHA" "$BR" a.bundle; rs_import a.bundle || { echo "FAIL - import a: $(cat "$tmp/rs-imp.out")"; fails=$((fails+1)); }
rc=0; out="$(run)" || rc=$?
check "covered plain rows: exit 0" "$rc" "0"
contains "covered plain rows: both stations named" "$out" "[PASS] 4. CR ledger: 2 row(s) for $SHA with status=ok; stations: overlord 1, mac-mini 1 (imported bundle, key $(rs_key a.bundle))"
echo '{"kind":"avail","branch":"x","head":"'"$SHA"'","model":"q","status":"ok","station_id":"mac-mini"}' >> "$LEDGER"
rc=0; out="$(run)" || rc=$?
contains "a hand-appended foreign row is cause 4" "$out" "not in any verified bundle"

rs_clear; rs_row "$BR" "$SHA" codex overlord > "$LEDGER"
rs_row "$BR" "$SHA" glm mac-mini >> "$LEDGER"
mv "$rs_ok/trusted/mac-mini.pub" "$tmp/rs-pub"
rc=0; out="$(run)" || rc=$?
contains "no trust file is cause 1" "$out" "mac-mini: 1 row(s), no trust file"
mv "$tmp/rs-pub" "$rs_ok/trusted/mac-mini.pub"
rs_row "$BR" "$SHA" glm Bad_ID > "$LEDGER"
rc=0; out="$(run)" || rc=$?
contains "invalid station_id fails" "$out" "1 row(s) with an invalid station_id"

rs_clear; rs_row "$BR" "$SHA" codex overlord > "$LEDGER"
mkdir -p "$rs_git/cr-station.import.lock"
rc=0; out="$(run)" || rc=$?
contains "import lock held: check 4 fails in progress" "$out" "[FAIL] 4. CR ledger: a station import is in progress"
contains "import lock held: names the recovery" "$out" "rmdir that directory"
notcontains "import lock held: no PASS 4" "$out" "[PASS] 4."
contains "import lock held: item 5 still prints" "$out" "] 5."
rmdir "$rs_git/cr-station.import.lock"; mkdir -p "$rs_git/cr-station"; echo '{"digest":"abcdef0123456789","phase":"publish"}' > "$rs_git/cr-station/.pending.json"
rc=0; out="$(run)" || rc=$?
contains "pending import: check 4 fails pending" "$out" "[FAIL] 4. CR ledger: a station import of bundle abcdef01 is pending; rerun bundle-import with it"
rm -rf "$rs_git/cr-station"
rc=0; out="$(run)" || rc=$?
contains "after the journal is gone item 4 passes" "$out" "; stations: overlord 1"
check "no reader marker is left" "$(find "$rs_git/cr-station.readers" -type f | wc -l | tr -d ' ')" "0"
rs_row "$BR" "$SHA" codex > "$LEDGER"
rc=0; out="$(run)" || rc=$?
contains "a legacy row is local" "$out" "[PASS] 4. CR ledger: 1 row(s) for $SHA with status=ok; stations: local 1"

rs_clear; rs_row "$BR" "$SHA" codex overlord > "$LEDGER"; rs_row "$BR" "$SHA" glm mac-mini > "$rs_mac/cr-critic-scores.jsonl"
rs_export "$SHA" "$BR" p.bundle
mkfifo "$tmp/rs-go" "$tmp/rs-out"
exec 8<>"$tmp/rs-go"
( READY_CHECK_DEADLINE=0 RC_ITEM4_PAUSE=1 run <&8 > "$tmp/rs-out" 2>&1 ) &
rs_bg=$!
exec 7< "$tmp/rs-out"
while IFS= read -r rs_line <&7; do [ "$rs_line" != item4-paused ] || break; done
rs_import p.bundle; check "a paused item 4 blocks the import" "$?" "2"
contains "a paused item 4 names the reason" "$(cat "$tmp/rs-imp.out")" "item-4 evaluation in progress"
echo go >&8
rs_rest="$(cat <&7)"; exec 7<&-; wait "$rs_bg"
contains "the paused run printed its verdict" "$rs_rest" "[PASS] 4."
check "its marker is gone" "$(find "$rs_git/cr-station.readers" -type f | wc -l | tr -d ' ')" "0"
rs_import p.bundle; check "and the import then succeeds" "$?" "0"

rs_clear
rs_anc=1111111111111111111111111111111111111111
rs_carry() { printf '{"kind":"avail","branch":"%s","head":"%s","model":"claude","status":"ok","detail":"trivial-descendant of reviewed head %s (carried by clear-cr-marker)"%s}\n' "$BR" "$SHA" "$1" "${2:+,\"station_id\":\"$2\"}"; }
for pair in ":" "overlord:overlord" "overlord:"; do
    { rs_row "$BR" "$rs_anc" codex "${pair#*:}"; rs_carry "$rs_anc" "${pair%:*}"; } > "$LEDGER"
    rc=0; out="$(run)" || rc=$?
    contains "trivial descendant ($pair) passes and names the local station" "$out" "; stations: overlord (via reviewed ancestor 11111111)"
done
{ rs_row b "$rs_anc" codex mac-mini; rs_carry "$rs_anc" overlord; } > "$LEDGER"
rc=0; out="$(run)" || rc=$?
contains "a foreign ancestor review is not counted" "$out" "[FAIL] 4."
rs_anc2=2222222222222222222222222222222222222222
{ rs_row b "$rs_anc2" codex overlord; rs_carry "$rs_anc" overlord; rs_carry "$rs_anc2" overlord; } > "$LEDGER"
rc=0; out="$(run)" || rc=$?
contains "two carries, one reviewed: count 1 and its prefix" "$out" "1 row(s) for $SHA with status=ok; stations: overlord (via reviewed ancestor 22222222)"

rs_clear
rs_art() {
    local base diff
    base=$(git -C "$REPO" rev-parse refs/remotes/origin/main); diff=$(git -C "$REPO" diff --no-color --no-ext-diff "$base...$SHA" | git -C "$REPO" hash-object --stdin)
    printf '{"schema":2,"head":"%s","base":"%s","diff_hash":"%s","session_id":"s","dispatch_id":"d","model":"claude-floor","family":"claude","findings":[]}\n' "$SHA" "$base" "$diff" > "$tmp/rs-a.json"
    printf '{"id":"d","status":"completed","outcome":{"is_error":false,"session_id":"s"}}\n' > "$tmp/rs-r.json"
    HOME="$rs_home" CR_FLOOR_KEY_DIR="$1" node "$FL" sign "$tmp/rs-a.json" "$tmp/rs-r.json"
}
mkdir -p "$rs_mac/cr-floor"
rs_st mac-mini; rs_art "$rs_mk" > "$rs_mac/cr-floor/$SHA.json"
rs_row "$BR" "$SHA" claude-floor mac-mini > "$rs_mac/cr-critic-scores.jsonl"
rs_export "$SHA" "$BR" f.bundle
rs_import f.bundle || { echo "FAIL - import f: $(cat "$tmp/rs-imp.out")"; fails=$((fails+1)); }
rs_st overlord '"CR_SINGLE_FAMILY":"claude"'
rc=0; out="$(run)" || rc=$?
contains "imported declared floor names station and key" "$out" "ON THE DECLARED SINGLE-FAMILY FLOOR (same-model, NOT cross-model); floor: mac-mini (imported bundle, key $(rs_key f.bundle))"
rs_art "$rs_ok" > "$tmp/rs-swap.json"
rc=0; out="$(RC_FLOOR_SWAP="$tmp/rs-swap.json" run)" || rc=$?
contains "a swapped live artifact does not change the label" "$out" "; floor: mac-mini (imported bundle"
rs_art "$rs_ok" > "$rs_git/cr-floor/$SHA.json"; rs_row "$BR" "$SHA" claude-floor overlord > "$LEDGER"
rc=0; out="$(run)" || rc=$?
contains "a local declared floor names this station" "$out" "; floor: overlord"

rs_st overlord
rs_mrow() { printf '{"kind":"avail","branch":"%s","head":"%s","model":"%s","status":"%s","reason":"%s","station_id":"%s"}\n' "$BR" "$SHA" "$1" "$2" "$3" "$4"; }
rs_exhausted() { rs_mrow claude-floor ok "" "$1"; rs_mrow codex unavailable quota-long "$1"; rs_mrow gemini-api unavailable quota-5h "$1"; }

rs_clear; rs_row "$BR" "$SHA" codex overlord > "$LEDGER"
rs_mrow glm unavailable quota-long mac-mini > "$rs_mac/cr-critic-scores.jsonl"
rs_row "$BR" "$SHA" glm mac-mini >> "$rs_mac/cr-critic-scores.jsonl"
rs_export "$SHA" "$BR" m.bundle; rs_import m.bundle
rc=0; out="$(run)" || rc=$?
contains "a non-qualifying covered row is not counted" "$out" "2 row(s) for $SHA with status=ok; stations: overlord 1, mac-mini 1 (imported bundle, key $(rs_key m.bundle))"
rs_store=$(find "$rs_git/cr-station" -name '*.json' ! -name '.*' | head -n 1)
cp "$rs_store" "$tmp/rs-store.keep"; sed 's/quota-long/quota-lonX/' "$tmp/rs-store.keep" > "$rs_store"
rc=0; out="$(run)" || rc=$?
contains "an edited stored bundle is cause 3" "$out" "stored bundle refused"
cp "$tmp/rs-store.keep" "$rs_store"; sed 's/quota-long/quota-lonX/' "$LEDGER" > "$tmp/rs-led"; cp "$tmp/rs-led" "$LEDGER"
rc=0; out="$(run)" || rc=$?
contains "a ledger line edited after import is cause 4" "$out" "not in any verified bundle"
rs_clear; rs_row "$BR" "$SHA" codex overlord > "$LEDGER"
printf '{"kind":"judge-go","branch":"%s","head":"%s","status":"ok","station_id":"mac-mini"}\n' "$BR" "$SHA" >> "$LEDGER"
rc=0; out="$(run)" || rc=$?
contains "a foreign judge-go row is cause 4" "$out" "mac-mini: 1 row(s), not in any verified bundle"
if [ "$(id -u)" != 0 ]; then
    mkdir -p "$rs_git/cr-station"; chmod 000 "$rs_git/cr-station"
    rc=0; out="$(run)" || rc=$?
    chmod 700 "$rs_git/cr-station"
    contains "an unreadable store cannot be judged" "$out" "cannot be judged"
    notcontains "an unreadable store gives no PASS 4" "$out" "[PASS] 4."
fi

rs_other() { printf '{"kind":"avail","branch":"zz","head":"%s","model":"glm","status":"ok","station_id":"mac-mini"%s}\n' "$1" "${2:-}"; }
for scope in target prefix; do
    rs_clear; rs_row "$BR" "$SHA" codex overlord > "$LEDGER"
    if [ "$scope" = target ]; then rs_other deadbeefdeadbeefdeadbeefdeadbeefdeadbeef ",\"target_head\":\"$SHA\"" > "$rs_mac/cr-critic-scores.jsonl"
    else rs_other "${SHA:0:7}" > "$rs_mac/cr-critic-scores.jsonl"; fi
    cat "$rs_mac/cr-critic-scores.jsonl" >> "$LEDGER"
    rc=0; out="$(run)" || rc=$?
    contains "$scope-only foreign row: uncovered" "$out" "mac-mini: 1 row(s), no stored bundle"
    notcontains "$scope-only foreign row: no PASS 4" "$out" "[PASS] 4."
    contains "$scope-only foreign row: item 5 prints" "$out" "] 5."
    rs_export "$SHA" "$BR" s.bundle; rs_import s.bundle
    rc=0; out="$(run)" || rc=$?
    contains "$scope-only foreign row covered: not a passing row" "$out" "1 row(s) for $SHA with status=ok; stations: overlord 1"
done
rs_clear; rs_row "$BR" "$SHA" codex overlord > "$LEDGER"; rs_other "${SHA:0:6}" >> "$LEDGER"
rc=0; out="$(run)" || rc=$?
contains "a 6-character prefix is out of scope" "$out" "with status=ok; stations: overlord 1"

rs_clear; : > "$LEDGER"
rs_mrow codex unavailable quota-long mac-mini > "$rs_mac/cr-critic-scores.jsonl"
rs_export "$SHA" "$BR" q.bundle; rs_import q.bundle
rc=0; out="$(run)" || rc=$?
contains "coverage alone is not a pass" "$out" "no critic avail"

rs_clear; rs_row "$BR" "$SHA" codex overlord > "$LEDGER"
( run > "$tmp/rs-one" 2>&1 ) & rs_one=$!
( run > "$tmp/rs-two" 2>&1 ) & rs_two=$!
wait "$rs_one"; wait "$rs_two"
contains "first of two runs evaluates" "$(cat "$tmp/rs-one")" "[PASS] 4."
contains "second of two runs evaluates" "$(cat "$tmp/rs-two")" "[PASS] 4."

rs_row "$BR" "$SHA" glm mac-mini > "$rs_mac/cr-critic-scores.jsonl"
rs_export "$SHA" "$BR" k.bundle
for sig in TERM KILL; do
    rm -rf "$rs_git/cr-station"; rs_row "$BR" "$SHA" codex overlord > "$LEDGER"
    rm -f "$tmp/rs-out"; mkfifo "$tmp/rs-out"
    ( READY_CHECK_DEADLINE=0 RC_ITEM4_PAUSE=1 run <&8 > "$tmp/rs-out" 2>&1 ) &
    rs_bg=$!
    exec 7< "$tmp/rs-out"
    while IFS= read -r rs_line <&7; do [ "$rs_line" != item4-paused ] || break; done
    for m in "$rs_git"/cr-station.readers/*; do kill -"$sig" "${m##*/}"; done
    cat <&7 >/dev/null; exec 7<&-; wait "$rs_bg"
    rs_left=$(find "$rs_git/cr-station.readers" -type f | wc -l | tr -d ' ')
    if [ "$sig" = TERM ]; then check "SIGTERM leaves no marker" "$rs_left" "0"; else check "SIGKILL leaves a stale marker" "$rs_left" "1"; fi
    rs_import k.bundle; check "after SIG$sig the import succeeds" "$?" "0"
done

rs_fb() { HANDOVER_DIR="$cf_hd" USER_SLUG=tester run; }
rs_fallback='"CR_FLOOR_FALLBACK":"claude-only"'
rs_clear; rs_st overlord "$rs_fallback"; rs_exhausted overlord > "$LEDGER"
mkdir -p "$rs_git/cr-floor"; rs_art "$rs_ok" > "$rs_git/cr-floor/$SHA.json"
rc=0; out="$(rs_fb)" || rc=$?
contains "local floor fallback names this station" "$out" "(ON THE SAME-MODEL FLOOR"
contains "local floor fallback suffix" "$out" "; floor: overlord"
node -e '
  const fs = require("fs"), c = require("crypto");
  const a = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
  const priv = c.createPrivateKey(fs.readFileSync(process.argv[2] + "/signing.key"));
  const h = c.createHash("sha256").update(JSON.stringify(a.findings)).digest("hex");
  const body = Buffer.from(JSON.stringify(["cr-floor-stamp/v2", a.schema, a.head, a.base, a.diff_hash, a.session_id, a.dispatch_id, a.model, a.family, h]));
  const id = c.createHash("sha256").update(c.createPublicKey(priv).export({ type: "spki", format: "der" })).digest("hex").slice(0, 16);
  a.stamp = { alg: "ed25519", key_id: id, sig: c.sign(null, body, priv).toString("base64") };
  fs.writeFileSync(process.argv[1], JSON.stringify(a) + "\n");' "$rs_git/cr-floor/$SHA.json" "$rs_ok"
rc=0; out="$(rs_fb)" || rc=$?
contains "legacy floor fallback suffix" "$out" "; floor: local (legacy stamp, local key "

rs_clear; : > "$LEDGER"; mkdir -p "$rs_mac/cr-floor"
rs_st mac-mini; rs_art "$rs_mk" > "$rs_mac/cr-floor/$SHA.json"
rs_exhausted mac-mini > "$rs_mac/cr-critic-scores.jsonl"
rs_export "$SHA" "$BR" ff.bundle; rs_import ff.bundle
rs_st overlord "$rs_fallback"
rc=0; out="$(rs_fb)" || rc=$?
contains "imported floor fallback suffix" "$out" "; floor: mac-mini (imported bundle, key $(rs_key ff.bundle))"
rs_art "$rs_ok" > "$tmp/rs-swap.json"
rc=0; out="$(RC_FLOOR_SWAP="$tmp/rs-swap.json" rs_fb)" || rc=$?
contains "fallback path: a swapped artifact does not change the label" "$out" "; floor: mac-mini (imported bundle"
rs_st overlord '"CR_FLOOR_FALLBACK":""'
rc=0; out="$(rs_fb)" || rc=$?
contains "covered fallback with the policy off fails" "$out" "[FAIL] 4."

rs_cut_bundle() {
    rs_clear; : > "$LEDGER"; mkdir -p "$rs_mac/cr-floor"
    rs_st mac-mini; rs_art "$rs_mk" > "$rs_mac/cr-floor/$SHA.json"
    { rs_mrow claude-floor ok "" mac-mini; rs_mrow claude-floor unavailable record-failed mac-mini; } > "$rs_mac/cr-critic-scores.jsonl"
    rs_export "$SHA" "$BR" c.bundle
}
rs_fault() { HIMMEL_TEST_FIXTURE=1 CR_IMPORT_FAULT="$1" rs_import c.bundle; }
rs_declared() {
    rs_st overlord '"CR_SINGLE_FAMILY":"claude"'
    rc=0; out="$(run)" || rc=$?
}
rs_cut_bundle
rs_first=$(jq -r '.rows[0]' "$rs_mac/c.bundle")
rs_fault "append:$(( ${#rs_first} + 1 ))"; check "a row-boundary cut exits 6" "$?" "6"
rs_declared
contains "cut import: item 4 is pending" "$out" "is pending; rerun bundle-import with it"
notcontains "cut import: no PASS 4" "$out" "[PASS] 4."
rs_fault "append:0"; check "a recovery cut again exits 6" "$?" "6"
rs_declared
contains "cut recovery: still pending" "$out" "is pending"
rs_import c.bundle; check "full recovery exits 0" "$?" "0"
rs_declared
notcontains "recovered cancellation: no PASS 4" "$out" "[PASS] 4."
for f in bundle journal-append; do
    rs_cut_bundle
    rs_fault "$f"; check "$f fault exits 5" "$?" "5"
    rs_declared
    contains "$f fault: item 4 is pending" "$out" "is pending; rerun bundle-import with it"
    rs_import c.bundle; check "$f rerun exits 0" "$?" "0"
    rs_declared
    notcontains "$f recovered cancellation: no PASS 4" "$out" "[PASS] 4."
done

rs_clear; rs_st overlord "$rs_fallback"
rs_old=3333333333333333333333333333333333333333
{ printf '{"kind":"finding","branch":"X","head":"%s","model":"codex","finding_id":"mv-9","severity":"imp","verdict":"agreed","station_id":"mac-mini"}\n' "$rs_old"
  printf '{"kind":"amend","branch":"X","target_head":"%s","finding_id":"mv-9","set":{"head":"%s"},"station_id":"mac-mini"}\n' "$rs_old" "$SHA"; } > "$tmp/rs-moved"
cp "$tmp/rs-moved" "$LEDGER"
rc=0; out="$(rs_fb)" || rc=$?
contains "moved finding with no bundle: coverage fails" "$out" "mac-mini: 2 row(s), no stored bundle"
: > "$LEDGER"; mkdir -p "$rs_mac/cr-floor"
rs_st mac-mini; rs_art "$rs_mk" > "$rs_mac/cr-floor/$SHA.json"
{ rs_exhausted mac-mini; cat "$tmp/rs-moved"; } > "$rs_mac/cr-critic-scores.jsonl"
rs_export "$SHA" "$BR" mv.bundle; rs_import mv.bundle
rs_st overlord "$rs_fallback"
rc=0; out="$(rs_fb)" || rc=$?
contains "imported moved finding blocks the fallback" "$out" "[FAIL] 4."
contains "and is named" "$out" "mv-9"

rs_clear; mkdir -p "$cf_sup_go" "$rs_home/.config"
cp "$tmp/cf-ordinary.md" "$cf_sup_go/judge.md"; cp -R "$cf_home/.config/himmel" "$rs_home/.config/"
cf_ledger_admit "$PR" acme/repo judge:q1/judge
rs_st overlord
rs_row "$BR" "$SHA" codex mac-mini > "$rs_mac/cr-critic-scores.jsonl"
rs_export "$SHA" "$BR" j.bundle; rs_import j.bundle
rc=0; out="$(HANDOVER_DIR="$cf_hd" USER_SLUG=tester run)" || rc=$?
contains "plain plus judge: only the plain row is counted" "$out" "1 row(s) for $SHA with status=ok; stations: mac-mini 1 (imported bundle, key $(rs_key j.bundle))"
rm -rf "$cf_sup_go"
rs_clear
unset CR_FLOOR_KEY_DIR HIMMEL_POLICY_FOLLOWS_HOME HIMMEL_TEST_FIXTURE RUN_HOME
seed_ledger_ok

echo "---"
if [ "$fails" -eq 0 ]; then
    echo "ALL PASS"
    exit 0
else
    echo "$fails FAILED"
    exit 1
fi
