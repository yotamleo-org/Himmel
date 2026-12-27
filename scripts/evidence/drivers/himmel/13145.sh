#!/usr/bin/env bash
# evidence: an auto pick keeps a preferred account while it is usable and moves when it is not; a pin is written with no store and no lock and is not returned past its hold.
# verify: feature
# mutate: scripts/lib/api-credit-state.mjs::if (usable) r = pref;
# not-shown: macOS, and the launcher that calls these (slice 3) (https://docs.claude.com/en/api/rate-limits)
set -u

lib=scripts/lib
CREDIT="$lib"/api-credit-state.mjs
PINS="api-affinity.mjs"
API=HIMMEL_API

w="$(mktemp -d "${TMPDIR:?}/ev-13145.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export "${API}_CREDIT_CONFIG"="$w/config.json" "${API}_CREDIT_SNAPSHOT"="$w/snapshot.json"
clock() { export "${API}_AFFINITY_NOW"="$1"; }
clock 1797990000
bad=""

now="$(date +%s)"
account() { printf '"%s":{"organization_id":"org-%s","cycle_id":"cycle","cap_usd":"1.00","reset_at":"2099-01-01T00:00:00Z"}' "$1" "$1"; }
grant() {
    printf '"%s":{"organization_id":"org-%s","cycle_id":"cycle","grant_usd":"2.00","remaining_usd":"2.00","reconciled_spent_usd":"0","starts_at":%s,"expires_at":%s,"observed_at":%s,"source":"operator-console-snapshot","exclusive_org":true,"discrepancy":false}' \
        "$1" "$1" "$((now - 1000))" "$2" "$now"
}
printf '{"version":1,"enforce_budget":true,"ledger_path":"%s","accounts":{%s,%s}}\n' "$w/ledger.json" "$(account A)" "$(account B)" > "$w/config.json"
printf '{"version":1,"accounts":{%s,%s}}\n' "$(grant A "$((now + 7200))")" "$(grant B "$((now + 3600))")" > "$w/snapshot.json"

check() {
    echo "   $1: got [$2], want [$3]"
    [ "$2" = "$3" ] || bad="$bad $1"
}
pick() {
    node "$CREDIT" pick --usd 0.01 "$@" 2>&1 \
        | node -e 'let s="";process.stdin.on("data",(c)=>{s+=c}).on("end",()=>{const r=JSON.parse(s);console.log([r.account,r.affinity,r.reason].filter(Boolean).join(" "))})'
}
pin() { node "$lib/$PINS" "$@" --kind judge --model claude-opus-5-6 2>/dev/null; }

echo "1. a first pin, with no store and no lock"
pin set --account A --ttl 3600
check first-pin "$(pin get)" A
echo "2. the preferred account is kept although the other grant ends first"
check ordinary-pick "$(pick)" B
check kept-pick "$(pick --prefer A)" "A kept"
echo "3. the preferred account is marked exhausted"
HIMMEL_API_ACCOUNT=A node "$CREDIT" exhausted > /dev/null
check moved-on-exhaustion "$(pick --prefer A)" "B moved"
echo "4. a pin kept alive by traffic ends at its one-hour hold"
clock 1797993500
pin set --account A --ttl 3600 --kept
clock 1797993600
check pin-inside-hold "$(pin get)" A
clock 1797993601
expired="$(pin get)" || bad="$bad pin-get-failed"
check pin-past-hold "$expired" ""

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
