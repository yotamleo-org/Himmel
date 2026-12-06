#!/usr/bin/env bash
# orphan-branches.sh — detect pushed branches with no PR + report chain health.
# (the lean-invoke branch→PR orphan guard.)
#
# THE INVARIANT (the durable signal, not session liveness):
#   Every branch on origin must have a PR. A branch WITH a PR survives its
#   session; one WITHOUT one depends on a process staying alive. A resident
#   claude.exe is not evidence work is progressing, and an exited session is
#   not evidence work finished — so this keys off branch+PR pairing, never
#   process liveness.
#
# HOW IT AVOIDS THE FALSE-POSITIVE TRAP: a global
#   `gh pr list --state all --limit 1000` is TRUNCATED past ~999 refs, so a
#   "is my branch in that list" membership test flags every older branch as
#   orphaned — 81 false positives on 2026-07-28. This lib NEVER issues a
#   headless `gh pr list`: it queries PER-BRANCH (`gh pr list --head <branch>`),
#   scoped to one branch so it is bounded and never truncated by the global
#   cap. Candidates are narrowed locally first (pure git) by a date window +
#   protected-name exclude + count cap, and EVERY bound is stated in the output
#   (silent truncation reads as "covered everything" — the exact failure this
#   guard exists to fix). After a SQUASH merge the source branch still reads
#   ahead of main, so `ahead=N` is NOT used as an unmerged signal — PR STATE
#   (none/open/merged) is the signal, queried per-branch.
#
# CHAIN HEALTH — five states, the furthest stage a branch reached:
#   pushed     on origin, NO pr  (the orphan — the failure class)        [WARN]
#   pr         open pr, ci not green                                        [info]
#   ci-green   open pr, all checks passing                                  [info]
#   merged     merged pr (propagation not confirmed)                       [info]
#   propagated merged pr whose squash commit reached the public clone       [info]
#   (closed — a branch whose only pr was closed-unmerged; abandoned work,
#    reported as a truncated chain, never an orphan.)
# A branch still on origin is by definition not fully shipped: the merge flow
# deletes the source branch on success, so `propagated` self-removes. A scan of
# current origin branches therefore surfaces the TRUNCATED chains.
#
# Sourced by check_c17 (scripts/himmel-doctor.sh); also directly runnable for
# an ad-hoc scan (`bash scripts/lib/orphan-branches.sh`).
#
# Seams (test overrides — same shape as scripts/lib/branch-shipped.sh):
#   FORGE=github              bypass origin detection (forge seam)
#   GH_CMD=<path>             override the `gh` binary for the per-branch pr query
#   ORPHAN_BRANCH_DAYS=N      date window in days (default 30)
#   ORPHAN_BRANCH_MAX=N       cap on branches scanned (default 50)
#   ORPHAN_BRANCH_IGNORE=     space-separated glob patterns to always skip
#   ORPHAN_BRANCH_TIMEOUT=N   per-call gh timeout seconds (default 15)
#   ORPHAN_BRANCH_FETCH=1     `git fetch origin` before scanning (default off)
#   ORPHAN_PUBLIC_CLONE=<dir> public clone dir (propagated state; maintainer only)
#   OB_PRIMARY=<dir>          primary repo dir (dual-mode run only)
#
# DO NOT add set -e / set -euo pipefail at file scope — this is a sourced
# library; that would leak into the sourcing shell. Guard internally.

_OB_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/forge.sh
# shellcheck disable=SC1091
. "$_OB_LIB_DIR/forge.sh"

_ob_timeout_cmd() {
    if command -v timeout >/dev/null 2>&1; then printf 'timeout'
    elif command -v gtimeout >/dev/null 2>&1; then printf 'gtimeout'; fi
}

_ob_bounded() {
    local secs="$1" outfile="$2" primary="$3"; shift 3
    (
        set +m
        ( cd "$primary" && exec "$@" ) >"$outfile" 2>/dev/null &
        local pid=$! rc="" i=0
        while [ "$i" -lt "$secs" ]; do
            if ! kill -0 "$pid" 2>/dev/null; then
                wait "$pid" 2>/dev/null; rc=$?
                break
            fi
            sleep 1
            i=$((i + 1))
        done
        if [ -z "$rc" ]; then
            if kill -0 "$pid" 2>/dev/null; then
                kill "$pid" 2>/dev/null
                sleep 1
                kill -9 "$pid" 2>/dev/null
            fi
            wait "$pid" 2>/dev/null
            rc=124
        fi
        exit "$rc"
    )
}

_ob_forge_ok() {
    local f
    f="$(cd "$1" 2>/dev/null && forge_detect 2>/dev/null)" || return 1
    [ "$f" = github ]
}

_ob_fetch() {
    local tcmd; tcmd="$(_ob_timeout_cmd)"
    if [ -n "$tcmd" ]; then
        "$tcmd" 60 git -C "$1" fetch origin --prune >/dev/null 2>&1
    else
        _ob_bounded 60 /dev/null "$1" git fetch origin --prune
    fi
}

# shellcheck disable=SC2016  # a jq program: $r/$c are jq variables, not shell expansions
_OB_LIST_JQ='
def ci:
  (.statusCheckRollup // []) as $r
  | if ($r | length) == 0 then "none"
    elif any($r[]; ((.status // "COMPLETED") != "COMPLETED") or ((.state // "") == "PENDING") or ((.state // "") == "EXPECTED")) then "pending"
    elif any($r[]; ((.conclusion // "") as $c | $c == "FAILURE" or $c == "TIMED_OUT" or $c == "CANCELLED" or $c == "ACTION_REQUIRED" or $c == "STARTUP_FAILURE" or $c == "STALE") or ((.state // "") == "FAILURE") or ((.state // "") == "ERROR")) then "failed"
    else "green" end;
.[] | [.number, .state, (.mergeCommit.oid // "-"), ci] | @tsv'

_ob_gh_list() {
    local primary="$1" branch="$2" secs="${ORPHAN_BRANCH_TIMEOUT:-15}" tcmd tmp
    tcmd="$(_ob_timeout_cmd)"
    tmp=$(mktemp -t ob-gh.XXXXXX) || { _ob_out=""; _ob_rc=1; return 0; }
    if [ -n "$tcmd" ]; then
        (cd "$primary" && "$tcmd" -k 2 "$secs" "${GH_CMD:-gh}" pr list --head "$branch" \
            --state all --limit 100 \
            --json number,state,mergeCommit,statusCheckRollup --jq "$_OB_LIST_JQ") \
            >"$tmp" 2>/dev/null
        _ob_rc=$?
    else
        _ob_bounded "$secs" "$tmp" "$primary" "${GH_CMD:-gh}" pr list --head "$branch" \
            --state all --limit 100 \
            --json number,state,mergeCommit,statusCheckRollup --jq "$_OB_LIST_JQ"
        _ob_rc=$?
    fi
    _ob_out="$(cat "$tmp" 2>/dev/null)"
    rm -f "$tmp"
}

_ob_is_propagated() {
    local oid="$1" pub="$2"
    [ -n "$oid" ] && [ "$oid" != "-" ] && [ -n "$pub" ] && [ -d "$pub" ] \
        && git -C "$pub" cat-file -e "$oid" >/dev/null 2>&1
}

_ob_is_ignored() {
    local n="$1" pat
    case "$n" in
        ""|main|master|HEAD|dev|develop) return 0 ;;
    esac
    [ -n "$_ob_default" ] && [ "$n" = "$_ob_default" ] && return 0
    for pat in $_ob_ignore_globs; do
        # shellcheck disable=SC2254  # $pat MUST glob here — these are user-supplied
        case "$n" in $pat) return 0 ;; esac
    done
    return 1
}

_ob_classify() {
    local primary="$1" branch="$2"
    if [ "$_ob_rc" -ne 0 ]; then
        printf 'uncertain: %s (forge unreachable)\n' "$branch"; return
    fi
    local has_any=0 merged_oid="" open_num="" open_ci="" open_rank=0 has_closed=0 num state oid ci rank
    while IFS="$(printf '\t')" read -r num state oid ci; do
        [ -n "$num" ] || continue
        has_any=1
        case "$state" in
            MERGED) [ -n "$merged_oid" ] || merged_oid="${oid:--}" ;;
            OPEN)
                case "$ci" in
                    pending) rank=4 ;;
                    failed)  rank=3 ;;
                    none)    rank=2 ;;
                    green)   rank=1 ;;
                    *)       rank=4; ci=pending ;;
                esac
                if [ "$rank" -gt "$open_rank" ]; then
                    open_rank="$rank"; open_num="$num"; open_ci="$ci"
                fi ;;
            CLOSED) has_closed=1 ;;
        esac
    done <<EOF
$_ob_out
EOF
    if [ "$has_any" -eq 0 ]; then
        printf 'ORPHAN %s\n' "$branch"; return
    fi
    if [ -n "$merged_oid" ]; then
        if _ob_is_propagated "$merged_oid" "$_ob_public"; then
            printf 'chain: propagated %s\n' "$branch"
        else
            printf 'chain: merged %s\n' "$branch"
        fi
        return
    fi
    if [ -n "$open_num" ]; then
        if [ "$open_ci" = green ]; then
            printf 'chain: ci-green %s (pr #%s)\n' "$branch" "$open_num"
        else
            printf 'chain: pr %s (pr #%s, ci=%s)\n' "$branch" "$open_num" "$open_ci"
        fi
        return
    fi
    if [ "$has_closed" -eq 1 ]; then
        printf 'chain: closed %s\n' "$branch"; return
    fi
    printf 'uncertain: %s (unrecognized pr states)\n' "$branch"
}

orphan_branch_scan() {
    local primary="${1:-${OB_PRIMARY:-}}"
    [ -n "$primary" ] || primary="$(git rev-parse --show-toplevel 2>/dev/null || true)"
    if [ -z "$primary" ] || [ ! -d "$primary" ]; then
        echo "orphan-branches: no git repo to scan (skipped)"
        return 0
    fi
    if ! _ob_forge_ok "$primary"; then
        echo "orphan-branches: skipped (forge not github; gh orphan scan is a github concern)"
        return 0
    fi

    local days="${ORPHAN_BRANCH_DAYS:-30}"
    days=$((10#$days))
    local max="${ORPHAN_BRANCH_MAX:-50}"
    _ob_public="${ORPHAN_PUBLIC_CLONE:-}"
    _ob_default="$(git -C "$primary" symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##' || true)"
    _ob_ignore_globs="${ORPHAN_BRANCH_IGNORE:-}"

    local fetched="no"
    if [ "${ORPHAN_BRANCH_FETCH:-0}" = "1" ]; then
        _ob_fetch "$primary" && fetched="yes"
    fi

    local cutoff now
    now="$(date +%s)"
    cutoff=$(( now - 10#$days * 86400 ))
    local candidates=() name cdate n=0
    while IFS=' ' read -r name cdate; do
        [ -n "$name" ] || continue
        case "$name" in origin/*) name="${name#origin/}" ;; *) continue ;; esac
        _ob_is_ignored "$name" && continue
        case "$cdate" in ''|*[!0-9]*) cdate="$cutoff" ;; esac
        [ "$cdate" -ge "$cutoff" ] || continue
        candidates+=("$name")
        n=$((n + 1))
        [ "$n" -ge "$max" ] && break
    done <<EOF
$(git -C "$primary" for-each-ref --sort=-committerdate --format='%(refname:short) %(committerdate:unix)' refs/remotes/origin/ 2>/dev/null)
EOF

    local ig="main|master|HEAD|dev|develop"
    [ -n "$_ob_default" ] && ig="$ig|$_ob_default"
    [ -n "$_ob_ignore_globs" ] && ig="$ig $_ob_ignore_globs"
    printf "orphan-branches: scanning %d candidate(s) window=%dd max=%d per-branch-limit=100 ignore='%s' fetch=%s\n" \
        "${#candidates[@]}" "$days" "$max" "$ig" "$fetched"

    if [ "${#candidates[@]}" -eq 0 ]; then
        echo "orphan-branches: no candidate remote branches in window (refs as of last fetch; set ORPHAN_BRANCH_FETCH=1 to refresh)"
        return 0
    fi

    local b
    for b in "${candidates[@]}"; do
        _ob_gh_list "$primary" "$b"
        if [ "$_ob_rc" -eq 0 ] && [ -z "$_ob_out" ]; then
            _ob_gh_list "$primary" "$b"
        fi
        _ob_classify "$primary" "$b"
    done
    return 0
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    _ob_primary="${OB_PRIMARY:-$(git rev-parse --show-toplevel 2>/dev/null || true)}"
    _ob_report="$(orphan_branch_scan "$_ob_primary" 2>&1)"
    printf '%s\n' "$_ob_report"
    if printf '%s\n' "$_ob_report" | grep -q '^ORPHAN '; then exit 1; fi
    exit 0
fi
