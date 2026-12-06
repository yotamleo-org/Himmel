#!/usr/bin/env bash
# Tests for scripts/lib/dedupe-path.sh.
set -uo pipefail

LIB="$(cd "$(dirname "$0")" && pwd)/dedupe-path.sh"
# shellcheck source=dedupe-path.sh
# shellcheck disable=SC1091
. "$LIB"

FAILED=0
assert_eq() {
    local label="$1" expected="$2" actual="$3"
    if [ "$expected" = "$actual" ]; then
        echo "PASS $label"
    else
        echo "FAIL $label — expected '$expected', got '$actual'"
        FAILED=$((FAILED + 1))
    fi
}

got=$(dedupe_path "/a:/b:/c")
assert_eq "T1 no dupes is a no-op" "/a:/b:/c" "$got"

got=$(dedupe_path "/a:/a:/b")
assert_eq "T2 adjacent dupe collapsed" "/a:/b" "$got"

got=$(dedupe_path "/plugin/bin:/usr/bin:/plugin/bin:/local/bin:/plugin/bin")
assert_eq "T3 first occurrence position kept" "/plugin/bin:/usr/bin:/local/bin" "$got"

got=$(dedupe_path "")
assert_eq "T4 empty in, empty out" "" "$got"

got=$(dedupe_path "/only")
assert_eq "T5 single entry unchanged" "/only" "$got"

got=$(dedupe_path "/x:/x:/x:/x")
assert_eq "T6 all-dupes collapse to one" "/x" "$got"

once=$(dedupe_path "/plugin/bin:/usr/bin:/plugin/bin")
twice=$(dedupe_path "$once")
assert_eq "T7 idempotent" "$once" "$twice"

PLUGIN_BINS="/plugins/a/bin:/plugins/b/bin:/plugins/c/bin"
BASE_PATH="/usr/bin:/bin"

claude_start_inject() {
    printf '%s:%s' "$PLUGIN_BINS" "$1"
}

occurrence_count() {
    printf '%s' "$1" | tr ':' '\n' | grep -c -x -- "$2"
}

undeduped="$BASE_PATH"
for _ in 1 2 3 4 5; do
    undeduped="$(claude_start_inject "$undeduped")"
done
undeduped_occurrences=$(occurrence_count "$undeduped" "/plugins/a/bin")
assert_eq "T8a without fix: 5 hops grow one plugin bin to 5 occurrences" "5" "$undeduped_occurrences"

deduped="$BASE_PATH"
for _ in 1 2 3 4 5; do
    deduped="$(dedupe_path "$(claude_start_inject "$deduped")")"
done
deduped_occurrences=$(occurrence_count "$deduped" "/plugins/a/bin")
assert_eq "T8b with fix: 5 hops stay capped at 1 occurrence" "1" "$deduped_occurrences"

got=$(dedupe_path "/usr/bin:")
assert_eq "T9 trailing empty entry preserved" "/usr/bin:" "$got"

got=$(dedupe_path ":/usr/bin")
assert_eq "T10 leading empty entry preserved" ":/usr/bin" "$got"

got=$(dedupe_path "::")
assert_eq "T11 consecutive empty entries collapse to one" "" "$got"

NL=$'\n'
ENTRY_NL="/opt/weird${NL}dir"

got=$(dedupe_path "/a:${ENTRY_NL}:/b")
assert_eq "T12 newline-embedded entry round-trips, no dupes" "/a:${ENTRY_NL}:/b" "$got"

got=$(dedupe_path "/plugin/bin:${ENTRY_NL}:/plugin/bin")
assert_eq "T13 newline-embedded entry survives a duplicate elsewhere" "/plugin/bin:${ENTRY_NL}" "$got"

echo
if [ "$FAILED" -eq 0 ]; then
    echo "All dedupe-path tests passed."
else
    echo "$FAILED dedupe-path test(s) failed."
    exit 1
fi
