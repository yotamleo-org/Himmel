#!/usr/bin/env bash
# evidence: the live-settings guard's agy text helpers strip quotes and split segments with one tr pass each, with no bracket-class substitution that is quadratic on bash 3.2.
# not-shown: the bash 3.2.57 wall time of the 400-line heredoc case (the sandbox hides that binary; the station measured it)
# not-shown: every other bracket-class substitution in the hook, and the guard's allow and deny decisions (test-block-edit-live-settings.sh covers them)
set -u

hook=scripts/hooks/block-edit-live-settings.sh
echo "\$ inspect _agy_text_writes and _agy_text_segs in $hook"

body() { awk -v fn="$1" '$0 ~ "^" fn "\\(\\) \\{" { on = 1 } on { print } on && /^}/ { exit }' "$hook"; }

bad=''
for fn in _agy_text_writes _agy_text_segs; do
    case "$fn" in _agy_text_writes) want='[|] tr -d ' ;; *) want="[|] (LC_ALL=C )?tr '[(][)]" ;; esac
    text="$(body "$fn")"
    [ -n "$text" ] || { echo "setup error: $fn not found in $hook"; exit 2; }
    classes="$(printf '%s\n' "$text" | grep -cE '\$\{[a-z]+//\[' || true)"
    strips="$(printf '%s\n' "$text" | grep -cE "$want" || true)"
    echo "$fn: bracket-class substitutions=$classes tr passes=$strips"
    [ "$classes" = 0 ] || bad="$bad $fn has $classes bracket-class substitution(s);"
    [ "$strips" -ge 1 ] || bad="$bad $fn has no tr pass;"
done

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:${bad%;}"
exit 1
