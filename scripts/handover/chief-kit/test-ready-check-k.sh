#!/usr/bin/env bash
# Promise: ready-check.sh refuses a bad owed line, an unbacked deferral, an unseen ticket comment and an unsigned core change.
# shellcheck disable=SC2059  # the key prefix is spliced into printf format strings on purpose
# shellcheck disable=SC2015,SC2030,SC2031,SC2034,SC2153,SC2154
KP=HIMMEL
kp=$(printf '%s' "$KP" | tr '[:upper:]' '[:lower:]')
set -uo pipefail
# shellcheck source=tests/testlib-ready-check.sh
. "$(cd "$(dirname "$0")" && pwd)/tests/testlib-ready-check.sh"

unset HIMMEL_POLICY_FOLLOWS_HOME CR_FLOOR_KEY_DIR HANDOVER_DIR USER_SLUG TICKET_ID_INTERNAL_AUTHORS_FILE

O_READER="$(cd "$(dirname "$SCRIPT")/../../.." && pwd)/scripts/lib/pr_remainder.py"
o_ar='\xe2\x86\x92'
o_body() { printf '## Ticket coverage\\n- ask one: done\\n- %s\\n' "$1"; }
o_bsdpath=$PATH
if date -u -d 2026-01-01 +%s >/dev/null 2>&1; then # gnu-ok: the probe itself, the shim below needs a GNU date
    mkdir -p "$tmp/bsd"
    cat >"$tmp/bsd/date" <<'EOS'
#!/usr/bin/env bash
real=$BSD_SHIM_REAL_DATE
orig=("$@")
j=0 r="" v="" out="" fmt="" str=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        -d) echo "date: illegal option -- d" >&2; exit 1 ;;
        -j) j=1; shift ;;
        -f) fmt=${2:-}; str=${3:-}; shift 3 ;;
        -r) r=${2:-}; shift 2 ;;
        -v*) v=${1#-v-}; v=${v%d}; shift ;;
        +*) out=$1; shift ;;
        *) shift ;;
    esac
done
if [ "$j" = 1 ]; then
    case "$fmt" in
        %Y-%m-%d)
            base=$("$real" -u -d "${str:0:7}-01" +%s) || exit 1
            e=$((base + (10#${str:8:2} - 1) * 86400)) ;;
        *) e=$("$real" -u -d "$str" +%s) || exit 1 ;;
    esac
    exec "$real" -u -d "@$e" "$out"
fi
[ -z "$r" ] || exec "$real" -u -d "@$r" "$out"
[ -z "$v" ] || exec "$real" -u -d "$v days ago" "$out"
exec "$real" "${orig[@]}"
EOS
    chmod +x "$tmp/bsd/date"
    BSD_SHIM_REAL_DATE=$(command -v date)
    export BSD_SHIM_REAL_DATE
    o_bsdpath="$tmp/bsd:$PATH"
fi
o7() {
    reset_stubs
    STUB_BODY="$(o_body "$3")"
    rc=0; out="$(TICKET_STATUS_NOW=${O_NOW_ROW:-$O_NOW} PATH="${4:-$PATH}" run7)" || rc=$?
    check "$1: exit $2" "$rc" "$2"
    if [ "$2" = 0 ]; then contains "$1: says PASS" "$out" "COVERAGE-LINT PASS"; else contains "$1: says FAIL" "$out" "COVERAGE-LINT FAIL"; fi
}
o7 "9561 S4a 7c: an owed line to the operator two days out passes" 0 "live proof: owed $o_ar operator by $(o_day 2)"
o7 "9561 S4a 7c: an owed line passes under the BSD date shim (the control)" 0 "live proof: owed $o_ar operator by $(o_day 2)" "$o_bsdpath"
o7 "9561 S4a 7c: a -> arrow, chief and today itself pass" 0 "x: owed -> chief by $(o_day 0)"
o7 "9561 S4a 7c: the day 14 days out passes" 0 "x: owed $o_ar chief by $(o_day 14)"
o7 "9561 S4a 7c: a who other than chief or operator fails" 1 "x: owed $o_ar bob by $(o_day 2)"
o7 "9561 S4a 7c: no date fails" 1 "x: owed $o_ar chief"
o7 "9561 S4a 7c: an impossible month fails" 1 "x: owed $o_ar chief by 2026-13-40"
o7 "9561 S4a 7c: 2026-02-30 fails" 1 "x: owed $o_ar chief by 2026-02-30"
o7 "9561 S4a 7c: 2026-02-30 fails under the BSD date shim" 1 "x: owed $o_ar chief by 2026-02-30" "$o_bsdpath"
o7 "9561 S4a 7c: yesterday fails" 1 "x: owed $o_ar chief by $(o_day -1)"
o7 "9561 S4a 7c: 15 days out fails" 1 "x: owed $o_ar chief by $(o_day 15)"
o7 "9561 S4a 7c: 15 days out fails under the BSD date shim" 1 "x: owed $o_ar chief by $(o_day 15)" "$o_bsdpath"
contains "9561 S4a 7c: a failing owed line prints the owed shape" "$out" "owed → chief|operator|proof by YYYY-MM-DD"
TICKET_STATUS_AWAIT_MAX=7d o7 "9561 S4a 7c: AWAIT_MAX=7d does not shrink the window (10 days out passes)" 0 "x: owed $o_ar chief by $(o_day 10)"
TICKET_STATUS_AWAIT_MAX=30d o7 "9561 S4a 7c: AWAIT_MAX=30d does not widen the window (15 days out fails)" 1 "x: owed $o_ar chief by $(o_day 15)"
O_NOW_ROW=$((O_NOW - 20 * 86400)) o7 "9561 S4a 7c: item 7 reads TICKET_STATUS_NOW, not the wall clock" 1 "x: owed $o_ar chief by $(o_day 2)"
O_NOW_ROW=$((O_NOW - 20 * 86400)) o7 "9561 S4a 7c: the seam row's control: a date inside the seam window passes" 0 "x: owed $o_ar chief by $(o_day -19)"
O_NOW_ROW="0$O_NOW" o7 "9561 S4a 7c: a clock with a leading zero is read as decimal, so a date 20 days out still fails" 1 "x: owed $o_ar chief by $(o_day 20)"
O_NOW_ROW="0$O_NOW" o7 "9561 S4a 7c: a clock with a leading zero is read as decimal, so a date 2 days out passes" 0 "x: owed $o_ar chief by $(o_day 2)"
mkdir -p "$tmp/nodate"
printf '#!/usr/bin/env bash\ncase "$*" in *+%%s*) exit 0 ;; esac\nexec %s "$@"\n' "$(command -v date)" > "$tmp/nodate/date"
chmod +x "$tmp/nodate/date"
O_NOW_ROW=x o7 "9561 S4a 7c: a date that prints no epoch fails item 7 closed" 1 "x: owed $o_ar chief by $(o_day 2)" "$tmp/nodate:$PATH"
contains "9561 S4a 7c: the no-epoch failure says the window cannot be computed" "$out" "cannot compute the owed window"
o_d=$(o_day 3)
for o_pair in "owed $o_ar operator by $o_d|operator" "owed -> operator by $o_d|operator" "owed  $o_ar  operator  by  $o_d|operator" \
    "owed $o_ar\\toperator by $o_d|operator" "OWED $o_ar Operator By $o_d|operator" "Owed->chief by $o_d|chief"; do
    o_line=${o_pair%|*}; o_who=${o_pair##*|}
    o7 "9561 S4a 7c agree: item 7 accepts '$o_line'" 0 "x: $o_line"
    o_ans=$(printf '%b' "$(o_body "$o_line")" | python3 -I "$O_READER" $KP-100)
    case "$o_ans" in owed$'\t'"$o_who"$'\t'"$o_d"$'\t'*) o_said=ok ;; *) o_said="$o_ans" ;; esac
    check "9561 S4a 7c agree: the reader reads '$o_line' as owed<TAB>$o_who<TAB>$o_d" "$o_said" ok
done
for o_pair in "owed $o_ar bob by $o_d|remaining" "owed $o_ar chief by 2026-02-30|remaining" "owed chief by $o_d|none"; do
    o_line=${o_pair%|*}; o_kind=${o_pair##*|}
    o7 "9561 S4a 7c agree: item 7 refuses '$o_line'" 1 "x: $o_line"
    o_ans=$(printf '%b' "$(o_body "$o_line")" | python3 -I "$O_READER" $KP-100)
    case "$o_ans" in "$o_kind"|"$o_kind"$'\t'*) o_said=ok ;; *) o_said="$o_ans" ;; esac
    check "9561 S4a 7c agree: the reader reads '$o_line' as $o_kind, never owed" "$o_said" ok
done

o7raw() {
    reset_stubs
    STUB_BODY="$3"
    rc=0; out="$(TICKET_STATUS_NOW=$O_NOW run7)" || rc=$?
    check "$1: exit $2" "$rc" "$2"
    if [ "$2" = 0 ]; then contains "$1: says PASS" "$out" "COVERAGE-LINT PASS"; else contains "$1: says FAIL" "$out" "COVERAGE-LINT FAIL"; fi
}
o7raw "9561 S4a 7c: an owed line in a second coverage section is window-checked (2099 fails)" 1 "## Ticket coverage\\n- ask one: done\\n## Notes\\nx\\n## Ticket coverage\\n- b: owed $o_ar chief by 2099-01-01\\n"
o7raw "9561 S4a 7c: an owed line behind a form feed is window-checked (2099 fails)" 1 "## Ticket coverage\\n- ask one: done\\n## Notes\\n## x\\f## Ticket coverage\\f- b: owed $o_ar chief by 2099-01-01\\n"
o7raw "9561 S4a 7c: a second coverage section's owed line inside the window passes" 0 "## Ticket coverage\\n- ask one: done\\n## Notes\\nx\\n## Ticket coverage\\n- b: owed $o_ar chief by $(o_day 2)\\n"
o7raw "9561 S4a 7c: a second-section deferral to the branch's own key does not hide a 2000 owed line" 1 "## Ticket coverage\\n- ask one: owed $o_ar chief by $(o_day 2)\\n## Notes\\n## Ticket coverage\\n- y: deferred $o_ar $KP-100\\n- z: owed $o_ar chief by 2000-01-01\\n"

o_cnt() { printf '%s' "$out" | grep -oF -e "$1" | wc -l | tr -d ' '; }
o_d2=$(o_day 2); o_d30=$(o_day 30); o_d31=$(o_day 31); o_past=$(o_day -3)
o_judge="## Ticket coverage\\n- a: done\\n- sign the spec: owed $o_ar chief by $o_d2\\n"
o7raw "10656 R1: a + proof line 30 days out beside an in-window chief line fails" 1 "${o_judge}+ run the live proof: owed $o_ar proof by $o_d30\\n"
contains "10656 R1: names the 30-day date" "$out" "owed date $o_d30 is outside the window"
contains "10656 R1: names the 30-day line" "$out" "run the live proof"
o7raw "10656 R2: a second section's proof line 30 days out beside an in-window chief line fails" 1 "${o_judge}## Notes\\nx\\n## Ticket coverage\\n- run the live proof: owed $o_ar proof by $o_d30\\n"
contains "10656 R2: names the 30-day line" "$out" "owed date $o_d30 is outside the window"
o7raw "10656 R3: the judge's body, a past-dated + proof line, fails" 1 "${o_judge}+ run the live proof: owed $o_ar proof by $o_past\\n"
contains "10656 R3: names the past date" "$out" "owed date $o_past is outside the window"
o7raw "10656 R4: an owed line after an indented heading is window-checked" 1 "## Ticket coverage\\n- a: done\\n  ## Notes\\n- x: owed $o_ar proof by $o_d30\\n"
contains "10656 R4: names the 30-day line" "$out" "owed date $o_d30 is outside the window"
o7raw "10656 R5: the judge's body with its chief line 30 days out fails" 1 "## Ticket coverage\\n- a: done\\n- sign the spec: owed $o_ar chief by $o_d30\\n+ run the live proof: owed $o_ar proof by $o_past\\n"
check "10656 R5: the 30-day line is reported once" "$(o_cnt "owed date $o_d30 is outside")" "1"
check "10656 R5: the past line is reported once" "$(o_cnt "owed date $o_past is outside")" "1"
o7raw "10656 R6: two owed lines with tabs in their asks fail" 1 "## Ticket coverage\\n- a: done\\n- a\\tb: owed $o_ar proof by $o_d30\\n- c\\t\\td: owed $o_ar proof by $o_d31\\n"
check "10656 R6: the 30-day line is reported once" "$(o_cnt "owed date $o_d30 is outside")" "1"
check "10656 R6: the 31-day line is reported once" "$(o_cnt "owed date $o_d31 is outside")" "1"
o_long=$(printf 'l%.0s' $(seq 1 170))
o7raw "10656 R7: an owed line over 160 characters with a tab in its ask fails" 1 "## Ticket coverage\\n- a: done\\n- long\\t$o_long: owed $o_ar proof by $o_d30\\n"
check "10656 R7: the long line is reported once" "$(o_cnt "owed date $o_d30 is outside")" "1"
o7raw "10656 E1: a + done line passes" 0 "## Ticket coverage\\n- a: done\\n+ x: done\\n"
o7raw "10656 E2: a + not done line fails as unmarked" 1 "## Ticket coverage\\n- a: done\\n+ x: not done\\n"
contains "10656 E2: names the unmarked line" "$out" "unmarked line: + x: not done"
o7raw "10656 E3: a + deferral to a Done key fails" 1 "## Ticket coverage\\n- a: done\\n+ x: deferred $o_ar $KP-51\\n"
contains "10656 E3: names the Done key" "$out" "$KP-51 already Done"
o7raw "10656 F1a: a body whose only owed line is invalid fails on that line alone" 1 "## Ticket coverage\\n- a: done\\n- x: owed $o_ar bob by $o_d2\\n"
contains "10656 F1a: says the owed line is not accepted" "$out" "owed line is not accepted"
notcontains "10656 F1a: no whole-body read failure" "$out" "cannot read the body's owed line"
o7raw "10656 F1b: owed prose outside the coverage section passes" 0 "## Summary\\nowed $o_ar chief by 2000-01-01\\n\\n## Ticket coverage\\n- a: done\\n"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done pending verification\n'
rc=0; out="$(run)" || rc=$?
contains "full run trailing text: prints the accepted shape" "$out" "- <ask>: done"

rc=0; out="$(cd "$REPO" && HIMMEL_REPO="$REPO" bash "$SCRIPT" --only 6 "$PR" 2>&1)" || rc=$?
check "only 6 refused: exit 2" "$rc" "2"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: deferred -> '"$KP"'-200\n'
seed_deferral $KP-200
printf ''"$KP"'-100\t'"$KP"'-200\n' > "$tmp/links.db"; STUB_LINKS_DB="$tmp/links.db"
rc=0; out="$(run)" || rc=$?
check "links: a linked, higher-numbered, unlabelled target passes: exit 0" "$rc" "0"
contains "links: linked target: check 7 passes" "$out" "[PASS] 7."

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: deferred -> '"$KP"'-200\n'
seed_deferral $KP-200
printf ''"$KP"'-200\t'"$KP"'-100\n' > "$tmp/links.db"; STUB_LINKS_DB="$tmp/links.db"
rc=0; out="$(run)" || rc=$?
check "links: the link counts in the other direction: exit 0" "$rc" "0"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: deferred -> '"$KP"'-200\n'
seed_deferral $KP-200
rc=0; out="$(run)" || rc=$?
check "links: an unlinked, higher-numbered, unlabelled target is still refused: exit 1" "$rc" "1"
contains "links: unlinked target: names the raw-create refusal" "$out" "$KP-200 was made by a raw jira create"
contains "links: unlinked target: hint offers linking a plain ticket" "$out" "jira link $KP-100 $KP-200"
contains "links: unlinked target: hint names only the filed classes" "$out" "--fu-class escape|hardening"
notcontains "links: unlinked target: hint no longer offers --fu-class <c>" "$out" "--fu-class <c>"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: deferred -> '"$KP"'-200\n'
seed_deferral $KP-200
printf ''"$KP"'-300\t'"$KP"'-200\n' > "$tmp/links.db"; STUB_LINKS_DB="$tmp/links.db"
rc=0; out="$(run)" || rc=$?
check "links: a link from some other ticket does not count: exit 1" "$rc" "1"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: deferred -> '"$KP"'-200\n'
seed_deferral $KP-200
printf ''"$KP"'-100\t'"$KP"'-2000\n' > "$tmp/links.db"; STUB_LINKS_DB="$tmp/links.db"
rc=0; out="$(run)" || rc=$?
check "links: a link to a key sharing the target's prefix does not count: exit 1" "$rc" "1"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: deferred -> '"$KP"'-51\n'
seed_deferral $KP-51
printf ''"$KP"'-100\t'"$KP"'-51\n' > "$tmp/links.db"; STUB_LINKS_DB="$tmp/links.db"
rc=0; out="$(run)" || rc=$?
check "links: a linked but Done target is still refused: exit 1" "$rc" "1"
contains "links: linked Done target: names the status" "$out" "$KP-51 already Done"

s2() {
    reset_stubs
    STUB_BODY="$3"
    if [ "$4" != - ]; then printf '%b' "$4" > "$tmp/links.db"; STUB_LINKS_DB="$tmp/links.db"; fi
    [ "$5" = - ] || seed_deferral "$5"
    STUB_LINKS_FAIL="${6:-}"
    rc=0; out="$(run)" || rc=$?
    check "$1: exit $2" "$rc" "$2"
}
s2 "10657 G1: an open unlabelled key linked from the PR's ticket needs no ledger row" 0 '## Ticket coverage\n- a: done\n- b: deferred -> '"$KP"'-200\n' ''"$KP"'-100\t'"$KP"'-200\n' -
contains "10657 G1: check 7 passes" "$out" "[PASS] 7."
s2 "10657 G2: an open residual key linked from the PR's ticket needs no ledger row" 0 '## Ticket coverage\n- a: done\n- b: deferred -> '"$KP"'-201\n' ''"$KP"'-100\t'"$KP"'-201\n' -
contains "10657 G2: check 7 passes" "$out" "[PASS] 7."
s2 "10657 G3: an open older key linked from the PR's ticket needs no ledger row" 0 '## Ticket coverage\n- a: done\n- b: deferred -> '"$KP"'-50\n' ''"$KP"'-100\t'"$KP"'-50\n' -
contains "10657 G3: check 7 passes" "$out" "[PASS] 7."
s2 "10657 C1: a linked Done key fails" 1 '## Ticket coverage\n- a: done\n- b: deferred -> '"$KP"'-51\n' ''"$KP"'-100\t'"$KP"'-51\n' -
contains "10657 C1: names the status" "$out" "$KP-51 already Done"
notcontains "10657 C1: no second message" "$out" "has no deferred_to row"
s2 "10657 C2: an unlinked unlabelled newer key fails" 1 '## Ticket coverage\n- a: done\n- b: deferred -> '"$KP"'-200\n' - -
contains "10657 C2: names the raw-create refusal" "$out" "$KP-200 was made by a raw jira create"
notcontains "10657 C2: no second message" "$out" "has no deferred_to row"
s2 "10657 C3: the PR's own key fails" 1 '## Ticket coverage\n- a: done\n- b: deferred -> '"$KP"'-100\n' ''"$KP"'-100\t'"$KP"'-100\n' -
contains "10657 C3: names the own ticket" "$out" "$KP-100 is the PR's own ticket"
notcontains "10657 C3: no second message" "$out" "has no deferred_to row"
s2 "10657 C4: an unlinked older key with no ledger row fails" 1 '## Ticket coverage\n- a: done\n- b: deferred -> '"$KP"'-50\n' - -
contains "10657 C4: names the missing row" "$out" "$KP-50 is deferred in the body but has no deferred_to row"
s2 "10657 C5: a links failure for an older key with no ledger row fails closed" 1 '## Ticket coverage\n- a: done\n- b: deferred -> '"$KP"'-50\n' - - 1
contains "10657 C5: says UNKNOWN" "$out" "$KP-50 UNKNOWN (jira links failed for $KP-100"
check "10657 C5: the UNKNOWN is printed once" "$(o_cnt "$KP-50 UNKNOWN (jira links failed")" "1"
notcontains "10657 C5: no missing-row message" "$out" "$KP-50 is deferred in the body"
s2 "10657 C6: a non-strict deferral to a linked key fails as unmarked" 1 '## Ticket coverage\n- a: done\n- b: deferred -> '"$KP"'-200 (later)\n' ''"$KP"'-100\t'"$KP"'-200\n' -
contains "10657 C6: names the unmarked line" "$out" "unmarked line: - b: deferred -> $KP-200 (later)"
s2 "10657 C7: an unlinked residual key with no ledger row fails" 1 '## Ticket coverage\n- a: done\n- b: deferred -> '"$KP"'-201\n' - -
contains "10657 C7: names the missing row" "$out" "$KP-201 is deferred in the body but has no deferred_to row"
contains "10657 C7: names the link to make" "$out" "jira link $KP-100 $KP-201"
s2 "10657 C8: a links failure for a newer key with no ledger row fails" 1 '## Ticket coverage\n- a: done\n- b: deferred -> '"$KP"'-200\n' - - 1
check "10657 C8: the UNKNOWN is printed once" "$(o_cnt "$KP-200 UNKNOWN (jira links failed")" "1"
s2_n=$(o_cnt "$KP-200 is deferred in the body")
check "10657 C8: no missing-row message" "$s2_n" "0"
s2 "10657 O1: a ledger-backed older key passes with links failing" 0 '## Ticket coverage\n- a: done\n- b: deferred -> '"$KP"'-50\n' - $KP-50 1
contains "10657 O1: check 7 passes" "$out" "[PASS] 7."
s2 "10657 O2: an older key on two lines with no ledger row fails" 1 '## Ticket coverage\n- a: deferred -> '"$KP"'-50\n- b: deferred -> '"$KP"'-50\n' - -
s2_n=$(o_cnt "$KP-50 is deferred in the body")
check "10657 O2: the missing row is reported once" "$s2_n" "1"
cat > "$tmp/jira-count" <<EOS
#!/usr/bin/env bash
printf '%s %s\n' "\$1" "\${2:-}" >> "$tmp/jira-calls.log"
exec "$tmp/bin/jira-stub" "\$@"
EOS
chmod +x "$tmp/jira-count"
: > "$tmp/jira-calls.log"
RUN_JIRA_CMD="$tmp/jira-count" s2 "10657 L1: a linked newer key on two lines passes" 0 '## Ticket coverage\n- a: deferred -> '"$KP"'-200\n- b: deferred -> '"$KP"'-200\n' ''"$KP"'-100\t'"$KP"'-200\n' -
check "10657 L1: one links call per line and none more" "$(grep -c '^links ' "$tmp/jira-calls.log")" "2"
: > "$tmp/jira-calls.log"
RUN_JIRA_CMD="$tmp/jira-count" s2 "10657 L2: a linked older key on two lines passes" 0 '## Ticket coverage\n- a: deferred -> '"$KP"'-50\n- b: deferred -> '"$KP"'-50\n' ''"$KP"'-100\t'"$KP"'-50\n' -
check "10657 L2: one links call for the key" "$(grep -c '^links ' "$tmp/jira-calls.log")" "1"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: done\n'
seed_deferral $KP-50
rc=0; out="$(run)" || rc=$?
check "ledger: a ledger deferral absent from the body: exit 1" "$rc" "1"
contains "ledger: absent from body: names the key" "$out" "$KP-50 is deferred in the CR ledger"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: deferred -> '"$KP"'-50\n'
rc=0; out="$(run)" || rc=$?
check "ledger: a body deferral with no ledger row: exit 1" "$rc" "1"
contains "ledger: no row: names the key" "$out" "$KP-50 is deferred in the body but has no deferred_to row"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n- ask two: deferred -> '"$KP"'-201\n- ask three: deferred -> '"$KP"'-50\n- ask four: done\n'
seed_deferral $KP-201; seed_deferral $KP-50
rc=0; out="$(run)" || rc=$?
check "ledger: matching sets pass: exit 0" "$rc" "0"
contains "ledger: matching sets: check 7 passes" "$out" "[PASS] 7."

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
seed_deferral $KP-50 deadbeefdeadbeefdeadbeefdeadbeefdeadbeef
rc=0; out="$(run)" || rc=$?
check "ledger: a deferral recorded at another head does not count: exit 1" "$rc" "1"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
seed_deferral $KP-50 "${SHA:0:12}"
rc=0; out="$(run)" || rc=$?
check "ledger: an abbreviated head spelling matches: exit 0" "$rc" "0"

REVHEAD=cafebabecafebabecafebabecafebabecafebabe
SEED_BRANCH=feat/"$kp"-100-thing

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
seed_deferral $KP-50 "$REVHEAD"; seed_descendant "$REVHEAD"
rc=0; out="$(run)" || rc=$?
check "descendant: a deferral at the reviewed head counts at a trivial-descendant PR head: exit 0" "$rc" "0"
contains "descendant: reviewed-head deferral: check 7 passes" "$out" "[PASS] 7."

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n'
seed_deferral $KP-50 "$REVHEAD"; seed_descendant "$REVHEAD"
rc=0; out="$(run)" || rc=$?
check "descendant: a reviewed-head deferral absent from the body: exit 1" "$rc" "1"
contains "descendant: absent from body: names the key" "$out" "$KP-50 is deferred in the CR ledger"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
seed_deferral $KP-50 "$REVHEAD"; seed_descendant "$REVHEAD" other
rc=0; out="$(run)" || rc=$?
check "descendant: a descendant row of another branch does not reach the deferral: exit 1" "$rc" "1"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
SEED_BRANCH=b seed_deferral $KP-50 "$REVHEAD"; SEED_BRANCH=b seed_descendant "$REVHEAD"
rc=0; out="$(run)" || rc=$?
check "descendant: a descendant row of a branch other than the PR's does not count, though the finding shares it: exit 1" "$rc" "1"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
SEED_BRANCH=other seed_deferral $KP-50 "$REVHEAD"; seed_descendant "$REVHEAD"
rc=0; out="$(run)" || rc=$?
check "descendant: a finding of another branch at the reviewed head does not count through the PR branch's row: exit 1" "$rc" "1"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
seed_deferral $KP-50 deadbeefdeadbeefdeadbeefdeadbeefdeadbeef; seed_descendant "$REVHEAD"
rc=0; out="$(run)" || rc=$?
check "descendant: a deferral at a head the descendant row does not name does not count: exit 1" "$rc" "1"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
seed_deferral $KP-50 "$REVHEAD"
rc=0; out="$(run)" || rc=$?
check "descendant: no trivial-descendant row, the reviewed-head deferral does not count: exit 1" "$rc" "1"
contains "descendant: no row: names the key" "$out" "$KP-50 is deferred in the body but has no deferred_to row"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
printf '{"kind":"finding","ts":"t","branch":"%s","head":"%s","model":"codex","finding_id":"codex-9","severity":"sug","verdict":"agreed","artifact":"diff","perspective":"off"}\n{"kind":"amend","ts":"t","branch":"%s","target_head":"%s","finding_id":"codex-9","artifact":"diff","perspective":"off","set":{"verdict":"deferred","deferred_to":"'"$KP"'-50","fu_class":"polish"}}\n' "$SEED_BRANCH" "$REVHEAD" "$SEED_BRANCH" "$REVHEAD" >> "$LEDGER"
seed_descendant "$REVHEAD"
rc=0; out="$(run)" || rc=$?
check "descendant: an amend-made deferral at the reviewed head counts: exit 0" "$rc" "0"

TS_ROOT="$tmp/ts-handovers"; TS_CACHE="$tmp/ts-cache"
TS_STEM="$KP-100-N100-thing-2026-11-24"
TS_DOC="$TS_ROOT/u/himmel/$TS_STEM.md"; TS_LOG="$TS_CACHE/launch-logs/$TS_STEM.log"
mkdir -p "$TS_ROOT/u/himmel" "$TS_CACHE/launch-logs"
ts_fixture() {
    printf '# brief\n\n## Results (newest at the bottom)\n- 10:00 LIVE — started\n' > "$TS_DOC"
    printf 'headed-arm-worker: profile=worker-impl lane=native model=m role=worker session=%s launched=2026-11-24T10:00:00Z\n' "$TS_STEM" > "$TS_LOG"
}
cat > "$tmp/bin/jira-comments-stub" <<'STUB'
#!/usr/bin/env bash
if [ "$1" = "comments" ] && [ "${3:-}" = "--json" ]; then
    [ -z "${STUB_COMMENTS_FAIL:-}" ] || { echo "jira: comments @@KP@@-100 failed: HTTP 500" >&2; exit 1; }
    printf '%s' "${STUB_COMMENTS:-[]}"
    exit 0
fi
exec "$STUB_JIRA_BASE" "$@"
STUB
sed "s/@@KP@@/$KP/g" "$tmp/bin/jira-comments-stub" > "$tmp/bin/jira-comments-stub.tmp" && mv "$tmp/bin/jira-comments-stub.tmp" "$tmp/bin/jira-comments-stub"
chmod +x "$tmp/bin/jira-comments-stub"
ts_run() {
    rc=0
    out="$(
        export HANDOVER_DIR="$TS_ROOT" STUB_JIRA_BASE="$tmp/bin/jira-stub" STUB_COMMENTS="$1" STUB_COMMENTS_FAIL="${TS_FAIL:-}"
        RUN_LAUNCH_CACHE="$TS_CACHE" RUN_JIRA_CMD="$tmp/bin/jira-comments-stub" run
    )" || rc=$?
}
TS_NEW='[{"id":"10001","created":"2026-11-24T12:30:00.000+0100","author":"Yotam","body":"steer: widen the Writes"}]'
TS_OLD='[{"id":"10002","created":"2026-11-24T10:30:00.000+0100","author":"Yotam","body":"older steer"}]'
TS_MACHINE='[{"id":"10003","created":"2026-11-24T12:30:00.000+0100","author":"Yotam","body":"WORKER N100 (live)\nPRs: none"},{"id":"10004","created":"2026-11-24T12:31:00.000+0100","author":"Yotam","body":"[release-ruling R-1] RULING audit copy"}]'

reset_stubs; ts_fixture
ts_run "$TS_NEW"
check "21: a comment newer than the launch with no TICKET-SEEN line: exit 1" "$rc" "1"
contains "21: it names the comment id" "$out" "[FAIL] 21."
contains "21: it quotes the comment" "$out" "steer: widen the Writes"
contains "21: it names the doc to put the line in" "$out" "$TS_DOC"

reset_stubs; ts_fixture
printf -- '- 12:00 LIVE — TICKET-SEEN 10001 widened Writes\n' >> "$TS_DOC"
ts_run "$TS_NEW"
check "21: the same comment with its TICKET-SEEN line: exit 0" "$rc" "0"
contains "21: the same comment with its TICKET-SEEN line passes" "$out" "[PASS] 21."

reset_stubs; ts_fixture
ts_run '[{"id":"10005","created":"2026-11-24T12:30:00.000+0100","author":"","body":"steer without an author"}]'
contains "21: a comment with no author still prints its text, not a shifted field" "$out" "by unknown at 2026-11-24T12:30:00.000+0100"
contains "21: a comment with no author keeps its quoted text" "$out" "\"steer without an author\""

reset_stubs; ts_fixture
printf -- '- 12:00 LIVE — TICKET-SEEN 99999 some other comment\n' >> "$TS_DOC"
ts_run "$TS_NEW"
check "21: a TICKET-SEEN line for another id does not acknowledge it: exit 1" "$rc" "1"

reset_stubs; ts_fixture
ts_run "$TS_OLD"
check "21: a comment older than the launch needs no line: exit 0" "$rc" "0"
contains "21: a comment older than the launch passes" "$out" "[PASS] 21."

reset_stubs; ts_fixture
ts_run "$TS_MACHINE"
check "21: a worker status comment and a release-ruling audit copy need no line: exit 0" "$rc" "0"

reset_stubs; ts_fixture; rm -f "$TS_LOG"
ts_run "$TS_NEW"
check "21: no start record refuses a comment with no line: exit 1" "$rc" "1"
contains "21: no start record is named" "$out" "no start record names this branch"

reset_stubs; ts_fixture; rm -f "$TS_DOC"
ts_run "$TS_NEW"
check "21: no worker doc and no other record refuses it too: exit 1" "$rc" "1"
contains "21: no worker doc: the reason is the missing start record" "$out" "no start record names this branch"

reset_stubs; ts_fixture
STUB_PR_TITLE="chore: a title with no key"
ts_run "$TS_NEW"
contains "21: no ticket key in the title says so" "$out" "[WARN] 21. ticket comments not checked"
notcontains "21: no ticket key in the title never fails check 21" "$out" "[FAIL] 21."

reset_stubs; ts_fixture
TS_FAIL=1 ts_run "$TS_NEW"
check "21: an unreadable comment list does not fail the run on its own: exit 0" "$rc" "0"
contains "21: an unreadable comment list is a WARN" "$out" "[WARN] 21."

reset_stubs; ts_fixture
RUN_MODE=only7 ts_run "$TS_NEW"
check "21: --only 7 runs it too, so a worker sees it before READY: exit 1" "$rc" "1"
contains "21: --only 7 prints the FAIL" "$out" "[FAIL] 21."
contains "21: --only 7 ends COVERAGE-LINT FAIL" "$out" "COVERAGE-LINT FAIL"
reset_stubs; ts_fixture
printf -- '- 12:00 LIVE — TICKET-SEEN 10001 widened Writes\n' >> "$TS_DOC"
RUN_MODE=only7 ts_run "$TS_NEW"
check "21: --only 7 with the TICKET-SEEN line: exit 0" "$rc" "0"
contains "21: --only 7 with the TICKET-SEEN line ends COVERAGE-LINT PASS" "$out" "COVERAGE-LINT PASS"
unset RUN_MODE

T3_HOME="$tmp/t3-home"; T3_DATA="$tmp/t3-data"; T3_TID="thread:delegated-task:t3-agent"
mkdir -p "$T3_HOME/.config/himmel" "$T3_DATA"
printf "a%.0s" {1..64} > "$T3_HOME/.config/himmel/go-hmac.key"
python3 -I -c 'import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT, created_at TEXT)")
con.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?, ?)", (sys.argv[2], "2026-11-24T09:00:00.000Z"))
con.commit()' "$T3_DATA/statev2.sqlite" "$T3_TID"
git -C "$REPO" checkout -q -B "feat/$kp-100-thing" "$SHA"
t3_src() {
    HOME="$T3_HOME" bash "$(dirname "$SCRIPT")/../../cr/set-impl-family.sh" --model claude-opus-5-5 --source "$1" --actor launcher --worktree "$REPO" >/dev/null || exit 1
}
t3_fixture() { t3_src "t3:${1:-$T3_TID}"; }
unset T3_DIR
t3_run() {
    rc=0
    out="$(
        export HANDOVER_DIR="${T3_DOCS:-$tmp/t3-no-docs}" T3_USERDATA="${T3_DIR:-$T3_DATA}" STUB_JIRA_BASE="$tmp/bin/jira-stub" STUB_COMMENTS="$1"
        RUN_HOME="$T3_HOME" RUN_LAUNCH_CACHE="$TS_CACHE" RUN_JIRA_CMD="$tmp/bin/jira-comments-stub" run
    )" || rc=$?
}

reset_stubs; t3_fixture; t3_run "$TS_NEW"
check "21 t3: a comment newer than the thread's start with no TICKET-SEEN line: exit 1" "$rc" "1"
contains "21 t3: the refusal names the comment" "$out" "[FAIL] 21. $KP-100 has comment 10001"
reset_stubs; t3_fixture; STUB_BODY="$GREEN_BODY"'\nTICKET-SEEN 10001 widened Writes\n'; t3_run "$TS_NEW"
check "21 t3: the same comment confirmed in the PR body: exit 0" "$rc" "0"
contains "21 t3: ...and check 21 passes" "$out" "[PASS] 21."
reset_stubs; t3_fixture; t3_run '[{"id":"10006","created":"2026-11-24T08:30:00.000+0000","author":"Yotam","body":"before the agent"}]'
check "21 t3: a comment older than the thread needs no line: exit 0" "$rc" "0"
contains "21 t3: ...the pass names the start" "$out" "newer than the agent's start (2026-11-24T09:00:00.000Z)"
reset_stubs; t3_fixture; T3_DIR="$tmp/no-t3" t3_run "$TS_NEW"
check "21 t3: an unreadable start record with an unconfirmed comment: exit 1" "$rc" "1"
contains "21 t3: ...refused with the reason" "$out" "start record cannot be read (cannot read $tmp/no-t3/statev2.sqlite"
reset_stubs; t3_fixture "thread:gone"; t3_run "$TS_NEW"
check "21 t3: a thread T3 does not know: exit 1" "$rc" "1"
contains "21 t3: ...names the missing thread" "$out" "T3 has no record of thread thread:gone"
reset_stubs; t3_fixture; RUN_MODE=only7 t3_run "$TS_NEW"
check "21 t3: --only 7 refuses it too: exit 1" "$rc" "1"
contains "21 t3: --only 7 prints the FAIL" "$out" "[FAIL] 21."
reset_stubs; t3_fixture; STUB_PR_BRANCH=""; RUN_MODE=only7 t3_run "$TS_NEW"
check "21 t3: --only 7 with an unreadable head branch: exit 1" "$rc" "1"
contains "21 t3: ...check 21 refuses with the reason" "$out" "[FAIL] 21. ticket comments of $KP-100 cannot be checked: the PR head branch is unreadable"
reset_stubs; t3_fixture; STUB_PR_BRANCH=""; t3_run "$TS_NEW"
contains "21 t3: a full run with an unreadable head branch refuses check 21 too" "$out" "[FAIL] 21. ticket comments of $KP-100 cannot be checked: the PR head branch is unreadable"
reset_stubs; rm -f "$LEDGER"; STUB_PR_BRANCH=""; RUN_MODE=only7 t3_run "$TS_NEW"
notcontains "21 t3: with no ledger an unreadable head branch is not check 21's refusal" "$out" "head branch is unreadable"
python3 -I -c 'import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?, ?)", ("thread:delegated-task:x%3Adelegate-task%3Ahelper-a", "2026-11-24T09:00:00.000Z"))
con.commit()' "$T3_DATA/statev2.sqlite"
reset_stubs; t3_src helper-a; t3_run "$TS_NEW"
check "21 t3: a helper-name source with an unconfirmed comment: exit 1" "$rc" "1"
contains "21 t3: ...its thread gives the start" "$out" "newer than the agent's start (2026-11-24T09:00:00.000Z)"
reset_stubs; t3_src helper-a; STUB_BODY="$GREEN_BODY"'\nTICKET-SEEN 10001 widened Writes\n'; t3_run "$TS_NEW"
check "21 t3: a helper-name source with the line: exit 0" "$rc" "0"
reset_stubs; t3_src commit-lines; t3_run "$TS_OLD"
check "21 t3: a source that names no thread refuses even an old comment: exit 1" "$rc" "1"
contains "21 t3: ...no start record" "$out" "no start record names this branch"
reset_stubs; ts_fixture
sed 's/launched=2026-11-24T10:00:00Z/launched=2026-11-24T08:00:00Z/' "$TS_LOG" > "$TS_LOG.tmp" && mv "$TS_LOG.tmp" "$TS_LOG"
t3_fixture; T3_DOCS="$TS_ROOT" t3_run '[{"id":"10007","created":"2026-11-24T08:30:00.000+0000","author":"Yotam","body":"between the two starts"}]'
check "21 t3: a launch record older than the T3 thread counts: exit 1" "$rc" "1"
contains "21 t3: ...the earlier start is named" "$out" "newer than the agent's start (2026-11-24T08:00:00Z)"
reset_stubs; ts_fixture; t3_src helper-a; T3_DIR="$tmp/no-t3" T3_DOCS="$TS_ROOT" t3_run "$TS_NEW"
check "21 t3: a helper-name source with an unreadable database does not fall back to the launch record: exit 1" "$rc" "1"
contains "21 t3: ...refused with the reason" "$out" "start record cannot be read"
python3 -I -c 'import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?, ?)", ("thread:half", "2026-11-24T09:00:00.500Z"))
con.commit()' "$T3_DATA/statev2.sqlite"
reset_stubs; ts_fixture
sed 's/launched=2026-11-24T10:00:00Z/launched=2026-11-24T09:00:00Z/' "$TS_LOG" > "$TS_LOG.tmp" && mv "$TS_LOG.tmp" "$TS_LOG"
t3_fixture "thread:half"; T3_DOCS="$TS_ROOT" t3_run '[{"id":"10008","created":"2026-11-24T09:00:00.200+0000","author":"Yotam","body":"inside the second"}]'
check "21 t3: a launch in the same second as the thread, but earlier, counts: exit 1" "$rc" "1"
contains "21 t3: ...the launch is the start" "$out" "newer than the agent's start (2026-11-24T09:00:00Z)"
T3_OLD=$(GIT_AUTHOR_DATE="2026-11-23T12:00:00Z" GIT_COMMITTER_DATE="2026-11-23T12:00:00Z" git -C "$REPO" commit-tree "$SHA^{tree}" -p "$SHA" -m "feat(x): [$KP-100] the first agent" </dev/null)
T3_BETWEEN='[{"id":"10009","created":"2026-11-24T08:00:00.000+0000","author":"Yotam","body":"after the first commit, before the thread"}]'
reset_stubs; t3_fixture; SHA="$T3_OLD" t3_run "$T3_BETWEEN"
check "21 t3: a thread younger than the first commit is no start, the comment between is refused: exit 1" "$rc" "1"
contains "21 t3: ...the reason names the late start" "$out" "is later than the branch's oldest own commit (2026-11-23T12:00:00Z)"
reset_stubs; t3_fixture; STUB_BODY="$GREEN_BODY"'\nTICKET-SEEN 10009 read\n'; SHA="$T3_OLD" t3_run "$T3_BETWEEN"
contains "21 t3: ...with its line check 21 passes" "$out" "[PASS] 21."
unset RUN_MODE
reset_stubs; t3_fixture; TS_FAIL=1; STUB_COMMENTS_FAIL=1 t3_run "$TS_NEW"
check "21 t3: an unreadable comment list does not fail on its own: exit 0" "$rc" "0"
contains "21 t3: ...it is a WARN" "$out" "[WARN] 21. ticket comments of $KP-100 not checked"
unset TS_FAIL
python3 -I -c 'import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?, ?)", ("thread:earlier", "2026-11-24T08:00:00.000Z"))
con.commit()' "$T3_DATA/statev2.sqlite"
reset_stubs; t3_fixture; t3_fixture "thread:earlier"; t3_run "$TS_NEW"
contains "21 t3: several threads: the earliest start counts" "$out" "newer than the agent's start (2026-11-24T08:00:00.000Z)"
reset_stubs; t3_fixture; printf '{"kind":"lineage",\n' >> "$LEDGER"; t3_run "$TS_NEW"
check "21 t3: unreadable author rows: exit 1" "$rc" "1"
contains "21 t3: ...refused with the reason" "$out" "[FAIL] 21. ticket comments of $KP-100 cannot be checked: the author rows"

adopter_checks='{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"build","integration_id":15368},{"context":"deploy-gate","integration_id":999}]}}'
reset_stubs
STUB_MSS=BLOCKED
rc=0; out="$(STUB_REQ_RULES="[$adopter_checks]" run)" || rc=$?
check "11356-names-missing-required: exit 1" "$rc" "1"
contains "11356-names-missing-required: item 1 fails" "$out" "[FAIL] 1."
contains "11356-names-missing-required: names the check that never reported" "$out" "blocked by: required check deploy-gate never reported at the head"
notcontains "11356-names-missing-required: a green required check is not named" "$out" "blocked by: required check build"

reset_stubs
STUB_MSS=BLOCKED
rc=0; out="$(STUB_OR_RD=REVIEW_REQUIRED STUB_REQ_RULES="[$adopter_checks,{\"type\":\"pull_request\",\"parameters\":{\"required_approving_review_count\":2,\"require_code_owner_review\":true,\"require_last_push_approval\":false,\"required_review_thread_resolution\":false}}]" \
    STUB_ROLLUP='[{"name":"build","status":"COMPLETED","conclusion":"SUCCESS"},{"name":"deploy-gate","status":"COMPLETED","conclusion":"SUCCESS"}]' run)" || rc=$?
check "11356-names-owed-review: exit 1" "$rc" "1"
contains "11356-names-owed-review: names the owed review and its rule" "$out" "blocked by: review owed (reviewDecision=REVIEW_REQUIRED; main requires 2 approving reviews, a code-owner review)"
notcontains "11356-names-owed-review: green required checks are not named" "$out" "blocked by: required check"

reset_stubs
STUB_MSS=BLOCKED
rc=0; out="$(STUB_REQ_RULES='[{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"build"},{"context":"security/snyk (yotamleo)"}]}}]' \
    STUB_ROLLUP='[{"name":"build","status":"COMPLETED","conclusion":"SUCCESS"},{"context":"security/snyk (yotamleo)","state":"ERROR"}]' run)" || rc=$?
check "11356-names-nongating-required: exit 1" "$rc" "1"
contains "11356-names-nongating-required: names the required non-gating context" "$out" "blocked by: required check security/snyk (yotamleo)=ERROR — listed non-gating, but main requires it"

reset_stubs
STUB_MSS=BLOCKED
rc=0; out="$(STUB_OR_BASE_HEAD=0000000000000000000000000000000000000001 STUB_REQ_RULES="[$adopter_checks]" run)" || rc=$?
check "11356-head-moved: exit 1" "$rc" "1"
contains "11356-head-moved: a moved head names no blocker" "$out" "blocked by: unknown (the PR head moved during the read)"
notcontains "11356-head-moved: no check is attributed" "$out" "blocked by: required check"

reset_stubs
STUB_MSS=BLOCKED
rc=0; out="$(STUB_OR_BASE_HEAD='' STUB_REQ_RULES="[$adopter_checks]" run)" || rc=$?
check "11356-head-unreadable: exit 1" "$rc" "1"
contains "11356-head-unreadable: an empty head reads as unreadable, not moved" "$out" "blocked by: unknown (the PR head is unreadable)"

reset_stubs
STUB_MSS=BLOCKED
rc=0; out="$(STUB_OR_RULES_FAIL=1 STUB_OR_RD=REVIEW_REQUIRED STUB_UNRESOLVED=2 run)" || rc=$?
check "11356-set-unreadable: exit 1" "$rc" "1"
contains "11356-set-unreadable: says the required set is unreadable" "$out" "blocked by: unknown (the required checks of main are unreadable"
contains "11356-set-unreadable: still names the owed review" "$out" "blocked by: review owed (reviewDecision=REVIEW_REQUIRED"
contains "11356-set-unreadable: still names the threads, as a possible blocker" "$out" "may block: 2 unresolved review thread(s)"

reset_stubs
STUB_MSS=BLOCKED
rc=0; out="$(STUB_UNRESOLVED=1 STUB_REQ_RULES='[{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"build"}]}}]' run)" || rc=$?
check "11356-threads-only: exit 1" "$rc" "1"
contains "11356-threads-only: the thread is a possible blocker" "$out" "may block: 1 unresolved review thread(s)"
contains "11356-threads-only: the unexplained BLOCKED still gets the fallback" "$out" "blocked by: no unmet required check or review found"

C23_LIST="$tmp/core23-list"
printf '%s\n' scripts/handover/chief-kit/go.sh > "$C23_LIST"
C23_P=HIMMEL; K1="$C23_P-100"; K2="$C23_P-200"
C23_LOG="$tmp/core23.log"
export HIMMEL_JIRA_MIRROR="$tmp/mirror23"
mkdir -p "$HIMMEL_JIRA_MIRROR"
c23() { STUB_CORE_LIST="$C23_LIST" STUB_CORE_LOG="$C23_LOG" run; }

reset_stubs; : > "$C23_LOG"
STUB_FILES="scripts/handover/chief-kit/go.sh"
rc=0; out="$(c23)" || rc=$?
contains "23 core path, no spec: the item fails and names the path" "$out" "[FAIL] 23. core: $K1 scripts/handover/chief-kit/go.sh has no signed spec"
check "23 core path, no spec: --observe does not demote it" "$rc" "1"
contains "23 core path, no spec: core-check gets the checkout's core list and the project's mirror" "$(cat "$C23_LOG")" "release core-check --paths scripts/handover/chief-kit/go.sh --key $K1 --core-paths $REPO_ROOT/scripts/ci/core-paths.txt --mirror $tmp/mirror23"
contains "23 core path, no spec: spec-check runs for the core key" "$(cat "$C23_LOG")" "release spec-check --mirror $tmp/mirror23 $K1"
notcontains "23 core path, no spec: no change class is passed" "$(cat "$C23_LOG")" "--change-class"

reset_stubs
STUB_FILES="scripts/handover/chief-kit/go.sh"
out="$(STUB_SPEC_ANSWERS="$K1|SPEC ok $K1 specs/designs/x.md O-1" c23)" || true
contains "23 core path, signed spec: the item passes" "$out" "[PASS] 23. core: $K1 signed spec"

reset_stubs
STUB_FILES="scripts/handover/chief-kit/go-renamed.sh"
STUB_RENAMES="scripts/handover/chief-kit/go-renamed.sh scripts/handover/chief-kit/go.sh"
out="$(c23)" || true
contains "23 go.sh renamed out of the core list: judged by its old name" "$out" "[FAIL] 23. core: $K1 scripts/handover/chief-kit/go.sh has no signed spec"

reset_stubs
out="$(STUB_CORE_ANSWERS="$K1|CORE $K1 label core" c23)" || true
contains "23 core label, no core path, no spec: fails and names the label" "$out" "[FAIL] 23. core: $K1 label core has no signed spec"

reset_stubs
out="$(STUB_CORE_ANSWERS="$K1|BYPASS-NEEDS-SPEC $K1 bug no reviewed spec (bypass: bug $K1)" c23)" || true
contains "23 BYPASS-NEEDS-SPEC: fails as a core key with no signed spec" "$out" "[FAIL] 23. core: $K1 BYPASS-NEEDS-SPEC has no signed spec"

reset_stubs
out="$(STUB_CORE_ANSWERS="$K1|BYPASS $K1 operator O-9 decision 77" c23)" || true
contains "23 BYPASS: passes with its note" "$out" "[PASS] 23. core: BYPASS $K1 operator O-9 decision 77"

reset_stubs
out="$(c23)" || true
contains "23 no core path, no label: passes" "$out" "[PASS] 23. core: NOT-CORE"

reset_stubs
out="$(STUB_CORE_ANSWERS="$K1|UNKNOWN $K1" c23)" || true
contains "23 UNKNOWN: fails as unread" "$out" "[FAIL] 23. core: unread ($K1"
contains "23 UNKNOWN: names jira mirror, then ready-check again" "$out" "run jira mirror, then ready-check again"

reset_stubs
out="$(STUB_CORE_FAIL='the mirror cannot be read: EACCES' c23)" || true
contains "23 an erroring core-check: fails as unread with its own message" "$out" "[FAIL] 23. core: unread (release core-check for $K1 exited 1: error: the mirror cannot be read: EACCES)"

reset_stubs
STUB_PR_TITLE="feat(x): [$K1] [$K2] two tickets"
out="$(STUB_CORE_ANSWERS="$(printf '%s\n%s' "$K1|CORE $K1 label core" "$K2|BYPASS $K2 operator O-9 decision 77")" c23)" || true
contains "23 two keys: the worse answer wins" "$out" "[FAIL] 23. core: $K1 label core has no signed spec"
notcontains "23 two keys: the passing key does not pass the item" "$out" "[PASS] 23."

reset_stubs; : > "$C23_LOG"
STUB_PR_TITLE="feat(x): [$K1] [$K2] two tickets"
out="$(STUB_CORE_ANSWERS="$K2|CORE $K2 label core" c23)" || true
contains "23 two keys, second core: the item fails and names the second key" "$out" "[FAIL] 23. core: $K2 label core has no signed spec"
contains "23 two keys, second core: the first key was judged too" "$(cat "$C23_LOG")" "--key $K1"

reset_stubs
STUB_AUTHOR=app/dependabot; STUB_FILES="package.json"; STUB_PR_TITLE='chore(deps): bump left-pad from 1.0.0 to 1.0.1'
out="$(c23)" || true
contains "23 Dependabot dependency-only PR with no key: skips" "$out" "[PASS] 23. core: skipped (dependency-only PR, no key)"

reset_stubs
STUB_PR_TITLE='chore: tidy with no key'
out="$(c23)" || true
contains "23 another keyless PR: fails" "$out" "[FAIL] 23. core: no ticket key in the title"

reset_stubs
STUB_FILES="scripts/odd[1].sh"
out="$(c23)" || true
contains "23 a path core-check refuses as a glob: named in the FAIL" "$out" "[FAIL] 23. core: unread (release core-check for $K1 exited 1: error: release core-check: --paths takes file or directory paths; scripts/odd[1].sh is a glob)"

reset_stubs
STUB_FILES="scripts/handover/chief-kit/go.sh"
out="$(STUB_SPEC_ANSWERS="$K1|SPEC ok $K1 specs/designs/x.md O-1" STUB_SPEC_RC=1 c23)" || true
contains "23 spec-check says SPEC ok but exits 1: fails as unread" "$out" "[FAIL] 23. core: unread (release spec-check for $K1 exited 1: SPEC ok $K1"
notcontains "23 spec-check says SPEC ok but exits 1: never the signed-spec PASS" "$out" "[PASS] 23."

reset_stubs
STUB_FILES="$(printf '%s\n' scripts/x/run.sh 'scripts/handover/chief-kit/go.sh,x')"
out="$(c23)" || true
contains "23 a path with a comma: fails as unread and names it" "$out" "[FAIL] 23. core: unread (a PR path holds a comma, which --paths cannot carry: scripts/handover/chief-kit/go.sh,x)"

reset_stubs
out="$(STUB_CORE_LIST="$C23_LIST" RUN_MODE=only7 run)" || true
notcontains "23 is not part of --only 7" "$out" "23. core"

reset_stubs
STUB_FILES="scripts/handover/chief-kit/go.sh"
C23_CORE_FILE="$REPO_ROOT/scripts/ci/core-paths.txt"
c23_tree() {
    (cd "$REPO" && git status --porcelain --untracked-files=all)
    find "$HIMMEL_JIRA_MIRROR" -print | sort
    cksum < "$C23_CORE_FILE"
}
c23_before=$(c23_tree)
out="$(c23)" || true
contains "23 write-set control: the item ran" "$out" "[FAIL] 23. core:"
check "23 write-set control: no file written" "$(c23_tree)" "$c23_before"

C23_T="$tmp/core23-tree"
mkdir -p "$C23_T/scripts/handover" "$C23_T/scripts/ci"
cp -R "$HERE" "$C23_T/scripts/handover/chief-kit"
cp -R "$HERE/../../lib" "$C23_T/scripts/lib"
cp "$HERE/../../ci/core-paths.txt" "$C23_T/scripts/ci/core-paths.txt"
C23_H="$C23_T/scripts/lib/core-spec-lines.sh"
c23_copy() { RUN_SCRIPT="$C23_T/scripts/handover/chief-kit/ready-check.sh" c23; }
c23_helper() { cp "$HERE/../../lib/core-spec-lines.sh" "$C23_H"; printf '%s\n' "$1" >> "$C23_H"; }

reset_stubs; c23_helper 'core_spec_lines() { echo "PASS shared-gate-mark"; }'
out="$(c23_copy)" || true
contains "23 calls the shared gate" "$out" "[PASS] 23. core: shared-gate-mark"

reset_stubs; c23_helper 'core_spec_lines() { :; }'
out="$(c23_copy)" || true
contains "23 an empty core gate fails as unread" "$out" "[FAIL] 23. core: unread (the core gate gave no result)"

reset_stubs; printf '%s\n' 'return 1' > "$C23_H"
out="$(c23_copy)" || true
contains "23 a broken core-spec-lines.sh fails as unread" "$out" "[FAIL] 23. core: unread (cannot run the core gate with "

reset_stubs; rm -f "$C23_H"
out="$(c23_copy)" || true
contains "23 no core-spec-lines.sh: fails as unread" "$out" "[FAIL] 23. core: unread (no core-spec-lines.sh at "

reset_stubs; c23_helper "core_key() { [ \"\$1\" = $K2 ] || echo 'PASS NOT-CORE'; }"
STUB_PR_TITLE="feat(x): [$K1] [$K2] two tickets"
out="$(c23_copy)" || true
contains "23 one of two keys gives no result: fails as unread" "$out" "[FAIL] 23. core: unread (no core result for $K2)"
notcontains "23 one of two keys gives no result: no PASS" "$out" "[PASS] 23."
unset HIMMEL_JIRA_MIRROR

echo "---"
if [ "$fails" -eq 0 ]; then
    echo "ALL PASS"
    exit 0
else
    echo "$fails FAILED"
    exit 1
fi
