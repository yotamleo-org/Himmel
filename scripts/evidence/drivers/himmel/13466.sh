#!/usr/bin/env bash
# evidence: A usage reading whose week ends at another time than T3 Code's figure shows is not stored: a fresh T3 Code figure takes its place, one over 6 hours old leaves the cache byte-identical, and a reading with the same week end is stored as before.
# verify: fix
# mutate: scripts/statusline/usage-cache-producer.sh::conflict=$(t3_sign_in_conflict "$fetched")::+2
# not-shown: two real accounts on one station, which needs two signed-in Claude accounts and a T3 Code client; the claude process and T3 Code's cache files are stand-ins here (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/statusline/usage-cache-producer.sh ] || fail "no producer at this ref"
for tool in jq node; do command -v "$tool" >/dev/null || { echo "setup: no $tool"; exit 2; }; done

w="$(mktemp -d "${TMPDIR:?}/ev-13466.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
stub="$(mktemp -d "$PWD/ev-13466-stub.XXXXXX")" || { echo "setup: no stub directory"; exit 2; } # prim-ok: the macOS sandbox runs files from the checkout only
trap 'rm -rf "$w" "$stub"' EXIT
export HOME="$w/home"
mkdir -p "$HOME/.t3/caches"
unset CLAUDE_ACCOUNT_CONFIG CLAUDE_CONFIG_DIR USAGE_OAUTH_CMD USAGE_FORCE_REFRESH USAGE_PRODUCER_KEYS_OUT

cat > "$stub/claude.js" <<'EOF'
#!/usr/bin/env node
const { createInterface } = require("node:readline");
const reply = (id, response) => process.stdout.write(JSON.stringify({ type: "control_response", response: { subtype: "success", request_id: id, response } }) + "\n");
createInterface({ input: process.stdin }).on("line", (line) => {
  const m = JSON.parse(line);
  if (m.request.subtype === "initialize") return reply(m.request_id, { commands: [], account: {} });
  if (m.request.subtype === "get_usage") reply(m.request_id, { rate_limits_available: true, rate_limits: { seven_day: JSON.parse(process.env.EV_SEVEN) } });
});
EOF
chmod +x "$stub/claude.js"

export CLAUDE_USAGE_CACHE="$w/cache.json" HUD_USAGE_SNAPSHOT="$w/hud.json"
export CLAUDE_USAGE_PROBE_BIN="$stub/claude.js" "CLAUDE_USAGE_PROBE_""TIMEOUT_MS=8000"

printf '%s' '{"oauthAccount":{"accountUuid":"uuid-13466","emailAddress":"login-13466","organizationUuid":"org-1"}}' > "$HOME/.claude.json"
# shellcheck source=scripts/lib/usage-cache-identity.sh
account="$(. scripts/lib/usage-cache-identity.sh && current_account_hash)"
now="$(date +%s)"
ends_a=$((now + 108000))
ends_b=$((ends_a + 104400))

iso() { jq -rn --argjson t "$1" --arg zone "$2" '$t | todateiso8601 | sub("Z$"; $zone)'; }
t3_entry() {
    local suffix="$1" checked_ago="$2" percent="$3" week_end="$4" email="${5:-login-13466}" org="${6:-org-1}" extra="${7:-}"
    printf '{"driver":"claudeAgent","enabled":true,"auth":{"status":"authenticated","email":"%s","workspaceId":"%s"},"usageLimits":{%s"checkedAt":"%s","windows":[{"id":"seven_day","label":"Weekly","usedPercent":%s,"resetsAt":"%s"}]}}' \
        "$email" "$org" "$extra" "$(iso "$((now - checked_ago))" .000Z)" "$percent" "$(iso "$week_end" .000Z)" > "$HOME/.t3/caches/claudeAgent$suffix.json"
}
read_usage() {
    local percent="$1" week_end="$2"
    rm -f "${CLAUDE_USAGE_CACHE}.probe-failed" "$HUD_USAGE_SNAPSHOT"
    printf '{"account":"%s","five_hour":{},"seven_day":{"utilization":6},"extra_usage":{},"primaries_refreshed_at":%s}' \
        "$account" "$((now - 28800))" > "$CLAUDE_USAGE_CACHE"
    cp "$CLAUDE_USAGE_CACHE" "$w/before" || fail "could not save the cache"
    EV_SEVEN="{\"utilization\":$percent,\"resets_at\":\"$(iso "$week_end" +00:00)\"}" bash scripts/statusline/usage-cache-producer.sh </dev/null 2> "$w/err" || fail "producer exited with an error"
    cat "$w/err"
    stored="$(jq .seven_day.utilization "$CLAUDE_USAGE_CACHE")"
    echo "stored seven_day: $stored"
}

echo "1. our reading 99 %, another week end than a fresh T3 Code figure of 15 %"
t3_entry "" 60 15 "$ends_b"; t3_entry _chief 60 15 "$ends_b"
read_usage 99 "$ends_a"
[ "$stored" = 15 ] || fail "the cache holds $stored, not T3 Code's 15"
grep -qF "another sign-in than T3 Code's" "$w/err" || fail "no warning names the other sign-in"

echo "2. the same, with a T3 Code figure 7 hours old"
t3_entry "" 25200 15 "$ends_b"; t3_entry _chief 25200 15 "$ends_b"
read_usage 99 "$ends_a"
cmp -s "$CLAUDE_USAGE_CACHE" "$w/before" || fail "the cache changed on a T3 Code figure too old to tell"
grep -qF "too old to tell which sign-in is in use" "$w/err" || fail "no warning says the figure is too old"

echo "3. control: the same week end a few minutes apart"
read_usage 30 "$((ends_b + 300))"
[ "$stored" = 30 ] || fail "a reading of the same sign-in was not stored"
echo "4. a fresh profile of another login, our own profiles 7 hours old, our reading matching them"
t3_entry "" 25200 15 "$ends_b"; t3_entry _chief 25200 15 "$ends_b"; t3_entry _other 60 40 "$((ends_b - 172800))" other-13466 org-2
read_usage 90 "$ends_b"
[ "$stored" = 90 ] || fail "the cache holds $stored, not the live reading's 90"

echo "5. an unconfirmed entry with another week end"
rm -f "$HOME"/.t3/caches/claudeAgent*
t3_entry "" 60 15 "$ends_b" login-13466 org-1 '"needsUsageAccess":true,'
read_usage 30 "$ends_a"
[ "$stored" = 30 ] || fail "an unconfirmed entry refused the reading"
echo "EVIDENCE-CLAIM holds"
