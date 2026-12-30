#!/usr/bin/env bash
# test-usage-fetch-scheduled.sh — the real usage-cache-producer.sh, started unattended with no Claude sign-in,
# makes a real call with the OpenRouter test key, and the number from OpenRouter's answer lands in the cache.
# NETWORK + OPENROUTER_TEST_API_KEY required (no key or a refused key is red) -> SKIP_LIST on bare CI.
set -uo pipefail
for tool in jq node; do
  command -v "$tool" >/dev/null 2>&1 || { echo "FAIL: $tool is required" >&2; exit 1; }
done
[ -n "${OPENROUTER_TEST_API_KEY:+set}" ] || { echo "FAIL: OPENROUTER_TEST_API_KEY is not set" >&2; exit 1; }
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
PRODUCER="$REPO/scripts/statusline/usage-cache-producer.sh"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/usage-fetch-scheduled.XXXXXX")" || { echo "FAIL: no work folder" >&2; exit 1; }; trap 'rm -rf "$WORK"' EXIT

cat >"$WORK/fetch.sh" <<'FETCH'
#!/usr/bin/env bash
exec node - <<'NODE'
const fs = require("node:fs");
const note = (text) => fs.writeFileSync(process.env.FETCH_NOTE, text + "\n");
const run = async () => {
  const res = await fetch("https://openrouter.ai/api/v1/key", {
    headers: { Authorization: "Bearer " + process.env.OPENROUTER_TEST_API_KEY },
    signal: AbortSignal.timeout(30000),
  });
  if (!res.ok) return note("OpenRouter answered " + res.status);
  const { limit, limit_remaining: left } = (await res.json()).data;
  if (!(typeof limit === "number" && limit > 0 && typeof left === "number")) return note("the answer carries no spending limit: the test key needs one");
  const used = { utilization: ((limit - left) * 100) / limit };
  fs.writeFileSync(process.env.FETCH_WANT, JSON.stringify(used.utilization));
  process.stdout.write(JSON.stringify({ five_hour: used, seven_day: used }));
};
run().catch((e) => note("the call failed: " + ((e.cause && e.cause.code) || e.name)));
NODE
FETCH
chmod +x "$WORK/fetch.sh"

mkdir "$WORK/home"
export HOME="$WORK/home"
unset CLAUDE_CONFIG_DIR CLAUDE_ACCOUNT_CONFIG
export CLAUDE_USAGE_CACHE="$WORK/cache.json"
export HUD_USAGE_SNAPSHOT="$WORK/hud.json"
export USAGE_OAUTH_CMD="$WORK/fetch.sh"
export FETCH_WANT="$WORK/want" FETCH_NOTE="$WORK/note"

printf '%s' '{"model":{"display_name":"Claude"}}' \
  | bash "$PRODUCER" >"$WORK/out.log" 2>"$WORK/err.log"

fail() {
  echo "FAIL: $1"
  [ ! -f "$FETCH_NOTE" ] || cat "$FETCH_NOTE"
  cat "$WORK/err.log"
  exit 1
}
[ -s "$FETCH_WANT" ] || fail "no number came from OpenRouter"
[ -f "$CLAUDE_USAGE_CACHE" ] || fail "the producer wrote no cache"
jq -e --argjson want "$(cat "$FETCH_WANT")" '.five_hour.utilization == $want' "$CLAUDE_USAGE_CACHE" >/dev/null \
  || fail "the cache does not hold the number from OpenRouter's answer"
echo "PASS: five_hour.utilization=$(cat "$FETCH_WANT") from OpenRouter's answer, fetched unattended with no Claude sign-in; Claude's own sign-in and answer form are not proven here"
