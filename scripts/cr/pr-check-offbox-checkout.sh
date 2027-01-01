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
    git --no-optional-locks -C "$dir" --git-dir=.git --work-tree=. -c core.hooksPath=/dev/null -c core.fsmonitor=false \
        -c core.excludesFile=/dev/null -c core.attributesFile=/dev/null "$@"
}
own_repo() { [ -d "$dir/.git" ] && [ ! -L "$dir/.git" ] && [ ! -e "$dir/.git/commondir" ]; }
repos_left() { find "$dir" -mindepth 2 -name .git -prune "$@"; }
check() {
    local head branch status found
    [ ! -L "$dir" ] || { echo "a link in its place"; return 1; }
    own_repo || { echo .git; return 1; }
    head=$(g rev-parse --verify HEAD) && status=$(g status --porcelain --no-renames --untracked-files=all) && found=$(repos_left -print) || return 2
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
changed_by_a_fresh_look() {
    local own objects
    objects=$(g rev-parse --path-format=absolute --git-path objects) && own=$(mktemp -d -t checkout-look.XXXXXX) || return 1  # prim-ok: runs alone, without scripts/lib
    (
        trap 'rm -rf "$own"' EXIT
        git init -q "$own/look" && cd "$dir" || exit 1
        export GIT_DIR="$own/look/.git" GIT_WORK_TREE=. GIT_OBJECT_DIRECTORY="$objects"
        git read-tree "$commit" && git -c core.excludesFile=/dev/null -c core.attributesFile=/dev/null status --porcelain --no-renames --untracked-files=all | sed -n '/^.[^ ]/s/^...//p'
    )
}
all_changes_seen() {
    local told real committed path flagged
    flagged=$(g ls-files -v) || return 1
    path=$(sed -n '/^[a-zS] /{s/^..//p;q;}' <<<"$flagged")
    [ -z "$path" ] || { echo "a write that the settings of this checkout hide: $path" >&2; return 1; }
    told=$(check) || [ $? = 1 ] || return 1
    committed=$(g diff --name-only --no-renames "$commit" HEAD) && real=$(changed_by_a_fresh_look) || return 1
    while IFS= read -r path; do
        [ -z "$path" ] || grep -qxF -e "$path" <<<"$told"$'\n'"$committed" || { echo "a write that the settings of this checkout hide: $path" >&2; return 1; }
    done <<<"$real"
}
case "$verb" in
    check) check ;;
    restore)
        [ ! -L "$dir" ] && own_repo && [ "$(g symbolic-ref --short HEAD)" = offbox ] && all_changes_seen && rm -f "$dir/.git/index.lock" || exit 2
        repos_left -exec rm -rf {} + && g reset -q --hard "$commit" && g clean -qffd || exit 2
        check ;;
    *) exit 2 ;;
esac
