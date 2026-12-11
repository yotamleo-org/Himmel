#!/usr/bin/env bash
# Promise: ready-check.sh prints the same lines and exits the same whether its CR-ledger readers see the
# whole ledger or only the prefiltered rows, so a lossy prefilter would flip a verdict and fail here.
# shellcheck disable=SC2015,SC2016,SC2034,SC2153,SC2154,SC2329
KP=HIMMEL
set -uo pipefail
# shellcheck source=tests/testlib-ready-check.sh
. "$(cd "$(dirname "$0")" && pwd)/tests/testlib-ready-check.sh"

REVHEAD=cafebabecafebabecafebabecafebabecafebabe
MOVED=abcdef0abcdef0abcdef0abcdef0abcdef0abcde
BR=feat/"$kpl"-100-thing
BODY50='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
BODY_DONE='## Ticket coverage\n- ask one: done\n'
DEFER_X=',"deferred_to":"'"$KP"'-50","fu_class":"polish"'

row() { printf '%s\n' "$1" >> "$LEDGER"; }
finding() {
    row "$(printf '{"kind":"finding","ts":"t","branch":"%s","head":"%s","model":"codex","finding_id":"%s","severity":"sug","verdict":"%s","artifact":"diff","perspective":"off"%s}' "$1" "$2" "$3" "$4" "${5:-}")"
}
clean() { row "$(printf '{"kind":"avail","ts":"t","branch":"%s","head":"%s","model":"codex","status":"ok","artifact":"diff","perspective":"off"}' "$1" "$SHA")"; }
amend() {
    row "$(printf '{"kind":"amend","ts":"t"%s,"target_head":"%s","finding_id":"%s","artifact":"diff","perspective":"off","set":%s}' "$1" "$2" "$3" "$4")"
}
deferred_set='{"verdict":"deferred","deferred_to":"'"$KP"'-50","fu_class":"polish"}'

scen_deferral_carried() { finding "$BR" "$REVHEAD" "codex-$KP-50" deferred "$DEFER_X"; clean "$BR"; }
scen_amend_defers() { finding "$BR" "$REVHEAD" codex-9 agreed; amend ',"branch":"'"$BR"'"' "$REVHEAD" codex-9 "$deferred_set"; clean "$BR"; }
scen_branchless_amend() { finding "$BR" "$REVHEAD" codex-9 agreed; amend '' "$REVHEAD" codex-9 "$deferred_set"; clean "$BR"; }
scen_head_moved() { finding other "$MOVED" codex-9 agreed; amend '' "$MOVED" codex-9 '{"head":"'"$SHA"'","verdict":"deferred","deferred_to":"'"$KP"'-50","fu_class":"polish"}'; clean "$BR"; }
scen_malformed() { scen_deferral_carried; row '{"kind":"avail","head":'; row 'not json at all'; row '[1,2'; row '{"kind":"amend","target_head":"'"$REVHEAD"'"'; }
scen_crlf() { scen_deferral_carried; sed 's/$/\r/' "$LEDGER" > "$LEDGER.crlf" && mv "$LEDGER.crlf" "$LEDGER"; }
scen_branch_substring() { finding "${BR}-2" "$REVHEAD" "codex-$KP-50" deferred "$DEFER_X"; finding "${BR%-thing}" "$REVHEAD" "codex-$KP-51" deferred ',"deferred_to":"'"$KP"'-51"'; clean "$BR"; }
scen_descendant() {
    finding "$BR" "$REVHEAD" "codex-$KP-50" deferred "$DEFER_X"
    row '{"kind":"avail","ts":"t","branch":"'"$BR"'","head":"'"$SHA"'","model":"claude","status":"ok","detail":"trivial-descendant of reviewed head '"$REVHEAD"' (carried)"}'
    row '{"kind":"avail","ts":"t","branch":"'"$BR"'","head":"'"$REVHEAD"'","model":"codex","status":"ok"}'
}
HOP1=1111111111111111111111111111111111111111
HOP2=2222222222222222222222222222222222222222
scen_two_hop_head_moved() {
    finding other "$HOP1" codex-9 agreed
    amend '' "$HOP1" codex-9 '{"head":"'"$HOP2"'"}'
    amend '' "$HOP2" codex-9 '{"head":"'"$SHA"'","verdict":"deferred","deferred_to":"'"$KP"'-50","fu_class":"polish"}'
    clean "$BR"
}
scen_set_head_branchless() {
    finding "$BR" "$HOP1" codex-9 agreed
    amend ',"branch":"'"$BR"'"' "$HOP1" codex-9 '{"head":"'"$HOP2"'"}'
    amend '' "$HOP2" codex-9 "$deferred_set"
    clean "$BR"
}
scen_pr_amend() {
    finding "$BR" "$REVHEAD" codex-9 agreed
    amend ',"branch":"'"$BR"'","head":"'"$SHA"'","pr":'"$PR" "$REVHEAD" codex-9 '{"disposition":"follow-up:'"$KP"'-50"}'
    clean "$BR"
}
scen_escaped_slash() { scen_deferral_carried; sed 's#feat/#feat\\/#g' "$LEDGER" > "$LEDGER.esc" && mv "$LEDGER.esc" "$LEDGER"; }
scen_missing_ledger() { rm -f "$LEDGER"; }
scen_many_descendants() {
    local i h
    scen_descendant
    for i in 1 2 3 4 5 6 7 8 9; do
        h=$(printf "$i%.0s" $(seq 1 40))
        row '{"kind":"avail","ts":"t","branch":"other-'"$i"'","head":"'"$h"'","model":"claude","status":"ok","detail":"trivial-descendant of reviewed head '"$h"' (carried)"}'
    done
}
scen_lineage() {
    scen_deferral_carried
    row '{"kind":"lineage","ts":"t","branch":"'"$BR"'","source":"t3:w1","model":"gpt-6.2-sol","family":"openai","kind_of":"model","actor":"launcher"}'
}
SCENARIOS="deferral_carried amend_defers branchless_amend head_moved malformed crlf branch_substring descendant two_hop_head_moved set_head_branchless pr_amend escaped_slash missing_ledger many_descendants lineage"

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
        STUB_BODY="$BODY50"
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

for s in deferral_carried amend_defers head_moved descendant; do
    reset_stubs; STUB_BODY="$BODY_DONE"; "scen_$s"
    a=$(run_with 1 "$SCRIPT")
    contains "differential: $s is a real case, it reaches a ledger verdict" "$a" "CR ledger"
done

lossy="$HERE/.ready-check-lossy.$$.sh"
lossy2="$HERE/.ready-check-lossy2.$$.sh"
lossy3="$HERE/.ready-check-lossy3.$$.sh"
prev="$HERE/.ready-check-a3f4036.$$.sh"
trap 'rm -f "$lossy" "$lossy2" "$lossy3" "$prev"; rm -rf "$tmp"' EXIT
sed -e 's/^        hs=\$(.*$/        hs=""/' "$SCRIPT" > "$lossy"
sed -e 's/row?.kind === "lineage") rows.push(row)/row?.kind === "lineagex") rows.push(row)/' "$SCRIPT" > "$lossy3"
cmp -s "$SCRIPT" "$lossy3" && { echo "FAIL - RED control: the third lossy copy equals the script"; fails=$((fails + 1)); }
sed -e 's/^        pargs+=(.*$/        pargs+=(-e "${p}x")/' "$SCRIPT" > "$lossy2"
cmp -s "$SCRIPT" "$lossy2" && { echo "FAIL - RED control: the second lossy copy equals the script"; fails=$((fails + 1)); }
cmp -s "$SCRIPT" "$lossy" && { echo "FAIL - RED control: the lossy copy equals the script"; fails=$((fails + 1)); }

rc=0; differential "$lossy" "branchless_amend head_moved" || rc=$?
check "RED control: a prefilter that drops the heads an amend row names fails the differential" "$((rc > 0))" "1"
echo "  lossy differed:$DIFFERED"
rc=0; differential "$lossy2" "deferral_carried" || rc=$?
check "RED control: a prefilter that drops every row fails the differential" "$((rc > 0))" "1"
rc=0; differential "$lossy3" "lineage" || rc=$?
check "RED control: a lane gate that drops the lineage rows fails the differential" "$((rc > 0))" "1"
contains "RED control: ...on the lineage scenario" "$DIFFERED" "lineage"

if git -C "$HERE" cat-file -e a3f403680bbe3566500942b7c50a861153636082:scripts/handover/chief-kit/ready-check.sh 2>/dev/null; then
    git -C "$HERE" show a3f403680bbe3566500942b7c50a861153636082:scripts/handover/chief-kit/ready-check.sh > "$prev"
    rc=0; differential "$prev" "escaped_slash missing_ledger" || rc=$?
    check "RED control: the prefilter judged at a3f4036 fails the differential" "$((rc > 0))" "1"
    contains "RED control: ...on a branch the writer escapes" "$DIFFERED" "escaped_slash"
    echo "  a3f4036 differed:$DIFFERED"
else
    echo "SKIP - the a3f4036 prefilter is not in this clone's history"
fi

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
