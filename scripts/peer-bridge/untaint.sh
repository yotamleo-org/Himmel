#!/usr/bin/env bash
set -u

refuse() {
    printf 'untaint: %s\n' "$1" >&2
    exit 3
}

sid="${1:-}"
S="${HOME:-}/.himmel/peer-bridge"

if [ -n "${CLAUDECODE:-}" ] || [ -n "${CLAUDE_CODE_SESSION_ID:-}" ]; then
    refuse "run this yourself in a terminal, not from a Claude session"
fi
if [ -z "$sid" ] || [ "${#sid}" -gt 64 ]; then refuse "usage: untaint.sh <session_id>"; fi
case "$sid" in *[!A-Za-z0-9-]*) refuse "invalid session_id" ;; esac
[ -d "$S/taint" ] || refuse "no taint dir under $S"

{ exec 3</dev/tty; } 2>/dev/null || refuse "needs a human at a terminal (/dev/tty)"
printf 'Clear the peer taint of session %s? Type yes: ' "$sid" >&2
ans=""
read -r ans <&3 || refuse "no answer"
[ "$ans" = yes ] || refuse "not cleared"

rm -f "$S/taint/$sid" "$S/taint/$sid".pending.* || refuse "could not remove the taint files of $sid"
for f in "$S/taint/$sid" "$S/taint/$sid".pending.*; do
    if [ -e "$f" ]; then refuse "a taint file of $sid is still there: $f"; fi
done
by=$(printf '%s' "${USER:-unknown}" | tr -c 'A-Za-z0-9._-' '_')
printf '{"sid":"%s","by":"%s","at":"%s"}\n' "$sid" "$by" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$S/taint/cleared.log" \
    || refuse "cleared $sid but could not append taint/cleared.log"
echo "untaint: cleared $sid"
