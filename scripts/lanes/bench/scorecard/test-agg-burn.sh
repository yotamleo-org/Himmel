#!/usr/bin/env bash
# scripts/lanes/bench/scorecard/test-agg-burn.sh - RED/GREEN suite for
# agg-burn.sh. House check/contains style, per scripts/test-context-fill.sh.
#
# agg-burn.sh flags/branches covered:
#   --since (required, exit 2 if missing/bad)
#   --until (optional, exit 2 if bad)
#   unknown argument -> exit 2
#   SCORECARD_PROJECTS_DIR missing -> exit 2
#   since-window: last_epoch >= SINCE_EPOCH is the inclusive lower edge
#   until-window: first_epoch >= UNTIL_EPOCH is the exclusive upper edge
#   role_of(): chief / relay / worker / other, with relay taking precedence
#     over a title that also matches *legN* (role-relay fixture)
#   role_of() derives a worker from worker-identity.sh (a worker named ...-chief-...
#     is a worker) and an untitled session is `unattributed`
#   subagent parent-role lookup via ${f%/subagents/*}.jsonl
#   worker-burn.sh failure -> FAILS + WARNING on stderr, run still exits 0
#   unreadable transcript subtree/file -> exit 1 + stderr, no partial TOTAL
#     (find errors must not be swallowed by `2>/dev/null | while`)
#   TOTAL cost-eq line: price-weighted sum across every row/session
#   TOTAL cost-eq line: mixed sub-1000 (exact) and >=1000 (worker-burn.sh
#     0.1k-rounded) per-session magnitudes
#
# Platform guard: POSIX bash 3.2+.
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
AGG_BURN="$HERE/agg-burn.sh"
fails=0

check() {
    name="$1"; actual="$2"; expected="$3"
    if [ "$actual" = "$expected" ]; then
        echo "ok - $name"
    else
        echo "FAIL - $name: expected [$expected] got [$actual]"
        fails=$((fails + 1))
    fi
}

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

session_count() {
    printf '%s\n' "$1" | awk -F'\t' -v role="$2" '$1==role && $2=="ALL" {print $3; found=1} END{if(!found) print 0}'
}

export SCORECARD_PROJECTS_DIR="$HERE/fixtures/agg-burn/roles"
"$AGG_BURN" >/dev/null 2>&1
check_exit "usage: missing --since exits 2" "$?" "2"

"$AGG_BURN" --since 2026-01-01T00:00:00Z --bogus foo >/dev/null 2>&1
check_exit "usage: unknown argument exits 2" "$?" "2"

export SCORECARD_PROJECTS_DIR="$HERE/fixtures/agg-burn/does-not-exist"
"$AGG_BURN" --since 2026-01-01T00:00:00Z >/dev/null 2>&1
check_exit "usage: missing SCORECARD_PROJECTS_DIR exits 2" "$?" "2"

export SCORECARD_PROJECTS_DIR="$HERE/fixtures/agg-burn/since-edge"
SINCE_OUT=$("$AGG_BURN" --since 2026-09-05T00:00:00Z 2>/dev/null)
check_exit "since-edge: exits 0" "$?" "0"
check "since-edge: only the session whose last activity is exactly at --since is included" \
    "$(session_count "$SINCE_OUT" worker)" "1"

export SCORECARD_PROJECTS_DIR="$HERE/fixtures/agg-burn/until-edge"
UNTIL_OUT=$("$AGG_BURN" --since 2026-01-01T00:00:00Z --until 2026-09-06T00:00:00Z 2>/dev/null)
check_exit "until-edge: exits 0" "$?" "0"
check "until-edge: a session whose first activity is exactly at --until is excluded" \
    "$(session_count "$UNTIL_OUT" worker)" "1"

export SCORECARD_PROJECTS_DIR="$HERE/fixtures/agg-burn/roles"
ROLES_OUT=$("$AGG_BURN" --since 2026-01-01T00:00:00Z 2>/dev/null)
check_exit "roles: exits 0" "$?" "0"
check "roles: a -chief- title is classified chief" \
    "$(session_count "$ROLES_OUT" chief)" "1"
check "roles: a title matching none of chief/relay/legN is classified other" \
    "$(session_count "$ROLES_OUT" other)" "1"
check "roles: a legN title (non-subagent) is classified worker" \
    "$(session_count "$ROLES_OUT" worker)" "1"
check "roles: a subagent transcript is tagged with its parent's worker role" \
    "$(session_count "$ROLES_OUT" 'subagent(worker)')" "1"

export SCORECARD_PROJECTS_DIR="$HERE/fixtures/role-relay"
RELAY_OUT=$("$AGG_BURN" --since 2026-01-01T00:00:00Z 2>/dev/null)
check_exit "role-relay: exits 0" "$?" "0"
check "role-relay: a legN+relay title is classified relay" \
    "$(session_count "$RELAY_OUT" relay)" "1"
check "role-relay: a legN+relay title is not also counted into worker" \
    "$(session_count "$RELAY_OUT" worker)" "0"

export SCORECARD_PROJECTS_DIR="$HERE/fixtures/agg-burn/malformed"
MALFORMED_ERR=$("$AGG_BURN" --since 2026-01-01T00:00:00Z 2>&1 >/dev/null)
MALFORMED_OUT=$("$AGG_BURN" --since 2026-01-01T00:00:00Z 2>/dev/null)
MALFORMED_EXIT=$?
check_contains "malformed: a worker-burn.sh failure prints a skip WARNING" \
    "$MALFORMED_ERR" "WARNING: 1 transcript(s) skipped due to worker-burn.sh failure"
check_exit "malformed: a skipped transcript still exits 0" "$MALFORMED_EXIT" "0"
check "malformed: TOTAL line is all-zero with no surviving rows" \
    "$(printf '%s\n' "$MALFORMED_OUT" | grep '^TOTAL cache-read=')" \
    "TOTAL cache-read=0.0k cache-create=0.0k input=0.0k output=0.0k cost-eq=0.0k"

export SCORECARD_PROJECTS_DIR="$HERE/fixtures/agg-burn/totals"
TOTALS_OUT=$("$AGG_BURN" --since 2026-01-01T00:00:00Z 2>/dev/null)
check_exit "totals: exits 0" "$?" "0"
check "totals: cross-session TOTAL cost-eq line" \
    "$(printf '%s\n' "$TOTALS_OUT" | grep '^TOTAL cache-read=')" \
    "TOTAL cache-read=9.0k cache-create=1.0k input=3.5k output=0.7k cost-eq=9.2k"

export SCORECARD_PROJECTS_DIR="$HERE/fixtures/agg-burn/totals-mixed"
MIXED_OUT=$("$AGG_BURN" --since 2026-01-01T00:00:00Z 2>/dev/null)
check_exit "totals-mixed: exits 0" "$?" "0"
check "totals-mixed: TOTAL line sums exact raw counts, not per-session rounded" \
    "$(printf '%s\n' "$MIXED_OUT" | grep '^TOTAL cache-read=')" \
    "TOTAL cache-read=5.8k cache-create=2.7k input=4.2k output=6.1k cost-eq=38.7k"

UNR_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/agg-burn-unreadable.XXXXXX") || { echo "FAIL - mktemp -d"; exit 1; }
trap 'chmod -R u+rwx "$UNR_ROOT" 2>/dev/null; rm -rf "$UNR_ROOT"' EXIT

unr_fixture() {
    rm -rf "${UNR_ROOT:?}"/* 2>/dev/null
    mkdir -p "$UNR_ROOT/readable" "$UNR_ROOT/other"
    cp "$HERE/fixtures/agg-burn/totals/session-a.jsonl" "$UNR_ROOT/readable/"
    cp "$HERE/fixtures/agg-burn/totals/session-b.jsonl" "$UNR_ROOT/other/"
}

unr_case() {
    label="$1"; lock="$2"; want_err="$3"
    unr_fixture
    export SCORECARD_PROJECTS_DIR="$UNR_ROOT"
    CONTROL_OUT=$("$AGG_BURN" --since 2026-01-01T00:00:00Z 2>/dev/null)
    check_exit "$label control: unlocked fixture exits 0" "$?" "0"
    check "$label control: both sessions counted" \
        "$(session_count "$CONTROL_OUT" TOTAL)" "2"
    chmod 000 "$lock"
    if [ -r "$lock" ]; then
        echo "SKIP - $label: chmod 000 does not bind this user (uid $(id -u)); precondition not met"
        chmod u+rwx "$lock"; return 0
    fi
    check_contains "$label precondition: readable sibling is still discovered" \
        "$(find "$UNR_ROOT" -name '*.jsonl' -type f 2>/dev/null)" "readable/session-a.jsonl"
    UNR_OUT=$("$AGG_BURN" --since 2026-01-01T00:00:00Z 2>"$UNR_ROOT/stderr"); UNR_EXIT=$?
    UNR_ERR=$(cat "$UNR_ROOT/stderr")
    chmod u+rwx "$lock"
    check_exit "$label: exits non-zero (1), not a successful-looking partial run" "$UNR_EXIT" "1"
    check_contains "$label: stderr names the unreadable path" "$UNR_ERR" "$want_err"
    check "$label: no TOTAL line on stdout (a partial total must not be consumable)" \
        "$(printf '%s\n' "$UNR_OUT" | grep -c '^TOTAL cache-read=')" "0"
}

unr_case "unreadable-subtree" "$UNR_ROOT/other" "other"
unr_case "unreadable-file" "$UNR_ROOT/other/session-b.jsonl" "session-b.jsonl"

WT_CFG="$HERE/fixtures/agg-burn/worktree-union/config"
WT_OUT=$(env -u SCORECARD_PROJECTS_DIR CLAUDE_CONFIG_DIR="$WT_CFG" "$AGG_BURN" --since 2026-01-01T00:00:00Z 2>/dev/null)
check_exit "worktree-union: exits 0" "$?" "0"
check "worktree-union: default scope counts the primary worker AND the worktree worker (decoy excluded)" \
    "$(session_count "$WT_OUT" worker)" "2"
check "worktree-union: coverage triple states the two roots and both sessions parsed" \
    "$(printf '%s\n' "$WT_OUT" | grep '^coverage:')" \
    "coverage: roots=2 discovered=2 parsed=2 skipped=0"

EXPLICIT_OUT=$(SCORECARD_PROJECTS_DIR="$WT_CFG/projects/-home-overlord-Documents-github-himmel" "$AGG_BURN" --since 2026-01-01T00:00:00Z 2>/dev/null)
check "worktree-union: an explicit SCORECARD_PROJECTS_DIR stays exactly that one root" \
    "$(printf '%s\n' "$EXPLICIT_OUT" | grep '^coverage:')" \
    "coverage: roots=1 discovered=1 parsed=1 skipped=0"

export SCORECARD_PROJECTS_DIR="$HERE/fixtures/agg-burn/since-edge"
SKIP_OUT=$("$AGG_BURN" --since 2026-09-05T00:00:00Z 2>/dev/null)
check_contains "coverage: an out-of-window transcript is counted as skipped with its reason" \
    "$(printf '%s\n' "$SKIP_OUT" | grep '^coverage:')" "out-of-window="

export SCORECARD_PROJECTS_DIR="$HERE/fixtures/role-console-slug"
RCS_OUT=$("$AGG_BURN" --since 2026-01-01T00:00:00Z 2>/dev/null)
check "role-chief-slug: the worker with 'console' in its slug is a worker row, not chief" \
    "$(session_count "$RCS_OUT" worker)" "1"
check "role-chief-slug: only the genuine chief is a chief row" \
    "$(session_count "$RCS_OUT" chief)" "1"
check "role-chief-slug: the untitled session is an unattributed row" \
    "$(session_count "$RCS_OUT" unattributed)" "1"
check "role-chief-slug: the titled non-participant is the only other row" \
    "$(session_count "$RCS_OUT" other)" "1"

echo "---"
if [ "$fails" -eq 0 ]; then
    echo "PASS - test-agg-burn.sh: 0 failures"
    exit 0
else
    echo "FAIL - test-agg-burn.sh: $fails failure(s)"
    exit 1
fi
