#!/usr/bin/env bash
# Promise: ready-check.sh prints the same lines and exits the same whether its CR-ledger readers see the
# whole ledger or only the prefiltered rows, so a lossy prefilter would flip a verdict and fail here.
# shellcheck disable=SC2015,SC2016,SC2034,SC2153,SC2154,SC2329
KP=HIMMEL
set -uo pipefail
# shellcheck source=tests/testlib-ready-check.sh
. "$(cd "$(dirname "$0")" && pwd)/tests/testlib-ready-check.sh"

BR=feat/"$kpl"-100-thing

row() { printf '%s\n' "$1" >> "$LEDGER"; }
scen_reading() { row '{"kind":"avail","ts":"t","branch":"'"$BR"'","head":"'"$SHA"'","model":"gemini","status":"ok","artifact":"diff","perspective":"off"}'; }
scen_malformed() { scen_reading; row '{"kind":"avail","head":'; row 'not json at all'; row '[1,2'; row '{"kind":"amend","target_head":"'"$SHA"'"'; }
scen_crlf() { scen_reading; sed 's/$/\r/' "$LEDGER" > "$LEDGER.crlf" && mv "$LEDGER.crlf" "$LEDGER"; }
scen_missing_ledger() { rm -f "$LEDGER"; }
scen_other_heads() {
    local i h
    scen_reading
    for i in 1 2 3 4 5 6 7 8 9; do
        h=$(printf "$i%.0s" $(seq 1 40))
        row '{"kind":"avail","ts":"t","branch":"other-'"$i"'","head":"'"$h"'","model":"claude","status":"ok"}'
    done
}
scen_lineage() {
    scen_reading
    row '{"kind":"lineage","ts":"t","branch":"'"$BR"'","source":"t3:w1","model":"gpt-6.2-sol","family":"openai","kind_of":"model","actor":"launcher"}'
}
SCENARIOS="reading malformed crlf missing_ledger other_heads lineage"

run_with() {
    local rc=0 o
    o=$(READY_CHECK_LEDGER_PREFILTER="$1" RUN_SCRIPT="$2" run 2>&1) || rc=$?
    printf '%s\nrc=%s\n' "$o" "$rc"
}

differential() {
    local bad=0 s a b
    DIFFERED=""
    for s in ${2:-$SCENARIOS}; do
        reset_stubs
        "scen_$s"
        a=$(run_with 0 "$SCRIPT")
        b=$(run_with 1 "$1")
        [ "$a" = "$b" ] || { bad=$((bad + 1)); DIFFERED="$DIFFERED $s"; }
    done
    return "$bad"
}

rc=0; differential "$SCRIPT" || rc=$?
check "differential: every scenario prints the same lines and exit code with the prefilter on" "$rc" "0"
[ -z "$DIFFERED" ] || echo "  differed:$DIFFERED"

reset_stubs; scen_reading
contains "differential: the reading is a real case, the run names it" "$(run_with 1 "$SCRIPT")" "gemini"

lossy="$HERE/.ready-check-lossy.$$.fixture"
lossy2="$HERE/.ready-check-lossy2.$$.fixture"
trap 'rm -f "$lossy" "$lossy2"; rm -rf "$tmp"' EXIT
sed -e 's/^        pargs+=(-e "$q".*$/        pargs+=(-e "${p}x")/' "$SCRIPT" > "$lossy"
sed -e 's/row?.kind === "lineage") rows.push(row)/row?.kind === "lineagex") rows.push(row)/' "$SCRIPT" > "$lossy2"
for copy in "$lossy" "$lossy2"; do
    cmp -s "$SCRIPT" "$copy" && { echo "FAIL - RED control: a lossy copy equals the script"; fails=$((fails + 1)); }
done

rc=0; differential "$lossy" "reading" || rc=$?
check "RED control: a prefilter that drops every row fails the differential" "$((rc > 0))" "1"
rc=0; differential "$lossy2" "lineage" || rc=$?
check "RED control: a lane gate that drops the lineage rows fails the differential" "$((rc > 0))" "1"

pin="$tmp/pin.jsonl"
(cd "$REPO" && CR_LEDGER="$pin" bash "$HERE/../../cr/ledger-append.sh" avail --branch "feat/x-100" --head "$SHA" --model codex --status ok) >/dev/null 2>&1
check "writer pin: ledger-append.sh writes a slash in a branch as a plain slash" "$(grep -c 'feat/x-100' "$pin")" "1"
check "writer pin: ledger-append.sh never escapes a slash or a character as \\u" "$(grep -c -E '\\/|\\u' "$pin")" "0"

if [ "$fails" -eq 0 ]; then
    echo "ALL PASSED"
    exit 0
else
    echo "$fails FAILED"
    exit 1
fi
