#!/usr/bin/env bash
# evidence: an idle Claude account with a live weekly window reads funded, and a swapped account's cache is refreshed by force.
# verify: fix
# mutate: scripts/lanes/bank-status-core.mjs:84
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
account="$(env HOME="$tmp/login" bash -c ". '$repo/scripts/lib/usage-cache-identity.sh'; current_account_hash")"
[ -n "$account" ] || fail "no account identity"
now="$(date +%s)"
idle="{\"five_hour\":{},\"seven_day\":{\"utilization\":0,\"resets_at\":$((now + 86400))},\"primaries_refreshed_at\":$now,\"account\":\"$account\"}"

echo "1. usage status on an idle account"
printf '%s' "$idle" > "$tmp/cache.json"
out="$(env -u CLAUDE_CONFIG_DIR -u CLAUDE_ACCOUNT_CONFIG HOME="$tmp/login" CLAUDE_USAGE_CACHE="$tmp/cache.json" CODEX_USAGE_CACHE="$tmp/none.json" bun scripts/lanes/usage-status.ts 2>/dev/null </dev/null)"
line="$(printf '%s\n' "$out" | grep -E '^sonnet ')"
echo "   $(printf '%s\n' "$line" | cut -d' ' -f1,2)"

echo "2. refresh after an account swap"
printf '%s' '{"seven_day":{"utilization":0},"account":"deadbeefdeadbeef"}' > "$tmp/swap.json"
cat > "$tmp/producer.sh" <<'EOF'
cat >/dev/null
printf '%s' "${USAGE_FORCE_REFRESH:-}" > "$SEEN"
EOF
printf '%s\n' '#!/usr/bin/env bash' 'true' > "$tmp/ps.sh"
chmod +x "$tmp/ps.sh"
env -u CLAUDE_CONFIG_DIR -u CLAUDE_ACCOUNT_CONFIG -u USAGE_FORCE_REFRESH HOME="$tmp/login" SEEN="$tmp/seen" \
  CADENCE_USAGE_CACHE="$tmp/swap.json" CADENCE_USAGE_PRODUCER="$tmp/producer.sh" CADENCE_USAGE_LEDGER="$tmp/ledger.jsonl" \
  CADENCE_USAGE_LANE=native HIMMEL_FLEET_SLOTS="$tmp/slots" FLEET_PS_CMD="$tmp/ps.sh" CADENCE_USAGE_STATUS_CMD="$tmp/ps.sh" \
  bash scripts/lib/usage-preflight.sh >/dev/null 2>&1 </dev/null
seen="$(cat "$tmp/seen" 2>/dev/null)"
echo "   forced: ${seen:-no}"

case "$line" in 'sonnet funded '*) ;; *) fail "the idle account is not funded" ;; esac
[ "$seen" = 1 ] || fail "the refresh was not forced"
echo "EVIDENCE-CLAIM holds"
