#!/usr/bin/env bash
# shellcheck shell=bash extended-analysis=false
# scripts/handover/chief-kit/go.sh - write the chief's GO for one PR head
# The file IS the GO: merge-on-green.sh, run from a
# chief-spawned worker (HIMMEL_CONSOLE_LEG=1, exported by headed-arm-worker.sh),
# refuses with exit 17 unless <handover_root>/.locks/go/<pr>.<head sha> exists
# and carries head=<that sha> plus a mac= line: HMAC-SHA256 of
# nwo|pr|sha (plus the contract when --contract names one) under
# the key this script mints at ~/.config/himmel/go-hmac.key (see
# scripts/lib/go-gate.sh). A GO binds ONE head: a push after it needs a fresh GO.
# A himmel merge GO is also delivered to the PR's worker (below), so no second step is owed.
#
# Usage: go.sh [--contract yes|no] [--trust-reviewed <reviewer-id>] [--doc <chief doc>] [--no-deliver] [--pred-override "<reason>"] <pr-number> <full-40-hex-head-sha>
#        go.sh --fix-main-red <red-run-id> <pr-number> <full-40-hex-head-sha>
#        go.sh --repo <owner/repo> [--checkout <dir>] --trust-reviewed <judge-qid> <pr-number> <full-40-hex-head-sha>
# Prints the written path. It is the last stdout line. Re-running overwrites (idempotent) and
# delivers again.
#
# Delivery (a himmel merge GO, plain or --trust-reviewed; never a fork GO, a FIX-GO or
# --no-deliver): after the GO file and its verdict record are written, go-deliver.sh finds the
# PR's worker in the chief's fleet manifest and sends it `GO <pr> <sha> - merge with: ...`
# quoting its token by T3 thread message (t3-send.sh). The chief doc is --doc, else
# <root>/<user>/<bucket>/$HIMMEL_BUS_NAME.md; its manifest is <doc minus .md>.fleet.json; the
# worker is the last manifest row whose doc's newest READY or MERGED bullet names the PR; only
# a native or t3 worker is sent to (a t3 row's t3_thread, else the live session's name); the token is the chief doc's Live state span when usable, else
# the brief's RETASK line. Before the path, stdout carries one line:
#   SENT <pr> <head8> to <label> thread=<threadId>
#   NOT-SENT <pr> <head8> reason=<no-library|no-chief-doc|no-manifest|no-manifest-worker|
#            lane-<lane>|no-token <label>|no-session <label> (<n> live matches)|send-failed <why>>
# and after a no-session or bus-failed line, `SENDMESSAGE to=<session or worker doc stem> :: <msg>`
# for the chief to send by hand (the only printed line that carries the token). Delivery never
# changes the exit code and never refuses or undoes the GO: the file is written first.
# --doc and --no-deliver belong to a himmel merge GO: either with --repo or --fix-main-red is
# exit 2. go-batch.sh and auto-go.sh pass --no-deliver: they send themselves.
# Seams (tests): GO_DELIVER_SEND replaces t3-send.sh, GO_DELIVER_CENSUS the process census
# (a script printing claude_sessions rows).
#
# Every merge GO (not --fix-main-red) is also persisted as a signed verdict record
# through write-verdict.sh: <root>/<user>/<bucket>/verdicts/go-pr-<n>/chief-go-<head>.md,
# a qid no judge uses. It carries the deciding session's model and effort, from
# --model <id> / --effort <level> or the HIMMEL_VERDICT_MODEL / HIMMEL_VERDICT_EFFORT
# env (effort also CLAUDE_CODE_EFFORT_LEVEL), else `unknown`. Logging never blocks
# the GO: a failed record only warns on stderr.
#
# --fix-main-red: writes a FIX-GO instead of a GO - the chief's
# way to have merge-on-green.sh audit a PR as the fix of a red main (via=fix-go)
# without a forged `Fixes-main-red:` commit line. It is a separate
# file, .locks/go/fix-main-red.<pr>.<head>.<run>, signed over the repo, PR,
# head AND red run id under its own domain tag (go-gate.sh's go_fixred_gate), so
# it cannot be edited after signing and is useless once main's current red run
# is another one. It is not a merge GO: the ordinary GO is still needed.
# Mutually exclusive with --trust-reviewed.
#
# --trust-reviewed: a PR touching a CI trust path
# (scripts/ci/ci-trust-paths.txt, read from the default branch) merges through
# merge-on-green.sh only on a trust-reviewed GO. The id names the independent
# review and is written as a trust-reviewed= line INSIDE the mac (a separate
# domain tag, go-gate.sh's go_mac), so it cannot be added to, or edited in, a
# GO after signing. the id is the judge's qid, which must match
# [A-Za-z0-9][A-Za-z0-9._-]* (no colon), and go.sh refuses (exit 5) unless
# <root>/<user>/<bucket>/verdicts/<qid>/*.md rules GO on that exact head
# (go-gate.sh's go_trust_verdict holds the parse).
#
# --repo: the GO for a PR on a himmel adapter (a fork we own, listed with
# merge_allowed true in scripts/guardrails/himmel-adapters.json, read from the
# DEFAULT branch so a worktree edit cannot widen it) that merge-fork-pr.sh
# merges. The mac signs THAT repo, so the GO validates nowhere else. It replaces
# the himmel-only ready-check.sh below (ledger, trailers, coverage) with: the PR
# is OPEN at <head>, MERGEABLE and based on the entry's GO base (pin_branch when
# the row has one, else himmel_branch), and
# --trust-reviewed names a judge whose write-verdict.sh record rules GO on
# <head> for this PR - required, because that judge IS the review of a fork that
# has no reviewer or CI gate of its own.
# --repo also takes an operator-adopted repo (listed with merge_allowed true in
# scripts/guardrails/himmel-adopted.json, read the same way, go-gate.sh's
# go_adopted_entry): the PR must be based on that repo's default branch, and the
# judge's record must be written with write-verdict.sh --repo <owner/name>, so it
# lives under that repo's bucket and names that repo.
# The NO-GO order and delta reads (git) run in that repo's own checkout, found without a cd:
# --checkout <dir>, else the first checkout under HIMMEL_FORK_ROOTS (colon list, default the
# harness checkout's parent) whose origin names the repo, else the cwd. An unreadable
# --checkout is exit 10; so is a git read that fails in the checkout that was found.
#
# --contract yes|no: the merge contract of the merge this GO lets through - yes when the
# merge completes the ticket (merge-on-green.sh --jira-transition), no for a partial merge.
# A himmel merge GO needs it (ready-check.sh requires it by default: a keyed PR title
# and no contract is a refusal), because merge-on-green.sh refuses a contract-no merge whose
# PR body holds an owed line it cannot use (exit 26) and a GO must not be written for a
# merge that refuses. Not for --repo; optional for --fix-main-red, which runs ready-check.sh with --observe.
#
# every himmel GO, trust-reviewed or not, first runs this directory's
# ready-check.sh <pr> <head> and refuses (exit 4) unless
# it PASSes - head, CI, threads, the CR-ledger ok row at that head (check 4),
# trailers, ticket ids, coverage. The gated checkout is HIMMEL_REPO, else the
# primary checkout of this script's own tree, never the caller's cwd:
# ready-check.sh, cr-disposition.sh and the NO-GO reads run there, so go.sh gives
# the same answer from any directory.
#
# Exit codes:
#   0  written
#   1  handover root or gated checkout unresolvable (incl. an .env-configured root that is gone,
#      or a HIMMEL_REPO that is not an absolute path),
#      the GO key cannot be minted or read, or the write failed; also scripts/lib/go-gate.sh
#      failed to source or did not define chief_worker (fail closed - writing a GO
#      is sensitive enough that a broken shared lib must never read as "not a worker")
#   2  usage (arg count, non-digit PR, sha not exactly 40 lowercase hex, a malformed --trust-reviewed
#      id); also a relative-entry copy handed off (anchor-handoff.sh) and
#      refused - HIMMEL_REPO unset/empty, or the anchor carries no copy
#   3  refused: run from a chief-spawned worker (a judge included: "the judge is a worker"), since
#      a worker never writes its own GO, or from a chief relay - only the chief writes a GO
#   3  refused: an operator read-back is owed on the chief inbox (reply-readback.sh gate: an open
#      READ-BACK-OWED mark, or a CHIEF_NAME whose inbox cannot be resolved); confirm it, then re-run
#   4  refused: ready-check.sh did not PASS for <pr> at <head> (it exited 1); or --take-back unproven
#   5  refused: --trust-reviewed <qid> has no GO verdict for <head> (none carried over clean merges of main)
#   6  refused: --repo names no himmel adapter and no adopted repo with merge_allowed true
#   7  refused: --repo PR is not OPEN at <head>, MERGEABLE and on the adapter's GO base
#      (pin_branch when the row has one, else himmel_branch; an adopted repo: its default branch),
#      or is not CLEAN (checks green) with every review thread resolved
#   8  refused: ready-check computed `TRUST-PATH: yes` (the PR diff touches a path in
#      the default branch's scripts/ci/ci-trust-paths.txt) and this is a plain GO;
#      only --trust-reviewed <judge qid> may write it, as also without one `REFACTOR-PROOF: no` line. READY text is never read.
#   9  refused: cr-disposition.sh check found a deferred Critical or Important
#      finding on the PR's branch with no valid disposition at <head> (it exited 1)
#  10  refused: a NO-GO of the PR's branch was copied to the PR and stands (any GO but a fix-GO or --repo), or a branch record cannot be listed, read or copied; or --trust-reviewed <qid> has a real GO for <head> but a judge's NO-GO (any qid
#      of the PR) sits at or after <head> that its supersedes: lines do not name; or its only GO for <head> is a
#      `delta: no-op` verdict (write-verdict.sh --delta-noop) that go-gate.sh's
#      go_noop_carry refuses (no real GO at the chain's root, a NO-GO at or after
#      <head>, an over-long or cyclic chain) or delta-class.sh no longer classifies
#      every hop of its chain as `none` (a trust-path or judged-finding delta), or a hop is no clean merge of main, or a no-op record without `REFACTOR-PROOF: no`; or any
#      read error on that path, or an unresolvable verdict scope: a real judge must rule; also, with --repo, a --checkout <dir>
#      that is not a readable git checkout (the NO-GO order of a fork PR cannot be read there); or, for any GO but a fix-GO, a
#      judge's NO-GO for the PR at or after <head> that no newest signed real GO at <head> names in a supersedes: line
#      (go_head_nogo, read after ready-check), or a failed read of it; or an uncovered NO-GO at another head of the PR
#      (go_earlier_nogo, read just before it), or a NO-GO at a commit missing from the checkout: fetch that commit and run again
#  11  could not evaluate, nothing was judged, no GO: the PR's head branch was not read (asked only when a branch record exists), or ready-check.sh or cr-disposition.sh
#      check exited with anything but 0 or 1 (2, 3, 96, 124, 127, 137 ...: GitHub refused or
#      stalled, a tool is missing, a callee was cut), a read this script made (the repo name,
#      a --repo PR) was refused or stalled, or GO_DEADLINE cut the run before the GO (a quota
#      marker is left on a refused or stalled read, not on the cut). A cut AFTER the GO file is written is exit 0.
#  12  refused: a predecessor of a PR-title ticket is not done or unreadable (--pred-override records)
#  13  refused: --contract contradicts the PR text, a hold stands (a label, a merge-hold: line), a
#      judge for <head>, or for another head with no judge's GO since, has no verdict, or one of the three cannot be read
#
# GO_DEADLINE (whole seconds, default 570, 0 = none) bounds the whole run; the script re-runs
# itself under timeout, as ready-check.sh does.
#
# A relative entry (`bash scripts/handover/chief-kit/go.sh`, the worker
# profile's pre-approved literal) hands off to the HIMMEL_REPO anchor's own
# copy before anything else runs - same reasoning as
# merge-on-green.sh's own entry-script hand-off: a worker-writable worktree copy
# must never decide what its own GO writer does. An absolute entry (the
# chief's own invocation) is unaffected - see anchor-handoff.sh's header.
#
# Platform guard: POSIX bash 3.2+, same as headed-arm-worker.sh.
set -u
case "${BASH_SOURCE[0]}" in */*) _ah_d="${BASH_SOURCE[0]%/*}" ;; *) _ah_d=. ;; esac
. "$_ah_d/../../cr/anchor-handoff.sh" || exit 2
case "${BASH_SOURCE[0]}" in */*) _csg_dir="${BASH_SOURCE[0]%/*}" ;; *) _csg_dir=. ;; esac
_csg_lib="$_csg_dir/../../lib/chokepoint-seam-guard.sh"
# shellcheck source=scripts/lib/chokepoint-seam-guard.sh
# shellcheck disable=SC1091
if ! { [ -r "$_csg_lib" ] && . "$_csg_lib"; }; then
    echo "go.sh: cannot load $_csg_lib - refusing" >&2
    exit 96
fi
chokepoint_seam_guard scripts/handover/chief-kit/go.sh || exit 96


GH_READ="$(cd "$_csg_dir/../../lib" 2>/dev/null && pwd)/gh-read.sh"  # swallow-ok: a missing lib dir leaves no helper file, and the next line falls back to plain gh
[ -f "$GH_READ" ] || GH_READ=gh

usage() {
    echo "usage: go.sh [--model <id>] [--effort <level>] [--contract yes|no] [--trust-reviewed <reviewer-id>] [--doc <chief doc>] [--no-deliver] [--pred-override \"<reason>\"] <pr-number> <full-40-hex-head-sha>" >&2
    echo "       go.sh --fix-main-red <red-run-id> <pr-number> <full-40-hex-head-sha>" >&2
    echo "       go.sh --take-back <merged-pr> --why \"<one line>\" <reversal-pr> <full-40-hex-head-sha>" >&2
    echo "       go.sh --repo <owner/repo> [--checkout <dir>] --trust-reviewed <judge-qid> <pr-number> <full-40-hex-head-sha>" >&2
}

_GO_ARGV=("$@")
TRUST=""
TRUST_SET=0
FIXRUN=""
FIX_SET=0
FORK=""
FORK_SET=0
GO_MODEL=""
GO_MODEL_SET=0
GO_EFFORT=""
GO_EFFORT_SET=0
GO_THREAD_ID=""
GO_THREAD_ID_SET=0
GO_PROVIDER=""
GO_PROVIDER_SET=0
CONTRACT=""
CONTRACT_SET=0
CHECKOUT=""
CHECKOUT_SET=0
DELIVER_DOC=""
DELIVER_DOC_SET=0
NO_DELIVER=0
PRED_OVERRIDE=""
PRED_OVERRIDE_SET=0
TAKE=""
TAKE_SET=0
WHY_TAKE=""
while :; do
    case "${1:-}" in
        --doc)
            [ "$DELIVER_DOC_SET" -eq 0 ] || { usage; exit 2; }
            DELIVER_DOC="${2:-}"; DELIVER_DOC_SET=1
            shift 2 2>/dev/null || shift "$#" ;;
        --no-deliver)
            [ "$NO_DELIVER" -eq 0 ] || { usage; exit 2; }
            NO_DELIVER=1; shift ;;
        --pred-override)
            [ "$PRED_OVERRIDE_SET" -eq 0 ] || { usage; exit 2; }
            PRED_OVERRIDE="${2:-}"; PRED_OVERRIDE_SET=1
            shift 2 2>/dev/null || shift "$#" ;;
        --model)
            [ "$GO_MODEL_SET" -eq 0 ] || { usage; exit 2; }
            GO_MODEL="${2:-}"; GO_MODEL_SET=1
            shift 2 2>/dev/null || shift "$#" ;;
        --effort)
            [ "$GO_EFFORT_SET" -eq 0 ] || { usage; exit 2; }
            GO_EFFORT="${2:-}"; GO_EFFORT_SET=1
            shift 2 2>/dev/null || shift "$#" ;;
        --thread-id)
            [ "$GO_THREAD_ID_SET" -eq 0 ] || { usage; exit 2; }
            GO_THREAD_ID="${2:-}"; GO_THREAD_ID_SET=1
            shift 2 2>/dev/null || shift "$#" ;;
        --provider)
            [ "$GO_PROVIDER_SET" -eq 0 ] || { usage; exit 2; }
            GO_PROVIDER="${2:-}"; GO_PROVIDER_SET=1
            shift 2 2>/dev/null || shift "$#" ;;
        --contract)
            [ "$CONTRACT_SET" -eq 0 ] || { usage; exit 2; }
            CONTRACT="${2:-}"; CONTRACT_SET=1
            shift 2 2>/dev/null || shift "$#" ;;
        --trust-reviewed)
            [ "$TRUST_SET" -eq 0 ] || { usage; exit 2; }
            TRUST="${2:-}"; TRUST_SET=1
            shift 2 2>/dev/null || shift "$#" ;;
        --fix-main-red)
            [ "$FIX_SET" -eq 0 ] || { usage; exit 2; }
            FIXRUN="${2:-}"; FIX_SET=1
            shift 2 2>/dev/null || shift "$#" ;;
        --take-back)
            [ "$TAKE_SET" -eq 0 ] || { usage; exit 2; }
            TAKE="${2:-}"; TAKE_SET=1
            shift 2 2>/dev/null || shift "$#" ;;
        --why)
            WHY_TAKE="${2:-}"
            shift 2 2>/dev/null || shift "$#" ;;
        --repo)
            [ "$FORK_SET" -eq 0 ] || { usage; exit 2; }
            FORK="${2:-}"; FORK_SET=1
            shift 2 2>/dev/null || shift "$#" ;;
        --checkout)
            [ "$CHECKOUT_SET" -eq 0 ] || { usage; exit 2; }
            CHECKOUT="${2:-}"; CHECKOUT_SET=1
            shift 2 2>/dev/null || shift "$#" ;;
        *) break ;;
    esac
done
if [ "$#" -ne 2 ]; then
    usage
    exit 2
fi
PR="$1"; SHA="$2"
if [ "$TAKE_SET" -eq 1 ] || [ -n "$WHY_TAKE" ]; then
    if [ "$TAKE_SET" -eq 0 ] || ! [[ $TAKE =~ ^[1-9][0-9]*$ ]] || [ -z "${WHY_TAKE//[[:space:]]/}" ] || [[ $WHY_TAKE == *[$'\n\r']* ]] \
        || [ $((TRUST_SET + FIX_SET + FORK_SET + CONTRACT_SET + PRED_OVERRIDE_SET)) -ne 0 ]; then
        usage
        echo "go: --take-back needs the merged PR's number and --why \"<one line: why taken back and not repaired>\", and combines with no other form" >&2
        exit 2
    fi
fi
if { [ "$DELIVER_DOC_SET" -eq 1 ] || [ "$NO_DELIVER" -eq 1 ]; } && { [ "$FORK_SET" -eq 1 ] || [ "$FIX_SET" -eq 1 ]; }; then
    usage
    echo "go: --doc and --no-deliver belong to a himmel merge GO and cannot be combined with --repo or --fix-main-red" >&2
    exit 2
fi
if [ "$PRED_OVERRIDE_SET" -eq 1 ]; then
    if [ -z "${PRED_OVERRIDE//[[:space:]]/}" ] || [ "$NO_DELIVER" -eq 1 ] || [ "$FORK_SET" -eq 1 ] || [ "$FIX_SET" -eq 1 ]; then
        usage
        echo "go: --pred-override needs a reason and belongs to a himmel merge GO that delivers: it cannot be combined with --no-deliver, --repo or --fix-main-red" >&2
        exit 2
    fi
fi
if [ "$CONTRACT_SET" -eq 1 ]; then
    case "$CONTRACT" in
        yes|no) ;;
        *) usage; echo "go: --contract takes yes or no (got '$CONTRACT')" >&2; exit 2 ;;
    esac
    if [ "$FORK_SET" -eq 1 ]; then
        usage
        echo "go: --contract belongs to a himmel merge GO and cannot be combined with --repo" >&2
        exit 2
    fi
fi
if [ "$FIX_SET" -eq 1 ]; then
    case "$FIXRUN" in
        ''|0*|*[!0123456789]*)
            usage
            echo "go: --fix-main-red needs the red run's numeric id without a leading zero (got '$FIXRUN')" >&2
            exit 2 ;;
    esac
    if [ "$TRUST_SET" -eq 1 ]; then
        usage
        echo "go: --fix-main-red and --trust-reviewed are mutually exclusive" >&2
        exit 2
    fi
fi

if [ "$FORK_SET" -eq 1 ]; then
    case "$FORK" in
        */*/*|/*|*/|*[!A-Za-z0-9._/-]*|'') FORK_BAD=1 ;;
        */*) FORK_BAD=0 ;;
        *) FORK_BAD=1 ;;
    esac
    if [ "$FORK_BAD" -eq 1 ] || [ "$FIX_SET" -eq 1 ] || [ "$TRUST_SET" -eq 0 ]; then
        usage
        echo "go: --repo needs an owner/name and --trust-reviewed <judge-qid>, and excludes --fix-main-red (got '$FORK')" >&2
        exit 2
    fi
elif [ "$CHECKOUT_SET" -eq 1 ]; then
    usage
    echo "go: --checkout belongs to --repo (the checkout holding that repo's PR commits)" >&2
    exit 2
fi

case "$PR" in
    ''|0*|*[!0123456789]*)
        usage
        echo "go: pr-number must be digits without a leading zero (got '$PR')" >&2
        exit 2 ;;
esac
case "$SHA" in
    *[!0123456789abcdef]*) SHA_OK=0 ;;
    *) SHA_OK=1 ;;
esac
if [ "$SHA_OK" -ne 1 ] || [ "${#SHA}" -ne 40 ]; then
    usage
    echo "go: head sha must be the full 40-char lowercase hex sha (got '$SHA')" >&2
    exit 2
fi

HERE="$(cd "$(dirname "$0")" && pwd)"
unset -f go_pr_hold _go_pr_hold go_judge_pending go_judge_pending_holds 2>/dev/null || true

# chief_worker is the same shared predicate merge-on-green.sh and
# block-unresolved-cr-merge.sh enforce with - go.sh is the writer those two
# gate against, so it must use their exact rule, not a hand-rolled copy of it.
# Fail closed: this write is sensitive enough that a broken/missing shared lib
# must never be read as "not a worker".
unset -f agy_lane_role _go_agy_role_at _go_agy_role_ps _go_agy_kind _go_agy_exe _go_agy_env_has _go_agy_home_ok go_adapter_entry go_adopted_entry _go_harness_ref chief_worker go_gate _go_gate_verify go_trust_gate go_trust_id_ok go_trust_verdict go_verdict_line go_pr_qids go_noop_chain go_nogo_after go_noop_carry go_merge_only go_supersede_from_snap go_supersede_of go_newest_real_go _go_newest_real_go go_nogo_records go_nogo_cause go_record_sha256 go_header_lines go_supersede_entry_ok go_written_at go_verdict_snapshot go_verdict_mac_ok_text go_verdict_scope go_mac go_msg_mac go_verdict_mac go_verdict_mac_ok _go_sha256 go_key_file go_resolve_root _go_in_harness go_fixred_gate go_fixred_file go_fork_ready go_head_nogo go_covering_go go_protected_word go_head_go go_earlier_nogo go_nogo_pair _go_pr_records _go_real_go_at _go_scrub _go_no_scope _go_copy _go_same go_branch_records go_import_branch_nogos _go_branch_candidates 2>/dev/null || true
# shellcheck source=scripts/lib/go-gate.sh
# shellcheck disable=SC1091
if ! . "$HERE/../../lib/go-gate.sh" 2>/dev/null || ! . "$HERE/../../lib/go-head-nogo.sh" 2>/dev/null \
        || ! declare -F go_head_nogo >/dev/null 2>&1 || ! declare -F chief_worker >/dev/null 2>&1 \
        || ! declare -F go_covering_go >/dev/null 2>&1 || ! declare -F go_head_go >/dev/null 2>&1 \
        || ! declare -F go_earlier_nogo >/dev/null 2>&1 || ! declare -F go_nogo_pair >/dev/null 2>&1 \
        || ! declare -F go_mac >/dev/null 2>&1 || ! declare -F go_resolve_root >/dev/null 2>&1 \
        || ! declare -F go_trust_id_ok >/dev/null 2>&1 || ! declare -F go_trust_verdict >/dev/null 2>&1 \
        || ! declare -F go_verdict_scope >/dev/null 2>&1 || ! declare -F go_fixred_file >/dev/null 2>&1 \
        || ! declare -F go_adapter_entry >/dev/null 2>&1 || ! declare -F go_fork_ready >/dev/null 2>&1 \
        || ! declare -F go_adopted_entry >/dev/null 2>&1 || ! declare -F go_verdict_line >/dev/null 2>&1 \
        || ! declare -F go_pr_qids >/dev/null 2>&1 || ! declare -F go_noop_chain >/dev/null 2>&1 \
        || ! declare -F go_nogo_after >/dev/null 2>&1 || ! declare -F go_noop_carry >/dev/null 2>&1 || ! declare -F go_merge_only >/dev/null 2>&1 \
        || ! declare -F go_supersede_from_snap >/dev/null 2>&1 || ! declare -F go_supersede_of >/dev/null 2>&1 || ! declare -F go_newest_real_go >/dev/null 2>&1 \
        || ! declare -F go_nogo_records >/dev/null 2>&1 || ! declare -F go_nogo_cause >/dev/null 2>&1 \
        || ! declare -F go_record_sha256 >/dev/null 2>&1 || ! declare -F go_header_lines >/dev/null 2>&1 \
        || ! declare -F go_supersede_entry_ok >/dev/null 2>&1 || ! declare -F go_protected_word >/dev/null 2>&1 \
        || ! declare -F go_branch_records >/dev/null 2>&1 || ! declare -F go_import_branch_nogos >/dev/null 2>&1 \
        || ! declare -F go_judge_pending_holds >/dev/null 2>&1 \
        || ! declare -F _go_pr_hold >/dev/null 2>&1 || ! declare -F go_judge_pending >/dev/null 2>&1; then
    echo "go: cannot load scripts/lib/go-gate.sh - refusing (the chief-worker marker check must fail closed, not silently no-op)" >&2
    exit 1
fi
if [ "$TRUST_SET" -eq 1 ] && ! go_trust_id_ok "$TRUST"; then
    usage
    echo "go: --trust-reviewed needs a reviewer id of 1-128 chars from [A-Za-z0-9._:-] (got '$TRUST')" >&2
    exit 2
fi
if [ "$TRUST_SET" -eq 1 ]; then
    case "$TRUST" in
        go-pr-*)
            usage
            echo "go: --trust-reviewed cannot name a go-pr-* record: that namespace is a persisted chief GO, not a judge verdict (got '$TRUST')" >&2
            exit 2 ;;
    esac
fi
if chief_worker; then
    echo "go: refusing - this is a chief-spawned worker (HIMMEL_CONSOLE_LEG is set, or an Antigravity worker thread); only the chief writes a GO. Send READY to your chief and wait for GO." >&2
    exit 3
fi

case "$(printf '%s' "${HIMMEL_CONSOLE_RELAY:-}" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')" in
    ''|0|false|off|no) ;;
    *)
        echo "go: refusing - this is a chief relay (HIMMEL_CONSOLE_RELAY is set); only the chief writes a GO. Escalate the READY to your chief." >&2
        exit 3 ;;
esac

bash "$HERE/reply-readback.sh" gate || exit 3

_go_quota_report() {
    local tok="" bucket="" why=""
    [ -n "${1:-}" ] && [ -s "$1" ] || return 1
    read -r tok bucket why < "$1" 2>/dev/null || true  # read-sink-ok: our own mktemp refused file, never caller text; swallow-ok: a row without a newline still fills the fields; an empty file leaves why empty and returns 1 below
    [ -n "$why" ] || return 1
    # shellcheck disable=SC2031  # tok, bucket and why are read above in this function, not in a subshell
    (
        # shellcheck source=scripts/lib/gh-quota.sh
        # shellcheck disable=SC1091
        . "$HERE/../../lib/gh-quota.sh" 2>/dev/null || exit 0
        ghq_line "$tok" "$bucket" go.sh "$why" >&2
        ghq_mark_blocked "$PR" "$SHA" go.sh "$bucket" "$why"
    ) || true
    return 0
}

_go_descendants() {
    local c
    for c in $(pgrep -P "$1" 2>/dev/null); do printf '%s\n' "$c"; _go_descendants "$c"; done  # swallow-ok: no pgrep or no children lists nothing, and only the child itself is signalled
}
_go_stands() {
    local at
    gd_path=$(sed -n 1p "$gd_sent" 2>/dev/null) || gd_path=""  # swallow-ok: an unreadable sentinel reads as no GO written, which is exit 11 or 143
    at=$(sed -n 2p "$gd_sent" 2>/dev/null) || at=""  # swallow-ok: an unreadable sentinel reads as no GO written, which is exit 11 or 143
    [ -n "$gd_path" ] && [ -n "$at" ] && [ -f "$gd_path" ] && grep -qx "at=$at" "$gd_path" 2>/dev/null
}
# shellcheck disable=SC2329  # invoked by the TERM trap below, which shellcheck does not follow
_go_term() {
    local p kids pid="${gd_pid:-$!}"
    if [ -n "$pid" ]; then
        kids=$(_go_descendants "$pid")
        kill -TERM "$pid" 2>/dev/null
        wait "$pid" 2>/dev/null
        for p in $kids; do kill -TERM "$p" 2>/dev/null; done
    fi
    if _go_stands; then
        grep -qx printed "$gd_sent" 2>/dev/null || printf '%s\n' "$gd_path"
        echo "go: GO written before the cancel" >&2
        exit 0
    fi
    exit 143
}

if [ -z "${_GO_ARMED:-}" ]; then
    gd_s="${GO_DEADLINE:-570}"
    case "$gd_s" in ''|*[!0-9]*) gd_s=570 ;; esac
    gd_lim="deadline (GO_DEADLINE)"
    case "${_CHIEF_RELAY_UNTIL:-}" in
        ''|*[!0-9]*) ;;
        *)
            gd_left=$((10#$_CHIEF_RELAY_UNTIL - $(date +%s)))
            if [ "$gd_left" -gt -10 ]; then
                gd_left=$((gd_left - 30))
                if [ "$gd_left" -le 0 ]; then
                    echo "go: no verdict within the chief waiter's relay, it has no time left for a GO. Nothing was judged, no GO written; run it again." >&2
                    exit 11
                fi
                if [ "$gd_s" -eq 0 ] || [ "$gd_left" -lt "$gd_s" ]; then gd_s="$gd_left"; gd_lim="left in the chief waiter's relay"; fi
            fi ;;
    esac
    if [ "$gd_s" -gt 0 ]; then
        _TIMEOUT_BIN=""
        # shellcheck source=scripts/lib/timeout-bin.sh
        # shellcheck disable=SC1091
        . "$HERE/../../lib/timeout-bin.sh" 2>/dev/null || _TIMEOUT_BIN=""  # swallow-ok: an empty _TIMEOUT_BIN runs without the deadline, as ready-check.sh does
        gd_sent=""
        [ -z "$_TIMEOUT_BIN" ] || gd_sent=$(mktemp "${TMPDIR:-/tmp}/go-sentinel.XXXXXX" 2>/dev/null) || gd_sent=""  # swallow-ok: no sentinel runs go.sh unwrapped, as without a deadline
        if [ -n "$gd_sent" ]; then
            gd_rc=0
            gd_pid=""
            trap 'rm -f "$gd_sent"' EXIT
            trap '_go_term' TERM INT HUP
            _GO_ARMED=1 _GO_SENTINEL="$gd_sent" _GO_PARENT=$$ "$_TIMEOUT_BIN" -k 5 "$gd_s" bash "$0" "${_GO_ARGV[@]}" <&0 &
            gd_pid=$!
            wait "$gd_pid" || gd_rc=$?
            case "$gd_rc" in
                124|137)
                    if _go_stands; then
                        grep -qx printed "$gd_sent" 2>/dev/null || printf '%s\n' "$gd_path"
                        rm -f "$gd_sent"
                        exit 0
                    fi
                    rm -f "$gd_sent"
                    echo "go: no verdict within the ${gd_s} s ${gd_lim}; no GitHub read had timed out; the local work was slow or hung, or a GitHub read was still waiting. Nothing was judged, no GO written; run it again when the station is quieter." >&2
                    exit 11 ;;
            esac
            rm -f "$gd_sent"
            exit "$gd_rc"
        fi
    fi
fi
if [ -z "${_GO_ARMED:-}" ]; then
    unset _GO_SENTINEL _GO_PARENT
else
    case "${_GO_PARENT:-}" in ''|*[!0-9]*) unset _GO_PARENT ;; esac
    case "${_GO_SENTINEL:-}" in
        "${TMPDIR:-/tmp}"/go-sentinel.*)
            [ -f "$_GO_SENTINEL" ] && [ ! -L "$_GO_SENTINEL" ] && [ -O "$_GO_SENTINEL" ] || unset _GO_SENTINEL ;;
        *) unset _GO_SENTINEL ;;
    esac
fi
GO_REFUSED=$(mktemp "${TMPDIR:-/tmp}/go-refused.XXXXXX" 2>/dev/null) || GO_REFUSED=""  # swallow-ok: no file means no refused-read rows, and a failed read keeps its plain exit
GO_PRIOR_DIR=""
trap '[ -z "$GO_REFUSED" ] || rm -f "$GO_REFUSED"; [ -z "$GO_PRIOR_DIR" ] || rm -rf "$GO_PRIOR_DIR"' EXIT

# shellcheck source=scripts/lib/handover-path.sh
# shellcheck disable=SC1091
if ! . "$HERE/../../lib/handover-path.sh"; then
    echo "go: cannot load scripts/lib/handover-path.sh" >&2
    exit 1
fi
ANCHOR="$(cd "$HERE/../../.." && pwd)"
# shellcheck source=scripts/lib/gate-repo-resolver.sh
# shellcheck disable=SC1091
if ! . "$HERE/../../lib/gate-repo-resolver.sh"; then
    echo "go: cannot load scripts/lib/gate-repo-resolver.sh" >&2
    exit 1
fi
GATE_DIR=$(gate_repo_dir go "; no GO written" " - no GO written") || exit 1
if ! ROOT=$(go_resolve_root "$ANCHOR"); then
    echo "go: cannot resolve the handover root merge-on-green reads (HANDOVER_DIR, or the HANDOVER_DIR in $ANCHOR/.env, is not a directory) - no GO written" >&2
    exit 1
fi
if _go_in_harness "$ROOT" "$ANCHOR"; then
    echo "go: note - writing the GO under the harness repo's inline handovers/ ($ROOT): no external HANDOVER_DIR is configured, so this is Mode A" >&2
fi

if [ "$TAKE_SET" -eq 1 ]; then
    TAKE_OUT=$(TAKE_BACK_DIR="$GATE_DIR" bash "$HERE/../take-back.sh" prove "$TAKE" "$SHA") || {
        printf '%s\n' "$TAKE_OUT" >&2
        echo "go: refusing the take-back of PR #$TAKE by PR #$PR at $SHA (above). No GO written." >&2
        exit 4; }
    NWO=$(cd "$ANCHOR" && "$GH_READ" repo view --json nameWithOwner --jq .nameWithOwner) || NWO=""
    MAC=""
    if [ -n "$NWO" ] && go_key_ensure; then
        MAC=$(go_msg_mac himmel-go-takeback-v1 "$NWO|$PR|$SHA|$TAKE|$WHY_TAKE") || MAC=""
    fi
    [ -n "$MAC" ] || { echo "go: cannot sign (repo name or GO key unreadable). No GO written." >&2; exit 1; }
    DEST=$(go_takeback_file "$ROOT" "$PR" "$SHA")
    printf -v APPROVAL 'pr=%s\nhead=%s\ntake-back=%s\nwhy=%s\nmac=%s' "$PR" "$SHA" "$TAKE" "$WHY_TAKE" "$MAC"
    # shellcheck source=scripts/lib/prim.sh
    # shellcheck disable=SC1091
    if ! . "$HERE/../../lib/prim.sh" || ! mkdir -p "$ROOT/.locks/go" || ! atomic_write "$DEST" <<< "$APPROVAL"; then
        echo "go: could not write $DEST" >&2
        exit 1
    fi
    printf '%s\n' "$DEST"
    exit 0
fi

VREPO=""
if [ "$FORK_SET" -eq 1 ]; then
    if HBRANCH=$(go_adapter_entry "$ANCHOR" "$FORK"); then
        VREPO=$FORK
    else
        if ! ABRANCH=$(go_adopted_entry "$ANCHOR" "$FORK"); then
            echo "go: refusing the fork GO for $FORK PR #$PR - $HBRANCH $ABRANCH No GO written." >&2
            exit 6
        fi
        HBRANCH=$ABRANCH VREPO=$FORK
    fi
    FVIEW=$(GH_READ_REFUSED_FILE="$GO_REFUSED" "$GH_READ" pr view "$PR" --repo "$FORK" --json state,headRefOid,mergeable,baseRefName 2>/dev/null) || FVIEW=""
    FSTATE=$(printf '%s' "$FVIEW" | jq -r '"\(.state)|\(.headRefOid)|\(.mergeable)|\(.baseRefName)"' 2>/dev/null) || FSTATE=""
    if [ "$FSTATE" != "OPEN|$SHA|MERGEABLE|$HBRANCH" ]; then
        if [ -z "$FVIEW" ] && _go_quota_report "$GO_REFUSED"; then
            echo "go: could not evaluate the fork GO for $FORK PR #$PR - the PR read was refused or stalled, so nothing was judged. No GO written." >&2
            exit 11
        fi
        echo "go: refusing the fork GO for $FORK PR #$PR - it must be OPEN at $SHA, MERGEABLE and based on $HBRANCH (state|head|mergeable|base read: '$FSTATE'). No GO written." >&2
        exit 7
    fi
    if ! REASON=$(GH_READ_REFUSED_FILE="$GO_REFUSED" GH="${GH:-$GH_READ}" go_fork_ready "$FORK" "$PR"); then
        if _go_quota_report "$GO_REFUSED"; then
            echo "go: could not evaluate the fork GO for $FORK PR #$PR - a read was refused or stalled, so nothing was judged. No GO written." >&2
            exit 11
        fi
        echo "go: refusing the fork GO for $FORK PR #$PR - $REASON No GO written." >&2
        exit 7
    fi
fi

# a trust-reviewed GO only on the named judge's GO verdict for
# this exact head (go_trust_verdict parses it, failing closed). and
# for this PR - a verdict that names another PR, or none, refuses. An adopted
# repo's verdict must also name that repo.
# The checkout holding the PR's commits, where the NO-GO order and delta reads below ask git.
# A himmel PR: the gated checkout. --repo: --checkout <dir>, else the first checkout whose origin names
# $FORK under HIMMEL_FORK_ROOTS (colon list, default the harness checkout's parent) or the
# cwd, preferring one that holds $SHA, else the cwd - where a git read that fails refuses (exit 10).
# git-env-ok: every git call in this block runs in a subshell that unsets GIT_DIR, GIT_WORK_TREE, GIT_COMMON_DIR and GIT_INDEX_FILE first
GITDIR=$GATE_DIR
if [ "$CHECKOUT_SET" -eq 1 ]; then
    if ! (unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE; git -C "$CHECKOUT" rev-parse --git-dir) >/dev/null 2>&1; then
        echo "go: --checkout '$CHECKOUT' is not a readable git checkout, so the NO-GO order of the fork PR cannot be read. No GO written." >&2
        exit 10
    fi
    GITDIR=$(cd "$CHECKOUT" && pwd)
elif [ "$FORK_SET" -eq 1 ]; then
    _gfc_want=$(printf '%s' "$FORK" | tr '[:upper:]' '[:lower:]') _gfc_first="" _gfc_has=""
    _gfc_try() {
        local u
        u=$( (unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE; git -C "$1" remote get-url origin) 2>/dev/null) || return 0  # swallow-ok: a directory with no origin is not a candidate, the scan moves on
        u=$(printf '%s' "$u" | sed -E 's#^(https?://[^/]+/|git@[^:]+:|ssh://git@[^/]+/)##; s#\.git/?$##' | tr '[:upper:]' '[:lower:]')
        [ "$u" = "$_gfc_want" ] || return 0
        [ -n "$_gfc_first" ] || _gfc_first=$1
        [ -n "$_gfc_has" ] || { (unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE; git -C "$1" cat-file -e "$SHA^{commit}") 2>/dev/null && _gfc_has=$1; }
        return 0
    }
    _gfc_try "$PWD"
    _gfc_rest="${HIMMEL_FORK_ROOTS:-$(dirname "$ANCHOR")}:"
    while [ -n "$_gfc_rest" ]; do
        _gfc_root=${_gfc_rest%%:*}; _gfc_rest=${_gfc_rest#*:}
        [ -d "$_gfc_root" ] || continue
        for _gfc_d in "$_gfc_root"/*/; do
            [ -d "$_gfc_d" ] && _gfc_try "${_gfc_d%/}"
        done
    done
    GITDIR=${_gfc_has:-${_gfc_first:-$PWD}}
fi

_go_header_field() { sed -n "s/^$1: //p" <<< "$2" | head -n 1; }
_go_bound_header() {
    local header
    ! grep -qE '^delta-(scope|from): ' <<< "$1" || return 1
    header=$(printf '%s' "$1" | go_header_lines /dev/stdin) || return 1
    [ "$(sed -n '/^pr:/p' <<< "$header")" = "pr: $PR" ] \
        && [ "$(sed -n '/^repo:/p' <<< "$header")" = "${VREPO:+repo: $VREPO}" ] || return 1
    printf '%s\n' "$header"
}
_go_strong_snapshot() {
    local header model effort prov cls
    header=$(_go_bound_header "$1") || return 1
    model=$(_go_header_field model "$header") effort=$(_go_header_field effort "$header") prov=$(_go_header_field provider "$header")
    if [ -z "$prov" ]; then
        case "$model" in claude-*|opus|sonnet|fable|haiku) prov=anthropic ;; esac
    fi
    [ -n "$prov" ] && [ -n "$model" ] && [ -n "$effort" ] || return 1
    cls=$(node "$HERE/../../lib/judge-calibration.mjs" class "$prov" "$model" "$effort" </dev/null 2>/dev/null) || return 1  # swallow-ok: an unreadable class reads as not strong and refuses the GO
    case "$cls" in deep|top) ;; *) return 1 ;; esac
    go_check_verdict_route "$1" "$ANCHOR" "$2" "$3" "" "$GITDIR" full-floor "$(go_protected_word "$GITDIR" "$ANCHOR" "$SHA")" </dev/null >/dev/null 2>&1
}
_go_evidence_dir() {
    local s
    . "$HERE/../../lib/himmel-tmp.sh" || return 1
    s=$(himmel_judge_scratch_root) && [ -n "$s" ] || return 1
    [ -d "$s" ] || { (umask 077; mkdir -p "${s%/*}") && { { mkdir -m 700 "$s" && chmod g-s "$s"; } || [ -d "$s" ]; }; } 2>/dev/null || return 1
    mktemp -d "$s/$1.XXXXXX" # prim-ok: write-verdict.sh takes evidence only from the judge scratch root
}

_go_carry_merge() {
    local scope f line judged evd out
    scope=$(go_verdict_scope "$ANCHOR" "") || return 0
    ! grep -qrF "for head \`$SHA\`" "$ROOT/$scope/verdicts/$TRUST" 2>/dev/null || return 0 # swallow-ok: an unreadable or absent directory is refused by go_trust_verdict below
    for f in "$ROOT/$scope/verdicts/$TRUST"/*.md; do
        [ -f "$f" ] || continue
        line=$(go_verdict_line "$f") || return 0
        # shellcheck disable=SC2016
        judged=$(sed -nE 's/^\*\*GO\*\* for head `([0-9a-f]{40})`\.?$/\1/p' <<< "$line")
        [ -n "$judged" ] || continue
        go_merge_only "$GITDIR" "$judged" "$SHA" || continue
        { go_verdict_snapshot "$f" && _go_strong_snapshot "$GO_VERDICT_SNAP" "$judged" "$TRUST"; } || continue
        if ! evd=$(_go_evidence_dir go-carry); then
            echo "go: no automatic carry: the judge scratch root was refused or unwritable (set HIMMEL_TMP_ROOT to a disk directory)" >&2
            return 0
        fi
        if printf 'only clean merges of main separate %s from %s, so the GO of %s carries.\n' "$judged" "$SHA" "$TRUST" > "$evd/evidence.md" \
            && out=$(cd "$GITDIR" && bash "$HERE/write-verdict.sh" "$TRUST" GO "$SHA" --pr "$PR" --delta-noop "$judged" --evidence-file "$evd/evidence.md" --model go-carry --effort script 2>&1); then
            rm -rf "$evd"
            return 0
        fi
        rm -rf "$evd"
        echo "go: no automatic carry from ${judged:0:8}: ${out:-cannot write the evidence}" >&2
    done
}

if [ "$TRUST_SET" -eq 1 ] && [ "$FIX_SET" -eq 0 ] && [ -z "$VREPO" ]; then
    _go_carry_merge
fi

if [ "$TRUST_SET" -eq 1 ]; then
    trust_rc=0
    REASON=$(go_trust_verdict "$ROOT" "$TRUST" "$SHA" "$ANCHOR" "$PR" "$VREPO" "$GITDIR") || trust_rc=$?
    if [ "$trust_rc" -ne 0 ]; then
        echo "go: refusing the trust-reviewed GO for PR #$PR at $SHA - $REASON No GO written." >&2
        [ "$trust_rc" -ne 3 ] || exit 10
        exit 5
    fi
fi

# a `delta: no-op` verdict (write-verdict.sh --delta-noop) stands in for a judge only
# while go-gate.sh's go_noop_carry (the one carry rule auto-go.sh runs too) holds and
# the delta of every hop of its chain is still a clean merge of main that classifies none. A real GO at the head is
# vetoed by any judge's NO-GO at or after it (go_nogo_after). The PR's commits are read
# in $GITDIR, where delta-class.sh reads them too; a trust or finding delta, a NO-GO
# or any read error refuses: it needs a real judge.
if [ "$TRUST_SET" -eq 1 ]; then
    REAL=0 NOOP=0 REAL_STRONG=0
    if ! NSCOPE=$(go_verdict_scope "$ANCHOR" "$VREPO"); then
        echo "go: refusing the trust-reviewed GO for PR #$PR at $SHA - the verdict scope could not be resolved, so whether its verdict is a delta no-op cannot be checked. No GO written." >&2
        exit 10
    fi
    NVD="$ROOT/$NSCOPE/verdicts"
    for vf in "$NVD/$TRUST"/*.md; do
        [ -f "$vf" ] || continue
        if ! go_verdict_snapshot "$vf" || ! RL=$(printf '%s' "$GO_VERDICT_SNAP" | go_verdict_line /dev/stdin); then
            echo "go: refusing the trust-reviewed GO for PR #$PR at $SHA - cannot read the verdict $vf, so whether it is a delta no-op cannot be checked. No GO written." >&2
            exit 10
        fi
        SNAP=$GO_VERDICT_SNAP
        # shellcheck disable=SC2016  # the backticks are the verdict line's literal text
        case "$RL" in '**GO** for head `'"$SHA"'`'|'**GO** for head `'"$SHA"'`.') ;; *) continue ;; esac
        go_verdict_mac_ok_text "$SNAP" "$NSCOPE" "$TRUST" "$(basename "$vf" .md)" || continue
        if grep -qxE "delta: no-op"$'\r'"?" <<< "$SNAP"; then
            NOOP=1
            continue
        fi
        _go_bound_header "$SNAP" >/dev/null || continue
        REAL=1
        if _go_strong_snapshot "$SNAP" "$SHA" "$TRUST"; then REAL_STRONG=1; fi
    done
    if [ "$REAL" -eq 0 ] && [ "$NOOP" -eq 0 ]; then
        echo "go: refusing the trust-reviewed GO for PR #$PR at $SHA - no signed verdict for this head survives a second read, so its verdict is not from a strong-class (deep or top) judge. No GO written." >&2
        exit 10
    fi
    SUPERSEDED=""
    if [ "$REAL" -eq 1 ] && [ "$REAL_STRONG" -eq 0 ]; then
        if ! QIDS=$(go_pr_qids "$NVD" "$PR" "$SHA"); then
            echo "go: refusing the trust-reviewed GO for PR #$PR at $SHA - cannot list the PR's verdict qids to find an earlier strong GO: $QIDS. No GO written." >&2
            exit 10
        fi
        # prim-ok: a private scratch directory under TMPDIR, removed by the EXIT trap
        if ! GO_PRIOR_DIR=$(if [ -n "${TMPDIR:-}" ]; then mktemp -d "$TMPDIR/go-prior.XXXXXX"; else . "$HERE/../../lib/himmel-tmp.sh" && himmel_tmp_mkdir go-prior; fi); then
            echo "go: refusing the trust-reviewed GO for PR #$PR at $SHA - cannot make a scratch directory to look for an earlier strong GO, so its verdict is not from a strong-class (deep or top) judge. No GO written." >&2
            exit 10
        fi
        PRIORS="" NSNAP=0
        for Q in $QIDS; do
            case "$Q" in lane-pr*) continue ;; esac
            for vf in "$NVD/$Q"/*.md; do
                if [ ! -f "$vf" ] || ! go_verdict_snapshot "$vf"; then continue; fi
                SNAP=$GO_VERDICT_SNAP
                ! grep -qxE "delta: no-op"$'\r'"?" <<< "$SNAP" || continue
                VL=$(printf '%s' "$SNAP" | go_verdict_line /dev/stdin) || continue
                # shellcheck disable=SC2016  # the backticks are the verdict line's literal text
                VH=$(sed -nE 's/^\*\*(GO|NO-GO)\*\* for head `([0-9a-f]{40})`\.?$/\2/p' <<< "$VL")
                [ -n "$VH" ] && [ "$VH" != "$SHA" ] || continue
                NSNAP=$((NSNAP + 1))
                if ! mkdir -p "$GO_PRIOR_DIR/$Q/$VH" || ! printf '%s' "$SNAP" > "$GO_PRIOR_DIR/$Q/$VH/$NSNAP.md"; then continue; fi
                case "$VL" in '**GO** '*) ;; *) continue ;; esac
                go_verdict_mac_ok_text "$SNAP" "$NSCOPE" "$Q" "$(basename "$vf" .md)" || continue
                _go_strong_snapshot "$SNAP" "$VH" "$Q" || continue
                PRIORS="$PRIORS $VH:$Q"
            done
        done
        DELTA_OK=0
        for PAIR in $PRIORS; do
            PH=${PAIR%%:*} VFILES=()
            for vf in "$GO_PRIOR_DIR/${PAIR#*:}/$PH"/*.md; do VFILES+=(--verdict-file "$vf"); done
            DC=$(cd "$GITDIR" && bash "$HERE/delta-class.sh" "${VFILES[@]}" "$PH" "$SHA" 2>/dev/null) || DC=trust  # swallow-ok: a failed classifier reads as trust, which carries nothing
            case "$DC" in finding|none) DELTA_OK=1; break ;; esac
        done
        if [ "$DELTA_OK" -ne 1 ]; then
            echo "go: refusing the trust-reviewed GO for PR #$PR at $SHA - its real verdict is not from a strong-class (deep or top) judge and no earlier strong-class GO gives a delta that delta-class.sh classifies finding or none (a first judge or a trust delta keeps the strong tier). A non-Claude record needs its provider: line. No GO written." >&2
            exit 10
        fi
    fi
    if [ "$REAL" -eq 1 ]; then
        if ! SUP=$(go_supersede_of "$NVD/$TRUST" "$SHA" "$NSCOPE"); then
            echo "go: refusing the trust-reviewed GO for PR #$PR at $SHA - cannot read what the GO supersedes: $SUP. No GO written." >&2
            exit 10
        fi
        if ! WHY=$(go_nogo_after "$NVD" "$PR" "$GITDIR" "$SHA" "$SUP" "$NSCOPE"); then
            echo "go: refusing the trust-reviewed GO for PR #$PR at $SHA - $WHY. No GO written." >&2
            exit 10
        fi
        SUPERSEDED=$WHY
    elif [ "$NOOP" -eq 1 ]; then
        if ! WHY=$(go_noop_carry "$NVD" "$TRUST" "$PR" "$GITDIR" "$SHA" "$ROOT" "$ANCHOR" "$VREPO"); then
            echo "go: refusing the trust-reviewed GO for PR #$PR at $SHA - its only verdict is a delta no-op that may not carry: $WHY. No GO written." >&2
            exit 10
        fi
        SUPERSEDED=$WHY
    fi
    while read -r SW SQ SN SH ST; do
        [ "$SW" = superseded ] || continue
        echo "go: NO-GO of $SQ ($SN) at ${SH:0:8} superseded by $TRUST (written $ST)" >&2
    done <<< "$SUPERSEDED"
fi

RC_ARGS=(--observe)
[ "$FIX_SET" -eq 1 ] || RC_ARGS=(--require-contract)
[ "$CONTRACT_SET" -eq 0 ] || RC_ARGS+=(--contract "$CONTRACT")
READY_OUT="" READY_RC=0
if [ "$FORK_SET" -eq 0 ]; then
    READY_OUT=$(cd "$GATE_DIR" && READY_CHECK_LIVE_VERIFY=0 bash "$HERE/ready-check.sh" "${RC_ARGS[@]}" "$PR" "$SHA" 2>&1) || READY_RC=$?
    case "$READY_RC" in
        0) ;;
        1)
            printf '%s\n' "$READY_OUT" >&2
            echo "go: refusing - ready-check.sh did not PASS for PR #$PR at $SHA (above); fix what it names, re-run /pr-check for a new head, then re-run go.sh. No GO written." >&2
            exit 4 ;;
        *)
            printf '%s\n' "$READY_OUT" >&2
            echo "go: could not evaluate PR #$PR at $SHA - ready-check.sh exited $READY_RC (above), so nothing was judged. Re-run go.sh when the cause named above is gone; a quota refusal wakes the waiter. No GO written." >&2
            exit 11 ;;
    esac
fi

if [ "$FORK_SET" -eq 0 ] && [ "$TRUST_SET" -eq 0 ] && [ "$FIX_SET" -eq 0 ] \
   && printf '%s\n' "$READY_OUT" | grep -qx 'TRUST-PATH: yes'; then
    echo "go: refusing the plain GO for PR #$PR at $SHA - ready-check computed TRUST-PATH: yes (the diff touches a CI trust path). Have an independent judge rule GO on this head, then run: go.sh --trust-reviewed <judge qid> $PR $SHA. No GO written." >&2
    exit 8
fi

if [ "$FORK_SET" -eq 0 ] && [ "$FIX_SET" -eq 0 ]; then
    RPROOF=$(printf '%s\n' "$READY_OUT" | grep '^REFACTOR-PROOF:') || RPROOF=""
    if [ "$RPROOF" != "REFACTOR-PROOF: no" ]; then
        if [ "$TRUST_SET" -eq 0 ]; then
            echo "go: refusing the plain GO for PR #$PR at $SHA - ready-check did not print exactly one line 'REFACTOR-PROOF: no' (a refactoring proof always takes a judge, and so does one that could not be ruled out; see its NOTE lines). Have an independent judge rule GO on this head, then run: go.sh --trust-reviewed <judge qid> $PR $SHA. No GO written." >&2
            exit 8
        elif [ "$REAL" -ne 1 ]; then
            echo "go: refusing the trust-reviewed GO for PR #$PR at $SHA - ready-check did not say 'REFACTOR-PROOF: no' and the only verdict of $TRUST at this head is a delta no-op record: a judge must rule on this very version. No GO written." >&2
            exit 10
        fi
    fi
fi

if [ "$FORK_SET" -eq 0 ] && [ "$FIX_SET" -eq 0 ]; then
    DTRUST=no
    printf '%s\n' "$READY_OUT" | grep -qx 'TRUST-PATH: yes' && DTRUST=yes
    DISP_RC=0
    DISP_OUT=$(cd "$GATE_DIR" && bash "$HERE/cr-disposition.sh" check "$PR" "$SHA" --trust-path "$DTRUST" 2>&1) || DISP_RC=$?
    case "$DISP_RC" in
        0) ;;
        1)
            printf '%s\n' "$DISP_OUT" >&2
            echo "go: refusing the GO for PR #$PR at $SHA - a Critical or Important finding has no valid disposition (above). A judge (or the chief, for an Important off a trust path) records one with cr-disposition.sh record, or the PR fixes it. A pushback needs a judge GO at this head ruling '<id>@<head> pushback-upheld' or 'pushback-fixed'. No GO written." >&2
            exit 9 ;;
        *)
            printf '%s\n' "$DISP_OUT" >&2
            echo "go: could not evaluate PR #$PR at $SHA - cr-disposition.sh check exited $DISP_RC (above), so no finding was judged. Re-run go.sh when GitHub answers; a quota refusal wakes the waiter. No GO written." >&2
            exit 11 ;;
    esac
fi

if [ "$FIX_SET" -eq 0 ]; then
    if ! HSCOPE=$(go_verdict_scope "$ANCHOR" "$VREPO"); then
        echo "go: refusing the GO for PR #$PR at $SHA - the verdict scope could not be resolved, so a judge's NO-GO at this head cannot be ruled out. No GO written." >&2
        exit 10
    fi
fi

NWO=$(cd "$ANCHOR" && GH_READ_REFUSED_FILE="$GO_REFUSED" "$GH_READ" repo view --json nameWithOwner --jq .nameWithOwner 2>/dev/null) || NWO=""
[ "$FORK_SET" -eq 0 ] || [ -z "$NWO" ] || NWO="$FORK"
if [ -z "$NWO" ]; then
    if _go_quota_report "$GO_REFUSED"; then
        echo "go: could not evaluate PR #$PR at $SHA - the repo name read (gh repo view) was refused or stalled, so nothing was judged. No GO written." >&2
        exit 11
    fi
    echo "go: cannot resolve this repo's owner/name (gh repo view failed) - no GO written; the mac binds the repo" >&2
    exit 1
fi

_go_refuse13() {
    echo "go: refusing the GO for PR #$PR at $SHA - $1. No GO written." >&2
    [ -z "${2:-}" ] || printf '    %s\n' "$2" >&2
    exit 13
}
_go_unread13() {
    if _go_quota_report "$GO_REFUSED"; then
        echo "go: could not evaluate PR #$PR at $SHA - the GitHub read for the contract or the hold was refused or stalled, so nothing was judged. No GO written." >&2
        exit 11
    fi
    _go_refuse13 "$1"
}
_go_body_contract() {
    printf '%s\n' "$1" | awk '
        /^[ \t]{0,3}(```|~~~)/ {
            s = $0; sub(/^[ \t]+/, "", s); c = substr(s, 1, 1); n = 0
            while (substr(s, n + 1, 1) == c) n++
            if (!fence) { fence = 1; fc = c; fl = n }
            else if (c == fc && n >= fl && substr(s, n + 1) ~ /^[ \t]*$/) fence = 0
            next }
        !fence && /^completes-ticket:[ \t]*yes[ \t]*$/ { y = 1 }
        !fence && /^completes-ticket:[ \t]*no[ \t]*$/ { o = 1 }
        END { print (y && o ? "both" : y ? "yes" : o ? "no" : "none") }'
}
_go_contract_ok() {
    local want="$1" view title body says key ans owed rc=0 left="" way="" reader="$ANCHOR/scripts/lib/pr_remainder.py" fix="Correct the PR text, then run go.sh again"
    view=$(GH_READ_REFUSED_FILE="$GO_REFUSED" "$GH_READ" pr view "$PR" --repo "$NWO" --json title,body 2>/dev/null) || _go_unread13 "the PR text cannot be read from GitHub, so --contract $want cannot be compared with it. Run go.sh again when GitHub answers"  # swallow-ok: a failed read refuses the GO
    { title=$(jq -er '.title' <<< "$view") && body=$(jq -r '.body // ""' <<< "$view"); } 2>/dev/null \
        || _go_refuse13 "GitHub's answer for the PR text is not readable, so --contract $want cannot be compared with it. Run go.sh again"
    body=${body//$'\r'/}
    says=$(_go_body_contract "$body")
    case "$says" in
        yes|no|none) ;;
        both) _go_refuse13 "the PR text says both completes-ticket: yes and completes-ticket: no. $fix" ;;
        *) _go_refuse13 "the completes-ticket: line of the PR text cannot be read, so --contract $want cannot be compared with it. Run go.sh again" ;;
    esac
    [ -n "$want" ] || return 0
    if [ "$want" = no ]; then
        [ "$says" != yes ] || _go_refuse13 "--contract no, but the PR text says completes-ticket: yes. $fix"
        return 0
    fi
    key=$(. "$HERE/../../lib/ticket-status.sh" >/dev/null 2>&1; declare -F ticket_key_from_title >/dev/null || exit 3; ticket_key_from_title "$title") || rc=$?
    case "$rc:$KEYLESS_DEP" in
        0:*|1:1) ;;
        1:*) _go_refuse13 "--contract yes, but the PR title carries no [KEY], so what is left of its ticket is unknown. Put the key in the title, then run go.sh again" ;;
        *) _go_refuse13 "$HERE/../../lib/ticket-status.sh cannot be loaded, so the ticket of the PR is unknown. Bring that checkout up to date, then run go.sh again" ;;
    esac
    ans=none
    [ -z "$key" ] || ans=$(printf '%s' "$body" | python3 -I "$reader" "$key" 2>/dev/null) || ans=""  # swallow-ok: an empty answer refuses below
    case "${ans%%$'\t'*}" in
        none|handed-off) ;;
        remaining|owed) left="leaves work on $key (${ans//$'\t'/ })" ;;
        *) _go_refuse13 "what the PR text leaves on $key cannot be read ($reader gave no answer). Bring that checkout up to date, then run go.sh again" ;;
    esac
    if [ -n "$left" ] && [ "$says" != yes ]; then
        rc=0
        owed=$(. "$HERE/../../lib/ticket-status.sh" >/dev/null 2>&1; printf '%s' "$body" | ts_owed_chief_steps "$reader" "$key" 2>/dev/null) || rc=$?
        case "$rc" in
            0) way="The chief cannot owe this step: $(cut -f2- <<< "$owed" | paste -sd ';' -). Make it owed → proof or a Remaining: line, then run go.sh with --contract no" ;;
            1) way="Run go.sh with --contract no" ;;
            *) _go_refuse13 "the owed lines of the PR text on $key cannot be read ($reader gave no answer). Bring that checkout up to date, then run go.sh again" ;;
        esac
    fi
    case "$says:${left:+left}" in
        no:left) _go_refuse13 "--contract yes, but the PR text says completes-ticket: no and $left. $way" ;;
        no:) _go_refuse13 "--contract yes, but the PR text says completes-ticket: no and names nothing that is left. $fix" ;;
        yes:left) _go_refuse13 "--contract yes, but the PR text says completes-ticket: yes and $left. $fix" ;;
        none:left) _go_refuse13 "--contract yes, but the PR text $left. $way" ;;
    esac
}
_go_seen() {
    local p="$1"
    case "$p" in /*) ;; *) return 2 ;; esac
    if [ -e "$p" ] || [ -L "$p" ]; then return 0; fi
    while p=${p%/*}; [ -n "$p" ]; do
        [ -e "$p" ] || [ -L "$p" ] || continue
        [ -d "$p" ] && [ -x "$p" ] && return 1
        return 2
    done
    return 1
}
_go_hold_doc() {
    local reg="${HOME:-}/.himmel/state/cp/chief-target.json" named pick rc=0 name="Name the chief document with --doc"
    HOLD_DOC=""
    HOLD_NOTE="no chief document is named or registered, so no merge-hold: line was read"
    if [ "$DELIVER_DOC_SET" -eq 1 ]; then
        [ -n "$DELIVER_DOC" ] || _go_refuse13 "--doc was given without a path, so the merge-hold: lines were not read. $name, or leave --doc out"
        HOLD_DOC=$DELIVER_DOC HOLD_NOTE=""
        return 0
    fi
    if [ -n "${HIMMEL_BUS_NAME:-}" ]; then
        named="$ROOT/$HSCOPE/$HIMMEL_BUS_NAME.md"
        _go_seen "$named" || rc=$?
        case "$rc" in
            0) HOLD_DOC=$named HOLD_NOTE=""; return 0 ;;
            1) rc=0 ;;
            *) _go_refuse13 "whether the chief document $named exists is unknown, because a folder above it cannot be entered. $name" ;;
        esac
    fi
    _go_seen "$reg" || rc=$?
    case "$rc" in
        0) ;;
        1) return 0 ;;
        *) _go_refuse13 "whether the register of chiefs $reg exists is unknown, because a folder above it cannot be entered. $name" ;;
    esac
    pick=$(jq -rs --arg n "$NWO" '
        if length == 1 and (.[0] | type == "object" and .v == 1 and (.chiefs | type) == "object"
            and all(.chiefs[]; type == "object" and (.nwo | type) == "string"
                and (.mode == "t3" or .mode == "native-waiter") and (.state == "active" or .state == "pending")
                and (.primary == null or (.primary | type) == "boolean")
                and (.registered_epoch == null or (.registered_epoch | type) == "number")
                and has("doc") and (.doc == null or ((.doc | type) == "string" and .doc != ""))))
        then [.[0].chiefs | to_entries[] | select((.value.nwo | ascii_downcase) == ($n | ascii_downcase) and .value.doc != null)]
            | sort_by(.value.primary == true, .value.registered_epoch // 0) | last // {key: "", value: {primary: true, doc: ""}}
            | "\(if .value.primary == true then "" else .key end)\t\(.value.doc)"
        else error("not a whole, valid register") end' "$reg" 2>/dev/null) \
        || _go_refuse13 "the register of chiefs $reg is not whole or not valid, so the chief document with the merge-hold: lines is unknown. $name"
    HOLD_DOC=${pick#*$'\t'}
    [ -z "$HOLD_DOC" ] || HOLD_NOTE=""
    [ -z "${pick%%$'\t'*}" ] || HOLD_NOTE="the primary chief has no document, so the merge-hold: lines were read from $HOLD_DOC of chief ${pick%%$'\t'*}"
}
HOLD_NOTE=""
if [ "$FORK_SET" -eq 0 ] && [ "$FIX_SET" -eq 0 ]; then
    KEYLESS_DEP=0
    ! grep -qxF '[PASS] 23. core: skipped (dependency-only PR, no key)' <<< "$READY_OUT" || KEYLESS_DEP=1
    _go_contract_ok "$CONTRACT"
    _go_hold_doc
    HOLD_ARGS=("$NWO" "$PR" "$ANCHOR")
    [ "$KEYLESS_DEP" -eq 0 ] || HOLD_ARGS=(--keyless-ok "${HOLD_ARGS[@]}")
    [ -z "$HOLD_DOC" ] || HOLD_ARGS+=("$HOLD_DOC")
    HOLD_RC=0
    HOLD_WHY=$(GH_READ_REFUSED_FILE="$GO_REFUSED" GH="$GH_READ" _go_pr_hold "${HOLD_ARGS[@]}") || HOLD_RC=$?
    case "$HOLD_RC:$HOLD_WHY" in
        1:*) ;;
        "0:the chief doc's Live state holds "*) _go_refuse13 "on hold: $HOLD_WHY, in $HOLD_DOC. Run go.sh again when that line is gone" ;;
        0:*" carries the label "*) _go_refuse13 "on hold: $HOLD_WHY. Run go.sh again when the label is gone" ;;
        0:*" title carries no ticket key"*) _go_refuse13 "$HOLD_WHY. Put the ticket's [KEY] in the title, then run go.sh again" ;;
        0:"cannot read "*" from Jira"|0:"Jira's answer for "*) _go_unread13 "the holds cannot be checked: $HOLD_WHY. Run go.sh again when Jira answers. If that is no ticket but a word of the title (such as UTF-8), change the title first" ;;
        0:*) _go_unread13 "the holds cannot be checked: $HOLD_WHY. Run go.sh again when that can be read" ;;
        *) _go_refuse13 "the holds cannot be checked (go_pr_hold exit $HOLD_RC). Bring the checkout go.sh runs from up to date, then run go.sh again" ;;
    esac
    if ! PEND=$(go_judge_pending "$ROOT/$HSCOPE" "$PR" "$SHA" "$(date +%s)"); then
        case "$PEND" in
            "the judge-pending marker "*|"cannot read the judge-pending marker "*) PEND="$PEND. The chief reads that file and removes it by hand if it is broken or misnamed" ;;
        esac
        _go_refuse13 "whether a judge is still running is unknown: $PEND"
    fi
    if [ -n "$PEND" ]; then
        read -r PQ PAT _ PSPEC <<< "$(printf '%s\n' "$PEND" | sort -k3,3nr | head -n 1)"
        PEND="judge $PQ was sent out for this head at $PAT and has no verdict yet. Wait for its verdict"
        [ -f "$PSPEC" ] && [ -r "$PSPEC" ] \
            || _go_refuse13 "$PEND. If it died, the chief sends it out again under the same id; its spec $PSPEC is gone, so that needs a new spec with the qid $PQ"
        _go_refuse13 "$PEND. If it died, the chief sends it out again under the same id, with the command on the next line and one Agent call" \
            "$(printf 'python3 -I %q %q --chief %q --dispatch-json' "$HERE/gen-judge-brief.py" "$PSPEC" "${CHIEF_SESSION_NAME:-${HIMMEL_BUS_NAME:-chief}}")"
    fi
    PEND_RC=0
    PEND=$(go_judge_pending_holds "$ROOT" "$HSCOPE" "$PR" "$GITDIR" "$SHA" "$ANCHOR" "$(date +%s)") || PEND_RC=$?
    case "$PEND_RC" in
        0) ;;
        1) read -r PHEAD PQ _ <<< "$PEND"
           _go_refuse13 "judge $PQ has no verdict yet for head ${PHEAD:0:8}. Wait for its verdict, or get a judge's GO at this head, which clears it" ;;
        *) _go_refuse13 "whether a judge is still running is unknown: $PEND" ;;
    esac
fi

if [ "$FORK_SET" -eq 0 ] && [ "$FIX_SET" -eq 0 ]; then
    PRED_CHECK="${GO_PRED_CHECK:-$HERE/chain-plan-core.sh}"
    PRED_RC=0 PRED_OUT=""
    if [ -f "$PRED_CHECK" ]; then
        PRED_OUT=$(cd "$GATE_DIR" && bash "$PRED_CHECK" --pred-check "$PR" 2>&1) || PRED_RC=$?
    else
        PRED_RC=1
        PRED_OUT="go: cannot find $PRED_CHECK (the predecessor check)"
    fi
    if [ "$PRED_RC" -ne 0 ]; then
        PRED_PAIRS=$(printf '%s\n' "$PRED_OUT" | grep -E '^REFUSE-PAIR [^ ]+ [^ ]+ (open|unreadable)$') || PRED_PAIRS=""  # swallow-ok: no pair line is the synthesised unreadable pair on the next line
        [ -n "$PRED_PAIRS" ] || { PRED_PAIRS="REFUSE-PAIR - - unreadable"; PRED_OUT="$PRED_OUT"$'\n'"$PRED_PAIRS"; }
        printf '%s\n' "$PRED_OUT" >&2
        _go_pred_event() {
            if [ -n "${GO_DEPS_CMD:-}" ]; then
                "$GO_DEPS_CMD" event "$@"
            else
                python3 -I "$HERE/../../eval/deps/deps.py" event "$@"
            fi
        }
        PRED_FAILED=0
        while read -r _pw PRED_KEY PRED_ON PRED_WHY; do
            [ "$_pw" = REFUSE-PAIR ] || continue
            if [ "$PRED_OVERRIDE_SET" -eq 1 ]; then
                _go_pred_event --kind override --pr "$PR" --head "$SHA" --key "$PRED_KEY" --on "$PRED_ON" --why "$PRED_OVERRIDE" >&2 || PRED_FAILED=1
            else
                _go_pred_event --kind go-refused --pr "$PR" --head "$SHA" --key "$PRED_KEY" --on "$PRED_ON" --why "$PRED_WHY" >&2 || true  # swallow-ok: a failed go-refused row never changes the refusal
            fi
        done <<< "$PRED_PAIRS"
        if [ "$PRED_OVERRIDE_SET" -eq 0 ]; then
            echo "go: refusing the GO for PR #$PR at $SHA - the ticket has a predecessor that is not done or cannot be read (above). Finish it, or fix a wrong link, or type: go.sh --pred-override \"<reason>\" $PR $SHA (a '- -' pair means the check itself failed: fix that, an override has no pair to record). No GO written." >&2
            exit 12
        fi
        if [ "$PRED_FAILED" -ne 0 ]; then
            echo "go: refusing the override for PR #$PR at $SHA - an override row could not be written (above), so the override would leave no record. No GO written." >&2
            exit 12
        fi
        echo "go: note - PR #$PR's predecessor refusal (above) is overridden: \"$PRED_OVERRIDE\"; an override row is written for each pair" >&2
    fi
fi

if [ -z "${HOME:-}" ]; then
    echo "go: HOME is unset - cannot locate the GO key" >&2
    exit 1
fi
KEY=$(go_key_file)
if [ ! -e "$KEY" ] && ! command -v openssl >/dev/null 2>&1; then
    echo "go: openssl is required to mint the GO key" >&2
    exit 1
fi
go_key_ensure 2>/dev/null || true  # swallow-ok: a bad key is named below, any other failure by the signing refusal
if [ -e "$KEY" ] && ! grep -qxE '[0-9a-f]{64}' "$KEY" 2>/dev/null; then
    echo "go: the GO key at $KEY exists but is not 64 lowercase hex chars - remedy: remove $KEY (it was left behind by a previously failed mint) and re-run go.sh so it can mint a fresh one (deleting the key strands every recorded worker on today's fallback); no GO written" >&2
    exit 1
fi
MAC_OK=1
GO_CT=""
if [ "$FIX_SET" -eq 1 ]; then
    MAC=$(go_msg_mac himmel-go-fixred-v1 "$NWO|$PR|$SHA|$FIXRUN") || MAC_OK=0
else
    [ "$FORK_SET" -eq 1 ] || GO_CT=$CONTRACT
    MAC=$(go_mac "$PR" "$SHA" "$NWO" "$TRUST" "$GO_CT") || MAC_OK=0
fi
if [ "$MAC_OK" -eq 0 ]; then
    echo "go: cannot sign the GO - the key at $KEY is unreadable or not 64 hex chars, or openssl is missing; no GO written" >&2
    exit 1
fi

if [ "$FIX_SET" -eq 0 ]; then
    if ! HSCOPE=$(go_verdict_scope "$ANCHOR" "$VREPO"); then
        echo "go: refusing the GO for PR #$PR at $SHA - the verdict scope could not be resolved, so a judge's NO-GO at this head cannot be ruled out. No GO written." >&2
        exit 10
    fi
    BVD="$ROOT/$HSCOPE/verdicts"
    if [ "$FORK_SET" -eq 0 ]; then
        _go_branch_refuse() {
            echo "go: refusing the GO for PR #$PR at $SHA - $1, so a judge's NO-GO of the PR's branch cannot be ruled out. No GO written." >&2
            exit 10
        }
        BREAD=0 BHEAD=""
        _go_branch_head() {
            BREAD=1
            BVIEW=$(cd "$GATE_DIR" && GH_READ_REFUSED_FILE="$GO_REFUSED" "$GH_READ" pr view "$PR" --json headRefName,isCrossRepository 2>/dev/null) || BVIEW=""  # swallow-ok: an empty view leaves BHEAD empty, which exits 11
            BHEAD=$(printf '%s' "$BVIEW" | jq -er 'select((.isCrossRepository | type) == "boolean" and (.headRefName | type) == "string" and (.headRefName | length) > 0) | "\(.isCrossRepository) \(.headRefName)"' 2>/dev/null) || BHEAD=""  # swallow-ok: an empty BHEAD exits 11 below
        }
        if grep -rqs '^branch: ' "$BVD"; then _go_branch_head; fi
        BRECS=$(go_branch_records "$BVD") || _go_branch_refuse "the branch records under $BVD cannot be listed"
        if [ -n "$BRECS" ]; then
            if [ "$BREAD" -eq 0 ]; then
                _go_branch_head
                BRECS=$(go_branch_records "$BVD") || _go_branch_refuse "the branch records under $BVD cannot be listed"
            fi
            if [ -z "$BHEAD" ]; then
                _go_quota_report "$GO_REFUSED" || true
                echo "go: could not evaluate PR #$PR at $SHA - the PR's head branch was not read, so a judge's NO-GO of that branch cannot be ruled out. No GO written." >&2
                exit 11
            fi
            if [ "${BHEAD%% *}" = false ]; then
                BNAME=${BHEAD#* }
                # shellcheck disable=SC2016
                BMINE=$(set -o pipefail; printf '%s\n' "$BRECS" | tr '\n' '\0' \
                    | xargs -0 sh -c 'cr=$1; shift; grep -lxF -e "$0" -e "$cr" -- "$@"; [ "$?" -le 1 ]' "branch: $BNAME" "branch: $BNAME"$'\r') \
                    || _go_branch_refuse "a branch record cannot be read"
                if [ -n "$BMINE" ] && ! go_import_branch_nogos "$BVD" "$PR" "$BNAME" "$HSCOPE" "" "$BMINE"; then
                    _go_branch_refuse "a record of branch $BNAME cannot be read, has no valid signature or cannot be copied to the PR"
                fi
            fi
        fi
    fi
    if ! WHY=$(go_nogo_pair "$ROOT" "$HSCOPE" "$PR" "$GITDIR" "$SHA" "$ANCHOR" "$VREPO"); then
        echo "go: refusing the GO for PR #$PR at $SHA - $WHY. No GO written." >&2
        for bf in "$BVD"/*/import-pr"$PR"-*.md; do
            [ -e "$bf" ] || continue
            cat >&2 <<WAYS
go: a NO-GO of this PR's branch is on the PR. A judge's GO recorded for the PR, or a branch GO bound to it, at a later head covers it. Two ways out:
go:   bind - write-verdict.sh <qid> GO $SHA --bind --pr $PR, only when that GO is at exactly this head; a T3 judge's GO also needs an origin: line and an ask with --phase first and --delta-class trust or non-trust; binding names the reason when it refuses.
go:   a new judge - launched with --pr; at a head that was judged before, asked with the other --phase than the earlier judge (re-judge after first, first after re-judge), so that it gets its own route number.
go: a NO-GO at this very head needs a new head with a judge's GO, or, for a cause that may be superseded, a judge's GO whose --supersedes names the copied record.
WAYS
            break
        done
        exit 10
    fi
fi

DIR="$ROOT/.locks/go"
DEST="$DIR/$PR.$SHA"
[ "$FIX_SET" -eq 0 ] || DEST=$(go_fixred_file "$ROOT" "$PR" "$SHA" "$FIXRUN")
BY="${CHIEF_SESSION_NAME:-${USER:-$(id -un 2>/dev/null || echo unknown)}@$(hostname 2>/dev/null || uname -n)}"
BY=$(printf '%s' "$BY" | tr -d '\r\n')
AT=$(date -u +%Y-%m-%dT%H:%M:%SZ)

_go_announce_dest() { [ -z "${_GO_SENTINEL:-}" ] || printf '%s\n%s\n' "$DEST" "$AT" > "$_GO_SENTINEL" 2>/dev/null || true; }  # swallow-ok: a missing sentinel only turns a late cut into exit 11
_go_announce_dest
if ! mkdir -p "$DIR" || ! TMP=$(mktemp "$DIR/.go.XXXXXX"); then
    echo "go: cannot create a temp file under $DIR" >&2
    exit 1
fi
if [ -n "${_GO_PARENT:-}" ]; then
    gd_up=$(ps -o ppid= -p "$PPID" 2>/dev/null | tr -d '[:space:]')  # swallow-ok: an unreadable parent fails the comparison below, which refuses
    if [ "$gd_up" != "$_GO_PARENT" ]; then
        rm -f "$TMP"
        echo "go: the deadline wrapper is gone, so this run was cancelled. No GO written." >&2
        exit 11
    fi
fi
if ! { printf 'pr=%s\nhead=%s\nby=%s\nat=%s\n' "$PR" "$SHA" "$BY" "$AT" \
        && { [ -z "$TRUST" ] || printf 'trust-reviewed=%s\n' "$TRUST"; } \
        && { [ "$FIX_SET" -eq 0 ] || printf 'fix-main-red-run=%s\n' "$FIXRUN"; } \
        && { [ -z "${GO_CT:-}" ] || printf 'contract=%s\n' "$GO_CT"; } \
        && printf 'mac=%s\n' "$MAC"; } > "$TMP" || ! mv -f "$TMP" "$DEST"; then # prim-ok: any failed printf must fail the GO write; a pipe into atomic_write hides the producer's status
    rm -f "$TMP"
    echo "go: could not write $DEST" >&2
    exit 1
fi
[ -z "$HOLD_NOTE" ] || echo "go: note - $HOLD_NOTE" >&2

if [ "$FIX_SET" -eq 0 ]; then
    [ -n "$GO_MODEL" ] || GO_MODEL="${HIMMEL_VERDICT_MODEL:-}"
    [ -n "$GO_EFFORT" ] || GO_EFFORT="${HIMMEL_VERDICT_EFFORT:-${CLAUDE_CODE_EFFORT_LEVEL:-}}"
    [ -n "$GO_THREAD_ID" ] || GO_THREAD_ID="${T3_THREAD_ID:-}"
    [ -n "$GO_PROVIDER" ] || GO_PROVIDER="${HIMMEL_VERDICT_PROVIDER:-}"
    case "$GO_MODEL" in ''|[!A-Za-z0-9]*|*[!A-Za-z0-9._:/\[\]-]*) GO_MODEL=unknown ;; esac
    case "$GO_EFFORT" in ''|[!A-Za-z0-9]*|*[!A-Za-z0-9._:/\[\]-]*) GO_EFFORT=unknown ;; esac
    case "$GO_THREAD_ID" in ''|[!A-Za-z0-9]*|*[!A-Za-z0-9._:-]*|*..*) GO_THREAD_ID="" ;; esac
    case "$GO_PROVIDER" in ''|[!A-Za-z0-9]*|*[!A-Za-z0-9._-]*) GO_PROVIDER="" ;; esac
    GO_SCRATCH=""
    if [ -r "$HERE/../../lib/himmel-tmp.sh" ]; then
        . "$HERE/../../lib/himmel-tmp.sh"
        GO_SCRATCH=$(himmel_judge_scratch_root) || GO_SCRATCH=""
    fi
    GO_EVD=""
    { [ -z "$GO_SCRATCH" ] || [ -d "$GO_SCRATCH" ] || { (umask 077; mkdir -p "${GO_SCRATCH%/*}") && { { mkdir -m 700 "$GO_SCRATCH" && chmod g-s "$GO_SCRATCH"; } || [ -d "$GO_SCRATCH" ]; }; } 2>/dev/null; } &&
        { [ -z "$GO_SCRATCH" ] || GO_EVD=$(mktemp -d "$GO_SCRATCH/go-persist.XXXXXX"); } # prim-ok: write-verdict.sh takes evidence only from the judge scratch root
    if [ -n "$GO_EVD" ] \
       && printf 'chief GO for %s PR #%s\nby: %s\nat: %s\ntrust-reviewed: %s\n' "$NWO" "$PR" "$BY" "$AT" "${TRUST:-none}" > "$GO_EVD/evidence.md" \
       && GO_WV=$(bash "$HERE/write-verdict.sh" "go-pr-$PR" GO "$SHA" --pr "$PR" --judge "chief-go-$SHA" \
            ${VREPO:+--repo "$VREPO"} --evidence-file "$GO_EVD/evidence.md" --model "$GO_MODEL" --effort "$GO_EFFORT" \
            ${GO_THREAD_ID:+--thread-id "$GO_THREAD_ID"} ${GO_PROVIDER:+--provider "$GO_PROVIDER"} 2>&1); then
        :
    else
        echo "go: warning - the GO is written but its verdict record was not persisted: ${GO_WV:-could not stage the evidence: the judge scratch root ${GO_SCRATCH:-is unavailable} was refused or unwritable (scripts/lib/himmel-tmp.sh refuses a RAM-backed or unreadable-type root and a HIMMEL_TMP_ROOT that is not an absolute disk path); set HIMMEL_TMP_ROOT to a disk directory and run go.sh again}" >&2
    fi
    [ -z "${GO_EVD:-}" ] || rm -rf "$GO_EVD"
fi

if [ "$FIX_SET" -eq 0 ] && [ "$FORK_SET" -eq 0 ]; then
    # shellcheck source=scripts/lib/go-step-record.sh
    # shellcheck disable=SC1091
    if . "$HERE/../../lib/go-step-record.sh" 2>/dev/null; then
        GO_STEP_TITLE=$("$GH_READ" pr view "$PR" --repo "$NWO" --json title --jq .title 2>/dev/null) || GO_STEP_TITLE=""  # swallow-ok: an unread title records no step
        [ -z "$TRUST" ] || go_step_record_title "$GO_STEP_TITLE" "$PR" "$SHA" judge
        go_step_record_title "$GO_STEP_TITLE" "$PR" "$SHA" go-signed
    fi
fi

_go_deliver() {
    local h8="${SHA:0:8}" f cdoc scope manifest row label wdoc lane tok msg census cls
    unset -f gd_token_usable gd_live_token gd_brief_token gd_worker_token gd_worker_map gd_pr_worker \
        gd_brief_merge_chief gd_census gd_session gd_message gd_send gd_fallback_due \
        gd_sendmessage_line gd_chief_doc 2>/dev/null || true
    # shellcheck source=scripts/handover/chief-kit/go-deliver.sh
    # shellcheck disable=SC1091
    . "$HERE/go-deliver.sh" 2>/dev/null || { echo "NOT-SENT $PR $h8 reason=no-library"; return 0; }
    for f in gd_worker_token gd_pr_worker gd_census gd_session gd_message gd_send gd_fallback_due \
            gd_sendmessage_line gd_chief_doc; do
        declare -F "$f" >/dev/null 2>&1 || { echo "NOT-SENT $PR $h8 reason=no-library"; return 0; }
    done
    if [ "$DELIVER_DOC_SET" -eq 1 ]; then
        cdoc="$DELIVER_DOC"
        [ -f "$cdoc" ] && [ -r "$cdoc" ] || { echo "NOT-SENT $PR $h8 reason=no-chief-doc"; return 0; }
    else
        if ! scope=$(go_verdict_scope "$ANCHOR") || ! cdoc=$(gd_chief_doc "$ROOT" "$scope"); then
            echo "NOT-SENT $PR $h8 reason=no-chief-doc"; return 0
        fi
    fi
    manifest="${cdoc%.md}.fleet.json"
    [ -f "$manifest" ] && [ -r "$manifest" ] || { echo "NOT-SENT $PR $h8 reason=no-manifest"; return 0; }
    row=$(gd_pr_worker "$manifest" "$PR") || { echo "NOT-SENT $PR $h8 reason=no-manifest-worker"; return 0; }
    IFS=$'\t' read -r label wdoc lane <<< "$row"
    [ "$lane" = native ] || [ "$lane" = t3 ] || { echo "NOT-SENT $PR $h8 reason=lane-$lane"; return 0; }
    tok=$(gd_worker_token "$cdoc" "$label" "$wdoc" "$ROOT") || { echo "NOT-SENT $PR $h8 reason=no-token $label"; return 0; }
    msg=$(gd_message "$PR" "$SHA" "$DEST" "$ANCHOR" "${CONTRACT:--}" - "$tok")
    census=$(gd_census "${GO_DELIVER_CENSUS:-}")
    gd_session "$wdoc" "$census" "$manifest"
    if [ "$GD_HITS" -ne 1 ]; then
        echo "NOT-SENT $PR $h8 reason=no-session $label ($GD_HITS live matches)"
        GD_SESSION=""; cls=no-session
    elif gd_send "$GD_SESSION" "$msg" "${GO_DELIVER_SEND:-$ANCHOR/scripts/t3/t3-send.sh}" "$tok"; then
        echo "SENT $PR $h8 to $label thread=$GD_REF"
        return 0
    else
        echo "NOT-SENT $PR $h8 reason=send-failed $(printf '%s' "$GD_ERR" | tr '\r\n\t' '   ')"
        cls=send-failed
    fi
    if gd_fallback_due "$cls"; then gd_sendmessage_line "${GD_SESSION:-$(basename "$wdoc" .md)}" "$msg"; fi
    return 0
}
if [ "$FIX_SET" -eq 0 ] && [ "$FORK_SET" -eq 0 ] && [ "$NO_DELIVER" -eq 0 ]; then
    _go_deliver
fi
printf '%s\n' "$DEST"
[ -z "${_GO_SENTINEL:-}" ] || printf 'printed\n' >> "$_GO_SENTINEL" 2>/dev/null || true  # swallow-ok: the path is already printed; at worst a cut here prints it twice
