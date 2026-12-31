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
acct() { printf '"%s":{"organization_id":"org-%s","cycle_id":"c","cap_usd":"50.00","reset_at":"2099-01-01T00:00:00Z"}' "$1" "$1"; }
reading() { printf '"%s":{"organization_id":"org-%s","cycle_id":"c","grant_usd":"50.00","remaining_usd":"%s","starts_at":%s,"expires_at":%s,"observed_at":%s}' "$1" "$1" "$2" "$((now - 21 * DAY))" "$((now + 9 * DAY))" "$now"; }
{ printf '{"version":1,"ledger_path":"%s/credit-ledger.json","accounts":{' "$W"; acct A; printf ','; acct B; printf '}}\n'; } > "$HIMMEL_API_CREDIT_CONFIG"
{ printf '{"version":1,"accounts":{'; reading A 0; printf ','; reading B 20.00; printf '}}\n'; } > "$HIMMEL_API_CREDIT_SNAPSHOT"

mkdir -p "$REPO/scripts/luna"
cp "$HERE/../../luna/cadence-alert.sh" "$REPO/scripts/luna/"
printf '#!/usr/bin/env bash\nprintf "%%s|%%s\\n" "$HIMMEL_ALERT_KIND" "$1" >>"%s/sent"\n' "$W" >"$W/send"
chmod +x "$W/send"
export CADENCE_ALERT_SEND_CMD="$W/send" CADENCE_ALERT_DEDUPE_DIR="$W/alert-sent" CADENCE_ALERT_SEND_FAILED_MARK="$W/send-failed"

for mode in compact verbose; do
    if [ "$mode" = verbose ]; then out="$(bash "$SUT" --verbose 2>/dev/null)"; else out="$(bash "$SUT" 2>/dev/null)"; fi
    if grep -Eq '^api-credit B: 20\.00 of 50\.00 usd left, expires [0-9-]+ \(9d\), burn 1\.42/d, projected unused 7\.[0-9]{2} BURN-BEFORE-EXPIRY$' <<<"$out"; then pass "tick $mode: the account with 40 percent unspent is flagged"; else fail "tick $mode: no flagged B line in '$out'"; fi
    if grep -Eq '^api-credit A: 0\.00 of 50\.00 .*projected unused 0\.00$' <<<"$out"; then pass "tick $mode: the spent account has a line and no alert"; else fail "tick $mode: no clean A line in '$out'"; fi
done

sent="$(cat "$W/sent" 2>/dev/null)"
if grep -Eq '^cadence:api-credit\|api-credit: prepaid API credit lapses unused on [0-9]{4}-[0-9]{2}-[0-9]{2}\.' <<<"$sent" && [ "$(grep -c . <<<"$sent")" = 1 ]; then pass 'tick: two ticks send one alert'; else fail "tick: not exactly one alert in '$sent'"; fi
if grep -Eq 'usd|\$|20\.00|50\.00|account [AB]' <<<"$sent"; then fail "tick: the alert names an amount or an account: '$sent'"; else pass 'tick: the alert names no amount and no account'; fi

printf 'not json\n' > "$HIMMEL_API_CREDIT_SNAPSHOT"
out="$(bash "$SUT" 2>/dev/null)"
case "$out" in *'api-credit: unknown (unreadable-state)'*) pass 'tick: an unreadable credit file says unknown' ;; *) fail "tick: no unknown line in '$out'" ;; esac

[ "$fails" -eq 0 ] || { printf '%s failed\n' "$fails"; exit 1; }
printf 'all tick credit rows passed\n'
