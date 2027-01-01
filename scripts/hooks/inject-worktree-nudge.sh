#!/usr/bin/env bash
# inject-worktree-nudge.sh — SessionStart hook (gh#230): surface the worktree
# requirement UP FRONT instead of at the first blocked edit.
#
# block-edit-on-main.sh only fires on the FIRST Edit/Write — by then the operator
# is mid-flow (context loaded, plan formed) and the block sends them back to
# create a worktree, wasting the setup. The signal ("on main + about to do
# feature work") exists at session start, well before the first edit. This hook
# emits that nudge at SessionStart so the block-at-edit becomes the rare fallback,
# not the normal path. The guard itself is unchanged — it stays the hard backstop.
#
# Mirrors block-edit-on-main.sh's fire conditions EXACTLY, so it stays SILENT
# whenever that guard would not fire on the launched checkout:
#   - EDIT_ON_MAIN_OK=1 session bypass set          → silent
#   - a `.single-writer` marker at the repo root    → silent
#   - a linked worktree (its `.git` is a FILE)       → silent (feature work belongs there)
#   - a feature branch NOT in the primary checkout   → silent
#   - not inside a git repo / branch unreadable      → silent
# Only when block-edit-on-main WOULD refuse the first edit (primary checkout on
# main/master, or a feature branch in the primary tree) does it emit
# one <system-reminder> pointing at /worktree | /clean_garden.
#
# ADVISORY injected context, not a permission change — it cannot widen what the
# hooks allow. Fail-OPEN: never blocks session start (trap + silent-on-error).
#
# Gated by HIMMEL_WORKTREE_NUDGE (set in the shell that LAUNCHED Claude, or the
# clone `.env`; process env wins). Default OFF — adopters see no change, matching
# the sibling SessionStart injectors inject-where-are-we / inject-doc-freshness.
# `off`/`0`/`false`/`no`/empty disable; any other value enables.
#
# Wiring: himmel-ops plugin hooks.json SessionStart (exec-if-exists), like the
# sibling injectors — editing .claude/settings.json directly is a HARD-vetoed
# self-mod.
#
# Test seam (used only by test-inject-worktree-nudge.sh):
#   CLAUDE_PROJECT_DIR   anchors the checkout to inspect (the launched repo)

[ -n "${LC_ALL:-}${LANG:-}" ] || export LANG=C
set -euo pipefail
trap 'exit 0' ERR

if [ -t 0 ]; then :; else cat >/dev/null 2>&1 || true; fi

unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_PREFIX GIT_IMPLICIT_WORK_TREE GIT_GRAFT_FILE GIT_REPLACE_REF_BASE GIT_SHALLOW_FILE GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT

_wn_anchor="${CLAUDE_PROJECT_DIR:-.}"
if _wn_root="$(git -C "$_wn_anchor" rev-parse --show-toplevel 2>/dev/null && printf x)"; then
    _wn_root="${_wn_root%x}"; _wn_root="${_wn_root%$'\n'}"
else
    exit 0
fi
[ -n "$_wn_root" ] || exit 0
_wn_root="${_wn_root%/}"
_wn_helper="$(CDPATH='' cd -P -- "$(dirname "${BASH_SOURCE[0]}")/../setup" && pwd -P)/refresh-worktree-plugins.sh"

_wn_format_root() {
    local LC_ALL=C _sq="'" _esc
    _esc="'\\''"
    case "$_wn_root" in
        *[![:print:]]*|*"<"*|*">"*)
            _wn_arg="--path followed by the absolute directory of this worktree (its name has control or markup characters, so it is not repeated here)"
            _wn_disp="(path withheld: its name has control or markup characters)" ;;
        *)
            _wn_disp="'${_wn_root//$_sq/$_esc}'"
            _wn_arg="--path $_wn_disp" ;;
    esac
}
_wn_format_root

if [ -f "$_wn_root/.git" ]; then
    if _wn_note="$(bash "$_wn_helper" --status-only --path "$_wn_root" 2>&1)"; then _wn_rc=0; else _wn_rc=1; fi
    _wn_clean=""
    if [ "$_wn_rc" != 0 ]; then
        _wn_clean="[refresh-worktree-plugins] could not refresh this worktree's plugin entries; run refresh-worktree-plugins.sh $_wn_arg (the path of this linked worktree; another path targets another worktree)."$'\n'
    else
        case $'\n'"${_wn_note:-}"$'\n' in
            *$'\nPRUNED\n'*) _wn_clean="[refresh-worktree-plugins] pruned stale project-scope entries for this worktree; the user-scope install applies from the next session."$'\n' ;;
        esac
        case $'\n'"${_wn_note:-}"$'\n' in
            *$'\nSTALE\n'*) _wn_clean="${_wn_clean}[refresh-worktree-plugins] a project-scope plugin entry for this worktree is behind and has no user-scope install; run refresh-worktree-plugins.sh --check $_wn_arg (the path of this linked worktree; another path targets another worktree)."$'\n' ;;
        esac
    fi
    [ -z "$_wn_clean" ] || printf '<system-reminder>\n%s</system-reminder>\n' "$_wn_clean"
fi

if [ -f "$_wn_root/.env" ]; then
    # shellcheck source=/dev/null
    . "$(dirname "${BASH_SOURCE[0]}")/../lib/load-dotenv.sh"
    load_dotenv --root "$_wn_root" HIMMEL_WORKTREE_NUDGE || true
fi

_wn_truthy() {
    case "$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')" in
        ""|0|false|off|no) return 1 ;;
        *) return 0 ;;
    esac
}
_wn_truthy "${HIMMEL_WORKTREE_NUDGE:-}" || exit 0

[ "${EDIT_ON_MAIN_OK:-0}" = "1" ] && exit 0
[ -f "$_wn_root/.single-writer" ] && exit 0

# shellcheck source=../guardrails/lib.sh
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/../guardrails/lib.sh" 2>/dev/null || exit 0

_wn_frame=""
_wn_rc=0
is_on_main "$_wn_root" || _wn_rc=$?
if [ "$_wn_rc" -eq 0 ]; then
    _wn_frame="on main/master"
elif [ "$_wn_rc" -eq 1 ]; then
    [ -d "$_wn_root/.git" ] || exit 0
    _wn_frame="on a feature branch in the PRIMARY checkout"
else
    exit 0
fi

printf '<system-reminder>\n[worktree-nudge] advisory (gh#230): the launched checkout %s is %s, where block-edit-on-main will REFUSE the first Edit/Write. Plan feature work in a worktree BEFORE editing, not after the block:\n    /worktree feat/<scope>          # create an isolated worktree\n    /clean_garden feat/<scope>      # prune merged worktrees + create in one shot\nExempt: edits under handovers/, single-writer repos, or an emergency hotfix relaunched with EDIT_ON_MAIN_OK=1. Advisory only, not a blocker.\n</system-reminder>\n' "$_wn_disp" "$_wn_frame"
exit 0
