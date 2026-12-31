#!/usr/bin/env bash
# scripts/lanes/role-profile.sh - the role-to-profile rule.
# Platform: POSIX bash 3.2+.
set -u
DOC="${1:-}"
case "$DOC" in
    -h|--help)
        cat <<'USAGE'
role-profile.sh - print the plugin profile a session resumed from a handover doc runs under.

Usage: role-profile.sh <handover doc>
The first match wins:
  1. a `profile: <name>` line in the first 60 lines
  2. chief: the first `# ` heading in the first 60 lines says CHIEF, or the file name has `console` or ends in -chief.md
  3. worker-impl: the doc has a RETASK token or nonce
  4. user, with a note on stderr
Exit codes: 0 printed, 2 no readable doc.
USAGE
        exit 0 ;;
esac
# shellcheck disable=SC2015  # the braced group exits; A && B || C is the intended guard
[ -n "$DOC" ] && [ -f "$DOC" ] && [ -r "$DOC" ] || { echo "role-profile: usage: role-profile.sh <handover doc> (not a readable file: '$DOC')" >&2; exit 2; }
HEAD60="$(head -n 60 "$DOC")"
# shellcheck disable=SC2016  # backticks in the sed regex are literal
EXPLICIT="$(printf '%s\n' "$HEAD60" | sed -n -E 's/^[>* -]*profile:[[:space:]]*`?([A-Za-z0-9._-]+)`?[[:space:]]*$/\1/p' | head -n 1)"
if [ -n "$EXPLICIT" ]; then printf '%s\n' "$EXPLICIT"; exit 0; fi
BASE="$(basename "$DOC")"
FIRST_HEADING="$(printf '%s\n' "$HEAD60" | grep -m1 '^# ')"
case "$FIRST_HEADING" in *CHIEF*) echo chief; exit 0 ;; esac
case "$BASE" in *console*|*-chief.md) echo chief; exit 0 ;; esac
if grep -qE "RETASK token|[Yy]our RETASK nonce is($| \`[^\` ]+\`| [[:alnum:]]+-[[:alnum:]])" "$DOC"; then echo worker-impl; exit 0; fi
echo "role-profile: $BASE is neither a chief nor a worker doc; defaulting to profile 'user'" >&2
echo user
