#!/usr/bin/env bash
# evidence: when the usage preflight cannot refresh a stale usage cache it says why on stderr (the probe that could not start, or a fetch with no readable primary pair) and still answers BANK-STALE, so a skipped bank-gated cadence names its cause
# verify: fix
# mutate: scripts/lib/usage-preflight.sh:1004
set -u
# not-shown: a real claude login and the cron environment that skipped the cadences on 2026-12-07..09, both stood in for by an unspawnable probe binary and a stub fetch command (https://man7.org/linux/man-pages/man5/crontab.5.html)

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
sut=scripts/lib/usage-preflight.sh
[ -f "$sut" ] || fail "no usage preflight at this ref"
command -v jq >/dev/null 2>&1 || fail "jq is not on PATH"
command -v node >/dev/null 2>&1 || fail "node is not on PATH"

w="$(mktemp -d "${HOME:?}/ev-12501.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, and the checkout guard exempts temp paths
trap 'rm -rf "$w"' EXIT

export HOME="$w/home"
mkdir -p "$HOME" || fail "fixture home"
printf '%s' '{"oauthAccount":{"accountUuid":"uuid-evidence-12501"}}' > "$HOME/.claude.json"
printf '#!/usr/bin/env bash\ntrue\n' > "$w/quiet.sh"; chmod +x "$w/quiet.sh"
printf '#!/usr/bin/env bash\necho "{\\"five_hour\\":{\\"utilization\\":10}}"\n' > "$w/oauth-partial.sh"; chmod +x "$w/oauth-partial.sh"
# shellcheck disable=SC1091
. scripts/lib/usage-cache-identity.sh
acct="$(current_account_hash)"
[ -n "$acct" ] || fail "no account hash for the fixture"
old=$(( $(date +%s) - 86400 ))

export HIMMEL_FLEET_SLOTS="$w/slots" HIMMEL_FLEET_CAP=4 CADENCE_USAGE_LANE=native HIMMEL_POLICY_FOLLOWS_HOME=1
export FLEET_PS_CMD="$w/quiet.sh" CADENCE_USAGE_STATUS_CMD="$w/quiet.sh"
export CADENCE_USAGE_CACHE="$w/c.json" CADENCE_USAGE_LEDGER="$w/ledger.jsonl" HUD_USAGE_SNAPSHOT="$w/hud.json"
export CADENCE_USAGE_MAX_PCT=85 CADENCE_USAGE_MAX_AGE=600

stale() { printf '{"account":"%s","five_hour":{},"seven_day":{"utilization":20},"primaries_refreshed_at":%s}' "$acct" "$old" > "$w/c.json"; }
bad=""

echo "1. a probe that cannot start: the cache stays stale and stderr names why"
stale
v="$(CLAUDE_USAGE_PROBE_BIN="$w/no-such-claude" bash "$sut" </dev/null 2>"$w/err1")"
echo "   verdict $v"
[ "$v" = BANK-STALE ] || bad="$bad [verdict-1:$v]"
grep -q 'bank-preflight: usage refresh: .*spawn failed' "$w/err1" || bad="$bad [no-reason-for-unstartable-probe]"

echo "2. a fetch with no readable seven_day: the stamp does not advance and stderr says so"
stale
v="$(USAGE_OAUTH_CMD="$w/oauth-partial.sh" bash "$sut" </dev/null 2>"$w/err2")"
echo "   verdict $v"
[ "$v" = BANK-STALE ] || bad="$bad [verdict-2:$v]"
grep -q 'bank-preflight: usage refresh: .*primaries_refreshed_at not advanced' "$w/err2" || bad="$bad [no-reason-for-unstamped-fetch]"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
