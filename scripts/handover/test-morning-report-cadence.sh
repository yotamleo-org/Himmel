#!/usr/bin/env bash
# test-morning-report-cadence.sh — scripts/handover/morning-report-cadence.sh.
# Hermetic: stub crontab, temp runner dir, stub generator, temp HANDOVER_DIR, temp HOME.
# Never touches the live crontab or a real handover root.
# shellcheck disable=SC2015  # `A && pass || fail`: pass always succeeds
set -uo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
CAD="$DIR/morning-report-cadence.sh"
FAILED=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2', got '$3')"; fi; }

W="$(mktemp -d "${TMPDIR:-/tmp}/mr-cadence-test.XXXXXX")" || exit 1
W="$(cd "$W" && pwd -P)" || exit 1
trap 'rm -rf "$W"' EXIT
export HOME="$W/home"; mkdir -p "$HOME"
export HANDOVER_DIR="$W/ho"; mkdir -p "$HANDOVER_DIR"
export MORNINGREPORT_RUNNER_DIR="$W/runner"
export MORNINGREPORT_CRONTAB="$W/crontab"
export MORNINGREPORT_GENERATOR="$W/gen.sh"
TAB="$W/tab"; : > "$TAB"
export TAB
export HIMMEL_API_CREDIT_CONFIG="$W/credit-config.json" HIMMEL_API_CREDIT_SNAPSHOT="$W/credit-snapshot.json"
export CADENCE_ALERT_SEND_CMD="$W/send" CADENCE_ALERT_DEDUPE_DIR="$W/alert-sent" CADENCE_ALERT_SEND_FAILED_MARK="$W/send-failed"
export W
cat > "$W/send" <<'SH'
#!/usr/bin/env bash
printf '%s|%s\n' "$HIMMEL_ALERT_KIND" "$1" >>"$W/sent"
SH
chmod +x "$W/send"
cat > "$W/crontab" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = "-l" ]; then cat "$TAB"; else cat > "$TAB"; fi
SH
chmod +x "$W/crontab"
cat > "$W/gen.sh" <<'SH'
#!/usr/bin/env bash
: > "$HANDOVER_DIR/morning-report-2026-11-04.md"
SH
printf '0 1 * * * /other/job # HIMMEL-Other\n' > "$TAB"

n_entries() { grep -c '# HIMMEL-MorningReport' "$TAB"; }

bash "$CAD" arm --dry-run >/dev/null; check "arm --dry-run writes nothing" 0 "$(n_entries)"
bash "$CAD" arm >/dev/null; check "arm writes one entry" 1 "$(n_entries)"
check "arm keeps the other cron line" 1 "$(grep -c 'HIMMEL-Other' "$TAB")"
grep -q '^10 07 \* \* \* ' "$TAB" && pass "default time 07:10" || fail "default time 07:10"
R="$W/runner/morning-report-cadence.sh"
grep -q "^HANDOVER_DIR=" "$R" && grep -q "^PATH=" "$R" && pass "runner carries HANDOVER_DIR and PATH" || fail "runner carries HANDOVER_DIR and PATH"
bash "$CAD" arm >/dev/null 2>&1; check "second arm refuses (rc 3)" 3 "$?"
check "second arm adds no entry" 1 "$(n_entries)"
bash "$CAD" arm --force --time 08:00 >/dev/null; check "arm --force replaces, not duplicates" 1 "$(n_entries)"
st="$(bash "$CAD" arm --auto)"; grep -q 'already armed' <<< "$st" && pass "arm --auto is a no-op when armed" || fail "arm --auto is a no-op when armed"
check "arm --auto adds no entry" 1 "$(n_entries)"

st="$(bash "$CAD" status)"; grep -q '^ARMED' <<< "$st" && pass "status says ARMED" || fail "status says ARMED"
cp "$TAB" "$W/tab.live"
printf '  # %s\n' "$(grep -F '# HIMMEL-MorningReport' "$W/tab.live" | head -1)" >> "$TAB"
st="$(bash "$CAD" status)"
grep -q '^ARMED' <<< "$st" && ! grep -q 'DUPLICATE' <<< "$st" && pass "commented copy beside live row stays ARMED without DUPLICATE" || fail "commented copy beside live row -> $st"
printf '  # %s\n' "$(grep -F '# HIMMEL-MorningReport' "$W/tab.live" | head -1)" > "$TAB"
st="$(bash "$CAD" status)"; grep -q '^not armed' <<< "$st" && pass "commented-out row alone says not armed" || fail "commented-out row alone -> $st"
cp "$W/tab.live" "$TAB"

bash "$CAD" run; check "run rc 0 with the stub generator" 0 "$?"
[ -f "$HANDOVER_DIR/morning-report-2026-11-04.md" ] && pass "run wrote the report into the temp root" || fail "run wrote the report into the temp root"
st="$(bash "$CAD" status)"; grep -q 'morning-report-2026-11-04.md' <<< "$st" && pass "status names the newest report" || fail "status names the newest report"
rm -f "$HANDOVER_DIR"/morning-report-*.md
(unset HANDOVER_DIR; bash "$CAD" run >/dev/null 2>&1); check "run with no root fails loud (rc 2)" 2 "$?"
ls "$HANDOVER_DIR"/morning-report-*.md >/dev/null 2>&1 && fail "run with no root wrote nothing" || pass "run with no root wrote nothing"

now="$(date +%s)"
DAY=86400
midnight=$((now - now % DAY))
acct() { printf '"%s":{"organization_id":"org-%s","cycle_id":"c","cap_usd":"50.00","reset_at":"2099-01-01T00:00:00Z"}' "$1" "$1"; }
reading() { printf '"%s":{"organization_id":"org-%s","cycle_id":"c","grant_usd":"50.00","remaining_usd":"%s","starts_at":%s,"expires_at":%s,"observed_at":%s,"reconciled_spent_usd":"0","exclusive_org":true,"discrepancy":false,"source":"operator-console-snapshot"}' "$1" "$1" "$2" "$((midnight - 21 * DAY))" "$((midnight + $3 * DAY))" "$now"; }
{ printf '{"version":1,"ledger_path":"%s/credit-ledger.json","accounts":{' "$W"; acct A; printf ','; acct B; printf ','; acct C; printf ','; acct D; printf '}}\n'; } > "$HIMMEL_API_CREDIT_CONFIG"
{ printf '{"version":1,"accounts":{'; reading A 0 9; printf ','; reading B 20.00 9; printf ','; reading C 40.00 5; printf ','; reading D 30.00 9; printf '}}\n'; } > "$HIMMEL_API_CREDIT_SNAPSHOT"
alert() { printf 'cadence:api-credit|api-credit: prepaid API credit lapses unused on %s. Cause: at the present pace it will not be spent in time. Blocks: nothing. Do: open the Status page. Log: the Status page\n' "$(node -e 'console.log(new Date(process.argv[1] * 1000).toISOString().slice(0, 10))' "$((midnight + $1 * DAY))")"; }

printf '#!/usr/bin/env bash\nexit 1\n' >"$W/send-fails"; chmod +x "$W/send-fails"
CADENCE_ALERT_SEND_CMD="$W/send-fails" bash "$CAD" run >/dev/null 2>&1; check "run rc 0 when the send fails" 0 "$?"
rm -f "$HANDOVER_DIR"/morning-report-*.md
MORNINGREPORT_GENERATOR="$W/no-such-generator.sh" bash "$CAD" run >/dev/null 2>&1; rc=$?
[ "$rc" -ne 0 ] && pass "a failing report still fails the run" || fail "a failing report still fails the run"
check "a failed send is tried again: one alert for each expiry date, no amount and no account, even when the report fails" "$(alert 5; alert 9)" "$(cat "$W/sent" 2>/dev/null)"
bash "$CAD" run >/dev/null 2>&1; check "run rc 0 with credit about to lapse" 0 "$?"
check "a later run sends nothing again" "$(alert 5; alert 9)" "$(cat "$W/sent" 2>/dev/null)"
rm -f "$HANDOVER_DIR"/morning-report-*.md

bash "$CAD" disarm --dry-run >/dev/null; check "disarm --dry-run keeps the entry" 1 "$(n_entries)"
bash "$CAD" disarm >/dev/null; check "disarm removes only its entry" 0 "$(n_entries)"
check "disarm leaves the other cron line" 1 "$(grep -c 'HIMMEL-Other' "$TAB")"
st="$(bash "$CAD" status)"; grep -q '^not armed' <<< "$st" && pass "status says not armed" || fail "status says not armed"
st="$(bash "$CAD" arm --auto)"; grep -q 'operator disarmed' <<< "$st" && pass "arm --auto respects a disarm" || fail "arm --auto respects a disarm"
check "arm --auto after disarm adds no entry" 0 "$(n_entries)"
bash "$CAD" arm >/dev/null; check "a plain arm re-arms after a disarm" 1 "$(n_entries)"
bash "$CAD" disarm >/dev/null; rm -f "$W/runner/.operator-disarmed"
bash "$CAD" arm --auto >/dev/null; check "arm --auto arms a never-armed machine" 1 "$(n_entries)"
bash "$CAD" arm --auto >/dev/null; check "second arm --auto adds no entry" 1 "$(n_entries)"

bash "$CAD" disarm >/dev/null; rm -f "$W/runner/.operator-disarmed"
bash "$CAD" disarm >/dev/null; st="$(bash "$CAD" arm --auto)"
grep -q 'operator disarmed' <<< "$st" && pass "a disarm before any arm keeps arm --auto off" || fail "a disarm before any arm keeps arm --auto off"
check "no entry after a disarm on a never-armed machine" 0 "$(n_entries)"

rm -f "$W/runner/.operator-disarmed"; chmod 500 "$W/runner"
bash "$CAD" disarm >/dev/null 2>&1; rc=$?
chmod 700 "$W/runner"
if [ "$(id -u)" -eq 0 ]; then pass "unwritable marker dir (skipped as root)"; else check "disarm fails loud (rc 4) when the marker cannot be written" 4 "$rc"; fi

export W
cat > "$W/slowcron" <<'SH'
#!/usr/bin/env bash
[ "${1:-}" = "-l" ] && sleep 0.4
exec "$W/crontab" "$@"
SH
chmod +x "$W/slowcron"
printf '0 1 * * * /other/job # HIMMEL-Other\n' > "$TAB"
MORNINGREPORT_CRONTAB="$W/slowcron" bash "$CAD" arm >/dev/null 2>&1 & p1=$!
SECURITY_AUDIT_CRONTAB="$W/slowcron" SECURITY_AUDIT_RUNNER_DIR="$W/sa-runner" bash "$DIR/../security/security-audit-cadence.sh" arm >/dev/null 2>&1 & p2=$!
wait "$p1"; r1=$?; wait "$p2"; r2=$?
check "concurrent arms both exit 0" "0 0" "$r1 $r2"
check "concurrent arms keep the morning-report entry" 1 "$(grep -c '# HIMMEL-MorningReport' "$TAB")"
check "concurrent arms keep the security-audit entry" 1 "$(grep -c '# HIMMEL-SecurityAudit' "$TAB")"
check "concurrent arms keep the unrelated job" 1 "$(grep -c 'HIMMEL-Other' "$TAB")"

[ "$FAILED" -eq 0 ] && echo "ALL PASS" || { echo "$FAILED FAILED"; exit 1; }
