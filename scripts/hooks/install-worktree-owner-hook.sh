#!/usr/bin/env bash
# Install the post-checkout hook that writes down who made a new worktree (scripts/lib/worktree-owner.sh record).
# It serves only the repository it is part of, and never changes a hook that is already there: it stops unless that file is byte for byte its own.
# The hook names the main checkout's copy of the record script, so it keeps working when the worktree that installed it goes.
set -uo pipefail

stop() {
    echo "install-worktree-owner-hook: $1" >&2
    exit 2
}

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
[ -r "$SCRIPT_DIR/../lib/git-clean.sh" ] || stop "cannot read scripts/lib/git-clean.sh next to $SCRIPT_DIR"
# shellcheck source=scripts/lib/git-clean.sh
. "$SCRIPT_DIR/../lib/git-clean.sh"
git_env_scrub

own_top=$(git -C "$SCRIPT_DIR" rev-parse --show-toplevel) || own_top=""
own_common=$(git -C "$SCRIPT_DIR" rev-parse --path-format=absolute --git-common-dir) || own_common=""
if [ "$SCRIPT_DIR" != "$own_top/scripts/hooks" ] || [ "${own_common##*/}" != .git ]; then
    stop "no main checkout is known for $SCRIPT_DIR: it must be scripts/hooks of a checkout whose git folder is <main checkout>/.git (git 2.31 or newer)"
fi
lib_dir="${own_common%/.git}/scripts/lib"
target="$lib_dir/worktree-owner.sh"
[ -f "$target" ] || stop "the main checkout has no $target yet; run this again once it has"
target="$(cd "$lib_dir" && pwd -P)/worktree-owner.sh"
case "$target" in *"'"* | *$'\n'*) stop "the path $target holds a quote or a line break" ;; esac

common=$(git rev-parse --path-format=absolute --git-common-dir) || common=""
[ "$common" = "$own_common" ] || stop "this installer belongs to ${own_common%/.git} and serves no other repository (here: '${common:-no git repository}')"
if git config --get core.hooksPath >/dev/null 2>&1; then
    stop "core.hooksPath is set for this repository; only a repository's own hooks folder is served"
fi
hooks_dir="$common/hooks"
hook="$hooks_dir/post-checkout"
[ ! -L "$hooks_dir" ] || stop "$hooks_dir is a link to another folder; only a repository's own hooks folder is served"

mkdir -p "$hooks_dir" || stop "cannot make $hooks_dir"
tmp=$(mktemp "$hooks_dir/.himmel-worktree-owner.XXXXXX") || stop "cannot write in $hooks_dir"
trap 'rm -f "$tmp" "$hook/${tmp##*/}" 2>/dev/null' EXIT
if ! {
    printf '%s\n' '#!/bin/sh' '# himmel-worktree-owner-v2, written by scripts/hooks/install-worktree-owner-hook.sh'
    printf "target='%s'\n" "$target"
    cat <<'HOOK'
case "$1" in '' | *[!0]*) exit 0 ;; esac
limit=$(command -v timeout || command -v gtimeout) || limit="${target%/*}/shims/timeout"
if [ -r "$target" ] && [ -x "$limit" ] && { "$limit" -s KILL 5 bash "$target" record "$@" </dev/null >/dev/null 2>&1 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&-; } 2>/dev/null; then
    exit 0
fi
echo "post-checkout: no owner was written down for this worktree; the worktree itself is complete" >&2
exit 0
HOOK
} >"$tmp" || ! chmod +x "$tmp"; then
    stop "cannot write the hook in $hooks_dir"
fi

if [ -e "$hook" ] || [ -L "$hook" ]; then
    if [ -f "$hook" ] && [ ! -L "$hook" ] && [ -x "$hook" ] && cmp -s "$tmp" "$hook"; then
        echo "Himmel worktree owner hook is in place at $hook"
        exit 0
    fi
    stop "$hook is already there and is not this hook; it stays as it is, and new worktrees get no owner record"
fi
if ! ln "$tmp" "$hook" 2>/dev/null || [ ! -f "$hook" ] || [ -L "$hook" ] || ! cmp -s "$tmp" "$hook"; then
    stop "cannot put the hook in place at $hook (something appeared there meanwhile, or the folder cannot be written)"
fi
echo "Himmel worktree owner hook installed at $hook"
