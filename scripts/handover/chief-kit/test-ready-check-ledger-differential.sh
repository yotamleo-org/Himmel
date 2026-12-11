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

scen_basic() { :; }
scen_deferral_carried() { finding "$BR" "$REVHEAD" "codex-$KP-50" deferred "$DEFER_X"; clean "$BR"; }
scen_amend_defers() { finding "$BR" "$REVHEAD" codex-9 agreed; amend ',"branch":"'"$BR"'"' "$REVHEAD" codex-9 "$deferred_set"; clean "$BR"; }
scen_branchless_amend() { finding "$BR" "$REVHEAD" codex-9 agreed; amend '' "$REVHEAD" codex-9 "$deferred_set"; clean "$BR"; }
scen_amend_fixed() { finding "$BR" "$REVHEAD" "codex-$KP-50" deferred "$DEFER_X"; amend '' "$REVHEAD" "codex-$KP-50" '{"verdict":"fixed"}'; clean "$BR"; }
scen_head_moved() { finding other "$MOVED" codex-9 agreed; amend '' "$MOVED" codex-9 '{"head":"'"$SHA"'","verdict":"deferred","deferred_to":"'"$KP"'-50","fu_class":"polish"}'; clean "$BR"; }
scen_no_branch_rows() { row '{"kind":"avail","head":"'"$SHA"'","model":"codex","status":"ok"}'; row '{"kind":"finding","head":"'"$REVHEAD"'","finding_id":"x"}'; }
scen_malformed() { scen_deferral_carried; row '{"kind":"avail","head":'; row 'not json at all'; row '[1,2'; row '{"kind":"amend","target_head":"'"$REVHEAD"'"'; }
scen_crlf() { scen_deferral_carried; sed 's/$/\r/' "$LEDGER" > "$LEDGER.crlf" && mv "$LEDGER.crlf" "$LEDGER"; }
scen_branch_substring() { finding "${BR}-2" "$REVHEAD" "codex-$KP-50" deferred "$DEFER_X"; finding "${BR%-thing}" "$REVHEAD" "codex-$KP-51" deferred ',"deferred_to":"'"$KP"'-51"'; clean "$BR"; }
scen_descendant() {
    finding "$BR" "$REVHEAD" "codex-$KP-50" deferred "$DEFER_X"
    row '{"kind":"avail","ts":"t","branch":"'"$BR"'","head":"'"$SHA"'","model":"claude","status":"ok","detail":"trivial-descendant of reviewed head '"$REVHEAD"' (carried)"}'
    row '{"kind":"avail","ts":"t","branch":"'"$BR"'","head":"'"$REVHEAD"'","model":"codex","status":"ok"}'
}
scen_upper_head() { row '{"kind":"avail","ts":"t","branch":"'"$BR"'","head":"'"$(printf '%s' "$SHA" | tr '[:lower:]' '[:upper:]')"'","model":"codex","status":"ok"}'; }
scen_noise() { local i; for i in 1 2 3 4 5 6 7 8; do finding noise "$(printf '%040d' "$i")" "n-$i" agreed; done; scen_deferral_carried; }
SCENARIOS="basic deferral_carried amend_defers branchless_amend amend_fixed head_moved no_branch_rows malformed crlf branch_substring descendant upper_head noise"

run_with() {
    local rc=0 o
    o=$(READY_CHECK_LEDGER_PREFILTER="$1" RUN_SCRIPT="$2" run 2>&1) || rc=$?
    printf '%s\nrc=%s\n' "$o" "$rc"
}

differential() {
    local bad=0 s a b
    DIFFERED=""
    for s in $SCENARIOS; do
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
trap 'rm -f "$lossy" "$lossy2"; rm -rf "$tmp"' EXIT
sed -e 's/local -a pats=("\$h7" amend)/local -a pats=("$h7")/' -e 's/^    hs=\$(printf .*$/    hs=""/' "$SCRIPT" > "$lossy"
sed -e 's/pargs+=(-e "\$p")/pargs+=(-e "${p}x")/' "$SCRIPT" > "$lossy2"
cmp -s "$SCRIPT" "$lossy2" && { echo "FAIL - RED control: the second lossy copy equals the script"; fails=$((fails + 1)); }
cmp -s "$SCRIPT" "$lossy" && { echo "FAIL - RED control: the lossy copy equals the script"; fails=$((fails + 1)); }

rc=0; differential "$lossy" || rc=$?
check "RED control: a prefilter that drops amend rows and their heads fails the differential" "$((rc > 0))" "1"
echo "  lossy differed:$DIFFERED"
rc=0; differential "$lossy2" || rc=$?
check "RED control: a prefilter that drops every row fails the differential" "$((rc > 0))" "1"

if [ "$fails" -eq 0 ]; then
    echo "ALL PASSED"
    exit 0
else
    echo "$fails FAILED"
    exit 1
fi
