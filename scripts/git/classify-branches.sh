#!/usr/bin/env bash
# classify-branches.sh - decide, per branch, whether its content is already in
# main. REPORT ONLY: this script never deletes, never pushes, never writes to
# the repo (first orchestration-MVP phase, Track 7.1).
#
# WHY THIS EXISTS
# The estate is unknowable: 321 local branches against 486 open tickets, and the
# two obvious tools both LIE about squash merges. `git log main..B` and
# `git cherry` each report a fully-landed branch as unlanded, because a squash
# merge rewrites every patch-id. Live example: claudex/himmel-1506-app-carry
# reads 3 commits "ahead" of main and was merged as fd8bff27 via PR #1557.
# Until a branch can be classified correctly, nothing can be pruned safely.
#
# ALGORITHM
#   1. PR merge state is PRIMARY. A merged PR whose head is this branch means
#      LANDED, full stop -- no content comparison needed. This resolves most of
#      the estate in one `gh` call.
#   2. The fallback is TIME-FREE, deliberately. An earlier draft proposed
#      "content-compare against main as of the branch's merge time", which is
#      circular: a merge time exists only for merged PRs -- exactly the
#      population step 1 already resolved. The fallback population is (a)
#      branches with no PR at all and (b) closed-unmerged-but-landed-via-another-PR
#      (this repo did that: public #551/#552 closed, content shipped in #553).
#      Neither has a time anchor, so we ask a question that needs none: does
#      every blob the branch introduced appear ANYWHERE in main's history?
#
# EXIT: 0 when the report was produced (whatever it says). Non-zero only on
# usage/environment errors -- a branch being AHEAD is a finding, not a failure.

# pipefail is load-bearing here, not decoration: several checks below read the
# status of a PIPELINE whose failure is the signal. Without it the pipeline
# reports the status of its LAST stage only, and a `|| sentinel` fallback
# becomes dead code that silently never fires.
set -uo pipefail

BASE="main"
PR_MAP=""
LIMIT=1000
PATTERN=""
VERBOSE=0

usage() {
    cat <<'EOF'
usage: classify-branches.sh [--base <ref>] [--pattern <glob>] [--pr-map <file>]
                            [--limit <n>] [--verbose]

Classifies every local branch against <base> (default: main) and prints one
line per branch. REPORT ONLY -- nothing is deleted.

  --base <ref>      compare against this ref (default: main)
  --pattern <glob>  only classify branches matching this glob
  --pr-map <file>   read PR head/state pairs from a TSV file instead of calling
                    gh. Format: <headRefName>\t<state>  (state: MERGED/CLOSED/OPEN)
                    Used by the test suite; also lets you work offline.
  --limit <n>       max PRs to fetch from gh (default: 1000)
  --verbose         also print the evidence behind each verdict

verdicts:
  LANDED   content is in <base> (merged PR, or every introduced blob present)
  AHEAD    content is NOT fully in <base> -- real unlanded work
  UNKNOWN  could not be determined (see the reason on the line)
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --base)    [ $# -ge 2 ] || { echo "classify-branches: --base needs a value" >&2; exit 2; }; BASE="$2"; shift 2 ;;
        --pattern) [ $# -ge 2 ] || { echo "classify-branches: --pattern needs a value" >&2; exit 2; }; PATTERN="$2"; shift 2 ;;
        --pr-map)  [ $# -ge 2 ] || { echo "classify-branches: --pr-map needs a value" >&2; exit 2; }; PR_MAP="$2"; shift 2 ;;
        --limit)   [ $# -ge 2 ] || { echo "classify-branches: --limit needs a value" >&2; exit 2; }; LIMIT="$2"; shift 2 ;;
        --verbose) VERBOSE=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "classify-branches: unknown argument '$1'" >&2; usage >&2; exit 2 ;;
    esac
done

git rev-parse --git-dir >/dev/null 2>&1 || {
    echo "classify-branches: not inside a git repository" >&2; exit 2; }
git rev-parse --verify --quiet "$BASE" >/dev/null || {
    echo "classify-branches: base ref '$BASE' does not exist" >&2; exit 2; }

PR_STATE_FILE=$(mktemp) || { echo "classify-branches: mktemp failed" >&2; exit 2; }
trap 'rm -f "$PR_STATE_FILE"' EXIT
PR_SOURCE="none"

if [ -n "$PR_MAP" ]; then
    [ -f "$PR_MAP" ] || { echo "classify-branches: --pr-map file '$PR_MAP' not found" >&2; exit 2; }
    cp "$PR_MAP" "$PR_STATE_FILE"
    PR_SOURCE="file:$PR_MAP"
elif command -v gh >/dev/null 2>&1; then
    if gh pr list --state all --limit "$LIMIT" \
         --json headRefName,state \
         --jq '.[] | [.headRefName, .state] | @tsv' > "$PR_STATE_FILE" 2>/dev/null; then
        PR_SOURCE="gh"
    else
        : > "$PR_STATE_FILE"
        PR_SOURCE="unavailable (gh failed -- content comparison only)"
    fi
else
    PR_SOURCE="unavailable (no gh on PATH -- content comparison only)"
fi

pr_state_for() {
    local _b="$1" _line _head _state _best=""
    while IFS=$'\t' read -r _head _state; do
        [ "$_head" = "$_b" ] || continue
        [ "$_state" = "MERGED" ] && { printf 'MERGED'; return 0; }
        [ -z "$_best" ] && _best="$_state"
    done < "$PR_STATE_FILE"
    printf '%s' "$_best"
}

blob_at_path_in_base() {
    local _path="$1" _blob="$2" _mb="$3" _tip _hit
    _tip=$(git ls-tree "$BASE" -- "$_path" 2>/dev/null | awk '{print $3}')
    [ -n "$_tip" ] && [ "$_tip" = "$_blob" ] && return 0
    _hit=$(git log "$_mb..$BASE" --find-object="$_blob" --format=%H --max-count=1 -- "$_path" 2>/dev/null)
    [ -n "$_hit" ] && return 0
    _hit=$(git log "$BASE" --find-object="$_blob" --format=%H --max-count=1 -- "$_path" 2>/dev/null)
    [ -n "$_hit" ] && return 2
    return 1
}

classify_by_content() {
    local _b="$1" _mb _status _path _blob _rc _missing=0 _premb=0 _checked=0 _firstmiss="" _diff

    _mb=$(git merge-base "$BASE" "$_b" 2>/dev/null) || _mb=""
    if [ -z "$_mb" ]; then
        VERDICT="UNKNOWN"; EVIDENCE="no merge-base with $BASE (unrelated history)"
        return 0
    fi

    if ! _diff=$(git diff --no-renames --name-status "$_mb" "$_b" 2>/dev/null); then
        VERDICT="UNKNOWN"; EVIDENCE="git diff --name-status failed for $_b"
        return 0
    fi

    while IFS=$'\t' read -r _status _path; do
        [ -n "$_status" ] || continue
        _checked=$((_checked + 1))
        case "$_status" in
            D)
                if git ls-tree -r --name-only "$BASE" -- "$_path" 2>/dev/null | grep -qxF "$_path"; then
                    _missing=$((_missing + 1))
                    [ -z "$_firstmiss" ] && _firstmiss="deletion of '$_path' not in $BASE"
                fi
                ;;
            *)
                _blob=$(git ls-tree "$_b" -- "$_path" 2>/dev/null | awk '{print $3}')
                if [ -z "$_blob" ]; then
                    _missing=$((_missing + 1))
                    [ -z "$_firstmiss" ] && _firstmiss="could not read blob for '$_path'"
                else
                    blob_at_path_in_base "$_path" "$_blob" "$_mb"; _rc=$?
                    if [ "$_rc" -eq 1 ]; then
                        _missing=$((_missing + 1))
                        [ -z "$_firstmiss" ] && _firstmiss="blob for '$_path' absent from $BASE history"
                    elif [ "$_rc" -eq 2 ]; then
                        _premb=$((_premb + 1))
                    fi
                fi
                ;;
        esac
    done <<< "$_diff"

    if [ "$_checked" -eq 0 ]; then
        VERDICT="LANDED"; EVIDENCE="no diff against $BASE"
    elif [ "$_missing" -eq 0 ] && [ "$_premb" -gt 0 ]; then
        VERDICT="UNKNOWN"; EVIDENCE="$_premb of $_checked path(s) match $BASE only before the merge-base (reverted?)"
    elif [ "$_missing" -eq 0 ]; then
        VERDICT="LANDED"; EVIDENCE="all $_checked path(s) present in $BASE history"
    else
        VERDICT="AHEAD"; EVIDENCE="$_missing of $_checked path(s) not in $BASE: $_firstmiss"
    fi
}

BASE_TIP=$(git rev-parse --short "$BASE" 2>/dev/null)
BASE_SHORT=$(git rev-parse --abbrev-ref "$BASE" 2>/dev/null) || BASE_SHORT="$BASE"
echo "# classify-branches: base=$BASE ($BASE_TIP)  pr-data=$PR_SOURCE"
echo "# REPORT ONLY -- no branch is modified or deleted."
echo

n_landed=0; n_ahead=0; n_unknown=0

while IFS= read -r branch; do
    [ -n "$branch" ] || continue
    [ "$branch" = "$BASE" ] || [ "$branch" = "$BASE_SHORT" ] && continue
    if [ -n "$PATTERN" ]; then
        # shellcheck disable=SC2254  # --pattern is DOCUMENTED as a glob; quoting
        case "$branch" in $PATTERN) ;; *) continue ;; esac
    fi

    state=$(pr_state_for "$branch")
    if [ "$state" = "MERGED" ]; then
        VERDICT="LANDED"; EVIDENCE="merged PR"
    else
        classify_by_content "$branch"
        if [ -n "$state" ] && [ "$VERDICT" = "LANDED" ]; then
            EVIDENCE="$EVIDENCE (PR state: $state)"
        fi
    fi

    case "$VERDICT" in
        LANDED)  n_landed=$((n_landed + 1)) ;;
        AHEAD)   n_ahead=$((n_ahead + 1)) ;;
        *)       n_unknown=$((n_unknown + 1)) ;;
    esac

    if [ "$VERBOSE" -eq 1 ]; then
        printf '%-8s %s\n           %s\n' "$VERDICT" "$branch" "$EVIDENCE"
    else
        printf '%-8s %s\n' "$VERDICT" "$branch"
    fi
done < <(git for-each-ref --format='%(refname:short)' refs/heads/)

echo
echo "# LANDED=$n_landed AHEAD=$n_ahead UNKNOWN=$n_unknown"
exit 0
