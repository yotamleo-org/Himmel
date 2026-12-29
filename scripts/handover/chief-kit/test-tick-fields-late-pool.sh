#!/usr/bin/env bash
# shellcheck disable=SC2059  # the ticket-key prefix is spliced into printf format text on purpose
# PLATFORM GUARD: The chief kit is Linux-only
# (pgrep, atq, suite locks, and claudex/konsole); this Bash 3.2 suite
# exercises that platform-specific script.
# shellcheck disable=SC2015  # `[ cond ] && pass || fail`: pass() cannot fail, so A && B || C is if-then-else here
# shellcheck disable=SC2154  # fails is set by the sourced tick-test-fixture.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
HASH='#'
KP=HIMMEL
kp=$(printf '%s' "$KP" | tr '[:upper:]' '[:lower:]')
if ! { [ -r "$HERE/tick-test-fixture.sh" ] && . "$HERE/tick-test-fixture.sh"; } 2>/dev/null; then
    printf 'FAIL - %s (tick-test-fixture.sh missing, unreadable or failing to load)\n' "$(basename "$0")"
    exit 1
fi
same() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (got '$2', want '$3')"; fi; }
cpu9342() {
    local out="$1" t; shift
    t="$( { TIMEFORMAT='%U %S'; time "$@" >"$out" 2>/dev/null; } 2>&1 )"
    printf '%s\n' "$t" | tr , . | LC_ALL=C awk 'END { printf "%d", ($1 + $2) * 1000 }'
}
# shellcheck disable=SC2016  # the stub's own $vars expand when it runs, not here
spin9342='i=0; while [ $i -lt 2000000 ]; do i=$((i+1)); done'

OW="$W/ow-mirror/HIMMEL"; mkdir -p "$OW"
mk_ow() {
    printf -- '---\nkey: "HIMMEL-%s"\ntype: "%s"\nstatus: "%s"\nstatusCategory: "x"\npriority: "Medium"\nlabels: []\nfixVersions: []\nparent: null\nlinks:\n  blocks: []\n  blocked_by: []\n  relates: []\n---\n\n# HIMMEL-%s: t%s\n\n## Description\n\nbody\n' \
        "$1" "$3" "$2" "$1" "$1" > "$OW/HIMMEL-$1.md"
}
cat > "$W/ow-gh" <<'STUB'
#!/usr/bin/env bash
[ -z "${OW_GH_FAIL:-}" ] || exit 1
[ "$2" = list ] && case "$*" in *merged*) [ -z "${OW_MERGED_FAIL:-}" ] || exit 1; printf '%b' "${OW_MERGED_ROWS:-}" ;; *headRefName*) printf '%b' "${OW_PR_ROWS:-}" ;; esac
exit 0
STUB
chmod +x "$W/ow-gh"
{ git init -q -b main "$W/ow-main" && git -C "$W/ow-main" -c user.name=t -c user.email=t@e.x -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q --allow-empty -m init; } \
    || { fail "the ow-main fixture repo could not be created"; exit 1; }
mk_ow 901 "In Progress" Task
mk_ow 902 "In Review" Task
mk_ow 904 "To Do" Task

pd_doc="$W/handover/pool-chief.md"
printf '%s\n' '# chief' '' '## Live state' \
    'pool-disposition: '"$KP"'-4 question operator decision 268' \
    'pool-disposition: '"$KP"'-5 slice '"$KP"'-900' \
    'pool-disposition: '"$KP"'-6 close PR 3905' \
    'pool-disposition: '"$KP"'-7 question' \
    'pool-disposition: '"$KP"'-999 question operator decision 268' \
    '' '## Results' 'pool-disposition: '"$KP"'-8 question not live state' > "$pd_doc"
printf '%s\n' \
    '# disposition '"$KP"'-1 in-flight owned by worker N1' \
    '# disposition '"$KP"'-2 collision scripts/a.sh held by PR #20' \
    '# disposition '"$KP"'-3 blocker '"$KP"'-900 (In Progress, live)' \
    '# disposition '"$KP"'-4 label operator-decision' \
    '# disposition '"$KP"'-5 classification BLOCKED: broad task' \
    '# disposition '"$KP"'-6 listed MERGED-NOT-CLOSED' \
    '# disposition '"$KP"'-7 listed LOCAL' \
    '# disposition '"$KP"'-8 below --top 7' \
    '# disposition '"$KP"'-9 blocker '"$KP"'-901 (not in mirror)' \
    '# disposition '"$KP"'-10 collision scripts/b.sh held by listed '"$KP"'-7' \
    '# disposition '"$KP"'-11 blocker '"$KP"'-902 (reopened live)' \
    '# disposition '"$KP"'-12 blocker-unknown '"$KP"'-903' > "$W/pool.rows"
pd_out="$(bash "$SUT" --pool-dispositions --doc "$pd_doc" < "$W/pool.rows" 2>/dev/null)"
contains 'pool counts in-flight as dispositioned, not a disjoint fifth bucket' "$pd_out" '# pool-counts 12/1/8/4'
not_contains 'a reopened-live blocker is not left unresolved' "$pd_out" '# pool-unresolved blocker '"$KP"'-11 '
not_contains 'a blocker-unknown row is not left unresolved' "$pd_out" '# pool-unresolved blocker-unknown '"$KP"'-12 '
contains 'malformed chief decisions remain named and unresolved' "$pd_out" '# pool-unresolved invalid '"$KP"'-7 '
contains 'a non-Live-state decision never dispositions a key' "$pd_out" '# pool-unresolved below '"$KP"'-8 '
contains 'an unread blocker is not a named live blocker' "$pd_out" '# pool-unresolved blocker '"$KP"'-9 '
contains 'a listed candidate is not a live file holder' "$pd_out" '# pool-unresolved collision '"$KP"'-10 '
contains 'unknown chief decision keys stay visible until corrected' "$pd_out" '# pool-unresolved invalid '"$KP"'-999 '
same 'standalone pool mode resolves handover-relative document paths' "$(bash "$SUT" --pool-dispositions --doc pool-chief.md < "$W/pool.rows" 2>/dev/null)" "$pd_out"
same 'standalone pool mode resolves extensionless document names' "$(bash "$SUT" --pool-dispositions --doc pool-chief < "$W/pool.rows" 2>/dev/null)" "$pd_out"

pd_inv_doc="$W/handover/pool-inv-chief.md"
printf '%s\n' '# chief' '' '## Live state' \
    'pool-disposition: '"$KP"'-4 question operator decision 268' \
    'pool-disposition: '"$KP"'-5 slice '"$KP"'-900' \
    'pool-disposition: '"$KP"'-999 question operator decision 268' \
    '' '## Results' > "$pd_inv_doc"
printf '%s\n' \
    '# disposition '"$KP"'-4 label operator-decision' \
    '# disposition '"$KP"'-5 classification BLOCKED: broad task' > "$W/pool-inv.rows"
pd_inv_out="$(bash "$SUT" --pool-dispositions --doc "$pd_inv_doc" < "$W/pool-inv.rows" 2>/dev/null)"
contains 'all real tickets dispositioned with one unknown annotation keeps undispositioned at 0' "$pd_inv_out" '# pool-counts 2/0/2/0'
contains 'unknown annotation is counted separately in # pool-invalid' "$pd_inv_out" '# pool-invalid 1'
contains 'unknown annotation still emits # pool-unresolved invalid for the waiter' "$pd_inv_out" '# pool-unresolved invalid '"$KP"'-999 '
{ cat "$W/handover/pool-inv-chief.md"; printf '\n## Live state\npool-disposition: '"$KP"'-999 question operator decision 269\n'; } > "$W/handover/pool-inv-twice.md"
pd_twice_out="$(bash "$SUT" --pool-dispositions --doc "$W/handover/pool-inv-twice.md" < "$W/pool-inv.rows" 2>/dev/null)"
contains 'two invalid annotation lines for one ticket count as two' "$pd_twice_out" '# pool-invalid 2'
grep -v "$KP-999" "$pd_inv_doc" > "$W/handover/pool-inv-clean.md"
pd_clean_out="$(bash "$SUT" --pool-dispositions --doc "$W/handover/pool-inv-clean.md" < "$W/pool-inv.rows" 2>/dev/null)"
contains 'removing the unknown annotation keeps open=dispositioned=2 and undispositioned=0' "$pd_clean_out" '# pool-counts 2/0/2/0'
not_contains 'removing the unknown annotation clears # pool-invalid' "$pd_clean_out" '# pool-invalid '
not_contains 'removing the unknown annotation clears # pool-unresolved' "$pd_clean_out" '# pool-unresolved '

po_doc="$W/handover/own-chief.md"
printf '%s\n' '# chief' '' '## Live state' \
    'pool-disposition: '"$KP"'-21 question will look at it after the release' \
    'pool-disposition: '"$KP"'-22 close PR 3905' \
    'pool-disposition: '"$KP"'-23 question operator decision 268' \
    'pool-disposition: '"$KP"'-24 slice '"$KP"'-900' \
    'pool-disposition: '"$KP"'-25 question O-123' \
    'pool-disposition: '"$KP"'-26 slice worker N5619 is on it' \
    'pool-disposition: '"$KP"'-27 slice '"$KP"'-27' \
    'pool-disposition: '"$KP"'-28 question SHA-256 pending the release' \
    'pool-disposition: '"$KP"'-29 question the ISO-8601 parser, then '"$KP"'-900' \
    '' '## Results' > "$po_doc"
for n in 21 22 23 24 25 26 27 28 29; do printf '# disposition HIMMEL-%s listed LOCAL\n' "$n"; done > "$W/own.rows"
printf '# disposition '"$KP"'-30 in-flight owned by worker N5619\n' >> "$W/own.rows"
po_rc=0
po_out="$(bash "$SUT" --pool-dispositions --doc "$po_doc" < "$W/own.rows" 2>/dev/null)" || po_rc=$?
same 'a free-text promise with no owner leaves the tick printing (rc 0)' "$po_rc" 0
contains 'only reference-shaped targets and a worker the dispatcher names count as handled' "$po_out" '# pool-counts 10/1/4/6'
contains 'a free-text promise is unresolved as unowned' "$po_out" '# pool-unresolved unowned '"$KP"'-21 '
contains 'the unowned line says what it lacks and quotes the line' "$po_out" 'names no owner or observable end: '"$KP"'-21 question will look at it after the release'
contains 'a target that names only the ticket itself is unowned' "$po_out" '# pool-unresolved unowned '"$KP"'-27 '
not_contains 'a PR target is owned' "$po_out" '# pool-unresolved unowned '"$KP"'-22 '
not_contains 'a decision id target is owned' "$po_out" '# pool-unresolved unowned '"$KP"'-23 '
not_contains 'a ticket target is owned' "$po_out" '# pool-unresolved unowned '"$KP"'-24 '
contains 'an ask-record form with no store is unowned' "$po_out" '# pool-unresolved unowned '"$KP"'-25 '
contains 'a fabricated worker number is refused' "$po_out" '# pool-unresolved unowned '"$KP"'-26 '
contains 'a hyphenated word that is not a project key is unowned' "$po_out" '# pool-unresolved unowned '"$KP"'-28 '
contains 'a project key that is not at the start of the target is unowned' "$po_out" '# pool-unresolved unowned '"$KP"'-29 '
not_contains 'a worker the dispatcher names as holding the key needs no decision line' "$po_out" '# pool-unresolved unowned '"$KP"'-30 '

printf '%s\n' \
    '# dropped from v1: 2 of 5 To Do (blocker 1, owned 1)' \
    'RESUME	'"$KP"'-31	Medium	v1	resume one	files=a.sh	status=In Progress	last=-' \
    'RESUME	'"$KP"'-32	Medium	v1	resume two	files=b.sh	status=In Progress	last=-' \
    'DESIGN	'"$KP"'-33	NO-SPEC	Medium	v1	design	files=-' \
    'MERGED-NOT-CLOSED	'"$KP"'-34	Medium	v1	needs a close	files=-	status=In Review	last=-' \
    'RESUME-HELD	'"$KP"'-35	Medium	v1	held	files=-' \
    '# disposition '"$KP"'-31 listed RESUME' \
    '# disposition '"$KP"'-32 listed RESUME' \
    '# disposition '"$KP"'-33 listed DESIGN' \
    '# disposition '"$KP"'-34 listed MERGED-NOT-CLOSED' \
    '# disposition '"$KP"'-36 blocker '"$KP"'-900 (In Progress, live)' > "$W/dispatchable.rows"
dp_out="$(DOC='' bash "$SUT" --pool-dispositions < "$W/dispatchable.rows" 2>/dev/null)"
same 'RESUME and DESIGN rows are dispatchable' "$(printf '%s\n' "$dp_out" | sed -n 's/^# pool-dispatchable //p' | paste -sd, -)" ''"$KP"'-31,'"$KP"'-32,'"$KP"'-33'
contains 'a row that needs a close is left out with its reason' "$dp_out" '# pool-left-out '"$KP"'-34 listed MERGED-NOT-CLOSED'
contains 'a blocked ticket is left out with its reason' "$dp_out" '# pool-left-out '"$KP"'-36 blocker '"$KP"'-900 (In Progress, live)'
not_contains 'a held RESUME row is not dispatchable' "$dp_out" '# pool-dispatchable '"$KP"'-35'
not_contains 'a dispatchable row is not left out' "$dp_out" '# pool-left-out '"$KP"'-31 '

for old_flag in --legs --legs-from; do
    old_rc=0
    old_out="$(bash "$SUT" "$old_flag" x 2>&1)" || old_rc=$?
    [ "$old_rc" = 2 ] && pass "$old_flag exits 2" || fail "$old_flag exited $old_rc"
    contains "$old_flag prints the script's usage" "$old_out" 'usage: tick.sh'
    not_contains "$old_flag is not a missing function" "$old_out" 'command not found'
done

export TICK_DEADLINE_SEC=1200 TICK_POOL_WAIT=300
PD="$W/pd-mirror/HIMMEL"; mkdir -p "$PD"
for n in 901 902 904; do sed 's/fixVersions: \[\]/fixVersions: ["v1.1.3"]/' "$OW/HIMMEL-$n.md" > "$PD/HIMMEL-$n.md"; done
printf 'v1.1.3\tfalse\t\n' > "$W/pd-mirror/HIMMEL.versions.tsv"
printf '# chief\n\n## Live state\npool-disposition: '"$KP"'-904 question operator decision 268\n' > "$pd_doc"
# shellcheck disable=SC2016  # the fixture expands arguments when the classifier runs
printf '#!/bin/sh\nfor k in "$@"; do printf "%%s\\tLOCAL-NATIVE\\tstub\\n" "$k"; done\n' > "$W/pd-classify"
chmod +x "$W/pd-classify"
pd_rows='4001\tfix: ['"$KP"'-901] x\tfix/'"$kp"'-901-x\n'
pd_tick="$(NEXT_DISPATCH_MIRROR="$PD" NEXT_DISPATCH_GH_CMD="$W/ow-gh" NEXT_DISPATCH_CLASSIFY_CMD="$W/pd-classify" OW_PR_ROWS="$pd_rows" TOKEN='' bash "$SUT" --doc "$pd_doc" 2>/dev/null)"
contains 'a real tick uses the shared pool interpretation with PR ownership and chief decisions' "$pd_tick" ' pool=3/1/2/1 '
not_contains 'a real tick with only known annotations prints no pool-invalid=' "$pd_tick" ' pool-invalid='
pdn_doc="$W/handover/pool-invalid-tick.md"
{ cat "$pd_doc"; printf 'pool-disposition: '"$KP"'-999 question operator decision 268\n'; } > "$pdn_doc"
pdn_tick="$(NEXT_DISPATCH_MIRROR="$PD" NEXT_DISPATCH_GH_CMD="$W/ow-gh" NEXT_DISPATCH_CLASSIFY_CMD="$W/pd-classify" OW_PR_ROWS="$pd_rows" TOKEN='' bash "$SUT" --doc "$pdn_doc" 2>/dev/null)"
contains 'a real tick prints pool-invalid= for an unknown annotation' "$pdn_tick" ' pool-invalid=1 '

PDI="$W/pdi-mirror/HIMMEL"; mkdir -p "$PDI" "$W/ic-dir"
cp "$PD"/*.md "$PDI"/; cp "$W/pd-mirror/HIMMEL.versions.tsv" "$W/pdi-mirror/HIMMEL.versions.tsv"
ic_doc="$W/ic-dir/$KP-8336-chief.md"; cp "$pd_doc" "$ic_doc"
ic_tick() { NEXT_DISPATCH_MIRROR="$PDI" NEXT_DISPATCH_GH_CMD="$W/ow-gh" NEXT_DISPATCH_CLASSIFY_CMD="$W/pd-classify" OW_PR_ROWS='4001\tfix: ['"$KP"'-901] x\tfix/'"$kp"'-901-x\n' TICK_STATE_DIR="$W/ic-state" TOKEN='' bash "$SUT" "$@" --doc "$ic_doc" 2>/dev/null; }
not_contains 'with no versionless operator ticket the tick prints no INTAKE=' "$(ic_tick)" ' INTAKE='
not_contains 'with no focus-chains.json the tick prints no chains=' "$(ic_tick)" ' chains='
sed -e 's/^labels: \[\]/labels: ["operator-directed"]/' -e 's/904/905/g' "$OW/$KP-904.md" > "$PDI/$KP-905.md"
sed -e 's/^statusCategory: "x"/statusCategory: "Done"/' -e 's/904/906/g' "$OW/$KP-904.md" > "$PDI/$KP-906.md"
sed -e 's/^body$/statusCategory: "Done"/' -e 's/904/907/g' "$OW/$KP-904.md" > "$PDI/$KP-907.md"
rm -rf "$W/ic-state"
contains 'a versionless operator-directed ticket shows as INTAKE=<n> beside pool=' "$(ic_tick)" ' INTAKE=1 '
ia_now="$(date +%s)"; ia_clock="$W/handover/inbox/N61.md.wait.intake"
rm -f "$ia_clock"
not_contains 'INTAKE above 0 with no waiter clock file prints the count and no INTAKE-AGE' "$(ic_tick)" ' INTAKE-AGE='
contains 'INTAKE above 0 with no waiter clock file still prints INTAKE=1' "$(ic_tick)" ' INTAKE=1 '
printf '%s\n0\n' "$((ia_now - 7 * 3600 - 60))" > "$ia_clock"
contains 'INTAKE above 0 with a clock 7 h old prints INTAKE-AGE=7h beside INTAKE=1' "$(ic_tick)" ' INTAKE=1 INTAKE-AGE=7h'
contains 'the plain tick intake: line carries the oldest age' "$(ic_tick --verbose)" 'intake: 1 (oldest 7h)'
printf '%s\n0\n' "$((ia_now - 3 * 3600 - 60))" > "$W/handover/inbox/N65.md.wait.intake"
contains 'the oldest of several waiter clocks wins' "$(ic_tick)" ' INTAKE-AGE=7h'
rm -f "$W/handover/inbox/N65.md.wait.intake"
ic_stderr() { NEXT_DISPATCH_MIRROR="$PDI" NEXT_DISPATCH_GH_CMD="$W/ow-gh" NEXT_DISPATCH_CLASSIFY_CMD="$W/pd-classify" OW_PR_ROWS='4001\tfix: ['"$KP"'-901] x\tfix/'"$kp"'-901-x\n' TICK_STATE_DIR="$W/ic-state" TOKEN='' bash "$SUT" --doc "$ic_doc" >/dev/null 2>"$W/ic-err"; cat "$W/ic-err"; }
for ia_bad_clock in 'garbage' '18446744073709551616'; do
    printf '%s\n0\n' "$ia_bad_clock" > "$ia_clock"
    ia_bad="$(ic_tick)"; ia_rc=$?
    same "a clock line '$ia_bad_clock' leaves the tick exiting 0" "$ia_rc" 0
    contains "a clock line '$ia_bad_clock' still prints INTAKE=1" "$ia_bad" ' INTAKE=1 '
    not_contains "a clock line '$ia_bad_clock' prints no INTAKE-AGE" "$ia_bad" ' INTAKE-AGE='
    not_contains "a clock line '$ia_bad_clock' prints no error naming the clock" "$(ic_stderr)" 'wait.intake'
done
printf '%s\n0\n' "$((ia_now - 7 * 3600 - 60))" > "$ia_clock"
rm -f "$PDI/$KP-905.md"; rm -rf "$W/ic-state"
ia_zero="$(ic_tick)"; ia_rc=$?
same 'INTAKE at 0 leaves the tick exiting 0' "$ia_rc" 0
contains 'INTAKE at 0 still prints the pool field of a real tick' "$ia_zero" ' pool='
not_contains 'INTAKE at 0 prints no INTAKE field and no age, whatever the clock file says' "$ia_zero" ' INTAKE'
ia_zero_v="$(ic_tick --verbose)"; ia_rc=$?
same 'INTAKE at 0 leaves the verbose tick exiting 0' "$ia_rc" 0
contains 'INTAKE at 0 reads intake: 0 on the plain line' "$ia_zero_v" 'intake: 0'
not_contains 'INTAKE at 0 prints no oldest age on the plain line' "$ia_zero_v" 'oldest'
sed -e 's/^labels: \[\]/labels: ["operator-directed"]/' -e 's/904/905/g' "$OW/$KP-904.md" > "$PDI/$KP-905.md"
rm -f "$ia_clock"; rm -rf "$W/ic-state"
printf '[{"name":"c","steps":[{"key":"'"$KP"'-901"},{"key":"'"$KP"'-906"},{"key":"'"$KP"'-904"},{"key":"'"$KP"'-907"}]},{"drain":"x"}]\n' > "$W/ic-dir/focus-chains.json"
contains 'a focus-chains.json that lists a Done step shows chains=STALE:<done>/<steps>; a Done line in a description is not a Done step' "$(ic_tick)" ' chains=STALE:1/4'
printf '[{"name":"c","steps":[{"key":"'"$KP"'-901"},{"key":"'"$KP"'-904"},{"key":"'"$KP"'-907"}]}]\n' > "$W/ic-dir/focus-chains.json"
not_contains 'a focus-chains.json with no Done step prints no chains=, whatever its descriptions quote' "$(ic_tick)" ' chains='
printf '[{"name":"c","steps":[{"key":"'"$KP"'-901"},{"key":"'"$KP"'-904"},{"key":"'"$KP"'-999"}]}]\n' > "$W/ic-dir/focus-chains.json"
contains 'a chain step with no readable mirror file reads chains: skip, not ok' "$(ic_tick --verbose)" 'chains: skip'
printf '[{"name":"c","steps":[{"key":"'"$KP"'-901"},{"key":"'"$KP"'-904"}]}]\n' > "$W/ic-dir/focus-chains.json"
contains 'a chain whose steps all read and none is Done reads chains: ok' "$(ic_tick --verbose)" 'chains: ok'

if [ -n "$_TIMEOUT_BIN" ]; then
    real_scripts="$(cd "$HERE/../.." && pwd)"
    sk="$W/slowrepo/scripts"
    mkdir -p "$sk/handover/chief-kit"
    for f in "$real_scripts"/*; do [ "${f##*/}" = handover ] || ln -s "$f" "$sk/${f##*/}"; done
    for f in "$real_scripts"/handover/*; do [ "${f##*/}" = chief-kit ] || ln -s "$f" "$sk/handover/${f##*/}"; done
    for f in "$HERE"/*; do [ "${f##*/}" = next-dispatchable.sh ] || ln -s "$f" "$sk/handover/chief-kit/${f##*/}"; done
    pool_ev="$W/pool-ev"; mkdir -p "$pool_ev/bin"; : > "$pool_ev/hold"
    # shellcheck disable=SC2016  # the stub's own $vars expand when it runs, not here
    printf '#!/usr/bin/env bash\ncase " $* " in *" --dispositions "*) : > %q; n=0; while [ -e %q ] && [ "$n" -lt 3000 ]; do sleep 0.1; n=$((n+1)); done ;; esac\nexec bash %q "$@"\n' "$pool_ev/started" "$pool_ev/hold" "$HERE/next-dispatchable.sh" > "$sk/handover/chief-kit/next-dispatchable.sh"
    # shellcheck disable=SC2016  # the stub's own $vars expand when it runs, not here
    printf '#!/usr/bin/env bash\n[ "$1" != 0.25 ] || echo poll >> %q\nexec %q "$@"\n' "$pool_ev/polls" "$(command -v sleep)" > "$pool_ev/bin/sleep"
    chmod +x "$pool_ev/bin/sleep"
    pd_slow() { NEXT_DISPATCH_MIRROR="$PD" NEXT_DISPATCH_GH_CMD="$W/ow-gh" NEXT_DISPATCH_CLASSIFY_CMD="$W/pd-classify" OW_PR_ROWS='4001\tfix: ['"$KP"'-901] x\tfix/'"$kp"'-901-x\n' TICK_POOL_WAIT=1 TICK_SECTION_WAIT=0 TICK_STATE_DIR="$W/pd-slow-state" TOKEN='' PATH="$pool_ev/bin:$PATH" "$_TIMEOUT_BIN" -k 2 120 bash "$sk/handover/chief-kit/tick.sh" --doc "$pd_doc" 2>/dev/null; }
    pd_slow_out="$(pd_slow)"; pd_rc=$?
    [ "$pd_rc" -eq 0 ] && pass 'a slow pool snapshot never holds the tick past its budget' || fail "a slow pool snapshot held the tick until the 120 s ceiling (rc $pd_rc)"
    pd_polls="$(grep -c poll "$pool_ev/polls" 2>/dev/null)"
    if [ "${pd_polls:-0}" -ge 1 ] && [ "$pd_polls" -le 4 ]; then pass 'the tick polls a running snapshot for its 1 s TICK_POOL_WAIT and no longer'; else fail "the tick polled a running snapshot ${pd_polls:-0} times at 0.25 s, want 1 to 4 for a 1 s pool wait"; fi
    contains 'the tick reads pool=? until the slow snapshot lands' "$pd_slow_out" ' pool=? '
    for _ in $(seq 1 1200); do [ ! -e "$pool_ev/started" ] || break; sleep 0.1; done
    same 'the snapshot was started and had written no rows when the tick returned' "$([ -e "$pool_ev/started" ] && echo started) $(find "$W/pd-slow-state" -name 'tick-pool-*.rows' 2>/dev/null | wc -l | tr -d ' ')" 'started 0'
    rm -f "$pool_ev/hold"
    for l in "$W/pd-slow-state"/tick-pool-*.lock; do [ ! -e "$l" ] || flock -w 120 "$l" true; done
    contains 'the next tick counts from the finished snapshot' "$(pd_slow)" ' pool=3/1/2/1 '
    # shellcheck disable=SC2016  # the wrapper's own $vars expand when it runs, not here
    printf '#!/usr/bin/env bash\ncase " $* " in *" --dispositions "*) [ -z "${SPIN:-}" ] || { %s; } ;; esac\nexec bash %q "$@"\n' "$spin9342" "$HERE/next-dispatchable.sh" > "$sk/handover/chief-kit/next-dispatchable.sh"
    pd_cpu9342() { rm -rf "$W/pd-cpu-state"; cpu9342 "$W/pd-cpu-line" env SPIN="$1" TOKEN= NEXT_DISPATCH_MIRROR="$PD" NEXT_DISPATCH_GH_CMD="$W/ow-gh" NEXT_DISPATCH_CLASSIFY_CMD="$W/pd-classify" OW_PR_ROWS='4001\tfix: ['"$KP"'-901] x\tfix/'"$kp"'-901-x\n' TICK_STATE_DIR="$W/pd-cpu-state" bash "$sk/handover/chief-kit/tick.sh" --doc "$pd_doc"; }
    pd_base9342="$(pd_cpu9342 '')"
    contains 'the control tick counts from the snapshot it waited for' "$(cat "$W/pd-cpu-line")" ' pool=3/1/2/1 '
    pd_spin9342="$(pd_cpu9342 1)"
    contains 'the spinning snapshot lands in the tick that launched it' "$(cat "$W/pd-cpu-line")" ' pool=3/1/2/1 '
    if [ $((pd_spin9342 - pd_base9342)) -lt 1000 ]; then pass 'a pool snapshot the tick waits out adds none of its CPU to the tick'; else fail "a pool snapshot added $((pd_spin9342 - pd_base9342)) ms of CPU to the tick (spin ${pd_spin9342} ms, control ${pd_base9342} ms)"; fi
else
    skip 'a slow pool snapshot never holds the tick: no timeout'
fi

S2="$W/s2"; SM="$S2/mirror/HIMMEL"; mkdir -p "$SM" "$S2/quota" "$W/handover"
mk_s2() {
    printf -- '---\nkey: "HIMMEL-%s"\ntype: "Task"\nstatus: "%s"\nstatusCategory: "%s"\npriority: "Medium"\nlabels: []\nfixVersions: ["v1.1.3"]\nparent: null\nlinks:\n  blocks: []\n  blocked_by: []\n  relates: []\n---\n\n# HIMMEL-%s: t\n\n## Description\n\nbody\n' \
        "$1" "$2" "$3" "$1" > "$SM/HIMMEL-$1.md"
}
mk_s2 901 Done Done
mk_s2 902 "In Progress" "In Progress"
printf 'v1.1.3\tfalse\t\n' > "$S2/mirror/HIMMEL.versions.tsv"
cat > "$S2/ps-gh" <<'STUB'
#!/usr/bin/env bash
[ -z "${PS_GH_FAIL:-}" ] || exit 1
case "$*" in *"api graphql"*) ;; *) exit 1 ;; esac
out=""
for n in $(printf '%s\n' "$*" | grep -oE 'issueOrPullRequest\(number:[0-9]+\)' | grep -oE '[0-9]+'); do
    case "$n" in
        999001) v='{"__typename":"PullRequest","state":"CLOSED"}' ;;
        999002) v='{"__typename":"PullRequest","state":"MERGED"}' ;;
        *) v=null ;;
    esac
    out="${out:+$out,}\"p$n\":$v"
done
printf '{"data":{"repository":{%s}}}\n' "$out"
STUB
chmod +x "$S2/ps-gh"
S2ST="$S2/st-none"
s2() { env TICK_STATE_DIR="$S2ST" NEXT_DISPATCH_MIRROR="$SM" HIMMEL_QUOTA_DIR="$S2/quota" TICK_GH_CMD="$S2/ps-gh" GH_READ_OFF=1 TOKEN='' "$@"; }
s2_doc() {
    { printf '# chief\n\n## Live state\n'; cat; printf '\n## Results\n'; } > "$W/handover/$1.md"
    printf '%s' "$W/handover/$1.md"
}
s2_lines() {
    printf '%s\n' \
        'pool-disposition: '"$KP"'-141 question after PR #999001 the doctor edit' \
        'pool-disposition: '"$KP"'-142 question after '"$KP"'-901 drafted in ZA-1' \
        'pool-disposition: '"$KP"'-143 question after '"$KP"'-902 the rest' \
        'pool-disposition: '"$KP"'-144 question after PR #999002 shipped'
}
printf '%s\n' '# disposition '"$KP"'-141 listed LOCAL' '# disposition '"$KP"'-142 listed LOCAL' '# disposition '"$KP"'-143 listed LOCAL' \
    '# disposition '"$KP"'-144 in-flight owned by worker N1' > "$S2/rows"
s2_produce() {
    local doc="$1" out sf; shift
    s2 env "$@" bash "$SUT" --pool-holds --doc "$doc" > /dev/null 2>&1
    out="$(s2 env "$@" bash "$SUT" --pool-stale --doc "$doc" --prior "$S2ST/none.out" 2>/dev/null)"
    sf="$(printf '%s\n' "$out" | sed -n 's/^# stale-file=//p')"
    [ -n "$sf" ] || return 1
    mkdir -p "$(dirname "$sf")"
    printf '%s\n' "$out" > "$sf"
    printf '%s' "$sf"
}
s2_pd() { s2 bash "$SUT" --pool-dispositions --doc "$1" < "$S2/rows" 2>/dev/null; }
s2_tick() {
    local doc="$1" l rc; shift
    s2 env NEXT_DISPATCH_GH_CMD="$W/ow-gh" NEXT_DISPATCH_CLASSIFY_CMD="$W/pd-classify" TICK_POOL_WAIT=0 "$@" bash "$SUT" --doc "$doc" > /dev/null 2>&1
    rc=$?
    for l in "$S2ST"/tick-pool-*.lock; do [ ! -e "$l" ] || flock "$l" true; done
    [ "$rc" -eq 0 ] || fail "s2_tick $doc: the tick exited $rc"
    return "$rc"
}
# shellcheck disable=SC2012  # the names are the cksum producer's digits, never odd characters
s2_file() { ls "$S2ST"/tick-pool-stale-*.out 2>/dev/null | head -n 1; }
n141() { grep -c "^STALE-DISPOSITION $KP-141 line=[0-9a-f]\{12\} PR#999001=CLOSED$1\$" "$2"; }

S2ST="$S2/st-r20"
s2_a="$(s2_lines | s2_doc r20-a)"
s2_produce "$s2_a" > /dev/null
r20="$(s2_pd "$s2_a")"
contains 'R20 a stale key moves from disposed to unresolved and nothing else' "$r20" '# pool-counts 4/1/2/2'
contains 'R20 the unresolved line names the class, the key and the gone targets' "$r20" '# pool-unresolved stale '"$KP"'-141 its pool-disposition target is gone: PR#999001=CLOSED; re-decide or rewrite the line'
contains 'R20 a Done ticket target is stale too' "$r20" '# pool-unresolved stale '"$KP"'-142 its pool-disposition target is gone: '"$KP"'-901=Done; re-decide or rewrite the line'
p143=''"$KP"'-143 '
same 'R21 the open-target line stays disposed' "$(printf '%s\n' "$r20" | grep '^# pool-unresolved' | grep -c "$p143")" 0
not_contains 'R21b an owned key with a stale line stays disposed' "$r20" '# pool-unresolved stale '"$KP"'-144 '
same 'R21b its stale line is still in the file' "$(grep -c '^STALE-DISPOSITION '"$KP"'-144 ' "$(s2_file)")" 1
same 'every saved file opens with its mirror and its own path' "$(head -n 2 "$(s2_file)")" "# mirror=$(realpath -m "$SM")
${HASH} stale-file=$(s2_file)"

S2ST="$S2/st-ctl"
same 'no stale file counts as today' "$(s2_pd "$s2_a" | sed -n 's/^# pool-counts //p')" '4/1/4/0'
S2ST="$S2/st-r20"
s2_x="$(s2_lines | sed 's/$/ again/' | s2_doc ctl-x)"
same "another doc's stale file counts as today" "$(s2_pd "$s2_x" | sed -n 's/^# pool-counts //p')" '4/1/4/0'

s2_lines | s2_doc r8 > /dev/null; S2ST="$S2/st-r8"; rm -rf "$S2ST"; mkdir -p "$S2ST"
s2_tick "$W/handover/r8.md"
f8="$(s2_file)"
same 'R8 the main tick writes the stale file' "$(head -n 1 "$f8" 2>/dev/null)" "# mirror=$SM"
p8='^STALE-DISPOSITION '"$KP"'-14[124] '
same 'R8 it holds the stale keys of the doc, not the owned one skipped' "$(grep -c "$p8" "$f8" 2>/dev/null)" 3
cp "$f8" "$S2/r8.good"

S2ST="$S2/st-r8"
PS_GH_FAIL=1 s2_tick "$W/handover/r8.md"
same 'R8b a failed read after a good one carries the stale line' "$(n141 ' carried' "$f8")" 1
contains 'R8b and the key stays unresolved' "$(s2_pd "$W/handover/r8.md")" '# pool-unresolved stale '"$KP"'-141 its pool-disposition target is gone: PR#999001=CLOSED; re-decide or rewrite the line'
cp "$S2/r8.good" "$f8"
PS_GH_FAIL=1 s2_tick "$W/handover/r8.md"
p141='^STALE-DISPOSITION '"$KP"'-141 '
same 'R8b the carried line differs from the read one only by its marker' "$(sed 's/ carried$//' "$f8" | grep "$p141")" "$(grep "$p141" "$S2/r8.good")"

s2_lines | s2_doc r8c > /dev/null; S2ST="$S2/st-r8c"; rm -rf "$S2ST"; mkdir -p "$S2ST"
s2_tick "$W/handover/r8c.md"
s2_lines | sed 's/^\(pool-disposition: '"$KP"'-141 question\) .*/\1 operator decision 268/' | s2_doc r8c > /dev/null
PS_GH_FAIL=1 s2_tick "$W/handover/r8c.md"
same 'R8c a rewritten line is not carried' "$(grep -c '^STALE-DISPOSITION '"$KP"'-141 ' "$(s2_file)")" 0
not_contains 'R8c the rewritten key counts as disposed' "$(s2_pd "$W/handover/r8c.md")" '# pool-unresolved stale '"$KP"'-141 '

s2_lines | sed 's/'"$KP"'-901 drafted/'"$KP"'-901 and PR #999001 drafted/' | s2_doc r8d > /dev/null; S2ST="$S2/st-r8d"; rm -rf "$S2ST"; mkdir -p "$S2ST"
s2_tick "$W/handover/r8d.md"
same 'R8d 142 is stale with a key and a PR target before the failed read' "$(grep -c '^STALE-DISPOSITION '"$KP"'-142 line=[0-9a-f]\{12\} '"$KP"'-901=Done PR#999001=CLOSED$' "$(s2_file)")" 1
mk_s2 901 "In Progress" "In Progress"
PS_GH_FAIL=1 s2_tick "$W/handover/r8d.md"
same 'R8d a key target read open is not carried' "$(grep -c '^STALE-DISPOSITION '"$KP"'-142 ' "$(s2_file)")" 0
not_contains 'R8d the key counts as disposed' "$(s2_pd "$W/handover/r8d.md")" '# pool-unresolved stale '"$KP"'-142 '
mk_s2 901 Done Done

s2_lines | s2_doc r8e > /dev/null; S2ST="$S2/st-r8e"; rm -rf "$S2ST"; mkdir -p "$S2ST"
s2_tick "$W/handover/r8e.md"
s2_lines | sed 's/^\(pool-disposition: '"$KP"'-141 .*\)$/\1 and PR #999002/' | s2_doc r8e > /dev/null
PS_GH_FAIL=1 s2_tick "$W/handover/r8e.md"
same 'R8e an extended line is not carried' "$(grep -c '^STALE-DISPOSITION '"$KP"'-141 ' "$(s2_file)")" 0

S2ST="$S2/st-r8"
cp "$S2/r8.good" "$f8"
touch -d '-6 hours' "$f8"  # gnu-ok: chief kit is Linux-only
contains 'R8f an aged file still demotes an unchanged line' "$(s2_pd "$W/handover/r8.md")" '# pool-unresolved stale '"$KP"'-141 '
s2_lines | sed 's/^\(pool-disposition: '"$KP"'-141 .*\)$/\1 and more/' | s2_doc r8g > /dev/null
not_contains 'R8g an aged file releases a changed line' "$(s2_pd "$W/handover/r8g.md")" '# pool-unresolved stale '"$KP"'-141 '

S2ST="$S2/st-r8h"; rm -rf "$S2ST"; mkdir -p "$S2ST"
s2_lines | s2_doc r8h-a > /dev/null
s2_tick "$W/handover/r8h-a.md"
s2_lines | s2_doc r8h-b > /dev/null
PS_GH_FAIL=1 s2_tick "$W/handover/r8h-b.md"
# shellcheck disable=SC2012  # the names are the cksum producer's digits, never odd characters
fb="$(ls -t "$S2ST"/tick-pool-stale-*.out | head -n 1)"
same 'R8h the successor writes a file of its own that holds the carried 141 line' "$(n141 ' carried' "${fb:-/dev/null}")" 1
contains 'R8h and its consumer counts 141 unresolved' "$(s2_pd "$W/handover/r8h-b.md")" '# pool-unresolved stale '"$KP"'-141 '
s2_lines | s2_doc r8h-b2 > /dev/null
contains 'R8h cut producer: the consumer falls back to the newest same-mirror file' "$(s2_pd "$W/handover/r8h-b2.md")" '# pool-unresolved stale '"$KP"'-141 '
s2_lines | s2_doc r8h-b3 > /dev/null
printf 'main\tgraphql\t10\t5000\t%s\t%s\tok\n' "$(( $(date +%s) + 3600 ))" "$(date +%s)" > "$S2/quota/quota.tsv"
s2_pu="$(s2 bash "$SUT" --pool-stale --doc "$W/handover/r8h-b3.md" --prior "$S2ST/none.out" 2>/dev/null)"
rm -f "$S2/quota/quota.tsv"
p141c='^STALE-DISPOSITION '"$KP"'-141 .* carried$'
same 'R8h quota gate: under --prior the carried 141 line survives the gate refusing' "$(printf '%s\n' "$s2_pu" | grep -c "$p141c")" 1
same 'R8h quota gate: its field still names the key and reads ?' "$(printf '%s\n' "$s2_pu" | sed -n 's/^pool-stale=//p')" '3:'"$KP"'-141,'"$KP"'-142,'"$KP"'-144,?'
s2_lines | sed 's/^\(pool-disposition: '"$KP"'-141 .*\)$/\1!/' | s2_doc r8h-c > /dev/null
PS_GH_FAIL=1 s2_tick "$W/handover/r8h-c.md"
not_contains 'R8h control: a 141 line that differs by one character carries nothing' "$(s2_pd "$W/handover/r8h-c.md")" '# pool-unresolved stale '"$KP"'-141 '

G15="$S2/g15"; git init -q "$G15"; mkdir -p "$S2/notrepo"
g15() { GIT_COMMITTER_DATE="$1" GIT_AUTHOR_DATE="$1" git -C "$G15" -c user.name=t -c user.email=t@t commit -q --allow-empty -m "$2" && git -C "$G15" rev-parse --short HEAD; }
g15 2026-11-08T10:00:00Z 'base' > /dev/null
sub15a='['"$KP"'-902] B1 the first slice'; sub15b='['"$KP"'-902] B2 the second slice'
c15a="$(g15 2026-11-09T12:00:00Z "$sub15a")"
c15b="$(g15 2026-11-09T15:00:00Z "$sub15b")"
s3_produce() {
    local out sf
    s2 bash "$SUT" --pool-holds --doc "$1" --repo "$2" > /dev/null 2>&1
    out="$(s2 bash "$SUT" --pool-stale --doc "$1" --repo "$2" --prior "$3" 2>/dev/null)"
    sf="$(printf '%s\n' "$out" | sed -n 's/^# stale-file=//p')"
    [ -n "$sf" ] || return 1
    mkdir -p "$(dirname "$sf")"
    printf '%s\n' "$out" > "$sf"
    printf '%s' "$sf"
}
s3_lines() { s2_lines | sed 's/^\(pool-disposition: '"$KP"'-143 .*\)$/\1 (ZZ 11-08)/'; }
S2ST="$S2/st-r15"; rm -rf "$S2ST"; mkdir -p "$S2ST"
d15="$(s3_lines | s2_doc HIMMEL-nextleg-2026-11-10ZZ-r15)"
f15="$(s3_produce "$d15" "$G15" "$S2ST/none.out")"
r15="$(s2_pd "$d15")"
u15="# pool-unresolved changed $KP-143 $KP-902 merged $c15a since the line was written: re-read and stamp (<LL> <MM-DD> <HH:MM>Z)"
contains 'R15 a changed key counts as unresolved, beside the two stale ones' "$r15" '# pool-counts 4/1/1/3'
contains 'R15 the unresolved text names the oldest merge since the anchor and the literal stamp to add' "$r15" "$u15"
p15="^CHANGED-DISPOSITION $KP-143 .* via $KP-902 $c15b "
same 'R15 the detail line names the newest merge' "$(grep -c "$p15" "${f15:-/dev/null}")" 1
s3_produce "$d15" "$G15" "$f15" > /dev/null
same 'R15 a second run prints the same unresolved text' "$(s2_pd "$d15" | grep '^# pool-unresolved changed ')" "$u15"
s3_produce "$d15" "$S2/notrepo" "$f15" > /dev/null
p19='^CHANGED-DISPOSITION '"$KP"'-143 .* carried$'
same 'R19 a failed git read carries the changed line' "$(grep -c "$p19" "${f15:-/dev/null}")" 1
contains 'R19 and the key stays unresolved changed' "$(s2_pd "$d15")" "$u15"

S2ST="$S2/st-r15t"; rm -rf "$S2ST"; mkdir -p "$S2ST"
s3_tick() {
    local l out
    out="$(s2 env NEXT_DISPATCH_GH_CMD="$W/ow-gh" NEXT_DISPATCH_CLASSIFY_CMD="$W/pd-classify" TICK_POOL_WAIT=0 bash "$SUT" --doc "$1" 2>/dev/null)"
    for l in "$S2ST"/tick-pool-*.lock; do [ ! -e "$l" ] || flock "$l" true; done
    printf '%s\n' "$out"
}
# shellcheck disable=SC2016  # the backticks are the doc's literal project-line markup, not a command
{ printf 'The project this console is FOR is **`%s`**.\n' "$G15"; s3_lines; } | s2_doc HIMMEL-nextleg-2026-11-10ZZ-r15t > /dev/null
contains 'R15 the compact line shows a non-zero pool-changed=' "$(s3_tick "$W/handover/HIMMEL-nextleg-2026-11-10ZZ-r15t.md")" ' pool-changed=1:'"$KP"'-143'
# shellcheck disable=SC2016  # the backticks are the doc's literal project-line markup, not a command
{ printf 'The project this console is FOR is **`%s`**.\n' "$G15"; s2_lines; } | s2_doc HIMMEL-nextleg-2026-11-10ZZ-r15z > /dev/null
not_contains 'R15 the compact line hides pool-changed=0' "$(s3_tick "$W/handover/HIMMEL-nextleg-2026-11-10ZZ-r15z.md")" 'pool-changed='

cat > "$S2/ps-gh-race" <<'STUB'
#!/usr/bin/env bash
[ -z "${PS_GH_STARTED:-}" ] || : > "$PS_GH_STARTED"
sleep "${PS_GH_SLEEP:-0}"
case "$*" in *"api graphql"*) ;; *) exit 1 ;; esac
printf '{"data":{"repository":{"p999001":{"__typename":"PullRequest","state":"%s"},"p999002":{"__typename":"PullRequest","state":"MERGED"}}}}\n' "${PS_GH_STATE:-CLOSED}"
STUB
chmod +x "$S2/ps-gh-race"
S2ST="$S2/st-race"; rm -rf "$S2ST"; mkdir -p "$S2ST"
s2_lines | s2_doc race > /dev/null
s2_tick "$W/handover/race.md" TICK_GH_CMD="$S2/ps-gh-race" PS_GH_SLEEP=12 PS_GH_STATE=CLOSED PS_GH_STARTED="$S2/race-started" &
s2_race_pid=$!
for _ in $(seq 1 100); do [ ! -e "$S2/race-started" ] || break; sleep 0.2; done
same 'R22 the slow first read started before the second tick runs' "$([ -e "$S2/race-started" ] && echo yes || echo no)" yes
s2_tick "$W/handover/race.md" TICK_GH_CMD="$S2/ps-gh-race" PS_GH_STATE=OPEN
same 'R22 the later tick exits 0' "$?" 0
wait "$s2_race_pid"
same 'R22 the slower older tick exits 0' "$?" 0
same 'R22 the later run clears the verdict and the slower older run does not put it back' "$(grep -c "$p141" "$(s2_file)")" 0

FT="$W/ft12097"; mkdir -p "$FT/mirror/HIMMEL" "$FT/state" "$FT/rel" "$FT/stub-jira"
mk_ft() {
    printf -- '---\nkey: "HIMMEL-%s"\ntype: "Task"\nstatus: "%s"\nstatusCategory: "x"\npriority: "Medium"\nlabels: []\nfixVersions: ["v1.0.1"]\nparent: null\nlinks:\n  blocks: []\n  blocked_by: []\n  relates: []\n---\n\n# HIMMEL-%s: %s\n\n## Description\n\nEdit scripts/lib/ft12097-%s.sh only.\n\nDoD\n- the row is green\n\nProof\n- a RED row that fails before the change\n' \
        "$1" "$2" "$1" "$3" "$1" > "$FT/mirror/HIMMEL/HIMMEL-$1.md"
}
mk_ft 9201 "To Do" "parked to do"
mk_ft 9202 "In Progress" "parked in progress nobody holds"
mk_ft 9203 "IN CI" "parked in ci"
mk_ft 9204 "IN CI" "parked in ci with a merged pr"
printf 'v1.0.1\tfalse\t\n' > "$FT/mirror/HIMMEL.versions.tsv"
cat > "$FT/stub-jira/index.js" <<'NCEOF'
const a = process.argv.slice(2);
if (a[0] === 'release' && a[1] === 'core-check') for (const k of a.slice(a.indexOf('--key') + 1)) console.log('NOT-CORE ' + k);
else { console.error('stub jira: unknown command ' + a.join(' ')); process.exit(2); }
NCEOF
python3 -I - "$FT/record.jsonl" "$KP" <<'PYEOF'
import hashlib, json, sys
cand = {'plan': {'buckets': [{'id': 'held', 'title': 'Held', 'hold': 'operator', 'waves': [[(sys.argv[2] + '-9201'), (sys.argv[2] + '-9202'), (sys.argv[2] + '-9203'), (sys.argv[2] + '-9204')]]}]}, 'overlay': None}
canon = json.dumps(cand, sort_keys=True, separators=(',', ':'), ensure_ascii=False)
row = {'rev': 1, 'prev': '', 'confirm': hashlib.sha256(('0\n' + canon).encode()).hexdigest()[:12], 'at': '2026-12-02T00:00:00Z', 'by': 'fixture',
       'decision': 1001, 'words': 'fixture words', 'yes': 'fixture yes', 'plan': cand['plan'], 'overlay': None}
open(sys.argv[1], 'w').write(json.dumps(row, separators=(',', ':'), ensure_ascii=False) + '\n')
PYEOF
ft_doc="$FT/chief.md"
printf '# chief\n\n## Live state\n\nfill-order: %s r1\n\n## Results\n' "$FT/record.jsonl" > "$ft_doc"
ft_rows="$(OW_MERGED_ROWS='4950\tfix: ['"${KP}"'-9204] merged\tfix/'"${kp}"'-9204-m\n' NEXT_DISPATCH_MIRROR="$FT/mirror/HIMMEL" NEXT_DISPATCH_GH_CMD="$W/ow-gh" NEXT_DISPATCH_GIT_DIR="$W/ow-main" NEXT_DISPATCH_MAIN_REF=main \
    NEXT_DISPATCH_JIRA_CLI="$FT/stub-jira/index.js" bash "$HERE/next-dispatchable.sh" --dispositions --no-classify --top 1000 --doc "$ft_doc" --owners ${KP}-999 2>/dev/null)"
ft_why='held by fill-order r1: bucket held (waits on operator)'
for n in 9201 9202 9203 9204; do
    contains "fill-order-disposed: the dispatcher says parked HIMMEL-$n is held by the record" "$ft_rows" "# disposition HIMMEL-$n $ft_why"
done
ft_pd="$(printf '%s\n' "$ft_rows" | HIMMEL_RELEASE_STATE_DIR="$FT/rel" TICK_STATE_DIR="$FT/state" bash "$SUT" --pool-dispositions --doc "$ft_doc" 2>/dev/null)"
for n in 9201 9202 9203 9204; do
    not_contains "fill-order-disposed: parked HIMMEL-$n is no # pool-unresolved line" "$ft_pd" "# pool-unresolved held HIMMEL-$n"
done
not_contains 'fill-order-disposed: the real dispatcher output leaves no key unresolved' "$ft_pd" '# pool-unresolved'
ft_k1=${KP}-9201; ft_k2=${KP}-9202
ft_canned="$(printf '# disposition %s %s\n# disposition %s held by someone else\n' "$ft_k1" "$ft_why" "$ft_k2" | HIMMEL_RELEASE_STATE_DIR="$FT/rel" TICK_STATE_DIR="$FT/state" bash "$SUT" --pool-dispositions --doc "$ft_doc" 2>/dev/null)"
not_contains 'fill-order-disposed: a canned held-by-fill-order reason is dispositioned' "$ft_canned" '# pool-unresolved held '"${KP}"'-9201'
contains 'fill-order-disposed control: any other reason still goes unresolved' "$ft_canned" '# pool-unresolved held '"${KP}"'-9202 held by someone else'

if [ "$fails" -eq 0 ]; then
    printf '%s\n' 'PASS - test-tick-fields-late-pool.sh'
    exit 0
fi
printf 'FAIL - test-tick-fields-late-pool.sh (%s failure(s))\n' "$fails"
exit 1
