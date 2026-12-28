#!/usr/bin/env bash
# shellcheck disable=SC2059  # the ticket-key prefix is spliced into printf format text on purpose
# PLATFORM GUARD: The chief kit is Linux-only
# (pgrep, atq, /tmp suite locks, and claudex/konsole); this Bash 3.2 suite
# exercises that platform-specific script.
# shellcheck disable=SC2015  # `[ cond ] && pass || fail`: pass() cannot fail, so A && B || C is if-then-else here
# shellcheck disable=SC2154  # fails is set by the sourced tick-test-fixture.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
KP=HIMMEL
kp=$(printf '%s' "$KP" | tr '[:upper:]' '[:lower:]')
if ! { [ -r "$HERE/tick-test-fixture.sh" ] && . "$HERE/tick-test-fixture.sh"; } 2>/dev/null; then
    printf 'FAIL - %s (tick-test-fixture.sh missing, unreadable or failing to load)\n' "$(basename "$0")"
    exit 1
fi
same() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (got '$2', want '$3')"; fi; }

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
ow_tick() { NEXT_DISPATCH_MIRROR="$OW" NEXT_DISPATCH_GH_CMD="$W/ow-gh" NEXT_DISPATCH_GIT_DIR="$W/ow-main" NEXT_DISPATCH_MAIN_REF=main bash "$SUT" 2>/dev/null; }
ow_of() { printf '%s\n' "$1" | tr ' ' '\n' | sed -n 's/^orphans-wip=//p'; }
mk_ow 901 "In Progress" Task
mk_ow 902 "In Review" Task
mk_ow 903 "In Progress" Epic
mk_ow 904 "To Do" Task
owa="$(ow_of "$(ow_tick)")"
[ "$owa" = "2:$KP-901,$KP-902" ] && pass 'orphans-wip= counts the orphans and names them (Epic and To Do excluded)' || fail "orphans-wip= is '$owa'"
owb_rows='4001\tfix: ['"$KP"'-901] x\tfix/'"$kp"'-901-x\n'
owb="$(ow_of "$(OW_PR_ROWS="$owb_rows" ow_tick)")"
[ "$owb" = "1:$KP-902" ] && pass 'orphans-wip= drops a ticket an open PR cites' || fail "orphans-wip= with a PR is '$owb'"
owc="$(ow_of "$(OW_GH_FAIL=1 ow_tick)")"
[ "$owc" = "?" ] && pass 'orphans-wip= is ? when the PR read fails, not an all-clear' || fail "orphans-wip= on gh failure is '$owc'"
owd="$(ow_of "$(NEXT_DISPATCH_MIRROR="$W/no-such-mirror" bash "$SUT" 2>/dev/null)")"
[ "$owd" = "skip" ] && pass 'orphans-wip= is skip without a Jira mirror' || fail "orphans-wip= without a mirror is '$owd'"
for n in 905 906 907 908; do mk_ow "$n" "In Progress" Task; done
owe="$(ow_of "$(ow_tick)")"
[ "$owe" = "6" ] && pass 'orphans-wip= names no keys above five' || fail "orphans-wip= with six is '$owe'"
contains '--verbose labels orphans-wip' "$(NEXT_DISPATCH_MIRROR="$OW" NEXT_DISPATCH_GH_CMD="$W/ow-gh" NEXT_DISPATCH_GIT_DIR="$W/ow-main" NEXT_DISPATCH_MAIN_REF=main bash "$SUT" --verbose 2>/dev/null)" 'orphans-wip: 6'

OW_SAVE="$OW"; OW="$W/ow-inci-mirror/HIMMEL"; mkdir -p "$OW"
mk_ow 921 "IN CI" Task
mk_ow 922 "IN CI" Task
OW_MERGED_ROWS='4400\tfix: ['"$KP"'-921] x\tfix/'"$kp"'-921-x\n'
owi="$(ow_of "$(OW_MERGED_ROWS="$OW_MERGED_ROWS" ow_tick)")"
[ "$owi" = "2:$KP-921,$KP-922" ] && pass 'orphans-wip= counts an IN CI ticket with a merged PR and one with no PR' || fail "orphans-wip= with IN CI tickets is '$owi'"
owj_rows='4401\tfix: ['"$KP"'-921] y\tfix/'"$kp"'-921-y\n'
owj="$(ow_of "$(OW_MERGED_ROWS="$OW_MERGED_ROWS" OW_PR_ROWS="$owj_rows" ow_tick)")"
[ "$owj" = "1:$KP-922" ] && pass 'orphans-wip= drops an IN CI ticket an open PR cites' || fail "orphans-wip= with an IN CI open PR is '$owj'"
owk="$(ow_of "$(OW_MERGED_FAIL=1 ow_tick)")"
[ "$owk" = "?" ] && pass 'orphans-wip= is ? when the merged-PR read fails, not an all-clear' || fail "orphans-wip= on merged read failure is '$owk'"
OW="$OW_SAVE"

cat > "$W/ow-gh-hung" <<'STUB'
#!/usr/bin/env bash
sleep 3
STUB
chmod +x "$W/ow-gh-hung"
owc_fresh() { for l in "$W"/owc/tick-resume-*.lock; do [ ! -e "$l" ] || flock "$l" true; done; rm -rf "$W/owc"; mkdir -p "$W/owc"; }
owc_tick() { TICK_POOL_WAIT=0 TICK_STATE_DIR="$W/owc" NEXT_DISPATCH_MIRROR="$OW" NEXT_DISPATCH_GH_CMD="$W/ow-gh" NEXT_DISPATCH_GIT_DIR="$W/ow-main" NEXT_DISPATCH_MAIN_REF=main bash "$SUT" 2>/dev/null; }
owc_age() { printf '%s\n' "$1" | tr ' ' '\n' | sed -n 's/^orphans-wip-age=//p'; }
if [ -n "$_TIMEOUT_BIN" ]; then
    owc_fresh
    t0="$(date +%s)"
    owh="$(TICK_POOL_WAIT=0 TICK_SECTION_WAIT=1 NEXT_DISPATCH_GH_CMD="$W/ow-gh-hung" TICK_STATE_DIR="$W/owc" NEXT_DISPATCH_MIRROR="$OW" bash "$SUT" 2>/dev/null)"
    t1="$(date +%s)"
    if [ $((t1 - t0)) -lt 15 ]; then pass 'a hung resume scan costs the tick only its short wait'; else fail "a hung resume scan held the tick $((t1 - t0))s"; fi
    contains 'a hung resume scan still yields the worker state' "$owh" ' workers=N61:FRESH'
    same 'a hung resume scan with no cache reads ?, never an all-clear' "$(ow_of "$owh")" '?'
    same 'no scan cache means no orphans-wip-age field' "$(owc_age "$owh")" ''
else
    skip 'resume scan timing rows: no timeout binary'
fi
owc_fresh
owf="$(owc_tick)"
same 'a finished scan serves its count' "$(ow_of "$owf")" 6
case "$(owc_age "$owf")" in [0-9]*s) pass 'a served scan carries its age' ;; *) fail "orphans-wip-age is '$(owc_age "$owf")'" ;; esac
owc_rows="$(ls "$W"/owc/tick-resume-*.rows)"
touch -d '5 minutes ago' "$owc_rows"  # gnu-ok: chief kit is Linux-only
owg="$(TICK_ORPHANS_MIN_SECS=3600 OW_GH_FAIL=1 owc_tick)"
same 'a tick inside the cadence serves the cached scan' "$(ow_of "$owg")" 6
case "$(owc_age "$owg")" in 30[0-9]s) pass 'the cached scan reports its true age' ;; *) fail "cached orphans-wip-age is '$(owc_age "$owg")'" ;; esac
printf '# tick-resume-scan ok\nRESUME\t'"$KP"'-111\tMedium\t-\tt\nRESUME\t'"$KP"'-901\tMedium\t-\tt\nRESUME\t'"$KP"'-902\tMedium\t-\tt\n' > "$owc_rows"
same 'cached rows name their keys, minus a ticket a worker took since the scan' "$(ow_of "$(TICK_ORPHANS_MIN_SECS=3600 owc_tick)")" '2:'"$KP"'-901,'"$KP"'-902'
touch -d '2 hours ago' "$owc_rows"  # gnu-ok: chief kit is Linux-only
owl="$(TICK_ORPHANS_MIN_SECS=86400 owc_tick)"
same 'a scan past its TTL reads ?, never an all-clear' "$(ow_of "$owl")" '?'
case "$(owc_age "$owl")" in 72[0-9][0-9]s) pass 'an expired scan still shows how old it is' ;; *) fail "expired orphans-wip-age is '$(owc_age "$owl")'" ;; esac
printf 'RESUME\t'"$KP"'-901\n' > "$owc_rows"
owm="$(TICK_ORPHANS_MIN_SECS=86400 owc_tick)"
same 'a corrupt scan cache reads ?, never an all-clear' "$(ow_of "$owm")" '?'
same 'a corrupt scan cache carries no age' "$(owc_age "$owm")" ''
printf '# tick-resume-scan ok\n' > "$owc_rows"
same 'a scan that found nothing reads 0' "$(ow_of "$(TICK_ORPHANS_MIN_SECS=86400 owc_tick)")" 0

mk_ow 911 "Done" Task
mk_ow 912 "wont do" Task
for n in 911 912; do sed 's/^statusCategory: "x"$/statusCategory: "Done"/' "$OW/HIMMEL-$n.md" > "$OW/HIMMEL-$n.md.new" && mv "$OW/HIMMEL-$n.md.new" "$OW/HIMMEL-$n.md"; done
pc_doc="$W/handover/$KP-6602-chief.md"
printf '%s\n' '# chief' '' '## Live state' 'priority: 911 | 912(K1) 904 | 901(+911) 9999' '' '## Results' > "$pc_doc"
pc_tick() { NEXT_DISPATCH_MIRROR="$OW" NEXT_DISPATCH_GH_CMD="$W/ow-gh" TOKEN='' bash "$SUT" "$@" 2>/dev/null; }
contains 'closed keys on the priority line show as pool-closed=<closed>/<total>' "$(pc_tick --doc "$pc_doc")" ' pool-closed=2/5'
contains '--verbose labels pool-closed' "$(pc_tick --doc "$pc_doc" --verbose)" 'pool-closed: 2/5'
printf '%s\n' '## Live state' 'priority: 904 901' > "$pc_doc"
not_contains 'a priority line with no closed key hides pool-closed' "$(pc_tick --doc "$pc_doc")" 'pool-closed'
not_contains 'no --doc hides pool-closed' "$(pc_tick)" 'pool-closed'
mk_prio() {
    printf -- '---\nkey: "HIMMEL-%s"\ntype: "Task"\nstatus: "x"\nstatusCategory: "%s"\npriority: "Medium"\nlabels: []\nfixVersions: %s\nparent: null\nlinks:\n  blocks: []\n  blocked_by: []\n  relates: []\n---\n\n# HIMMEL-%s: t\n' \
        "$1" "$2" "$3" "$1" > "$OW/HIMMEL-$1.md"
}
absent() {
    local n="$1" s="$2" o; shift 2; o="$(pc_tick "$@")"
    case "$o" in *"TICK "*) not_contains "$n" "$o" "$s" ;; *) fail "$n (the tick printed no TICK line)" ;; esac
}
pr_keys=""
for n in $(seq 8101 8180); do mk_prio "$n" Done '["v1.1.3"]'; pr_keys="$pr_keys $n"; done
mk_prio 8190 "To Do" '["v1.1.5"]'
mk_prio 8191 "To Do" '["v1.1.3"]'
pr_doc="$W/handover/$KP-8072-chief.md"
printf '%s\n' '# chief' '' '## Live state' "priority:$pr_keys 8191" 'focus-version: v1.1.3' '' '## Results' > "$pr_doc"
contains 'a line with 1 open key of 81 shows prio=1/81' "$(pc_tick --doc "$pr_doc")" ' prio=1/81 '
contains 'a line with 1 open key of 81 gives WARN prio-stale' "$(pc_tick --doc "$pr_doc")" ' prio-stale=WARN:low'
contains '--verbose labels prio and the prio-stale WARN' "$(pc_tick --doc "$pr_doc" --verbose)" 'prio-stale: WARN:low'
printf '%s\n' '## Live state' 'priority: 8101 8190 8191' 'focus-version: v1.1.3' > "$pr_doc"
contains 'an open v1.1.5 key with focus-version v1.1.3 makes the WARN name the key' "$(pc_tick --doc "$pr_doc")" ' prio-stale=WARN:'"$KP"'-8190@v1.1.5'
absent 'the off-version WARN is quiet when the key matches' ''"$KP"'-8191@' --doc "$pr_doc"
printf '%s\n' '## Live state' 'priority: 8191 904' 'focus-version: v1.1.3' > "$pr_doc"
contains 'a live line shows prio=<open>/<total>' "$(pc_tick --doc "$pr_doc")" ' prio=2/2 '
absent 'a live on-version line has no prio-stale' 'prio-stale' --doc "$pr_doc"
printf '%s\n' '## Live state' 'workers: none' > "$pr_doc"
absent 'no priority: line hides prio' ' prio' --doc "$pr_doc"
DOC='' absent 'no --doc and no exported DOC hides prio' ' prio='
printf '%s\n' '# chief' '' '## Live state' 'pool-disposition: '"$KP"'-7120 slice '"$KP"'-911 then the rest' '' '## Results' > "$pc_doc"
contains 'a disposition whose blocker is Done shows as pool-stale=<n>:<KEY>' "$(pc_tick --doc "$pc_doc")" ' pool-stale=1:'"$KP"'-7120'
contains '--verbose labels pool-stale' "$(pc_tick --doc "$pc_doc" --verbose)" 'pool-stale: 1:'"$KP"'-7120'
not_contains 'a nothing-unversioned mirror hides residual-unversioned' "$(pc_tick --doc "$pc_doc")" 'residual-unversioned'
printf '%s\n' '## Live state' 'pool-disposition: '"$KP"'-7120 slice '"$KP"'-904 then the rest' > "$pc_doc"
pc_tick --doc "$pc_doc" >/dev/null && pass 'the tick exits 0 on a doc with an open blocker' || fail 'the tick exits 0 on a doc with an open blocker'
contains 'a disposition whose blocker is still open reads the all-clear pool-stale=0' "$(pc_tick --doc "$pc_doc")" ' pool-stale=0'
contains 'no --doc falls back to the exported DOC and reads pool-stale=0' "$(DOC="$pc_doc" pc_tick)" ' pool-stale=0'
printf '%s\n' '## Live state' 'priority: 904 901' > "$pc_doc"
pc_tick --doc "$pc_doc" >/dev/null && pass 'the tick exits 0 on a doc with no disposition line' || fail 'the tick exits 0 on a doc with no disposition line'
contains 'a doc with no disposition line still reads pool-stale=0, so the waiter can clear a marker whose line was removed' "$(pc_tick --doc "$pc_doc")" ' pool-stale=0'
printf '%s\n' '## Live state' 'pool-disposition: '"$KP"'-7120 slice '"$KP"'-904 then the rest' > "$pc_doc"
pc_tick --doc "$pc_doc" >/dev/null && pass 'the tick exits 0 on the waiter fixture doc' || fail 'the tick exits 0 on the waiter fixture doc'
contains 'a read disposition with no stale blocker prints the all-clear pool-stale=0' "$(pc_tick --doc "$pc_doc")" ' pool-stale=0'
wt_dir="$W/wt-stale"; mkdir -p "$wt_dir/consoles" "$wt_dir/stub"
: > "$wt_dir/consoles/c.md"; wt_inbox="$wt_dir/consoles/c.md"
# shellcheck disable=SC2016  # $? must reach the generated stub literally, not expand here
printf '#!/usr/bin/env bash\nenv NEXT_DISPATCH_MIRROR=%q NEXT_DISPATCH_GH_CMD=%q NEXT_DISPATCH_GIT_DIR=%q NEXT_DISPATCH_MAIN_REF=main TOKEN= bash %q --doc %q\nrc=$?\necho x >> %q\nexit $rc\n' "$OW" "$W/ow-gh" "$W/ow-main" "$SUT" "$pc_doc" "$wt_dir/ticks" > "$wt_dir/stub/tick.sh"
printf '#!/usr/bin/env bash\nprintf "PROCEED\\n"\n' > "$wt_dir/stub/bank.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$wt_dir/stub/off.sh"
printf '#!/usr/bin/env bash\nexit 2\n' > "$wt_dir/stub/budget-off.sh"
printf '#!/usr/bin/env bash\nprintf "# pool=0/7,LOW\\nPOOL-EMPTY\\n"\n' > "$wt_dir/stub/dispatch.sh"
chmod +x "$wt_dir/stub/"*.sh
wt_arm() {
    CHIEF_WAIT_TICK="$wt_dir/stub/tick.sh" CHIEF_WAIT_USAGE="$wt_dir/stub/bank.sh" CHIEF_WAIT_DISPATCH="$wt_dir/stub/dispatch.sh" \
    CHIEF_WAIT_PAGE_CMD="$wt_dir/stub/off.sh" CHIEF_WAIT_BUDGET="$wt_dir/stub/budget-off.sh" WAIT_SWEEP_CMD="$wt_dir/stub/off.sh" WAIT_FOCUS_CMD="$wt_dir/stub/off.sh" \
    CHIEF_WAIT_INTERVAL=1 CHIEF_WAIT_POLL_SEC=0.2 CHIEF_WAIT_FAIL_WAKE=1000 HIMMEL_DENIAL_ACK_DIR="$wt_dir/acks" \
        timeout "${2:-40}" bash "$HERE/chief-wait.sh" "$wt_inbox" --workers "N1.md" > "$1" 2>/dev/null  # gnu-ok: Linux-only kit
    wt_rc=$?
}
printf '%s\n' '## Live state' 'pool-disposition: '"$KP"'-7120 slice '"$KP"'-904 then the rest' > "$pc_doc"
wt_ticks() { if [ -f "$wt_dir/ticks" ]; then wc -l < "$wt_dir/ticks" | tr -d ' '; else echo 0; fi; }
wt_quiet() { local t0; wt_quiet_ok=no; : > "$1"; for _ in 1 2 3 4 5; do t0="$(wt_ticks)"; wt_arm "$1.arm" 12; cat "$1.arm" >> "$1"; if [ "$wt_rc" -eq 124 ] && [ "$(( $(wt_ticks) - t0 ))" -ge 2 ]; then wt_quiet_ok=yes; break; fi; done; }
wt_stale() { : > "$1"; for _ in 1 2 3 4; do wt_arm "$1.arm" 20; cat "$1.arm" >> "$1"; grep -q '^WAKE pool-stale' "$1.arm" && break; done; }
wt_quiet "$W/wt0.out"
[ "$wt_quiet_ok" = yes ] && pass 'the warm-up drains every non-stale wake' || fail 'the warm-up drains every non-stale wake'
printf '%s\n' '## Live state' 'pool-disposition: '"$KP"'-7120 slice '"$KP"'-911 then the rest' > "$pc_doc"
wt_stale "$W/wt1.out"
contains 'the real tick makes the waiter wake for a stale disposition' "$(cat "$W/wt1.out")" 'WAKE pool-stale '"$KP"'-7120'
grep -q ''"$KP"'-7120' "$wt_inbox.wait.stale" 2>/dev/null && pass 'the waiter marker holds the stale key' || fail 'the waiter marker holds the stale key'
printf '%s\n' '## Live state' 'pool-disposition: '"$KP"'-7120 slice '"$KP"'-904 then the rest' > "$pc_doc"
wt_quiet "$W/wt2.out"
[ "$wt_quiet_ok" = yes ] && [ ! -e "$wt_inbox.wait.stale" ] && pass 'a real all-clear from the tick clears the waiter marker' || fail 'a real all-clear from the tick clears the waiter marker'
printf '%s\n' '## Live state' 'pool-disposition: '"$KP"'-7120 slice '"$KP"'-911 then the rest' > "$pc_doc"
wt_stale "$W/wt3.out"
contains 'a key that went stale again after an all-clear wakes again' "$(cat "$W/wt3.out")" 'WAKE pool-stale '"$KP"'-7120'
rm -f "$pc_doc"

cat > "$W/df-stub.sh" <<'STUB'
#!/usr/bin/env bash
[ "$1" = -P ] && [ "$2" = "$TICK_TMP_DIR" ] || exit 1
printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\n'
printf 'tmpfs 1000 %s %s %s%% /tmp\n' "$STUB_TMP_PCT" "$((1000 - STUB_TMP_PCT))" "$STUB_TMP_PCT"
STUB
chmod +x "$W/df-stub.sh"
tmp_run() { STUB_TMP_PCT="$1" TICK_TMP_DIR="$W" TICK_DF="$W/df-stub.sh" bash "$SUT" "${@:2}"; }
contains 'tmp= shows the /tmp percentage below the warn level' "$(tmp_run 42)" ' tmp=42'
not_contains 'tmp= has no ! below 80' "$(tmp_run 79)" ' tmp=79!'
contains 'tmp= carries ! at 80' "$(tmp_run 80)" ' tmp=80!'
contains 'tmp= carries ! above 80' "$(tmp_run 97)" ' tmp=97!'
contains 'verbose labels tmp' "$(tmp_run 42 --verbose)" 'tmp: 42'
not_contains 'tmp= is absent when the dir is unreadable' "$(bash "$SUT")" ' tmp='
IFS= read -r cw_loop <<'LOOP'
for f in $(awk -F'\t' '$0 !~ /^#/ && $5 == "key" && $1 != "usage" { print $1 }' "$HERE/wake-rules.tsv"); do
LOOP
# shellcheck disable=SC2016  # the text searched for is the loop's own, not an expansion
cw_have="$(grep -F -e 'for f in $(awk' "$HERE/chief-wait.sh" | sed -E 's/^[[:space:]]+//')"
cw_keys=""
if [ "$cw_have" = "$cw_loop" ]; then
    # shellcheck disable=SC2016  # $4 is awk's field, not an expansion
    cw_prog="$(printf '%s' "$cw_loop" | awk -F"'" '{ print $4 }')"
    cw_keys=" $(awk -F'\t' "$cw_prog" "$HERE/wake-rules.tsv" | tr '\n' ' ')"
fi
contains "chief-wait's wake key list was found" "$cw_keys" ' vmrun '
not_contains "tmp= is not in chief-wait's wake key" "$cw_keys" ' tmp'
cired_tick() { STUB_CIRED_OUT="$1" bash "$SUT" 2>/dev/null; }
contains 'cired= prints the open ci-red issue count' "$(cired_tick 3)" ' cired=3 '
contains 'a failed ci-red read prints cired=unknown' "$(STUB_CIRED_RC=1 bash "$SUT" 2>/dev/null)" ' cired=unknown '
contains 'a non-count ci-red read prints cired=unknown' "$(cired_tick 'oops')" ' cired=unknown '
contains 'a ci-red count at the read cap prints cired=1000+' "$(cired_tick 1000)" ' cired=1000+ '
not_contains "cired= is not in chief-wait's wake key" "$cw_keys" ' cired'
daily_tick() { STUB_CIRED_OUT=2 STUB_DAILY_RED_OUT="$1" bash "$SUT" "${@:2}" 2>/dev/null; }
contains 'a red daily run prints daily= with its issue' "$(daily_tick 4242)" ' daily=red:#4242 '
contains 'a red daily run is in chief-wait'"'"'s wake key' "$cw_keys" ' daily '
not_contains 'daily= is absent without an open daily issue' "$(daily_tick '')" ' daily='
contains 'a failed daily read prints daily=?' "$(STUB_CIRED_OUT=2 STUB_DAILY_RED_RC=1 bash "$SUT" 2>/dev/null)" ' daily=? '
not_contains 'daily= is not read when nothing is red' "$(STUB_CIRED_OUT=0 STUB_DAILY_RED_OUT=4242 bash "$SUT" 2>/dev/null)" ' daily='
contains 'verbose names the red daily run' "$(daily_tick 4242 --verbose)" 'daily run: red:#4242'
bw_tick() { STUB_BUDGET_WATCH_OUT="$1" bash "$SUT" "${@:2}" 2>/dev/null; }
contains 'budget-watch= prints the open budget-watch issue count' "$(bw_tick 1)" ' budget-watch=1 '
bw_zero="$(bw_tick 0)"
contains 'a zero budget-watch count still prints a TICK line' "$bw_zero" 'TICK '
not_contains 'budget-watch= is absent at zero' "$bw_zero" ' budget-watch='
contains 'a failed budget-watch read prints budget-watch=unknown' "$(STUB_BUDGET_WATCH_RC=1 bash "$SUT" 2>/dev/null)" ' budget-watch=unknown '
contains 'a non-count budget-watch read prints budget-watch=unknown' "$(bw_tick 'oops')" ' budget-watch=unknown '
not_contains "budget-watch= is not in chief-wait's wake key" "$cw_keys" ' budget-watch'
contains 'verbose prints budget-watch issues: 0 at zero' "$(bw_tick 0 --verbose)" 'budget-watch issues: 0'
contains 'verbose prints budget-watch issues: unknown on a failed read' "$(STUB_BUDGET_WATCH_RC=1 bash "$SUT" --verbose 2>/dev/null)" 'budget-watch issues: unknown'

sa_dir="$W/sem5788"
sa_now="$(date +%s)"
mkdir -p "$sa_dir/slot-1" "$sa_dir/slot-2" "$sa_dir/slot-3" "$sa_dir/slot-4" "$sa_dir/slot-5"
sa_dead="$(sh -c 'echo $$')"
# shellcheck source=../../lib/proc-tree.sh
. "$HERE/../../lib/proc-tree.sh"
sa_id="$(proc_tree_process_identity "$$")"
sa_owner() {
    printf 'pid=%s\nidentity=%s\nlabel=run-shell-tests\nstarted=%s\n%s' "$2" "${5-$sa_id}" "$((sa_now - $3))" "${4:+detail=$4$'\n'}" > "$sa_dir/slot-$1/owner"
}
sa_owner 1 $$ 1500 'worker=N3912 range=aaa1111..bbb2222 suites=3'
sa_owner 2 $$ 60 'worker=N3913 range=ccc..ddd suites=9'
sa_owner 3 "$sa_dead" 9000 'worker=N3914 range=eee..fff suites=5'
sa_owner 4 $$ 1300
sa_owner 5 $$ 9000 'worker=N3915 range=ggg..hhh suites=7' 'reused-pid-other-process'
sa_tick() { HIMMEL_SUITE_SEMAPHORE_DIR="$sa_dir" bash "$SUT" "$@" 2>/dev/null; }
sa_out="$(sa_tick)"
contains 'a live slot held past the cap prints its worker, range, suite count and age' "$sa_out" ' slotage=N3912:aaa1111..bbb2222:3suites:25m'
not_contains 'a slot younger than the cap is not listed' "$sa_out" 'N3913'
not_contains 'a slot whose owner is dead is not listed' "$sa_out" 'N3914'
not_contains 'a slot whose pid now names another process is not listed' "$sa_out" 'N3915'
contains 'a slot past the cap with no detail reads ? for each part' "$sa_out" ',?:?:?suites:21m'
contains 'verbose labels slotage' "$(sa_tick --verbose)" 'slot age: N3912:aaa1111..bbb2222:3suites:25m'
contains 'HIMMEL_SUITE_SLOT_CAP lowers the cap' "$(HIMMEL_SUITE_SLOT_CAP=30 sa_tick)" 'N3913:ccc..ddd:9suites:1m'
not_contains 'a raised cap lists nothing' "$(HIMMEL_SUITE_SLOT_CAP=99999 sa_tick)" 'slotage='
not_contains 'no semaphore dir leaves slotage= off the line' "$(HIMMEL_SUITE_SEMAPHORE_DIR="$W/no-sem5788" bash "$SUT" 2>/dev/null)" 'slotage='
not_contains "slotage= is not in chief-wait's wake key" "$cw_keys" 'slotage'
sd_uid=''
sd_default=''
for _ in 1 2 3 4 5 6 7 8 9 10; do
    sd_uid=$((900000 + RANDOM))
    if mkdir "/tmp/himmel-suite-semaphore-$sd_uid.d" 2>/dev/null; then sd_default="/tmp/himmel-suite-semaphore-$sd_uid.d"; break; fi
done
sd_old="$W/sd-tmp/himmel-suite-semaphore.d"
if [ -z "$sd_default" ]; then fail 'no unclaimed fake-uid semaphore dir under /tmp after 10 tries'; exit 1; fi
trap 'rm -rf "$W" "$sd_default"' EXIT
mkdir -p "$W/sd-bin" "$sd_default/slot-1" "$sd_old/slot-1"
# shellcheck disable=SC2016  # the stub's own $1 and $@ expand when it runs, not here
printf '#!/bin/sh\nif [ "${1-}" = "-u" ]; then echo %s; else exec /usr/bin/id "$@"; fi\n' "$sd_uid" > "$W/sd-bin/id"
chmod +x "$W/sd-bin/id"
printf 'pid=%s\nidentity=%s\nlabel=run-shell-tests\nstarted=%s\ndetail=%s\n' "$$" "$sa_id" "$((sa_now - 1500))" 'worker=N10209 range=ddd..eee suites=4' > "$sd_default/slot-1/owner"
printf 'pid=%s\nidentity=%s\nlabel=run-shell-tests\nstarted=%s\ndetail=%s\n' "$$" "$sa_id" "$((sa_now - 1500))" 'worker=NOLDDIR range=old..old suites=1' > "$sd_old/slot-1/owner"
sd_out="$(env -u HIMMEL_SUITE_SEMAPHORE_DIR PATH="$W/sd-bin:$PATH" TICK_TMPDIR="$W/sd-tmp" bash "$SUT" 2>/dev/null)"
contains 'a slot past the cap in the default dir shows in slotage= whatever TMPDIR the tick runs under' "$sd_out" ' slotage=N10209:ddd..eee:4suites:25m'
not_contains 'the old TMPDIR-keyed dir is no longer read by default' "$sd_out" 'NOLDDIR'
sd_seam="$(HIMMEL_SUITE_SEMAPHORE_DIR="$sa_dir" PATH="$W/sd-bin:$PATH" TICK_TMPDIR="$W/sd-tmp" bash "$SUT" 2>/dev/null)"
contains 'HIMMEL_SUITE_SEMAPHORE_DIR set still picks that dir' "$sd_seam" ' slotage=N3912:aaa1111..bbb2222:3suites:25m'
not_contains 'HIMMEL_SUITE_SEMAPHORE_DIR set ignores the default dir' "$sd_seam" 'N10209'
not_contains 'HIMMEL_SUITE_SEMAPHORE_DIR set ignores the old TMPDIR-keyed dir' "$sd_seam" 'NOLDDIR'
rm -rf "$sd_default"
rm -rf "$sa_dir"

if [ "$fails" -eq 0 ]; then
    printf '%s\n' 'PASS - test-tick-fields-late.sh'
    exit 0
fi
printf 'FAIL - test-tick-fields-late.sh (%s failure(s))\n' "$fails"
exit 1
