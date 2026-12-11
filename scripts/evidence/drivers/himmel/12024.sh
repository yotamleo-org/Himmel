#!/usr/bin/env bash
# evidence: redact.sh and afk_sudo.py replace a quoted multi-word flag value whole, including a terminal backslash after the closing quote.
# not-shown: single-quoted values, glued tails, later quoted segments and escaped quotes, which the shared fixture suite covers
# not-shown: a live afk-sudo request, the Telegram or log sinks that call the redactors, and macOS
set -u

input='run --password "alpha bravo"'\\
want='run --password "[REDACTED]"'
printf 'input:        %s\n' "$input"

# shellcheck disable=SC1091
shell_out="$(bash -c '. scripts/lib/redact.sh && redact "$1"' _ "$input")" || shell_out="(redact.sh failed)"
printf 'redact.sh:    %s\n' "$shell_out"

py_out="$(printf '%s' "$input" | python3 -I -B -c 'import sys; sys.path.insert(0, "scripts/lib/afk-sudo"); import afk_sudo; sys.stdout.write(afk_sudo.redact(sys.stdin.read()))')" || py_out="(afk_sudo.py failed)"
printf 'afk_sudo.py:  %s\n' "$py_out"

bad=""
[ "$shell_out" = "$want" ] || bad="$bad redact.sh"
[ "$py_out" = "$want" ] || bad="$bad afk_sudo.py"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: not fully redacted by$bad"
exit 1
