#!/usr/bin/env bash
# Tests: scripts/handover/chief-kit/tick.sh
# Promise: the chief tick prints one api-credit line per account, marks the one about to expire unspent, and says unknown (never nothing) when the credit cannot be read.
# Layer: tick behaviour suite. Platform guard: POSIX bash 3.2+.
# shellcheck disable=SC2016,SC2154  # fails/W/SUT/HERE/REPO come from the sourced tick-test-fixture.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
if ! { [ -r "$HERE/tick-test-fixture.sh" ] && . "$HERE/tick-test-fixture.sh"; } 2>/dev/null; then
    printf 'FAIL - %s (tick-test-fixture.sh missing, unreadable or failing to load)\n' "$(basename "$0")"
    exit 1
fi

mkdir -p "$REPO/scripts/lib"
cp "$HERE/../../lib/api-credit-state.mjs" "$HERE/../../lib/dir-lock.mjs" "$REPO/scripts/lib/"
now="$(date +%s)"
DAY=86400
export HIMMEL_API_CREDIT_CONFIG="$W/credit-config.json" HIMMEL_API_CREDIT_SNAPSHOT="$W/credit-snapshot.json"
acct() { printf '"%s":{"organization_id":"org-%s","cycle_id":"c","cap_usd":"200.00","reset_at":"2099-01-01T00:00:00Z"}' "$1" "$1"; }
reading() { printf '"%s":{"organization_id":"org-%s","cycle_id":"c","grant_usd":"200.00","remaining_usd":"%s","starts_at":%s,"expires_at":%s,"observed_at":%s}' "$1" "$1" "$2" "$((now - 21 * DAY))" "$((now + 9 * DAY))" "$now"; }
{ printf '{"version":1,"ledger_path":"%s/credit-ledger.json","accounts":{' "$W"; acct A; printf ','; acct C; printf '}}\n'; } > "$HIMMEL_API_CREDIT_CONFIG"
{ printf '{"version":1,"accounts":{'; reading A 0; printf ','; reading C 80.00; printf '}}\n'; } > "$HIMMEL_API_CREDIT_SNAPSHOT"

for mode in compact verbose; do
    if [ "$mode" = verbose ]; then out="$(bash "$SUT" --verbose 2>/dev/null)"; else out="$(bash "$SUT" 2>/dev/null)"; fi
    if printf '%s\n' "$out" | grep -Eq '^api-credit C: 80\.00 of 200\.00 usd left, expires [0-9-]+ \(9d\), burn 5\.71/d, projected unused 28\.[0-9]{2} BURN-BEFORE-EXPIRY$'; then pass "tick $mode: the account with 40 percent unspent is flagged"; else fail "tick $mode: no flagged C line in '$out'"; fi
    if printf '%s\n' "$out" | grep -Eq '^api-credit A: 0\.00 of 200\.00 .*projected unused 0\.00$'; then pass "tick $mode: the spent account has a line and no alert"; else fail "tick $mode: no clean A line in '$out'"; fi
done

printf 'not json\n' > "$HIMMEL_API_CREDIT_SNAPSHOT"
out="$(bash "$SUT" 2>/dev/null)"
case "$out" in *'api-credit: unknown (unreadable-state)'*) pass 'tick: an unreadable credit file says unknown' ;; *) fail "tick: no unknown line in '$out'" ;; esac

[ "$fails" -eq 0 ] || { printf '%s failed\n' "$fails"; exit 1; }
printf 'all tick credit rows passed\n'
