#!/usr/bin/env bash
# evidence: When the usage probe reports no rate limits, the bank preflight uses the limits T3 Code last read for the same login: a fresh reading under the cap proceeds, an exhausted one is still refused, and an old one or one entry re-dated by a streamed tick stays BANK-STALE. With no T3 Code reading the cache stays byte-identical and the WARN names the probe's reason.
# verify: fix
# mutate: scripts/statusline/usage-cache-producer.sh::t3=$(t3_majority_reading)
# not-shown: a live T3 station, which needs a signed-in Claude account and a T3 Code client in the foreground, since T3 Code only refreshes its limits while one is (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/statusline/usage-cache-producer.sh ] || fail "no producer at this ref"

w="$(mktemp -d "${TMPDIR:?}/ev-13097.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
stub="$(mktemp -d "$PWD/ev-13097-stub.XXXXXX")" || { echo "setup: no stub directory"; exit 2; } # prim-ok: the macOS sandbox runs files from the checkout only
trap 'rm -rf "$w" "$stub"' EXIT
export HOME="$w/home"
mkdir -p "$HOME/.t3/caches"
unset CLAUDE_ACCOUNT_CONFIG CLAUDE_CONFIG_DIR USAGE_OAUTH_CMD

cat > "$stub/null-claude.js" <<'EOF'
#!/usr/bin/env node
const { createInterface } = require("node:readline");
const reply = (id, response) => process.stdout.write(JSON.stringify({ type: "control_response", response: { subtype: "success", request_id: id, response } }) + "\n");
createInterface({ input: process.stdin }).on("line", (line) => {
  const m = JSON.parse(line);
  if (m.request.subtype === "initialize") return reply(m.request_id, { commands: [], account: {} });
  if (m.request.subtype === "get_usage") reply(m.request_id, { rate_limits_available: true, rate_limits: null });
});
EOF
chmod +x "$stub/null-claude.js"

export CLAUDE_USAGE_CACHE="$w/cache.json" HUD_USAGE_SNAPSHOT="$w/hud.json"
export CLAUDE_USAGE_PROBE_BIN="$stub/null-claude.js" "CLAUDE_USAGE_PROBE_""TIMEOUT_MS=4000"
marker="${CLAUDE_USAGE_CACHE}.probe-failed"
reason='claude-usage-probe: CLI has no rate limits to report right now'

printf '%s' '{"oauthAccount":{"accountUuid":"uuid-13097","emailAddress":"a@example.invalid","organizationUuid":"org-1"}}' > "$HOME/.claude.json"
# shellcheck source=scripts/lib/usage-cache-identity.sh
account="$(. scripts/lib/usage-cache-identity.sh && current_account_hash)"
now="$(date +%s)"

stale_cache() {
    rm -f "$marker"
    printf '{"account":"%s","five_hour":{"utilization":25},"seven_day":{"utilization":25},"extra_usage":{},"primaries_refreshed_at":%s}' \
        "$account" "$((now - 7200))" > "$CLAUDE_USAGE_CACHE"
}
t3_entry() {
    printf '{"driver":"claudeAgent","enabled":true,"auth":{"status":"authenticated","email":"a@example.invalid","workspaceId":"org-1"},"usageLimits":{"checkedAt":"%s","windows":[{"id":"five_hour","label":"Session","usedPercent":%s},{"id":"seven_day","label":"Weekly","usedPercent":%s}]}}' \
        "$(jq -rn --argjson t "$((now - $2))" '$t | todateiso8601')" "$3" "$4" > "$HOME/.t3/caches/claudeAgent$1.json"
}
expect_verdict() {
    local got
    stale_cache
    got="$(CADENCE_USAGE_CACHE="$CLAUDE_USAGE_CACHE" CADENCE_USAGE_LEDGER="$w/ledger.jsonl" CADENCE_USAGE_WORKER=ev CADENCE_USAGE_LANE=native \
        CADENCE_USAGE_STATUS_CMD=true FLEET_PS_CMD=true HIMMEL_FLEET_SLOTS="$w/slots" HIMMEL_POLICY_FOLLOWS_HOME=1 \
        bash scripts/lib/usage-preflight.sh </dev/null 2> "$w/err")"
    echo "$2: $got"
    [ "$got" = "$1" ] || { cat "$w/err"; fail "$2 gave $got, not $1"; }
}

echo "1. no T3 Code reading: the reason is named and the cache is untouched"
stale_cache
before="$(cat "$CLAUDE_USAGE_CACHE")"
printf '{}' | bash scripts/statusline/usage-cache-producer.sh 2> "$w/err"
cat "$w/err"
grep -qF "usage fetch failed ($reason); keeping previous cache" "$w/err" || fail "the WARN does not name the probe's reason"
[ "$(cat "$marker")" = "$reason" ] || fail "the backoff marker does not hold the reason"
[ "$(cat "$CLAUDE_USAGE_CACHE")" = "$before" ] || fail "the cache changed on a failed probe"
[ ! -e "$HUD_USAGE_SNAPSHOT" ] || fail "the HUD snapshot was written on a failed probe"
expect_verdict BANK-STALE "no T3 Code reading"

echo "2. a fresh T3 Code reading"
t3_entry "" 120 30 40; t3_entry _chief 120 30 40
expect_verdict PROCEED "under the cap"
[ "$(jq .primaries_refreshed_at "$CLAUDE_USAGE_CACHE")" = "$((now - 120))" ] || fail "the reading is not stamped with T3 Code's read time"
t3_entry "" 120 100 40; t3_entry _chief 120 100 40
expect_verdict SKIPPED-BANK "five_hour exhausted"
t3_entry "" 120 30 40; t3_entry _chief 120 30 100
expect_verdict SKIPPED-BANK "seven_day exhausted in one entry"

echo "3. a reading that is not fresh"
t3_entry "" 3600 30 40; t3_entry _chief 3600 30 40
expect_verdict BANK-STALE "an hour old"
t3_entry "" 5 30 40
expect_verdict BANK-STALE "one entry re-dated by a tick"
echo "EVIDENCE-CLAIM holds"
