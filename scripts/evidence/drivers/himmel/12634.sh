#!/usr/bin/env bash
# evidence: an API-lane call from a git checkout leaves no empty package.json there, and an empty root package.json makes the station pulse fail and call its alert.
# not-shown: the real claude binary (a stand-in writes the empty package.json that scrub mode writes) and a real Telegram send (a recording stand-in answers)
# not-shown: a stub written while a tool-granted call is still running, which stays until that call ends; macOS
# billed-exempt: the call runs a stand-in claude binary (HIMMEL_API_CLAUDE_BIN) that only writes a stub file, so it is never billed
set -u
unset DBUS_SESSION_BUS_ADDRESS PULSE_REPO ANTHROPIC_API_KEY HIMMEL_API_CHAIN HIMMEL_API_TOOLS HIMMEL_API_KIND

repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-stub.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/tmp" "$w/co" "$w/api" || { echo "EVIDENCE-CLAIM fails: no scratch directories"; exit 1; }
export HOME="$w/home" TMPDIR="$w/tmp"
git -C "$w/co" init -q . || { echo "EVIDENCE-CLAIM fails: no fixture repository"; exit 1; }
bad=""
kv=placeholder-for-the-stub

cat > "$w/claude" <<'EOF'
#!/usr/bin/env bash
top="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
: > "$top/package.json"
echo "$top" >> "${STUB_LOG:?}"
printf '%s' '{"type":"result","is_error":false,"total_cost_usd":0.01,"result":"hi"}'
EOF
printf '#!/usr/bin/env bash\nexit 0\n' > "$w/ps"
chmod +x "$w/claude" "$w/ps"
printf '{ "version": 1, "ledger_path": "%s/api/ledger.json", "accounts": { "A": { "organization_id": "org-a", "cycle_id": "cycle-a", "cap_usd": "1.00", "key_id": "key-a", "reset_at": "2099-01-01T00:00:00Z"}}}\n' "$w" > "$w/api/config.json"
now="$(date +%s)"
printf '{ "version": 1, "accounts": { "A": { "organization_id": "org-a", "cycle_id": "cycle-a", "grant_usd": "2.00", "remaining_usd": "2.00", "reconciled_spent_usd": "0", "starts_at": %s, "expires_at": %s, "observed_at": %s, "source": "operator-console-snapshot", "exclusive_org": true, "discrepancy": false}}}\n' \
    "$((now - 1000))" "$((now + 3600))" "$now" > "$w/api/snapshot.json"
printf '{ "five_hour": { "utilization": 10 }, "seven_day": { "utilization": 10 } }\n' > "$w/api/native-cache.json"

call() {
    local label="$1" tools="$2" out rc left
    rm -f "$w/co/package.json" "$w/stub.log"
    export ANTHROPIC_API_KEY=$kv
    out="$(cd "$w/co" && HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=A HIMMEL_API_KEY_ID=key-a \
        HIMMEL_API_TOOLS="$tools" HIMMEL_API_CLAUDE_BIN="$w/claude" STUB_LOG="$w/stub.log" HIMMEL_API_FALLBACK=off \
        HIMMEL_API_CREDIT_CONFIG="$w/api/config.json" HIMMEL_API_CREDIT_SNAPSHOT="$w/api/snapshot.json" HIMMEL_API_CREDIT_STATE="$w/api/ledger.json" \
        HIMMEL_API_ALERT_DIR="$w/api/alerts" HIMMEL_FLEET_CAP=4 HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_FLEET_SLOTS="$w/api/slots" FLEET_PS_CMD="$w/ps" FLEET_PROC="$w/api" \
        CADENCE_USAGE_LEDGER="$w/api/bank-ledger" CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_CACHE="$w/api/native-cache.json" \
        bash "$repo/scripts/api-lane/claude-api.sh" -p "say hi" --model claude-haiku-5-5 --permission-mode plan --max-budget-usd 0.10 2>&1)"
    rc=$?
    if [ -e "$w/co/package.json" ]; then left="yes, $(wc -c < "$w/co/package.json" | tr -d ' ') bytes"; else left=no; fi
    echo "   $label call: exit $rc, claude ran: $([ -s "$w/stub.log" ] && echo yes || echo no), package.json left in the checkout: $left"
    if [ "$rc" -ne 0 ] || [ ! -s "$w/stub.log" ]; then printf '%s\n' "${out//"$w"/@}" | tail -n 3; bad="$bad $label-call-did-not-run"; fi
    [ "$left" = no ] || bad="$bad $label-stub-left"
}

echo "1. claude-api.sh from a git checkout with no package.json, with a claude that writes the empty stub"
call tool-free ""
call tool-granted Read

echo "2. the station pulse over a checkout whose root package.json is empty"
mkdir -p "$w/co/scripts/hooks" "$w/pulse"
cp scripts/hooks/run-hook-with-bash.js "$w/co/scripts/hooks/"
: > "$w/co/package.json"
node "$w/co/scripts/hooks/run-hook-with-bash.js" >/dev/null 2>"$w/node.err" </dev/null
echo "   node on a hook script there: exit $?, ERR_INVALID_PACKAGE_CONFIG: $(grep -q ERR_INVALID_PACKAGE_CONFIG "$w/node.err" && echo yes || echo no)"
grep -q ERR_INVALID_PACKAGE_CONFIG "$w/node.err" || bad="$bad node-not-broken"
printf '#!/usr/bin/env bash\nexit 0\n' > "$w/ok"
printf '#!/usr/bin/env bash\necho "$*" >> "%s/alerts"\n' "$w" > "$w/alert"
cat > "$w/git-stub" <<'EOF'
#!/usr/bin/env bash
case "$3" in rev-parse) echo aaa ;; esac
EOF
chmod +x "$w/ok" "$w/alert" "$w/git-stub"
: > "$w/alerts"
out="$(HIMMEL_TEST_FIXTURE=1 HIMMEL_STATE_HEALTH_ALLOW_DIR="$w" PULSE_REPO="$w/co" PULSE_STATE_DIR="$w/pulse" PULSE_ALERT="$w/alert" PULSE_GIT="$w/git-stub" \
    PULSE_SYNC="$w/ok" PULSE_OWED="$w/ok" PULSE_SWEEP="$w/ok" PULSE_USAGE="$w/ok" PULSE_CHIEF_LOAD="$w/ok" PULSE_FOCUS="$w/ok" PULSE_BOARD="$w/ok" \
    bash scripts/observability/station-state-pulse.sh run 2>&1)"
rc=$?
echo "   pulse exit code: $rc"
case "$out" in *"primary node is broken"*) echo "   pulse stderr: names the broken primary node" ;; *) echo "   pulse stderr: silent" ;; esac
alert="$(grep '^fail ' "$w/alerts" | head -n 1)"
if [ -n "$alert" ]; then echo "   alert call: fired, severity ${alert%% *}"; else echo "   alert call: none"; fi
[ "$rc" -ne 0 ] || bad="$bad pulse-passed-on-broken-node"
case "$alert" in *"primary node is broken"*) ;; *) bad="$bad pulse-silent" ;; esac

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
