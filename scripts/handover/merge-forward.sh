#!/usr/bin/env bash
# scripts/handover/merge-forward.sh - merge origin/main into the branch; resolve by code only a plugin manifest whose sole conflict is its version line.
# Usage: merge-forward.sh [--no-fetch]   (run in a worktree on a branch)
# Exit 0 merged (or nothing to merge); 1 conflicts left, mechanical ones staged; 2 usage, a failed git read, uncommitted changes or a merge already in progress. Never rebases or pushes; needs git, python3, node only.
# git-env-ok: runs in the user's own worktree, where GIT_CONFIG_* is theirs and no trust path is crossed
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 2
LIB="$HERE/../lib/version-bump-only.sh"
CONFLICTS="$HERE/../eval/conflicts/conflicts.py"

no_fetch=0
for _a in "$@"; do
    case "$_a" in
        --no-fetch) no_fetch=1 ;;
        *) echo "usage: merge-forward.sh [--no-fetch]" >&2; exit 2 ;;
    esac
done

[ -f "$LIB" ] || { echo "merge-forward: missing $LIB" >&2; exit 2; }
# shellcheck source=../lib/version-bump-only.sh
. "$LIB"

git rev-parse --show-toplevel >/dev/null 2>&1 || { echo "merge-forward: not in a git work tree" >&2; exit 2; }
cd "$(git rev-parse --show-toplevel)" || exit 2
git symbolic-ref -q HEAD >/dev/null || { echo "merge-forward: HEAD is not on a branch" >&2; exit 2; }
_st="$(git status --porcelain)" || { echo "merge-forward: git status failed" >&2; exit 2; }
[ -z "$_st" ] || { echo "merge-forward: uncommitted changes; commit or set them aside first" >&2; exit 2; }
[ ! -f "$(git rev-parse --git-dir)/MERGE_HEAD" ] || { echo "merge-forward: a merge is already in progress; finish or abort it first" >&2; exit 2; }

if [ "$no_fetch" -eq 0 ]; then
    git fetch --quiet origin main || { echo "merge-forward: git fetch origin main failed" >&2; exit 2; }
fi
_main="$(git rev-parse --verify --quiet origin/main)" || { echo "merge-forward: no origin/main" >&2; exit 2; }
_base="$(git merge-base HEAD "$_main")" || { echo "merge-forward: no merge base with origin/main" >&2; exit 2; }

W="$(mktemp -d -t merge-forward.XXXXXX)" || exit 2  # prim-ok: standalone script, may run where scripts/lib/prim.sh is absent
trap 'rm -rf "$W"' EXIT

git merge --no-ff --no-commit "$_main" >/dev/null 2>&1
if [ ! -f "$(git rev-parse --git-dir)/MERGE_HEAD" ]; then
    git merge-base --is-ancestor "$_main" HEAD 2>/dev/null && exit 0
    echo "merge-forward: git merge did not start" >&2
    exit 2
fi

prs_for() {
    _o="$(python3 -I "$CONFLICTS" touched --repo-dir . --base "$_base" --tip "$_main" -- "$1")" || return 1
    printf '%s' "$_o" | sed -E 's/[0-9]+/#&/g; s/ /, /g'
}

setver() { sed -E "s/^([[:space:]]*\"version\"[[:space:]]*:[[:space:]]*\")[0-9.]*\"/\1$2\"/" "$1"; }
aside() { setver "$1" ""; }
clean_merge() { git merge-file -p "$1" "$2" "$3" > "$4" 2>/dev/null; }

resolve_version() {
    _p="$1"
    version_manifest_path "$_p" || return 1
    [ "$(git ls-files -u -- "$_p" | awk '{print $1 " " $3}' | sort | tr '\n' ' ')" = "100644 1 100644 2 100644 3 " ] || return 1
    rm -f "${W:?}"/*
    git show ":1:$_p" > "$W/base" 2>/dev/null && git show ":2:$_p" > "$W/branch" 2>/dev/null \
        && git show ":3:$_p" > "$W/main" 2>/dev/null || return 1
    _vb="$(plugin_version "$W/base")" && _vbr="$(plugin_version "$W/branch")" && _vm="$(plugin_version "$W/main")" || return 1
    for _s in base branch main; do aside "$W/$_s" > "$W/$_s.n"; done
    clean_merge "$W/branch.n" "$W/base.n" "$W/main.n" "$W/merged.n" || return 1
    setver "$W/main" "$_vb" > "$W/mainx"
    clean_merge "$W/branch" "$W/base" "$W/mainx" "$W/g1" || return 1
    setver "$W/branch" "$_vb" > "$W/branchy"
    clean_merge "$W/branchy" "$W/base" "$W/main" "$W/g2" || return 1
    _mj="${_vm%%.*}"; _rest="${_vm#*.}"; _mn="${_rest%%.*}"; _pt="${_rest#*.}"
    _plus="$_mj.$_mn.$((10#$_pt + 1))"
    if semver_gt "$_vbr" "$_plus"; then _new="$_vbr"; else _new="$_plus"; fi
    setver "$W/merged.n" "$_new" > "$W/result"
    _blob="$(git hash-object -w "$W/result")" || return 1
    _idx="$W/index"
    GIT_INDEX_FILE="$_idx" git read-tree HEAD || return 1
    GIT_INDEX_FILE="$_idx" git update-index --cacheinfo "100644,$_blob,$_p" || return 1
    _tree="$(GIT_INDEX_FILE="$_idx" git write-tree)" || return 1
    _c="$(git -c commit.gpgsign=false commit-tree "$_tree" -p HEAD -p "$_main" -m merge-forward-check 2>/dev/null)" || return 1  # swallow-ok: a failed commit-tree leaves the path unmerged
    version_only_resolution "$_c" "$_main" HEAD "$_p" || return 1
    cp "$W/result" "$_p" || return 1
    git add -- "$_p" || return 1
    printf '%s\n' "$_new" > "$W/result.v"
    return 0
}

_unmerged="$(git diff --name-only --diff-filter=U -z | tr '\0' '\n')" || { echo "merge-forward: git diff failed" >&2; exit 2; }
_resolved="" _left=""
while IFS= read -r _path; do
    [ -n "$_path" ] || continue
    _pr="$(prs_for "$_path")" || { echo "merge-forward: conflicts.py touched failed for $_path" >&2; git merge --abort >/dev/null 2>&1 || echo "merge-forward: git merge --abort failed; the merge is still in progress" >&2; exit 2; }
    if resolve_version "$_path"; then
        if [ -n "$_pr" ]; then
            _resolved="$_resolved- $_path vs $_pr: version line, $(cat "$W/result.v") (mechanical)
"
        else
            _resolved="$_resolved- $_path: version line, $(cat "$W/result.v") (mechanical)
"
        fi
    else
        if [ -n "$_pr" ]; then _left="${_left}LEFT $_path vs $_pr
"; else _left="${_left}LEFT $_path
"; fi
    fi
done <<EOF
$_unmerged
EOF

printf '%s' "$_resolved"
printf '%s' "$_left"
if [ -n "$(git diff --name-only --diff-filter=U)" ]; then exit 1; fi
git commit -q --no-edit || { echo "merge-forward: commit failed" >&2; exit 2; }
exit 0
