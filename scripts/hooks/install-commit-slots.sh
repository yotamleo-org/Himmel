#!/usr/bin/env bash
# Add the commit slot to the pre-commit hook that `pre-commit install` wrote.
# Running it again changes nothing; a later `pre-commit install` removes the
# line, so setup runs this after it.
set -uo pipefail
here="$(CDPATH='' cd -- "$(dirname -- "$0")" >/dev/null && pwd)" || exit 1
# shellcheck source=/dev/null
. "$here/../lib/git-clean.sh" || exit 1

hook="$(git_clean rev-parse --git-path hooks/pre-commit)" || exit 1
if [ ! -f "$hook" ] || [ ! -r "$hook" ]; then
    echo "install-commit-slots: no readable pre-commit hook at $hook" >&2
    exit 1
fi
line='[ ! -f scripts/hooks/commit-slot.sh ] || . scripts/hooks/commit-slot.sh'
found=0
grep -qxF "$line" "$hook" || found=$?
[ "$found" -ne 0 ] || exit 0
[ "$found" -eq 1 ] || exit 1
if ! grep -qE '^#!( *[^ ]*/env( +-S)?)? *([^ ]*/)?bash( |$)' < <(head -n 1 "$hook"); then
    echo "install-commit-slots: $hook is not a bash script, left as it is" >&2
    exit 1
fi
new="$(awk -v add="$line" '{ print } NR == 1 { print add }' "$hook")" || exit 1
tmp="$(mktemp "$hook.XXXXXX")" || exit 1
trap 'rm -f -- "$tmp"' EXIT
printf '%s\n' "$new" >"$tmp" || exit 1
chmod 755 "$tmp" && [ -x "$tmp" ] || exit 1
# prim-ok: git skips a hook that is not executable, so the mode is set before the rename
mv -f -- "$tmp" "$hook"
