#!/usr/bin/env bash
# scripts/lanes/bench/scorecard/test-worker-relaunch.sh - RED/GREEN suite for
# worker-relaunch.sh. House check/contains style, per scripts/test-context-fill.sh.
#
# worker-relaunch.sh flags/branches covered:
#   --since (required, exit 2 if missing)
#   --until (optional)
#   unknown argument -> exit 2
#   SCORECARD_HANDOVER_DIR missing/unset with no configured handover -> exit 2
#   runs = highest N in "> **RUN N NOTE" blocks, default 1 when absent;
#     relaunches = runs-1
#   blocked_bullets = "- [HH:MM] BLOCKED" lines
#   wrapped_blocked = "- [HH:MM] WRAPPED ... BLOCKED" lines (distinct from,
#     and not double-counted into, blocked_bullets)
#   doc_date = the LAST YYYY-MM-DD substring in the filename (not the first)
#   since/until are day-truncated; since is inclusive, until is exclusive
#   TOTAL row aggregates n/relaunches(+mean)/blocked(+mean)/wrapped
#   the handover-doc glob ignores undated filenames; a dated doc worker-identity.sh
#     does not call a worker is skipped as no-worker-token
#
# Platform guard: POSIX bash 3.2+.
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
RELAUNCH="$HERE/worker-relaunch.sh"
fails=0

check_exit() {
    name="$1"; actual="$2"; expected="$3"
    if [ "$actual" = "$expected" ]; then
        echo "ok - $name"
    else
        echo "FAIL - $name: expected exit [$expected] got [$actual]"
        fails=$((fails + 1))
    fi
}

check_contains() {
    name="$1"; haystack="$2"; needle="$3"
    case "$haystack" in
        *"$needle"*) echo "ok - $name" ;;
        *) echo "FAIL - $name: expected to contain [$needle] in [$haystack]"; fails=$((fails + 1)) ;;
    esac
}

check() {
    name="$1"; actual="$2"; expected="$3"
    if [ "$actual" = "$expected" ]; then
        echo "ok - $name"
    else
        echo "FAIL - $name: expected [$expected] got [$actual]"
        fails=$((fails + 1))
    fi
}

export SCORECARD_HANDOVER_DIR="$HERE/fixtures/leg-relaunch/main"
"$RELAUNCH" >/dev/null 2>&1
check_exit "usage: missing --since exits 2" "$?" "2"

"$RELAUNCH" --since 2026-01-01T00:00:00Z --bogus foo >/dev/null 2>&1
check_exit "usage: unknown argument exits 2" "$?" "2"

export SCORECARD_HANDOVER_DIR="$HERE/fixtures/leg-relaunch/does-not-exist"
"$RELAUNCH" --since 2026-01-01T00:00:00Z >/dev/null 2>&1
check_exit "handover dir: nonexistent SCORECARD_HANDOVER_DIR exits 2" "$?" "2"

export SCORECARD_HANDOVER_DIR="$HERE/fixtures/leg-relaunch/main"
MAIN_OUT=$("$RELAUNCH" --since 2026-01-01T00:00:00Z 2>/dev/null)
check_exit "main: exits 0" "$?" "0"
check_contains "main: no RUN block defaults to runs=1, relaunches=0" \
    "$MAIN_OUT" "$(printf 'workerN9200\t1\t0\t1\t0\t')"
check_contains "main: a RUN 2 NOTE block yields runs=2, relaunches=1" \
    "$MAIN_OUT" "$(printf 'workerN9200\t2\t1\t0\t1\t')"
check_contains "main: TOTAL row aggregates n/relaunches/blocked/wrapped across both docs" \
    "$MAIN_OUT" "$(printf 'TOTAL(n=2)\t-\t1 (mean 0.50)\t1 (mean 0.50)\t1\t-')"
check_contains "main: coverage triple beside the TOTAL row" \
    "$MAIN_OUT" "coverage: discovered=2 parsed=2 skipped=0"

export SCORECARD_HANDOVER_DIR="$HERE/fixtures/leg-relaunch/two-dates"
TWO_DATES_OUT=$("$RELAUNCH" --since 2026-08-01T00:00:00Z 2>/dev/null)
check_exit "two-dates: exits 0" "$?" "0"
check_contains "two-dates: doc_date uses the LAST date in the filename" \
    "$TWO_DATES_OUT" "workerN9210"

export SCORECARD_HANDOVER_DIR="$HERE/fixtures/leg-relaunch/since-edge"
SINCE_OUT=$("$RELAUNCH" --since 2026-08-03T00:00:00Z 2>/dev/null)
check_exit "since-edge: exits 0" "$?" "0"
check "since-edge: only the doc dated exactly at --since's day is included" \
    "$(printf '%s\n' "$SINCE_OUT" | grep -c '^workerN')" "1"
check_contains "since-edge: the surviving doc is the one at the boundary" "$SINCE_OUT" "workerN9221"

export SCORECARD_HANDOVER_DIR="$HERE/fixtures/leg-relaunch/until-edge"
UNTIL_OUT=$("$RELAUNCH" --since 2026-01-01T00:00:00Z --until 2026-08-06T00:00:00Z 2>/dev/null)
check_exit "until-edge: exits 0" "$?" "0"
check "until-edge: a doc dated exactly at --until's day is excluded" \
    "$(printf '%s\n' "$UNTIL_OUT" | grep -c '^workerN')" "1"
check_contains "until-edge: the surviving doc is the one before the boundary" "$UNTIL_OUT" "workerN9230"

export SCORECARD_HANDOVER_DIR="$HERE/fixtures/leg-relaunch/ignore-nonmatching"
IGNORE_OUT=$("$RELAUNCH" --since 2026-01-01T00:00:00Z 2>/dev/null)
check_exit "ignore-nonmatching: exits 0" "$?" "0"
check "ignore-nonmatching: an undated filename is not picked up, and both worker spellings are" \
    "$(printf '%s\n' "$IGNORE_OUT" | grep -c '^workerN')" "2"
check "ignore-nonmatching: the coverage triple counts the current-scheme doc as parsed" \
    "$(printf '%s\n' "$IGNORE_OUT" | grep '^coverage:')" "coverage: discovered=2 parsed=2 skipped=0"

export SCORECARD_HANDOVER_DIR="$HERE/fixtures/leg-relaunch/leg-spellings"
SPELL_OUT=$("$RELAUNCH" --since 2026-01-01T00:00:00Z 2>/dev/null)
check_exit "worker-spellings: exits 0" "$?" "0"
check_contains "worker-spellings: canonical <TICKET>-N<k>- doc parsed (RUN 3 NOTE -> runs=3, blocked=1)" \
    "$SPELL_OUT" "$(printf 'workerN9500\t3\t2\t1\t0\t')"
check_contains "worker-spellings: -worker<k>- doc with no N parsed" \
    "$SPELL_OUT" "$(printf 'workerN9501\t1\t0\t0\t0\t')"
check_contains "worker-spellings: legacy -legN<k>- doc parsed (wrapped_blocked=1)" \
    "$SPELL_OUT" "$(printf 'workerN9502\t2\t1\t0\t1\t')"
check "worker-spellings: the non-worker doc is not a row" \
    "$(printf '%s\n' "$SPELL_OUT" | grep -c 'mission-relaunch')" "0"
check_contains "worker-spellings: a drift-keyed legacy doc (no <KEY>-<digits>) parsed" \
    "$SPELL_OUT" "$(printf 'workerN9503\t1\t0\t0\t0\t')"
check "worker-spellings: parsed rises to 4 and the non-worker doc is still skipped with a named reason" \
    "$(printf '%s\n' "$SPELL_OUT" | grep '^coverage:')" "coverage: discovered=5 parsed=4 skipped=1 (no-worker-token=1)"

export SCORECARD_HANDOVER_DIR="$HERE/fixtures/leg-relaunch/sort-order"
SORT_OUT=$("$RELAUNCH" --since 2026-01-01T00:00:00Z 2>/dev/null)
check_exit "sort-order: exits 0" "$?" "0"
WORKER_SESSION_ORDER=$(printf '%s\n' "$SORT_OUT" | grep -oE '^workerN[0-9]+' | tr '\n' ',')
check "sort-order: workers are ordered numerically by worker number, not lexicographically" \
    "$WORKER_SESSION_ORDER" "workerN9,workerN10,workerN207,workerN1000,"

SORT_V_COUNT=$(grep -c 'sort -V' "$RELAUNCH")
check "portability: worker-relaunch.sh does not use GNU-only sort -V" "$SORT_V_COUNT" "0"

UNR_DIR=$(mktemp -d "${TMPDIR:-/tmp}/relaunch-unreadable.XXXXXX") || { echo "FAIL - unreadable: mktemp -d"; exit 1; }
cp "$HERE"/fixtures/leg-relaunch/main/* "$UNR_DIR"/ || { echo "FAIL - unreadable: cp fixture"; exit 1; }
UNR_FILE=$(find "$UNR_DIR" -type f | sort | head -1)
[ -n "$UNR_FILE" ] || { echo "FAIL - unreadable: no fixture file copied"; exit 1; }
chmod 000 "$UNR_FILE" || { echo "FAIL - unreadable: chmod 000"; exit 1; }
if [ -r "$UNR_FILE" ]; then
    echo "ok - unreadable: SKIPPED (chmod 000 leaves the file readable, e.g. running as root)"
else
    export SCORECARD_HANDOVER_DIR="$UNR_DIR"
    UNR_OUT=$("$RELAUNCH" --since 2026-01-01T00:00:00Z 2>/dev/null)
    check "unreadable: the coverage line names the unreadable doc and does not count it parsed" \
        "$(printf '%s\n' "$UNR_OUT" | grep '^coverage:')" "coverage: discovered=2 parsed=1 skipped=1 (unreadable=1)"
fi
chmod 600 "$UNR_FILE"; rm -rf "$UNR_DIR"

echo "---"
if [ "$fails" -eq 0 ]; then
    echo "PASS - test-worker-relaunch.sh: 0 failures"
    exit 0
else
    echo "FAIL - test-worker-relaunch.sh: $fails failure(s)"
    exit 1
fi
