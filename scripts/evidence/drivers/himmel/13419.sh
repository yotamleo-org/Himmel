#!/usr/bin/env bash
# evidence: a credit refresh that meets a held snapshot lock keeps the old snapshot and leaves the ledger free, and writes once the lock is gone.
# verify: fix
# mutate: scripts/lib/api-credit-state.mjs::takeLock(guard, env
# not-shown: macOS, and the race of a refresh with a pin write (rows S1 lock A to D of the suite); see https://github.com/yotamleo-org/Himmel/tree/main/scripts/lib
set -u

lib=scripts/lib
WRITER="grant-snapshot.mjs"
API=HIMMEL_API
CREDIT="$lib"/api-credit-state.mjs
PIN="$lib"/api-affinity.mjs

w="$(mktemp -d "${TMPDIR:?}/ev-13419.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export "${API}_CREDIT_CONFIG"="$w/config.json" "${API}_CREDIT_SNAPSHOT"="$w/snapshot.json" "${API}_ACCOUNT"=A
bad=""

now="$(date +%s)"
printf '{"version":1,"enforce_budget":true,"ledger_path":"%s","accounts":{"A":{"organization_id":"org-A","cycle_id":"cycle","cap_usd":"1.00","reset_at":"2099-01-01T00:00:00Z"}}}\n' \
    "$w/ledger.json" > "$w/config.json"
printf '{"version":1,"accounts":{"A":{"organization_id":"org-A","cycle_id":"cycle","grant_usd":"2.00","remaining_usd":"2.00","reconciled_spent_usd":"0","starts_at":%s,"expires_at":%s,"observed_at":%s,"source":"operator-console-snapshot","exclusive_org":true,"discrepancy":false}}}\n' \
    "$((now - 1000))" "$((now + 7200))" "$now" > "$w/snapshot.json"

check() {
    echo "   $1: got [$2], want [$3]"
    [ "$2" = "$3" ] || bad="$bad $1"
}
refresh() { env "${API}_LOCK_WAIT_MS=$1" node "scripts/api-lane/$WRITER" A 1.50 2>/dev/null; }
field() { node -e 'const r=JSON.parse(require("fs").readFileSync(0,"utf8"));console.log([r.verdict,r.reason].filter(Boolean).join(" "))'; }
left() { node -e 'console.log(JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")).accounts.A.remaining_usd)' "$w/snapshot.json"; }
pin() { node "$PIN" set --kind code --model "$model" --account A --ttl 300 2>&1; }
there() { if [ -e "$1" ]; then echo yes; else echo no; fi; }

model="$(node -p "require('./$lib/supported-models.cjs').list({ current: true }).ids[0]")"

echo "1. another writer holds the snapshot's lock; a refresh waits up to 3 s"
mkdir "$w/snapshot.json.lock" # prim-ok: the driver plays the other writer that holds this lock
refresh 3000 > "$w/busy.json" &
sleep 1
check status-meanwhile "$(env "${API}_LOCK_WAIT_MS=200" node "$CREDIT" status 2>/dev/null | field)" PROCEED
wait
check busy-answer "$(field < "$w/busy.json")" "BANK-UNKNOWN snapshot-locked-or-unwritable"
check old-snapshot "$(left)" 2.00
check foreign-lock-stays "$(there "$w/snapshot.json.lock")" yes

echo "2. the lock is gone; the next refresh writes"
[ ! -d "$w/snapshot.json.lock" ] || rmdir "$w/snapshot.json.lock"
check free-answer "$(refresh 5000 | field)" PROCEED
check new-snapshot "$(left)" 1.500000
check no-lock-left "$(there "$w/snapshot.json.lock")$(there "$w/ledger.json.lock")" nono

echo "3. the pin store takes the same kind of lock: held, nothing is written; free, the pin is there"
mkdir "$w/affinity.json.lock" # prim-ok: the driver plays the other writer that holds this lock
check pin-says-held "$(pin | grep -c "no pin written: the lock .* is held")" 1
check no-pin "$(there "$w/affinity.json")" no
rmdir "$w/affinity.json.lock"
check free-pin-quiet "$(pin | grep -c .)" 0
check pin-written "$(there "$w/affinity.json")$(there "$w/affinity.json.lock")" yesno

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
