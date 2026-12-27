#!/usr/bin/env bash
# evidence: when the preflight's own refresh fetches usage without a readable seven_day, the stale usage cache stays BANK-STALE and the preflight says on stderr that the stamp did not advance; a cadence whose check answers nothing twice alerts once and logs its exit code and error line
# verify: fix
# mutate: scripts/statusline/usage-cache-producer.sh::primaries_refreshed_at not advanced
set -u
# not-shown: a real claude login and the cron environment that skipped the cadences on 2026-12-07..09, both stood in for by a stub fetch command (https://man7.org/linux/man-pages/man5/crontab.5.html)

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
sut=scripts/lib/usage-preflight.sh
[ -f "$sut" ] || fail "no usage preflight at this ref"
command -v jq >/dev/null 2>&1 || fail "jq is not on PATH"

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

export HIMMEL_FLEET_SLOTS="$w/slots" HIMMEL_FLEET_CAP=7 CADENCE_USAGE_LANE=native HIMMEL_POLICY_FOLLOWS_HOME=1
export FLEET_PS_CMD="$w/quiet.sh" CADENCE_USAGE_STATUS_CMD="$w/quiet.sh"
export CADENCE_USAGE_CACHE="$w/c.json" CADENCE_USAGE_LEDGER="$w/ledger.jsonl" HUD_USAGE_SNAPSHOT="$w/hud.json"
export CADENCE_USAGE_MAX_PCT=73 CADENCE_USAGE_MAX_AGE=432

stale() { printf '{"account":"%s","five_hour":{},"seven_day":{"utilization":20},"primaries_refreshed_at":%s}' "$acct" "$old" > "$w/c.json"; }
bad=""

echo "a fetch with no readable seven_day: the stamp does not advance and stderr says so"
stale
v="$(USAGE_OAUTH_CMD="$w/oauth-partial.sh" bash "$sut" </dev/null 2>"$w/err")"
echo "   verdict $v"
[ "$v" = BANK-STALE ] || bad="$bad [verdict:$v]"
grep -q 'WARN usage-cache-producer: .*primaries_refreshed_at not advanced' "$w/err" || bad="$bad [no-reason-for-unstamped-fetch]"

echo "a cadence whose check answers nothing twice: skipped, and alerted the first time with the exit code and error line"
printf '#!/usr/bin/env bash\necho "usage-preflight.sh: seam refused" >&2\nexit 96\n' > "$w/pf-silent.sh"
CADENCE_PREFLIGHT_RETRY_SECS=0 FAILURE_REVIEW_PREFLIGHT="$w/pf-silent.sh" FAILREV_RUNNER_DIR="$w/runner" \
    CADENCE_ALERT_FILE="$w/alerts.log" CADENCE_ALERT_DEDUPE_DIR="$w/alert-sent" CADENCE_ALERT_STREAK_DIR="$w/streak" \
    CADENCE_ALERT_SEND_CMD="$w/quiet.sh" CADENCE_ALERT_SEND_FAILED_MARK="$w/send-failed" \
    FAILURE_REVIEW_SLOW_TESTS="$w/quiet.sh" bash scripts/eval/worker-digest/failure-review-cadence.sh run </dev/null >"$w/silent.out" 2>&1
[ "$(grep -c 'exit 96, usage-preflight.sh: seam refused' "$w/silent.out")" = 2 ] || bad="$bad [silent-check-not-retried]"
[ "$(grep -c 'failure-review-skip bank preflight gave no answer twice' "$w/alerts.log" 2>/dev/null)" = 1 ] || bad="$bad [silent-check-not-alerted]"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
