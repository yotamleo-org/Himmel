#!/bin/sh
# ask-program.sh - lets the placed himmel program answer one entry of this plugin in a himmel checkout, and runs today's command everywhere else.
# Usage: ask-program.sh <event> <entry name> <limit seconds> <today's command>, the call on stdin. POSIX sh.
# Only in a checkout that himmel-scope.sh calls "himmel" and whose pin file names the entry; the list of checks is this plugin's own, so the project's copy of a plugin check never answers.
set -u
today=${4:-}
here=${0%/*}
project=${CLAUDE_PROJECT_DIR-}

run_today() {
    command -p sh -c "$today"
    exit $?
}

[ -n "$today" ] || { echo "himmel: ask-program.sh got no command to fall back to, so this call is refused" >&2; exit 2; }
[ -e "${HOME:-}/.himmel/phase/himmel" ] || run_today
[ -n "$project" ] && [ -n "${HIMMEL_REPO-}" ] || run_today
[ -r "$here/phase-entry.sh" ] && [ -r "$here/lib/himmel-scope.sh" ] || run_today
# shellcheck source=lib/himmel-scope.sh
. "$here/lib/himmel-scope.sh"
real=$(_hs_canon "$project") || real=
[ -n "$real" ] && [ -f "$real/scripts/hooks/lib/phase-pin.sh" ] || run_today
named=
while IFS= read -r line; do
    case $line in "export PHASE_PIN_ENTRY='${2-} "*) named=1 ;; esac
done 2>/dev/null < "$real/scripts/hooks/lib/phase-pin.sh"
[ -n "$named" ] || run_today
[ "$(himmel_scope "$real")" = himmel ] || run_today

bash=
old_ifs=$IFS
IFS=:
set -f
for dir in $PATH /bin /usr/bin; do
    case $dir in /*) ;; *) continue ;; esac
    [ -f "$dir/bash" ] && [ -x "$dir/bash" ] || continue
    dir=$(_hs_canon "$dir") || continue
    case $dir/ in "$real"/*) continue ;; esac
    bash=$dir/bash
    break
done
set +f
IFS=$old_ifs
[ -n "$bash" ] || run_today

case $1 in
    PreToolUse | PermissionRequest | UserPromptSubmit) ;;
    *) exec "$bash" -p "$here/phase-entry.sh" "$@" ;;
esac
HIMMEL_ENTRY_VERDICT=1 "$bash" -p "$here/phase-entry.sh" "$@"
code=$?
case $code in
    90) exit 0 ;;
    2) ;;
    *) echo "himmel: the plugin's hook entry ended (code $code) without saying the checks ran, so this call is refused; update or reinstall the plugin himmel-ops in your own terminal" >&2 ;;
esac
exit 2
