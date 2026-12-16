#!/usr/bin/env bash
# Promise: a cleanup never deletes the admin entry of a worktree outside its own scratch base.
set -uo pipefail

LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$LIB_DIR/../.." && pwd)"
# shellcheck source=scripts/lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$LIB_DIR/fixture-tempdir.sh"
# shellcheck source=scripts/lib/worktree-prune-scoped.sh
# shellcheck disable=SC1091
. "$LIB_DIR/worktree-prune-scoped.sh"

FAIL=0
check() {
    local label="$1"
    shift
    if "$@"; then echo "ok   $label"; else echo "FAIL $label"; FAIL=1; fi
}
# shellcheck disable=SC2329
absent() { [ ! -e "$1" ]; }
# shellcheck disable=SC2329
no_global_prune() { [ -f "$1" ] && [ -r "$1" ] && ! grep -Eq '^[^#]*git( -C [^ ]+)? worktree prune' "$1"; }

tmp=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$tmp"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

repo="$tmp/repo"
git init -q "$repo" || exit 1
git -C "$repo" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init || exit 1
admin="$repo/.git/worktrees"
for wt in scratch-wt live-wt locked-wt rel-wt; do
    git -C "$repo" worktree add -q --detach "$tmp/scratch/$wt" || exit 1
done
git -C "$repo" worktree add -q --detach "$tmp/scratch-other/prefix-wt" || exit 1
git -C "$repo" worktree lock "$tmp/scratch/locked-wt" || exit 1
printf '../../../../scratch/rel-wt/.git\n' > "$admin/rel-wt/gitdir"
mkdir -p "$admin/sibling-wt"
echo /nonexistent/t3-sibling/.git > "$admin/sibling-wt/gitdir"
cp "$admin/scratch-wt/HEAD" "$admin/scratch-wt/commondir" "$admin/sibling-wt/"
rm -rf "$tmp/scratch/scratch-wt" "$tmp/scratch/locked-wt" "$tmp/scratch/rel-wt" "$tmp/scratch-other/prefix-wt"
ln -s "$tmp" "$tmp/via-link"

worktree_prune_under "$repo" "$tmp/via-link/scratch"

check "vanished scratch entry removed through a symlinked base" absent "$admin/scratch-wt"
check "relative gitdir entry removed" absent "$admin/rel-wt"
check "unmounted sibling entry survives" test -d "$admin/sibling-wt"
check "live worktree under the base survives" test -d "$admin/live-wt"
check "locked entry survives" test -d "$admin/locked-wt"
check "entry under a same-prefix directory survives" test -d "$admin/prefix-wt"

worktree_prune_under "$repo" "$tmp/scratch-other/prefix-wt"
check "base naming the worktree itself removes its entry" absent "$admin/prefix-wt"
git -C "$repo" worktree add -q --detach "$tmp/scratch/cdpath-wt" || exit 1
rm -rf "$tmp/scratch/cdpath-wt"
(cd "$repo" && CDPATH=".:$tmp" && worktree_prune_under . "$tmp/scratch")
check "an exported CDPATH does not stop the prune" absent "$admin/cdpath-wt"
git -C "$repo" worktree add -q --detach "$tmp/scratch/kept-wt" || exit 1
rm -rf "$tmp/scratch/kept-wt"
(cd "$tmp/scratch" && worktree_prune_under "$repo" "")
check "empty base removes nothing" test -d "$admin/kept-wt"
mkdir -p "$admin/newline-wt" "$tmp/scratch/line
two"
printf '%s\n' "$tmp/scratch/line
two/.git" > "$admin/newline-wt/gitdir"
: > "$tmp/scratch/line
two/.git"
worktree_prune_under "$repo" "$tmp/scratch"
check "a live worktree with a newline in its path survives" test -d "$admin/newline-wt"
mkdir -p "$admin/trailing-wt" "$tmp/scratch/job
" "$tmp/scratch/job"
printf '%s\n' "$tmp/scratch/job
/.git" > "$admin/trailing-wt/gitdir"
: > "$tmp/scratch/job
/.git"
worktree_prune_under "$repo" "$tmp/scratch"
check "a trailing newline in the directory name is not stripped into a sibling" test -d "$admin/trailing-wt"

plant() {
    mkdir -p "$admin/$1" && printf '%s\n' "$2" > "$admin/$1/gitdir"
}
mkdir -p "$tmp/external/subdir"
ln -s "$tmp/external/subdir" "$tmp/scratch/out-link"
ln -s "$tmp/nonexistent/sibling" "$tmp/scratch/dangling-link"
plant dotdot-wt "$tmp/scratch/missing/../../sibling/.git"
plant linkdots-wt "$tmp/scratch/out-link/../.git"
plant dangling-wt "$tmp/scratch/dangling-link/.git"
plant real-wt "$tmp/scratch/gone/.git"
mv "$admin/real-wt" "$tmp/real-admin"
ln -s "$tmp/real-admin" "$admin/real-wt"
worktree_prune_under "$repo" "$tmp/scratch"
check "'..' after a missing directory does not escape the base" test -d "$admin/dotdot-wt"
check "'..' after a symlink resolves physically" test -d "$admin/linkdots-wt"
check "a dangling symlink under the base is not containment" test -d "$admin/dangling-wt"
check "a symlinked admin entry survives" test -L "$admin/real-wt"

mkdir -p "$tmp/job" "$tmp/job
"
ln -s "$tmp/job
" "$tmp/job-link"
plant scope-wt "$tmp/job/gone/.git"
worktree_prune_under "$repo" "$tmp/job
"
rc=$?
check "a trailing newline in the scope does not prune under the stripped path" test -d "$admin/scope-wt"
check "a newline in the scope is refused" test "$rc" -ne 0
plant scope-link-wt "$tmp/job/gone/.git"
worktree_prune_under "$repo" "$tmp/job-link"
check "a scope resolving to a newline directory does not prune under the stripped path" test -d "$admin/scope-link-wt"
plant case-wt "$tmp/Scratch/missing/.git"
(shopt -s nocasematch; . "$LIB_DIR/worktree-prune-scoped.sh"; worktree_prune_under "$repo" "$tmp/scratch")
check "nocasematch does not make a differently-cased sibling match" test -d "$admin/case-wt"
plant malformed-wt "$tmp/scratch/nonexistent-not-a-gitfile"
worktree_prune_under "$repo" "$tmp/scratch"
check "a gitdir not ending in /.git is preserved" test -d "$admin/malformed-wt"

plant moved-wt "$tmp/scratch/gone/.git"
mv "$admin" "$tmp/real-worktrees"
ln -s "$tmp/real-worktrees" "$admin"
worktree_prune_under "$repo" "$tmp/scratch"
check "a symlinked worktrees directory is left alone" test -d "$admin/moved-wt"

for f in scripts/cr/test-install-cr-gate.sh scripts/himmelctl/test/test-wizard-uninstall-converge.sh \
         scripts/cr/impacted-suites.sh scripts/graphify/graph-cadence.sh scripts/eval/review-panel/run.sh \
         scripts/test-himmel-doctor.sh; do
    check "$f runs no global worktree prune" no_global_prune "$ROOT/$f"
done

exit "$FAIL"
