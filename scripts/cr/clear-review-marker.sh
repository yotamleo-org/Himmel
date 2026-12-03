#!/usr/bin/env bash
# cr/clear-review-marker.sh — sanctioned review-marker clearing chokepoint.
#
# Local certification evaluates the full ledger gates at the checked-out SHA.
# Only a confirmed unpublished branch can lose its unbound marker before push.
#
# Gates (ALL must hold):
#   1. A marker exists, or --pre-push requests certification of the local tip without one.
#   2. The marker binds a pushed remote, destination ref, push ENDPOINT URL and
#      diff-base SHA; the endpoint ref's ACTUAL head (resolved via the endpoint,
#      never the mutable alias) must equal the branch tip the ledger certifies.
#      An unpushed or failed push must never let local evidence clear a marker
#      for older remote code. If the marker SHA is stale, gates 3-4 certify the
#      current tip; a stale docs-audit marker is still refused until a push
#      remints its lane.
#   3. The CR ledger records a critic that actually RESPONDED at the branch tip
#      (>=1 `avail ... status=ok`). Zero responders is a MISSING signal, not a
#      clean one (a rate-limited or timed-out critic) — refuse.
#   3b. OPT-IN (CR_REQUIRE_CROSS_MODEL): >=1 responder must be
#      NON-claude — a single-model Claude self-review floor is not sufficient in
#      this setup. Default off (adopter-portable floor). Else refuse.
#      OPT-IN ESCAPE (CR_FLOOR_FALLBACK=claude-only): when 3b would
#      otherwise refuse, accept the Claude-only floor instead IFF a
#      `claude-floor` avail-ok row exists WITH its provenance artifact (a
#      context-free review by claude-floor-review.sh; a
#      session-written `claude` row no longer counts), zero blocking findings
#      are recorded, AND every non-Claude lane that recorded ANY avail row at
#      this head is `unavailable` with a VERIFIED-exhaustion reason
#      (quota/rate-limit, or `vacuous` for coderabbit only) — or critics.json
#      lists an EMPTY panel and no lane recorded a row. A lane that never ran
#      (with a non-empty panel), or that failed for any other reason (auth,
#      404, config, timeout, an unclassified rc), still refuses. `claude-floor`
#      is the Claude model family: never cross-model evidence. Default unset
#      (no fallback). Clearing THROUGH that escape is its own audited outcome:
#      under the opt-in the CLEARED line carries `via=` —
#      `via=cross-model` when a non-Claude lane reviewed the SHA,
#      `via=claude-floor same_model=1 context_free=1 exhausted=<lanes>` when the
#      same-model floor did — and the CR-clean message says which. So
#      CR_REQUIRE_CROSS_MODEL keeps meaning what its name says, and the durable
#      log answers "was this SHA reviewed by a non-Claude lane?" per clear.
#   4. The ledger records NO blocking finding at that SHA (severity crit|imp
#      whose verdict is anything other than `disproved` or a TRACKED `deferred`).
#      `amend` supersede records are applied before this is judged, so a
#      correction (wrong severity, wrong head) actually takes effect; a
#      `deferred` verdict clears ONLY with a ticket key AND a reason, so a bare
#      "deferred" is still blocking. Exception: when a signed judge GO at the
#      tip stands in for the panel (review-round.sh judge-go), a crit|imp at
#      the reviewed head whose verdict is exactly `fixed` is the delta that GO
#      rules on and does not block; the clear is audited FIXED-UNDER-JUDGE-GO.
#      A stand-in that was not taken is audited JUDGE-GO-NOT-TAKEN with the
#      verb's refusal line; the clear never passes --open-threads-ok.
#   4b. The ledger records NO finding at that SHA with an EMPTY/missing verdict
#      — including `sug`, which gate 4 never blocks on. `amend`
#      records are applied first, same as gate 4. A cleared head must carry a
#      decision for every finding, not just crit|imp.
#   4e. A lane=full marker needs, on a branch with `score` rows, a
#      `preflight` row (/pr-check step 2.8) stamped before the first `score`
#      row at a commit this branch added. The docs-audit lane and a branch whose
#      first such row predates the gate are exempt (reason=missing-preflight).
#   4f. A lane=full marker whose diff changes a non-test guard or gate file
#      (scripts/hooks/, scripts/ci/check-*, clear-review-marker.sh,
#      scripts/testing/check-*, chief-kit
#      ready-check.sh) needs a `blast` row stamped with this branch at any
#      head: the blast-radius pass ran, or an `off` row with a reason (audited
#      as blast=off on the CLEARED line). As in 4e, a branch with no `score`
#      row, or whose first `score` row predates the gate, is exempt
#      (reason=missing-blast-radius).
#   4g. A lane=full marker whose diff adds a code comment needs a `comments`
#      row (/pr-check step 3.7) stamped with this branch at the clearing head,
#      or at an earlier head with no comment added since (counted from that head
#      merged with the base point the tip merged, so a merge-forward's lines from
#      the base are not the branch's); an `off` row audits as
#      comments=off. The comments are counted by the HIMMEL_REPO anchor's
#      scripts/lint/check-history-comments.sh, never the copy beside this script
#      (an absolute-path run is the branch's own copy), so a branch cannot edit
#      its counter; an unset or relative HIMMEL_REPO, or a counter or row that
#      cannot be read, refuses closed. A marker minted before the gate day is exempt
#      (reason=missing-comment-review).
#   4d. Every finding stamped with this branch whose effective verdict is
#      agreed or fixed, at ANY round head, has a variant-sweep record in
#      <git-common-dir>/cr-class-sweeps/<branch> (written by
#      write-verdicts.sh sweep). A legacy row with no branch stamp is exempt, and
#      so is a design-skill row: artifact exactly spec or plan at a head that is
#      not a commit hex (a document outside the tree has no code class to sweep).
#      `--check-sweeps <file>` runs only this gate's record
#      check over the SWEEP lines in <file>, at write time: exit 14 when the
#      gate would refuse one, else 0; no marker, no write, no clear.
#   5. POST-PR ONLY: when a PR already exists for the branch, its head commit
#      must BE the branch tip certified by the ledger, and check-ci.sh must also return 0 (CI green +
#      all review threads resolved + no changes-requested). check-ci evaluates
#      the PR HEAD, so without the head binding a green PR at a DIFFERENT commit
#      would satisfy this gate for code the review never covered. Pre-PR there is
#      no PR to evaluate — that is the marker's PRIMARY case (it gates
#      `gh pr create`), so gates 1-4 stand alone.
#   6. The read-validate-delete critical section runs under the branch-scoped
#      CR marker lock that check-cr-before-push.sh's marker write also takes,
#      and the marker's SHA, LANE and remote binding must be
#      unchanged inside it. Without the lock a push landing between the final
#      check and the unlink would leave a marker for NEWER, unreviewed code
#      deleted; without the lane check a marker reminted docs-audit mid-gate
#      cleared under the stale-marker fallback with no docs-audit refusal.
#
# Usage: clear-review-marker.sh [<branch>] [--dry-run | --pre-push [--pr-files <title-file> <body-file>]]
#        clear-review-marker.sh --check-findings --tip <full-sha> [--assume-go] <branch>
#   --pre-push verifies the checked-out tip. An older published head keeps its marker until a successful push and normal clear.
#   --dry-run  run every gate that can be checked without writing, report the
#              verdict, then STOP (never clears). Skips the
#              branch-wide still-open check specifically: that check's own
#              underlying command amends the shared ledger as a side effect
#              of checking, which --dry-run must never do (see gate 4c).
#   --check-findings  the GO-time read of gates 4, 4b and 4c, for
#              ready-check.sh. It runs this script's own ledger verdict, the
#              review-head rule above and the same blocking predicate, at <tip>,
#              and writes nothing: no marker, no ledger row, no audit line, no
#              gh or remote call. It needs no marker and no checked-out branch.
#              Gate 4c is read from `review-round.sh promote --check`, the
#              merge's own reader with its ledger amends skipped (a <tip> this
#              repository does not hold is not read there).
#              Exit 0 (no blocking, unadjudicated or still-open finding), 15
#              (gate 4), 14 (gate 4b, gate 4c, a malformed ledger, or the 3c
#              family record), 10 usage, 12 the branch has a recorded round
#              head but <tip> is not a commit in this repository. Gates 3,
#              3b, 4d, 4e, 4f, 4g and 5 are not part of it.
#   --assume-go  with --check-findings only: judge as the merge will once the
#              chief's GO exists. The judge-go lookup counts as accepted, so
#              the gates run at the recorded round head with `fixed` passing;
#              its cap and descent checks are not re-run (the caller also reads
#              the run without this flag, and refuses on either).
#
# Exit codes (--check-findings reads, never clears: 0, 10, 12, 14 and 15 mean what
# its Usage entry above says, and 11 is the same missing tool as below):
#   0   marker cleared, local tip certified (a published branch may retain its marker), dry run passed, or no marker
#   10  usage error or invalid title/body supplied with --pr-files
#   11  required tool or component missing (git / node / review-default-base / the branch-lock lib)
#   12  cannot resolve the branch, its tip, the local origin default branch, or the marker path,
#       or the branch is not the one checked out in cwd — refused
#   13  the branch tip, the marker SHA/lane/remote binding changed while the
#       gates ran, or a concurrent marker writer holds the branch lock —
#       re-run /pr-check
#   14  no critic responded at that SHA — no evidence /pr-check ran; refused.
#       Also: CR_REQUIRE_CROSS_MODEL set but no NON-claude critic responded (3b)
#       AND (CR_FLOOR_FALLBACK is unset, or the non-Claude lane(s) are not all
#       verified-exhausted — see 3b above), a stale docs-audit marker, or a family
#       policy, cutover, module, lineage or reviewer-evidence refusal.
#       Also (4b): a finding at that SHA has no recorded verdict
#       (agree/disprove/defer it, then re-run).
#       Also (4d): an agreed-and-fixed finding on this branch has
#       no valid variant-sweep record (reason=missing-variant-sweep:
#       its sites exist at the tip, its search re-runs clean there), or the
#       record file is unreadable (reason=variant-sweep-unreadable).
#       Also (4c): review-round.sh promote found a still-open
#       (unadjudicated or un-re-raised) finding at an EARLIER round head on
#       this branch — adjudicate it, then re-run. A promote exit other than
#       0/3 (malformed ledger, bad head, missing ledger) also refuses here,
#       fail-closed, as reason=promote-error.
#       Also (4f): a guard or gate diff has no blast-radius row on this
#       branch (reason=missing-blast-radius), or the diff or ledger could not
#       be read (reason=blast-radius-unreadable).
#       Also (4g): a diff adds a code comment and the branch has no usable
#       comments row (reason=missing-comment-review), or the comment counter,
#       the diff or a row could not be read (reason=comment-review-unreadable).
#   15  blocking finding(s) recorded at that SHA — address them, re-run /pr-check
#   16  the marker is unbound (no endpoint/base recorded — a legacy
#       format), the marker-bound endpoint head is unreadable/different, a PR
#       exists but its head is not the certified SHA, or its check-ci gate is
#       not green
#
# GATE INTEGRITY (mirrors merge-on-green.sh): the ledger path, `check-ci.sh`,
# and `gh` are NOT environment-overridable here. ledger-append.sh honors a
# CR_LEDGER override for its WRITES, but this GATE must never read a
# caller-pointed ledger — that would let a contaminated environment forge the
# evidence the clear depends on. The ledger is always the fixed
# `<git-common-dir>/cr-critic-scores.jsonl`; check-ci.sh is the fixed in-repo
# sibling. Tests exercise this by running a COPY of the script tree inside a
# temp git repo (whose git-common-dir IS the temp repo) with a stub `gh` on
# PATH — never via a caller-settable seam.
set -uo pipefail
# A relative-entry copy that is not the anchor's hands off to it.
case "${BASH_SOURCE[0]}" in */*) _ah_d="${BASH_SOURCE[0]%/*}" ;; *) _ah_d=. ;; esac
. "$_ah_d/anchor-handoff.sh" || exit 2
# Parameter expansion, not dirname: a PATH-shadowed dirname must not pick
# what is sourced before the seam guard.
case "${BASH_SOURCE[0]}" in */*) _csg_dir="${BASH_SOURCE[0]%/*}" ;; *) _csg_dir=. ;; esac
# Refuse a chokepoint seam that differs from the session's launch env.
_csg_lib="$_csg_dir/../lib/chokepoint-seam-guard.sh"
# shellcheck source=scripts/lib/chokepoint-seam-guard.sh
# shellcheck disable=SC1091
if ! { [ -r "$_csg_lib" ] && . "$_csg_lib"; }; then
    echo "clear-review-marker.sh: cannot load $_csg_lib - refusing" >&2
    exit 96
fi
chokepoint_seam_guard scripts/cr/clear-review-marker.sh || exit 96
# NOT set -e: this script inspects sub-call exit codes explicitly and must fail
# CLOSED with its own codes, never abort mid-gate.
# Every git call below (ls-remote, ancestry/base checks) resolves
# objects through the store, which honours refs/replace/* by default — a
# `git replace <tip> <fake>` forgery would let this script re-derive its
# clean verdict from the fake's content. Disable replacement so resolution
# always uses the real object.
export GIT_NO_REPLACE_OBJECTS=1
# Grafts (.git/info/grafts or an exported GIT_GRAFT_FILE) rewrite parentage
# the same way; point git at an always-empty file so none is ever read.
export GIT_GRAFT_FILE=/dev/null

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECK_CI="$SCRIPT_DIR/../check-ci.sh"

# Bounds the ls-remote network call below (resolve_marker_remote_head)
# so an unresponsive push endpoint cannot wedge this gate. Not a security fence —
# a missing lib/binary degrades to the same unbounded call as before, it does not
# refuse the clear (mirrors scripts/hooks/check-cr-before-push.sh's own sourcing).
# shellcheck source=../lib/timeout-bin.sh
# shellcheck disable=SC1091
if ! { [ -r "$SCRIPT_DIR/../lib/timeout-bin.sh" ] && . "$SCRIPT_DIR/../lib/timeout-bin.sh"; } 2>/dev/null; then
    _TIMEOUT_BIN=""
fi

branch=""
DRY_RUN=0
pre_push=0
pr_files=()
check_sweeps=""
check_findings=0
check_tip=""
assume_go=0
while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run) DRY_RUN=1; shift ;;
        --pre-push) pre_push=1; shift ;;
        --pr-files)
            [ "$#" -ge 3 ] || { echo 'clear-cr-marker: --pr-files requires title and body files' >&2; exit 10; }
            pr_files=("$2" "$3"); shift 3 ;;
        --check-sweeps)
            if [ $# -lt 2 ] || [ -z "$2" ]; then
                echo "clear-cr-marker: --check-sweeps needs a file" >&2; exit 10
            fi
            check_sweeps="$2"; shift 2 ;;
        --check-findings) check_findings=1; shift ;;
        --assume-go) assume_go=1; shift ;;
        --tip)
            if [ $# -lt 2 ] || [ -z "$2" ]; then
                echo "clear-cr-marker: --tip needs a full commit sha" >&2; exit 10
            fi
            check_tip="$2"; shift 2 ;;
        -h|--help)
            # Anchored to the `set -uo pipefail` line, not a hardcoded count, so
            # a header edit cannot silently truncate this reference.
            sed -n '2,/^set -uo pipefail/p' "${BASH_SOURCE[0]}" | sed '$d' | sed 's/^# \{0,1\}//'
            exit 0 ;;
        -*) echo "clear-cr-marker: unknown option: $1" >&2; exit 10 ;;
        *)
            if [ -n "$branch" ]; then
                echo "clear-cr-marker: only one branch allowed (got '$branch' and '$1')" >&2
                exit 10
            fi
            branch="$1"; shift ;;
    esac
done

family_key=""
if [ "$pre_push" -eq 1 ]; then
    if [ "$DRY_RUN" -eq 1 ] || [ "$check_findings" -eq 1 ] || [ -n "$check_sweeps" ] || [ "$assume_go" -eq 1 ]; then
        echo 'clear-cr-marker: --pre-push cannot be combined with another review mode' >&2
        exit 10
    fi
    if [ "${pr_files[0]+set}" ]; then
        bash "$SCRIPT_DIR/../ci/check-pr-body-local.sh" "${pr_files[@]}" || exit 10
    fi
elif [ "${pr_files[0]+set}" ]; then
    echo 'clear-cr-marker: --pr-files requires --pre-push' >&2; exit 10
elif [ "$check_findings" -eq 1 ]; then
    if [ -z "$check_tip" ] || [ "$DRY_RUN" -eq 1 ] || [ -n "$check_sweeps" ]; then
        echo "clear-cr-marker: --check-findings needs --tip <full commit sha> and cannot be combined with --dry-run or --check-sweeps" >&2
        exit 10
    fi
    case "$check_tip" in
        *[!0-9a-f]*) echo "clear-cr-marker: --tip must be a full lowercase hex commit sha (got '$check_tip')" >&2; exit 10 ;;
    esac
    if [ "${#check_tip}" -ne 40 ] && [ "${#check_tip}" -ne 64 ]; then
        echo "clear-cr-marker: --tip must be a full commit sha (got '$check_tip')" >&2
        exit 10
    fi
elif [ -n "$check_tip" ] || [ "$assume_go" -eq 1 ]; then
    echo "clear-cr-marker: --tip and --assume-go belong to --check-findings" >&2
    exit 10
fi

command -v git >/dev/null 2>&1 || { echo "clear-cr-marker: required tool 'git' not on PATH" >&2; exit 11; }
# `node` (ledger read) and `gh` (PR state) are checked LATER, each immediately
# before the step that needs it — not here.
# Demanding them up-front broke this script's own documented no-op: on a box
# without them, even "no marker → nothing to do" exited 11 instead of 0, and
# that path reads neither the ledger nor any PR state. Only `git` is needed to
# get as far as the marker check.

# Audit to stdout (the transcript) AND, best-effort, an append log. Unlike
# merge-on-green, an unwritable log is NOT a hard refusal: clearing a marker is
# reversible (the next push rewrites it) and gates only `gh pr create`, so the
# transcript record is proportionate. The MERGE is where an unauditable action
# must abort — that gate lives in merge-on-green.sh.
audit() {
    local line ts logf
    # --check-findings is a read: it leaves no audit line, so the merge's log stays the merge's.
    [ "$check_findings" -eq 0 ] || return 0
    ts=$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo '?')
    line="$ts clear-cr-marker $*"
    echo "$line"
    logf=$(git rev-parse --git-common-dir 2>/dev/null || true)
    [ -n "$logf" ] && printf '%s\n' "$line" >>"$logf/clear-cr-marker.log" 2>/dev/null
    return 0
}

judge_go_refused() {
    local why="not captured"
    [ "$check_findings" -eq 0 ] && [ -z "$check_sweeps" ] || return 0
    echo "clear-cr-marker: the judge-GO stand-in for ${tip:0:8} was not taken, the gates run at the tip (review-round.sh judge-go exit $_jg_rc; the clear passes no --open-threads-ok):" >&2
    if [ -n "$_jg_err" ]; then
        LC_ALL=C tr -d '\000-\010\013-\037\177' < "$_jg_err" | awk 1 >&2
        why=$(awk '/^review-round: WARNING/ { next } /^review-round: / { print; exit }' < "$_jg_err" | LC_ALL=C tr -d '[:cntrl:]' | cut -c1-300)
        [ -n "$why" ] || why="unparsed"
    fi
    audit "JUDGE-GO-NOT-TAKEN branch=$branch sha=$tip rc=$_jg_rc reason=$why"
}

# Tell the operator ONCE that a head cleared on the Claude-only floor
# (decision 483: fall back to Claude "and alert"). Fail-open by
# construction: it runs in a subshell, always returns 0, and only ever adds to
# the verdict, so it can never change this gate's exit code or what it clears.
# It reuses the merge-block-alert sender (the bridge reply path, 30 s bound,
# MERGE_BLOCK_ALERT_CMD test seam, test-run-guard) with its own sentinel
# directory, one file per (repo, branch, head), created atomically BEFORE the
# send and removed again if the send fails, so a retry may alert and the
# operator still hears at most once. A failure is written to the clear log.
# The sender seam is deliberately NOT a registered chokepoint seam: it can
# suppress or redirect the alert, never the verdict.
floor_clear_alert() (
    _fca_lib="$SCRIPT_DIR/../lib/merge-block-alert.sh"
    # shellcheck source=/dev/null
    if ! { [ -r "$_fca_lib" ] && . "$_fca_lib"; } 2>/dev/null; then
        audit "FLOOR-ALERT-FAILED branch=$branch sha=$tip reason=alert-lib-missing"
        return 0
    fi
    # swallow-ok: the repo name only labels the alert; it is never a verdict input
    _fca_url=$(git remote get-url origin 2>/dev/null || true)
    _fca_repo=$(printf '%s' "${_fca_url%.git}" | sed 's#.*[:/]\([^/:]*/[^/:]*\)$#\1#')
    [ -n "$_fca_repo" ] || _fca_repo="unknown-repo"
    _fca_dir="$git_dir/himmel-floor-clear-alert"
    _fca_key=$(printf '%s__%s__%s' "$_fca_repo" "$branch" "$tip" | tr -c 'A-Za-z0-9._-' '_')
    mkdir -p "$_fca_dir" 2>/dev/null || { audit "FLOOR-ALERT-FAILED branch=$branch sha=$tip reason=sentinel-dir"; return 0; }
    # Atomic create: the loser of a race, or a repeat at this head, stays silent.
    ( set -o noclobber; : > "$_fca_dir/$_fca_key" ) 2>/dev/null || return 0
    _fca_chat=$(_mba_operator_chat) || _fca_chat=""
    if [ -z "$_fca_chat" ]; then
        rm -f "$_fca_dir/$_fca_key" 2>/dev/null
        audit "FLOOR-ALERT-FAILED branch=$branch sha=$tip reason=no-operator-chat"
        return 0
    fi
    _fca_msg="CLAUDE-ONLY-CLEAR ${_fca_repo} ${pr_num:+PR #$pr_num }branch ${branch} @${tip:0:12}: the review marker cleared on the same-model Claude floor, NOT cross-model review. Exhausted reviewers: ${exhausted_lanes:-none}"
    _fca_rc=0
    _mba_send "$_fca_chat" "$_fca_msg" claude-only-clear || _fca_rc=$?
    if [ "$_fca_rc" != 0 ]; then
        rm -f "$_fca_dir/$_fca_key" 2>/dev/null
        audit "FLOOR-ALERT-FAILED branch=$branch sha=$tip reason=send-rc-$_fca_rc"
    elif [ "${_MBA_REFUSED:-0}" = 1 ]; then
        rm -f "$_fca_dir/$_fca_key" 2>/dev/null
        audit "FLOOR-ALERT-SKIPPED branch=$branch sha=$tip reason=test-guard"
    else
        audit "FLOOR-ALERT sent branch=$branch sha=$tip"
    fi
    return 0
)

git_dir=$(git rev-parse --git-common-dir 2>/dev/null || true)
if [ -z "$git_dir" ]; then
    echo "clear-cr-marker: not a git repository (cannot resolve --git-common-dir) — refusing." >&2
    exit 12
fi

if [ -z "$branch" ]; then
    branch=$(git branch --show-current 2>/dev/null || true)
fi
if [ -z "$branch" ]; then
    echo "clear-cr-marker: cannot resolve the branch (detached HEAD?) — pass one explicitly." >&2
    exit 12
fi

if [ "$check_findings" -eq 1 ]; then
# --check-findings (ready-check.sh, at GO time): judge gates 4 and 4b at <tip> with the
# code below, nothing else. No marker, remote-head, stale-marker, dotenv or PR gate and
# nothing is written. The tip is the caller's PR head. A head this repository does not
# hold cannot be compared with the branch's round head, so a branch that has round state
# refuses it; with none, the ledger is read at the head by name, as the gates below do.
tip="$check_tip"
if ! git cat-file -e "$tip^{commit}" 2>/dev/null && { [ -e "$git_dir/cr-review-rounds/$branch.head" ] || [ -L "$git_dir/cr-review-rounds/$branch.head" ]; }; then
    echo "clear-cr-marker: --check-findings: $tip is not a commit in this repository and $branch has a recorded round head, so the review head cannot be chosen — fetch the head and re-run." >&2
    exit 12
fi
elif [ -n "$check_sweeps" ]; then
# --check-sweeps (write-verdicts.sh sweep, at write time): judge the
# candidate records with gate 4d's own checks and nothing else. No marker,
# remote-head, stale-marker or dotenv gate; nothing is written or cleared. The
# tip is the branch ref, else HEAD. The skipped gates sit in the else arm, closed
# by the fi before the ledger read (not reindented, to keep the diff small).
if [ ! -f "$check_sweeps" ] || [ -L "$check_sweeps" ]; then
    echo "clear-cr-marker: --check-sweeps file is missing or a symlink — refusing." >&2
    exit 10
fi
tip=$(git rev-parse --verify "refs/heads/$branch" 2>/dev/null || git rev-parse --verify HEAD 2>/dev/null || true)
if [ -z "$tip" ]; then
    echo "clear-cr-marker: cannot resolve a tip for --check-sweeps — refusing." >&2
    exit 12
fi
else
marker="$git_dir/cr-pending/$branch"
if [ "$pre_push" -eq 0 ] && [ ! -f "$marker" ]; then
    echo "clear-cr-marker: no pending CR marker for $branch — nothing to do."
    exit 0
fi

# Clearing writes shared per-branch state (the marker, and the
# ledger through review-round.sh promote, which refuses a foreign branch too),
# and a relative run is auto-allowed from any worker's worktree - so only the
# branch checked out in cwd may be cleared. Say so here rather than let the
# promote refusal surface as a broken-ledger exit.
current_branch=$(git branch --show-current 2>/dev/null || true)
if [ "$current_branch" != "$branch" ]; then
    echo "clear-cr-marker: '$branch' is not the branch checked out in this directory ('${current_branch:-detached HEAD}') — run it from that branch's worktree." >&2
    audit "REFUSED reason=foreign-branch branch=$branch current=${current_branch:-detached}"
    exit 12
fi

# The branch's OWN tip, read by its ref.
tip=$(git rev-parse --verify "refs/heads/$branch" 2>/dev/null || true)
if [ -z "$tip" ] || { [ -n "$check_tip" ] && [ "$tip" != "$check_tip" ]; }; then
    echo "clear-cr-marker: cannot resolve the tip of '$branch' — refusing." >&2
    audit "REFUSED reason=no-branch-tip branch=$branch"
    exit 12
fi
# The SHORT form of the tip, for the amend hint below. New ledger writes are
# normalized to the full SHA by ledger-append.sh, but legacy rows may still carry
# the short key that older /pr-check runs wrote. The helper accepts this
# unambiguous abbreviation and normalizes it for new full-key rows, while still
# letting old short-key rows be amended through their recorded spelling.
tip_short=$(git rev-parse --short "$tip" 2>/dev/null || true)

# Marker format (check-cr-before-push.sh — see its identity-contract header):
# "<iso-ts> | <full-sha> | <lane> | <remote> | <remote-ref> | <endpoint> | <base-sha>".
# <endpoint> is the credential-scrubbed URL git actually pushed to; clearance
# resolves the remote head via IT, never via the alias in field 4 — the alias
# is mutable (remote.<name>.url / pushurl can be repointed after the push, and
# this repo's lane tooling does exactly that as a quarantine mechanism).
# <base-sha> is the immutable diff base the lane classification used.
# The WHOLE certificate, kept verbatim: the unlink at the bottom claims the
# marker by rename and then deletes it only if these exact bytes are what it
# claimed. The parsed fields below drive the specific
# refusal reasons; this string is what makes the deletion provably the marker
# this run certified.
if [ -f "$marker" ]; then
marker_content=$(cat "$marker" 2>/dev/null || true)
marker_sha=$(awk -F' [|] ' '{gsub(/^[ \t]+|[ \t]+$/,"",$2); print $2; exit}' "$marker" 2>/dev/null)
marker_lane=$(awk -F' [|] ' '{gsub(/^[ \t]+|[ \t]+$/,"",$3); print $3; exit}' "$marker" 2>/dev/null)
marker_remote=$(awk -F' [|] ' '{gsub(/^[ \t]+|[ \t]+$/,"",$4); print $4; exit}' "$marker" 2>/dev/null)
marker_remote_ref=$(awk -F' [|] ' '{gsub(/^[ \t]+|[ \t]+$/,"",$5); print $5; exit}' "$marker" 2>/dev/null)
marker_endpoint=$(awk -F' [|] ' '{gsub(/^[ \t]+|[ \t]+$/,"",$6); print $6; exit}' "$marker" 2>/dev/null)
marker_base=$(awk -F' [|] ' '{gsub(/^[ \t]+|[ \t]+$/,"",$7); print $7; exit}' "$marker" 2>/dev/null)
if [ -z "$marker_sha" ]; then
    echo "clear-cr-marker: cannot read the certified SHA from $marker — refusing." >&2
    audit "REFUSED reason=unreadable-marker branch=$branch"
    exit 12
fi
else
    marker_content="" marker_sha="" marker_lane="" marker_remote="" marker_remote_ref="" marker_endpoint="" marker_base=""
fi
if [ "$pre_push" -eq 0 ] && { [ -z "$marker_remote" ] || [ "$marker_remote_ref" != "refs/heads/$branch" ]; }; then
    echo "clear-cr-marker: before pushing a reviewed local tip, run clear-review-marker.sh --pre-push." >&2
    echo "clear-cr-marker: marker has no valid pushed remote binding for '$branch' — refusing. Push the branch again to remint the marker before clearing it. KNOWN TRAP: if the branch is already up-to-date on the remote, an ordinary 'git push' reports nothing to push and reproduces this SAME unbound marker (check-cr-before-push.sh now reminds from the upstream tracking ref when it can — an updated hook install may already fix this). If a re-push does not clear it, force a real ref update instead — every commit needs a ticket ID, so use the branch's OWN ticket: 'git commit --allow-empty -m \"chore: [TICKET-ID] remint CR marker\" && git push', then re-run /pr-check." >&2
    audit "REFUSED reason=unbound-marker-remote branch=$branch marker_remote=${marker_remote:-none} marker_ref=${marker_remote_ref:-none}"
    exit 16
fi
if [ "$pre_push" -eq 0 ] && { [ -z "$marker_endpoint" ] || [ -z "$marker_base" ]; }; then
    echo "clear-cr-marker: marker for '$branch' predates the endpoint+base binding (no pushed endpoint URL / diff-base SHA recorded) — refusing. Push the branch again to remint the marker before clearing it. KNOWN TRAP: if the branch is already up-to-date on the remote, an ordinary 'git push' reports nothing to push and reproduces this SAME unbound marker (check-cr-before-push.sh now reminds from the upstream tracking ref when it can — an updated hook install may already fix this). If a re-push does not clear it, force a real ref update instead — every commit needs a ticket ID, so use the branch's OWN ticket: 'git commit --allow-empty -m \"chore: [TICKET-ID] remint CR marker\" && git push', then re-run /pr-check." >&2
    audit "REFUSED reason=unbound-marker-endpoint branch=$branch marker_endpoint=${marker_endpoint:-none} marker_base=${marker_base:-none}"
    exit 16
fi

resolve_marker_remote_head() {
    local lookup rc=0 remote_head remote_ref extra lsr_timeout
    # Bound the network call so an unresponsive endpoint cannot
    # wedge this gate. A timeout (rc 124 from GNU `timeout`) is reported via a
    # DISTINCT return (2) from every other lookup failure (1) so callers can
    # give a specific "the remote timed out" reason rather than folding it
    # into the generic "unreadable" refusal (assert the reason).
    case "${CR_CLEAR_LSREMOTE_TIMEOUT_SECONDS:-}" in
        ''|0|*[!0-9]*) lsr_timeout=20 ;;
        *) lsr_timeout="$CR_CLEAR_LSREMOTE_TIMEOUT_SECONDS" ;;
    esac
    # The ENDPOINT, never the alias: `git ls-remote <alias>` resolves through
    # current fetch config, which can name a different repository than the one
    # the push actually targeted (pushurl, or set-url after the push).
    # `--` before the positionals: marker_endpoint is read back off
    # the on-disk marker file, untrusted input this hook does not fully control —
    # without the separator a value crafted to start with `-` would be parsed as
    # an ls-remote OPTION instead of the repository argument.
    # shellcheck disable=SC2086  # intentional word-split: absent -> no extra token
    if [ "$pre_push" -eq 1 ]; then
        ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 5 "$lsr_timeout"} git ls-remote --exit-code --heads -- "$unpublished_endpoint" "refs/heads/$branch" >/dev/null 2>&1 || rc=$?
        [ "$rc" -eq 2 ] || return 1
        git rev-parse --verify "refs/heads/$branch"
        return
    fi
    lookup=$(${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 5 "$lsr_timeout"} git ls-remote --heads -- "$marker_endpoint" "$marker_remote_ref" 2>/dev/null) || rc=$?
    if [ "$rc" -eq 124 ]; then
        return 2
    fi
    if [ "$rc" -ne 0 ] || [ -z "$lookup" ]; then
        return 1
    fi
    case "$lookup" in *$'\n'*) return 1 ;; esac
    IFS=$'\t' read -r remote_head remote_ref extra <<< "$lookup"
    if [ -z "$remote_head" ] || [ "$remote_ref" != "$marker_remote_ref" ] || [ -n "$extra" ]; then
        return 1
    fi
    case "$remote_head" in *[!0-9a-f]*) return 1 ;; esac
    printf '%s\n' "$remote_head"
}

if [ "$pre_push" -eq 1 ]; then
    if ! { [ -r "$SCRIPT_DIR/../lib/review-default-base.sh" ] && . "$SCRIPT_DIR/../lib/review-default-base.sh"; }; then
        echo "clear-cr-marker: default-base helper missing at $SCRIPT_DIR/../lib/review-default-base.sh — refusing." >&2
        exit 11
    fi
    if ! local_base_ref=$(cr_default_base_ref) || ! local_base=$(git rev-parse --verify "$local_base_ref^{commit}" 2>/dev/null); then
        echo 'clear-cr-marker: cannot resolve the local origin default branch' >&2; exit 12
    fi
    pending_lane=$marker_lane pending_base=$marker_base
    local_check_only=1
    if [ -n "$marker_content" ] && [ -z "$check_tip$marker_remote$marker_remote_ref$marker_endpoint" ] &&
       [ "$(git remote)" = origin ] &&
       unpublished_endpoint=$(git remote get-url --push --all origin) && [ -n "$unpublished_endpoint" ] &&
       [[ "$unpublished_endpoint" != *$'\n'* ]] && [ "$(git remote get-url --all origin)" = "$unpublished_endpoint" ] &&
       remote_head=$(resolve_marker_remote_head) && [ "$remote_head" = "$tip" ]; then
        local_check_only=0
    fi
    marker_lane=full marker_base=$local_base stale_marker=0
    review_marker_ts=$(date -u +%Y-%m-%dT%H:%M:%SZ)
else
review_marker_ts=$(awk -F' [|] ' '{print $1; exit}' "$marker")
remote_head=$(resolve_marker_remote_head); rmh_rc=$?
if [ "$rmh_rc" -eq 2 ]; then
    echo "clear-cr-marker: timed out resolving the actual head of push endpoint '$marker_endpoint' ('$marker_remote') '$marker_remote_ref' — refusing. An unresponsive remote must not certify PR code; retry once it answers." >&2
    audit "REFUSED reason=remote-head-timeout branch=$branch remote=$marker_remote endpoint=$marker_endpoint remote_ref=$marker_remote_ref"
    exit 16
elif [ "$rmh_rc" -ne 0 ]; then
    echo "clear-cr-marker: cannot resolve the actual head of push endpoint '$marker_endpoint' ('$marker_remote') '$marker_remote_ref' — refusing. An unreadable remote must not certify PR code." >&2
    audit "REFUSED reason=remote-head-unreadable branch=$branch remote=$marker_remote endpoint=$marker_endpoint remote_ref=$marker_remote_ref"
    exit 16
fi
if [ "$remote_head" != "$tip" ]; then
    echo "clear-cr-marker: push endpoint '$marker_endpoint' ('$marker_remote') '$marker_remote_ref' is at ${remote_head:0:8}, but the ledger-certified local tip is ${tip:0:8} — refusing. Push this tip successfully, then re-run /pr-check." >&2
    audit "REFUSED reason=remote-head-mismatch branch=$branch remote=$marker_remote endpoint=$marker_endpoint remote_ref=$marker_remote_ref remote_head=$remote_head tip=$tip marker_sha=$marker_sha"
    exit 16
fi

# 2. A fresh marker is the normal certificate. A stale marker is not itself
# sufficient, but the ledger gates below inspect the branch tip directly and are
# stronger evidence that /pr-check covered the code currently proposed.
stale_marker=0
if [ "$marker_sha" != "$tip" ]; then
    stale_marker=1
    echo "clear-cr-marker: WARNING: marker certifies ${marker_sha:0:8} but '$branch' is now at ${tip:0:8}. The marker is stale; full/legacy lanes now depend entirely on clean ledger evidence at the current tip, while a docs-audit lane must be reminted. /pr-check records ledger evidence at this HEAD; it does not remint the marker." >&2
    audit "WARNING reason=stale-marker-ledger-fallback branch=$branch marker_sha=$marker_sha tip=$tip"

    # The marker lane selected which review /pr-check ran BEFORE this gate. A
    # docs-audit lane from the old SHA cannot certify the new tip: code may have
    # been added since that marker was written, and avail ledger rows do not bind
    # the lane. Refuse until the current branch is pushed again, which remints the
    # marker SHA and reclassifies the lane from the current diff. Conservatively
    # refusing every stale docs marker is smaller and safer than duplicating the
    # hook's diff classifier here.
    if [ "$marker_lane" = "docs-audit" ]; then
        echo "clear-cr-marker: stale docs-audit marker cannot certify the current tip — refusing. Push '$branch' again to remint the marker and recompute its lane, then re-run /pr-check (code changes will take the full lane)." >&2
        audit "REFUSED reason=stale-docs-lane-untrusted branch=$branch marker_sha=$marker_sha tip=$tip"
        exit 14
    fi
fi

fi

# Resolve the opt-in cross-model floor flag. Default unset => the
# Claude self-review floor alone is a sufficient responder
# (adopter-portable behaviour). When truthy (himmel's own .env), gate 3b below
# additionally requires a NON-claude responder. Loaded from the primary
# checkout's .env (process env wins) so the gate honours it even invoked
# directly or from a worktree — mirrors how /pr-check bridges CR_PROFILE. This
# flag can only make the gate STRICTER (fail-closed), so reading it from the
# trusted local .env never weakens the gate; the GATE INTEGRITY seams (ledger,
# check-ci, gh) stay non-overridable.
# Both flags are gate policy: load_policy reads them from ~/.himmel/config.json
# .policy (legacy .env fallback, with a deprecation notice) and IGNORES the
# process env, so `CR_FLOOR_FALLBACK=claude-only bash clear-review-marker.sh` cannot
# loosen gate 3b. Layer table: docs/internals/config-layers.md.
if [ -f "$SCRIPT_DIR/../lib/load-dotenv.sh" ]; then
    # shellcheck disable=SC1091
    . "$SCRIPT_DIR/../lib/load-dotenv.sh"
    # FAIL CLOSED if the opt-in flag cannot be loaded (coderabbit App, Major).
    # load_dotenv returns 0 on a missing/unresolvable .env (load-dotenv.sh:58,60),
    # so an adopter with no .env never trips this. A NON-zero return means .env
    # EXISTS but could not be READ (permission/race) — ignoring it would let a
    # genuine read failure silently fall through to require_cross_model=0 and
    # clear the marker WITHOUT the configured cross-model evidence (a fail-OPEN in
    # the wrong direction for a security-relevant opt-in). Refuse instead.
    # FR6 — PIN the .env root to himmel, do not let cwd pick it.
    # `_load_dotenv_root()` resolves with a bare `git rev-parse --git-common-dir`
    # (process cwd, no -C). That was correct only by accident, because cwd was
    # always inside himmel. This gate now runs with cwd = a FOREIGN repo (a
    # bare /pr-check run from a session whose cwd IS an adopter clone with the
    # gate installed, or that clone's own pre-push hook firing directly), and
    # without the pin it would read the ADOPTER's .env for HIMMEL's policy — silently
    # dropping a `CR_REQUIRE_CROSS_MODEL=true` the operator set to harden exactly
    # these reviews. A fail-OPEN on a deliberately tightened gate.
    # `_load_dotenv_primary_for` (not a bare `--root "$SCRIPT_DIR/../.."`):
    # `--root <dir>` is a SILENT no-op when <dir>/.env is missing, and the
    # gitignored .env lives only in the primary checkout — never in a linked
    # worktree, where all feature work happens. Byte-identical to the idiom at
    # critic-panel.sh:863 for this same variable.
    # A lib without load_policy (a pre-split load-dotenv.sh) cannot honour the
    # env-ignoring contract: refuse rather than read the flags from the env.
    if ! declare -F load_policy >/dev/null 2>&1 \
        || ! load_policy --root "$(_load_dotenv_primary_for "$SCRIPT_DIR/../..")" CR_REQUIRE_CROSS_MODEL CR_FLOOR_FALLBACK; then
        echo "clear-cr-marker: could not load CR_REQUIRE_CROSS_MODEL/CR_FLOOR_FALLBACK from ~/.himmel/config.json or .env (read failure) — refusing (cannot certify the configured cross-model policy)." >&2
        audit "REFUSED reason=dotenv-unreadable branch=$branch sha=$tip"
        exit 14
    fi
    if ! family_key=$(load_policy --root "$(_load_dotenv_primary_for "$SCRIPT_DIR/../..")" CR_IMPL_FAMILY_SINCE 2>/dev/null &&
            if [ "${CR_IMPL_FAMILY_SINCE+set}" = set ]; then printf '%s.' "$CR_IMPL_FAMILY_SINCE"; fi); then
        echo "clear-cr-marker: could not load CR_IMPL_FAMILY_SINCE — refusing." >&2
        audit "REFUSED reason=dotenv-unreadable branch=$branch sha=$tip"
        exit 14
    fi
fi
# Truthy check, case-INSENSITIVE + whitespace-TRIMMED (1/true/on/yes). Lowercase
# then strip leading/trailing whitespace so any casing works, the accept-list
# can't drift (a hand-listed set of mixed-case variants omitted ON/True), and a
# padded ' true ' from .env cannot silently disable an intended opt-in.
case "$(printf '%s' "${CR_REQUIRE_CROSS_MODEL:-}" | tr '[:upper:]' '[:lower:]' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')" in
    1|true|on|yes) require_cross_model=1 ;;
    *) require_cross_model=0 ;;
esac

# CR_FLOOR_FALLBACK opt-in. Default unset => no fallback (today's
# fail-safe: gate 3b below refuses outright on cross-model absence). The only
# recognised value is "claude-only" (same trim+lowercase normalisation as
# CR_REQUIRE_CROSS_MODEL above); anything else — unset, a typo — leaves the
# fallback OFF, never silently on. This knob can only make gate 3b ACCEPT a
# case it would otherwise refuse, so it is read from the same trusted-.env
# bridge as CR_REQUIRE_CROSS_MODEL, never an env override at the GATE INTEGRITY
# seams (ledger, check-ci, gh).
cr_floor_fallback=$(printf '%s' "${CR_FLOOR_FALLBACK:-}" | tr '[:upper:]' '[:lower:]' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
fi

# 3+4. Ledger evidence at the certified SHA. Current writers normalize ledger
# heads to full SHAs, but old rows may still carry the short sha /pr-check used
# to pass. Both forms must resolve — but an abbreviation is matched by RESOLVING
# it through git and requiring the full object to BE the tip, never by string
# prefix (see atHead below; the prefix step there is a pre-filter
# that only SKIPS heads git could never resolve to the tip, never an accept). FIXED path — no CR_LEDGER seam (see GATE INTEGRITY
# above).
command -v node >/dev/null 2>&1 || {
    echo "clear-cr-marker: required tool 'node' not on PATH (cannot read the CR ledger) — refusing." >&2
    audit "REFUSED reason=no-node branch=$branch sha=$tip"
    exit 11
}
ledger="$git_dir/cr-critic-scores.jsonl"
family_default=""
if [ -n "$family_key" ]; then
    family_default=$(BASH_ENV='' bash -c '. "$1" && default_branch "$2"' _ "$SCRIPT_DIR/../guardrails/lib.sh" "$PWD") || family_default=""
fi
# A pre-PR commit after the last allowed review round has no round
# of its own to buy (a judge NO-GO binds only to an open PR, and gh pr create
# waits on this marker), so it deadlocked. When the tip has no review row
# and is a trivial descendant of the head the last counted round ran on, in
# --tests-only mode (every changed path is a test path; the comment-only branch
# of the tip check is NOT used here, because this clears with no critic review of the
# delta and a comment-prefixed line in a non-test script still executes), every
# ledger gate below is evaluated at that reviewed head instead. A tip a panel ran
# on is judged on its own rows, and any other unreviewed delta keeps the
# no-responders refusal.
_merge_only_kinds='delegation|preflight|blast|comments'
review_head="$tip"
carry_merge_forward=0
carry_row_written=0
# Set only by the judge-go branch below: a `fixed` crit|imp at the reviewed head
# is the delta the signed GO at the tip rules on, so gate 4 does not block on it.
jg_fixed_ok=0
_rr_head_file="$git_dir/cr-review-rounds/$branch.head"
if [ "$pre_push" -eq 0 ] && [ -f "$_rr_head_file" ] && [ ! -L "$_rr_head_file" ]; then
    _rr_head=$(sed -n '1p' "$_rr_head_file" 2>/dev/null || true)
    case "$_rr_head" in
        *[!0-9a-f]*|'') _rr_head="" ;;
    esac
    if { [ "${#_rr_head}" -eq 40 ] || [ "${#_rr_head}" -eq 64 ]; } && [ "$_rr_head" != "$tip" ] \
        && git cat-file -e "$_rr_head^{commit}" 2>/dev/null \
        && ! grep -qE "\"(target_)?head\"[[:space:]]*:[[:space:]]*\"${tip:0:7}" <(grep -vE "\"kind\":\"(evidence|impacted|round-scope|security-audit|judge-go|$_merge_only_kinds)\"|\"kind\":\"amend\".*\"set\":\{\"disposition\":\"[^\"]*\"\}|\"kind\":\"avail\".*\"detail\":\"trivial-descendant of reviewed head [0-9a-f]+ \\(carried by clear-cr-marker\\)\"" "$ledger" 2>/dev/null) 2>/dev/null; then
        if ! grep -qE "\"(target_)?head\"[[:space:]]*:[[:space:]]*\"${tip:0:7}" <(grep -E "\"kind\":\"($_merge_only_kinds)\"" "$ledger" 2>/dev/null) 2>/dev/null \
            && bash "$SCRIPT_DIR/review-round.sh" trivial-descendant --tests-only "$_rr_head" "$tip" >/dev/null 2>&1; then
            review_head="$_rr_head"
            echo "clear-cr-marker: ${tip:0:8} has no review round of its own and only changes test paths since the reviewed head ${review_head:0:8} - gating on the reviewed head." >&2
            audit "TRIVIAL-DESCENDANT branch=$branch sha=$tip reviewed_head=$review_head"
        elif [ -n "${marker_base:-}" ] && bash "$SCRIPT_DIR/review-round.sh" clean-merge-forward "$marker_base" "$_rr_head" "$tip" >/dev/null 2>&1; then
            review_head="$_rr_head"
            carry_merge_forward=1
            echo "clear-cr-marker: ${tip:0:8} has no review round of its own and only merges ${marker_base:0:8} cleanly into the reviewed head ${review_head:0:8} - gating on the reviewed head." >&2
            audit "TRIVIAL-DESCENDANT branch=$branch sha=$tip reviewed_head=$review_head via=clean-merge-forward"
        fi
    fi
    # A signed judge GO at the tip stands in for the panel on a post-cap delta
    # review-round.sh judge-go re-verifies the record, the cap and
    # the descent, so the gates below run at the head a critic did review.
    # --assume-go (--check-findings only) counts the lookup as accepted: the chief's GO is not written yet.
    _jg_rc=1
    _jg_hit=""
    if [ "$review_head" = "$tip" ] && [ "${#_rr_head}" -ge 40 ] && [ "$_rr_head" != "$tip" ] \
        && git cat-file -e "$_rr_head^{commit}" 2>/dev/null; then
        if [ "$assume_go" -eq 1 ]; then
            _jg_hit="assumed-go"
            _jg_rc=0
        else
            if ! _jg_err=$(mktemp -t clear-cr-marker-jg.XXXXXX 2>/dev/null); then _jg_err=""; fi
            _jg_rc=0
            _jg_hit=$(bash "$SCRIPT_DIR/review-round.sh" judge-go --branch "$branch" --head "$tip" 2>"${_jg_err:-/dev/null}") || _jg_rc=$?
            [ "$_jg_rc" -eq 0 ] || judge_go_refused
            [ -z "$_jg_err" ] || rm -f -- "$_jg_err"
        fi
    fi
    if [ "$_jg_rc" -eq 0 ]; then
        review_head="$_rr_head"
        jg_fixed_ok=1
        echo "clear-cr-marker: ${tip:0:8} has no review round of its own but a signed judge GO ($_jg_hit) rules on it - gating on the reviewed head ${review_head:0:8}." >&2
        audit "JUDGE-GO branch=$branch sha=$tip reviewed_head=$review_head source=judge:$_jg_hit"
    fi
fi
# Is the configured critic panel EMPTY? Read from the FIXED
# sibling critics.json (no env seam, same as the ledger). Only a readable file
# whose .panel is an empty array counts; missing/unreadable => 0 (not empty),
# so an unknown roster never turns silence into an unlock.
panel_empty=$(CRITICS="$SCRIPT_DIR/critics.json" node -e '
  try { const p = JSON.parse(require("fs").readFileSync(process.env.CRITICS, "utf8")).panel;
        console.log(String(Array.isArray(p) && p.length === 0 ? 1 : 0)); } catch (_) { console.log("0"); }' 2>/dev/null)
# Gate 3c input: the implementer family recorded for this branch
# (<git-common-dir>/cr-impl-family/<branch>, written by set-impl-family.sh).
# No record = gate off. A record that cannot be read or is empty fails CLOSED.
impl_family=""
if [ -e "$git_dir/cr-impl-family/$branch" ] || [ -L "$git_dir/cr-impl-family/$branch" ]; then
    impl_family=$(tr -d '[:space:]' < "$git_dir/cr-impl-family/$branch" 2>/dev/null | tr '[:upper:]' '[:lower:]') # swallow-ok: an unreadable record leaves it empty and the next test refuses (fail-closed)
    if [ -z "$impl_family" ]; then
        echo "clear-cr-marker: cr-impl-family record for $branch is empty or unreadable — refusing (cannot tell which family implemented it)." >&2
        audit "REFUSED reason=impl-family-unreadable branch=$branch sha=$tip"
        exit 14
    fi
fi
# shellcheck disable=SC2016  # $-refs below are JS inside a single-quoted node script, not shell
verdict=$(JG_FIXED_OK="$jg_fixed_ok" IMPL_FAMILY="$impl_family" LEDGER="$ledger" AMEND_AUTH="$SCRIPT_DIR/ledger-amend-auth.js" SWEEPS="${check_sweeps:-$git_dir/cr-class-sweeps/$branch}" FULL_SHA="$review_head" TIP_SHA="$tip" PANEL_EMPTY="${panel_empty:-0}" BRANCH="$branch" \
    FAMILY_KEY="$family_key" FAMILY_DEFAULT="$family_default" FAMILY_DIR="$SCRIPT_DIR" FAMILY_RECORD="$git_dir/cr-impl-family/$branch" node -e '
  const fs = require("fs"), e = process.env;
  const lines = fs.existsSync(e.LEDGER)
      ? fs.readFileSync(e.LEDGER, "utf8").split("\n").filter(Boolean) : [];
  const cp = require("child_process");
  let familyOwner, familyMode = "legacy", familyError = "", authorSet, slot = [];
  if (e.FAMILY_KEY) {
      try {
          familyOwner = require(e.FAMILY_DIR + "/../lib/model-family.cjs");
          const rows = lines.map(line => { try { return JSON.parse(line); } catch { return null; } });
          const cut = familyOwner.mode({ key: e.FAMILY_KEY.slice(0, -1), defaultBranch: e.FAMILY_DEFAULT,
              tip: e.TIP_SHA, branch: e.BRANCH, rows });
          familyMode = cut.mode;
          familyError = cut.reason;
          if (familyMode === "family") {
              authorSet = familyOwner.authors(rows, e.BRANCH, e.FAMILY_RECORD);
              if (!authorSet.ready) {
                  if (authorSet.unverified) familyError = "impl-family-unverified";
                  else if (authorSet.unknown.length) familyError = "impl-family-unknown source=" + authorSet.unknown[0];
                  else familyError = "no-impl-family";
              } else {
                  const env = { ...e };
                  for (const name of ["CRITICS_JSON", "CRITICS_BASE_JSON", "CRITICS_LOCAL_JSON", "HIMMELCTL_CACHE_DIR", "BASH_ENV"])
                      delete env[name];
                  slot = cp.execFileSync("bash", ["-c", ". \"$1/../lib/critics-config.sh\" && critics_config_slot \"$1\"",
                      "critics-config", e.FAMILY_DIR], { env, encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] })
                      .split("\n").filter(Boolean).map(line => line.split("\t")[0]);
              }
          }
      } catch {
          familyError = "family-module";
      }
  }
  const familyAnswers = new Map();
  // A ledger head is EVIDENCE — it must name the certified commit, not merely
  // look like it. Prefix equality (the shipped form) accepted any record whose
  // head shared the tip first 7 chars, so a record for a DIFFERENT commit with a
  // colliding abbreviation satisfied gates 3/4. Legacy ledger rows may still
  // carry short heads, so short-SHA support must survive: RESOLVE, then compare. An
  // unresolvable OR ambiguous abbreviation resolves to null and matches nothing
  // — an unknown head is not this head.
  const HEX = "0123456789abcdef";
  // 7-64 hex chars: a SHA-1 repo full head is 40 hex, a
  // SHA-256 repo full head is 64. ledger-append.sh --set head= shape check
  // is deliberately kept equal to this ceiling (see its own comment).
  const isHex = (s) => s.length >= 7 && s.length <= 64 &&
      s.split("").every((c) => HEX.indexOf(c) >= 0);
  const cache = new Map();
  const resolve = (h) => {
      if (!cache.has(h)) {
          let full = null;
          try {
              // No --git-dir: cwd is inside the repo (every other git call here
              // relies on that too). --quiet turns an unknown OR ambiguous rev
              // into a silent non-zero, which the catch maps to null.
              full = cp.execFileSync("git",
                  ["rev-parse", "--verify", "--quiet", h + "^{commit}"],
                  { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }).trim();
          } catch { full = null; }
          cache.set(h, full || null);
      }
      return cache.get(h);
  };
  const atHead = (o) => {
      const h = String(o.head || "");
      // The length floor also guards a truncated/garbage head from resolving.
      if (!isHex(h)) return false;
      if (e.FULL_SHA === h) return true;
      // PREFIX PRE-FILTER. git resolves an abbreviation by object
      // -name prefix, so resolve(h) can only return FULL_SHA when h is a prefix
      // of it. A head that is not a prefix therefore cannot be at this head, and
      // needs no git call. This is a pure PERFORMANCE guard - it never changes a
      // verdict: the resolve-then-compare semantics still decide
      // every head that survives it, so an AMBIGUOUS prefix still resolves to
      // null and still matches nothing. Load-bearing because the ledger is
      // append-only and global: ~16k rows / ~3.7k unique historical heads, each
      // costing a ~100-300ms git spawn on Windows, made every gate run take
      // 8-12 MINUTES. After the filter at most one head per length (7..64) can
      // reach resolve(), so the spawn count is bounded by the sha-length range
      // - not by ledger size - and a full pass is seconds.
      if (!e.FULL_SHA.startsWith(h)) return false;
      return resolve(h) === e.FULL_SHA;
  };
  // A malformed record is a REFUSAL, not a skip (coderabbit). Silently
  // skipping unparseable lines fails OPEN: if a blocking finding is truncated
  // or corrupted while an avail-ok line stays readable, the gate would clear
  // the marker without ever evaluating that finding. An unreadable ledger is
  // an unknown verdict, and unknown must never mean clean.
  let responders = 0, nonClaudeResponders = 0, otherFamilyResponders = 0, blocking = [], malformed = 0, deferred = [], fixedUnderGo = [], applied = [];
  // CR_FLOOR_FALLBACK=claude-only eligibility tracking. claudeOk
  // is a PRESENT-model check, mirroring the nonClaudeResponders normalisation
  // just below (trim+lowercase, model must actually equal "claude") - it is
  // monotonic ("Claude was ever ok at this head"), cleared only by a later
  // record-failed row for that model, which also subtracts that model from
  // responders/nonClaudeResponders, elsewhere in this same pass. availByModel holds the LAST avail row
  // seen per non-claude model, ANY status - not just ok - so an exhausted
  // (unavailable) lane is visible even when it never recovered. Plain
  // last-write-wins (each line just overwrites the Map entry, in file order)
  // is correct here because ledger-append.sh itself now appends a fresh row
  // on EVERY effective change at a (head, model) - an unavailable to ok
  // recovery, AND a same-status RECLASSIFICATION whose
  // reason/detail differs (e.g. unavailable reason=quota degrading to
  // reason=config) - so the last line in the ledger really is the last thing
  // that happened, never a stale reason an identical-status dedup left behind.
  // A future "claude-*" model slug (e.g. a distinct sub-agent identity) is NOT
  // exempted by this exact-string check and would count as non-claude for
  // both nonClaudeResponders and exhaustion tracking - deliberate: only the
  // literal "claude" string is ever the self-review floor.
  // The ONE exception is "claude-floor", the context-free floor
  // reviewer (claude-floor-review.sh). It is the Claude model family, so it is
  // never cross-model evidence and never an exhaustion-tracked lane; floorOk
  // (not claudeOk) is what unlocks CR_FLOOR_FALLBACK - a session-written
  // "claude" self-review row no longer does.
  let claudeOk = false, floorOk = false, certifyRefused = false;
  const availByModel = new Map();
  const okTally = new Map();
  // ANY finding at this head with no EFFECTIVE verdict (null,
  // undefined or empty string, after amends are applied) — not just
  // crit|imp. Gate 4 below only ever blocks on crit|imp, so a sug-severity
  // finding could be left with verdict:"" forever and still clear; this
  // bucket catches that (and, in principle, any crit|imp with no verdict
  // too, though gate 4 already refuses those before this is ever read).
  let unadjudicated = [];
  // Coalesced by (finding_id, artifact, perspective) — NOT pushed per raw row.
  // A legacy ledger can carry more than one raw `finding` row for the same
  // logical finding (pre-dedup-guard duplicates); every row here has already
  // passed atHead, so the LAST one written is the current state. Evaluating
  // rows independently let an old empty-
  // verdict row keep blocking after a newer row recorded the decision.
  const unadjByKey = new Map();
  const sweptByKey = new Map();
  // Carry each blocking finding FILE alongside the id so the shell
  // can check the row against the head it is blocking. Kept as a separate key
  // rather than folded into the blocking string, which callers/tests match on.
  // Objects, not a delimited string: a pathname may contain any byte except
  // NUL, so no in-band text delimiter is safe.
  let blockingFiles = [];
  // AMENDS. The ledger is append-only, so a correction arrives as
  // a supersede record rather than an edited line. Collect them FIRST, keyed by
  // each finding by its ORIGINAL (head, finding_id, artifact, perspective), and
  // apply them before any finding is judged. NOTE: no apostrophes, backticks or
  // dollar-braces anywhere in this node block — it is single-quoted for the
  // shell, so an apostrophe ends the quote and every line after it becomes
  // shell syntax. Without this pass the ledger could
  // record a correction that the gate never sees - which is the same
  // caller-thinks-it-worked failure the amend verb exists to end.
  // Later amends win per key; a set.head then re-keys the finding, so atHead
  // below evaluates it against the head it was actually raised at.
  //
  // SEP is U+001F (unit separator), built with String.fromCharCode so no raw
  // control byte ever sits in this file. A PRINTABLE delimiter is the real
  // hazard: it can occur inside a field, so two
  // different tuples could flatten to one key and an amend could land on the
  // wrong finding. U+001F cannot appear in a sha, slug, artifact or perspective.
  // The amend key gains branch, matching ledger-append.sh and
  // handover-bridge.sh byte-for-byte. Two branches can legitimately sit at
  // the same head, and finding ids are minted in per-producer
  // stream order (not globally unique), so an amend recorded while judging
  // one branch must never leak into this gates judgment of another. A
  // legacy amend row with an empty branch (written before branches were
  // stamped) still applies to ANY branch - looked up through the same ""
  // bucket every branch checks, merged under whatever branch-specific amend
  // exists (branch-specific merges LAST and wins field conflicts, since
  // every branch-specific amend post-dates the legacy ones).
  const SEP = String.fromCharCode(31);
  const amendsByKey = new Map();
  // Past the cutover only a signed lowering amend counts (ledger-amend-auth.js).
  for (const l of require(e.AMEND_AUTH).filterLines(lines)) {
      let a;
      try { a = JSON.parse(l); } catch { continue; }   // counted below in the main pass
      if (a.kind !== "amend" || !a.set || typeof a.set !== "object") continue;
      const k = [a.branch || "", a.target_head, a.finding_id, a.artifact || "diff", a.perspective || "off"].join(SEP);
      amendsByKey.set(k, Object.assign({}, amendsByKey.get(k) || {}, a.set));
  }
  // Keyed on the branch stamped on the FINDING ROW itself, not
  // the branch this gate run is judging (e.BRANCH). A finding raised on
  // feat/x is amended by an escalation recorded FOR feat/x - that amend must
  // apply while judging feat/x even when e.BRANCH happens to be something
  // else (e.g. a chief-side re-check run against a different checkout).
  // The legacy "" bucket is still checked unconditionally as the back-compat
  // fallback.
  const amendSetFor = (branch, head, id, artifact, perspective) => {
      const legacy = amendsByKey.get(["", head, id, artifact, perspective].join(SEP));
      const scoped = amendsByKey.get([branch || "", head, id, artifact, perspective].join(SEP));
      return (legacy || scoped) ? Object.assign({}, legacy || {}, scoped || {}) : null;
  };
  for (const l of lines) {
      let o;
      try { o = JSON.parse(l); } catch { malformed++; continue; }
      if (o.kind === "amend") continue;   // metadata, not a verdict record
      let amendSet = null;
      const origHead = o.head;
      if (o.kind === "finding") {
          amendSet = amendSetFor(o.branch || "", o.head, o.finding_id, o.artifact || "diff", o.perspective || "off");
          if (amendSet) o = Object.assign({}, o, amendSet);
      }
      if (amendSet && (atHead(o) || atHead({ head: origHead }))) {
          // Reported once EITHER the (possibly re-keyed)
          // effective row or the ORIGINAL row it was re-keyed FROM sits at
          // the head being judged - an amend that moves a finding OFF the
          // judged head still caused this gate run to clear and must be
          // auditable, not only one that moves a finding ONTO it. Reporting
          // this before the gate-4 atHead check below (the prior shape named
          // every amend the ledger has ever recorded for this finding id
          // across its whole history) would over-report; gating on ONLY the
          // effective head (the shape before this fix) under-reported the
          // off-head-move case.
          applied.push((o.finding_id || "?") + JSON.stringify(amendSet));
      }
      // Every finding stamped with THIS branch, at ANY
      // head, whose effective verdict is agreed or fixed. Coalesced on the
      // same key as unadjByKey plus the head, so a later raw row wins.
      // An abbreviated and a full spelling of one head are the
      // same commit, so a row whose head is prefix-related (both at least 7
      // hex) to an earlier row of the same id/artifact/perspective replaces
      // it - the later row wins across spellings too. A head that is not hex
      // keys on its raw text alone and never coalesces (fail closed).
      // Prefix-related is not enough - a fabricated head that
      // merely extends another is prefix-related to it. Both spellings must
      // RESOLVE (to a commit, unambiguously) and to the SAME commit.
      // The verdict is compared lowercase, so a raw row spelled
      // Agreed or Fixed still needs its record.
      // Skipped: (1) a row whose artifact is exactly spec or plan AND whose head is
      // not a commit hex (design-skill finding, head = a spec id: no code class to
      // sweep, head can never match SWEEP_RE); (2) the cr-disposition.sh drift row
      // (id cr-drift-<12 hex> AND file exactly "(review body)": it names no file).
      // Every other row is collected, so a row with no artifact, a misspelled one,
      // or a spec row at a real commit still needs its record (fail closed).
      const sh = String(o.head || "").toLowerCase();
      const isDocRow = (o.artifact === "spec" || o.artifact === "plan") && !isHex(sh);
      const isDriftRow = /^cr-drift-[0-9a-f]{12}$/.test(String(o.finding_id || "")) && o.file === "(review body)";
      if (o.kind === "finding" && e.BRANCH && o.branch === e.BRANCH && !isDocRow && !isDriftRow) {
          const rest = [o.finding_id || "?", o.artifact || "diff", o.perspective || "off"].join(SEP);
          if (isHex(sh)) {
              for (const [k, w] of sweptByKey) {
                  if (w.rest === rest && isHex(w.head) && (w.head.startsWith(sh) || sh.startsWith(w.head)) &&
                      resolve(sh) !== null && resolve(sh) === resolve(w.head)) sweptByKey.delete(k);
              }
          }
          sweptByKey.set([String(o.head || ""), rest].join(SEP),
              { id: o.finding_id || "?", head: sh, rest,
                file: typeof o.file === "string" ? o.file.trim().replace(/^(\.\/)+/, "") : "",
                artifact: o.artifact || "diff",
                verdict: typeof o.verdict === "string" ? o.verdict.trim().toLowerCase() : "" });
      }
      if (!atHead(o)) continue;
      if (o.kind === "finding") {
        const k2 = [o.finding_id || "?", o.artifact || "diff", o.perspective || "off"].join(SEP);
        unadjByKey.set(k2, { id: o.finding_id || "?",
            severity: typeof o.severity === "string" ? o.severity : "?",
            file: typeof o.file === "string" ? o.file : "",
            artifact: o.artifact || "diff",
            perspective: o.perspective || "off",
            verdict: typeof o.verdict === "string" ? o.verdict.trim() : o.verdict });
      }
      if (o.kind === "avail" && /^trivial-descendant of reviewed head [0-9a-f]+ \(carried by clear-cr-marker\)$/.test(String(o.detail || ""))) continue;
      if (o.kind === "avail") {
          // critic-panel.sh records avail unavailable
          // reason=certify-refused before exiting 6 (it refused to certify
          // this run). Any such row at this head holds the gate closed, under
          // whatever model slug it was written, whatever other lanes report.
          if (o.status === "unavailable" && typeof o.reason === "string" &&
              o.reason.trim().toLowerCase() === "certify-refused") certifyRefused = true;
          // Require a PRESENT model string — a bare != "claude" also matches a
          // MISSING model (JS: undefined !== "claude" is true). Normalise
          // (trim+lowercase) so a mis-cased "Claude" is still the floor, never
          // cross-model evidence. Fail
          // closed. No backticks in this single-quoted node block — they trip
          // shellcheck SC2016.
          const model = (typeof o.model === "string" ? o.model : "").trim().toLowerCase();
          // Track EVERY non-claude avail row (any status), last
          // one at this head wins - not just the "ok" rows gate 3 counts -
          // so a lane that stayed unavailable is visible to the floor-fallback
          // eligibility check below.
          if (o.status === "unavailable" && typeof o.reason === "string" &&
              o.reason.trim().toLowerCase() === "record-failed") {
              const t = okTally.get(model);
              familyAnswers.delete(model);
              if (t) {
                  responders -= t.n; nonClaudeResponders -= t.nc; otherFamilyResponders -= t.of;
                  okTally.delete(model);
                  if (model === "claude") claudeOk = false;
                  if (model === "claude-floor") floorOk = false;
              }
          }
          if (model && model !== "claude" && model !== "claude-floor" && model !== "codex-adv") {
              availByModel.set(model, {
                  status: (typeof o.status === "string" ? o.status : "").trim().toLowerCase(),
                  reason: (typeof o.reason === "string" ? o.reason : "").trim().toLowerCase(),
              });
          }
          if (o.status === "ok") {
              if (familyMode === "family" && !familyError) {
                  if (familyOwner.accepted({ ...o, head: e.FULL_SHA }, authorSet.families, slot, { head: e.FULL_SHA }))
                      familyAnswers.set(model, familyOwner.familyOf(o.responding_model));
                  else familyAnswers.delete(model);
              }
              responders++;
              const tally = okTally.get(model) || { n: 0, nc: 0, of: 0 };
              tally.n++; okTally.set(model, tally);
              // The Claude self-review floor writes model
              // "claude"; every external critic (codex/glm/coderabbit/...) is
              // non-claude. Gate 3b uses this to enforce cross-model coverage
              // when required. (Scope: this tightens the cross-model count
              // only — the gate-3 responders count is unchanged; a model-less
              // row cannot occur via ledger-append.sh, which requires --model.)
              // "codex-adv" is a RETIRED lane (the adversarial pass
              // was removed); a legacy row of that name is not cross-model
              // evidence and not an exhaustion-tracked lane.
              if (model && model !== "claude" && model !== "claude-floor" && model !== "codex-adv") { nonClaudeResponders++; tally.nc++; }
              // Family = first token of the model slug (claude-floor is claude).
              if (e.IMPL_FAMILY && model && model !== "codex-adv" && model.split(/[-:\/]/)[0] !== e.IMPL_FAMILY) { otherFamilyResponders++; tally.of++; }
              if (model === "claude") claudeOk = true;
              if (model === "claude-floor") floorOk = true;
          }
      }
      if (o.kind === "finding" && (o.severity === "crit" || o.severity === "imp")
          && o.verdict !== "disproved") {
          // DEFERRAL. Before this, an honestly-recorded
          // out-of-diff / pre-existing crit|imp had exactly two mechanical
          // exits: downgrade it to sug, or claim disproved. Both are false, so
          // the gate pushed an honest session toward mis-recording - and a
          // single such record wedged a branch permanently.
          // A deferral is accepted ONLY when it is TRACKED: verdict deferred
          // AND a ticket key AND a stated reason. A bare "deferred" stays
          // blocking, so this is a third truthful exit, not a free pass.
          const ticket = typeof o.deferred_to === "string" ? o.deferred_to.trim() : "";
          const why = typeof o.reason === "string" ? o.reason.trim() : "";
          if (o.verdict === "deferred" && /^[A-Z][A-Z0-9]*-[0-9]+$/.test(ticket) && why) {
              deferred.push((o.finding_id || "?") + "->" + ticket);
              continue;
          }
          // JUDGE GO. Reached only when the signed GO at the tip stood in for the
          // panel (the shell set JG_FIXED_OK): the finding sits at the reviewed
          // head and was fixed in the delta the GO rules on. Only the exact
          // verdict fixed passes; an agreed, empty or any other verdict blocks.
          if (e.JG_FIXED_OK === "1" && o.verdict === "fixed") {
              fixedUnderGo.push((o.finding_id || "?") + "(" + o.severity + ")");
              continue;
          }
          // String concat, not a template literal: a dollar-brace inside this
          // single-quoted node block trips shellcheck SC2016, and the quotes
          // must stay single so the shell never expands the JS.
          blocking.push((o.finding_id || "?") + "(" + o.severity + "," +
              (o.verdict || "no-verdict") + ")");
          blockingFiles.push({ id: o.finding_id || "?",
              file: typeof o.file === "string" ? o.file : "" });
      }
  }
  for (const v of unadjByKey.values()) {
      if (v.verdict === undefined || v.verdict === null || v.verdict === "") {
          unadjudicated.push({ id: v.id, severity: v.severity, file: v.file, artifact: v.artifact, perspective: v.perspective });
      }
  }
  // The variant-sweep records write-verdicts.sh sweep
  // appended. JS twin of its sweep_re - keep the two in step. A line that
  // does not match is not a record. A record covers a finding when the id is
  // equal and one head is a prefix of the other (ledger heads are often
  // abbreviated; both sides are at least 7 hex).
  const SWEEP_RE = /^SWEEP \[([^\]@]+)@([0-9a-f]{7,64})\] class=\S.* :: (sites=[^,]*[^\s,][^,]*(,[^,]*[^\s,][^,]*)+|single-site search=\S.*)$/;
  // A sweep file that exists but cannot be read (a directory, no
  // permission) is not "no records" - it leaves missingSweep null, which the
  // shell audits as variant-sweep-unreadable naming the sweep path.
  const sweeps = [];
  let sweepsUnreadable = false;
  if (e.SWEEPS && fs.existsSync(e.SWEEPS)) {
      try {
          for (const l of fs.readFileSync(e.SWEEPS, "utf8").split("\n")) {
              const m = SWEEP_RE.exec(l.replace(/\r$/, ""));
              if (m) sweeps.push({ id: m[1], head: m[2], body: m[3] });
          }
      } catch { sweepsUnreadable = true; }
  }
  // A record is bound to evidence this gate re-checks at the tip,
  // so a line typed without a sweep no longer clears by its shape alone.
  //  - sites=: every site path (first word of a site, any :line suffix
  //    dropped) exists at the tip or at the finding head, and, for a diff
  //    finding with a file, one site IS that file.
  //  - single-site search=: a plain git grep (whitelisted flags only, no shell
  //    syntax), re-run here at the tip with no shell; its pathspec must span at
  //    least two text files (a search scoped to the finding file alone cannot
  //    find a sibling), and its hits may only be the finding file (or one file
  //    at most when the finding names none).
  const SQ = String.fromCharCode(39), DQ = String.fromCharCode(34);
  const BS = String.fromCharCode(92), BQ = String.fromCharCode(96);
  const META = ";|&$()<>" + BQ + String.fromCharCode(10, 13, 0);
  const gitRun = (args, opt) => cp.execFileSync("git", args,
      Object.assign({ encoding: "utf8", stdio: ["ignore", "pipe", "ignore"], timeout: 20000, maxBuffer: 16 * 1024 * 1024 }, opt));
  const gitOk = (args) => { try { gitRun(args); return true; } catch { return false; } };
  const word = (s) => s.replace(/\s/g, "_");
  const safePath = (p) => p.length > 0 && p.indexOf(String.fromCharCode(0)) < 0 &&
      p[0] !== "/" && p[0] !== "-" && p[0] !== ":" &&
      !p.split("/").some((s) => s === "." || s === "..");
  const inTree = (rev, p) => !!rev && gitOk(["cat-file", "-e", rev + ":" + p.replace(/\/+$/, "")]);
  // cat-file -e also accepts a tree (and a submodule commit); a
  // sites= entry names a file, so it must be a blob and a REGULAR
  // one (mode 100644/100755) - a symlink (120000) is a blob holding a path, not
  // the content a sweep would have read.
  const isBlob = (rev, p) => { if (!rev) return false;
      try {
          const m = /^(\d+) blob /.exec(gitRun(["ls-tree", "--full-tree", rev, "--", p.replace(/\/+$/, "")]));
          return !!m && (m[1] === "100644" || m[1] === "100755");
      } catch { return false; } };
  // POSIX-shell word splitting of the recorded command, refusing anything a
  // shell would run or expand (unquoted metacharacters, $ or a backquote inside
  // double quotes, an unbalanced quote). null = refused.
  const shellSplit = (s) => {
      const out = [];
      let cur = null;
      for (let i = 0; i < s.length; i++) {
          const c = s[i];
          if (c === " " || c === "\t") { if (cur !== null) { out.push(cur); cur = null; } continue; }
          if (cur === null) { if (c === "#" || c === "~") return null; cur = ""; }
          if (c === SQ) {
              const j = s.indexOf(SQ, i + 1);
              if (j < 0) return null;
              cur += s.slice(i + 1, j); i = j; continue;
          }
          if (c === DQ) {
              let j = i + 1;
              for (; j < s.length && s[j] !== DQ; j++) {
                  if (s[j] === "$" || s[j] === BQ) return null;
                  if (s[j] === BS && (s[j + 1] === DQ || s[j + 1] === BS)) { cur += s[++j]; continue; }
                  cur += s[j];
              }
              if (j >= s.length) return null;
              i = j; continue;
          }
          if (c === BS) { if (i + 1 >= s.length) return null; cur += s[++i]; continue; }
          if (META.indexOf(c) >= 0) return null;
          cur += c;
      }
      if (cur !== null) out.push(cur);
      return out;
  };
  const SHORT_OK = "niwEFGPIl";
  const LONG_OK = new Set(["--line-number", "--ignore-case", "--word-regexp", "--extended-regexp",
      "--fixed-strings", "--basic-regexp", "--perl-regexp"]);
  // Git grep resolves a pathspec against cwd, while inTree and
  // isBlob resolve it from the repo root, so a search runs with cwd at the top
  // level. Its cost is bounded: a -P pattern over GREP_P_MAX chars is refused up
  // front, and each search gets GREP_MS (below the 20 s default) and fails
  // CLOSED as search-timeout.
  const GREP_P_MAX = 200, GREP_MS = 5000;
  let top;
  try { top = gitRun(["rev-parse", "--show-toplevel"]).trim() || undefined; } catch { top = undefined; }
  const grepRun = (args) => gitRun(args, { cwd: top, timeout: GREP_MS });
  // Parse and re-run one search at the tip once: { err } or { hits: [files] }.
  const searchCache = new Map();
  const runSearch = (cmd) => {
      if (searchCache.has(cmd)) return searchCache.get(cmd);
      const r = (() => {
          const t = shellSplit(cmd);
          if (!t || t.length < 3 || t[0] !== "git" || t[1] !== "grep") return { err: "search-not-git-grep" };
          const flags = [], pats = [], pos = [];
          let dd = false;
          for (let i = 2; i < t.length; i++) {
              const a = t[i];
              if (dd) { pos.push(a); continue; }
              if (a === "--") { dd = true; continue; }
              if (a.startsWith("--")) {
                  if (!LONG_OK.has(a)) return { err: "search-option-refused:" + word(a) };
                  flags.push(a); continue;
              }
              if (a.length > 1 && a[0] === "-") {
                  for (let k = 1; k < a.length; k++) {
                      if (a[k] === "e") {
                          const p = k + 1 < a.length ? a.slice(k + 1) : t[++i];
                          if (p === undefined) return { err: "search-option-refused:-e" };
                          pats.push(p); break;
                      }
                      if (SHORT_OK.indexOf(a[k]) < 0) return { err: "search-option-refused:-" + word(a[k]) };
                      flags.push("-" + a[k]);
                  }
                  continue;
              }
              pos.push(a);
          }
          if (pats.length === 0) {
              if (pos.length === 0) return { err: "search-no-pattern" };
              pats.push(pos.shift());
          }
          const perl = flags.some((f) => f === "--perl-regexp" || f === "-P");
          if (perl && pats.some((p) => p.length > GREP_P_MAX)) return { err: "search-pattern-too-costly" };
          for (const p of pos) {
              if (!safePath(p)) return { err: "search-pathspec-refused:" + word(p) };
              if (!/[*?[]/.test(p) && !inTree(e.TIP_SHA, p)) return { err: "search-pathspec-not-at-tip:" + word(p) };
          }
          // -z, so a non-ASCII path is its real name (git quotes it
          // otherwise) and a newline in a name cannot split one hit in two.
          const args = ["grep", "-l", "-z", "-I"].concat(flags);
          for (const p of pats) args.push("-e", p);
          args.push(e.TIP_SHA, "--");
          let out = "";
          try { out = grepRun(args.concat(pos)); }
          catch (x) {
              if (x && x.status === 1) out = "";
              else return { err: x && x.code === "ETIMEDOUT" ? "search-timeout" : "search-failed" };
          }
          const pre = e.TIP_SHA + ":";
          const hits = [...new Set(out.split(String.fromCharCode(0)).filter(Boolean)
              .map((l) => l.startsWith(pre) ? l.slice(pre.length) : l))];
          // Text files the pathspec spans at the tip; no pathspec = the tree.
          let scope = 2;
          if (pos.length) {
              try { scope = grepRun(["grep", "-l", "-z", "-I", "-e", "", e.TIP_SHA, "--"].concat(pos))
                  .split(String.fromCharCode(0)).filter(Boolean).length; }
              catch (x) {
                  if (x && x.status === 1) scope = 0;
                  else return { err: x && x.code === "ETIMEDOUT" ? "search-timeout" : "search-failed" };
              }
          }
          return { hits, scope };
      })();
      searchCache.set(cmd, r);
      return r;
  };
  // Why one record does not cover finding v; "" = it does.
  const recordFault = (s, v) => {
      const wantFile = v.artifact === "diff" ? v.file : "";
      if (s.body.startsWith("sites=")) {
          const paths = s.body.slice(6).split(",").map((x) => x.trim()).filter(Boolean)
              .map((x) => x.split(/\s/)[0].split(":")[0].replace(/^(\.\/)+/, ""));
          if (new Set(paths).size < 2) return "sites-not-distinct";
          const findingHead = resolve(v.head);
          for (const p of paths) {
              if (!safePath(p)) return "site-refused:" + word(p);
              if (!inTree(e.TIP_SHA, p) && !inTree(findingHead, p)) return "site-not-at-tip:" + word(p);
              if (!isBlob(e.TIP_SHA, p) && !isBlob(findingHead, p)) return "site-not-a-file:" + word(p);
          }
          if (wantFile && paths.indexOf(wantFile) < 0) return "sites-omit-finding-file:" + word(wantFile);
          return "";
      }
      const r = runSearch(s.body.slice("single-site search=".length));
      if (r.err) return r.err;
      if (r.scope < 2) return "search-scope-single-file";
      const other = r.hits.filter((h) => wantFile ? h !== wantFile : h !== r.hits[0]);
      if (other.length) return "search-hits-other-site:" + other.map(word).join(",");
      return "";
  };
  const missingSweep = [];
  for (const v of sweptByKey.values()) {
      if (v.verdict !== "agreed" && v.verdict !== "fixed") continue;
      const mine = v.head.length >= 7 ? sweeps.filter((s) => s.id === v.id &&
          (s.head.startsWith(v.head) || v.head.startsWith(s.head))) : [];
      const faults = [];
      let covered = false;
      for (const s of mine) {
          const f = recordFault(s, v);
          if (!f) { covered = true; break; }
          faults.push(f);
      }
      if (!covered) missingSweep.push(v.id + "@" + v.head + "(" + v.verdict + ")" +
          (faults.length ? ":" + faults.join(";") : ""));
  }
  // CR_FLOOR_FALLBACK=claude-only eligibility. Verified-exhaustion
  // classes mirror failure-classify.sh quota/rate-limit buckets -
  // a bare "quota" is also accepted for a caller not yet on the finer
  // quota-5h/quota-long split. Any OTHER reason (config, timeout, an
  // unclassified rc, auth, ...) - or NO reason at all - stays refused: a
  // failing lane is usually OUR OWN config and must be diagnosed, not routed
  // around. That asymmetry is the entire point of this knob. Silence (zero
  // non-claude avail rows at this head) is never eligible either - a lane that
  // never even attempted is not "verified exhausted".
  // A VACUOUS CodeRabbit pass (a success status with no review
  // behind it - the rate-limited / zero-review-object shapes check-ci reports)
  // is exhausted too, for model coderabbit ONLY: on any other lane "vacuous"
  // is not a classification failure-classify.sh emits. Twin of
  // claude-floor-review.sh eligible_lanes() - keep the two in step.
  const EXHAUSTION_REASONS = new Set(["quota", "quota-5h", "quota-long", "rate-limit"]);
  const isExhausted = (m, r) => r.status === "unavailable" &&
      (EXHAUSTION_REASONS.has(r.reason) || (m === "coderabbit" && r.reason === "vacuous"));
  const nonClaudeAvailModels = [...availByModel.keys()];
  const exhaustedLanes = [], nonExhaustedLanes = [];
  for (const m of nonClaudeAvailModels) {
      const r = availByModel.get(m);
      if (isExhausted(m, r)) {
          exhaustedLanes.push(m + "(reason=" + r.reason + ")");
      } else {
          nonExhaustedLanes.push(m + "(status=" + (r.status || "?") + ",reason=" + (r.reason || "none") + ")");
      }
  }
  // The empty panel is its own explicit unlock - critics.json
  // lists no panel critic at all (PANEL_EMPTY=1, read by the shell below), so
  // no non-Claude lane can ever record a row and silence IS the whole roster.
  // A non-empty or unreadable roster keeps "silence != exhaustion".
  const emptyPanel = e.PANEL_EMPTY === "1" && nonClaudeAvailModels.length === 0;
  if (emptyPanel) exhaustedLanes.push("empty-panel");
  const floorFallbackEligible = floorOk && (nonClaudeAvailModels.length > 0 || emptyPanel) &&
      nonExhaustedLanes.length === 0 && blocking.length === 0;
  console.log(JSON.stringify({ responders, nonClaudeResponders, otherFamilyResponders, certifyRefused, blocking, blockingFiles, malformed, deferred, fixedUnderGo, applied, unadjudicated, missingSweep: sweepsUnreadable ? null : missingSweep, floorFallbackEligible, floorOk, exhaustedLanes, nonExhaustedLanes,
      familyMode, familyError, familyAuthors: authorSet?.families.join(",") || "none",
      familyFloor: authorSet && familyOwner.floorEligible(authorSet.families),
      familyResponder: familyAnswers.values().next().value || "" }));
' 2>/dev/null)
if [ -z "$verdict" ]; then
    echo "clear-cr-marker: could not read the CR ledger at $ledger — refusing (cannot certify the review)." >&2
    audit "REFUSED reason=ledger-unreadable branch=$branch sha=$tip"
    exit 14
fi
if [ -n "$check_sweeps" ]; then
    # An entry with a fault tail (<id>@<head>(<verdict>):<fault>) is a finding
    # whose candidate record the gate would refuse; entries with no candidate
    # record carry no tail and are not this mode's business.
    bad=$(printf '%s' "$verdict" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{for(const m of (JSON.parse(s).missingSweep||[]))if(m.indexOf("):")>=0)console.log(m)})' 2>/dev/null)
    if [ -n "$bad" ]; then
        echo "clear-cr-marker: --check-sweeps: the gate would refuse: $(printf '%s' "$bad" | tr '\n' ' ')" >&2
        exit 14
    fi
    exit 0
fi
_cr_fields_verdict() {
    local _rec _n
    for _n in responders non_claude_responders other_family_responders blocking malformed deferred fixed_under_go applied_amends unadjudicated_count missing_sweep certify_refused floor_fallback_eligible exhausted_lanes family_mode family_error family_authors family_floor family_responder; do
        printf -v "F_$_n" '%s' ''
    done
    while IFS= read -r -d '' _rec; do
        printf -v "F_${_rec%%=*}" '%s' "${_rec#*=}"
    done < <(node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{let j;try{j=JSON.parse(s)}catch(e){return}
const f={
responders:()=>String(j.responders),
non_claude_responders:()=>String(j.nonClaudeResponders),
other_family_responders:()=>String(j.otherFamilyResponders),
blocking:()=>j.blocking.join(" "),
malformed:()=>String(j.malformed),
deferred:()=>(j.deferred||[]).join(" "),
fixed_under_go:()=>(j.fixedUnderGo||[]).join(" "),
applied_amends:()=>(j.applied||[]).join(" "),
unadjudicated_count:()=>String((j.unadjudicated||[]).length),
missing_sweep:()=>{const m=j.missingSweep;return Array.isArray(m)?"ok "+m.join(" "):""},
certify_refused:()=>{const c=JSON.parse(s).certifyRefused;return typeof c==="boolean"?(c?"1":"0"):""},
floor_fallback_eligible:()=>String(j.floorFallbackEligible?1:0),
family_mode:()=>j.familyMode,
family_error:()=>j.familyError,
family_authors:()=>j.familyAuthors,
family_floor:()=>String(j.familyFloor?1:0),
family_responder:()=>j.familyResponder,
exhausted_lanes:()=>(j.exhaustedLanes||[]).join(" ")};
for(const k in f){try{process.stdout.write(k+"="+f[k]().replace(/\u0000/g,"").replace(/\n+$/,"")+"\u0000")}catch(e){}}})' 2>/dev/null)
}
# shellcheck disable=SC2154
{
_cr_fields_verdict <<<"$verdict"
responders=$F_responders
non_claude_responders=$F_non_claude_responders
other_family_responders=$F_other_family_responders
blocking=$F_blocking
malformed=$F_malformed
deferred=$F_deferred
fixed_under_go=$F_fixed_under_go
applied_amends=$F_applied_amends
unadjudicated_count=$F_unadjudicated_count
# gate 4d. No `||[]` fallback: a verdict without the key is a
# broken pass, and the node throw leaves this EMPTY, which gate 4d refuses.
missing_sweep=$F_missing_sweep
# A recorded panel certify refusal at this head.
# Fail CLOSED like missing_sweep above. Only a boolean prints; a
# node failure or a verdict without the key leaves this EMPTY, which gate 2b refuses.
certify_refused=$F_certify_refused
# CR_FLOOR_FALLBACK=claude-only eligibility (see gate 3b below).
floor_fallback_eligible=$F_floor_fallback_eligible
exhausted_lanes=$F_exhausted_lanes
family_mode=$F_family_mode
family_author_families=$F_family_authors
family_floor_eligible=$F_family_floor
family_responder=$F_family_responder
if [ -n "$F_family_error" ]; then
    echo "clear-cr-marker: reason=$F_family_error — refusing to certify review for $branch. Ask the chief to record --model, --author none or --void through set-impl-family.sh, or sweep the T3 thread." >&2
    audit "REFUSED reason=$F_family_error branch=$branch sha=$tip"
    exit 14
fi
}
# Gate 4c, one reader for the merge and for the GO-time read: review-round.sh promote. <$1> is empty for the
# merge (promote amends the ledger as it checks) or --check for the read (the same verdict, nothing written).
# Exits 14 on a still-open finding or a promote error, returns on a pass.
gate_4c_promote() {
    local _promote_out _promote_rc _stillopen_count _pline _needs_decision
    local mode=$1
    if [ "$pre_push" -eq 1 ]; then mode=--check; fi
    # --check only: a tip this repository does not hold cannot be compared with the branch's rounds; it is
    # read in the ledger by name, as gates 4 and 4b do, and promote has no commit to resolve.
    if [ -n "$1" ] && ! git cat-file -e "$tip^{commit}" 2>/dev/null; then
        return 0
    fi
    _promote_out="$(mktemp 2>/dev/null || true)"
    if [ -n "$_promote_out" ]; then
        bash "$SCRIPT_DIR/review-round.sh" promote ${mode:+"$mode"} --branch "$branch" --head "$tip" >"$_promote_out" 2>&1
        _promote_rc=$?
    else
        _promote_rc=1
    fi
    if [ "$_promote_rc" -eq 3 ]; then
        echo "clear-cr-marker: review-round.sh promote found still-open finding(s) at an earlier round head on $branch — refusing. Every round's ledger rows must carry a decision before the branch can clear, not just the tip's." >&2
        _stillopen_count=0
        _needs_decision=0
        if [ -n "$_promote_out" ] && [ -f "$_promote_out" ]; then
            while IFS= read -r _pline; do
                case "$_pline" in
                    "still-open "*)
                        echo "  $_pline" >&2
                        _stillopen_count=$((_stillopen_count + 1))
                        case "$_pline" in
                            *" (unadjudicated) [earlier polish]")
                                printf '    scripts/cr/review-round.sh defer --head %q --branch %q\n' "$tip" "$branch" >&2
                                ;;
                            *) _needs_decision=1 ;;
                        esac
                        ;;
                esac
            done < "$_promote_out"
        fi
        if [ "$_needs_decision" -eq 1 ]; then
            echo "  For each row without a defer command, resolve the finding and record its actual verdict at its own head:" >&2
            printf '    scripts/cr/ledger-append.sh amend --head <finding-head> --branch %q --id <finding-id> --artifact <artifact> --perspective <perspective> --set verdict=<actual-verdict> --reason "<evidence>"\n' "$branch" >&2
        fi
        rm -f "$_promote_out"
        audit "REFUSED reason=unadjudicated-earlier-round branch=$branch sha=$tip count=$_stillopen_count"
        exit 14
    elif [ "$_promote_rc" -ne 0 ]; then
        echo "clear-cr-marker: review-round.sh promote exited $_promote_rc (malformed ledger, bad head, or missing ledger) for $branch@${tip_short:-$tip} — refusing closed rather than clearing on a broken ledger." >&2
        if [ -n "$_promote_out" ] && [ -f "$_promote_out" ]; then
            cat "$_promote_out" >&2
        fi
        rm -f "$_promote_out"
        audit "REFUSED reason=promote-error branch=$branch sha=$tip code=$_promote_rc"
        exit 14
    fi
    rm -f "$_promote_out"
    if [ "$pre_push" -eq 1 ]; then
        if [ "$(git rev-parse --verify "refs/heads/$branch")" != "$tip" ]; then
            echo 'clear-cr-marker: branch moved during local review certification' >&2
            exit 13
        fi
        if [ "$local_check_only" -eq 1 ]; then
            echo "clear-cr-marker: certified local $branch at $tip. Clear any pending marker after a successful push."
            exit 0
        fi
        marker_lane=$pending_lane marker_base=$pending_base
    fi
}
if [ "$check_findings" -eq 1 ]; then
    # The GO-time read of gates 4 and 4b, in the merge's own order: a malformed ledger, a blocking
    # finding, an unadjudicated one. The fields are the ones the gates below read; nothing is written.
    if [ "${malformed:-0}" -gt 0 ]; then
        echo "clear-cr-marker: --check-findings: the CR ledger has ${malformed} unparseable record(s); the review verdict cannot be read (an unknown verdict is not a clean one)." >&2
        exit 14
    fi
    if [ -n "$blocking" ]; then
        echo "clear-cr-marker: --check-findings: blocking finding(s) at ${review_head:0:8} (gating ${tip:0:8}): $blocking" >&2
        exit 15
    fi
    if [ "${unadjudicated_count:-0}" -gt 0 ]; then
        echo "clear-cr-marker: --check-findings: ${unadjudicated_count} finding(s) at ${review_head:0:8} (gating ${tip:0:8}) have no recorded verdict." >&2
        exit 14
    fi
    # Gate 4c: the branch-wide still-open verdict, read from the merge's own reader without its ledger writes.
    gate_4c_promote --check
    exit 0
fi

# Provenance of the context-free floor review. claude-floor-review.sh
# stamps <git-common-dir>/cr-floor/<full-head>.json with the head, the diff base,
# a hash of the exact diff it reviewed, the headless session id and the
# dispatch id of its claude-headless.sh registry row. Returns 0 only when that
# artifact exists, names THIS tip, its diff hash matches the diff between its
# base and this tip recomputed here - so a review of an older push or of some
# other diff never unlocks the floor - AND its ed25519 stamp verifies against
# the floor signing PUBLIC key (claude-floor.mjs verify), so a
# hand-written artifact (correct hash, invented session id) is refused.
floor_provenance_ok() {
    local _art="$git_dir/cr-floor/$tip.json" _fields _base _want _got
    [ -s "$_art" ] || { floor_provenance_why="no floor artifact at $_art"; return 1; }
    _fields=$(ART="$_art" node -e '
      try { const a = JSON.parse(require("fs").readFileSync(process.env.ART, "utf8"));
            const ok = typeof a.head === "string" && typeof a.base === "string" &&
                       typeof a.diff_hash === "string" && typeof a.session_id === "string" &&
                       a.session_id.trim() !== "" && Array.isArray(a.findings);
            console.log(ok ? [a.head, a.base, a.diff_hash].join(" ") : "");
      } catch (_) { console.log(""); }' 2>/dev/null)
    [ -n "$_fields" ] || { floor_provenance_why="floor artifact $_art is malformed (needs head, base, diff_hash, session_id, findings)"; return 1; }
    read -r _got _base _want <<<"$_fields"
    [ "$_got" = "$tip" ] || { floor_provenance_why="floor artifact names head $_got, not ${tip}"; return 1; }
    # The hash binds the artifact to $_base...$tip, so $_base must be on the
    # REMOTE default branch: a mid-branch base hashes a narrower range that
    # reviewed only the newest slice of the branch, and a local main can hold
    # mid-PR commits. One resolver, shared with claude-floor-review.sh.
    case "$_base" in *[!0-9a-f]*|'') floor_provenance_why="floor artifact base '$_base' is not a commit sha"; return 1 ;; esac
    local _ref
    # shellcheck source=scripts/lib/review-default-base.sh
    if ! { [ -f "$SCRIPT_DIR/../lib/review-default-base.sh" ] && . "$SCRIPT_DIR/../lib/review-default-base.sh" && _ref=$(cr_default_base_ref); }; then
        floor_provenance_why="no remote default branch (origin/HEAD or origin/main) to bind the floor artifact base to"; return 1
    fi
    git merge-base --is-ancestor "$_base" "$_ref" 2>/dev/null ||
        { floor_provenance_why="floor artifact base ${_base:0:8} is not on the default branch ($_ref) — the review did not cover the whole branch"; return 1; }
    _got=$(git diff --no-color --no-ext-diff "$_base...$tip" 2>/dev/null | git hash-object --stdin 2>/dev/null)
    if [ -z "$_got" ] || [ "$_got" != "$_want" ]; then
        floor_provenance_why="floor artifact diff hash $_want does not match the diff $_base...${tip:0:8} ($_got)"; return 1
    fi
    # The stamp. Public key only; a missing key fails closed.
    [ -f "$SCRIPT_DIR/claude-floor.mjs" ] || { floor_provenance_why="the stamp verifier $SCRIPT_DIR/claude-floor.mjs is missing"; return 1; }
    if ! _got=$(node "$SCRIPT_DIR/claude-floor.mjs" verify "$_art" 2>&1); then
        floor_provenance_why="${_got#claude-floor: }"; return 1
    fi
    return 0
}
# Say what was amended BEFORE reporting the verdict it produced. An amend can be
# the reason the gate cleared (it can re-key a blocking finding off this SHA, or
# lower its severity), so it must never be the one piece of decisive evidence
# the transcript omits.
if [ -n "$applied_amends" ]; then
    echo "clear-cr-marker: merged amend(s) while evaluating ${tip:0:8}: $applied_amends" >&2
    audit "AMENDS-MERGED branch=$branch sha=$tip merged=$applied_amends"
fi

# Malformed ledger lines => the verdict is UNKNOWN. Refuse (coderabbit).
if [ "${malformed:-0}" -gt 0 ]; then
    echo "clear-cr-marker: the CR ledger has ${malformed} unparseable record(s) — the review verdict cannot be read reliably. Refusing (an unknown verdict is not a clean one). Inspect $ledger." >&2
    audit "REFUSED reason=ledger-malformed branch=$branch sha=$tip malformed=$malformed"
    exit 14
fi

# The panel refused to certify this SHA (critic-panel.sh exit 6:
# it rejected blocking evidence and could not mint the citation-guard id, so
# that evidence never reached the ledger). Another lane's avail ok must not
# stand in for it. The hold is per SHA: fix the digest tooling and re-run the
# panel at a new head (any commit).
if [ "$certify_refused" != "0" ] && [ "$certify_refused" != "1" ]; then
    echo "clear-cr-marker: could not read the panel certify-refused flag from the ledger verdict — refusing (an unknown refusal state is not a clean one). Inspect $ledger." >&2
    audit "REFUSED reason=certify-refused-unreadable branch=$branch sha=$tip"
    exit 14
fi
if [ "$certify_refused" = "1" ]; then
    echo "clear-cr-marker: the critic panel recorded certify-refused at ${tip:0:8} (it could not certify the run and its rejected blocking evidence never reached the ledger) — another lane's 'avail ... ok' does not clear that. Fix the digest tooling (sha256sum/shasum) and re-run /pr-check on a new HEAD." >&2
    audit "REFUSED reason=panel-certify-refused branch=$branch sha=$tip"
    exit 14
fi

# 3. A MISSING signal is not a clean one. Zero responders means no critic
# actually reviewed this SHA (all failed / rate-limited / never ran) — the
# CodeRabbit-CLI rate-limit shape that /pr-check fails OPEN on. Refuse.
if [ "${responders:-0}" -lt 1 ]; then
    echo "clear-cr-marker: no critic responded at ${tip:0:8} (ledger records 0 'avail ... ok') — that is a MISSING review signal, not a clean one. Run /pr-check on this HEAD." >&2
    audit "REFUSED reason=no-responders branch=$branch sha=$tip"
    exit 14
fi

# How the marker ultimately cleared, appended to the CLEARED
# audit line (same mechanism as carry_audit below). Empty on every refusal, so
# a refusal never records a clearing basis.
clear_basis=""
cleared_via_floor=0

# 3b. Cross-model floor (opt-in via CR_REQUIRE_CROSS_MODEL). Default
# off => the Claude self-review floor alone satisfies gate 3
# (adopter-portable behaviour). When set (himmel's own .env), a single-model
# Claude review is NOT enough: require >=1 NON-claude 'avail ... ok' at this SHA.
# A configured cross-model lane (codex/glm/CodeRabbit) that was absent OR
# attempted-but-failed leaves no non-claude 'ok' row, so the gate stays CLOSED
# rather than clearing on the floor. Structural — enforced HERE in the gate, not
# by pr-check.md prose.
if { [ "$family_mode" = family ] && [ -z "$family_responder" ]; } ||
   { [ "$family_mode" != family ] && [ "${require_cross_model:-0}" = "1" ] && [ "${non_claude_responders:-0}" -lt 1 ]; }; then
    # CR_FLOOR_FALLBACK=claude-only escape. floor_fallback_eligible
    # (computed above) is true only when EVERY non-Claude lane that recorded
    # ANY avail row at this head is verified quota/rate-limit exhausted, a
    # Claude avail-ok row exists, and zero blocking findings are recorded — a
    # lane that never ran, timed out, or failed for an unclassified reason
    # keeps this false, so the fallback never papers over our own broken
    # config, only a genuinely exhausted bank. Exit codes are otherwise
    # unchanged: when this does not fire, the refusal below is byte-identical
    # to before this ticket.
    floor_provenance_why=""
    if [ "$family_mode" = family ]; then
        if [ "$cr_floor_fallback" != claude-only ] || [ "${floor_fallback_eligible:-0}" != 1 ]; then
            echo "clear-cr-marker: reason=no-cross-model author=$family_author_families — run a slot reviewer from another family." >&2
            audit "REFUSED reason=no-cross-model author=$family_author_families branch=$branch sha=$tip"
            exit 14
        fi
        if [ "$family_floor_eligible" != 1 ]; then
            echo "clear-cr-marker: reason=no-cross-family author=$family_author_families — the Claude floor requires an all-Anthropic author set." >&2
            audit "REFUSED reason=no-cross-family author=$family_author_families branch=$branch sha=$tip"
            exit 14
        fi
    fi
    if [ "$cr_floor_fallback" = "claude-only" ] && [ "${floor_fallback_eligible:-0}" = "1" ] && ! floor_provenance_ok; then
        echo "clear-cr-marker: CR_FLOOR_FALLBACK=claude-only would accept the floor at ${tip:0:8}, but the claude-floor review has no valid provenance: $floor_provenance_why. Re-run scripts/cr/claude-floor-review.sh at this head." >&2
        audit "REFUSED reason=floor-provenance branch=$branch sha=$tip"
        exit 14
    fi
    if [ "$cr_floor_fallback" = "claude-only" ] && [ "${floor_fallback_eligible:-0}" = "1" ]; then
        # Worded against what this gate ACTUALLY checks —
        # every non-Claude lane that RECORDED an avail row at this head, not a
        # roster of every lane the operator has configured (a lane configured
        # but never even attempted leaves no row, and floor_fallback_eligible
        # is false in that case — see the "silence != exhaustion" guard above).
        # Roster-vs-recorded hardening for a multi-lane future is deliberately
        # not implemented here.
        # Say what the floor did and did NOT cover. The review ran
        # in a fresh headless claude session with only the diff + a raw-blob snapshot of
        # this head (no session transcript, no CLAUDE.md/memory/hooks), so it
        # does not share the authoring session's context. It is still the SAME
        # model family as the author: context-freshness removes the shared
        # context, not the shared-model blind spot. This is not cross-model
        # coverage and must never be reported as such.
        echo "clear-cr-marker: CR_FLOOR_FALLBACK=claude-only — accepting the context-free Claude floor review at ${tip:0:8}. Unlocked by: ${exhausted_lanes:-none} (every non-Claude lane recorded at this head is exhausted: quota/rate-limit, or a vacuous CodeRabbit pass; an empty panel is labelled empty-panel). COVERED: a fresh headless claude session reviewed only the diff and a snapshot of this head, with no session context. NOT COVERED: this is NOT cross-model review — the reviewer is the same model family as the author, so the shared-model blind spot remains. An auth/404/config/timeout failure on any lane still refuses — diagnose it instead of routing around it." >&2
        audit "FLOOR-FALLBACK branch=$branch sha=$tip reason=claude-only-floor-accepted exhausted=${exhausted_lanes:-none} responders=$responders same_model=1 context_free=1"
        # Carry that identity through to the CLEARING outcome.
        # The FLOOR-FALLBACK note above records that gate 3b took the floor
        # path, but gates 4-5 can still refuse after it, so it is not a record
        # of how the marker cleared — and the terminal CLEARED line was
        # byte-identical whether a codex lane or a same-model floor certified
        # the head. A reader of clear-cr-marker.log could not answer "was this
        # SHA ever reviewed by a non-Claude lane?" from the clearing record.
        cleared_via_floor=1
        clear_basis=" via=claude-floor same_model=1 context_free=1 exhausted=${exhausted_lanes:-none}"
    else
        echo "clear-cr-marker: CR_REQUIRE_CROSS_MODEL is set but no non-Claude 'avail ... ok' responder exists at ${tip:0:8} (${responders:-0} total responders, ${non_claude_responders:-0} non-Claude). This setup requires cross-model coverage — a codex/glm/CodeRabbit lane must actually review this SHA. Configure/retry an external critic, or unset CR_REQUIRE_CROSS_MODEL. If the diff is TRIVIAL (a one-liner or docs-only), the panel used to strip its only paid tier and leave exactly this refusal with no explanation — it now keeps ONE critic instead when this variable is set, so re-run the panel; CR_TRIVIALITY_OVERRIDE=full forces the whole panel. CR_FLOOR_FALLBACK=claude-only accepts a Claude-only floor ONLY once every configured non-Claude lane is verified quota/rate-limit exhausted (not merely absent or misconfigured) AND the floor is a context-free review by scripts/cr/claude-floor-review.sh (a session-written 'claude' row does not count)." >&2
        audit "REFUSED reason=no-cross-model branch=$branch sha=$tip responders=$responders non_claude=${non_claude_responders:-0}"
        exit 14
    fi
fi

# 3c. Cross-family review: when an implementer family is recorded for the
# branch, >=1 ok responder must be of ANOTHER family (a codex-only panel does
# not satisfy codex-authored code). No record = no change.
case "${other_family_responders:-}" in ''|*[!0-9]*) other_family_responders=0 ;; esac
if [ "$family_mode" != family ] && [ -n "$impl_family" ] && [ "$other_family_responders" -lt 1 ]; then
    echo "clear-cr-marker: implementer family '$impl_family' is recorded for $branch but no 'avail ... ok' responder of another family exists at ${tip:0:8} — run a cross-family critic (hermes/codex work routes to a Claude critic), then re-run." >&2
    audit "REFUSED reason=no-cross-family branch=$branch sha=$tip impl_family=$impl_family responders=$responders"
    exit 14
fi

# The clearing basis, stated rather than inferred from the
# ABSENCE of a floor tag (absence is exactly the silent-weakening shape this
# ticket closes). Only under the CR_REQUIRE_CROSS_MODEL opt-in is there a
# cross-model claim to qualify: with the knob unset the gate never claimed one,
# so the CLEARED line stays byte-identical to the adopter-portable default.
if [ "$family_mode" = family ]; then
    clear_basis="$clear_basis mode=family author=$family_author_families responder=${family_responder:-floor}"
elif [ "${require_cross_model:-0}" = "1" ] && [ "${cleared_via_floor:-0}" != "1" ]; then
    clear_basis=" via=cross-model non_claude=${non_claude_responders:-0}"
fi

# Is <path> one of the NUL-delimited paths in <file>? String
# equality on whole records — no globbing, no regex, and nothing a pathname
# could contain changes the comparison.
_path_in_diff() {
    local _p
    # read-sink-ok: $2 is this script's own mktemp of git diff --name-only -z
    while IFS= read -r -d '' _p; do [ "$_p" = "$1" ] && return 0; done < "$2"
    return 1
}

# 4. Blocking findings recorded at this SHA.
if [ -n "$blocking" ]; then
    echo "clear-cr-marker: blocking finding(s) recorded at ${tip:0:8}: $blocking — address them, resolve the threads, re-run /pr-check." >&2
    # provenance. A ledger row can be stamped with a branch+head
    # whose diff does not contain the file the finding is about (observed
    # 2026-08-10: a docs-only branch wedged by an Important on
    # merge-on-green.sh). The gate refuses correctly on the evidence it has,
    # but the refusal read exactly like a legitimate one — only noticing the
    # file was absent from the diff revealed it. So check the row against the
    # head it is blocking and SAY so. Diagnostic only: the gate still refuses.
    # Auto-ignoring an out-of-diff row would be a false-clean hole of exactly
    # the kind this check closes. An unreadable/empty diff prints nothing —
    # a wrong misattribution claim would push a real finding to be deferred.
    #
    # NUL-delimited end to end. Plain `git diff --name-only`
    # QUOTES any path holding a control character or backslash ("a\tb" ->
    # "a\\tb" in quotes) while the ledger carries it raw, and any in-band text
    # delimiter splits a path that contains that character. Both turn a real,
    # in-diff finding into a false PROVENANCE note — precisely the mirror
    # failure the fail-quiet guard above exists to avoid. NUL is the one byte a
    # pathname cannot contain, and it cannot survive in a shell variable, so
    # both streams go through temp files.
    _difffile="$(mktemp 2>/dev/null || true)"
    _bffile="$(mktemp 2>/dev/null || true)"
    if [ -n "$_difffile" ] && [ -n "$_bffile" ] \
       && git diff --no-renames --name-only -z --end-of-options "$marker_base...$tip" > "$_difffile" 2>/dev/null \
       && [ -s "$_difffile" ]; then
        printf '%s' "$verdict" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{for(const r of (JSON.parse(s).blockingFiles||[])) process.stdout.write(r.id+"\0"+r.file+"\0");})' > "$_bffile" 2>/dev/null
        _ood=""
        # Two reads per record: the writer emits <id>NUL<file>NUL. `read -d ""`
        # is bash 3.2 safe; GNU-only `grep -z` is not (macOS ships BSD grep).
        while IFS= read -r -d '' _fid && IFS= read -r -d '' _ffile; do
            [ -n "$_ffile" ] || continue
            _path_in_diff "$_ffile" "$_difffile" && continue
            _ood="$_ood ${_fid}[${_ffile}]"
        done < "$_bffile"
        if [ -n "$_ood" ]; then
            echo "  PROVENANCE: the file(s) named by$_ood are absent from this head's own diff (git diff --name-only ${marker_base:0:8}...${tip:0:8}). A finding about a file this branch does not touch was recorded against the wrong diff — it is NOT evidence about this branch. Confirm against the panel output, then DEFER it with a ticket; do NOT mark it disproved, nobody has shown it wrong." >&2
            audit "PROVENANCE branch=$branch sha=$tip out_of_diff=$_ood"
        fi
    fi
    rm -f "$_difffile" "$_bffile"
    echo "  If a finding is genuinely out-of-diff / pre-existing / out-of-scope, DEFER it to a ticket instead of downgrading or disproving it:" >&2
    # `--set reason=` is NOT redundant with `--reason` (glm-3): the gate reads
    # the FINDING's reason, while --reason documents why the RECORD was wrong.
    # Omitting it leaves the deferral rejected for a missing reason, i.e. this
    # very hint would send the reader into a dead end.
    echo "    scripts/cr/ledger-append.sh amend --head ${tip_short:-$tip} --id <finding-id> --set verdict=deferred --set deferred_to=<TICKET> --set fu_class=<escape|hardening|polish> [--set fu_why=<unseen-failure|no-check|vacuous-check|no-recovery|silent-rot> when hardening] --set reason=\"<why it is out of scope here>\" --reason \"deferred after review\"" >&2
    audit "REFUSED reason=blocking-findings branch=$branch sha=$tip findings=$blocking"
    exit 15
fi
if [ -n "$fixed_under_go" ]; then
    echo "clear-cr-marker: fixed finding(s) at the reviewed head ${review_head:0:8} (covered by the judge GO at ${tip:0:8}, not blocking): $fixed_under_go" >&2
    audit "FIXED-UNDER-JUDGE-GO branch=$branch sha=$tip reviewed_head=$review_head source=judge:${_jg_hit:-} findings=$fixed_under_go"
fi
# Deferrals are not silent: they cleared the gate, so say so and name the tickets.
if [ -n "$deferred" ]; then
    echo "clear-cr-marker: deferred finding(s) at ${tip:0:8} (tracked, not blocking): $deferred" >&2
    audit "DEFERRED branch=$branch sha=$tip findings=$deferred"
fi

# 4b. Unadjudicated findings at this SHA. Gate 4 above only ever
# blocks on crit|imp, so a `sug` finding could be left with verdict:"" forever
# and the gate would still clear — under-counting cr-scores.sh and known-findings
# mining, which cannot tell an unreviewed finding from a confirmed or disproved
# one. A cleared head must carry a DECISION for every finding it recorded,
# suggestions included — not just an escape from the crit|imp floor. Runs AFTER
# the malformed-ledger refusal and the blocking-findings gate above, so a real
# crit|imp blocker still reports with ITS message first; by the time this is
# reached, any crit|imp finding with no verdict has already exited at gate 4
# (verdict "" is not "disproved"), so what remains here is genuinely the
# sug-shaped gap. No env bypass: the whole point is that every finding gets an
# actual decision, not a workaround.
if [ "${unadjudicated_count:-0}" -gt 0 ]; then
    echo "clear-cr-marker: ${unadjudicated_count} finding(s) at ${tip:0:8} have no recorded verdict — refusing. A cleared head must carry a decision for every finding, including suggestions." >&2
    _uafile="$(mktemp 2>/dev/null || true)"
    if [ -n "$_uafile" ]; then
        printf '%s' "$verdict" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{for(const f of (JSON.parse(s).unadjudicated||[])) process.stdout.write((f.id||"?")+"\0"+(f.severity||"?")+"\0"+(f.file||"")+"\0"+(f.artifact||"diff")+"\0"+(f.perspective||"off")+"\0");})' > "$_uafile" 2>/dev/null
        while IFS= read -r -d '' _uid && IFS= read -r -d '' _usev && IFS= read -r -d '' _ufile && IFS= read -r -d '' _uart && IFS= read -r -d '' _upersp; do
            echo "  $_uid  severity=$_usev  file=$_ufile  artifact=$_uart  perspective=$_upersp" >&2
        done < "$_uafile"
        rm -f "$_uafile"
    fi
    # CR round: a finding recorded with a non-default artifact or
    # perspective amends onto a DIFFERENT ledger key (amendsMap is keyed on
    # all four of head/id/artifact/perspective, same as ledger-append.sh's own
    # amend target lookup) — so the recipe below MUST carry the exact
    # --artifact/--perspective values printed on the line above whenever they
    # are not the diff/off default, or the amend silently misses this finding
    # and the marker stays wedged. The generic --id <finding-id> is still a
    # placeholder; artifact/perspective are not.
    echo "  Record a decision for each, including suggestions, with the amend verb — a" >&2
    echo "  fresh 'finding' re-append dedups against the original row and refuses unless" >&2
    echo "  every other field is repeated byte-for-byte; amend does not have that trap." >&2
    echo "  Copy --artifact/--perspective from the finding's own line above if either is" >&2
    echo "  not the diff/off default shown there — omitting a non-default value targets" >&2
    echo "  the WRONG ledger key and leaves the marker wedged:" >&2
    echo "    scripts/cr/ledger-append.sh amend --head ${tip_short:-$tip} --id <finding-id> --artifact <artifact-from-above> --perspective <perspective-from-above> --set verdict=<agreed-or-disproved> --reason \"<one line>\"" >&2
    echo "  For a suggestion that is real but out of scope here, defer it instead:" >&2
    echo "    scripts/cr/ledger-append.sh amend --head ${tip_short:-$tip} --id <finding-id> --artifact <artifact-from-above> --perspective <perspective-from-above> --set verdict=deferred --set deferred_to=<TICKET> --set fu_class=<escape|hardening|polish> [--set fu_why=<unseen-failure|no-check|vacuous-check|no-recovery|silent-rot> when hardening] --reason \"<why>\"" >&2
    audit "REFUSED reason=unadjudicated-findings branch=$branch sha=$tip count=$unadjudicated_count"
    exit 14
fi

# 4d. Class sweep of every agreed-and-fixed finding. Fixing the
# one cited line of an agreed finding left its sibling sites for the next
# round to find. Every finding stamped with this branch, at any round head,
# whose effective verdict is agreed or fixed needs a record of the sweep in
# <git-common-dir>/cr-class-sweeps/<branch> (write-verdicts.sh sweep). A
# deferred, disproved or unadjudicated finding needs none (gates 4/4b own
# those), and a legacy row with no branch stamp is exempt: it cannot be tied
# to this branch, and the same rule keeps review-round.sh promote off it. A
# design-skill row (artifact exactly spec or plan, head not a commit hex) is
# exempt too: it changes a document outside the tree, so it has no class to sweep.
# A record is checked against the tree, not only its shape (see
# the node pass); a finding whose records all fail lists why after its id.
# Read-only, so it runs under --dry-run too.
case "$missing_sweep" in
    ok|"ok ") ;;
    ok\ *)
        echo "clear-cr-marker: agreed-and-fixed finding(s) on $branch have no valid variant-sweep record — refusing:${missing_sweep#ok}" >&2
        echo "  Sweep each finding's whole class across the tree, then record it at the finding's OWN head:" >&2
        echo "    SWEEP [<id>@<head>] class=<the class> :: sites=<path>[:<line>], <path>[:<line>][, ...]" >&2
        echo "    SWEEP [<id>@<head>] class=<the class> :: single-site search=git grep [-n -i -w -E -F -e <pat>] <pat> [-- <paths>]" >&2
        echo "  Each site is a repo path that exists at the tip (or the finding head), and the sites include the finding's own file." >&2
        echo "  A single-site search is a plain git grep the gate re-runs at the tip; it may hit only the finding's own file." >&2
        echo "  A tag after an id (e.g. search-option-refused:-A) names why that record failed; a search takes only -n -i -w -E -F -G -P -I -l -e, so otherwise list the files in the sites= form." >&2
        echo "  Write those lines to a file, then: bash scripts/cr/write-verdicts.sh sweep --branch '$branch' --from-file <path>" >&2
        audit "REFUSED reason=missing-variant-sweep branch=$branch sha=$tip findings=${missing_sweep#ok }"
        exit 14 ;;
    *)
        # The record file exists but could not be read.
        echo "clear-cr-marker: could not read the variant-sweep records at $git_dir/cr-class-sweeps/$branch — refusing." >&2
        audit "REFUSED reason=variant-sweep-unreadable branch=$branch sha=$tip path=$git_dir/cr-class-sweeps/$branch"
        exit 14 ;;
esac

# 4e. Pre-round lessons pass (/pr-check step 2.8). A lane=full
# marker on a branch whose ledger holds `score` rows (a panel round ran) needs
# a `preflight` row stamped before its first `score` row, so known finding
# classes are closed before a critic spends a round. The docs-audit lane owes
# no pass. A branch whose first `score` row predates PREFLIGHT_GATE_SINCE (or
# carries no ts) was in flight when this gate shipped and is exempt. Rows are
# matched on the branch stamp, so a legacy unstamped row never counts either
# way. Only a `score` row at a commit this branch added counts: a design-skill
# panel row (head not a commit hex) and a row at the base or off the branch did
# not review this branch's code. A merge-base or a commit-shaped head that
# cannot be read never reports ok. Read-only, so it runs under --dry-run too.
if [ "$marker_lane" = "full" ]; then
    preflight_verdict=$(LEDGER="$ledger" BRANCH="$branch" BASE="$marker_base" TIP="$tip" PREFLIGHT_GATE_SINCE="2026-10-22T00:00:00Z" node -e '
      const fs = require("fs"), cp = require("child_process"), e = process.env;
      const git = (...a) => cp.execFileSync("git", a, {encoding: "utf8", stdio: ["ignore", "pipe", "ignore"]}).trim();
      const rows = fs.existsSync(e.LEDGER)
          ? fs.readFileSync(e.LEDGER, "utf8").split("\n").filter(Boolean) : [];
      const t = (r) => Date.parse(r.ts);
      let firstScore = Infinity, firstPreflight = Infinity, unreadable = false, branchCommits = null;
      const onBranch = (head) => {
          if (!branchCommits) {
              const mb = git("merge-base", "--end-of-options", e.BASE, e.TIP);
              branchCommits = new Set(git("rev-list", mb + ".." + e.TIP).split("\n"));
          }
          return branchCommits.has(git("rev-parse", "--verify", "--quiet", head + "^{commit}"));
      };
      const fullLane = (head) => {
          const h = git("rev-parse", "--verify", "--quiet", head + "^{commit}");
          return git("diff", "--name-only", e.BASE + "..." + h)
              .split("\n").some((f) => f !== "" && !/\.(md|txt)$|^docs\/|^handovers\//.test(f));
      };
      for (const l of rows) {
          let r;
          try { r = JSON.parse(l); } catch { continue; }
          if (!r || r.branch !== e.BRANCH) continue;
          if (r.kind === "score") {
              const head = String(r.head || "").toLowerCase();
              if (head !== "" && !/^[0-9a-f]{7,64}$/.test(head)) continue;
              try {
                  if (!onBranch(head)) continue;
                  if (!fullLane(head)) continue;
              } catch { unreadable = true; continue; }
              firstScore = Math.min(firstScore, Number.isNaN(t(r)) ? -Infinity : t(r));
          } else if (r.kind === "preflight" && !Number.isNaN(t(r))) firstPreflight = Math.min(firstPreflight, t(r));
      }
      const since = Date.parse(e.PREFLIGHT_GATE_SINCE);
      const passes = firstScore === Infinity || firstScore < since || firstPreflight < firstScore;
      console.log(!passes ? "missing" : unreadable ? "error" : "ok");' 2>/dev/null || echo "error")
    case "$preflight_verdict" in
        ok) ;;
        missing)
            echo "clear-cr-marker: $branch has critic score rows but no pre-round lessons pass — /pr-check step 2.8 (the known-findings preflight) was skipped, so known finding classes reached the panel. Refusing." >&2
            echo "  Run: bash scripts/cr/known-findings.sh --diff --area   (close every hit: fixed, waived or checked)" >&2
            echo "  Then record it: bash scripts/cr/ledger-append.sh preflight --head $tip --duration-secs <s> --hit <class>=fixed|checked|waived:<reason>   (a clean pass is the same call with no --hit)" >&2
            echo "  The row must be stamped BEFORE the branch's first score row. If a panel round already ran without it, a row recorded now does not satisfy this gate: ask the chief." >&2
            audit "REFUSED reason=missing-preflight branch=$branch sha=$tip"
            exit 14 ;;
        *)
            echo "clear-cr-marker: could not evaluate the pre-round lessons pass from $ledger (the ledger, the merge-base with ${marker_base:0:8} or a score row's head is unreadable) — refusing closed." >&2
            audit "REFUSED reason=preflight-unreadable branch=$branch sha=$tip"
            exit 14 ;;
    esac
fi

# 4f. Blast-radius pass on guard and gate diffs (/pr-check step 3.5). A
# lane=full marker whose marker_base...tip diff changes a non-test guard or
# gate file (a rename counts at both paths) needs a `blast` row stamped with
# this branch, at any head: one pass per branch, and a row written late still
# counts. An `off` row with a reason is the audited opt-out. The scope lives
# only in blast-scope.cjs beside this script; the gate runs from the anchor, so
# a branch cannot narrow the scope it is judged by. A marker minted before BLAST_GATE_SINCE is exempt,
# and, as in 4e, so is a branch whose first `score` row predates it (or
# carries no ts); a branch with no `score` row at all (a Claude-floor-only
# review) is not. Read-only, so it runs under --dry-run too.
if [ "$marker_lane" = "full" ]; then
    blast_verdict="error"
    _blastdiff="$(mktemp "${TMPDIR:-/tmp}/blast-diff.XXXXXX" 2>/dev/null || true)" # swallow-ok: an empty path keeps blast_verdict=error and gate 4f refuses (fail-closed)
    if [ -n "$_blastdiff" ] && git diff --no-renames --name-only -z --end-of-options "$marker_base...$tip" > "$_blastdiff" 2>/dev/null; then
        blast_verdict=$(LEDGER="$ledger" BRANCH="$branch" DIFF="$_blastdiff" MARKER_TS="$review_marker_ts" BLAST_GATE_SINCE="2026-10-26T00:00:00Z" BLAST_SCOPE="$SCRIPT_DIR/blast-scope.cjs" node -e '
          const fs = require("fs"), e = process.env;
          // A missing or broken scope module throws, so the verdict is "error" and the gate refuses closed.
          const { inScope } = require(e.BLAST_SCOPE);
          const touched = fs.readFileSync(e.DIFF, "utf8").split("\0").some(inScope);
          const rows = fs.existsSync(e.LEDGER)
              ? fs.readFileSync(e.LEDGER, "utf8").split("\n").filter(Boolean) : [];
          let firstScore = Infinity, ran = false, offReason = "";
          for (const l of rows) {
              let r;
              try { r = JSON.parse(l); } catch { continue; }
              if (!r || r.branch !== e.BRANCH) continue;
              if (r.kind === "score") { const t = Date.parse(r.ts); firstScore = Math.min(firstScore, Number.isNaN(t) ? -Infinity : t); }
              else if (r.kind === "blast" && r.status === "ran") ran = true;
              else if (r.kind === "blast" && r.status === "off" && String(r.reason || "").trim()) offReason = String(r.reason).replace(/\s+/g, " ").replace(/=/g, ":").trim();
          }
          const since = Date.parse(e.BLAST_GATE_SINCE);
          console.log(!touched || ran || Date.parse(e.MARKER_TS) < since || firstScore < since ? "ok"
              : offReason ? "off " + offReason : "missing");' 2>/dev/null || echo "error")
    fi
    rm -f "$_blastdiff"
    case "$blast_verdict" in
        ok) ;;
        off\ *)
            echo "clear-cr-marker: the blast-radius pass on this guard/gate diff was skipped by an off row: ${blast_verdict#off }" >&2
            clear_basis="${clear_basis:-} blast=off reason=${blast_verdict#off }" ;;
        missing)
            echo "clear-cr-marker: $branch changes a guard or gate file but has no blast-radius row — the /pr-check step 3.5 pass (scripts/cr/pr-check-ref/32-step3-reviewers.md) did not run. Refusing." >&2
            echo "  Run the pass, then record it: bash scripts/cr/ledger-append.sh blast --head $tip --duration-secs <s>" >&2
            echo "  To skip it, record why: bash scripts/cr/ledger-append.sh blast --head $tip --status off --reason \"<why>\"" >&2
            audit "REFUSED reason=missing-blast-radius branch=$branch sha=$tip"
            exit 14 ;;
        *)
            echo "clear-cr-marker: could not evaluate the blast-radius gate (diff ${marker_base:0:8}...${tip:0:8} or $ledger unreadable) — refusing closed." >&2
            audit "REFUSED reason=blast-radius-unreadable branch=$branch sha=$tip"
            exit 14 ;;
    esac
fi

cmt_count() {
    local _n _anchor="${HIMMEL_REPO:-}"
    case "$_anchor" in /*) ;; *) return 1 ;; esac
    _n=$(bash "$_anchor/scripts/lint/check-history-comments.sh" --range "$1" --tip "$tip" --count-comments) || return 1
    case "$_n" in ''|*[!0-9]*) return 1 ;; esac
    printf '%s' "$_n"
}
cmt_count_past_base() {
    local _from
    _from=$(git merge-tree --write-tree "$1" "$2") || _from="$1"
    cmt_count "${_from:-$1}"
}
if [ "$marker_lane" = "full" ]; then
    comments_verdict="error"
    cmt_rows=$(LEDGER="$ledger" BRANCH="$branch" MARKER_TS="$review_marker_ts" COMMENTS_GATE_SINCE="2026-11-07T00:00:00Z" node -e '
      const fs = require("fs"), e = process.env;
      if (Date.parse(e.MARKER_TS) < Date.parse(e.COMMENTS_GATE_SINCE)) { console.log("exempt"); process.exit(0); }
      console.log("gate");
      const rows = fs.existsSync(e.LEDGER) ? fs.readFileSync(e.LEDGER, "utf8").split("\n").filter(Boolean) : [];
      const out = [];
      for (const l of rows) {
          let r;
          try { r = JSON.parse(l); } catch { continue; }
          if (!r || r.kind !== "comments" || r.branch !== e.BRANCH) continue;
          const usable = r.status === "ok" ? Number.isInteger(r.count) && r.count >= 0
              : r.status === "off" && (r.reason === "codex-lane" || r.reason === "agent-not-loaded");
          if (!usable) continue;
          const clean = (s) => String(s || "-").replace(/\s+/g, "_").replace(/=/g, ":");
          out.push(clean(r.head) + " " + r.status + " " + clean(r.reason));
      }
      console.log(out.reverse().join("\n"));') || cmt_rows="error"
    cmt_basis=""
    case "${cmt_rows%%$'\n'*}" in
        exempt) comments_verdict="ok" ;;
        gate)
            cmt_tip_row="" cmt_earlier=""
            while IFS=' ' read -r _ch _cs _cr; do
                [ -n "$_ch" ] || continue
                case "$_ch" in *[!0-9a-fA-F]*) continue ;; esac
                if [ "${#_ch}" -ge 7 ] && [ "${tip#"$_ch"}" != "$tip" ]; then
                    [ -n "$cmt_tip_row" ] || cmt_tip_row="$_cs $_cr"
                else
                    cmt_earlier="$cmt_earlier$_ch $_cs $_cr"$'\n'
                fi
            done <<< "${cmt_rows#*$'\n'}"
            if [ -n "$cmt_tip_row" ]; then
                comments_verdict="ok"
                case "$cmt_tip_row" in
                    off\ *) cmt_basis=" comments=off reason=${cmt_tip_row#off }" ;;
                    *) cmt_basis=" comments=ok" ;;
                esac
            elif _cm_mb=$(git merge-base --end-of-options "$marker_base" "$tip") && _cm_n=$(cmt_count "$_cm_mb"); then
                if [ "$_cm_n" -eq 0 ]; then
                    comments_verdict="ok"
                else
                    comments_verdict="missing"
                    while IFS=' ' read -r _ch _cs _cr; do
                        [ -n "$_ch" ] || continue
                        comments_verdict="error"
                        _cm_full=$(git rev-parse --verify --quiet "$_ch^{commit}") || continue
                        git merge-base --is-ancestor "$_cm_full" "$tip" 2>/dev/null || continue
                        if _cm_n=$(cmt_count_past_base "$_cm_full" "$_cm_mb"); then
                            if [ "$_cm_n" -eq 0 ]; then
                                comments_verdict="ok"
                                case "$_cs" in
                                    off) cmt_basis=" comments=off reason=$_cr" ;;
                                    *) cmt_basis=" comments=ok" ;;
                                esac
                            else
                                comments_verdict="missing"
                            fi
                        fi
                        break
                    done <<< "$cmt_earlier"
                fi
            fi ;;
    esac
    case "$comments_verdict" in
        ok) clear_basis="${clear_basis:-}$cmt_basis" ;;
        missing)
            echo "clear-cr-marker: $branch adds code comments but has no comment-review row for them — the /pr-check step 3.7 review (scripts/cr/pr-check-ref/34-step3-comments.md) did not run. Refusing." >&2
            echo "  Run the review, then record it: bash scripts/cr/ledger-append.sh comments --head $tip --count <n> --status ok" >&2
            echo "  To skip it, record why: bash scripts/cr/ledger-append.sh comments --head $tip --status off --reason codex-lane|agent-not-loaded" >&2
            audit "REFUSED reason=missing-comment-review branch=$branch sha=$tip"
            exit 14 ;;
        *)
            echo "clear-cr-marker: could not evaluate the comment-review gate (the HIMMEL_REPO anchor's comment counter, the diff ${marker_base:0:8}...${tip:0:8}, or a comments row in $ledger is unusable) — refusing closed." >&2
            echo "  If the branch was rebased, earlier comments rows no longer resolve. Run the review, then record a row at the clearing head: bash scripts/cr/ledger-append.sh comments --head $tip --count <n> --status ok" >&2
            audit "REFUSED reason=comment-review-unreadable branch=$branch sha=$tip"
            exit 14 ;;
    esac
fi

# 4c. Branch-wide still-open gate. Gate 4b above only sees the
# TIP; a finding left unadjudicated (or un-re-raised after an `agreed`) at an
# EARLIER round head on this branch is still unresolved CR business. Run the
# SAME check the chief runs before promote/merge so the two verdicts can
# never drift apart.
#
# `review-round.sh promote` itself WRITES: any `agreed`-disposed row it finds
# is amended to verdict=fixed as part of computing still-open (coderabbitai,
# PR #743) — fine on a real run (a real run's whole job is to converge the
# ledger, and the chief's own pre-merge check makes this exact call), but
# `--dry-run`'s contract is "run every gate, report the verdict, never write".
# `review-round.sh promote --check` is the read-only form, used by --check-findings
# (gate_4c_promote above); --dry-run still skips the mutating call and does not
# preview this verdict, the ledger it amends being a single shared file other
# branches/workers append to concurrently.
if [ "$DRY_RUN" -eq 1 ]; then
    echo "clear-cr-marker: [dry-run] skipping the branch-wide still-open check — scripts/cr/review-round.sh promote amends the shared ledger as a side effect of checking, and --dry-run must never write. Run without --dry-run, or run 'scripts/cr/review-round.sh promote --branch $branch --head $tip' directly, for the branch-wide verdict." >&2
else
    gate_4c_promote ""
fi

# 5. Post-PR / pre-merge gate — when a PR already exists, the review threads and
# CI are evaluable, so they MUST also be green (operator). Pre-PR
# there is no PR to check: that is the marker's primary case, and gates 1-4 are
# the whole verdict.
# `gh` is REQUIRED from here on: without it we cannot tell "no PR yet"
# from "a PR exists whose CI I cannot read", and the only safe reading of an
# unknown PR state is a refusal. A missing tool must never silently downgrade
# the gate. Checked HERE, at first use, so the gates above (and the no-marker
# no-op) still work on a box without gh.
command -v gh >/dev/null 2>&1 || {
    echo "clear-cr-marker: required tool 'gh' not on PATH (cannot determine PR state) — refusing." >&2
    audit "REFUSED reason=no-gh branch=$branch sha=$tip"
    exit 11
}
# Resolve the PR by an EXPLICIT head-branch query, never `gh pr view "$branch"`
# (coderabbit): that form takes `<number> | <url> | <branch>` positionally, so a
# branch literally named "42" resolves to PR #42 — a DIFFERENT PR, whose CI
# would then certify this branch's gate. `--head` is unambiguous.
#
# Failure handling: an empty result from a SUCCESSFUL query is the
# real "no PR yet" state; a non-zero rc is an unreadable state and must refuse.
# Swallowing the error and reading empty as "no PR" would FAIL OPEN — a
# transient gh outage would skip the post-PR CI gate and clear unverified.
#
# `headRefOid` rides along with the number (coderabbit, public #468): check-ci.sh
# certifies the PR HEAD, but nothing here proved the PR head IS the SHA this
# marker certifies. A green PR whose head differs from $tip would satisfy this
# gate for a commit no critic reviewed. One extra --json field closes it.
pr_num=""
pr_head=""
pr_rc=0
# GraphQL budget preflight: this lookup is the first of the two
# GraphQL-spending steps here (check-ci.sh, below, is the second and runs its own
# preflight). When the shared budget is exhausted, wait for the reset — bounded
# by CLEAR_REVIEW_MARKER_BUDGET_WAIT (default 300 s) and a plain `sleep` (no sleep
# seam: the GATE INTEGRITY note above keeps this script's collaborators fixed) —
# rather than let the lookup fail into `pr-lookup-failed`. A reset beyond the
# bound refuses with the SAME exit 16 an unreadable PR state already gets, so
# no exit code changes meaning.
GHB_LIB="$SCRIPT_DIR/../lib/gh-graphql-budget.sh"
if [ -f "$GHB_LIB" ]; then
    # shellcheck source=scripts/lib/gh-graphql-budget.sh
    # shellcheck disable=SC1091  # sourced at runtime; checked standalone by pre-commit
    . "$GHB_LIB"
    if ! ghb_wait_for_budget "${CLEAR_REVIEW_MARKER_BUDGET_WAIT:-300}" sleep; then
        echo "clear-cr-marker: GitHub GraphQL budget exhausted beyond the ${CLEAR_REVIEW_MARKER_BUDGET_WAIT:-300}s bound — cannot read the PR state; refusing. Re-run after the reset." >&2
        audit "REFUSED reason=graphql-budget-exhausted branch=$branch sha=$tip"
        exit 16
    fi
fi
pr_lookup=$(gh pr list --head "$branch" --state open --json number,headRefOid \
    -q '.[] | "\(.number) \(.headRefOid)"' 2>&1) || pr_rc=$?
if [ "$pr_rc" -ne 0 ]; then
    echo "clear-cr-marker: cannot determine whether '$branch' has a PR (gh: ${pr_lookup:-<no output>}) — refusing. An unreadable PR state must not skip the CI gate." >&2
    audit "REFUSED reason=pr-lookup-failed branch=$branch gh_rc=$pr_rc"
    exit 16
fi
# A SUCCESSFUL call returning unexpected text must NOT be filtered down to
# "no PR" (coderabbit): stripping non-matching lines would silently take the
# pre-PR path and skip check-ci entirely. Empty output is the only valid no-PR
# result; anything that is neither blank nor a `<number> <full-sha>` pair is an
# unreadable state.
invalid_pr_lookup=$(printf '%s\n' "$pr_lookup" | grep -Ev '^[[:space:]]*$|^[0-9]+ [0-9a-f]{40}$' || true)
if [ -n "$invalid_pr_lookup" ]; then
    echo "clear-cr-marker: unexpected output from the PR lookup ($(printf '%s' "$invalid_pr_lookup" | head -1)) — refusing. An unreadable PR state must not skip the CI gate." >&2
    audit "REFUSED reason=invalid-pr-lookup branch=$branch"
    exit 16
fi
pr_lookup=$(printf '%s\n' "$pr_lookup" | grep -E '^[0-9]+ [0-9a-f]{40}$' || true)
pr_count=$(printf '%s' "$pr_lookup" | grep -c . || true)
if [ "${pr_count:-0}" -gt 1 ]; then
    echo "clear-cr-marker: '$branch' has ${pr_count} open PRs ($(printf '%s' "$pr_lookup" | awk '{print $1}' | tr '\n' ' ')) — ambiguous; refusing to guess which gates this marker." >&2
    audit "REFUSED reason=ambiguous-prs branch=$branch count=$pr_count"
    exit 16
fi
if [ "${pr_count:-0}" -eq 1 ]; then
    pr_num="${pr_lookup%% *}"
    pr_head="${pr_lookup##* }"
fi
if [ -n "$pr_num" ]; then
    # The certified SHA must be the code the PR actually proposes. check-ci.sh
    # reads the PR head, so a mismatch here means its verdict would certify a
    # commit this marker never covered.
    if [ "$pr_head" != "$tip" ]; then
        echo "clear-cr-marker: PR #$pr_num is at ${pr_head:0:8} but the marker certifies ${tip:0:8} — the PR does not propose the reviewed code. Push this HEAD (or re-run /pr-check on the PR head). Refusing." >&2
        audit "REFUSED reason=pr-head-mismatch branch=$branch pr=#$pr_num pr_head=$pr_head sha=$tip"
        exit 16
    fi
    if [ ! -f "$CHECK_CI" ]; then
        echo "clear-cr-marker: PR #$pr_num exists but check-ci.sh is missing at $CHECK_CI — cannot certify CI. Refusing." >&2
        audit "REFUSED reason=no-check-ci branch=$branch pr=#$pr_num"
        exit 16
    fi
    if [ "$carry_merge_forward" -eq 1 ] && [ "$DRY_RUN" -ne 1 ]; then
        if bash "$SCRIPT_DIR/ledger-append.sh" avail --branch "$branch" --head "$tip" --model claude --status ok \
            --detail "trivial-descendant of reviewed head $review_head (carried by clear-cr-marker)" >/dev/null 2>&1; then
            carry_row_written=1
        else
            echo "clear-cr-marker: WARNING: could not record the carry row for ${tip:0:8} before check-ci; its CR-FIRST check may hold." >&2
        fi
    fi
    ci_rc=0
    ci_capture=$(mktemp 2>/dev/null || true)
    if [ -n "$ci_capture" ]; then
        bash "$CHECK_CI" "$pr_num" | tee "$ci_capture"
        ci_rc=${PIPESTATUS[0]}
    else
        # Preserve the gate if capture setup fails; only the optional provenance
        # annotation is unavailable on this exceptional path.
        bash "$CHECK_CI" "$pr_num" || ci_rc=$?
    fi
    if [ "$ci_rc" -ne 0 ]; then
        [ -z "$ci_capture" ] || rm -f "$ci_capture"
        echo "clear-cr-marker: PR #$pr_num exists and its check-ci gate is not green (exit $ci_rc) — refusing. Address CI / unresolved threads, then re-run." >&2
        audit "REFUSED reason=ci-not-green branch=$branch pr=#$pr_num check_ci=$ci_rc"
        exit 16
    fi
    if [ -n "$ci_capture" ]; then
        carry_line=$(grep -F 'check-ci: FRESHNESS panel carry stale_anchor=' "$ci_capture" | tail -1 || true)
        rm -f "$ci_capture"
        if [ -n "$carry_line" ]; then
            # Test each key is PRESENT before extracting it: `${line#*key=}`
            # returns the WHOLE line when `key=` is absent, so a bare
            # extract-then-test would read a missing field as a non-empty
            # (garbage) value and write it into the durable audit line. The
            # `case` guards make the -n test below mean what it says.
            carry_stale=""; carry_responders=""; carry_models=""
            case "$carry_line" in *stale_anchor=*)
                carry_stale=${carry_line#*stale_anchor=}; carry_stale=${carry_stale%% *} ;;
            esac
            case "$carry_line" in *responders=*)
                carry_responders=${carry_line#*responders=}; carry_responders=${carry_responders%% *} ;;
            esac
            case "$carry_line" in *models=*)
                carry_models=${carry_line#*models=}; carry_models=${carry_models%% *} ;;
            esac
            if [ -n "$carry_stale" ] && [ -n "$carry_responders" ] && [ -n "$carry_models" ]; then
                carry_audit=" carry=freshness-panel stale_anchor=$carry_stale responders=$carry_responders models=$carry_models"
            fi
        fi
    fi
fi

if [ "$DRY_RUN" -eq 1 ]; then
    if [ "$stale_marker" -eq 1 ]; then
        audit "DRYRUN would-clear reason=stale-marker-superseded-by-ledger-at-tip branch=$branch marker_sha=$marker_sha tip=$tip responders=$responders${pr_num:+ pr=#$pr_num}"
    else
        audit "DRYRUN would-clear branch=$branch sha=$tip responders=$responders${pr_num:+ pr=#$pr_num}"
    fi
    echo "clear-cr-marker: [dry-run] gates passed — would clear the marker for $branch (${tip:0:8}). Not clearing."
    exit 0
fi

# ── The marker lock ───────────────────────────────────────────
# Re-validate IMMEDIATELY before deleting, INSIDE a branch-scoped lock the
# pre-push marker writer takes too. The gates above take real time — the gh
# lookup, and post-PR a full check-ci watch — and check-cr-before-push.sh
# rewrites this same branch-scoped file on every push. A push landing inside
# that window replaces the marker with one certifying a NEWER, unreviewed SHA;
# deleting that would open `gh pr create` for code no critic ever saw.
#
# Re-reading alone collapsed the window to the microseconds between the check
# and the unlink but was NOT mutual exclusion — a push in that final sliver
# still raced. The lock closes it: the writer cannot rewrite the marker between
# this re-validation and the `rm` because it must hold the same lock to write.
#
# The lock is taken HERE, not around the whole gate run: the gates are minutes
# long (check-ci watches CI), and blocking every push on this branch for that
# long would be a worse failure than the race it prevents. The critical section
# is read-validate-delete, which is sub-second plus one ls-remote.
#
# `flock` is absent on the Git Bash this repo targets, so the primitive is the
# repo's existing mkdir-based lock lib under its own namespace (see its
# NAMESPACE + TTL RECLAMATION headers).
#
# GATE INTEGRITY: REVIEW_MARKER_LOCK_WAIT_SECONDS tunes only how long this waits
# before REFUSING. Both directions fail closed — a shorter wait refuses sooner,
# a longer one waits longer — so unlike the ledger/check-ci/gh seams it cannot
# make this gate clear anything it would otherwise refuse. The TTL is a
# constant precisely because shortening IT would be the weakening direction.
LOCK_LIB="$SCRIPT_DIR/../lib/shared-branch-lock.sh"
MARKER_LOCK_TTL=300
case "${REVIEW_MARKER_LOCK_WAIT_SECONDS:-}" in
    ''|*[!0-9]*) marker_lock_wait=10 ;;
    *) marker_lock_wait="$REVIEW_MARKER_LOCK_WAIT_SECONDS" ;;
esac
marker_lock_held=0
# Set once the lock is held (see the re-check before the unlink below).
lock_owner=""
# shellcheck disable=SC2329,SC2317  # invoked via the EXIT trap installed below
release_marker_lock() {
    [ "$marker_lock_held" -eq 1 ] || return 0
    marker_lock_held=0
    # Never release a lock that was RECLAIMED from us -- that would delete the
    # current holder's lock and put two writers on the marker at once. The
    # release must therefore be conditional on the holder record, and it must
    # be so WITHOUT a check-then-release window of its own,
    # which is what release-if-owner provides.
    #
    # An EMPTY holder record has NO unconditional fallback: a
    # plain `release` is an rm, and with no record to compare there is no way
    # to tell OUR lock from a replacement holder's -- so the fallback deleted a
    # live lock exactly when the ownership evidence was missing. The acquire
    # path below refuses instead, so this leaves the lock for the TTL (or the
    # manual release it names) rather than guessing.
    [ -n "$lock_owner" ] || return 0
    _rml_rc=0
    SHARED_BRANCH_LOCK_NS=himmel-cr-marker bash "$LOCK_LIB" \
        release-if-owner "." "$branch" "$lock_owner" >/dev/null 2>&1 || _rml_rc=$?
    if [ "$_rml_rc" -eq 3 ]; then
        echo "clear-cr-marker: WARNING: the CR marker lock for '$branch' was reclaimed from this run — leaving the current holder's lock alone." >&2
    elif [ "$_rml_rc" -ne 0 ]; then
        echo "clear-cr-marker: WARNING: could not release the CR marker lock for '$branch' — the next writer reclaims it after ${MARKER_LOCK_TTL}s." >&2
    fi
    return 0
}
# Set while the marker is claimed by rename (see the unlink below). The claim
# empties the canonical path for the two syscalls between the rename and the
# delete-or-restore; dying in that window would leave the marker orphaned at
# the claim path and `gh pr create` silently OPEN for this branch forever.
# The restore is idempotent and runs on the way out.
marker_claim=""
# shellcheck disable=SC2329,SC2317  # invoked via the traps installed below
restore_marker_claim() {
    [ -n "$marker_claim" ] || return 0
    [ -e "$marker_claim" ] || return 0
    # ATOMIC create-if-absent, never a check-then-act: `ln` fails when the path
    # already exists, so a marker written while the path was free cannot be
    # clobbered by the restore — and such a marker is NEWER than this one.
    # The fallback for a filesystem without hard links is `set -C`, which makes
    # the redirect O_EXCL and so fails on an existing path too — a test
    # followed by `mv` was still check-then-act, and a marker created between
    # the two got overwritten.
    if ! ln "$marker_claim" "$marker" 2>/dev/null; then
        ( set -C; cat "$marker_claim" > "$marker" ) 2>/dev/null || true
    fi
    # Both atomic attempts can fail for two very different reasons, and the
    # claim must NOT be deleted unconditionally: if they
    # failed because the path is unwritable rather than occupied, the claim is
    # the ONLY copy of the certificate, and removing it opens `gh pr create`
    # on a REFUSAL path — the exact fail-open this ticket exists to close.
    if [ -e "$marker" ]; then
        # Occupied: the attempts failed because a NEWER marker landed. Ours is
        # stale, so dropping it is correct and the gate stays closed.
        rm -f "$marker_claim"
    elif mv "$marker_claim" "$marker" 2>/dev/null; then
        # Still absent: a filesystem error, not a race. `mv` is a last resort
        # and NOT create-if-absent, so it could in principle clobber a marker
        # landing in this instant — accepted deliberately, because the only
        # alternative here is no marker at all. A stale marker merely BLOCKS
        # `gh pr create`, which is the fail-CLOSED direction.
        :
    else
        # Even the last resort failed. Keep the claim: a certificate parked at
        # an odd path is recoverable, a deleted one is not.
        echo "clear-cr-marker: WARNING: could not restore the CR marker for '$branch' — the certificate is still on disk at $marker_claim, but $marker is EMPTY, so \`gh pr create\` is UNGATED for this branch until you move it back." >&2
    fi
    marker_claim=""
    return 0
}
# Every refusal below this point exits, so the release rides on EXIT rather
# than being repeated on each path (one of them would eventually be missed,
# and a leaked lock blocks pushes until the TTL). The marker goes back BEFORE
# the lock is released, so the writer this run excludes never observes the
# empty path. The signal traps exist because bash does NOT run an EXIT trap
# when it dies on an untrapped fatal signal, which is exactly the interruption
# that would make the claim window permanent.
trap 'restore_marker_claim; release_marker_lock' EXIT
trap 'restore_marker_claim; release_marker_lock; exit 130' INT
trap 'restore_marker_claim; release_marker_lock; exit 143' TERM
trap 'restore_marker_claim; release_marker_lock; exit 129' HUP

if [ ! -f "$LOCK_LIB" ]; then
    echo "clear-cr-marker: the branch-lock library is missing at $LOCK_LIB — refusing. Without mutual exclusion a concurrent push could replace this marker between the final check and the unlink." >&2
    audit "REFUSED reason=no-marker-lock-lib branch=$branch sha=$tip"
    exit 11
fi
lock_out=$(SHARED_BRANCH_LOCK_NS=himmel-cr-marker SHARED_BRANCH_LOCK_HOLDER_PID=$$ \
    bash "$LOCK_LIB" acquire-wait "." "$branch" "clear-cr-marker" "$marker_lock_wait" "$MARKER_LOCK_TTL" 2>&1)
lock_rc=$?
if [ -n "$lock_out" ]; then printf '%s\n' "$lock_out" >&2; fi
if [ "$lock_rc" -ne 0 ]; then
    echo "clear-cr-marker: another writer holds the CR marker lock for '$branch' (waited ${marker_lock_wait}s, lock rc=$lock_rc) — refusing. A push is rewriting this marker right now; let it finish, then re-run /pr-check." >&2
    audit "REFUSED reason=marker-lock-busy branch=$branch sha=$tip lock_rc=$lock_rc waited=$marker_lock_wait"
    exit 13
fi
marker_lock_held=1
# Our own holder record, re-checked before the unlink below. The TTL that stops
# a dead holder from wedging the branch forever cuts both ways: a critical
# section that outruns the TTL (a hung ls-remote) can be RECLAIMED under us,
# and then the writer we were excluding is running again. Comparing the holder
# record turns that into a refusal instead of a silent loss of exclusion.
lock_owner=$(SHARED_BRANCH_LOCK_NS=himmel-cr-marker bash "$LOCK_LIB" status "." "$branch" 2>/dev/null || true)
# An EMPTY record here is NOT "no holder" — status prints a fixed sentinel for
# an absent owner.json, so empty means the record itself could not be read: a
# zero-byte owner.json (acquire creates it by redirect and keeps rc 0 when the
# printf fails, e.g. ENOSPC), or a failed read. Accepting it would compare ""
# against "" at the pre-unlink re-check, which PASSES for any holder, real or
# replacement — the exclusion this lock provides would be asserted from no
# evidence at all. Refuse instead. The lock is deliberately NOT
# released on the way out: without a holder record a release cannot tell our
# lock from a replacement holder's, and deleting a live one is the two-writer
# failure this whole section exists to prevent.
if [ -z "$lock_owner" ]; then
    echo "clear-cr-marker: the CR marker lock for '$branch' was acquired but its holder record is EMPTY (zero-byte or unreadable owner.json) — refusing, because this run cannot prove it still holds the lock before unlinking. The lock is left in place; if nothing else is running, clear it with: SHARED_BRANCH_LOCK_NS=himmel-cr-marker bash scripts/lib/shared-branch-lock.sh release . '$branch'" >&2
    audit "REFUSED reason=marker-lock-owner-unreadable branch=$branch sha=$tip"
    exit 13
fi

now_sha=$(git rev-parse --verify "refs/heads/$branch" 2>/dev/null || true)
now_marker=$(awk -F' [|] ' '{gsub(/^[ \t]+|[ \t]+$/,"",$2); print $2; exit}' "$marker" 2>/dev/null || true)
now_marker_lane=$(awk -F' [|] ' '{gsub(/^[ \t]+|[ \t]+$/,"",$3); print $3; exit}' "$marker" 2>/dev/null || true)
now_marker_remote=$(awk -F' [|] ' '{gsub(/^[ \t]+|[ \t]+$/,"",$4); print $4; exit}' "$marker" 2>/dev/null || true)
now_marker_remote_ref=$(awk -F' [|] ' '{gsub(/^[ \t]+|[ \t]+$/,"",$5); print $5; exit}' "$marker" 2>/dev/null || true)
now_marker_endpoint=$(awk -F' [|] ' '{gsub(/^[ \t]+|[ \t]+$/,"",$6); print $6; exit}' "$marker" 2>/dev/null || true)
now_marker_base=$(awk -F' [|] ' '{gsub(/^[ \t]+|[ \t]+$/,"",$7); print $7; exit}' "$marker" 2>/dev/null || true)
# The LANE is part of the marker's identity, not decoration: it selected which
# review /pr-check ran. A marker reminted as docs-audit while the gates ran is
# a DIFFERENT obligation than the one this run certified, and the stale-marker
# fallback above (which refuses a stale docs-audit lane) never sees it because
# it read the lane before the gates. Checked FIRST so the lane change is what
# the refusal names when a push changed both fields.
if [ "$now_marker_lane" != "$marker_lane" ]; then
    echo "clear-cr-marker: the marker LANE changed while the gates ran ('$marker_lane' -> '${now_marker_lane:-none}') — refusing to clear a marker this run did not certify. The lane selects which review is owed; re-run /pr-check for the '${now_marker_lane:-none}' lane." >&2
    audit "REFUSED reason=raced-lane-changed branch=$branch validated_lane=$marker_lane now_lane=${now_marker_lane:-none} sha=$tip"
    exit 13
fi
if [ "$now_sha" != "$tip" ] || [ "$now_marker" != "$marker_sha" ] ||
   [ "$now_marker_remote" != "$marker_remote" ] || [ "$now_marker_remote_ref" != "$marker_remote_ref" ] ||
   [ "$now_marker_endpoint" != "$marker_endpoint" ] || [ "$now_marker_base" != "$marker_base" ]; then
    echo "clear-cr-marker: the branch or its marker changed while the gates ran (tip ${tip:0:8}->${now_sha:0:8}, marker ${marker_sha:0:8}->${now_marker:0:8}) — refusing to clear a marker this run did not certify. Re-run /pr-check on the new HEAD." >&2
    audit "REFUSED reason=raced-during-gate branch=$branch validated_sha=$tip now_sha=$now_sha now_marker=$now_marker"
    exit 13
fi
now_remote_head=$(resolve_marker_remote_head); now_rmh_rc=$?
if [ "$now_rmh_rc" -eq 2 ]; then
    echo "clear-cr-marker: the marker-bound remote timed out while the gates ran — refusing to clear. Re-run /pr-check when the remote is responsive." >&2
    audit "REFUSED reason=remote-raced-timeout branch=$branch remote=$marker_remote remote_ref=$marker_remote_ref"
    exit 13
elif [ "$now_rmh_rc" -ne 0 ]; then
    echo "clear-cr-marker: the marker-bound remote became unreadable while the gates ran — refusing to clear. Re-run /pr-check when the remote is available." >&2
    audit "REFUSED reason=remote-raced-unreadable branch=$branch remote=$marker_remote remote_ref=$marker_remote_ref"
    exit 13
fi
if [ "$now_remote_head" != "$tip" ]; then
    echo "clear-cr-marker: the marker-bound remote changed while the gates ran (${remote_head:0:8}->${now_remote_head:0:8}) — refusing to clear. Re-run /pr-check on the new remote head." >&2
    audit "REFUSED reason=remote-raced-during-gate branch=$branch validated_sha=$tip remote_head=$now_remote_head"
    exit 13
fi

# Last thing before the unlink: are we still the holder? (See lock_owner above.)
now_lock_owner=$(SHARED_BRANCH_LOCK_NS=himmel-cr-marker bash "$LOCK_LIB" status "." "$branch" 2>/dev/null || true)
if [ "$now_lock_owner" != "$lock_owner" ]; then
    echo "clear-cr-marker: the CR marker lock changed hands while the gates ran — this run no longer holds it, so a concurrent push may be rewriting the marker right now. Refusing to unlink. Re-run /pr-check." >&2
    audit "REFUSED reason=marker-lock-lost branch=$branch sha=$tip"
    exit 13
fi

# CLAIM, then delete. Everything above is still
# check-then-act: a verification followed by an unlink leaves a gap, and no
# lock closes it — a process starved past the TTL loses the lock between the
# two, and the resumed unlink would delete whatever marker is at the path by
# then. Renaming first removes the gap instead of narrowing it: the unlink
# operates on the bytes it claimed, so what is deleted is provably the marker
# this run certified, and a marker written concurrently lands at the now-free
# path and SURVIVES (a surviving marker only ever BLOCKS `gh pr create`, which
# is the fail-closed direction).
#
# The window the claim opens — the canonical path is empty between the rename
# and the delete-or-restore — is closed on the way out by restore_marker_claim
# above, on every exit path AND on INT/TERM/HUP.
_pending_claim="$marker.clearing.$$"
rm -f "$_pending_claim"
if ! mv "$marker" "$_pending_claim" 2>/dev/null; then
    echo "clear-cr-marker: failed to claim $marker for deletion (it vanished, or the rename failed) — refusing." >&2
    audit "REFUSED reason=marker-claim-failed branch=$branch sha=$tip"
    exit 12
fi
# Armed only now: before the rename there is nothing to put back, and after it
# every exit path — including the two refusals below and a fatal signal — must
# put the marker back rather than leave the gate open.
marker_claim="$_pending_claim"
claimed_content=$(cat "$marker_claim" 2>/dev/null || true)
if [ "$claimed_content" != "$marker_content" ]; then
    restore_marker_claim
    echo "clear-cr-marker: the marker was rewritten between this run's last check and the unlink — the certificate this run validated is not the one on disk. Refusing (nothing was deleted). Re-run /pr-check on the new HEAD." >&2
    audit "REFUSED reason=marker-content-changed branch=$branch sha=$tip"
    exit 13
fi
if ! rm -f "$marker_claim"; then
    # The claim survives, so the trap restores it: a marker this run could not
    # delete must stay pending, not vanish.
    echo "clear-cr-marker: failed to remove $marker_claim" >&2
    audit "REFUSED reason=rm-failed branch=$branch sha=$tip"
    exit 12
fi
# Deleted for real — disarm the restore.
marker_claim=""
if [ "$review_head" != "$tip" ] && [ "$carry_row_written" -ne 1 ]; then
    bash "$SCRIPT_DIR/ledger-append.sh" avail --branch "$branch" --head "$tip" --model claude --status ok \
        --detail "trivial-descendant of reviewed head $review_head (carried by clear-cr-marker)" >/dev/null 2>&1 \
        || echo "clear-cr-marker: WARNING: could not record the status=ok ledger row for ${tip:0:8}; ready-check item 4 will read it as missing." >&2
fi
if [ "$stale_marker" -eq 1 ]; then
    echo "clear-cr-marker: WARNING: stale marker ${marker_sha:0:8} cleared only because the ledger gates certified the current tip ${tip:0:8}." >&2
    audit "CLEARED reason=stale-marker-superseded-by-ledger-at-tip branch=$branch marker_sha=$marker_sha tip=$tip responders=$responders${pr_num:+ pr=#$pr_num}${carry_audit:-}${clear_basis:-}"
else
    audit "CLEARED branch=$branch sha=$tip responders=$responders${pr_num:+ pr=#$pr_num}${carry_audit:-}${clear_basis:-}"
fi
if [ "${cleared_via_floor:-0}" = "1" ]; then
    floor_clear_alert || true
    # Same prefix as the ordinary line (pr-check.md step 5 reports it verbatim),
    # then the part that differs: what actually certified this head.
    echo "clear-cr-marker: CR clean — marker cleared for $branch (${tip:0:8}) ON THE SAME-MODEL FLOOR: a context-free Claude floor review cleared it, NOT a cross-model critic (unlocked by ${exhausted_lanes:-none}). The shared-model blind spot is uncovered at this SHA — say so wherever this PR's review coverage is reported. Safe to gh pr create."
else
    echo "clear-cr-marker: CR clean — marker cleared for $branch (${tip:0:8}). Safe to gh pr create."
fi
exit 0
