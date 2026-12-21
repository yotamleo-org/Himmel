#!/usr/bin/env bash
# evidence: When the usage probe reports no rate limits, the producer's WARN and its backoff marker name that reason, the previous cache stays byte-identical, and a high reading is not refreshed or lowered.
# verify: fix
# mutate: scripts/statusline/usage-cache-producer.sh:310
# not-shown: a live T3 station running Claude Code 2.1.353 whose fresh probe process has made no API turn, which needs a signed-in station (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/statusline/usage-cache-producer.sh ] || fail "no producer at this ref"

w="$(mktemp -d "${TMPDIR:?}/ev-13097.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w/home"
mkdir -p "$HOME"

cat > "$w/null-claude.js" <<'EOF'
#!/usr/bin/env node
const { createInterface } = require("node:readline");
const reply = (id, response) => process.stdout.write(JSON.stringify({ type: "control_response", response: { subtype: "success", request_id: id, response } }) + "\n");
createInterface({ input: process.stdin }).on("line", (line) => {
  const m = JSON.parse(line);
  if (m.request.subtype === "initialize") return reply(m.request_id, { commands: [], account: {} });
  if (m.request.subtype === "get_usage") reply(m.request_id, { rate_limits_available: true, rate_limits: null });
});
setInterval(() => {}, 1000);
EOF
chmod +x "$w/null-claude.js"

export CLAUDE_USAGE_CACHE="$w/cache.json" HUD_USAGE_SNAPSHOT="$w/hud.json"
export CLAUDE_USAGE_PROBE_BIN="$w/null-claude.js" "CLAUDE_USAGE_PROBE_""TIMEOUT_MS=4000"
printf '%s' '{"five_hour":{"utilization":95},"seven_day":{"utilization":6},"extra_usage":{}}' > "$CLAUDE_USAGE_CACHE"
before="$(cat "$CLAUDE_USAGE_CACHE")"

echo "1. a fresh probe that reports no rate limits"
printf '{}' | bash scripts/statusline/usage-cache-producer.sh 2> "$w/err"
cat "$w/err"
grep -qF 'usage fetch failed (claude-usage-probe: CLI has no rate limits to report right now); keeping previous cache' "$w/err" \
    || fail "the WARN does not name the probe's reason"

echo "2. the backoff marker keeps the reason"
marker="${CLAUDE_USAGE_CACHE}.probe-failed"
cat "$marker"
[ "$(marker="${CLAUDE_USAGE_CACHE}.probe-failed"
cat "$marker")" = 'claude-usage-probe: CLI has no rate limits to report right now' ] \
    || fail "the backoff marker does not hold the reason"

echo "3. the previous reading is neither refreshed nor lowered"
[ "$(cat "$CLAUDE_USAGE_CACHE")" = "$before" ] || fail "the cache changed on a failed probe"
[ ! -e "$HUD_USAGE_SNAPSHOT" ] || fail "the HUD snapshot was written on a failed probe"
echo "EVIDENCE-CLAIM holds"
