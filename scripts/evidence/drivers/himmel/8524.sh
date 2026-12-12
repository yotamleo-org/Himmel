#!/usr/bin/env bash
# evidence: the state database is backed up, exported and rebuilt with zero differences, an edited exported row is named, and doctor check C131 FAILs on a stale export, an old backup, a broken chain and a lost database.
# not-shown: the station's own state database and bucket, and installing, arming or firing the hourly state-ledger unit pair
# not-shown: the state-ledger runner and its alert, the unarmed-cadence WARN and macOS; the cadence counts as armed through the doctor's systemctl override
set -u

CLI=scripts/state/himmel-state.mjs
if [ ! -f "$CLI" ]; then
    echo "setup: $CLI is absent"
    exit 2
fi
command -v node >/dev/null 2>&1 || { echo "setup: node is absent"; exit 2; }

w="$(mktemp -d "${TMPDIR:?}/ev-8524.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

export HIMMEL_TMP_ROOT="$w" DOCTOR_OBSERVABILITY_SKIP="1" HIMMEL_DOCTOR_SYSTEMCTL="true"
export HIMMEL_STATE_LEDGER_DIR="" HANDOVER_DIR="$w/noop"
unset DBUS_SESSION_BUS_ADDRESS
bad=""
out=""
rc=0

show() {
    printf '%s\n' "${1//$w/<fixture>}" | sed -E 's/[0-9]{4}-[0-9]{2}-[0-9]{2}(T[0-9:.]+Z)?|[0-9]{8}T[0-9]{6}Z/<time>/g'
}
state() {
    show "\$ himmel-state $*"
    out="$(node "$CLI" "$@" 2>&1)"
    rc=$?
    show "$out"
}
setup_state() { node "$CLI" "$@" >/dev/null 2>&1 || { echo "setup: himmel-state $1 failed"; exit 2; }; }
head_only() { "$@" >/dev/null 2>&1 || true; }
doctor() {
    echo "\$ himmel-doctor.sh --only C131"
    out="$(bash scripts/himmel-doctor.sh --root "$PWD" --no-color --only C131 2>&1 | grep -E 'C131|Summary')"
    show "$out"
}
want() {
    case "$out" in
        *"$2"*) ;;
        *) bad="$bad $1" ;;
    esac
}
ago() { date -u -d "$1 hours ago" +%Y-%m-%dT%H:%M:%SZ; }

empty_station() {
    rm -rf "${w:?}/home" "$w/db" "$w/bucket" "$w/noop"
    mkdir -p "$w/home" "$w/bucket" "$w/noop" || { echo "setup: no fixture directory"; exit 2; }
    export HOME="$w/home" HIMMEL_STATE_DB_DIR="$w/db" HIMMEL_BUCKET_DIR="$w/bucket"
    LEDGER="$w/bucket/state-ledger"
}
fixture() {
    empty_station
    setup_state "migrate"
    setup_state "enable"
}

echo "== 1. back up, export and rebuild =="
fixture
setup_state scope add prs:acme/widgets fixture-scope
setup_state roster confirm fixture-roster
state backup
want backup "backed up to"
state export "$LEDGER"
want export "exported "
state rebuild "$LEDGER"
{ [ "$rc" -eq 0 ] && case "$out" in *"zero differences"*) true ;; *) false ;; esac; } || bad="$bad zero-diff"
doctor
want healthy "0 FAIL"
want healthy-export "OK   C131-state-export"

echo
echo "== 2. one exported row edited: rebuild names it =="
for c in "$LEDGER"/events-*.jsonl; do
    [ -f "$c" ] && sed '4s/"hash":"[0-9a-f]\{8\}/"hash":"00000000/' "$c" >"$c.new" && mv "$c.new" "$c"
    break
done
state rebuild "$LEDGER"
{ [ "$rc" -ne 0 ] && case "$out" in *"export row 4 "*"the row was edited"*) true ;; *) false ;; esac; } || bad="$bad edited-row-named"

echo
echo "== 3. doctor FAIL: events three hours old, never exported =="
empty_station ""
HIMMEL_STATE_NOW="$(ago 3)" setup_state "migrate"
HIMMEL_STATE_NOW="$(ago 3)" setup_state "enable"
head_only node "$CLI" "backup"
doctor
want stale-export "FAIL C131-state-export: the export lags the database by"

echo
echo "== 4. doctor FAIL: newest backup three hours old =="
fixture
head_only node "$CLI" export "$LEDGER"
HIMMEL_STATE_NOW="$(ago 3)" head_only node "$CLI" "backup"
doctor
want old-backup "FAIL C131-state-backup: the newest state database backup is"

echo
echo "== 5. doctor FAIL: an event row edited in the database =="
fixture
head_only node "$CLI" export "$LEDGER"
head_only node "$CLI" "backup"
head_only node scripts/state/tests/break-chain.mjs "$w/db/himmel-state.db"
doctor
want broken-chain "FAIL C131-state-chain: the event chain is broken at event 2"

echo
echo "== 6. doctor FAIL: database removed, last exported event is not a disable =="
fixture
head_only node "$CLI" export "$LEDGER"
head_only node "$CLI" "backup"
rm -f "$w/db/himmel-state.db" "$w/db/himmel-state.db-wal" "$w/db/himmel-state.db-shm"
doctor
want lost-database "FAIL C131-state-db: the state database is missing and its export ends at event"

echo
if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
