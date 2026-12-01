#!/usr/bin/env bash
# scripts/handover/chief-kit/close-facts.sh - SOURCED, never run. The local
# merged-or-not proof for a finished worker's branch: built from the worker doc
# and the repo's own refs, with no `gh` and no network call.
#
#   doc_ready_head <doc> <pr>                  newest `READY <pr> <40-hex> GREEN` head
#   doc_pr <doc>                               the PR of the newest READY or MERGED bullet
#   merged_commit_of <repo> <pr>               the one first-parent commit on origin/main ending (#<pr>)
#   is_pr_subject <subject> <pr>               rc 0 when the subject ends "(#<pr>)"
#   pr_merged_commit <repo> <pr>               GitHub's "<merge sha> <merged-at> <head oid>" when merged, nothing when not, rc 1 unreadable
#   doc_merged_prs <repo> <doc>                one "<pr> <sha> <merged-at>" line per merged READY PR of the doc, rc 1 unreadable
#   doc_repo <doc>                             the repo that holds the doc's worktree, or its bucket's registry repo
# pr_merged_commit and doc_merged_prs are the only functions here that call gh (bounded, CLOSE_FACTS_GH).
#   merged_proof <repo> <doc> <branch> <tip>   one cache row when M1 to M4 all hold
#   no_work_proof <repo> <doc> <branch> <tip>  a 0-row branch cache when the branch holds nothing to lose
#   write_branch_cache <repo> <branch> [<row>] a branch-scoped `worktree.sh --pr-cache` file
#   successor_live <doc> <predecessor 0|1> <named successor>  the named successor holds its lock, or a later RESUME doc keeps it live
#   later_successor_live <doc>                 a later-lettered RESUME doc beside <doc> holds a lock or names a worktree <doc> names
#
# A proof only feeds `worktree.sh prune --only --pr-cache` a cache row; it never
# decides a prune. Every failure prints nothing, so a missing proof keeps work.
# Sourced by close-sweep.sh, the batched sweep.
# bash 3.2-safe.

_CF_HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../../lib/git-clean.sh
. "$_CF_HERE/../../lib/git-clean.sh" || return 1
# shellcheck source=../../lib/worker-identity.sh
. "$_CF_HERE/../../lib/worker-identity.sh" || return 1

cf_git() {
    local repo="$1"; shift
    git_clean -C "$repo" "$@"
}

origin_nwo() {
    local url path
    url=$(cf_git "$1" remote get-url origin) || return 1
    case "$url" in
        https://github.com/*|http://github.com/*) path="${url#*github.com/}" ;;
        git@github.com:*) path="${url#git@github.com:}" ;;
        ssh://git@github.com/*) path="${url#ssh://git@github.com/}" ;;
        *) return 1 ;;
    esac
    path="${path%.git}"
    path="${path%/}"
    case "$path" in
        */*) printf '%s\n' "$path" ;;
        *) return 1 ;;
    esac
}

doc_ready_head() {
    local doc="$1" pr="$2" line rest found=""
    [ -f "$doc" ] || return 0
    while IFS= read -r line; do
        rest=$(printf '%s\n' "$line" | sed -E 's/^- ([0-9]{1,2}:[0-9]{2} )?(\*\*)?//')
        if [[ $rest =~ ^READY[[:space:]]+#?([0-9]+)[[:space:]]+([0-9a-f]{40})[[:space:]]+GREEN([^A-Za-z0-9_]|$) ]] \
            && [ "${BASH_REMATCH[1]}" = "$pr" ]; then
            found="${BASH_REMATCH[2]}"
        fi
    done < <(grep -E '^- ([0-9]{1,2}:[0-9]{2} )?(\*\*)?READY' "$doc")
    if [ -n "$found" ]; then printf '%s\n' "$found"; fi
    return 0
}

doc_pr() {
    [ -f "$1" ] || return 0
    grep -E '^- ([0-9:]+ )?(\*\*)?(READY|MERGED)' "$1" | grep -oE '(READY|MERGED)[ #-]+(PR[ #]+)?[0-9]+' | tail -n 1 | grep -oE '[0-9]+$' || true
}

is_pr_subject() {
    case "$1" in
        *"(#$2)") return 0 ;;
    esac
    return 1
}

merged_commit_of() {
    local hits="" sha subj n=0
    while IFS=$'\t' read -r sha subj; do
        is_pr_subject "$subj" "$2" || continue
        hits="$sha"
        n=$((n + 1))
    done < <(cf_git "$1" log --first-parent -2000 --format='%H%x09%s' refs/remotes/origin/main 2>/dev/null)
    if [ "$n" = "1" ]; then printf '%s\n' "$hits"; fi
    return 0
}

cf_bounded() {
    local bound="${CLOSE_FACTS_GH_TIMEOUT:-30}" n unit
    n="${bound%[smhd]}"
    unit="${bound#"$n"}"
    case "$n" in ''|*[!0-9]*) n=30; unit=s ;; esac
    case "$unit" in m) n=$((n * 60)) ;; h) n=$((n * 3600)) ;; d) n=$((n * 86400)) ;; esac
    bound="$n"
    if [ -z "${CLOSE_FACTS_NO_TIMEOUT:-}" ] && command -v timeout >/dev/null 2>&1; then
        timeout -k 5 "$bound" "$@"
        return
    fi
    python3 -c 'import os, signal, subprocess, sys
p = subprocess.Popen(sys.argv[2:], start_new_session=True)
try:
    sys.exit(p.wait(timeout=float(sys.argv[1])))
except subprocess.TimeoutExpired:
    os.killpg(p.pid, signal.SIGKILL)
    sys.exit(124)' "$bound" "$@"
}

pr_merged_commit() {
    local repo="$1" pr="$2" gh nwo json parsed state sha ts head
    gh="${CLOSE_FACTS_GH:-${CLOSE_WRAPPED_WORKER_GH:-$_CF_HERE/../../lib/gh-read.sh}}"
    [ -e "$gh" ] || gh=gh
    nwo=$(origin_nwo "$repo") || return 1
    json=$(GH_READ_QUIET=1 cf_bounded "$gh" pr view "$pr" --repo "$nwo" --json state,mergeCommit,mergedAt,headRefOid) || return 1
    parsed=$(printf '%s' "$json" | jq -r '[.state, (.mergeCommit.oid // ""), (.mergedAt // ""), (.headRefOid // "")] | join("\u001f")') || return 1
    IFS=$'\037' read -r state sha ts head <<< "$parsed"
    case "$state" in
        MERGED) [ -n "$sha" ] && [ -n "$ts" ] || return 1
                printf '%s %s %s\n' "$sha" "$ts" "$head" ;;
        OPEN|CLOSED) ;;
        *) return 1 ;;
    esac
    return 0
}

doc_ready_prs() {
    local line rest seen=" "
    [ -f "$1" ] || return 0
    while IFS= read -r line; do
        rest=$(printf '%s\n' "$line" | sed -E 's/^- ([0-9]{1,2}:[0-9]{2} )?(\*\*)?//')
        if [[ $rest =~ ^READY[[:space:]]+#?([0-9]+)[[:space:]]+([0-9a-f]{40})[[:space:]]+GREEN([^A-Za-z0-9_]|$) ]]; then
            case "$seen" in *" ${BASH_REMATCH[1]} "*) continue ;; esac
            seen="$seen${BASH_REMATCH[1]} "
            printf '%s\n' "${BASH_REMATCH[1]}"
        fi
    done < <(grep -E '^- ([0-9]{1,2}:[0-9]{2} )?(\*\*)?READY' "$1")
    return 0
}

doc_merged_prs() {
    local repo="$1" pr res sha ts head
    while IFS= read -r pr; do
        res=$(pr_merged_commit "$repo" "$pr") || return 1
        [ -n "$res" ] || continue
        read -r sha ts head <<< "$res"
        printf '%s %s %s\n' "$pr" "$sha" "$ts"
    done < <(doc_ready_prs "$2")
    return 0
}

doc_repo() {
    local doc="$1" cand common above="" abs rel bucket reg path
    [ -f "$doc" ] || return 0
    while IFS= read -r cand; do
        [ -n "$cand" ] && [ -d "$cand" ] || continue
        common=$(cf_git "$cand" rev-parse --path-format=absolute --git-common-dir) || continue
        case "$common" in
            */.git) printf '%s\n' "${common%/.git}"; return 0 ;;
        esac
    done < <({
        sed -n '1,20s/^resume_cwd:[[:space:]]*//p' "$doc" | head -n 1
        grep -oE "/[^\` ]*/\.claude/worktrees/[^\`) ]+" "$doc" | sed 's/[.,;:]*$//' | awk '!seen[$0]++'
        grep -oE "/[^\` ]*/\.t3/worktrees/[^\`) ]+" "$doc" | sed 's/[.,;:]*$//' | awk '!seen[$0]++'
    })
    cand=$(grep -oE "/[^\` ]*/\.claude/worktrees/[^\`) ]+" "$doc" | sed 's/[.,;:]*$//' | head -n 1)
    if [ -n "$cand" ]; then
        above="${cand%/.claude/worktrees/*}"
        if [ -d "$above" ]; then printf '%s\n' "$above"; return 0; fi
    fi
    abs="$(cd "$(dirname "$doc")" && pwd)/$(basename "$doc")"
    case "$abs" in
        */handovers/*) rel="${abs#*/handovers/}"; rel="${rel#*/}"; bucket="${rel%%/*}" ;;
        *) return 0 ;;
    esac
    reg="${HANDOVER_REGISTRY:-$HOME/.claude/handover/registry.json}"
    [ -n "$bucket" ] && [ -f "$reg" ] || return 0
    path=$(jq -r --arg b "$bucket" '[(.repos // {}) | to_entries[] | select((.value.bucket_name // .key) == $b) | (.value.path // "")][0] // ""' "$reg") || return 0
    if [ -n "$path" ] && [ -d "$path" ]; then printf '%s\n' "$path"; fi
    return 0
}

# merged_proof <repo> <doc> <branch> <tip>: one `<nwo>\t<branch>\tmerged\t<tip>`
# row when all four hold, else nothing:
#   M1 the doc's PR n has exactly one (#n) commit S on origin/main
#   M2 the branch tip is the doc's newest READY head H for n
#   M3 S changes exactly the files the PR changed
#   M4 merging H into S adds nothing (git merge-tree --write-tree S H is clean
#      and its tree is S's tree); an old git without --write-tree fails closed
merged_proof() {
    local repo="$1" doc="$2" branch="$3" tip="$4" pr head nwo s files_s mb files_h mt st
    pr=$(doc_pr "$doc")
    [ -n "$pr" ] || return 0
    head=$(doc_ready_head "$doc" "$pr")
    [ -n "$head" ] || return 0
    nwo=$(origin_nwo "$repo") || return 0
    s=$(merged_commit_of "$repo" "$pr")
    [ -n "$s" ] || return 0
    [ "$tip" = "$head" ] || return 0
    files_s=$(cf_git "$repo" diff --name-only "${s}^" "$s" | sort) || return 0
    [ -n "$files_s" ] || return 0
    mb=$(cf_git "$repo" merge-base "${s}^" "$head") || return 0
    files_h=$(cf_git "$repo" diff --name-only "$mb" "$head" | sort) || return 0
    [ "$files_s" = "$files_h" ] || return 0
    mt=$(cf_git "$repo" merge-tree --write-tree "$s" "$head") || return 0
    st=$(cf_git "$repo" rev-parse "${s}^{tree}") || return 0
    [ "$mt" = "$st" ] || return 0
    printf '%s\t%s\tmerged\t%s\n' "$nwo" "$branch" "$tip"
}

write_branch_cache() {
    local repo="$1" branch="$2" row="${3:-}" nwo n=0
    nwo=$(origin_nwo "$repo") || return 1
    printf '# nwo=%s\n# scope=branch %s\n' "$nwo" "$branch"
    if [ -n "$row" ]; then printf '%s\n' "$row"; n=1; fi
    printf '# complete rows=%s\n' "$n"
}

no_work_proof() {
    local repo="$1" doc="$2" branch="$3" tip="$4" ahead
    [ -z "$(doc_pr "$doc")" ] || return 0
    if [ -f "$doc" ] && grep -qE '^- ([0-9]{1,2}:[0-9]{2} )?(\*\*)?READY' "$doc"; then return 0; fi
    if cf_git "$repo" rev-parse --verify -q "refs/remotes/origin/$branch" >/dev/null 2>&1; then return 0; fi
    ahead=$(cf_git "$repo" rev-list --count "refs/remotes/origin/main..$tip") || return 0
    [ "$ahead" = "0" ] || return 0
    write_branch_cache "$repo" "$branch" || return 0
}

later_successor_live() {
    local doc="$1" sib_dir sib_label doc_worktrees cand lbase cl cwd
    sib_dir="$(dirname "$doc")"
    sib_label="$(worker_label "$doc")"
    [[ $sib_label =~ ^(N[0-9]+)[a-z]*$ ]] || return 1
    lbase="${BASH_REMATCH[1]}"
    doc_worktrees=$(grep -oE "/[^\` ]*/\.claude/worktrees/[^\`) ]+" "$doc" | sort -u)
    for cand in "$sib_dir"/*-RESUME.md; do
        [ -f "$cand" ] && [ ! -L "$cand" ] && [ "$cand" != "$doc" ] || continue
        cl="$(worker_label "$cand")"
        [[ $cl =~ ^${lbase}[a-z]*$ ]] && [[ $cl > $sib_label ]] || continue
        bash "$_CF_HERE/../queue-lock.sh" status "$cand" >/dev/null 2>&1 || return 0
        cwd="$(sed -n '1,20s/^resume_cwd:[[:space:]]*//p' "$cand" | head -n 1)"
        [ -n "$cwd" ] && [ -n "$doc_worktrees" ] && grep -qxF -- "$cwd" <<< "$doc_worktrees" && return 0
    done
    return 1
}

successor_live() {
    local doc="$1" predecessor="$2" named="$3"
    { [ "$predecessor" = "1" ] && ! bash "$_CF_HERE/../queue-lock.sh" status "$named" >/dev/null 2>&1; } || later_successor_live "$doc"
}
