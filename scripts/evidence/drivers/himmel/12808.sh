#!/usr/bin/env bash
# evidence: case 11953-17 of the live-settings guard test hands its brace word to the hook as one command string, not split by bash 3.2.
# not-shown: the hook itself (unchanged) and the full suite run; the Mac mini /bin/bash 3.2.57 run is quoted in the PR body
# mutate: scripts/hooks/test-block-edit-live-settings.sh:4091
# shellcheck disable=SC2016
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
t="$src/scripts/hooks/test-block-edit-live-settings.sh"
[ -f "$t" ] || fail "no test file"
w="$(mktemp -d "${TMPDIR:?}/ev-12808.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT

start="$(grep -n '^assert_rc "11953-17 ' "$t" | cut -d: -f1)"
[ -n "$start" ] || fail "case 11953-17 is missing"
sed -n "$((start - 1)),$((start + 1))p" "$t" > "$w/case.sh"
echo "== case 11953-17 found at line $start, $(wc -l < "$w/case.sh") lines"

{
    printf "%s\n" "FAKEHOME=/fake PRIMARY=/primary" "assert_rc() { echo \"assert_rc got: \$3\"; }" "bash_rc_of() { echo \"\$#\"; }"
    cat "$w/case.sh"
} > "$w/run.sh"

shell=""
for b in "${BASH32:-}" /bin/bash; do
    [ -n "$b" ] && [ -x "$b" ] || continue
    case "$("$b" -c 'echo "$BASH_VERSION"' 2>/dev/null)" in 3.2*) shell="$b"; break ;; esac
done

echo "== words handed to bash_rc_of (expect 3: cwd, command, HOME=...)"
if [ -n "$shell" ]; then
    n="$("$shell" "$w/run.sh" | sed -n 's/^assert_rc got: //p')"
    echo "   bash 3.2: $n"
    [ "$n" = 3 ] || fail "bash 3.2 split the command into $n words"
else
    echo "   no bash 3.2 reachable here; checking the shape that triggers the split"
fi

if grep -q '"\$(bash_rc_of .*{q=1' "$t"; then
    fail "the brace word is still written inside the command substitution"
fi
grep -q '^c="gh api graphql -f {q=1,' "$t" || fail "the command string is not assigned before the assert"
grep -q '"\$(bash_rc_of "\$PRIMARY" "\$c" HOME=' "$t" || fail "the assert does not pass the variable"

echo "EVIDENCE-CLAIM holds"
exit 0
