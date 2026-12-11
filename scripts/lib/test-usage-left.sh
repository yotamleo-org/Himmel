#!/usr/bin/env bash
# test-usage-left.sh — the three shared pieces of scripts/lib/usage-left.sh.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
LIB="$HERE/usage-left.sh"
W="$(mktemp -d "${TMPDIR:-/tmp}/usage-left.XXXXXX")" || exit 1
trap 'rm -rf "$W"' EXIT
fails=0
check() {
    if [ "$2" = "$3" ]; then printf 'ok - %s\n' "$1"; else printf "FAIL - %s (expected '%s', got '%s')\n" "$1" "$2" "$3"; fails=$((fails + 1)); fi
}

before="$(compgen -v | grep -v '^BASH\|^PIPESTATUS\|^_$' | sort)"
# shellcheck source=usage-left.sh
# shellcheck disable=SC1091
. "$LIB" || { echo "FAIL - cannot source $LIB"; exit 1; }
after="$(compgen -v | grep -v '^BASH\|^PIPESTATUS\|^_$' | grep -v '^before$' | sort)"
check 'sourcing the lib leaks no variable' "$before" "$after"

check 'left_at_reset 40 0.4167 72 prints 30.0' 30.0 "$(left_at_reset 40 0.4167 72)"
check 'left_at_reset never prints below 0' 0.0 "$(left_at_reset 90 2 72)"

check 'reset_hours on a past reset prints ?' '?' "$(reset_hours '1970-01-01T00:30:00Z' 7200)"
check 'reset_hours on an unparseable reset prints ?' '?' "$(reset_hours 'not-a-date' 7200)"
check 'reset_hours reads a bare epoch' 2.000000 "$(reset_hours 14400 7200)"
check 'reset_hours reads an ISO time with a fraction and an offset' 2.000000 "$(reset_hours '1970-01-01T04:00:00.797726+00:00' 7200)"

row() { printf '{"ts":"%s","seven_day":"%s","age":"%s","account":"%s","fable_used":"%s"}\n' "$@"; }
L="$W/ledger.jsonl"
{
    row 1970-01-02T00:00:00Z 11 0 aaaaaaaaaaaaaaaa 1
    row 1970-01-01T20:00:00Z 99 0 aaaaaaaaaaaaaaaa 1
    row 1970-01-02T01:00:00Z 12 0 aaaaaaaaaaaaaaaa 2
    row 1970-01-02T02:00:00Z '' 0 aaaaaaaaaaaaaaaa 3
    row 1970-01-02T03:00:00Z 13 601 aaaaaaaaaaaaaaaa 3
    row 1970-01-02T04:00:00Z 14 -5 aaaaaaaaaaaaaaaa 3
    row 1970-01-02T05:00:00Z 15 0 bbbbbbbbbbbbbbbb 3
    printf 'not json\n'
    row 1970-01-02T06:00:00Z 16 60 aaaaaaaaaaaaaaaa ''
} > "$L"
check 'login_samples skips empty, stale, negative-age and other-login rows and stops at the first older row' \
    '107940 16|90000 12' \
    "$(login_samples "$L" aaaaaaaaaaaaaaaa 82800 | paste -sd'|' -)"
check 'login_samples appends the named fields, - for an empty one' \
    '107940 16 -|90000 12 2' \
    "$(login_samples "$L" aaaaaaaaaaaaaaaa 82800 fable_used | paste -sd'|' -)"
check 'login_samples on a missing ledger prints nothing' '' "$(login_samples "$W/gone" aaaaaaaaaaaaaaaa 0)"

if [ "$fails" -eq 0 ]; then echo 'PASS - test-usage-left.sh'; exit 0; fi
echo "FAIL - test-usage-left.sh ($fails failure(s))"; exit 1
