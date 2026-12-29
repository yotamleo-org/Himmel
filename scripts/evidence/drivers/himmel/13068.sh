#!/usr/bin/env bash
# evidence: an idle Claude account with a live weekly window reads funded, and a swapped account's cache is refreshed by force.
# verify: fix
# mutate: scripts/lanes/bank-status-core.mjs::readings.unshift({ window: '5h', usedPct: 0 });
set -u
# not-shown: the account's real rate_limits windows (https://code.claude.com/docs/en/statusline), and the refusal cases the affected suites cover

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

ROOT="${EVIDENCE_REPO:-$PWD}"
cd "$ROOT" || fail "no checkout"
repo="$PWD"

[ -n "${TMPDIR:-}" ] || fail "no TMPDIR"
tmp="$(mktemp -d "$TMPDIR/ev-usage.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'find "$tmp" -delete 2>/dev/null' EXIT
mkdir -p "$tmp/login"
printf '%s' '{"oauthAccount":{"accountUuid":"uuid-evidence"}}' > "$tmp/login/.claude.json"
account="$(env -u CLAUDE_ACCOUNT_CONFIG HOME="$tmp/login" bash -c ". '$repo/scripts/lib/usage-cache-identity.sh'; current_account_hash")"
[ -n "$account" ] || fail "no account identity"
now="$(date +%s)"
idle="{\"five_hour\":{},\"seven_day\":{\"utilization\":0,\"resets_at\":$((now + 86400))},\"primaries_refreshed_at\":$now,\"account\":\"$account\"}"

echo "1. lane guard on an idle account"
printf '%s' "$idle" > "$tmp/cache.json"
cat > "$tmp/guard.mjs" <<'EOF'
import { readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';
const [core, cache, login] = process.argv.slice(2);
const { claudeCacheReadings, guardState } = await import(pathToFileURL(core).href);
const { readings } = claudeCacheReadings(JSON.parse(readFileSync(cache, 'utf8')), Date.now(), { HOME: login });
console.log(guardState({ kind: 'measured', readings }, { ok: true, path: { windows: ['5h', 'weekly'] } }, 90));
EOF
state="$(node "$tmp/guard.mjs" "$repo/scripts/lanes/bank-status-core.mjs" "$tmp/cache.json" "$tmp/login" 2>/dev/null </dev/null)"
echo "   lane: $state"

echo "2. refresh after an account swap"
printf '%s' '{"seven_day":{"utilization":0},"account":"deadbeefdeadbeef"}' > "$tmp/swap.json"
cat > "$tmp/producer.sh" <<'EOF'
printf '%s' "${USAGE_FORCE_REFRESH:-}" > "$SEEN"
exec bash "$REAL_PRODUCER"
EOF
printf '%s\n' '#!/usr/bin/env bash' 'echo "{\"five_hour\":{},\"seven_day\":{\"utilization\":3}}"' > "$tmp/fetch.sh"
printf '%s\n' '#!/usr/bin/env bash' 'true' > "$tmp/ps.sh"
chmod +x "$tmp/ps.sh" "$tmp/fetch.sh"
env -u CLAUDE_CONFIG_DIR -u CLAUDE_ACCOUNT_CONFIG -u USAGE_FORCE_REFRESH -u CADENCE_USAGE_SKIP_REFRESH HOME="$tmp/login" SEEN="$tmp/seen" \
  REAL_PRODUCER="$repo/scripts/statusline/usage-cache-producer.sh" USAGE_OAUTH_CMD="$tmp/fetch.sh" HUD_USAGE_SNAPSHOT="$tmp/hud.json" \
  CADENCE_USAGE_CACHE="$tmp/swap.json" CADENCE_USAGE_PRODUCER="$tmp/producer.sh" CADENCE_USAGE_LEDGER="$tmp/ledger.jsonl" \
  CADENCE_USAGE_LANE=native HIMMEL_FLEET_SLOTS="$tmp/slots" FLEET_PS_CMD="$tmp/ps.sh" CADENCE_USAGE_STATUS_CMD="$tmp/ps.sh" \
  bash scripts/lib/usage-preflight.sh >/dev/null 2>&1 </dev/null
seen="$(cat "$tmp/seen" 2>/dev/null)"
echo "   forced: ${seen:-no}"
restamped=no
jq -e --arg a "$account" '.account == $a and .seven_day.utilization == 3' "$tmp/swap.json" >/dev/null 2>&1 && restamped=yes
echo "   cache restamped: $restamped"

[ "$state" = funded ] || fail "the idle account is not funded"
[ "$seen" = 1 ] || fail "the refresh was not forced"
[ "$restamped" = yes ] || fail "the cache was not rewritten with the new account's usage"
echo "EVIDENCE-CLAIM holds"
