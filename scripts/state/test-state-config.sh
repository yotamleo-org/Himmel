#!/usr/bin/env bash
# Promise: every station config write leaves an event row, drift the watcher sees raises one config.drift, accept acknowledges it, and no value reaches an event body.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
if [ "$(uname -s)" != Linux ]; then
  echo "SKIP - the state DB needs flock and /proc (Linux)"
  exit 0
fi
command -v node >/dev/null 2>&1 || { echo "SKIP - node is not installed"; exit 0; }

CLI="$REPO/scripts/state/himmel-state.mjs"
CA="$REPO/scripts/lib/config-audit.sh"
CJS="$REPO/scripts/lib/config-audit.cjs"
DUMP="$REPO/scripts/state/tests/events-dump.mjs"
PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); echo "PASS $1"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL $1"; }
eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2', got '$3')"; fi; }
has() { case "$3" in *"$2"*) pass "$1" ;; *) fail "$1 -- missing '$2' in: $3" ;; esac; }
lacks() { case "$3" in *"$2"*) fail "$1 -- found '$2'" ;; *) pass "$1" ;; esac; }

BASE="$(node -p 'require("os").userInfo().homedir')/himmel_tmp"
mkdir -p "$BASE"
T=""
trap '[ -z "$T" ] || rm -rf "$T"' EXIT
unset DBUS_SESSION_BUS_ADDRESS HIMMEL_STATE_NOW HIMMEL_CONFIG_AUDIT_PENDING_MS BRIDGE_ROOT HIMMEL_CONFIG_AUDIT_DIR CLAUDECODE CLAUDE_SESSION_ID CLAUDE_CODE_SESSION_ID
export HIMMEL_SECRETS_KEYRING=off HIMMEL_TEST_FIXTURE=1 HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_CONFIG_AUDIT_REREAD_MS=0

sha() { sha256sum "$1" | cut -d' ' -f1; }
ev() { node "$DUMP" "$T/db" "$@"; }
nev() { ev "$1" | wc -l | tr -d ' '; }
alerts() { wc -l < "$T/alerts.log" | tr -d ' '; }

fresh() {
  [ -z "$T" ] || rm -rf "$T"
  T="$(mktemp -d "$BASE/state-config.XXXXXX")" || exit 1
  export HOME="$T/home" HIMMEL_TMP_ROOT="$T" HIMMEL_STATE_DB_DIR="$T/db" HIMMEL_CONFIG_DIR="$T/home/.himmel"
  export HIMMEL_CONFIG_AUDIT_ENV_FILE="$T/clone/.env" HIMMEL_DOCTOR_ENV_FILE="$T/clone/.env" HIMMELCTL_CACHE_DIR="$T/no-cache"
  export HIMMEL_CONFIG_ALERT_CMD="$T/alert-cmd"
  CFG="$HIMMEL_CONFIG_DIR/config.json"
  STATE="$HIMMEL_CONFIG_DIR/state/config-audit"
  mkdir -p "$HIMMEL_CONFIG_DIR" "$T/clone" "$HOME/.claude"
  : > "$T/alerts.log"
  # shellcheck disable=SC2016 # $1 belongs to the generated stub
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$1" >> "%s"\n' "$T/alerts.log" > "$T/alert-cmd"
  chmod +x "$T/alert-cmd"
  printf '{"version":1,"policy":{"HIMMEL_FLEET_CAP":"40","ARMAUTOMERGE":"on"}}\n' > "$CFG"
  printf 'HANDOVER_DIR=%s\n' "$T/handovers" > "$HIMMEL_CONFIG_DIR/himmel.conf"
  printf 'JIRA_API_TOKEN=%s\n' "${SECRET:-token}" > "$T/clone/.env"
  node "$CLI" migrate >/dev/null 2>&1 || echo "setup: migrate failed"
  node "$CLI" enable >/dev/null 2>&1 || echo "setup: enable failed"
  bash "$CA" watch >/dev/null 2>&1
}

echo "== 1. a wired write leaves one config.write and one config.applied, and no drift =="
fresh
old="$(sha "$CFG")"
id="$(bash "$CA" pre "$CFG" --script wire-test)"
printf '{"version":1,"policy":{"HIMMEL_FLEET_CAP":"8","ARMAUTOMERGE":"on","NEWKEY":"x"}}\n' > "$CFG"
bash "$CA" post "$id" "$CFG" write --script wire-test >/dev/null
new="$(sha "$CFG")"
bash "$CA" watch >/dev/null 2>&1
eq "1 one config.write event" 1 "$(nev config.write)"
w="$(ev config.write)"
has "1 the write names the sha before" "\"sha_before\":\"$old\"" "$w"
has "1 the write names its backup" "\"backup\":\"$STATE/backups/$id\"" "$w"
has "1 the write names its script" '"script":"wire-test"' "$w"
has "1 the write names the keys, never values" '"policy.HIMMEL_FLEET_CAP"' "$w"
eq "1 one config.applied event" 1 "$(nev config.applied)"
a="$(ev config.applied)"
has "1 the applied row names the sha after" "\"sha_after\":\"$new\"" "$a"
has "1 the applied row names the added key" '"keys_added":["policy.NEWKEY"]' "$a"
eq "1 no drift" 0 "$(nev config.drift)"
eq "1 no alert" 0 "$(alerts)"
has "1 the record holds the sha after" "\"sha\":\"$new\"" "$(node "$CLI" config status)"

echo "== 2. a write whose rename never happened is write-not-applied =="
fresh
before="$(sha "$CFG")"
export HIMMEL_CONFIG_AUDIT_PENDING_MS=0
bash "$CA" pre "$CFG" --script crash-test >/dev/null
bash "$CA" watch >/dev/null 2>&1
eq "2 one config.drift event" 1 "$(nev config.drift)"
d="$(ev config.drift)"
has "2 its reason is write-not-applied" '"reason":"write-not-applied"' "$d"
has "2 it names the sha it saw" "\"sha\":\"$before\"" "$d"
lacks "2 never unrecorded" '"reason":"unrecorded"' "$d"
bash "$CA" watch >/dev/null 2>&1
eq "2 a second pass adds nothing" 1 "$(nev config.drift)"
unset HIMMEL_CONFIG_AUDIT_PENDING_MS
fresh
bash "$CA" pre "$CFG" --script crash-test >/dev/null
bash "$CA" watch >/dev/null 2>&1
eq "2 control: a write still inside its grace window raises nothing" 0 "$(nev config.drift)"

echo "== 3. a missing file is one unrecorded drift with no sha =="
fresh
cp "$CFG" "$T/config.json.keep"
rm -f "$CFG"
bash "$CA" watch >/dev/null 2>&1
eq "3 one config.drift event" 1 "$(nev config.drift)"
d="$(ev config.drift)"
has "3 its reason is unrecorded" '"reason":"unrecorded"' "$d"
has "3 it saw the file absent" '"observed":"absent"' "$d"
lacks "3 it carries no sha" '"sha":"' "$d"
has "3 the subject names the file" 'file:config.json' "$d"
bash "$CA" watch >/dev/null 2>&1
eq "3 a second pass adds nothing" 1 "$(nev config.drift)"
eq "3 the operator is alerted once" 1 "$(alerts)"
has "3 the alert offers /config restore" '/config restore' "$(cat "$T/alerts.log")"
has "3 status lists the missing file" '"missing":[{"path"' "$(node "$CLI" config status)"

echo "== 4. a hand edit is one unrecorded drift, and accept writes config.ack =="
fresh
printf '{"version":1,"policy":{"HIMMEL_FLEET_CAP":"8","ARMAUTOMERGE":"on"}}\n' > "$CFG"
edited="$(sha "$CFG")"
bash "$CA" watch >/dev/null 2>&1
bash "$CA" watch >/dev/null 2>&1
eq "4 one config.drift event across two passes" 1 "$(nev config.drift)"
d="$(ev config.drift)"
has "4 its reason is unrecorded" '"reason":"unrecorded"' "$d"
has "4 it names the sha it saw" "\"sha\":\"$edited\"" "$d"
eq "4 the operator is alerted once" 1 "$(alerts)"
acks="$(nev config.ack)"
out="$(bash "$CA" accept 2>&1)"
has "4 accept succeeds" 'result=accepted' "$out"
eq "4 accept wrote one more config.ack" $((acks + 1)) "$(nev config.ack)"
k="$(ev config.ack | tail -n 1)"
has "4 the ack names the accepted sha" "\"sha\":\"$edited\"" "$k"
has "4 the ack says accept" '"reason":"accept"' "$k"
bash "$CA" watch >/dev/null 2>&1
eq "4 no new drift after accept" 1 "$(nev config.drift)"

echo "== 5. the same entrypoints from node (config-audit.cjs) =="
fresh
node -e '
const fs = require("fs"); const c = require(process.argv[1]); const f = process.argv[2];
const id = c.pre(f, "cjs-test");
fs.writeFileSync(f, JSON.stringify({ version: 1, policy: { HIMMEL_FLEET_CAP: "9" } }) + "\n");
c.post(id, f, "write", "cjs-test");
' "$CJS" "$CFG"
eq "5 cjs: one config.write" 1 "$(nev config.write)"
has "5 cjs: it names its script" '"script":"cjs-test"' "$(ev config.write)"
eq "5 cjs: one config.applied" 1 "$(nev config.applied)"

echo "== 6. a disabled or absent database costs a writer nothing and says nothing =="
fresh
node "$CLI" disable >/dev/null 2>&1
id="$(bash "$CA" pre "$CFG" --script off-test 2>"$T/err")"
bash "$CA" post "$id" "$CFG" write --script off-test 2>>"$T/err" >/dev/null
eq "6 disabled: no config event" 0 "$(( $(nev config.write) + $(nev config.applied) ))"
eq "6 disabled: nothing on stderr" "" "$(cat "$T/err")"
rm -rf "$T/db"
id="$(bash "$CA" pre "$CFG" --script none-test 2>"$T/err")"
bash "$CA" post "$id" "$CFG" write --script none-test 2>>"$T/err" >/dev/null
bash "$CA" watch 2>>"$T/err" >/dev/null
eq "6 absent: nothing on stderr" "" "$(cat "$T/err")"
case "$id" in [0-9]*T[0-9]*Z-*) pass "6 absent: pre still prints its backup id" ;; *) fail "6 absent: pre printed '$id'" ;; esac

echo "== 7. no secret value reaches the database =="
SECRET="PLANTED-$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')"
fresh
printf 'HANDOVER_DIR=%s\nJIRA_BASE_URL=https://%s.example\n' "$T/handovers" "$SECRET" > "$HIMMEL_CONFIG_DIR/himmel.conf"
bash "$CA" watch >/dev/null 2>&1
for f in "$CFG" "$HIMMEL_CONFIG_DIR/himmel.conf" "$T/clone/.env"; do
  id="$(bash "$CA" pre "$f" --script secret-test)"
  printf '\nSECOND_KEY=%s\n' "$SECRET" >> "$f" 2>/dev/null
  bash "$CA" post "$id" "$f" write --script secret-test >/dev/null 2>&1
done
printf '{"version":1,"policy":{"HIMMEL_FLEET_CAP":"%s"}}\n' "$SECRET" > "$CFG"
bash "$CA" watch >/dev/null 2>&1
rm -f "$HIMMEL_CONFIG_DIR/himmel.conf"
bash "$CA" watch >/dev/null 2>&1
bash "$CA" accept >/dev/null 2>&1
all="$(ev)"
has "7 control: the plant is in the sandbox .env" "$SECRET" "$(cat "$T/clone/.env")"
has "7 control: the events exist" 'config.write' "$all"
has "7 control: a drift event exists" 'config.drift' "$all"
lacks "7 no event body holds the planted value" "$SECRET" "$all"
lacks "7 the record holds no planted value" "$SECRET" "$(node "$CLI" config status)"
eq "7 no database file holds the planted value" "" "$(grep -rlF -- "$SECRET" "$T/db" 2>/dev/null)"

echo "== 8. the export rebuilds with zero differences =="
fresh
id="$(bash "$CA" pre "$CFG" --script rebuild-test)"
printf '{"version":1,"policy":{"HIMMEL_FLEET_CAP":"3"}}\n' > "$CFG"
bash "$CA" post "$id" "$CFG" write --script rebuild-test >/dev/null
rm -f "$HIMMEL_CONFIG_DIR/himmel.conf"
bash "$CA" watch >/dev/null 2>&1
mkdir -p "$T/ledger"
if node "$CLI" export "$T/ledger" >"$T/export.out" 2>&1; then
  node "$CLI" rebuild "$T/ledger" >"$T/rebuild.out" 2>&1
  eq "8 rebuild exits 0" 0 "$?"
  has "8 zero differences" 'zero differences' "$(cat "$T/rebuild.out")"
  has "8 config_files was compared" 'config_files' "$(cat "$T/rebuild.out")"
else
  fail "8 export failed: $(head -n 3 "$T/export.out")"
fi

echo "== 9. a restore records what it wrote and leaves no write pending =="
fresh
id="$(bash "$CA" pre "$CFG" --script restore-test)"
printf '{"version":1,"policy":{"HIMMEL_FLEET_CAP":"5"}}\n' > "$CFG"
bash "$CA" post "$id" "$CFG" write --script restore-test >/dev/null
printf 'HANDOVER_DIR=%s\nEXTRA=1\n' "$T/other" > "$HIMMEL_CONFIG_DIR/himmel.conf"
bash "$CA" restore "$id" --file himmel.conf --yes >"$T/restore.out" 2>&1
has "9 the restore ran" 'result=restored' "$(cat "$T/restore.out")"
eq "9 the restore added no config.write" 1 "$(nev config.write)"
eq "9 the restore added one config.applied for himmel.conf" 2 "$(nev config.applied)"
has "9 it names the restored file" 'file:himmel.conf' "$(ev config.applied | tail -n 1)"
export HIMMEL_CONFIG_AUDIT_PENDING_MS=0
bash "$CA" watch >/dev/null 2>&1
unset HIMMEL_CONFIG_AUDIT_PENDING_MS
eq "9 no drift after the restore" 0 "$(nev config.drift)"

echo "state-config: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
