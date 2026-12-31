#!/usr/bin/env bash
# pr-check-offbox-checkout.sh — on a test machine: says what a suite wrote into the checkout, and puts the checkout back.
# Usage: bash pr-check-offbox-checkout.sh check|restore <checkout> <commit>
# Exit: 0 the checkout is at the commit, with nothing changed; 1 it is not (the paths are printed); 2 no answer.
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_PREFIX GIT_IMPLICIT_WORK_TREE GIT_GRAFT_FILE GIT_REPLACE_REF_BASE GIT_SHALLOW_FILE GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
export GIT_CONFIG_NOSYSTEM=1 GIT_ATTR_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
verb=${1:-} dir=${2:-} commit=${3:-}
[ -d "$dir" ] && [ -n "$commit" ] || exit 2
g() {
    git --no-optional-locks -C "$dir" --work-tree=. -c core.hooksPath=/dev/null -c core.fsmonitor=false \
        -c core.excludesFile=/dev/null -c core.attributesFile=/dev/null "$@"
}
repos_left() { find "$dir" -mindepth 2 -name .git -prune "$@"; }
check() {
    local head branch status found
    [ ! -L "$dir" ] || { echo "a link in its place"; return 1; }
    head=$(g rev-parse --verify HEAD) && status=$(g status --porcelain --untracked-files=all) && found=$(repos_left -print) || return 2
    branch=$(g symbolic-ref --short -q HEAD) || branch=""
    if [ "$head" = "$commit" ] && [ "$branch" = offbox ] && [ -z "$status$found" ]; then return 0; fi
    {
        [ "$head" = "$commit" ] || echo HEAD
        [ "$branch" = offbox ] || echo branch
        [ -z "$status" ] || printf '%s\n' "$status" | cut -c4-
        [ -z "$found" ] || printf '%s\n' "$found"
    }
    return 1
}
case "$verb" in
    check) check ;;
    restore)
        [ ! -L "$dir" ] && [ "$(g symbolic-ref --short HEAD)" = offbox ] || exit 2
        repos_left -exec rm -rf {} + && g reset -q --hard "$commit" && g clean -qffd || exit 2
        check ;;
    *) exit 2 ;;
esac
