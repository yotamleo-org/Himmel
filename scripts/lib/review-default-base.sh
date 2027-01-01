# shellcheck shell=bash
# review-default-base.sh — the ONE ref a CR floor review's diff base
# must be an ancestor of.
cr_default_base_ref() {
    local ref
    if ref=$(git symbolic-ref -q refs/remotes/origin/HEAD 2>/dev/null) &&
        git rev-parse --verify -q "$ref^{commit}" >/dev/null 2>&1; then
        printf '%s\n' "$ref"; return 0
    fi
    git rev-parse --verify -q 'refs/remotes/origin/main^{commit}' >/dev/null 2>&1 || return 1
    printf '%s\n' refs/remotes/origin/main
}
