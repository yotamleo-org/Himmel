#!/usr/bin/env bash
# SessionStart advisory: warn when core.bare=true sits on the shared git config, which
# makes writes misbehave in every worktree. Silent otherwise, and it ALWAYS exits 0.
set -uo pipefail

_cb_dir="${CLAUDE_PROJECT_DIR:-$PWD}"
if [ "$(git -C "$_cb_dir" config --local --type=bool --get core.bare 2>/dev/null)" = true ]; then
    _cb_file="$(git -C "$_cb_dir" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)/config"
    printf '<system-reminder>\n'
    printf 'core.bare=true is set on the shared git config (%s). Reads still work but\n' "$_cb_file"
    printf 'writes misbehave in every worktree, and a worktree created while it is set\n'
    printf 'stages mass deletions on its first git add (git status --short then looks\n'
    printf 'like the tree is being wiped). Fix: git config --local --unset core.bare\n'
    printf '(leave extensions.worktreeConfig SET; it is unrelated and load-bearing).\n'
    printf 'If a worktree already shows the bogus deletions, recover with\n'
    printf 'a plain git reset and NEVER the hard form (it destroys real working-tree content).\n'
    printf 'Tell the operator in your first reply.\n'
    printf '</system-reminder>\n'
fi

exit 0
