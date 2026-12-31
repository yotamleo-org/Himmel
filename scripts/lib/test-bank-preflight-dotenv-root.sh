#!/usr/bin/env bash
# test-bank-preflight-dotenv-root.sh — RED-first regression: the
# fleet cap must come from bank-preflight's OWN checkout's .env, never from
# whatever git repo the caller's CWD happens to be inside.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
PASS=0; FAIL=0
W="$(mktemp -d -t bank-preflight-dotenv-root.XXXXXX)" || { echo "FAIL - could not create scratch dir via mktemp" >&2; exit 1; }
if [ -z "$W" ] || [ ! -d "$W" ]; then echo "FAIL - mktemp returned an empty/invalid scratch dir" >&2; exit 1; fi
trap 'rm -rf "$W"' EXIT

check() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); echo "ok - $1";
  else FAIL=$((FAIL+1)); echo "FAIL - $1: expected '$2' got '$3'"; fi; }

own="$W/own-checkout"
mkdir -p "$own/scripts/lib"
cp "$REPO/scripts/lib/usage-preflight.sh" "$own/scripts/lib/usage-preflight.sh"
cp "$REPO/scripts/lib/load-dotenv.sh" "$own/scripts/lib/load-dotenv.sh"
cp "$REPO/scripts/lib/chokepoint-seam-guard.sh" "$own/scripts/lib/chokepoint-seam-guard.sh"
printf 'HIMMEL_FLEET_CAP=15\n' > "$own/.env"
SUT="$own/scripts/lib/usage-preflight.sh"

foreign="$W/foreign-repo"
mkdir -p "$foreign/nested/bucket"
( cd "$foreign" && git init -q )

p0="$W/ps0"; mkdir -p "$p0/proc"
printf '%s\n' '#!/usr/bin/env bash' "echo called >> '$W/ps-called'" > "$p0/ps"; chmod +x "$p0/ps"
NOW="$(date +%s)"
printf '{"five_hour":{"utilization":10},"seven_day":{"utilization":20},"primaries_refreshed_at":%s}' "$NOW" > "$W/c.json"

mkdir -p "$W/home/.himmel" "$W/himmel-config"

out="$W/out"; err="$W/err.log"
( cd "$foreign/nested/bucket" && env HOME="$W/home" HIMMEL_CONFIG_DIR="$W/himmel-config" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_FLEET_CAP= FLEET_PS_CMD="$p0/ps" FLEET_PROC="$p0/proc" \
    HIMMEL_FLEET_SLOTS="$W/slots" CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_SKIP_REFRESH=1 \
    CADENCE_USAGE_LEDGER="$W/ledger.jsonl" bash "$SUT" </dev/null > "$out" 2>"$err" )

fleet_line="$(grep -o 'FLEET .*total=[0-9]*/[0-9]*' "$err" || true)"
cap="${fleet_line##*/}"
check "cap resolves from the SUT's own checkout's .env (15), not the foreign CWD repo's default (4) -- fleet line: $fleet_line" "15" "$cap"

check "the stub ps is the process census the SUT ran, not the station's real ps" "yes" "$([ -s "$W/ps-called" ] && echo yes || echo no)"

echo "=== $PASS passed, $FAIL failed ==="
[ "$FAIL" -eq 0 ]
