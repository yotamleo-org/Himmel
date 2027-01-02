#!/usr/bin/env bash
# claude-hud NATIVE-line parity vs the legacy bar.
set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

STATUSLINE_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$STATUSLINE_DIR/../.." && pwd)"
HUD_DIST="$REPO_ROOT/marketplace/plugins/claude-hud/dist/index.js"
HUD_CONFIG="$REPO_ROOT/marketplace/plugins/claude-hud/config/himmel-config.json"
GOLDEN="$STATUSLINE_DIR/testdata/golden"

command -v node >/dev/null 2>&1 || { echo "FATAL: node required for this test"; exit 1; }
command -v jq   >/dev/null 2>&1 || { echo "FATAL: jq required for this test"; exit 1; }
[ -f "$HUD_DIST" ]   || { echo "FATAL: hud dist not found: $HUD_DIST"; exit 1; }
[ -f "$HUD_CONFIG" ] || { echo "FATAL: himmel-config.json not found: $HUD_CONFIG"; exit 1; }

SUITE_TMP=$(mktemp -d)
trap 'rm -rf "$SUITE_TMP"' EXIT

CFG_DIR="$SUITE_TMP/cfg"
mkdir -p "$CFG_DIR/plugins/claude-hud" "$SUITE_TMP/home"
jq --arg p "$SUITE_TMP/nonexistent-hud-snapshot.json" \
   '.display.externalUsagePath = $p' \
   "$HUD_CONFIG" > "$CFG_DIR/plugins/claude-hud/config.json"

_failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; _failures=$((_failures + 1)); }

render() {
  ( cd "$REPO_ROOT" && HOME="$SUITE_TMP/home" CLAUDE_CONFIG_DIR="$CFG_DIR" \
      node "$HUD_DIST" < "$GOLDEN/$1" 2>&1 ) \
    | sed -E $'s/\x1b\\[[0-9;]*m//g; s/\x1b\\]8;;[^\x07]*\x07//g'
}

pct_after() { sed -nE "s/.*$1 [^0-9]*([0-9]+)%.*/\1/p" | head -1; }

check_model() { case "$1" in *"$2"*) pass "$3: model '$2'";; *) fail "$3: model expected '$2' in: $1";; esac; }
check_exact() { if [ "$1" = "$2" ]; then pass "$4: $3=$2"; else fail "$4: $3 expected '$2' got '$1'"; fi; }
check_ctx() {
  if [ "${1:-}" = "$2" ]; then pass "$3: ctx=$2%"; else fail "$3: ctx expected $2% got '${1:-none}'"; fi
}
check_absent() { if grepq "$1" "$2"; then fail "$4: '$2' should be absent ($3)"; else pass "$4: no $3"; fi; }

echo "== static config wiring =="
check_exact "$(jq -r '.display.externalUsagePath' "$HUD_CONFIG")" \
  "/tmp/claude/hud-usage-snapshot.json" "externalUsagePath" "config"
check_exact "$(jq -r '.display.autocompactBuffer' "$HUD_CONFIG")" \
  "disabled" "autocompactBuffer" "config"
check_exact "$(jq -r '.display.showEffortLevel' "$HUD_CONFIG")" \
  "true" "showEffortLevel" "config"
check_exact "$(jq -r '.display.contextValue' "$HUD_CONFIG")" \
  "both" "contextValue" "config"

echo "== with-ratelimits (Sonnet, ctx 48, 5h 42, 7d 68) =="
OUT=$(render fixture-with-ratelimits.json)
check_model "$OUT" "Claude Sonnet 4.5" "with-ratelimits"
check_ctx   "$(printf '%s' "$OUT" | pct_after Context)" 48 "with-ratelimits"
check_exact "$(printf '%s' "$OUT" | pct_after "Usage 5h")"  "42" "5h%"  "with-ratelimits"
check_exact "$(printf '%s' "$OUT" | pct_after Weekly)" "68" "7d%"  "with-ratelimits"

echo "== warm (Sonnet, ctx 93, 5h 58, 7d 39) =="
OUT=$(render fixture-warm.json)
check_model "$OUT" "Claude Sonnet 4.5" "warm"
check_ctx   "$(printf '%s' "$OUT" | pct_after Context)" 93 "warm"
check_exact "$(printf '%s' "$OUT" | pct_after "Usage 5h")"  "58" "5h%" "warm"
check_exact "$(printf '%s' "$OUT" | pct_after Weekly)" "39" "7d%" "warm"

echo "== with-extra-usage (Opus, ctx 69->70, 5h 74, 7d 81) =="
OUT=$(render fixture-with-extra-usage.json)
check_model "$OUT" "Claude Opus 4.8" "with-extra-usage"
check_ctx   "$(printf '%s' "$OUT" | pct_after Context)" 70 "with-extra-usage"
check_exact "$(printf '%s' "$OUT" | pct_after "Usage 5h")"  "74" "5h%" "with-extra-usage"
check_exact "$(printf '%s' "$OUT" | pct_after Weekly)" "81" "7d%" "with-extra-usage"

echo "== no-ratelimits (Sonnet, ctx 12->13, no bank lines) =="
OUT=$(render fixture-no-ratelimits.json)
check_model  "$OUT" "Claude Sonnet 4.5" "no-ratelimits"
check_ctx    "$(printf '%s' "$OUT" | pct_after Context)" 13 "no-ratelimits"
check_absent "$OUT" "Usage"  "5h bank"  "no-ratelimits"
check_absent "$OUT" "Weekly" "7d bank"  "no-ratelimits"

echo "== cold (Haiku, ctx 0, no bank lines) =="
OUT=$(render fixture-cold.json)
check_model  "$OUT" "Claude Haiku" "cold"
check_ctx    "$(printf '%s' "$OUT" | pct_after Context)" 0 "cold"
check_absent "$OUT" "Usage"  "5h bank" "cold"
check_absent "$OUT" "Weekly" "7d bank" "cold"

echo "== window size + effort level shown (with-ratelimits + stdin effort high) =="
OUT=$(render fixture-effort.json)
case "$OUT" in *"96k/200k"*) pass "effort: window size 96k/200k";; *) fail "effort: window size '96k/200k' missing in: $OUT";; esac
case "$OUT" in *"high"*) pass "effort: level high";; *) fail "effort: level 'high' missing in: $OUT";; esac

echo
if [ "$_failures" -eq 0 ]; then
  echo "ALL PASS"
  exit 0
fi
echo "FAILURES: $_failures"
exit 1
