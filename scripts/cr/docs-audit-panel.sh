#!/usr/bin/env bash
# scripts/cr/docs-audit-panel.sh - the /pr-check docs-audit lane's cross-model
# critic path, extracted verbatim out of the step-2.5 fence in
# .claude/commands/pr-check.md.
#
# WHY THIS IS A SCRIPT AND NOT AN INLINE FENCE: the interactive /pr-check
# runbook is prose with ```bash fences that the orchestrating Claude session
# runs verbatim through the Bash tool. Claude Code's worktree-isolation guard
# (check-worktree-isolation.sh) statically screens every bash command run in a
# worktree-isolated session and refuses several shapes the old inline fence
# depended on: any "${CLAUDE_PROJECT_DIR:?}" reference (CLAUDE_PROJECT_DIR is
# genuinely UNSET in Bash-tool shells), any unresolvable env var, a runtime
# value passed as a dash-flag operand, and ${var} braced expansion. Shipping
# the fence as a real script file removes the parse surface entirely: only the
# runbook's own command LINE is screened, never a script's contents.
#
# BEHAVIOUR: the fence plus panel-first-pass.sh's round counting (review-round.sh start; later rounds review the increment with the
# whole branch as context; a round that reviewed nothing is given back), and two differences because a script cannot inherit shell
# state the way an inline fence in the same session can:
#   1. The fence consumed step-1's captured $head/$branch (this
#      lane must review the SHA the ledger will certify, never live HEAD).
#      A script cannot inherit those, so they arrive as REQUIRED --head/
#      --branch flags instead of being re-derived (re-deriving them would be
#      exactly that drift).
#   2. The fence left docs_audit_panel_avail_lines / docs_audit_panel_findings
#      as session-local shell variables for later runbook steps to read. A
#      script cannot leak variables into its caller's shell, so findings go to
#      stdout and the critic-panel.sh panel-availability lines go to stderr -
#      the exact split the fence already produced on those two streams, just
#      captured by the caller (redirection/capture) instead of by variable.
#
# Usage: docs-audit-panel.sh --head <sha> --branch <name>
#
# Arguments (both REQUIRED; missing either is a usage error, exit 2):
#   --head <sha>      the SHA step 1 of /pr-check captured.
#   --branch <name>   the branch name step 1 captured.
#
# Env:
#   CR_PROFILE - "none" disables the panel (same precedence as step 3.0 - an
#                explicit claude-only opt-out wins). Otherwise the critic runs
#                whatever CR_REQUIRE_CROSS_MODEL says: ready-check
#                item 4 and the merge gate's hard reviewer need its row at the
#                head, and the inline audit's `avail claude` row cannot be it.
#                With CR_PROFILE=none and the policy off, the marker clears and
#                the merge gate passes, but item 4 still fails that head.
#
# stdout/stderr contract (do not merge these streams):
#   stdout - ONLY the panel's findings text (docs_audit_panel_findings in the
#            old fence), when non-empty. Nothing else is ever written to
#            stdout.
#   stderr - every advisory/diagnostic line the fence printed (claude-only
#            note, empty-diff skip, git-diff-failed note, all-critics-failed
#            note), the round, give-back and ABORT lines, and critic-panel.sh's own
#            "panel-availability: ..." lines (captured from the panel's
#            stderr and re-emitted here so step 4.5 can still record them).
#
# Exit codes:
#   0 - lane completed (including the CR_PROFILE=none / empty-diff / carried /
#       fail-open-degrade cases - none of those are aborts).
#   2 - usage error: --head or --branch missing, or --branch is not the branch checked out here.
#   5 - ABORT: critic-panel.sh exit 5 (findings stay on stdout, no availability row, round counted), or a round or increment error.
#   8, 10 - ABORT: review-round.sh refused the round, its reason above; nothing was reviewed. 8 is chiefly the cap or the scope-growth breaker (both go to the chief), GitHub not reachable through gh, an unfinished round at another head, or a `real-use:` line (review-packet.md names no real use at the head); 10 is REPEAT-STOP.
#   7 - ABORT, never a degrade. The --head given here names no commit in this
#       repo (checked before any git command consumes it); origin/<base> not
#       fetched or naming no commit; critic-panel.sh's --head/--branch/--base-sha
#       pin mismatch (either attempt); or a panel exit 6 refusal not recorded.
#   96 - a chokepoint seam differs from the session's launch env.
#
# bash 3.2-safe (Git Bash on Windows and Linux).
set -uo pipefail
case "${BASH_SOURCE[0]}" in */*) _ah_d="${BASH_SOURCE[0]%/*}" ;; *) _ah_d=. ;; esac
. "$_ah_d/anchor-handoff.sh" || exit 2

case "${BASH_SOURCE[0]}" in */*) _csg_dir="${BASH_SOURCE[0]%/*}" ;; *) _csg_dir=. ;; esac
_csg_lib="$_csg_dir/../lib/chokepoint-seam-guard.sh"
# shellcheck source=scripts/lib/chokepoint-seam-guard.sh
# shellcheck disable=SC1091
if ! { [ -r "$_csg_lib" ] && . "$_csg_lib"; }; then
    echo "docs-audit-panel.sh: cannot load $_csg_lib - refusing" >&2
    exit 96
fi
chokepoint_seam_guard scripts/cr/docs-audit-panel.sh || exit 96

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
HIMMEL_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

usage() {
    cat <<'EOF'
Usage: docs-audit-panel.sh --head <sha> --branch <name>

Runs the /pr-check docs-audit lane's cross-model critic path over the given
head SHA and branch name, unless CR_PROFILE=none. --head and --branch are the
values step 1 of /pr-check captured; this script never re-derives them.
EOF
}

HEAD_ARG=""
BRANCH_ARG=""
while [ $# -gt 0 ]; do
    case "$1" in
        --head)   [ $# -ge 2 ] || { echo "docs-audit-panel: --head needs an argument" >&2; exit 2; }; HEAD_ARG="$2"; shift 2 ;;
        --branch) [ $# -ge 2 ] || { echo "docs-audit-panel: --branch needs an argument" >&2; exit 2; }; BRANCH_ARG="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "docs-audit-panel: unknown arg: $1" >&2; usage >&2; exit 2 ;;
    esac
done
[ -n "$HEAD_ARG" ] || { echo "docs-audit-panel: --head is required" >&2; usage >&2; exit 2; }
[ -n "$BRANCH_ARG" ] || { echo "docs-audit-panel: --branch is required" >&2; usage >&2; exit 2; }
head="$HEAD_ARG"
branch="$BRANCH_ARG"

# shellcheck source=../lib/load-dotenv.sh
# shellcheck disable=SC1091
. "$HIMMEL_ROOT/scripts/lib/load-dotenv.sh"
load_dotenv --root "$(_load_dotenv_primary_for "$HIMMEL_ROOT")" CR_PROFILE || true
export CR_PROFILE

if ! git rev-parse --verify --quiet "$head^{commit}" >/dev/null 2>&1; then
    echo "docs-audit-panel ABORT - --head $head does not resolve to a commit in this repo. This is an input-pin failure, NOT a critic outage: nothing was reviewed and nothing was recorded. Re-check the SHA step 0 printed and re-run /pr-check from step 1." >&2
    exit 7
fi
docs_audit_head=$(git rev-parse "$head")
docs_audit_panel_avail_lines=""
docs_audit_panel_findings=""
round_script="$HIMMEL_ROOT/scripts/cr/review-round.sh"
round_open=0
ctx_tmp=""
trap '[ -z "$ctx_tmp" ] || rm -f "$ctx_tmp"' EXIT
give_back() {
    if gb_out="$(bash "$round_script" abort --branch "$branch" --head "$docs_audit_head")"; then
        echo "docs-audit-panel: the aborted round was given back (round, reviewed head: $gb_out)" >&2
    else
        echo "docs-audit-panel: the aborted round was NOT given back (review-round.sh abort rc=$?, reason above)" >&2
    fi
    exit "$1"
}
give_back_unanswered() {
    gu_ev=()
    while IFS= read -r gu_l; do
        case "$gu_l" in "panel-availability: "*" unavailable "*"reason="*) ;; *) continue ;; esac
        gu_slug="${gu_l#panel-availability: }"; gu_slug="${gu_slug%% *}"
        gu_r="${gu_l#*reason=}"; gu_r="${gu_r%%[!A-Za-z0-9._-]*}"
        [ -z "$gu_slug" ] || [ -z "$gu_r" ] || gu_ev+=(--evidence "$gu_slug:$gu_r")
    done <<GUEOF
$docs_audit_panel_avail_lines
GUEOF
    gu_n=0
    while :; do
        gu_rc=0
        # swallow-ok: a refusal or error keeps the round counted and says nothing; the redirect sits outside $(...) so the abort's parent stays this script, the caller its start recorded
        { gu_out="$(bash "$round_script" abort --unanswered --branch "$branch" --head "$docs_audit_head" ${gu_ev[@]+"${gu_ev[@]}"})"; } 2>/dev/null || gu_rc=$?
        gu_n=$((gu_n + 1))
        [ "$gu_rc" -eq 9 ] && [ "$gu_n" -lt 2 ] || break
    done
    case "$gu_rc" in
        0) echo "docs-audit-panel: no external critic answered at $docs_audit_head - the round was given back (round, reviewed head: $gu_out)" >&2 ;;
        9) echo "docs-audit-panel: the give-back at $docs_audit_head is unfinished (review-round.sh abort rc=9) - run review-round.sh abort --unanswered --branch $(printf '%q' "$branch") --head $docs_audit_head before the next round" >&2 ;;
    esac
    return "$gu_rc"
}
close_failed_round() {
    gu_rc=8
    [ "$1" -ne 1 ] || { give_back_unanswered; gu_rc=$?; }
    if [ "$1" -eq 9 ]; then
        pf_dispatched=0 pf_answered=0
        while IFS= read -r pf_l; do
            case "$pf_l" in "panel-availability: "*) ;; *) continue ;; esac
            pf_rest="${pf_l#panel-availability: }"; pf_rest="${pf_rest#* }"
            case "$pf_rest" in
                ok*|fallback\(*) pf_answered=1; pf_dispatched=1; continue ;;
            esac
            case "$pf_l" in *"reason="*) ;; *) continue ;; esac
            pf_r="${pf_l#*reason=}"; pf_r="${pf_r%%[!A-Za-z0-9._-]*}"
            case "$pf_r" in
                not-accepted) pf_answered=1; pf_dispatched=1 ;;
                same-family-skipped|standby-skipped|tier-excluded|keep-one-skipped) ;;
                *) pf_dispatched=1 ;;
            esac
        done <<PFEOF
$docs_audit_panel_avail_lines
PFEOF
        if [ "$pf_dispatched" -eq 0 ]; then
            if gb_out="$(bash "$round_script" abort --branch "$branch" --head "$docs_audit_head")"; then
                echo "docs-audit-panel: no cross-family critic was dispatched at $docs_audit_head - the round was given back (round, reviewed head: $gb_out)" >&2
                gu_rc=0
            fi
        elif [ "$pf_answered" -eq 0 ]; then
            give_back_unanswered; gu_rc=$?
        fi
    fi
    if [ "$gu_rc" -ne 0 ] && [ "$gu_rc" -ne 9 ] \
        && ! bash "$round_script" settle --branch "$branch" --head "$docs_audit_head"; then
        echo "docs-audit-panel: review-round.sh settle failed (reason above); a start at another head may wait two hours for this round" >&2
    fi
}
no_panel_tmp() {
    [ -z "$docs_audit_panel_avail_lines" ] || printf '%s\n' "$docs_audit_panel_avail_lines" >&2
    [ "$round_open" -eq 0 ] || close_failed_round 1
    echo "docs-audit cross-model critic unavailable (mktemp failed - check free space in TMPDIR) - ready-check item 4 and the merge gate hold this head until a re-run records avail ok" >&2
    exit 0
}
if [ "${CR_PROFILE:-}" = "none" ]; then
    echo "docs-audit: claude-only (CR_PROFILE=none) - cross-model critic not launched; marker stays closed under CR_REQUIRE_CROSS_MODEL until a non-Claude responder exists or CR_PROFILE is unset; with the policy off the marker clears and the merge gate passes, but ready-check item 4 still fails with no non-Claude row at the head" >&2
else
    # shellcheck source=scripts/cr/base-resolver.sh
    # shellcheck disable=SC1091
    . "$HIMMEL_ROOT/scripts/cr/base-resolver.sh"
    # shellcheck disable=SC1091
    db=$(. "$HIMMEL_ROOT/scripts/guardrails/lib.sh" 2>/dev/null && default_branch || echo main) # swallow-ok: main is the documented default
    review_root=$(git rev-parse --show-toplevel 2>/dev/null) || review_root="" # swallow-ok: the empty value aborts just below
    if [ -z "$review_root" ] || ! cr_fetch_base "$review_root" "$db"; then
        echo "docs-audit-panel ABORT - could not fetch origin/$db, so the current diff base cannot be pinned safely. Nothing was reviewed and nothing was recorded. Re-run /pr-check from step 1." >&2
        exit 7
    fi
    base_ref=$(cr_resolve_base_ref "$review_root" "$db")
    db_sha=$(git -C "$review_root" rev-parse --verify --quiet "$base_ref^{commit}" 2>/dev/null) || db_sha="" # swallow-ok: the empty value aborts just below
    if [ -z "$db_sha" ]; then
        echo "docs-audit-panel ABORT - diff base $base_ref does not resolve to a commit. Nothing was reviewed and nothing was recorded. Re-run /pr-check from step 1." >&2
        exit 7
    fi
    diff_rc=0
    diff_out=$(git diff "$db_sha...$docs_audit_head") || diff_rc=$?
    if [ "$diff_rc" -ne 0 ]; then
        echo "docs-audit cross-model critic unavailable - git diff failed rc=$diff_rc: $diff_out" >&2
        echo "docs-audit: no critic ok row from this run - ready-check item 4 and the merge gate hold this head until a re-run records avail ok" >&2
    elif [ -z "$diff_out" ]; then
        echo "docs-audit cross-model critic skipped: empty diff (marker will stay closed under CR_REQUIRE_CROSS_MODEL unless another non-Claude avail-ok row exists; ready-check item 4 fails this head on the same condition)" >&2
    else
        panel_tmp=$(mktemp "${TMPDIR:-/tmp}/cr-docs-audit-panel-avail.XXXXXX") || no_panel_tmp
        review_round="$(bash "$round_script" start --branch "$branch" --head "$docs_audit_head" --base-sha "$db_sha")"
        round_rc=$?
        if [ "$round_rc" -ne 0 ]; then
            rm -f "$panel_tmp"
            if [ "$round_rc" -eq 8 ]; then
                echo "docs-audit-panel ABORT - review-round.sh refused another round on $branch (reason above). Nothing was reviewed." >&2
            elif [ "$round_rc" -eq 10 ]; then
                echo "docs-audit-panel ABORT - review-round.sh stopped further rounds on $branch: REPEAT-STOP (reason above). Nothing was reviewed." >&2
            else
                echo "docs-audit-panel ABORT - could not persist the review round for $branch (rc=$round_rc). Nothing was reviewed." >&2
            fi
            exit "$round_rc"
        fi
        round_open=1
        diff_range="$db_sha...$docs_audit_head"
        case "$review_round" in
            *" carried "*)
                rm -f "$panel_tmp"
                echo "docs-audit: round ${review_round%% *} carried on $branch - $docs_audit_head only merges $db cleanly into the reviewed head ${review_round##* carried }, so no panel runs; the marker carries the head" >&2
                exit 0
                ;;
            *" delta "*|*" increment "*)
                case "$review_round" in
                    *" delta "*) scoped_from="${review_round##* delta }"; scope_note="delta round ${review_round%% *} on $branch (from $scoped_from) - blocking set: Critical or escape-class only" ;;
                    *) scoped_from="${review_round##* increment }"; scope_note="round ${review_round%% *} of 3 on $branch (increment from $scoped_from)" ;;
                esac
                review_round="${review_round%% *}"
                diff_range="$scoped_from..$docs_audit_head"
                branch_diff="$diff_out"
                diff_out=$(git diff "$diff_range") || diff_rc=$?
                if [ "$diff_rc" -ne 0 ] || [ -z "$diff_out" ]; then
                    rm -f "$panel_tmp"
                    echo "docs-audit-panel ABORT - could not read the increment diff $diff_range (rc=$diff_rc). Nothing was reviewed." >&2
                    give_back 5
                fi
                ctx_fail=""
                ctx_tmp="$(mktemp "${panel_tmp%/*}/cr-docs-audit-panel-ctx.XXXXXX")" || ctx_tmp=""
                if [ -z "$ctx_tmp" ]; then
                    ctx_fail="the context file could not be created"
                elif ! ctx_ranges="$(git diff -U0 --no-color --no-ext-diff --no-textconv --src-prefix=a/ --dst-prefix=b/ "$db_sha...$docs_audit_head" 2>/dev/null | awk '
                        /^diff --git / { h = 1; f = ""; next }
                        h && /^\+\+\+ / { f = ""; p = substr($0, 5); if (substr(p, 1, 2) == "b/") { p = substr(p, 3); if (p !~ /["\\[:cntrl:]]/) f = p } next }
                        /^@@ / { h = 0 }
                        /^@@ / && f != "" && match($0, /[+][0-9]+(,[0-9]+)?/) {
                            s = substr($0, RSTART + 1, RLENGTH - 1); n = split(s, a, ",")
                            ln = (n > 1) ? a[2] + 0 : 1
                            if (ln > 0) printf "{\"range\":[\"%s\",%d,%d]}\n", f, a[1] + 0, a[1] + ln - 1
                        }')"; then
                    ctx_fail="the whole branch's hunks could not be read"
                else
                    [ -n "$ctx_ranges" ] || ctx_ranges='{"range":["(no citable line)",1,1]}'
                    printf '%s\n\n%s\n' "$ctx_ranges" "$branch_diff" > "$ctx_tmp" || ctx_fail="the context file could not be written"
                fi
                if [ -n "$ctx_fail" ]; then
                    rm -f "$panel_tmp"
                    echo "docs-audit-panel ABORT - the whole-branch context for the increment cannot be built ($ctx_fail). Nothing was reviewed." >&2
                    give_back 5
                fi
                echo "docs-audit: $scope_note" >&2
                ;;
            *) echo "docs-audit: round $review_round of 3 on $branch" >&2 ;;
        esac
        docs_audit_panel_findings=$(printf '%s' "$diff_out" | CR_USAGE_LOG=1 CR_REVIEW_ROUND="$review_round" bash "$HIMMEL_ROOT/scripts/cr/critic-panel.sh" --head "$docs_audit_head" --branch "$branch" --base "$db" --base-sha "$db_sha" ${ctx_tmp:+--context-file "$ctx_tmp"} 2>"$panel_tmp")
        panel_rc=$?
        docs_audit_panel_avail_lines=$(cat "$panel_tmp"); rm -f "$panel_tmp"
        if [ "$panel_rc" -eq 7 ]; then
            cat >&2 <<'PINABORT'
/pr-check ABORT - docs-audit critic-panel.sh exit 7: the checkout moved since
step 1, or the captured diff base is not on the base branch's history, so the
review inputs no longer match the branch/SHA/base the ledger would stamp. Nothing
was reviewed and nothing was recorded. Re-run /pr-check from step 1.
PINABORT
            give_back 7
        fi
        if [ "$panel_rc" -eq 1 ] && command -v rtk >/dev/null 2>&1; then
            retry_diff=$(rtk proxy git diff "$diff_range" 2>/dev/null) || retry_diff="" # swallow-ok: an empty retry diff skips the retry
            if [ -n "$retry_diff" ]; then
                retry_tmp=$(mktemp "${TMPDIR:-/tmp}/cr-docs-audit-panel-avail.XXXXXX") || no_panel_tmp
                docs_audit_panel_findings=$(printf '%s' "$retry_diff" | CR_USAGE_LOG=1 CR_REVIEW_ROUND="$review_round" bash "$HIMMEL_ROOT/scripts/cr/critic-panel.sh" --head "$docs_audit_head" --branch "$branch" --base "$db" --base-sha "$db_sha" ${ctx_tmp:+--context-file "$ctx_tmp"} 2>"$retry_tmp")
                panel_rc=$?
                docs_audit_panel_avail_lines=$(cat "$retry_tmp"); rm -f "$retry_tmp"
                if [ "$panel_rc" -eq 7 ]; then
                    cat >&2 <<'PINABORTRETRY'
/pr-check ABORT - docs-audit critic-panel.sh exit 7 on the rtk retry: the
checkout moved mid-run, or the captured diff base is not on the base branch's
history, so the review inputs no longer match the branch/SHA/base the ledger
would stamp. Nothing was reviewed. Re-run /pr-check from step 1.
PINABORTRETRY
                    give_back 7
                fi
            fi
        fi
        if [ "$panel_rc" -eq 5 ]; then
            [ -z "$docs_audit_panel_findings" ] || printf '%s\n' "$docs_audit_panel_findings"
            printf '%s\n' "$docs_audit_panel_avail_lines" | grep -v '^panel-availability: ' >&2
            echo "/pr-check ABORT - docs-audit critic-panel.sh exit 5: the panel could not record its result (CR-ledger append failed, or git metadata or diff computation failed). Nothing is certified; any findings above are NOT saved. Fix the cause and re-run /pr-check from step 1." >&2
            bash "$round_script" settle --branch "$branch" --head "$docs_audit_head" \
                || echo "docs-audit-panel: review-round.sh settle failed (reason above); a start at another head may wait two hours for this round" >&2
            exit 5
        fi
        if [ "$panel_rc" -ne 0 ]; then
            if [ "$panel_rc" -eq 6 ]; then
                case "$docs_audit_panel_avail_lines" in
                *"could not record certify-refused"*)
                    echo "/pr-check ABORT - docs-audit critic-panel.sh exit 6 and the refusal could not be recorded on the CR ledger, so nothing would hold the CR marker closed. Fix the ledger path and re-run /pr-check from step 1." >&2
                    give_back 7
                    ;;
                esac
                echo "docs-audit critic panel REFUSED to certify this run (exit 6: the citation-guard digest could not be computed - fix sha256sum/shasum); the CR marker stays held at this SHA until the panel is re-run on a new HEAD" >&2
            elif [ "$panel_rc" -eq 9 ]; then
                echo "docs-audit critic panel found no cross-family critic (exit 9: review-family mode, reason in the panel lines below); the CR marker and the merge gate hold this head until a cross-family critic passes" >&2
            elif [ "$panel_rc" -eq 2 ]; then
                case "$docs_audit_panel_avail_lines" in
                *"mktemp failed"*)
                    echo "docs-audit cross-model critic unavailable (exit 2: critic-panel: mktemp failed - check free space in TMPDIR) - record any panel-availability unavailable rows; under CR_REQUIRE_CROSS_MODEL the marker will stay closed until a non-Claude critic records avail ok" >&2
                    ;;
                *)
                    echo "docs-audit cross-model critic unavailable (exit 2: usage error: ${docs_audit_panel_avail_lines%%$'\n'*}) - record any panel-availability unavailable rows; under CR_REQUIRE_CROSS_MODEL the marker will stay closed until a non-Claude critic records avail ok" >&2
                    ;;
                esac
            else
                echo "docs-audit cross-model critic unavailable (all critics failed) - record any panel-availability unavailable rows; under CR_REQUIRE_CROSS_MODEL the marker will stay closed until a non-Claude critic records avail ok" >&2
            fi
            echo "docs-audit: no critic ok row from this run - ready-check item 4 and the merge gate hold this head until a re-run records avail ok" >&2
            close_failed_round "$panel_rc"
            docs_audit_panel_findings=""
        else
            give_back_unanswered || :
        fi
    fi
    [ -n "$docs_audit_panel_avail_lines" ] && printf '%s\n' "$docs_audit_panel_avail_lines" >&2
    [ -n "$docs_audit_panel_findings" ] && printf '%s\n' "$docs_audit_panel_findings"
fi

exit 0
