#!/usr/bin/env bash
# forge-github.sh — GitHub backend for the forge seam.
#
# Today's `gh` logic, MOVED not rewritten (the lift-and-shift regression guard,
# spec §7). Every verb shells out to `${GH_CMD:-gh}` so the existing GH_CMD test
# seam keeps working. Sourced by forge.sh; not run directly.

_gh() { "${GH_CMD:-gh}" "$@"; }

_FORGE_GH_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/coderabbit-trigger-ledger.sh
# shellcheck disable=SC1091  # sourced at runtime; checked standalone by pre-commit
. "$_FORGE_GH_LIB_DIR/coderabbit-trigger-ledger.sh"
# shellcheck source=scripts/lib/coderabbit-available.sh
# shellcheck disable=SC1091
. "$_FORGE_GH_LIB_DIR/coderabbit-available.sh"

if ! declare -f warn >/dev/null 2>&1; then
    warn() { echo "forge(github): $*" >&2; }
fi

_gh_trigger_cr() {
    # shellcheck disable=SC2119 # optional [<dir>] arg; "$@" would pass the PR ref as the dir
    cr_app_configured || return 0

    local meta num sha url repo
    meta=$(_gh pr view "$1" --json number,headRefOid,url \
              --jq '"\(.number) \(.headRefOid) \(.url)"' 2>/dev/null) || return 0
    num=${meta%% *}; meta=${meta#* }
    sha=${meta%% *}; url=${meta#* }
    if [ -z "$num" ] || [ -z "$sha" ] || [ -z "$url" ] || [ "$url" = "$sha" ]; then
        warn "WARNING: could not resolve the PR number/head/url for '$1' — post '@coderabbitai review' manually if this PR needs a review"
        return 0
    fi

    repo=${url#*github.com/}
    repo=${repo%%/pull/*}
    if [ -z "$repo" ] || [ "$repo" = "$url" ]; then
        warn "WARNING: could not parse owner/repo from '$url'; trigger the review manually"
        return 0
    fi

    cr_trigger_post_review "$sha" "$num" "$repo" 0
    return 0
}

gh_forge_auth_status() {
    _gh auth status >/dev/null 2>&1
}

gh_forge_repo_nwo() {
    _gh repo view --json nameWithOwner -q .nameWithOwner
}

gh_forge_default_branch() {
    _gh repo view --json defaultBranchRef -q .defaultBranchRef.name
}

gh_forge_user_slug() {
    _gh api user -q .login
}

gh_forge_pr_find_open() {
    local branch="$1"
    _gh pr list --head "$branch" --state open --json number --jq '.[0].number // ""'
}

gh_forge_pr_create() {
    local title="$1" body="$2" base="$3" head="$4"
    _gh pr create --title "$title" --body "$body" --base "$base" --head "$head" || return $?
    _gh_trigger_cr "$head"
}

gh_forge_pr_set_body() {
    local number="$1" body="$3"
    _gh pr edit "$number" --body "$body" || return $?
    _gh_trigger_cr "$number"
}

gh_forge_pr_mergeable() {
    local ref="$1"
    local meta base_name head_oid
    meta=$(_gh pr view "$ref" --json baseRefName,headRefOid \
              --jq '.baseRefName + " " + .headRefOid' 2>/dev/null) || return 0
    [ -z "$meta" ] && return 0
    base_name=${meta%% *}
    head_oid=${meta##* }
    if [ -z "$base_name" ] || [ -z "$head_oid" ] || [ "$base_name" = "$head_oid" ]; then
        echo "UNKNOWN"; return 0
    fi

    local base_commit
    base_commit=$(git rev-parse --verify --quiet "refs/remotes/origin/$base_name^{commit}") \
        || base_commit=$(git rev-parse --verify --quiet "$base_name^{commit}") \
        || { echo "UNKNOWN"; return 0; }

    git rev-parse --verify --quiet "$head_oid^{commit}" >/dev/null \
        || { echo "UNKNOWN"; return 0; }

    local rc=0
    git merge-tree --write-tree "$base_commit" "$head_oid" >/dev/null 2>&1 || rc=$?
    case "$rc" in
        0) echo "MERGEABLE" ;;
        1) echo "CONFLICTING" ;;
        *) echo "UNKNOWN" ;;
    esac
}

gh_forge_pr_has_merged() {
    local branch="$1"
    _gh pr list --head "$branch" --state merged --json number --jq 'length'
}

gh_forge_issue_create() {
    local repo="$1" title="$2" body="$3" label="$4"
    _gh issue create --repo "$repo" --title "$title" --body "$body" --label "$label"
}

_gh_is_cosmetic_branch_delete() {
    printf '%s' "$1" | grep -qE "failed to run git: fatal: '?main'? is already used by worktree"
}

gh_forge_pr_merge() {
    local number="$1" head="${2:-}"
    local out rc=0
    if [ -z "$head" ]; then
        echo "ERR forge(github): refusing to merge PR #$number without a vetted head SHA — the head binding is mandatory." >&2
        return 4
    fi
    local -a match=(--match-head-commit "$head")
    if declare -F forge_pre_merge_attempt >/dev/null 2>&1; then
        forge_pre_merge_attempt "$number" "$head" 1 || return 10
    fi
    out=$(_gh pr merge "$number" --squash --delete-branch "${match[@]+"${match[@]}"}" 2>&1) || rc=$?
    if declare -F forge_post_merge_attempt >/dev/null 2>&1; then
        forge_post_merge_attempt "$number" "$head" 1 "$rc" "$out" >/dev/null 2>&1 || true
    fi
    if [ "$rc" -eq 0 ]; then
        echo "forge(github): merged PR #$number${head:+ (bound to vetted head $head)}"
        return 0
    fi
    if _gh_is_cosmetic_branch_delete "$out"; then
        echo "forge(github): merged PR #$number (local branch-delete cosmetic-fail, ignored)"
        return 0
    fi
    if [ "${GH_ADMIN_MERGE_OK:-0}" != "1" ]; then
        echo "ERR forge(github): plain squash merge of PR #$number failed:" >&2
        printf '%s\n' "$out" >&2
        return 4
    fi
    if declare -F forge_pre_merge_attempt >/dev/null 2>&1; then
        forge_pre_merge_attempt "$number" "$head" 2 || return 10
    fi
    echo "forge(github): plain merge failed; GH_ADMIN_MERGE_OK=1 — retrying with --admin" >&2
    rc=0
    out=$(_gh pr merge "$number" --squash --admin --delete-branch "${match[@]+"${match[@]}"}" 2>&1) || rc=$?
    if declare -F forge_post_merge_attempt >/dev/null 2>&1; then
        forge_post_merge_attempt "$number" "$head" 2 "$rc" "$out" >/dev/null 2>&1 || true
    fi
    if [ "$rc" -eq 0 ]; then
        echo "forge(github): merged PR #$number (--admin fallback${head:+, bound to vetted head $head})"
        return 0
    fi
    if _gh_is_cosmetic_branch_delete "$out"; then
        echo "forge(github): merged PR #$number (--admin fallback; cosmetic-fail, ignored)"
        return 0
    fi
    echo "ERR forge(github): gh pr merge --admin failed:" >&2
    printf '%s\n' "$out" >&2
    return 4
}

gh_forge_change_id() {
    gh_forge_pr_find_open "$@"
}

gh_forge_change_view() {
    if [ "$#" -eq 2 ]; then
        [[ $1 =~ ^[1-9][0-9]*$ && $2 =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || return 1
        _gh api --hostname github.com "repos/$2/pulls/$1" \
            --jq '{id: (.number | tostring), head: .head.sha, base: .base.ref, base_sha: .base.sha, base_repo: .base.repo.full_name, head_repo: .head.repo.full_name, title: .title, state: (.state | ascii_upcase), merged: .merged} | tojson'
        return $?
    fi
    _gh pr view "$1" --json number,headRefOid,baseRefName,title,state \
        --jq '{id: (.number | tostring), head: .headRefOid, base: .baseRefName, title: .title, state: .state, merged: (.state == "MERGED")} | tojson'
}

gh_forge_repo_id() {
    gh_forge_repo_nwo
}

_gh_pr_checks() {
    local ref="$1"; shift
    if [ -n "$ref" ]; then _gh pr checks "$ref" "$@"; else _gh pr checks "$@"; fi
}

gh_forge_checks() {
    local ref="$1"; shift
    if [ "$#" -eq 0 ]; then
        set -- --json bucket,name --jq '.[] | "\(.bucket)\t\(.name)"'
    fi
    _gh_pr_checks "$ref" "$@"
}
