#!/usr/bin/env bash
# shellcheck disable=SC2015  # `[ test ] && [ test ] || { echo >&2; exit N; }` is the file's fail-closed guard shape
# scripts/handover/chief-kit/grant-round.sh - the chief grants
# ONE more /pr-check review round itself, on a persisted judge record, so the
# operator no longer hand-pastes `printf '2\n' > .git/cr-review-rounds/<b>.round`.
#
# Usage: grant-round.sh <pr> <new-head> <qid> [--repo <owner/repo>]
#        grant-round.sh --branch <branch> <new-head> <qid>
#        grant-round.sh --rebaseline <pr> <new-head> <qid> [--repo <owner/repo>]
#        grant-round.sh --rebaseline --branch <branch> <new-head> <qid>
# --repo reads the signed record from that adopted repo's bucket (where
# write-verdict.sh --repo writes it); without it, the harness bucket.
#
# A PR parks at the round-3 cap (review-round.sh). The cap
# exists so a worker cannot buy itself rounds; the chief is not the author, and
# an independent judge's record is a second non-author check (the go.sh
# --trust-reviewed trust model). Granted only when every condition holds:
#   (a) verdicts/<qid>/ holds a record for <new-head> that write-verdict.sh
#       wrote and signed (the mac), naming this PR (and this branch,
#       when it carries one), and every record in the qid parses;
#   (b) the PR is an OPEN same-repo type/slug branch that has reached the cap
#       (.round >= 3) and has .head state, i.e. there is a round to grant;
#   (c) <new-head> is the PR's live head, or its branch's local tip on top of it, re-read under the lock;
#   (d) the qid is unconsumed: no *.verdicts file names it, so one record buys
#       one round across every branch (the judge_nogo_record / judge_scope_record
#       rule).
# The grant takes the review-counter lock review-round.sh start takes (the same
# namespace as cr-reset.sh), backs up the old .round, records the qid as
# `<head> <head> <qid>/<name>` in <branch>.verdicts (the consumption record the
# scans above read), lowers .round to 2 so the next `start` is the one round it
# counts as 3, and appends one audit line to cr-review-rounds/grant-round.audit.
# .head and .delta are left alone: the later delta scope is unchanged.
#
#   (e) a round past 3 needs a judge NO-GO, a standing Critical or Important
#       ledger finding, or a record named `operator`, which the chief itself
#       can write (same-uid ceiling). The record is a
#       judge NO-GO, or a record named `operator` (write-verdict.sh --judge
#       operator, the operator's ruling quoted in its evidence), or the previous
#       reviewed head (.head) has a standing Critical or Important critic finding
#       in cr-critic-scores.jsonl (a non-deferred, non-disproved row
#       from a critic model). A judge GO record on a clean, suggestions-only or
#       unknown head refuses (16). A carried clean merge and the free rounds
#       (.free) are review-round.sh's, not this script's; a grant leaves .free
#       as it was. A free round moves .head to its own head, so (e) then reads
#       the findings there. The same-uid ceiling below
#       also means the chief, or any write-verdict caller, can name a record
#       `operator`: the name is a recorded claim, not an authenticated one.
#
# The --branch form grants a capped branch that has no PR yet. It differs from the
# PR form in four places:
#   (a) the record is a signed GO written with --branch and no --pr (no `pr:` line;
#       its `branch:` line must name <branch>);
#   (b) the branch's local tip must equal <new-head>, and its pushed tip (GRANT_ROUND_REMOTE,
#       default origin) must equal it, be an ancestor of it or be absent, read again under
#       the lock; a mismatch is exit 15, as for a PR whose live head moved;
#   (c) the branch has no open PR (listed with a GRANT_ROUND_NET_TIMEOUT bound, again
#       under the lock): an open PR is exit 12, a failed lookup exit 13; the form
#       needs GNU timeout or gtimeout for that bound and is exit 5 without one;
#   (d) the audit line carries pr=none.
#
# --rebaseline lifts review-round.sh's diff-growth breaker for <new-head> instead of
# granting a round. Record check (a), the live-head checks (c), the qid rule (d), both
# locks and the worker and relay refusals are as above, and the record must be a
# signed GO in both forms. The .round/.head and standing-finding checks (exit 16) do
# not apply, and the cap condition becomes: <branch>.size0 holds an armed `<S0> <head>`
# line or an unconsumed `rebase` line (overwritten; size0= then reads rebase:<head>), else exit 12. It appends `0000000000000000000000000000000000000000 <new-head> <qid>/<name>`
# to <branch>.verdicts (an all-zero first field keeps the 3-field grammar and never
# names a real head, so the head's judge NO-GO unlock stays whole), and rewrites
# .size0 to `rebase <new-head> <qid>/<name>`: the next start at <new-head> re-arms it at
# the new size. Both renames are undone together; .round, .head, .delta and .free are
# untouched and no .round backup is taken. The audit line reads
# `<ts> pr=<pr|none> branch=<b> head=<h> record=<qid>/<name> rebaseline size0=<S0>-><new-head> by=<session>`.
#
# Refused from a chief worker (HIMMEL_CONSOLE_LEG) and a chief relay
# (HIMMEL_CONSOLE_RELAY), as write-verdict.sh refuses them: a worker must not buy
# its own review rounds. The chief is not a worker, so it runs this itself.
#
# Exit: 0 granted / 1 bad input / 3 worker or relay caller, or the verdict scope is
# unresolved / 4 no qualifying signed record / 5 lock or state error (--branch: or no timeout binary) / 12 not
# grantable (fork, not OPEN, below the cap, no .head state, or a --branch name that
# is not a type/slug branch or has an open PR) / 13 gh failed / 14 qid already consumed / 15 NEW_HEAD
# is neither the live PR head nor the local tip on top of it (--branch form: see (b), or the remote read failed) / 16: a
# judge GO record with no standing Critical/Important finding on the previous head.
# Seams: GRANT_ROUND_GH (gh), GRANT_ROUND_REMOTE (the remote the pushed tip is read from), GRANT_ROUND_PRIMARY (the checkout whose git common
# dir holds the state; default this script's own repo), GRANT_ROUND_LOCK_LIB.
# Platform guard: POSIX bash 3.2+.
set -uo pipefail
case "${BASH_SOURCE[0]}" in */*) _ah_d="${BASH_SOURCE[0]%/*}" ;; *) _ah_d=. ;; esac
. "$_ah_d/../../cr/anchor-handoff.sh" || exit 2
case "${BASH_SOURCE[0]}" in */*) _csg_dir="${BASH_SOURCE[0]%/*}" ;; *) _csg_dir=. ;; esac
_csg_lib="$_csg_dir/../../lib/chokepoint-seam-guard.sh"
# shellcheck source=scripts/lib/chokepoint-seam-guard.sh
# shellcheck disable=SC1091
if ! { [ -r "$_csg_lib" ] && . "$_csg_lib"; }; then
    echo "grant-round: cannot load $_csg_lib - refusing" >&2
    exit 96
fi
chokepoint_seam_guard scripts/handover/chief-kit/grant-round.sh || exit 96

usage() {
    echo "usage: grant-round.sh <pr> <new-head> <qid> [--repo <owner/repo>]" >&2
    echo "       grant-round.sh --branch <branch> <new-head> <qid>   (a capped branch with no PR yet; no --repo)" >&2
    echo "       grant-round.sh --rebaseline <pr> <new-head> <qid> [--repo <owner/repo>]   (lift the diff-growth breaker for <new-head>)" >&2
    echo "       grant-round.sh --rebaseline --branch <branch> <new-head> <qid>" >&2
    exit 1
}
REBASELINE=0
if [ "${1:-}" = --rebaseline ]; then REBASELINE=1; shift; fi
BRANCH_FORM=0
if [ "${1:-}" = --branch ]; then
    [ "$#" -eq 4 ] && [ -n "$2" ] || usage
    BRANCH_FORM=1 PR="" branch=$2 HEAD_SHA=$3 QID=$4 VREPO=""
    WHAT="branch $branch"
else
    [ "$#" -eq 3 ] || { [ "$#" -eq 5 ] && [ "$4" = --repo ] && [ -n "$5" ]; } || usage
    PR=$1 HEAD_SHA=$2 QID=$3 VREPO="${5:-}"
    case "$PR" in ''|0*|*[!0-9]*) echo "grant-round: <pr> must be a PR number without a leading zero (got '$PR')" >&2; exit 1 ;; esac
    WHAT="PR $PR"
fi
case "$HEAD_SHA" in *[!0123456789abcdef]*) echo "grant-round: <new-head> must be the full 40-char lowercase hex sha" >&2; exit 1 ;; esac
[ "${#HEAD_SHA}" -eq 40 ] || { echo "grant-round: <new-head> must be the full 40-char lowercase hex sha" >&2; exit 1; }
case "$QID" in ''|[!A-Za-z0-9]*|*[!A-Za-z0-9._-]*) echo "grant-round: qid '$QID' is not a path segment ([A-Za-z0-9][A-Za-z0-9._-]*)" >&2; exit 1 ;; esac

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB="$HERE/../../lib"
# shellcheck source=scripts/lib/go-gate.sh
# shellcheck disable=SC1091
if ! . "$LIB/go-gate.sh" 2>/dev/null || ! declare -F chief_worker >/dev/null 2>&1 \
        || ! declare -F go_verdict_snapshot >/dev/null 2>&1 || ! declare -F go_verdict_mac_ok_text >/dev/null 2>&1; then
    echo "grant-round: cannot load scripts/lib/go-gate.sh - refusing (the worker check must fail closed)" >&2
    exit 3
fi
if chief_worker; then
    echo "grant-round: refusing - this is a chief-spawned worker (HIMMEL_CONSOLE_LEG is set); a worker never buys its own review round." >&2
    exit 3
fi
case "$(printf '%s' "${HIMMEL_CONSOLE_RELAY:-}" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')" in
    ''|0|false|off|no) ;;
    *) echo "grant-round: refusing - this is a chief relay (HIMMEL_CONSOLE_RELAY is set); a relay never grants a round." >&2; exit 3 ;;
esac
# shellcheck source=scripts/lib/git-clean.sh
. "$LIB/git-clean.sh" 2>/dev/null && git_env_scrub
# shellcheck source=scripts/lib/handover-path.sh
# shellcheck disable=SC1091
. "$LIB/handover-path.sh" 2>/dev/null || { echo "grant-round: cannot load scripts/lib/handover-path.sh" >&2; exit 3; }

ANCHOR="$(cd "$HERE/../../.." && pwd)"
PRIMARY="${GRANT_ROUND_PRIMARY:-$ANCHOR}"
GH_READ_BIN="$LIB/gh-read.sh"
[ -f "$GH_READ_BIN" ] || GH_READ_BIN=gh
GH="${GRANT_ROUND_GH:-$GH_READ_BIN}"
REMOTE="${GRANT_ROUND_REMOTE:-origin}"
NET_TIMEOUT="${GRANT_ROUND_NET_TIMEOUT:-20}"
case "$NET_TIMEOUT" in ''|*[!0-9]*) NET_TIMEOUT=20 ;; esac
[ "$((10#$NET_TIMEOUT))" -gt 0 ] || NET_TIMEOUT=20
# shellcheck source=scripts/lib/timeout-bin.sh
# shellcheck disable=SC1091
{ [ -r "$LIB/timeout-bin.sh" ] && . "$LIB/timeout-bin.sh"; } 2>/dev/null || _TIMEOUT_BIN=""
LOCK_LIB="${GRANT_ROUND_LOCK_LIB:-$LIB/shared-branch-lock.sh}"

pr_json() { (cd "$PRIMARY" && "$GH" pr view "$PR" ${VREPO:+--repo "$VREPO"} --json headRefName,headRefOid,isCrossRepository,state 2>/dev/null); }
local_descendant() {
    [ "$(git -C "$PRIMARY" rev-parse --verify -q "refs/heads/$branch^{commit}")" = "$HEAD_SHA" ] || return 1
    [ -z "$1" ] || { [ "$1" != "$HEAD_SHA" ] && git -C "$PRIMARY" merge-base --is-ancestor "$1" "$HEAD_SHA" 2>/dev/null; }
}
live_ok() { [ -n "$1" ] && { [ "$1" = "$HEAD_SHA" ] || local_descendant "$1"; }; }
tip_ok() {
    local_tip="$(git -C "$PRIMARY" rev-parse --verify -q "refs/heads/$branch^{commit}")"
    [ "$local_tip" = "$HEAD_SHA" ] || return 1
    lsr="$("$_TIMEOUT_BIN" -k 5 "$NET_TIMEOUT" git -C "$PRIMARY" ls-remote --heads "$REMOTE" "refs/heads/$branch")" || return 1
    pushed_tip="$(printf '%s\n' "$lsr" | awk -v ref="refs/heads/$branch" '$2 == ref {print $1}')"
    local_tip="$(git -C "$PRIMARY" rev-parse --verify -q "refs/heads/$branch^{commit}")"
    [ "$local_tip" = "$HEAD_SHA" ] && { [ "$pushed_tip" = "$HEAD_SHA" ] || local_descendant "$pushed_tip"; }
}
pr_exists() {
    open_prs="$(cd "$PRIMARY" && "$_TIMEOUT_BIN" -k 5 "$NET_TIMEOUT" "$GH" pr list --head "$branch" --state open --limit 200 --json number,isCrossRepository --jq '[.[] | select(.isCrossRepository | not)] | length')" || return 2
    case "$open_prs" in ''|*[!0-9]*) return 2 ;; 0) return 1 ;; esac
    return 0
}
if [ "$BRANCH_FORM" = 1 ]; then
    [ -n "$_TIMEOUT_BIN" ] || { echo "grant-round: the --branch form needs GNU timeout (or gtimeout) to bound its remote and PR reads; refusing" >&2; exit 5; }
    if ! [[ "$branch" =~ ^[a-z]+/[A-Za-z0-9._+-]+$ ]] || ! git check-ref-format --branch "$branch" >/dev/null 2>&1; then
        echo "grant-round: '$branch' is not a type/slug branch" >&2
        exit 12
    fi
    tip_ok || { echo "grant-round: $HEAD_SHA is not the local tip of $branch with a pushed tip equal to it, behind it or absent (local ${local_tip:-none}, pushed ${pushed_tip:-none}); a record for another head grants nothing" >&2; exit 15; }
    pr_exists; pr_rc=$?
    [ "$pr_rc" -ne 0 ] || { echo "grant-round: $branch already has an open PR; grant it with the PR form" >&2; exit 12; }
    [ "$pr_rc" -eq 1 ] || { echo "grant-round: cannot list the open PRs of $branch; refusing" >&2; exit 13; }
else
    view="$(pr_json)" || { echo "grant-round: gh pr view $PR failed" >&2; exit 13; }
    branch="$(printf '%s' "$view" | jq -r '.headRefName // empty')"
    live_head="$(printf '%s' "$view" | jq -r '.headRefOid // empty')"
    [ "$(printf '%s' "$view" | jq -r '.isCrossRepository')" = "false" ] || { echo "grant-round: PR $PR is from a fork; refusing" >&2; exit 12; }
    [ "$(printf '%s' "$view" | jq -r '.state // empty')" = "OPEN" ] || { echo "grant-round: PR $PR is not OPEN" >&2; exit 12; }
    if ! [[ "$branch" =~ ^[a-z]+/[A-Za-z0-9._+-]+$ ]] || ! git check-ref-format --branch "$branch" >/dev/null 2>&1; then
        echo "grant-round: PR $PR head branch '$branch' is not a type/slug branch" >&2
        exit 12
    fi
    if ! live_ok "$live_head"; then
        echo "grant-round: $HEAD_SHA is neither PR $PR's live head ($live_head) nor the local tip of $branch on top of it; a record for another head grants nothing" >&2
        exit 15
    fi
fi

ROOT="$(go_resolve_root "$ANCHOR")" && [ -n "$ROOT" ] || { echo "grant-round: cannot resolve the handover root" >&2; exit 3; }
SCOPE="$(go_verdict_scope "$ANCHOR" "$VREPO")" && [ -n "$SCOPE" ] || { echo "grant-round: cannot resolve this repo's verdict scope" >&2; exit 3; }
vdir="$ROOT"
[ -d "$vdir" ] && [ ! -L "$vdir" ] || { echo "grant-round: handover root '$vdir' is not a plain directory" >&2; exit 4; }
for seg in "${SCOPE%%/*}" "${SCOPE#*/}" verdicts "$QID"; do
    vdir="$vdir/$seg"
    if [ ! -d "$vdir" ] || [ -L "$vdir" ]; then
        echo "grant-round: no verdict record directory for qid $QID" >&2
        exit 4
    fi
done
re_session='^writer-session: [A-Za-z0-9-]+$'
# shellcheck source=scripts/lib/t3-thread-id.sh
# shellcheck disable=SC1091
. "$LIB/t3-thread-id.sh" 2>/dev/null || t3_thread_id_ok() { return 1; }
session_line_ok() {
    case "$1" in 'writer-session: t3:'*) t3_thread_id_ok "${1#writer-session: t3:}" ;; *) [[ $1 =~ $re_session ]] ;; esac
}
re_written='^written-at: [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$'
record=""
for f in "$vdir"/*.md; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    if [ -L "$f" ] || [ ! -f "$f" ]; then echo "grant-round: $f is not a plain file - qid $QID refused" >&2; exit 4; fi
    name="${f##*/}"; name="${name%.md}"
    case "$name" in ''|[!A-Za-z0-9]*|*[!A-Za-z0-9._-]*) echo "grant-round: record name '$name' is not a path segment - qid $QID refused" >&2; exit 4 ;; esac
    if ! go_verdict_snapshot "$f"; then
        echo "grant-round: $f cannot be read whole (unreadable, empty or NUL) - qid $QID refused" >&2
        exit 4
    fi
    snap=$GO_VERDICT_SNAP
    l1="" l2="" l3="" l4="" l5="" l6="" l7="" l8="" l9="" l10="" l11="" l12=""
    # shellcheck disable=SC2034  # l9 is the blank line the read must consume
    { IFS= read -r l1; IFS= read -r l2; IFS= read -r l3; IFS= read -r l4
      IFS= read -r l5; IFS= read -r l6; IFS= read -r l7; IFS= read -r l8
      IFS= read -r l9; IFS= read -r l10; IFS= read -r l11; IFS= read -r l12; } <<EOF_SNAP 2>/dev/null
$snap
EOF_SNAP
    if [ "$l1" != "# VERDICT $QID - $name" ] || [ -n "$l2$l5$l7" ] || [ "$l6" != "## Verdict" ] \
        || ! session_line_ok "$l3" || ! [[ $l4 =~ $re_written ]]; then
        echo "grant-round: $f does not parse as a write-verdict.sh record - qid $QID refused" >&2
        exit 4
    fi
    # shellcheck disable=SC2016  # the backticks are the verdict line's literal text
    word="$(printf '%s\n' "$l8" | sed -nE 's/^\*\*(GO|NO-GO)\*\* for head `([0-9a-f]{40})`\.?$/\1 \2/p')"
    [ -n "$word" ] || { echo "grant-round: $f has no verdict line - qid $QID refused" >&2; exit 4; }
    [ -z "$record" ] || continue
    [ "${word#* }" = "$HEAD_SHA" ] || continue
    go_verdict_mac_ok_text "$snap" "$SCOPE" "$QID" "$name" || continue
    if [ "$BRANCH_FORM" = 1 ]; then
        [ "$l10" = "branch: $branch" ] && [ "${word%% *}" = GO ] || continue
    else
        [ "$l10" = "pr: $PR" ] || continue
        [ "$REBASELINE" != 1 ] || [ "${word%% *}" = GO ] || continue
        lbr=$l11
        case "$l11" in 'repo: '*) lbr=$l12 ;; esac
        case "$lbr" in 'branch: '*) [ "${lbr#branch: }" = "$branch" ] || continue ;; esac
    fi
    record="$QID/$name"
    rword="${word%% *}"
done
if [ -z "$record" ]; then
    echo "grant-round: no signed write-verdict.sh record in $QID names head $HEAD_SHA for $WHAT${PR:+ (branch $branch)}" >&2
    exit 4
fi

common="$(git -C "$PRIMARY" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" \
    || { echo "grant-round: cannot resolve the git common dir" >&2; exit 5; }
dir="$common/cr-review-rounds"
round_f="$dir/$branch.round" head_f="$dir/$branch.head" verd_f="$dir/$branch.verdicts"
audit_f="$dir/grant-round.audit"
[ -f "$LOCK_LIB" ] || { echo "grant-round: counter lock library missing at $LOCK_LIB" >&2; exit 5; }
if ! (cd "$PRIMARY" && SHARED_BRANCH_LOCK_NS=himmel-cr-review-round SHARED_BRANCH_LOCK_HOLDER_PID=$$ \
        bash "$LOCK_LIB" acquire-wait "." "$branch" "grant-round" 10 60 >/dev/null 2>&1); then
    echo "grant-round: cannot acquire the review-counter lock for $branch" >&2
    exit 5
fi
owner="$(cd "$PRIMARY" && SHARED_BRANCH_LOCK_NS=himmel-cr-review-round bash "$LOCK_LIB" status "." "$branch" 2>/dev/null)"
case "$owner" in
    '{"pid":'*) ;;
    *)
        (cd "$PRIMARY" && SHARED_BRANCH_LOCK_NS=himmel-cr-review-round \
            bash "$LOCK_LIB" release "." "$branch" >/dev/null 2>&1) || true
        echo "grant-round: counter lock holder state for $branch is missing or unreadable; refusing" >&2
        exit 5
        ;;
esac
glock="_grant-round-qid-scan"
if ! (cd "$PRIMARY" && SHARED_BRANCH_LOCK_NS=himmel-cr-review-round SHARED_BRANCH_LOCK_HOLDER_PID=$$ \
        bash "$LOCK_LIB" acquire-wait "." "$glock" "grant-round" 10 60 >/dev/null 2>&1); then
    (cd "$PRIMARY" && SHARED_BRANCH_LOCK_NS=himmel-cr-review-round \
        bash "$LOCK_LIB" release-if-owner "." "$branch" "$owner" >/dev/null 2>&1) || true
    echo "grant-round: cannot acquire the grant-round qid lock" >&2
    exit 5
fi
gowner="$(cd "$PRIMARY" && SHARED_BRANCH_LOCK_NS=himmel-cr-review-round bash "$LOCK_LIB" status "." "$glock" 2>/dev/null)"
case "$gowner" in
    '{"pid":'*) ;;
    *)
        (cd "$PRIMARY" && SHARED_BRANCH_LOCK_NS=himmel-cr-review-round \
            bash "$LOCK_LIB" release "." "$glock" >/dev/null 2>&1) || true
        (cd "$PRIMARY" && SHARED_BRANCH_LOCK_NS=himmel-cr-review-round \
            bash "$LOCK_LIB" release-if-owner "." "$branch" "$owner" >/dev/null 2>&1) || true
        echo "grant-round: qid lock holder state is missing or unreadable; refusing" >&2
        exit 5
        ;;
esac
release() {
    (cd "$PRIMARY" && SHARED_BRANCH_LOCK_NS=himmel-cr-review-round \
        bash "$LOCK_LIB" release-if-owner "." "$glock" "$gowner" >/dev/null 2>&1) || true
    (cd "$PRIMARY" && SHARED_BRANCH_LOCK_NS=himmel-cr-review-round \
        bash "$LOCK_LIB" release-if-owner "." "$branch" "$owner" >/dev/null 2>&1) || true
}
fail() { release; echo "grant-round: $2" >&2; exit "$1"; }

scan=0
grep -rqsF --include='*.verdicts' " $QID/" "$dir" 2>/dev/null || scan=$?
[ "$scan" -ne 0 ] || fail 14 "qid $QID is already consumed (a *.verdicts file names it); one record buys one round"
[ "$scan" -eq 1 ] || [ ! -d "$dir" ] || fail 5 "cannot scan $dir for a consumed $QID (grep rc $scan)"

if [ "$REBASELINE" = 1 ]; then
    size0_f="$dir/$branch.size0"
    size0_line=""
    if [ -f "$size0_f" ] && [ ! -L "$size0_f" ]; then size0_line="$(cat "$size0_f")"; fi
    size0_re="^([0-9]+) [0-9a-f]{40}([0-9a-f]{24})?\$"
    size0_rebase_re="^rebase ([0-9a-f]{40}([0-9a-f]{24})?) [A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9][A-Za-z0-9._-]*\$"
    if [[ $size0_line =~ $size0_re ]]; then
        size0_old="${BASH_REMATCH[1]}"
    elif [[ $size0_line =~ $size0_rebase_re ]]; then
        size0_old="rebase:${BASH_REMATCH[1]}"
    else
        fail 12 "no armed size baseline (.size0) for $branch; there is nothing to re-baseline"
    fi
    { [ ! -e "$verd_f" ] || { [ -f "$verd_f" ] && [ ! -L "$verd_f" ]; }; } || fail 5 "$verd_f is not a plain file"
else
    [ -f "$round_f" ] && [ ! -L "$round_f" ] && [ -f "$head_f" ] && [ ! -L "$head_f" ] \
        || fail 12 "no review-round .round/.head state for $branch; nothing to grant"
    round="$(cat "$round_f" 2>/dev/null)"
    case "$round" in ''|*[!0-9]*) fail 5 "invalid counter state in $round_f - refusing to rewrite it" ;; esac
    [ "$round" -ge 3 ] || fail 12 "$branch is at round $round, below the cap of 3; there is no round to grant"
    { [ ! -e "$verd_f" ] || { [ -f "$verd_f" ] && [ ! -L "$verd_f" ]; }; } || fail 5 "$verd_f is not a plain file"

    if [ "${record#*/}" != operator ] && [ "$rword" != NO-GO ]; then
        prev="$(cat "$head_f")"
        standing="$(LEDGER="$common/cr-critic-scores.jsonl" BRANCH="$branch" PREV="$prev" node -e '
    const fs = require("fs"), e = process.env;
    let lines = [];
    try { lines = fs.readFileSync(e.LEDGER, "utf8").split("\n").filter(Boolean); } catch { process.exit(0); }
    const at = (h) => { h = String(h || "").toLowerCase(); return h.length >= 7 && e.PREV.startsWith(h); };
    const critic = (m) => m !== "claude" && m !== "claude-floor" && m !== "codex-adv";
    const keyOf = (o) => [String(o.finding_id), o.artifact || "diff", o.perspective || "off"].join("\u001f");
    const sev = new Map(), verdict = new Map();
    for (const line of lines) {
      let o;
      try { o = JSON.parse(line); } catch { continue; }
      if (!o || o.branch !== e.BRANCH) continue;
      if (o.kind === "finding" && critic(o.model) && at(o.head)) { sev.set(keyOf(o), String(o.severity || "")); verdict.set(keyOf(o), String(o.verdict || "")); }
      if (o.kind === "amend" && at(o.target_head) && verdict.has(keyOf(o)) && o.set && typeof o.set.verdict === "string") verdict.set(keyOf(o), o.set.verdict);
    }
    const big = new Set(["crit", "critical", "imp", "important"]);
    if ([...sev].some(([k, s]) => big.has(s) && verdict.get(k) !== "deferred" && verdict.get(k) !== "disproved")) process.stdout.write("standing");
    ' 2>/dev/null)"  # swallow-ok: a failed ledger read leaves standing empty, which refuses (16)
        [ "$standing" = standing ] || fail 16 "a judge GO record buys no round past 3 unless the previous head ${prev:-?} has a standing Critical or Important finding (a clean or suggestions-only head gets none); a judge NO-GO record or a recorded operator ruling (a record named 'operator') does"
    fi

fi

if [ "$BRANCH_FORM" = 1 ]; then
    pr_exists; pr_rc=$?
    [ "$pr_rc" -ne 0 ] || fail 12 "$branch gained an open PR while the lock was taken; grant it with the PR form"
    [ "$pr_rc" -eq 1 ] || fail 13 "cannot list the open PRs of $branch"
    tip_ok || fail 15 "$branch tip moved while the lock was taken"
else
    view2="$(pr_json)" || fail 13 "gh pr view $PR failed"
    live_ok "$(printf '%s' "$view2" | jq -r '.headRefOid // empty')" \
        && [ "$(printf '%s' "$view2" | jq -r '.headRefName // empty')" = "$branch" ] \
        || fail 15 "PR $PR head moved while the lock was taken"
    [ "$(printf '%s' "$view2" | jq -r '.state // empty')" = "OPEN" ] \
        && [ "$(printf '%s' "$view2" | jq -r '.isCrossRepository')" = "false" ] \
        || fail 12 "PR $PR is no longer an open same-repo PR"
fi

ts="$(date +%Y%m%dT%H%M%S)-$$"
tmp_verd="$verd_f.tmp.$$"
pre_verd="$verd_f.pre.$$"
if [ "$REBASELINE" = 1 ]; then
    size0_new="rebase $HEAD_SHA $record"
    tmp_size0="$size0_f.tmp.$$"
    pre_size0="$size0_f.pre.$$"
    cp -p "$size0_f" "$pre_size0" || fail 5 "could not back up $size0_f"
    if [ -e "$verd_f" ]; then cp -p "$verd_f" "$pre_verd" || { rm -f "$pre_size0"; fail 5 "could not back up $verd_f"; }; fi
    if ! { cat "$verd_f" 2>/dev/null || [ ! -e "$verd_f" ]; } > "$tmp_verd" \
        || ! printf '0000000000000000000000000000000000000000 %s %s\n' "$HEAD_SHA" "$record" >> "$tmp_verd" \
        || ! printf '%s\n' "$size0_new" > "$tmp_size0"; then
        rm -f "$tmp_verd" "$tmp_size0" "$pre_verd" "$pre_size0"
        fail 5 "cannot stage the re-baseline for $branch"
    fi
    audit_tail="pr=${PR:-none} branch=$branch head=$HEAD_SHA record=$record rebaseline size0=$size0_old->$HEAD_SHA"
    audit_line="$(date -u +%Y-%m-%dT%H:%M:%SZ) $audit_tail by=${CLAUDE_CODE_SESSION_ID:-unknown}"
    scratch_files=("$tmp_verd" "$tmp_size0" "$pre_verd" "$pre_size0")
    granted_p() { [ -f "$size0_f" ] && [ "$(cat "$size0_f")" = "$size0_new" ]; }
    restore_files() {
        if [ -e "$pre_verd" ]; then mv "$pre_verd" "$verd_f"; else rm -f "$verd_f"; fi
        mv "$pre_size0" "$size0_f"
        rm -f "$tmp_size0"
    }
else
    cp -p "$round_f" "$round_f.bak-$ts" || fail 5 "could not back up $round_f"
    if [ -e "$verd_f" ]; then cp -p "$verd_f" "$pre_verd" || fail 5 "could not back up $verd_f"; fi
    tmp_round="$round_f.tmp.$$"
    if ! { cat "$verd_f" 2>/dev/null || [ ! -e "$verd_f" ]; } > "$tmp_verd" \
        || ! printf '%s %s %s\n' "$HEAD_SHA" "$HEAD_SHA" "$record" >> "$tmp_verd" \
        || ! printf '2\n' > "$tmp_round"; then
        rm -f "$tmp_verd" "$tmp_round" "$pre_verd"
        fail 5 "cannot stage the grant for $branch"
    fi
    audit_tail="pr=${PR:-none} branch=$branch head=$HEAD_SHA record=$record"
    audit_line="$(date -u +%Y-%m-%dT%H:%M:%SZ) $audit_tail round=$round->2 by=${CLAUDE_CODE_SESSION_ID:-unknown}"
    scratch_files=("$tmp_verd" "$tmp_round" "$pre_verd")
    granted_p() { [ -f "$round_f" ] && [ "$(cat "$round_f")" = 2 ]; }
    restore_files() {
        if [ -e "$pre_verd" ]; then mv "$pre_verd" "$verd_f"; else rm -f "$verd_f"; fi
        rm -f "$tmp_round"
    }
fi
if ! printf '%s\n' "$audit_line" >> "$audit_f"; then
    rm -f "${scratch_files[@]}"
    fail 5 "cannot append the audit line to $audit_f; nothing was granted"
fi
undo() {
    granted_p && return 0
    restore_files
    printf '%s ROLLED-BACK %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$audit_tail" >> "$audit_f" 2>/dev/null || true
}
now_owner="$(cd "$PRIMARY" && SHARED_BRANCH_LOCK_NS=himmel-cr-review-round bash "$LOCK_LIB" status "." "$branch" 2>/dev/null)"
now_gowner="$(cd "$PRIMARY" && SHARED_BRANCH_LOCK_NS=himmel-cr-review-round bash "$LOCK_LIB" status "." "$glock" 2>/dev/null)"
if [ "$now_owner" != "$owner" ] || [ "$now_gowner" != "$gowner" ]; then
    rm -f "${scratch_files[@]}" "$round_f.bak-$ts"
    printf '%s ROLLED-BACK lock-lost %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$audit_tail" >> "$audit_f" 2>/dev/null || true
    fail 5 "lost the review-counter or qid lock before the renames; nothing was granted"
fi
trap 'undo; release; exit 5' INT TERM HUP
# prim-ok: two staged files are renamed in a fixed order under two locks, with undo; atomic_write publishes one stream
if ! mv "$tmp_verd" "$verd_f"; then
    rm -f "$tmp_verd"
    undo
    fail 5 "cannot record the judge record $record as consumed for $branch"
fi
if [ "$REBASELINE" = 1 ]; then second_tmp="$tmp_size0" second_dst="$size0_f" grant_kind=re-baseline; else second_tmp="$tmp_round" second_dst="$round_f" grant_kind=round; fi
# prim-ok: the second rename of the staged pair; see the verdict rename above
if ! mv "$second_tmp" "$second_dst"; then
    undo
    fail 5 "cannot persist the granted $grant_kind for $branch"
fi
trap - INT TERM HUP
rm -f "$pre_verd" "${pre_size0:-}"
release
if [ "$REBASELINE" = 1 ]; then
    echo "re-baselined $branch ($WHAT): size0 $size0_old -> rebase at ${HEAD_SHA:0:12}, $record consumed"
else
    echo "granted one review round on $branch ($WHAT): round $round -> 2, $record consumed, backup .round.bak-$ts"
fi
exit 0
