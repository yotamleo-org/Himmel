#!/usr/bin/env bash
# evidence: a settings write leaves one event in the state database and no drift, a deleted settings file leaves one drift event and a failing doctor check, and putting it back and accepting it clears both; no event holds a value.
# verify: fix
# mutate: scripts/state/config-audit-events.mjs::if (row.sha === sha) return null;
# not-shown: the Telegram bridge that runs the watcher every minute and sends the alert (here the watcher is run by hand and its alert goes to a file), a station's own database, a database that is absent, disabled, broken or locked by another writer (https://www.sqlite.org/wal.html), a write that dies before its rename, the secrets file of the clone (the value here is in the station settings file), and macOS
set -u
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
repo="$PWD"
[ -f "$repo/scripts/lib/config-audit.sh" ] || { echo "setup: no config-audit at this ref"; exit 2; }
command -v node >/dev/null 2>&1 || { echo "setup: node is absent"; exit 2; }
base="$(cd "${TMPDIR:?}" && pwd -P)" || { echo "setup: no scratch root"; exit 2; }
w="$(mktemp -d "$base/ev-8526.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/h/station" "$w/claude" || { echo "setup: no fixture folders"; exit 2; }

dbdir="$w/h/state-db"
export HOME="$w/h" HIMMEL_TMP_ROOT="$w" HIMMEL_STATE_DB_DIR="$dbdir"
export HIMMEL_CONFIG_DIR="$w/h/station" HIMMEL_CONFIG_AUDIT_ENV_FILE="$w/none" HIMMEL_DOCTOR_ENV_FILE="$w/none"
export HIMMEL_POLICY_FOLLOWS_HOME="1" HIMMELCTL_CACHE_DIR="$w/no-cache" HIMMEL_TEST_FIXTURE="1" HIMMEL_CONFIG_AUDIT_REREAD_MS="0"
export HIMMEL_CONFIG_ALERT_CMD="$w/alert" CLAUDE_DIR="$w/claude" DOCTOR_OBSERVABILITY_SKIP="1"
cfg="$w/h/station/config.json"
conf="$w/h/station/himmel.conf"
printf '#!/usr/bin/env bash\necho alert >> "%s/alerts"\n' "$w" > "$w/alert"
chmod +x "$w/alert"
: > "$w/alerts"
bad=""

audit() { bash "$repo/scripts/lib/config-audit.sh" "$@" 2>/dev/null; }
query() {
    SQL="$1" ARG="$2" DBFILE="$dbdir/himmel-state.db" node --no-warnings -e '
        const { DatabaseSync } = require("node:sqlite");
        const db = new DatabaseSync(process.env.DBFILE, { readOnly: true });
        console.log(db.prepare(process.env.SQL).get(process.env.ARG).n);'
}
count() { query "SELECT count(*) AS n FROM events WHERE kind = ?" "$1"; }
save() {
    node -e 'require(process.argv[1]).update((d) => { d.reports = { report_day: process.argv[3] }; }, { file: process.argv[2], reason: "evidence" });' \
        "$repo/scripts/himmelctl/lib/luna-config.js" "$cfg" "$1" 2>/dev/null || fail "the settings write itself failed"
}
doctor() { bash "$repo/scripts/himmel-doctor.sh" --root "$repo" --no-color --only C74 2>/dev/null | sed -n 's/^\([A-Z]*\) *\(C74-config-[a-z]*\):.*/\2 \1/p' | grep -E "missing|drift" | sort | tr '\n' ' '; }
step() {
    local got
    got="write=$(count config.write) drift=$(count config.drift) ack=$(count config.ack) doctor: $(doctor)"
    echo "$1"
    echo "   $got"
    [ "$got" = "write=$2 drift=$3 ack=$4 doctor: $5" ] || bad="$bad [$1]"
}
good="C74-config-drift OK C74-config-missing OK "

node --no-warnings "$repo/scripts/state/himmel-state.mjs" enable >/dev/null 2>&1 || { echo "setup: the state database cannot be enabled"; exit 2; }
save local
audit watch || fail "the first pass of the watcher failed"
step "1. himmelctl saves a setting, the watcher passes" 1 0 0 "$good"

cp "$cfg" "$w/kept"
rm -f "$cfg"
audit watch || fail "the first deletion watch failed"
audit watch || fail "the second deletion watch failed"
step "2. the file is deleted, the watcher passes twice" 1 1 0 "C74-config-drift WARN C74-config-missing FAIL "
sent="$(wc -l < "$w/alerts" | tr -d ' ')"
echo "   alerts sent: $sent"
[ "$sent" = 1 ] || bad="$bad [one alert]"

cp "$w/kept" "$cfg"
step "3. the file is put back" 1 1 0 "C74-config-drift WARN C74-config-missing OK "

audit accept >/dev/null || fail "accept failed"
audit watch || fail "the watch after accept failed"
step "4. the operator accepts, the watcher passes" 1 1 1 "$good"

echo 'HANDOVER_DIR=planted' > "$conf"
audit watch
echo 'HANDOVER_DIR=planted2' > "$conf"
audit watch
held="$(query "SELECT count(*) AS n FROM events WHERE instr(body, ?) > 0" planted)"
named="$(query "SELECT count(*) AS n FROM events WHERE instr(body, ?) > 0" HANDOVER_DIR)"
echo "5. a value is written and then changed by hand: events that name its key: $named, events that hold the value: $held"
[ "$named" -gt 0 ] && [ "$held" = 0 ] || bad="$bad [value in an event]"

[ -z "$bad" ] || fail "$bad"
echo "EVIDENCE-CLAIM holds"
