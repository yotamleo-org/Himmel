#!/usr/bin/env bash
# PreToolUse workflow check: refuse an Edit, Write or MultiEdit whose result adds a code comment the pre-commit gate would refuse.
# The decision is the exit of check-new-comments.sh --proposed in the edited file's own repo; this hook counts nothing itself.
# A workflow nudge, so it fails open on its own errors. Bypass: NEW_COMMENT_EDIT_OK=1 in the launching shell.
set -uo pipefail
export LC_ALL=C

here=${BASH_SOURCE[0]%/*}
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.

[ "${NEW_COMMENT_EDIT_OK:-0}" = 1 ] && exit 0
if ! { [ -r "$here/lib/hook-jq.sh" ] && . "$here/lib/hook-jq.sh"; } 2>/dev/null; then echo "block-new-comment-edit.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
command -v jq >/dev/null 2>&1 || exit 0
command -v node >/dev/null 2>&1 || exit 0

input=$(cat) || exit 0
tool=$(printf '%s' "$input" | jq -r '.tool_name // ""' 2>/dev/null) || exit 0  # swallow-ok: an unparseable payload passes the call
case "$tool" in
    Edit|Write|MultiEdit) ;;
    *) exit 0 ;;
esac
fp=$(printf '%s' "$input" | jq -r '(.tool_input.file_path // "") | if type == "string" then . else "" end' 2>/dev/null) || exit 0  # swallow-ok: an unparseable payload passes the call
[ -n "$fp" ] || exit 0
case "$fp" in
    /*) ;;
    *)
        cwd=$(printf '%s' "$input" | jq -r '(.cwd // "") | if type == "string" then . else "" end' 2>/dev/null) || exit 0  # swallow-ok: an unparseable payload passes the call
        [ -n "$cwd" ] || exit 0
        fp="$cwd/$fp"
        ;;
esac
[ -L "$fp" ] && exit 0

# shellcheck source=../lib/git-clean.sh
{ [ -r "$here/../lib/git-clean.sh" ] && . "$here/../lib/git-clean.sh"; } 2>/dev/null || exit 0  # swallow-ok: fail-open workflow nudge, no decision on error
git_env_scrub
{ [ -r "$here/../lib/canon-path.sh" ] && . "$here/../lib/canon-path.sh"; } 2>/dev/null || exit 0
phys=$(canon_path_partial "$fp") || exit 0  # swallow-ok: a path with no existing ancestor is not judged
dir=${phys%/*}
while [ -n "$dir" ] && [ ! -d "$dir" ]; do dir=${dir%/*}; done
[ -n "$dir" ] || exit 0
top=$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null) || exit 0  # swallow-ok: a path outside any repository is not judged
[ -n "${CLAUDE_PROJECT_DIR:-}" ] || exit 0
mine=$(git -C "$CLAUDE_PROJECT_DIR" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || exit 0  # swallow-ok: a session outside a repository judges nothing
theirs=$(git -C "$top" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || exit 0  # swallow-ok: an unreadable repository is not judged
[ "$mine" = "$theirs" ] || exit 0
gate="$top/scripts/lint/check-new-comments.sh"
[ -f "$gate" ] || exit 0
case "$phys" in
    "$top"/*) rel=${phys#"$top"/} ;;
    *) exit 0 ;;
esac

code_re=$(bash "$gate" --code-re 2>/dev/null) || exit 0  # swallow-ok: a gate copy without --code-re passes silently
[ -n "$code_re" ] || exit 0
grep -Eq -- "$code_re" <<<"$rel" || exit 0

tmp=$(mktemp -t new-comment-edit.XXXXXX) || exit 0  # prim-ok: a hook runs from any checkout, without scripts/lib
trap 'rm -f "$tmp"' EXIT
printf '%s' "$input" | node "$here/simulate-memory-edit.js" --out "$tmp" >/dev/null 2>&1 || exit 0  # swallow-ok: an unmatched or unreadable edit is judged by the tool and by the commit gate

out=$(cd "$top" && bash scripts/lint/check-new-comments.sh --proposed "$rel" "$tmp" 2>&1)
rc=$?
case "$rc" in
    0) exit 0 ;;
    1) ;;
    *)
        echo "new-comment-edit: cannot evaluate, the pre-commit gate still judges the commit" >&2
        exit 0
        ;;
esac

msg="new-comment-edit: this edit adds a code comment outside the keep list, and the pre-commit gate refuses the commit.
$out
To move a comment, delete it first, or make the move one MultiEdit.
Bypass: NEW_COMMENT_EDIT_OK=1 in the launching shell."
reason=$(printf '%s' "$msg" | jq -Rs . 2>/dev/null) || reason='"new-comment-edit: this edit adds a code comment outside the keep list"'  # swallow-ok: a failed encode falls to the fixed deny text; the deny still happens
printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":%s}}\n' "$reason"
printf '%s\n' "$msg" >&2
exit 2
