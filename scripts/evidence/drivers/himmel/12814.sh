#!/usr/bin/env bash
# evidence: The cleanup of test-install-cr-gate.sh and the fast-local base removal of impacted-suites.sh each remove their own scratch worktree and leave alone a sibling worktree whose host path is not visible.
# not-shown: the other four callers of the helper (they need tools or a full checkout) and a real bwrap; a gitdir naming a nonexistent path stands in for an unmounted sibling
# mutate: scripts/lib/worktree-prune-scoped.sh::[ "${gd:0:${#base}+1}" = "$base/" ] || continue
set -u
unset GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT GIT_OBJECT_DIRECTORY GIT_DIR GIT_WORK_TREE GIT_IMPLICIT_WORK_TREE GIT_GRAFT_FILE GIT_INDEX_FILE GIT_NO_REPLACE_OBJECTS GIT_REPLACE_REF_BASE GIT_PREFIX GIT_SHALLOW_FILE GIT_COMMON_DIR GIT_CEILING_DIRECTORIES GIT_NAMESPACE GIT_SUPER_PREFIX 2>/dev/null || { echo "EVIDENCE-CLAIM fails: readonly git environment"; exit 1; }

w="$(mktemp -d "${TMPDIR:?}/ev-prune.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
tree="$PWD"
if [ -f "$tree/scripts/lib/worktree-prune-scoped.sh" ]; then
    # shellcheck disable=SC1091
    . "$tree/scripts/lib/worktree-prune-scoped.sh"
fi

fixture() {
    git init -q "$1" &&
    git -C "$1" -c user.name=t -c user.email=nobody -c commit.gpgsign=false commit -q --allow-empty -m init &&
    git -C "$1" worktree add -q --detach "$2" &&
    mkdir -p "$1/.git/worktrees/sibling-wt" &&
    echo /nonexistent/t3-sibling/.git > "$1/.git/worktrees/sibling-wt/gitdir" &&
    cp "$1/.git/worktrees/${2##*/}/HEAD" "$1/.git/worktrees/${2##*/}/commondir" "$1/.git/worktrees/sibling-wt/"
}

body() {
    sed -n "/^$1() {/,/^}/p" "$2"
}

bad=""
report() {
    local own=removed sib=kept
    [ ! -e "$1/.git/worktrees/$2" ] || own=left
    [ -d "$1/.git/worktrees/sibling-wt" ] || sib=DELETED
    echo "   own scratch entry: $own, unmounted sibling entry: $sib"
    [ "$own" = removed ] || bad="$bad $3-own-left"
    [ "$sib" = kept ] || bad="$bad $3-sibling-deleted"
}

echo "1. cleanup() of scripts/cr/test-install-cr-gate.sh"
mkdir -p "$w/a"
fixture "$w/a/repo" "$w/a/scratch/scratch-wt" || { echo "EVIDENCE-CLAIM fails: no fixture"; exit 1; }
(
    cd "$tree/scripts/cr" || exit 1
    f=test-install-cr-gate.sh
    eval "$(body cleanup $f)"
    export REPO_ROOT="$w/a/repo"
    export TMP_ROOT="$w/a/scratch"
    cleanup
)
report "$w/a/repo" scratch-wt test-cleanup

echo "2. fl_remove_base() of scripts/cr/impacted-suites.sh"
mkdir -p "$w/b"
fixture "$w/b/repo" "$w/b/run/base" || { echo "EVIDENCE-CLAIM fails: no fixture"; exit 1; }
(
    cd "$tree/scripts/cr" || exit 1
    f=impacted-suites.sh
    eval "$(body fl_remove_base $f)"
    cd "$w/b/repo" || exit 1
    d="$w/b/run/base"
    export fl_base_wt
    fl_base_wt="$(cd "$d" && pwd -P)"
    fl_remove_base
)
report "$w/b/repo" base fast-local

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
