#!/usr/bin/env bash
# evidence: a merged GO step recorded by go_step_record exports with a derived-key marker and rebuilds with zero differences, while a secret-shaped note on the same kind of row still stops the export.
# verify: fix
# mutate: scripts/state/ledger.mjs::const goDerived = (r, body) =>
# not-shown: the station's own state database and bucket, and the hourly state-ledger unit and doctor check C131 firing on them (https://nodejs.org/api/sqlite.html)
set -u

CLI=scripts/state/himmel-state.mjs
[ -f "$CLI" ] || { echo "setup: $CLI is absent"; exit 2; }
command -v node >/dev/null 2>&1 || { echo "setup: node is absent"; exit 2; }
# shellcheck source=scripts/lib/go-step-record.sh
. scripts/lib/go-step-record.sh || { echo "setup: the GO step recorder is absent"; exit 2; }

w="$(mktemp -d "${TMPDIR:?}/ev-13201.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HIMMEL_TMP_ROOT="$w"
unset HIMMEL_GO_STEP_OFF
head40=0123456789abcdef0123456789abcdef01234567
bad=""
out=""
rc=0

show() {
    printf '%s\n' "${1//$w/<fixture>}" | sed -E 's/[0-9]{4}-[0-9]{2}-[0-9]{2}(T[0-9:.]+Z)?/<time>/g'
}
state() {
    show "\$ himmel-state $*"
    out="$(node "$CLI" "$@" 2>&1)"
    rc=$?
    show "$out"
}
fixture() {
    rm -rf "${w:?}/home" "$w/db" "$w/ledger"
    mkdir -p "$w/home" || { echo "setup: no fixture directory"; exit 2; }
    export HOME="$w/home" HIMMEL_STATE_DB_DIR="$w/db"
    node "$CLI" migrate >/dev/null 2>&1 || { echo "setup: migrate failed"; exit 2; }
    node "$CLI" enable >/dev/null 2>&1 || { echo "setup: enable failed"; exit 2; }
}

echo "== 1. a merged GO step exports and rebuilds =="
fixture
go_step_record PROJ-1 7 "$head40" merged
state export "$w/ledger"
[ "$rc" -eq 0 ] || bad="$bad export"
line="$(grep -h '"kind":"pr.go_step"' "$w"/ledger/events-*.jsonl 2>/dev/null)"
case "$line" in
    *'"source_key":{"derived":"go-step"}'*) echo 'the pr.go_step line carries the marker {"derived":"go-step"}' ;;
    *) bad="$bad marker" ;;
esac
state rebuild "$w/ledger"
{ [ "$rc" -eq 0 ] && case "$out" in *"zero differences"*) true ;; *) false ;; esac; } || bad="$bad zero-diff"

echo
echo "== 2. control: a secret-shaped note on the same kind of row =="
fixture
note="token gh$(printf 'p_')$(printf 'driver' | sha256sum | cut -c1-36)"
node "$CLI" go-step set PROJ-1 7 "$head40" merged "$note" --source-key "go-merged-7-$head40" >/dev/null 2>&1 ||
    { echo "setup: the GO step was not recorded"; exit 2; }
state export "$w/ledger"
[ "$rc" -eq 4 ] || bad="$bad secret-stops"
[ -z "$(ls "$w/ledger" 2>/dev/null)" ] || bad="$bad nothing-written"

echo
if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
