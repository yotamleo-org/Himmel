#!/usr/bin/env bash
# evidence: every station config write leaves a state database event, a deleted or hand-edited config file raises one config.drift until accept writes config.ack, doctor check C74 FAILs on a missing file and WARNs on drift and on a stale watcher, and a planted secret value is in no event body.
# not-shown: the station's own config and state database, the Telegram poller that hosts the watcher, the real alert sink and macOS; alerts go to a stub
set -u

CLI=scripts/state/himmel-state.mjs
CA=scripts/lib/config-audit.sh
command -v node >/dev/null 2>&1 || { echo "setup: node is absent"; exit 2; }
[ -f "$CA" ] || { echo "setup: $CA is absent"; exit 2; }

w="$(mktemp -d "${TMPDIR:?}/ev-8526.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

unset DBUS_SESSION_BUS_ADDRESS CLAUDE_SESSION_ID CLAUDE_CODE_SESSION_ID HIMMEL_CONFIG_AUDIT_PENDING_MS BRIDGE_ROOT
export HIMMEL_SECRETS_KEYRING=off HIMMEL_TEST_FIXTURE=1 HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_CONFIG_AUDIT_REREAD_MS=0
export HIMMEL_TMP_ROOT="$w" DOCTOR_OBSERVABILITY_SKIP=1 HIMMEL_DOCTOR_SYSTEMCTL=true
bad=""
out=""

show() {
    printf '%s\n' "${1//$w/<fixture>}" | sed -E 's/[0-9]{4}-[0-9]{2}-[0-9]{2}(T[0-9:.]+Z)?|[0-9]{8}T[0-9]{6}Z(-[0-9a-f]{4})?/<time>/g; s/[0-9a-f]{64}/<sha>/g'
}
want() {
    case "$out" in
        *"$2"*) ;;
        *) bad="$bad $1" ;;
    esac
}
refuse() {
    case "$out" in
        *"$2"*) bad="$bad $1" ;;
    esac
}
events() {
    echo "\$ events $*"
    out="$(node -e '
const { DatabaseSync } = require("node:sqlite");
const db = new DatabaseSync(process.argv[1] + "/himmel-state.db", { readOnly: true });
for (const r of db.prepare("SELECT id, kind, subject, body FROM events WHERE kind LIKE ? ORDER BY id").all(process.argv[2])) console.log(r.id, r.kind, r.subject, r.body);
' "$w/db" 'config.%' 2>&1 | grep -E "$1")"
    show "$out"
}
doctor() {
    echo "\$ himmel-doctor.sh --only C74"
    out="$(bash scripts/himmel-doctor.sh --root "$PWD" --no-color --only C74 2>&1 | grep -E 'C74-config-(missing|drift|watch)')"
    show "$out"
}
station() {
    rm -rf "${w:?}/home" "$w/db" "$w/clone"
    export HOME="$w/home" HIMMEL_STATE_DB_DIR="$w/db" HIMMEL_CONFIG_DIR="$w/home/.himmel"
    export HIMMEL_CONFIG_AUDIT_ENV_FILE="$w/clone/.env" HIMMEL_DOCTOR_ENV_FILE="$w/clone/.env" HIMMELCTL_CACHE_DIR="$w/nocache"
    export HIMMEL_CONFIG_ALERT_CMD="$w/alert-cmd"
    CFG="$HIMMEL_CONFIG_DIR/config.json"
    mkdir -p "$HIMMEL_CONFIG_DIR" "$w/clone" "$HOME/.claude"
    : >"$w/alerts.log"
    # shellcheck disable=SC2016 # $1 belongs to the generated stub
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$1" >> "%s"\n' "$w/alerts.log" >"$w/alert-cmd"
    chmod +x "$w/alert-cmd"
    printf '{"version":1,"policy":{"HIMMEL_FLEET_CAP":"40","ARMAUTOMERGE":"on"}}\n' >"$CFG"
    printf 'HANDOVER_DIR=%s\n' "$w/handovers" >"$HIMMEL_CONFIG_DIR/himmel.conf"
    printf 'JIRA_API_TOKEN=%s\n' "${SECRET:-token}" >"$w/clone/.env"
    node "$CLI" migrate >/dev/null 2>&1 || true
    node "$CLI" enable >/dev/null 2>&1 || true
    bash "$CA" watch >/dev/null 2>&1 || true
}
watch() { bash "$CA" watch >/dev/null 2>&1 || true; }

echo "== 1. delete config.json: one config.drift, and doctor FAILs until the file is back =="
station
cp "$CFG" "$w/config.keep"
rm -f "$CFG"
echo "\$ rm ~/.himmel/config.json; config-audit.sh watch (twice)"
watch; watch
events 'config.drift'
want delete-drift '"reason":"unrecorded"'
want delete-absent '"observed":"absent"'
refuse delete-no-sha '"sha":"'
[ "$(printf '%s\n' "$out" | grep -c config.drift)" -eq 1 ] || bad="$bad delete-one-row"
doctor
want delete-fail "FAIL C74-config-keys: a watched config file is missing: config.json"
cp "$w/config.keep" "$CFG"
echo "\$ the file put back"
doctor
refuse back-no-fail "FAIL C74-config-keys: a watched config file is missing"
want back-warn "WARN C74-config-keys: config changed outside config-audit"

echo
echo "== 2. a wired write: one config.write, one config.applied, no drift =="
station
id="$(bash "$CA" pre "$CFG" --script evidence 2>/dev/null)"
printf '{"version":1,"policy":{"HIMMEL_FLEET_CAP":"8","ARMAUTOMERGE":"on"}}\n' >"$CFG"
bash "$CA" post "$id" "$CFG" write --script evidence >/dev/null 2>&1
echo "\$ config-audit.sh pre, write, post, watch"
watch
events 'config\.(write|applied|drift)'
want wired-write '"script":"evidence"'
[ "$(printf '%s\n' "$out" | grep -c ' config.write ')" -eq 1 ] || bad="$bad wired-one-write"
refuse wired-no-drift " config.drift "

echo
echo "== 3. a hand edit of .policy: one drift, WARN until accept writes config.ack, then OK =="
station
printf '{"version":1,"policy":{"HIMMEL_FLEET_CAP":"6","ARMAUTOMERGE":"on"}}\n' >"$CFG"
echo "\$ edit config.json by hand; config-audit.sh watch (twice)"
watch; watch
events 'config\.drift'
want hand-drift '"reason":"unrecorded"'
doctor
want hand-warn "WARN C74-config-keys: config changed outside config-audit and not yet accepted: config.json (unrecorded)"
echo "\$ config-audit.sh accept"
out="$(bash "$CA" accept 2>&1)"
show "$out"
want accepted "result=accepted"
events 'config\.ack'
want ack-row '"reason":"accept"'
doctor
want accepted-ok "OK   C74-config-keys: no unacknowledged config drift"

echo
echo "== 4. a write that never reached its rename is write-not-applied =="
station
bash "$CA" pre "$CFG" --script evidence-crash >/dev/null 2>&1
echo "\$ config-audit.sh pre (no rename, no post); watch"
HIMMEL_CONFIG_AUDIT_PENDING_MS=0 watch
events 'config\.drift'
want crash-reason '"reason":"write-not-applied"'
refuse crash-not-unrecorded '"reason":"unrecorded"'

echo
echo "== 5. a watcher pass over five minutes old WARNs and names it =="
station
touch -d '10 minutes ago' "$HIMMEL_CONFIG_DIR/state/config-audit/last-pass"
doctor
want stale-watch "WARN C74-config-keys: the config watcher's last pass was 10 minutes ago"

echo
echo "== 6. a planted secret value is in no event body =="
SECRET="PLANTED-$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')"
station
id="$(bash "$CA" pre "$CFG" --script evidence-secret 2>/dev/null)"
printf '{"version":1,"policy":{"HIMMEL_FLEET_CAP":"%s"}}\n' "$SECRET" >"$CFG"
bash "$CA" post "$id" "$CFG" write --script evidence-secret >/dev/null 2>&1
rm -f "$HIMMEL_CONFIG_DIR/himmel.conf"
watch
bash "$CA" accept >/dev/null 2>&1
events '.'
case "$out" in *config.write*config.drift*) ;; *) bad="$bad secret-events-missing" ;; esac
echo "\$ grep -rl <planted value> events and database files"
hits="$(grep -rlF -- "$SECRET" "$w/db" 2>/dev/null)"
planted="$(grep -cF -- "$SECRET" "$w/clone/.env")"
echo "planted in the sandbox .env: $planted line(s); database files holding it: ${hits:-none}"
{ [ "$planted" -ge 1 ] && [ -z "$hits" ]; } || bad="$bad secret-in-db"
case "$out" in *"$SECRET"*) bad="$bad secret-in-event" ;; esac
unset SECRET

echo
if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
