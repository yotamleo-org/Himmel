#!/usr/bin/env bash
# Smoke test for scripts/hooks/refresh-where-are-we-on-end.sh.
#
# Usage: bash scripts/hooks/test-refresh-where-are-we-on-end.sh
# Hermetic: HIMMEL_REPO points at a throwaway root carrying only a COPY of
# scripts/where-are-we and deliberately NO .env (see HERMETIC_ROOT below).
# resolve-node.sh is sourced relative to the HOOK's own path,
# not $HIMMEL_REPO, so it needs nothing from this root at all; the copy
# exists only so a case that ever invokes the real collect.mjs (none
# currently do — every ON case here stubs HIMMEL_WHERE_ARE_WE_COLLECT_CMD)
# would still resolve it. The STATE DIR is a temp override and the refresh is
# a STUB — no real jira/gh/git network, no writes to the repo's own
# .where-are-we, and no leak of the operator's real .env into a gate case.
#
# Exit: 0 = all cases pass, 1 = at least one failed.
set -uo pipefail

HOOK_DIR="$(cd "$(dirname "$0")" && pwd)"
HOOK="$HOOK_DIR/refresh-where-are-we-on-end.sh"
REPO_ROOT="$(cd "$HOOK_DIR/../.." && pwd)"
[ -x "$HOOK" ] || chmod +x "$HOOK" 2>/dev/null || true
. "$HOOK_DIR/../lib/timeout-bin.sh"

FAILED=0
PASSED=0
pass() { echo "PASS $1"; PASSED=$((PASSED + 1)); }
fail() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export HIMMEL_STOP_QUEUE_DIR="$TMP/stop-queue"

HERMETIC_ROOT="$TMP/hermetic-repo"
mkdir -p "$HERMETIC_ROOT/scripts"
cp -a "$REPO_ROOT/scripts/where-are-we" "$HERMETIC_ROOT/scripts/where-are-we"
[ -e "$HERMETIC_ROOT/.env" ] && { echo "FATAL: hermetic root unexpectedly has a .env" >&2; exit 1; }

state1="$TMP/s1"; mkdir -p "$state1"
sentinel1="$TMP/sentinel1"
HIMMEL_REPO="$HERMETIC_ROOT" WHERE_ARE_WE_STATE_DIR="$state1" \
    HIMMEL_WHERE_ARE_WE="" \
    HIMMEL_WHERE_ARE_WE_COLLECT_CMD="touch '$sentinel1'" \
    bash "$HOOK" </dev/null >/dev/null 2>&1; rc1=$?
sleep 0.5
if [ "$rc1" = 0 ] && [ ! -e "$sentinel1" ]; then
    pass "OFF -> no refresh, exit 0"
else
    sv=no; [ -e "$sentinel1" ] && sv=yes
    fail "OFF -> expected no refresh+0, got rc=$rc1 sentinel=$sv"
fi

state2="$TMP/s2"; mkdir -p "$state2"
sentinel2="$TMP/sentinel2"
HIMMEL_REPO="$HERMETIC_ROOT" WHERE_ARE_WE_STATE_DIR="$state2" \
    HIMMEL_WHERE_ARE_WE=1 \
    HIMMEL_WHERE_ARE_WE_COLLECT_CMD="touch '$sentinel2' '$state2/.refreshed-at'" \
    bash "$HOOK" </dev/null >/dev/null 2>&1; rc2=$?
i=0; while { [ ! -e "$sentinel2" ] || [ ! -e "$state2/.refreshed-at" ]; } && [ "$i" -lt 30 ]; do sleep 0.1; i=$((i + 1)); done
if [ "$rc2" = 0 ] && [ -e "$sentinel2" ] && [ -e "$state2/.refreshed-at" ]; then
    pass "ON -> detached refresh ran + marker stamped, exit 0"
else
    sv=no; [ -e "$sentinel2" ] && sv=yes
    mv=no; [ -e "$state2/.refreshed-at" ] && mv=yes
    fail "ON -> expected detached refresh + marker, rc=$rc2 sentinel=$sv marker=$mv"
fi

state2b="$TMP/s2b"; mkdir -p "$state2b"
sentinel2b="$TMP/sentinel2b"
HIMMEL_REPO="$HERMETIC_ROOT" WHERE_ARE_WE_STATE_DIR="$state2b" \
    HIMMEL_WHERE_ARE_WE=false \
    HIMMEL_WHERE_ARE_WE_COLLECT_CMD="touch '$sentinel2b'" \
    bash "$HOOK" </dev/null >/dev/null 2>&1; rc2b=$?
sleep 0.5
if [ "$rc2b" = 0 ] && [ ! -e "$sentinel2b" ]; then
    pass "OFF via 'false' grammar -> no refresh, exit 0"
else
    fail "OFF via 'false' -> expected no refresh+0, got rc=$rc2b"
fi

state3="$TMP/s3"; mkdir -p "$state3"
HIMMEL_REPO="$HERMETIC_ROOT" WHERE_ARE_WE_STATE_DIR="$state3" \
    HIMMEL_WHERE_ARE_WE=1 \
    HIMMEL_WHERE_ARE_WE_COLLECT_CMD="exit 1" \
    bash "$HOOK" </dev/null >/dev/null 2>&1; rc3=$?
sleep 0.5
if [ "$rc3" = 0 ] && [ ! -e "$state3/.refreshed-at" ]; then
    pass "failed refresh -> marker NOT stamped (stays stale), exit 0"
else
    mv=no; [ -e "$state3/.refreshed-at" ] && mv=yes
    fail "failed refresh -> expected no marker, rc=$rc3 marker=$mv"
fi

state3b="$TMP/s3b"; mkdir -p "$state3b"
HIMMEL_REPO="$HERMETIC_ROOT" WHERE_ARE_WE_STATE_DIR="$state3b" \
    HIMMEL_WHERE_ARE_WE=1 \
    HIMMEL_WHERE_ARE_WE_COLLECT_CMD="touch '$state3b/evidence'; exit 7" \
    bash "$HOOK" __himmel_detached </dev/null >/dev/null 2>&1; rc3b=$?
if [ "$rc3b" = 7 ] && [ -e "$state3b/evidence" ] && [ ! -e "$state3b/.refreshed-at" ]; then
    pass "queued child propagates collector rc after evidence without certifying success"
else
    fail "queued child masked collector rc=$rc3b or lost evidence"
fi

state4="$TMP/s4"; mkdir -p "$state4"
HIMMEL_REPO="$TMP/nonexistent-repo" WHERE_ARE_WE_STATE_DIR="$state4" \
    HIMMEL_WHERE_ARE_WE=1 bash "$HOOK" </dev/null >/dev/null 2>&1; rc4=$?
if [ "$rc4" = 0 ]; then
    pass "broken root -> fail-open exit 0"
else
    fail "broken root -> expected exit 0, got rc=$rc4"
fi

run_with_stamp() {
    HIMMEL_REPO="$HERMETIC_ROOT" WHERE_ARE_WE_STATE_DIR="$1" \
        HIMMEL_WHERE_ARE_WE=1 \
        HIMMEL_WHERE_ARE_WE_COLLECT_CMD="touch '$1/ran'" \
        bash "$HOOK" __himmel_detached </dev/null >/dev/null 2>&1
}

state6="$TMP/s6"; mkdir -p "$state6"; touch "$state6/.refresh-started-at"
run_with_stamp "$state6"; rc6=$?
if [ "$rc6" = 0 ] && [ ! -e "$state6/ran" ]; then
    pass "collection started just now -> none started, exit 0"
else
    fail "recent stamp -> expected no collection, rc=$rc6"
fi

state7="$TMP/s7"; mkdir -p "$state7"; touch -t 202001010000 "$state7/.refresh-started-at"
run_with_stamp "$state7"; rc7=$?
if [ "$rc7" = 0 ] && [ -e "$state7/ran" ] \
    && [ -n "$(find "$state7/.refresh-started-at" -mmin -5)" ]; then
    pass "old stamp -> collection starts and renews the stamp"
else
    fail "old stamp -> expected collection + renewed stamp, rc=$rc7"
fi

state8="$TMP/s8"; mkdir -p "$state8"
run_with_stamp "$state8"; rm -f "$state8/ran"; run_with_stamp "$state8"; rc8=$?
if [ "$rc8" = 0 ] && [ -e "$state8/.refresh-started-at" ] && [ ! -e "$state8/ran" ]; then
    pass "second session end right after the first starts nothing"
else
    fail "second run -> expected no collection, rc=$rc8"
fi

if [ -n "$_TIMEOUT_BIN" ]; then
    state5="$TMP/s5"; mkdir -p "$state5"
    sentinel5="$TMP/sentinel5"
    _t0=$(date +%s)
    "$_TIMEOUT_BIN" 20 env HIMMEL_REPO="$HERMETIC_ROOT" WHERE_ARE_WE_STATE_DIR="$state5" \
        HIMMEL_WHERE_ARE_WE=1 \
        HIMMEL_WHERE_ARE_WE_TEST_DELAY=12 \
        HIMMEL_WHERE_ARE_WE_COLLECT_CMD="touch '$sentinel5' '$state5/.refreshed-at'" \
        bash "$HOOK" </dev/null >/dev/null 2>&1; rc5=$?
    _elapsed=$(( $(date +%s) - _t0 ))
    i=0; while { [ ! -e "$sentinel5" ] || [ ! -e "$state5/.refreshed-at" ]; } && [ "$i" -lt 250 ]; do sleep 0.1; i=$((i + 1)); done
    if [ "$rc5" = 0 ] && [ "$_elapsed" -lt 10 ] && [ -e "$sentinel5" ] && [ -e "$state5/.refreshed-at" ]; then
        pass "slow PREAMBLE -> parent returns fast AND child completes async"
    else
        sv=no; [ -e "$sentinel5" ] && sv=yes
        mv=no; [ -e "$state5/.refreshed-at" ] && mv=yes
        fail "slow preamble -> rc=$rc5 elapsed=${_elapsed}s sentinel=$sv marker=$mv"
    fi
else
    echo "SKIP slow-preamble-fast-return (no GNU coreutils timeout on this runner)"
fi

echo "---"
echo "PASSED=$PASSED FAILED=$FAILED"
[ "$FAILED" = 0 ]
