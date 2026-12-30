#!/usr/bin/env bash
# Promise: a cleanup never deletes the admin entry of a worktree outside its own scratch base.
set -uo pipefail
unset GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT GIT_OBJECT_DIRECTORY GIT_DIR GIT_WORK_TREE GIT_IMPLICIT_WORK_TREE GIT_GRAFT_FILE GIT_INDEX_FILE GIT_NO_REPLACE_OBJECTS GIT_REPLACE_REF_BASE GIT_PREFIX GIT_SHALLOW_FILE GIT_COMMON_DIR GIT_CEILING_DIRECTORIES GIT_NAMESPACE GIT_SUPER_PREFIX 2>/dev/null || exit 1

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

mkdir -p "$tmp/A" "$tmp/B"
ln -s "$tmp/A" "$tmp/cwd-link"
plant retarget-own-wt "$tmp/A/scratch/gone/.git"
plant retarget-other-wt "$tmp/B/scratch/gone/.git"
(cd "$tmp/cwd-link" && rm "$tmp/cwd-link" && ln -s "$tmp/B" "$tmp/cwd-link" && worktree_prune_under "$repo" scratch)
check "a relative scope survives a retargeted cwd symlink" test -d "$admin/retarget-other-wt"
check "a relative scope resolves against the physical cwd" absent "$admin/retarget-own-wt"

mkdir -p "$tmp/C" "$tmp/D"
ln -s "$tmp/C" "$tmp/repo-cwd-link"
for side in C D; do
    git init -q "$tmp/$side/r" && mkdir -p "$tmp/$side/r/.git/worktrees/w" &&
        printf '%s\n' "$tmp/scratch/gone/.git" > "$tmp/$side/r/.git/worktrees/w/gitdir" || exit 1
done
(cd "$tmp/repo-cwd-link" && rm "$tmp/repo-cwd-link" && ln -s "$tmp/D" "$tmp/repo-cwd-link" && worktree_prune_under r "$tmp/scratch")
check "a relative repo survives a retargeted cwd symlink" test -d "$tmp/D/r/.git/worktrees/w"
check "a relative repo resolves against the physical cwd" absent "$tmp/C/r/.git/worktrees/w"

for side in C D; do
    mkdir -p "$tmp/$side/r/.git/worktrees/env-w" &&
        printf '%s\n' "$tmp/scratch/gone/.git" > "$tmp/$side/r/.git/worktrees/env-w/gitdir" || exit 1
done
(export GIT_DIR="$tmp/D/r/.git" GIT_COMMON_DIR="$tmp/D/r/.git" && worktree_prune_under "$tmp/C/r" "$tmp/scratch")
check "an inherited GIT_DIR does not prune another repo" test -d "$tmp/D/r/.git/worktrees/env-w"
check "an inherited GIT_DIR does not stop pruning the named repo" absent "$tmp/C/r/.git/worktrees/env-w"

for side in C D; do
    mkdir -p "$tmp/$side/r/.git/worktrees/ro-w" &&
        printf '%s\n' "$tmp/scratch/gone/.git" > "$tmp/$side/r/.git/worktrees/ro-w/gitdir" || exit 1
done
(readonly GIT_DIR="$tmp/D/r/.git" && export GIT_DIR && worktree_prune_under "$tmp/C/r" "$tmp/scratch")
check "a readonly GIT_DIR does not prune another repo" test -d "$tmp/D/r/.git/worktrees/ro-w"
check "a readonly GIT_DIR does not stop pruning the named repo" absent "$tmp/C/r/.git/worktrees/ro-w"
plant ro-cdpath-wt "$tmp/scratch/gone/.git"
(readonly CDPATH="$tmp" && worktree_prune_under "$repo" "$tmp/scratch")
check "a readonly CDPATH does not reach the helper" absent "$admin/ro-cdpath-wt"

plant_cd() {
    for side in C D; do
        mkdir -p "$tmp/$side/r/.git/worktrees/$1" &&
            printf '%s\n' "$tmp/scratch/gone/.git" > "$tmp/$side/r/.git/worktrees/$1/gitdir" || exit 1
    done
}
plant_cd name-w
(
    for name in repo base common admin gd gdir raw nonul rest tail seg; do
        readonly "$name=$tmp/D/r"
    done
    worktree_prune_under "$tmp/C/r" "$tmp/scratch"
)
check "readonly caller names do not redirect the prune" test -d "$tmp/D/r/.git/worktrees/name-w"
check "readonly caller names do not stop pruning the named repo" absent "$tmp/C/r/.git/worktrees/name-w"
plant_cd prefixed-w
(readonly _wps_repo="$tmp/D/r" && worktree_prune_under "$tmp/C/r" "$tmp/scratch")
check "a readonly internal name does not redirect the prune" test -d "$tmp/D/r/.git/worktrees/prefixed-w"
check "a readonly internal name does not reach the helper" absent "$tmp/C/r/.git/worktrees/prefixed-w"

mkdir -p "$tmp/inherit/Scratch/live" "$tmp/inherit/scratch" || exit 1
: > "$tmp/inherit/Scratch/live/.git" || exit 1
plant inherit-wt "../../../../inherit/Scratch/live/.git" || exit 1
plant inherit-gone "../../../../inherit/scratch/gone/.git" || exit 1
(
    cd "$tmp/inherit" || exit 1
    if shopt -s localvar_inherit 2>/dev/null; then
        for name in gd _wps_gd base _wps_base; do
            declare -l "$name=seed"
        done
    fi
    worktree_prune_under "$repo" scratch
) || exit 1
check "inherited variable attributes do not fold the case of a sibling" test -d "$admin/inherit-wt"
check "the relative scope still prunes its missing worktree" absent "$admin/inherit-gone"

plant nopath-wt "$tmp/scratch/gone/.git"
(unset PATH && worktree_prune_under "$repo" "$tmp/scratch")
check "an unset caller PATH does not stop the prune" absent "$admin/nopath-wt"
plant ropath-wt "$tmp/scratch/gone/.git"
(readonly PATH && worktree_prune_under "$repo" "$tmp/scratch")
check "a readonly caller PATH does not stop the prune" absent "$admin/ropath-wt"

git init -q "$tmp/outer" && mkdir -p "$tmp/outer/.git/worktrees/w" "$tmp/outer/nested" "$tmp/outer/hollow/.git" &&
    printf '%s\n' "$tmp/scratch/gone/.git" > "$tmp/outer/.git/worktrees/w/gitdir" || exit 1
worktree_prune_under "$tmp/outer/nested" "$tmp/scratch"
check "a directory without .git does not prune the enclosing repo" test -d "$tmp/outer/.git/worktrees/w"
worktree_prune_under "$tmp/outer/hollow" "$tmp/scratch"
check "a directory with an empty .git does not prune the enclosing repo" test -d "$tmp/outer/.git/worktrees/w"

seg=$(printf '%0200d' 0)
plant long-wt "$tmp/scratch/gone/$seg/$seg/$seg/$seg/$seg/.git"
worktree_prune_under "$repo" "$tmp/scratch"
check "a path too long to trust as absent is preserved" test -d "$admin/long-wt"

descend() {
    for _ in 1 2 3 4 5 6 7 8 9 10 11; do
        mkdir "$seg" && cd -P -- "./$seg" || return 1
    done
}
chain=""
for _ in 1 2 3 4 5 6 7 8 9 10 11; do chain="$chain/$seg"; done
(cd "$tmp/scratch" && descend) || exit 1
ln -s "$tmp/scratch$chain" "$tmp/scratch/half"
(cd "$tmp/scratch/half" && descend) || exit 1
ln -s "$tmp/scratch/half$chain" "$tmp/scratch/deep"
: > "$tmp/scratch/deep/.git"
plant deep-wt "$tmp/scratch/deep/.git"
worktree_prune_under "$repo" "$tmp/scratch"
check "a live worktree behind a short symlink to a very long path is preserved" test -d "$admin/deep-wt"

other_repo() {
    git init -q "$1" && mkdir -p "$2/worktrees/$3" && printf '%s\n' "$tmp/scratch/gone/.git" > "$2/worktrees/$3/gitdir"
}
mkdir -p "$tmp/phys/sub"
ln -s "$tmp/phys/sub" "$tmp/repo-link"
other_repo "$tmp/phys/prepo" "$tmp/phys/prepo/.git" own-wt || exit 1
other_repo "$tmp/prepo" "$tmp/prepo/.git" decoy-wt || exit 1
worktree_prune_under "$tmp/repo-link/../prepo" "$tmp/scratch"
check "a repo path does not prune the logically resolved repo" test -d "$tmp/prepo/.git/worktrees/decoy-wt"
check "a repo path resolves physically" absent "$tmp/phys/prepo/.git/worktrees/own-wt"

mkdir -p "$tmp/dash"
for name in -P -L; do
    other_repo "$tmp/dash/$name" "$tmp/dash/$name/.git" own-wt || exit 1
    (cd "$tmp/dash" && HOME="$tmp/dash" && worktree_prune_under "$name" "$tmp/scratch")
    check "a repo directory named $name is not read as a cd option" absent "$tmp/dash/$name/.git/worktrees/own-wt"
done
mkdir -p "$tmp/scratch/-P"
plant segment-wt "$tmp/scratch/-P/gone/.git"
worktree_prune_under "$repo" "$tmp/scratch/-P"
check "a path segment named -P is walked as a directory" absent "$admin/segment-wt"

git init -q "$tmp/nlrepo" || exit 1
mv "$tmp/nlrepo/.git" "$tmp/nlproj.git
"
ln -s "$tmp/nlproj.git
" "$tmp/nlrepo/.git"
mkdir -p "$tmp/nlproj.git/worktrees/victim-wt"
printf '%s\n' "$tmp/scratch/gone/.git" > "$tmp/nlproj.git/worktrees/victim-wt/gitdir"
worktree_prune_under "$tmp/nlrepo" "$tmp/scratch"
check "a common dir ending in a newline does not prune the stripped path" test -d "$tmp/nlproj.git/worktrees/victim-wt"

mkdir -p "$admin/nul-wt" "$admin/blank-wt"
printf '%s/scr\0atch/gone/.git\n' "$tmp" > "$admin/nul-wt/gitdir"
printf '%s/scratch/gone/.git\n\n' "$tmp" > "$admin/blank-wt/gitdir"
worktree_prune_under "$repo" "$tmp/scratch"
check "a gitdir holding a NUL byte is preserved" test -d "$admin/nul-wt"
check "a gitdir with an extra trailing newline is preserved" test -d "$admin/blank-wt"

hij="$tmp/hij"
other_repo "$hij" "$hij/.git" component-wt || exit 1
printf '%s\n' "$tmp/scratch/$(printf '%0256d' 0)/.git" > "$hij/.git/worktrees/component-wt/gitdir"
worktree_prune_under "$hij" "$tmp/scratch"
check "a path with a component too long to test is preserved" test -d "$hij/.git/worktrees/component-wt"

for tool in git bash env wc; do
    printf '#!/bin/sh\necho hit >> "%s"\nexit 1\n' "$tmp/hijacked" > "$hij/$tool" && chmod +x "$hij/$tool" || exit 1
done
caller_path="$PATH"
for lead in .: : ../hij:; do
    mkdir -p "$hij/.git/worktrees/path-w" && printf '%s\n' "$tmp/scratch/gone/.git" > "$hij/.git/worktrees/path-w/gitdir" || exit 1
    rm -f "$tmp/hijacked"
    (cd "$hij" && PATH="$lead$caller_path" && worktree_prune_under "$hij" "$tmp/scratch")
    check "a '$lead' PATH entry cannot run a program from the repo" absent "$tmp/hijacked"
    check "a '$lead' PATH entry does not stop the prune" absent "$hij/.git/worktrees/path-w"
done

mkdir -p "$hij/.git/worktrees/bash-w" && printf '%s\n' "$tmp/scratch/gone/.git" > "$hij/.git/worktrees/bash-w/gitdir" || exit 1
rm -f "$tmp/hijacked"
(cd "$hij" && BASH=bash && PATH=".:$caller_path" && worktree_prune_under "$hij" "$tmp/scratch")
check "a relative BASH cannot run a program from the cwd" absent "$tmp/hijacked"
check "a relative BASH does not stop the prune" absent "$hij/.git/worktrees/bash-w"

mkdir -p "$hij/.git/worktrees/slashes-w" &&
    printf '%s/scratch%sgone/.git\n' "$tmp" "$(printf '%01100d' 0 | tr 0 /)" > "$hij/.git/worktrees/slashes-w/gitdir" || exit 1
worktree_prune_under "$hij" "$tmp/scratch"
check "an over-long raw path with redundant slashes is preserved" test -d "$hij/.git/worktrees/slashes-w"

ln -s "$tmp/scratch/$(printf '%0256d' 0)" "$tmp/scratch/short-to-long"
mkdir -p "$hij/.git/worktrees/short-w" && printf '%s\n' "$tmp/scratch/short-to-long/.git" > "$hij/.git/worktrees/short-w/gitdir" || exit 1
worktree_prune_under "$hij" "$tmp/scratch"
check "a short symlink to an over-long component is preserved" test -d "$hij/.git/worktrees/short-w"

sed 's|/bin/bash|/nonexistent/bash|g' "$LIB_DIR/worktree-prune-scoped.sh" > "$tmp/nobash.sh" || exit 1
mkdir -p "$hij/.git/worktrees/nobash-w" && printf '%s\n' "$tmp/scratch/gone/.git" > "$hij/.git/worktrees/nobash-w/gitdir" || exit 1
# shellcheck disable=SC1091
(. "$tmp/nobash.sh" && BASH=bash && worktree_prune_under "$hij" "$tmp/scratch")
rc=$?
check "no usable bash returns success" test "$rc" -eq 0
check "no usable bash prunes nothing" test -d "$hij/.git/worktrees/nobash-w"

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
