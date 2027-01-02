#!/usr/bin/env bash
# PreToolUse hook for Edit/Write/MultiEdit/NotebookEdit.
#
# Blocks edits whose target FILE lives in the PRIMARY checkout of a git repo,
# forcing all feature work into a worktree per CLAUDE.md ("All feature work in
# git worktrees. Never commit directly to main."). Two block cases:
#   - the repo is on main/master or a branch named under protectedBranches, OR
#   - the repo is on a feature branch but is the PRIMARY checkout, NOT a linked
#     worktree (closes the gap where feature work happened on a
#     branch checked out in the primary tree instead of an isolated worktree).
# A linked worktree carries its own `.git` FILE (vs the primary checkout's
# `.git` DIRECTORY); edits inside one are always allowed — that is the intended
# place for feature work.
#
# The repo is resolved from the EDITED FILE's path (walking up its own ancestors
# for a `.git`), NOT from CLAUDE_PROJECT_DIR / the launch dir. That way it still
# protects a nested repo on main even when Claude Code is launched from a
# directory ABOVE it (Himmel#45) — anchoring to the launch dir silently read the
# wrong repo's branch and let the edit through.
#
# Pre-existing pre-commit `check-worktree-isolation.sh` catches this at
# commit time. This hook catches it at EDIT time so the operator gets
# immediate feedback instead of losing changes after a doomed commit.
#
# Opt-out: a `.single-writer` file at a repo's root opts that repo out of the
# block — personal vaults and state repos that commit straight to main by
# design. The marker is honoured whether it is gitignored (via global
# excludes) or committed.
# The check is anchored to repo_real (the EDITED FILE's repo root), so a
# marker in a parent repo cannot leak the opt-out onto a nested repo.
#
# Exemption: a file that is BOTH untracked AND gitignored is allowed,
# regardless of branch — it cannot land in an on-main commit, so the block
# would be a false positive (e.g. the operator-local
# scripts/cr/critics.local.json overlay). EXCEPT the secret-file class
# (.env, keys, credentials — mirrored from block-read-secrets.sh): those
# are gitignored BECAUSE they are sensitive, and stay denied. Also EXCEPT the
# `.single-writer` basename itself: even when gitignored, writing it is
# exactly the "disable this fence" action, so it never takes this
# exemption either.
#
# The resolution/branch/exemption/bypass decision itself is the shared
# `main_checkout_verdict` predicate in scripts/guardrails/lib.sh
# — this hook and any Bash-mediated write fence call the SAME function so a
# `cat >`/`sed -i`/python-heredoc write is judged identically to an Edit/Write
# tool call, instead of drifting a second copy of this logic.
#
# Hook input arrives on stdin as JSON. Exit codes:
#   0 — allow (default for any non-blocking path)
#   2 — block; stderr is shown to Claude and the user
#
# Refs: handovers/<USER_SLUG>/backlog.md B1 (pre-edit worktree guard)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../guardrails/lib.sh
# shellcheck disable=SC1091
if ! { [ -r "$SCRIPT_DIR/../guardrails/lib.sh" ] && . "$SCRIPT_DIR/../guardrails/lib.sh"; } 2>/dev/null; then
    echo "block-edit-on-main: cannot source guardrails/lib.sh — refusing to evaluate" >&2
    exit 2
fi
# shellcheck source=../lib/py-armor.sh
# shellcheck disable=SC1091
if ! { [ -r "$SCRIPT_DIR/../lib/py-armor.sh" ] && . "$SCRIPT_DIR/../lib/py-armor.sh"; } 2>/dev/null; then
    echo "block-edit-on-main: cannot source py-armor.sh — refusing to evaluate" >&2
    exit 2
fi

if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "block-edit-on-main.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
if ! command -v jq >/dev/null 2>&1; then
    echo "block-edit-on-main: jq not on PATH — refusing to evaluate; install jq or comment the hook in .claude/settings.json" >&2
    exit 2
fi
if ! command -v git >/dev/null 2>&1; then
    echo "block-edit-on-main: git not on PATH — refusing to evaluate; install git or comment the hook in .claude/settings.json" >&2
    exit 2
fi

CANON_MODE=""
if [ -n "${CANON_FORCE:-}" ]; then
    CANON_MODE="$CANON_FORCE"
else
    # prim-ok: capability probe of the tool itself, and this fail-closed guard must not depend on sourcing prim.sh (canon_path semantics differ on a missing path)
    probe=$(realpath -m /nonexistent-canon-probe 2>/dev/null || true)
    if [ "$probe" = "/nonexistent-canon-probe" ]; then
        CANON_MODE="realpath-m"
    elif command -v python3 >/dev/null 2>&1; then
        CANON_MODE="python3"
    elif command -v python >/dev/null 2>&1; then
        CANON_MODE="python"
    else
        echo "block-edit-on-main: needs GNU realpath -m or python (3.x) — refusing to evaluate; install GNU coreutils (macOS: brew install coreutils && add gnubin to PATH) or comment the hook" >&2
        exit 2
    fi
fi

canon() {
    case "$CANON_MODE" in
        realpath-m)
            # prim-ok: the probed realpath -m arm of this guard's own mode dispatch; canon_path would change its allow/deny decisions
            realpath -m "$1" 2>/dev/null
            ;;
        python3)
            py_armor_capture -I -c 'import sys,pathlib;print(pathlib.Path(sys.argv[1]).resolve(strict=False).as_posix())' "$1" 2>/dev/null || return 1
            printf '%s\n' "$PY_ARMOR_OUT"
            ;;
        python)
            PY_ARMOR_BIN=python py_armor_capture -I -c 'import sys,pathlib;print(pathlib.Path(sys.argv[1]).resolve(strict=False).as_posix())' "$1" 2>/dev/null || return 1
            printf '%s\n' "$PY_ARMOR_OUT"
            ;;
        *)
            return 1
            ;;
    esac
}

input=$(cat)

tool_name=$(printf '%s' "$input" | jq -r '.tool_name // empty' 2>/dev/null || true)

targets=""
if [ "$tool_name" = "apply_patch" ]; then
    cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // empty' 2>/dev/null || true)
    cwd=$(printf '%s' "$input" | jq -r '.tool_input.cwd // .cwd // empty' 2>/dev/null || true)
    [ -n "$cwd" ] || cwd="$PWD"
    _ap_prev=""
    while IFS= read -r _line || [ -n "$_line" ]; do
        _line="${_line%$'\r'}"
        _target=""
        case "$_line" in
            '*** Add File: '*)    _target="${_line#'*** Add File: '}"; _ap_prev="" ;;
            '*** Update File: '*) _target="${_line#'*** Update File: '}"; _ap_prev="update" ;;
            '*** Delete File: '*) _target="${_line#'*** Delete File: '}"; _ap_prev="" ;;
            '*** Move to: '*)
                [ "$_ap_prev" = "update" ] && _target="${_line#'*** Move to: '}"
                _ap_prev="" ;;
            *) _ap_prev="" ;;
        esac
        if [ -n "$_target" ]; then
            case "$_target" in
                /*|[A-Za-z]:/*|[A-Za-z]:\\*) : ;;
                *)                           _target="$cwd/$_target" ;;
            esac
            targets="${targets}${_target}"$'\n'
        fi
    done <<< "$cmd"
else
    targets=$(printf '%s' "$input" | jq -r '.tool_input.file_path // .tool_input.notebook_path // empty' 2>/dev/null || true)
fi
[ -n "$(printf '%s' "$targets" | tr -d '[:space:]')" ] || exit 0

while IFS= read -r file_path || [ -n "$file_path" ]; do
[ -n "$file_path" ] || continue

file_real=""; file_real=$(canon "$file_path") || file_real=""

if [ -z "$file_real" ]; then
    _hint=""
    if [ -n "${CANON_FORCE:-}" ]; then
        _hint=" (CANON_FORCE=$CANON_FORCE — likely a wedged python3/python Store stub; unset CANON_FORCE or kill the stub process)"
    fi
    echo "block-edit-on-main: canonicalisation returned empty (file='$file_real')${_hint} — refusing to evaluate" >&2
    exit 2
fi

repo_real=""
verdict_rc=0
repo_real=$(main_checkout_verdict "$file_real") || verdict_rc=$?

[ "$verdict_rc" -eq 0 ] && continue

if [ "$verdict_rc" -eq 3 ]; then
    _git_kind="a missing path"
    if [ -L "$repo_real/.git" ]; then _git_kind="a symlink"
    elif [ -d "$repo_real/.git" ]; then _git_kind="a directory"
    elif [ -f "$repo_real/.git" ]; then _git_kind="a file"
    fi
    echo "block-edit-on-main: cannot determine branch for '$repo_real' (found '$repo_real/.git', $_git_kind) - refusing to evaluate" >&2
    exit 2
fi

if [ "$verdict_rc" -eq 2 ]; then
    cat >&2 <<EOF
⛔ block-edit-on-main: refusing to edit \`$file_path\` — its repo is the PRIMARY
checkout on a feature branch. Feature work must be isolated in a worktree per
CLAUDE.md, not done on a branch checked out in the primary tree.
(file: $file_real — repo: $repo_real)

Move the work into a worktree (a linked worktree carries its own \`.git\` file,
so edits there are allowed):

    bash scripts/worktree.sh feat/<scope>   # create the worktree
    cd .claude/worktrees/feat+<scope>   # switch in the existing shell

Bypass / single-writer opt-out behave the same as the on-main case:

    EDIT_ON_MAIN_OK=1 claude            # session bypass (set in the launching shell)
    touch "$repo_real/.single-writer"   # local, gitignored single-writer opt-in

Or temporarily comment out the hook stanza in .claude/settings.json.
EOF
    exit 2
fi

_branch_set "$repo_real" || true
case "$_BRANCH_OUT" in main|master) on="main/master" ;; *) on="'$_BRANCH_OUT', a protected branch" ;; esac
cat >&2 <<EOF
⛔ block-edit-on-main: refusing to edit \`$file_path\` — its repo is on $on.
(file: $file_real — repo: $repo_real)

Feature work must go in a worktree per CLAUDE.md. To start one:

    bash scripts/worktree.sh feat/<scope>   # create the worktree
    cd .claude/worktrees/feat+<scope>   # switch in the existing shell

Or to bypass for an emergency hotfix, set EDIT_ON_MAIN_OK=1 in the shell
that launched Claude Code (the hook reads its environment, so per-edit
prefix syntax cannot work — Claude Code cannot inject env vars into a
hook process). Example:

    EDIT_ON_MAIN_OK=1 claude

The bypass lasts for the entire Claude Code session (it's session-sticky,
not per-edit). Restart Claude without the env var to re-enable the guard.

Or, if this is a single-writer repo you always commit to main directly
(a personal vault / state repo), opt it out locally:

    touch "$repo_real/.single-writer"

(Local + gitignored — never committed, so it cannot weaken a shared clone.)

Or temporarily comment out the hook stanza in .claude/settings.json.
EOF
exit 2
done <<< "$targets"

exit 0
