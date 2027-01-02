#!/usr/bin/env bash
# Tests for scripts/lib/set-env-var.sh: a value is stored as given, and one with a line break is refused.
# Promise: a saved setting keeps its backslashes, and a value with a line break is refused instead of written in pieces.
set -uo pipefail

LIB="$(cd "$(dirname "$0")" && pwd)"
SET_ENV="$LIB/set-env-var.sh"

FAILED=0
assert_eq() {
    local label="$1" expected="$2" actual="$3"
    if [ "$expected" = "$actual" ]; then echo "PASS $label"
    else echo "FAIL $label — expected '$expected', got '$actual'"; FAILED=$((FAILED + 1)); fi
}

TMP=$(mktemp -d "${TMPDIR:-.}/set-env-var-test.XXXXXX") || exit 1
trap 'rm -rf "$TMP"' EXIT
E="$TMP/a.env"

printf 'A=1\nKEY=old\nB=2\n' > "$E"
bash "$SET_ENV" KEY 'a\nb' --env-file "$E" >/dev/null 2>&1
assert_eq "T1 the update succeeds" 0 "$?"
assert_eq "T1 an updated key keeps its backslash" 'A=1|KEY=a\nb|B=2' "$(paste -sd'|' "$E")"

printf 'A=1\n' > "$E"
bash "$SET_ENV" KEY 'a\nb' --env-file "$E" >/dev/null 2>&1
assert_eq "T2 the update succeeds" 0 "$?"
assert_eq "T2 a new key keeps its backslash" 'A=1|KEY=a\nb' "$(paste -sd'|' "$E")"

for brk in $'\n' $'\r'; do
    for start in 'A=1' 'KEY=old'; do
        printf '%s\n' "$start" > "$E"
        bash "$SET_ENV" KEY "x${brk}EVIL=1" --env-file "$E" >/dev/null 2>&1
        assert_eq "T3 a value with a line break is refused, $start" "1" "$?"
        assert_eq "T3 and the file is unchanged, $start" "$start" "$(cat "$E")"
    done
done

echo
if [ "$FAILED" -eq 0 ]; then echo "All set-env-var tests passed."
else echo "$FAILED set-env-var test(s) failed."; exit 1; fi
