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

PH="$W/ph"; mkdir -p "$PH/rel/v1.1.3" "$PH/state" "$PH/handover"
printf '{}\n' > "$PH/rel/v1.1.3/release.json"
PH_STEM=HIMMEL-nextleg-2026-11-15PH-roadmap-chief
ph_doc="$PH/handover/$PH_STEM.md"
ph_now() { date -u +%Y-%m-%dT%H:%M:%SZ; }
ph_state() {
    jq -n --argjson w "$1" --argjson a "$2" --arg s "${3:-OK}" --arg t "${4:-$(ph_now)}" \
        '{ts: $t, status: $s, words_records: $w, asks_operator_keys: $a}' > "$PH/state/release-state-$PH_STEM.json"
}
ph_words='[{"id":"O-v1.1.3-0001","decision":"9","keys":["'"$KP"'-46","'"$KP"'-47","'"$KP"'-48","'"$KP"'-49","'"$KP"'-50","'"$KP"'-51","'"$KP"'-53","APP2-46","MY_APP-46"],"op":"none","verbatim":"Approved one more round"}]'
ph_mk() { printf '%s\n' '# chief' '' '## Live state' "$@" '' '## Results' > "$ph_doc"; }
ph_env() { HIMMEL_RELEASE_STATE_DIR="$PH/rel" TICK_STATE_DIR="$PH/state" "$@"; }
ph_holds() { ph_env bash "$SUT" --pool-holds --doc "$ph_doc" 2>/dev/null; }
ph_pd() { ph_env bash "$SUT" --pool-dispositions --doc "$ph_doc" < "$PH/rows" 2>/dev/null; }
ph_file="$PH/state/pool-holds-$PH_STEM.json"
ph_class() { jq -r --arg k "HIMMEL-$1" '.rows[] | select(.key == $k) | .class' "$ph_file" 2>/dev/null; }
ph_unres() { printf '%s\n' "$1" | grep "^# pool-unresolved [a-z-]* HIMMEL-$2 "; }
for n in 4 41 42 43 44 45 46 47 48 49 50 51 52 53 54 8 55; do printf '# disposition HIMMEL-%s listed LOCAL\n' "$n"; done > "$PH/rows"
for n in APP2-46 MY_APP-46 APP2-54 MY_APP-54; do printf '# disposition %s listed LOCAL\n' "$n"; done >> "$PH/rows"
ph_mk 'release: v1.1.3' \
    'pool-disposition: '"$KP"'-4 question operator decision 268' \
    'pool-disposition: '"$KP"'-41 close the ticket is obsolete' \
    'pool-disposition: '"$KP"'-42 hold until the release' \
    'pool-disposition: '"$KP"'-43 park for now' \
    'pool-disposition: '"$KP"'-44 question ask the operator' \
    'pool-disposition: '"$KP"'-45 slice later' \
    'pool-disposition: '"$KP"'-46 close obsolete authority=O-v1.1.3-0001' \
    'pool-disposition: '"$KP"'-47 hold until the release authority=O-v1.1.3-0001' \
    'pool-disposition: '"$KP"'-48 park for now authority=O-v1.1.3-0001' \
    'pool-disposition: '"$KP"'-49 question one more round authority=O-v1.1.3-0001' \
    'pool-disposition: '"$KP"'-50 slice later authority=O-v1.1.3-0001' \
    'pool-disposition: '"$KP"'-51 question the operator said so authority=decision-9' \
    'pool-disposition: '"$KP"'-52 question operator decision 268 authority=decision-268' \
    'pool-disposition: '"$KP"'-53 question a legacy row authority=O-v1.1.3-0002' \
    'pool-disposition: '"$KP"'-54 slice '"$KP"'-900' \
    'pool-disposition: '"$KP"'-8 slice '"$KP"'-900' \
    'pool-disposition: APP2-46 close obsolete authority=O-v1.1.3-0001' \
    'pool-disposition: MY_APP-46 close obsolete authority=O-v1.1.3-0001' \
    'pool-disposition: APP2-54 slice APP2-900' \
    'pool-disposition: MY_APP-54 slice MY_APP-900' \
    'pool-disposition: '"$KP"'-77 park the operator asked for it' \
    'pool-disposition: '"$KP"'-78 park not asked'
ph_state "$ph_words" '["'"$KP"'-77"]'
mkdir -p "$PH/decisions"; printf 'keep it, '"$KP"'-52\n' > "$PH/decisions/verbatim-decision-268.txt"
ph_out="$(ph_holds)"; ph_rc=$?
same 'the pool-holds step exits 0' "$ph_rc" 0
contains 'the pool-holds step names the unhandled lines' "$ph_out" 'pool-holds='
ph_pdo="$(ph_pd)"
contains 'a bare question line counts as unhandled' "$ph_pdo" '# pool-unresolved no-authority '"$KP"'-4 '
for n in 41 42 43 44 45; do
    contains "every give-up verb needs a form: bare HIMMEL-$n is no-authority" "$ph_pdo" "# pool-unresolved no-authority HIMMEL-$n "
done
for n in 46 47 48 49 50; do
    same "every give-up verb needs a form: HIMMEL-$n with a valid authority= is handled" "$(ph_unres "$ph_pdo" "$n")" ""
done
same 'a words O- record naming the key is handled, and the holds row carries the words' \
    "$(jq -r '.rows[] | select(.key == "'"$KP"'-49") | "\(.class)|\(.words)"' "$ph_file" 2>/dev/null)" 'authority|Approved one more round'
same 'decision-<n> resolves through words_records only: decision-9 names the key' "$(ph_class 51)" authority
same 'decision-<n> resolves through words_records only: a decision file on disk does not help' "$(ph_class 52)" invalid
contains 'and the invalid line is unresolved with its reason' "$ph_pdo" '# pool-unresolved invalid '"$KP"'-52 authority=decision-268 names no record of the operator'"'"'s words for '"$KP"'-52'
same 'a legacy O- row is not authority' "$(ph_class 53)" invalid
same 'a slice naming a key reads unchecked when the step had no mirror (mirror_fresh false)' \
    "$(ph_unres "$ph_pdo" 54)" '# pool-unresolved unchecked '"$KP"'-54 the Jira mirror is stale or incomplete: '"$KP"'-54 slice '"$KP"'-900'
ph_kclass() { jq -r --arg k "$1" '.rows[] | select(.key == $k) | .class' "$ph_file" 2>/dev/null; }
for kg in APP2 MY_APP; do
    same "(10306) $kg: a close line with an authority= record naming its key is handled" "$(ph_kclass "$kg-46")" authority
    same "(10306) $kg: a slice naming a key of its own project is not a give-up line" "$(ph_kclass "$kg-54")" ''
    same "(10306) $kg: a slice naming a key reads unchecked when the step had no mirror" \
        "$(printf '%s\n' "$ph_pdo" | grep "^# pool-unresolved [a-z-]* $kg-54 ")" "# pool-unresolved unchecked $kg-54 the Jira mirror is stale or incomplete: $kg-54 slice $kg-900"
done
contains 'a free-text slice needs a form' "$ph_pdo" '# pool-unresolved no-authority '"$KP"'-45 '
contains 'an off-pool operator key is checked' "$ph_pdo" '# pool-unresolved no-authority '"$KP"'-77 '
contains 'an off-pool key the operator did not ask for stays invalid as today' "$ph_pdo" '# pool-unresolved invalid '"$KP"'-78 malformed, duplicate or unknown'
same 'chief-wait'"'"'s call reads the same file (same classes)' \
    "$(printf '%s\n' "$(cat "$PH/rows")" | ph_env env DOC='' bash "$SUT" --pool-dispositions --doc "$ph_doc" 2>/dev/null)" "$ph_pdo"
mkdir -p "$PH/mirror"; printf '{"lastSync":"%s","total":1,"project":"HIMMEL"}\n' "$(date -u +%Y-%m-%dT%H:%M:%S.000Z)" > "$PH/mirror/.cursor.json"
ph_env bash "$SUT" --pool-holds --doc "$ph_doc" --mirror "$PH/mirror" > /dev/null 2>&1
same 'a slice naming a key keeps today'"'"'s rule when the step read a fresh mirror' "$(ph_unres "$(ph_pd)" 54)" ''
ph_holds > /dev/null
ph_series="$KP-4,$KP-41"
contains 'the no-doc call still prints pool-keys' \
    "$(printf 'SERIES\tser-1\t%s\n' "$ph_series" | ph_env env DOC='' bash "$SUT" --pool-dispositions 2>/dev/null)" "# pool-keys 1 SERIES $ph_series"

rm -f "$PH/state/release-state-$PH_STEM.json"; ph_holds > /dev/null
same 'missing inputs: no state file reads an authority= line unchecked' "$(ph_class 49)" unchecked
contains 'and names the missing input' "$(jq -r '.rows[] | select(.key == "'"$KP"'-49") | .reason' "$ph_file")" 'no release state file'
ph_state "$ph_words" '[]' OK "$(date -u -d '2 hours ago' +%Y-%m-%dT%H:%M:%SZ)"; ph_holds > /dev/null  # gnu-ok: chief kit is Linux-only
same 'missing inputs: a state file older than the holds window reads unchecked' "$(ph_class 49)" unchecked
ph_state "$ph_words" '[]' UNKNOWN; ph_holds > /dev/null
same 'missing inputs: a state that is not OK reads unchecked' "$(ph_class 49)" unchecked
printf '{"ts": ' > "$PH/state/release-state-$PH_STEM.json"
ph_rc=0; ph_holds > /dev/null || ph_rc=$?
same 'a corrupt state file never fails the step' "$ph_rc" 0
same 'a corrupt state file reads an authority= line unchecked' "$(ph_class 49)" unchecked

ph_state "$ph_words" '["'"$KP"'-77"]'; ph_holds > /dev/null
rm -f "$ph_file"
ph_pdo="$(ph_pd)"
contains 'a missing holds file reads every give-up line unchecked' "$ph_pdo" '# pool-unresolved unchecked '"$KP"'-49 no holds file'
contains 'and a bare one too, never an all-clear' "$ph_pdo" '# pool-unresolved unchecked '"$KP"'-4 '
same 'a slice naming a key is not a give-up line' "$(ph_unres "$ph_pdo" 54)" ''
ph_holds > /dev/null; touch -d '31 minutes ago' "$ph_file"  # gnu-ok: chief kit is Linux-only
contains 'an old holds file reads every give-up line unchecked' "$(ph_pd)" '# pool-unresolved unchecked '"$KP"'-49 the holds file is older than 30 min'
ph_holds > /dev/null
ph_mk 'release: v1.1.3' 'pool-disposition: '"$KP"'-49 question one more round authority=O-v1.1.3-0001' 'pool-disposition: '"$KP"'-4 question operator decision 268 and more'
contains 'a line changed since the holds run reads unchecked' "$(ph_pd)" '# pool-unresolved unchecked '"$KP"'-4 the line changed since the holds run'
ph_mk 'release: v1.1.4' 'pool-disposition: '"$KP"'-49 question one more round authority=O-v1.1.3-0001' 'pool-disposition: '"$KP"'-4 question operator decision 268 and more'
contains 'a holds file written for another release reads unchecked' "$(ph_pd)" '# pool-unresolved unchecked '"$KP"'-49 the holds file was written for release v1.1.3'
jq '.release = "v1.1.2"' "$PH/state/release-state-$PH_STEM.json" > "$PH/state/rs.tmp" && mv "$PH/state/rs.tmp" "$PH/state/release-state-$PH_STEM.json"
ph_mk 'release: v1.1.3' 'pool-disposition: '"$KP"'-49 question one more round authority=O-v1.1.3-0001'
ph_holds > /dev/null
same 'a release state of another release reads authority unchecked' "$(ph_class 49)" unchecked
ph_mk 'pool-disposition: '"$KP"'-49 question one more round authority=O-v1.1.3-0001' 'pool-disposition: '"$KP"'-4 question operator decision 268 and more'
ph_holds > /dev/null
same 'a doc with no release line in a declaring bucket reads unchecked' "$(ph_class 49)" unchecked
contains 'and says why' "$(jq -r '.rows[] | select(.key == "'"$KP"'-49") | .reason' "$ph_file")" 'the doc has no release: line'
ph_mk 'release: v1.1.3' 'pool-disposition: '"$KP"'-4 question operator decision 268'
ph_nl="$(TICK_STATE_DIR="$PH/state" bash "$SUT" --pool-holds --doc "$ph_doc" 2>/dev/null)"
same 'a bucket with no declaration keeps today'"'"'s rule: the step says so' "$ph_nl" 'pool-holds=off:no-ledger'
ph_nlo="$(TICK_STATE_DIR="$PH/state" bash "$SUT" --pool-dispositions --doc "$ph_doc" < "$PH/rows" 2>/dev/null)"
same 'a bucket with no declaration keeps today'"'"'s rule: a bare question is dispositioned' "$(ph_unres "$ph_nlo" 4)" ''
rm -f "$ph_file"
same 'with no declaration a missing holds file changes nothing' "$(ph_unres "$(TICK_STATE_DIR="$PH/state" bash "$SUT" --pool-dispositions --doc "$ph_doc" < "$PH/rows" 2>/dev/null)" 4)" ''

PHM="$PH/mirror/HIMMEL"; mkdir -p "$PHM"
printf '#!/usr/bin/env bash\nprintf "not json"\n' > "$PH/rmq-probe"; chmod +x "$PH/rmq-probe"
ph_mk 'release: v1.1.3' 'pool-disposition: '"$KP"'-49 question one more round authority=O-v1.1.3-0001' 'pool-disposition: '"$KP"'-52 question x authority=the-boss'
printf '{"ts": ' > "$PH/state/release-state-$PH_STEM.json"; rm -f "$ph_file"
ph_rc=0
ph_tick="$(ph_env env NEXT_DISPATCH_MIRROR="$PHM" TICK_RMQ_PROBE="$PH/rmq-probe" TOKEN='' bash "$SUT" --doc "$ph_doc" 2>/dev/null)" || ph_rc=$?
same 'a corrupt state file never fails the tick (rc 0)' "$ph_rc" 0
contains 'the tick still prints with invalid lines' "$ph_tick" 'TICK '
same 'the tick ran the pool-holds step: the authority= line reads unchecked' "$(ph_class 49)" unchecked
same 'and the invalid line is invalid' "$(ph_class 52)" invalid

ph_field() { jq -r --arg k "HIMMEL-$1" --arg f "$2" '.rows[] | select(.key == $k) | .[$f] | tostring' "$ph_file" 2>/dev/null; }
mk_ph() {
    printf -- '---\nkey: "HIMMEL-%s"\ntype: "Task"\nstatus: "%s"\nstatusCategory: "%s"\npriority: "Medium"\nlabels: []\nfixVersions: %s\nparent: null\n---\n\n# HIMMEL-%s: t\n' \
        "$1" "$2" "$3" "$4" "$1" > "$PHM/HIMMEL-$1.md"
}
mk_ph 901 "To Do" "To Do" '[]'
mk_ph 902 Done Done '[]'
mk_ph 903 "To Do" "To Do" '["v1.1.3"]'
mk_ph 904 "To Do" "To Do" '[]'
printf 'v1.1.3\tfalse\t\n' > "$PH/mirror/HIMMEL.versions.tsv"
printf '{"lastSync":"%s","total":4,"project":"HIMMEL"}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$PHM/.cursor.json"
mkdir -p "$PH/w"; ph_w="$PH/w/$KP-901-N1-x-2026-11-15.md"
printf '# w\n\n## Results\n- 10:00 LIVE — on it\n' > "$ph_w"
printf '#!/usr/bin/env bash\necho "status: FRESH"\nexit 11\n' > "$PH/lock-held.sh"; chmod +x "$PH/lock-held.sh"
printf '4999\tfeat/other\tfalse\tme\tfalse\n5001\tfeat/'"$kp"'-904-x\tfalse\tme\tfalse\n4761\tupstream/fix\tfalse\tbob\ttrue\n' > "$PH/open-prs.tsv"
cat > "$PH/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$PH_GH_LOG"
[ -z "${PH_GH_FAIL:-}" ] || exit 1
case "$*" in *"api graphql"*) ;; *) exit 1 ;; esac
out=""
for n in $(printf '%s\n' "$*" | grep -o 'issueOrPullRequest(number:[0-9]*)' | grep -o '[0-9][0-9]*'); do
    s="$(printf '%s\n' "${PH_GH_STATES:-}" | tr ',' '\n' | sed -n "s/^$n://p")"
    if [ -n "$s" ]; then out="$out${out:+,}\"p$n\":{\"__typename\":\"PullRequest\",\"state\":\"$s\"}"; else out="$out${out:+,}\"p$n\":null"; fi
done
printf '{"data":{"repository":{%s}}}\n' "$out"
STUB
chmod +x "$PH/gh"
ph_day() { date -u -d "$1" +%Y-%m-%d; }  # gnu-ok: chief kit is Linux-only
ph_wake() { ph_env env NEXT_DISPATCH_MIRROR="$PHM" TICK_GH_CMD="$PH/gh" PH_GH_LOG="$PH/gh.log" PH_GH_STATES="${PH_GH_STATES:-4999:OPEN,5001:OPEN,4761:OPEN,3905:MERGED}" \
    bash "$SUT" --pool-holds --doc "$ph_doc" --repo "$PH" "$@" 2>/dev/null; }
ph_state "$ph_words" '[]'
ph_mk 'release: v1.1.3' \
    "pool-disposition: $KP-60 park until then wake=date:$(ph_day '+3 days')" \
    "pool-disposition: $KP-61 park until then wake=date:$(ph_day yesterday)" \
    "pool-disposition: $KP-62 park until then wake=date:$(ph_day '+30 days')" \
    'pool-disposition: '"$KP"'-63 hold after it wake=done:'"$KP"'-901' \
    'pool-disposition: '"$KP"'-64 hold after it wake=done:'"$KP"'-904' \
    'pool-disposition: '"$KP"'-65 hold after it wake=done:'"$KP"'-902' \
    'pool-disposition: '"$KP"'-66 hold after it wake=done:'"$KP"'-903' \
    'pool-disposition: '"$KP"'-67 hold for a file wake=file:relative/x' \
    'pool-disposition: '"$KP"'-68 hold for a file wake=file:/etc/x' \
    "pool-disposition: $KP-69 hold for a file wake=file:$PH/state/../x" \
    "pool-disposition: $KP-70 hold for a file wake=file:$PH/state/flag-not-yet" \
    'pool-disposition: '"$KP"'-71 hold on the merge wake=pr-4999-merge' \
    'pool-disposition: '"$KP"'-72 hold on the merge wake=pr:777' \
    'pool-disposition: '"$KP"'-46 close obsolete authority=O-v1.1.3-0001 wake=date:2026-13-45' \
    "pool-disposition: $KP-73 park for now authority=bogus wake=date:$(ph_day '+3 days')" \
    'pool-disposition: '"$KP"'-74 hold waits on PR 4761 wake=pr:4761' \
    'pool-disposition: '"$KP"'-75 park soon wake=sometime' \
    'pool-disposition: APP2-65 hold after it wake=done:APP2-902' \
    'pool-disposition: MY_APP-65 hold after it wake=done:MY_APP-902'
for kg in APP2 MY_APP; do
    printf -- '---\nkey: "%s-902"\ntype: "Task"\nstatus: "Done"\nstatusCategory: "Done"\npriority: "Medium"\nlabels: []\nfixVersions: []\nparent: null\n---\n\n# %s-902: t\n' "$kg" "$kg" > "$PHM/$kg-902.md"
done
: > "$PH/gh.log"
ph_wake --open-prs "$PH/open-prs.tsv" > /dev/null
same 'a near date holds nothing (decisions 1281, 1282)' "$(ph_class 60)|$(ph_field 60 reason)" 'no-authority|wake=date holds nothing: no live holder (decisions 1281, 1282)'
same 'a past date never fires and holds nothing' "$(ph_class 61)|$(ph_field 61 fired)" 'no-authority|false'
same 'a date more than 7 days out is a timer like any date, not invalid' "$(ph_class 62)" no-authority
same 'done: with no owner found and no fleet manifest read is unchecked, never no-authority' "$(ph_class 63)" unchecked
same 'done: on a key an open PR'"'"'s head branch names is handled' "$(ph_class 64)" wake
same 'done: on a Done key is fired, never invalid' "$(ph_class 65)|$(ph_field 65 fired)" 'no-authority|true'
same 'done: on a key only in the current version is no owner: unchecked with no manifest read' "$(ph_class 66)" unchecked
for kg in APP2 MY_APP; do
    same "(10306) $kg: done: on a Done key with a digit or an underscore is fired" "$(ph_kclass "$kg-65")|$(jq -r --arg k "$kg-65" '.rows[] | select(.key == $k) | .fired | tostring' "$ph_file")" 'no-authority|true'
done
same 'file: with a relative path is invalid' "$(ph_class 67)" invalid
same 'file: outside the handover root and the state dir is invalid' "$(ph_class 68)" invalid
same 'file: with a .. segment is invalid' "$(ph_class 69)" invalid
same 'file: under the state dir holds nothing (ruling (a))' "$(ph_class 70)|$(ph_field 70 reason)" 'no-authority|wake=file holds nothing: no live holder (decisions 1281, 1282)'
same 'wake=pr-<n>-merge on an open PR is handled' "$(ph_class 71)" wake
same 'wake=pr:<n> GitHub cannot resolve on a successful read is invalid' "$(ph_class 72)|$(ph_field 72 reason)" 'invalid|PR 777 not found'
same 'an invalid part wins: a valid authority beside an invalid wake' "$(ph_class 46)" invalid
same 'an invalid part wins: an invalid authority beside a valid wake' "$(ph_class 73)" invalid
same 'an unknown wake form is invalid' "$(ph_class 75)" invalid
same 'the PR read names exactly the cited PRs in one call' "$(grep -c 'api graphql' "$PH/gh.log")" 1
same 'the holds file carries the PR state map' "$(jq -r '.prs | to_entries | map("\(.key)=\(.value)") | join(",")' "$ph_file")" '4761=OPEN,4999=OPEN'
same 'outside from the real read: a cross-repository PR with no manifest reads null' "$(ph_field 74 outside)" null
printf '{"schema":1,"workers":[]}\n' > "$PH/manifest.json"
ph_wake --open-prs "$PH/open-prs.tsv" --workers-from "$PH/manifest.json" > /dev/null
same 'outside from the real read: a cross-repository PR with no watch row is outside' "$(ph_field 74 outside)" true
printf '{"schema":1,"workers":[],"watch":[{"pr":4761,"repo":""}]}\n' > "$PH/manifest.json"
ph_wake --open-prs "$PH/open-prs.tsv" --workers-from "$PH/manifest.json" > /dev/null
same 'outside from the real read: a watch row makes it a live wake' "$(ph_field 74 outside)" false
TICKET_STATUS_QUEUE_LOCK="$PH/lock-held.sh" ph_wake --open-prs "$PH/open-prs.tsv" --workers "$ph_w" > /dev/null
same 'done: on a key a live --workers worker holds is handled' "$(ph_class 63)" wake
jq -n --arg d "$ph_w" '{schema: 1, workers: [{doc: $d}]}' > "$PH/manifest.json"
TICKET_STATUS_QUEUE_LOCK="$PH/lock-held.sh" ph_wake --open-prs "$PH/open-prs.tsv" --workers-from "$PH/manifest.json" > /dev/null
same 'done: on a key a live manifest worker holds is handled' "$(ph_class 63)" wake
ph_rc=0; PH_GH_FAIL=1 ph_wake --open-prs "$PH/open-prs.tsv" > /dev/null || ph_rc=$?
same 'a failed PR read never fails the step' "$ph_rc" 0
same 'a failed PR read is unchecked, neither invalid nor fired' "$(ph_class 71)|$(ph_field 71 fired)" 'unchecked|false'
same 'and a not-found PR is unchecked too' "$(ph_class 72)" unchecked
ph_wake > /dev/null
same 'an unread open-PR list leaves done: worked test unchecked' "$(ph_class 63)" unchecked
same 'and done: in the current version reads unchecked too: a fixVersion holds nothing' "$(ph_class 66)" unchecked
ph_mk 'release: v1.1.3' "pool-disposition: $KP-60 park until then wake=date:$(ph_day '+3 days')" 'pool-disposition: '"$KP"'-63 hold after it wake=done:'"$KP"'-903'
: > "$PH/gh.log"
ph_wake --open-prs "$PH/open-prs.tsv" > /dev/null
same 'no PR target, no gh call' "$(wc -l < "$PH/gh.log" | tr -d ' ')" 0
ph_mk 'release: v1.1.3' 'pool-disposition: '"$KP"'-71 hold on the merge wake=pr-4999-merge'
printf '#!/usr/bin/env bash\nexit 1\n' > "$PH/gh-fail"; chmod +x "$PH/gh-fail"
ph_state "$ph_words" '[]'; rm -f "$ph_file"
ph_rc=0
ph_tick="$(ph_env env NEXT_DISPATCH_MIRROR="$PHM" TICK_GH_CMD="$PH/gh-fail" GH_READ_BIN="$PH/gh-fail" TOKEN='' bash "$SUT" --doc "$ph_doc" 2>/dev/null)" || ph_rc=$?
same 'a failing gh never fails the tick (rc 0)' "$ph_rc" 0
contains 'and the tick still prints' "$ph_tick" 'TICK '
same 'and the PR-dependent line reads unchecked' "$(ph_class 71)" unchecked
mk_ph 90 "To Do" "To Do" '[]'
ph_mk 'release: v1.1.3' 'pool-disposition: '"$KP"'-76 hold after it wake=done:'"$KP"'-90'
printf '{"schema":1,"workers":[]}\n' > "$PH/manifest.json"
ph_wake --open-prs "$PH/open-prs.tsv" --workers-from "$PH/manifest.json" > /dev/null
same 'done: never matches a longer key in a head branch' "$(ph_class 76)|$(ph_field 76 reason)" 'no-authority|done:'"$KP"'-90 has no live owner'
ph_state "$ph_words" '[]'
: > "$PH/state/flag-present"
ph_mk 'release: v1.1.3' \
    'pool-disposition: '"$KP"'-79 question not in the record authority=O-v1.1.3-0001' \
    'pool-disposition: '"$KP"'-83 question not in the record authority=decision-9' \
    'pool-disposition: '"$KP"'-56 hold on the merge wake=pr:3905' \
    'pool-disposition: '"$KP"'-57 hold on the close wake=pr:3906' \
    "pool-disposition: $KP-58 hold for a file wake=file:$PH/state/flag-present"
PH_GH_STATES=3905:MERGED,3906:CLOSED ph_wake --open-prs "$PH/open-prs.tsv" > /dev/null
same 'a real O- record that does not name the key is not authority' "$(ph_class 79)" invalid
same 'a real decision-<n> record that does not name the key is not authority' "$(ph_class 83)" invalid
same 'a wake on a merged PR fired and holds nothing' "$(ph_class 56)|$(ph_field 56 fired)" 'no-authority|true'
same 'a wake on a closed PR fired and holds nothing' "$(ph_class 57)|$(ph_field 57 fired)" 'no-authority|true'
same 'a file: wake on a file that exists never fires and holds nothing' "$(ph_class 58)|$(ph_field 58 fired)" 'no-authority|false'
rm -f "$PH/state/pool-lines.tsv"; mkdir "$PH/state/pool-lines.tsv"
ph_rc=0
ph_env env NEXT_DISPATCH_MIRROR="$PHM" TICK_GH_CMD="$PH/gh-fail" TOKEN='' bash "$SUT" --doc "$ph_doc" > /dev/null 2>&1 || ph_rc=$?
same 'a failed pool-holds step still leaves the tick at rc 0' "$ph_rc" 0
same 'and removes the previous holds file, so the lines read unchecked' "$([ -e "$ph_file" ] && echo kept || echo gone)" gone
rmdir "$PH/state/pool-lines.tsv"

PA="$PH/age"; mkdir -p "$PA/docs"
pa_line='pool-disposition: '"$KP"'-80 park for now'
pa_doc() {
    local s="$1"; shift
    printf '%s\n' '# chief' '' 'release: v1.1.3' '' '## Live state' "$@" 'pool-disposition: '"$KP"'-81 park the other one' '' '## Results' > "$PA/docs/$s.md"
    printf '%s' "$PA/docs/$s.md"
}
pa_run() {
    local st="$1" now="$2" s="$3"; shift 3
    HIMMEL_RELEASE_STATE_DIR="$PH/rel" TICK_STATE_DIR="$st" TICK_NOW="$now" bash "$SUT" --pool-holds --doc "$(pa_doc "$s" "$@")" > /dev/null 2>&1
}
pa_age() { jq -r --arg f "$3" '.rows[] | select(.key == "'"$KP"'-80") | .[$f] | tostring' "$1/pool-holds-$2.json" 2>/dev/null; }
pa_n=HIMMEL-nextleg-2026-11-0
st="$PA/s-seed"; mkdir -p "$st"
for s in 1SA 2SB 3SC; do pa_doc "${pa_n}${s}-roadmap-chief" "$pa_line" > /dev/null; done
printf '%s\n' "$PA/docs/${pa_n}1SA-roadmap-chief.md" "$PA/docs/${pa_n}2SB-roadmap-chief.md" "$PA/docs/${pa_n}3SC-roadmap-chief.md" > "$PA/seed.list"
TICK_STATE_DIR="$st" TICK_NOW=2026-11-05T12:00:00Z bash "$SUT" --pool-holds --seed-age "$PA/seed.list" > /dev/null 2>&1
same 'the seed mode appends one row per doc and writes no holds file' "$(wc -l < "$st/pool-lines.tsv" | tr -d ' '):$(find "$st" -name 'pool-holds-*.json' | wc -l | tr -d ' ')" '3:0'
same 'a seeded row is stamped with the doc'"'"'s filename date' "$(head -n 1 "$st/pool-lines.tsv" | cut -f1)" '2026-11-01T00:00:00Z'
pa_run "$st" 2026-11-05T12:00:00Z "${pa_n}3SC-roadmap-chief" "$pa_line"
same 'seeding three stems in order gives age_gen 3' "$(pa_age "$st" "${pa_n}3SC-roadmap-chief" age_gen)" 3
same 'and age_days follows the filename dates' "$(pa_age "$st" "${pa_n}3SC-roadmap-chief" age_days)" 4
same 'and first_seen is the first stem'"'"'s date' "$(pa_age "$st" "${pa_n}3SC-roadmap-chief" first_seen)" '2026-11-01T00:00:00Z'
st="$PA/s-seq"; mkdir -p "$st"
pa_run "$st" 2026-11-05T10:00:00Z "${pa_n}1AA-roadmap-chief" "$pa_line"
same 'a first generation is age_gen 1' "$(pa_age "$st" "${pa_n}1AA-roadmap-chief" age_gen)" 1
pa_run "$st" 2026-11-05T11:00:00Z "${pa_n}1AB-roadmap-chief" "$pa_line"
same 'the next stem of the lineage with the same line gives age_gen 2' "$(pa_age "$st" "${pa_n}1AB-roadmap-chief" age_gen)" 2
pa_run "$st" 2026-11-05T11:30:00Z "${pa_n}1AB-roadmap-chief" "$pa_line"
same 'the same stem again stays at 2' "$(pa_age "$st" "${pa_n}1AB-roadmap-chief" age_gen)" 2
same 'an unchanged line set appends no row' "$(grep -c "${pa_n}1AB" "$st/pool-lines.tsv")" 1
pa_run "$st" 2026-11-05T12:00:00Z "${pa_n}1ZZ-chief"
pa_run "$st" 2026-11-05T12:30:00Z "${pa_n}1AC-roadmap-chief" "$pa_line"
same 'a stem of another lineage without the line never resets' "$(pa_age "$st" "${pa_n}1AC-roadmap-chief" age_gen)" 3
pa_run "$st" 2026-11-05T13:00:00Z "${pa_n}1AD-roadmap-chief"
pa_run "$st" 2026-11-05T14:00:00Z "${pa_n}1AE-roadmap-chief" "$pa_line"
same 'a stem of the lineage without the line resets the age to 1' "$(pa_age "$st" "${pa_n}1AE-roadmap-chief" age_gen)" 1
st="$PA/s-days"; mkdir -p "$st"
pa_doc HIMMEL-nextleg-2026-10-28CA-roadmap-chief "$pa_line" > /dev/null
pa_doc HIMMEL-nextleg-2026-10-01OLD-roadmap-chief "$pa_line" > /dev/null
printf '%s\n' "$PA/docs/HIMMEL-nextleg-2026-10-01OLD-roadmap-chief.md" "$PA/docs/HIMMEL-nextleg-2026-10-28CA-roadmap-chief.md" > "$PA/seed2.list"
TICK_STATE_DIR="$st" TICK_NOW=2026-11-05T00:00:00Z bash "$SUT" --pool-holds --seed-age "$PA/seed2.list" > /dev/null 2>&1
pa_run "$st" 2026-11-05T00:00:00Z HIMMEL-nextleg-2026-11-05CB-roadmap-chief "$pa_line"
same 'age_days from a seeded first-seen 8 days back is 8' "$(pa_age "$st" HIMMEL-nextleg-2026-11-05CB-roadmap-chief age_days)" 8
same 'a stem unseen for 14 days is pruned' "$(grep -c 'OLD-roadmap-chief' "$st/pool-lines.tsv")" 0
st="$PA/s-long"; mkdir -p "$st"
pa_run "$st" 2026-11-01T00:00:00Z "${pa_n}1LA-roadmap-chief" "$pa_line"
pa_run "$st" 2026-11-10T00:00:00Z "${pa_n}1LA-roadmap-chief" "$pa_line"
pa_run "$st" 2026-11-20T00:00:00Z "${pa_n}1LB-roadmap-chief" "$pa_line"
same 'a stem seen unchanged for over 14 days is never pruned while it is read' "$(pa_age "$st" "${pa_n}1LB-roadmap-chief" age_gen)" 2

GD="$PA/golden"; mkdir -p "$GD/state" "$GD/docs"
gd_l1='pool-disposition: '"$KP"'-1 question one more round authority=O-v1.1.3-0001'
gd_l2='pool-disposition: '"$KP"'-2 park operator words: hold it'
gd_l3='pool-disposition: '"$KP"'-3 hold on the merge wake=pr:4999'
gd_l4='pool-disposition: '"$KP"'-4 hold on the other merge wake=pr:4998'
gd_l5='pool-disposition: '"$KP"'-5 park until then wake=date:2026-11-18'
gd_doc() { printf '%s\n' '# chief' '' 'release: v1.1.3' '' '## Live state' "${@:2}" '' '## Results' > "$GD/docs/HIMMEL-nextleg-$1-roadmap-chief.md"; }
gd_doc 2026-11-08GA "$gd_l2" "$gd_l3"
gd_doc 2026-11-09GB "$gd_l2" "$gd_l3" "$gd_l4"
gd_doc 2026-11-15GD "$gd_l1" "$gd_l2" "$gd_l3" "$gd_l4" "$gd_l5"
printf '%s\n' "$GD/docs/HIMMEL-nextleg-2026-11-08GA-roadmap-chief.md" "$GD/docs/HIMMEL-nextleg-2026-11-09GB-roadmap-chief.md" > "$GD/seed.list"
TICK_STATE_DIR="$GD/state" TICK_NOW=2026-11-15T12:00:00Z bash "$SUT" --pool-holds --seed-age "$GD/seed.list" > /dev/null 2>&1
jq -n '{ts: "2026-11-15T12:00:00Z", status: "OK", words_records: [{id: "O-v1.1.3-0001", decision: "9", keys: ["'"$KP"'-1"], op: "none", verbatim: "Approved one more round"}], asks_operator_keys: []}' \
    > "$GD/state/release-state-HIMMEL-nextleg-2026-11-15GD-roadmap-chief.json"
printf '4999\tfeat/a\tfalse\tme\tfalse\n4998\tfeat/b\tfalse\tme\tfalse\n' > "$GD/open.tsv"
HIMMEL_RELEASE_STATE_DIR="$PH/rel" TICK_STATE_DIR="$GD/state" TICK_NOW=2026-11-15T12:00:00Z NEXT_DISPATCH_MIRROR="$PHM" TICK_GH_CMD="$PH/gh" PH_GH_LOG="$PH/gh.log" \
    PH_GH_STATES=4999:OPEN,4998:OPEN bash "$SUT" --pool-holds --doc "$GD/docs/HIMMEL-nextleg-2026-11-15GD-roadmap-chief.md" --open-prs "$GD/open.tsv" > /dev/null 2>&1
same 'golden holds file: the producer output equals fixtures/pool-holds-golden.json' \
    "$(jq -S 'del(.doc)' "$GD/state/pool-holds-HIMMEL-nextleg-2026-11-15GD-roadmap-chief.json" 2>/dev/null)" "$(sed "s/@@KP@@/$KP/g" "$HERE/fixtures/pool-holds-golden.json" | jq -S 'del(.doc)' 2>/dev/null)"

if [ "$fails" -eq 0 ]; then
    printf '%s\n' 'PASS - test-tick-fields-late.sh'
    exit 0
fi
printf 'FAIL - test-tick-fields-late.sh (%s failure(s))\n' "$fails"
exit 1
