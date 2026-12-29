#!/usr/bin/env bash
# Promise: Ready-check handles read refusals, lock contention, owner review and evidence failures.
# shellcheck disable=SC2015,SC2034,SC2153,SC2154
KP=HIMMEL
set -uo pipefail
# shellcheck source=scripts/lib/portable-timeout.sh
. "$(cd "$(dirname "$0")" && pwd)/../../lib/portable-timeout.sh"
# shellcheck source=tests/testlib-ready-check.sh
. "$(cd "$(dirname "$0")" && pwd)/tests/testlib-ready-check.sh"

jira_db_bug_rows

reset_stubs
rm -rf "$tmp/quota"
rc=0; out="$(STUB_GH_RL=1 run 2>&1)" || rc=$?
check    "9479 T3: every read refused -> exit 2 (it was 'cannot resolve owner/repo')" "$rc" "2"
contains "9479 T3: the line names the quota" "$out" "QUOTA-PAUSE"
check    "9479 I8: no false phrase when every read is refused" "$(grep -c 'cannot resolve owner/repo\|\[FAIL\]\|READY-CHECK FAIL' <<< "$out" | tr -d ' ')" "0"
check    "9479 I4: a refusal leaves one marker keyed <pr>.<head>" "$(find "$tmp/quota/blocked" -type f -name "$PR.$SHA" 2>/dev/null | wc -l | tr -d ' ')" "1"
contains "9479 I4: the marker names the reason" "$(cat "$tmp/quota/blocked/$PR.$SHA" 2>/dev/null)" "reason=rate-limit"
contains "9479 I4: the marker names the caller" "$(cat "$tmp/quota/blocked/$PR.$SHA" 2>/dev/null)" "caller=ready-check.sh"
first_epoch=$(sed -n 's/^first_epoch=//p' "$tmp/quota/blocked/$PR.$SHA" 2>/dev/null)
sleep 1
rc=0; out="$(STUB_GH_RL=1 run 2>&1)" || rc=$?
check    "9479 I4: a second refusal keeps first_epoch" "$(sed -n 's/^first_epoch=//p' "$tmp/quota/blocked/$PR.$SHA" 2>/dev/null)" "$first_epoch"
check    "9479 I4: a second refusal leaves still one marker" "$(find "$tmp/quota/blocked" -type f ! -name '.lock*' 2>/dev/null | wc -l | tr -d ' ')" "1"
rm -rf "$tmp/quota"
rc=0; out="$(STUB_GH_RL=late run 2>&1)" || rc=$?
check    "9479 T3: a refusal after repo view -> exit 2, not exit 1" "$rc" "2"
contains "9479 T3: the late refusal names the quota" "$out" "QUOTA-PAUSE"
check    "9479 T3: the late refusal drops the FAIL rows" "$(grep -c '\[FAIL\]' <<< "$out" | tr -d ' ')" "0"
check    "9479 I4: the late refusal leaves a marker" "$(find "$tmp/quota/blocked" -type f -name "$PR.$SHA" 2>/dev/null | wc -l | tr -d ' ')" "1"
rm -rf "$tmp/quota"
rc=0; out="$(READY_CHECK_DEADLINE=0 STUB_GH_RL=late run 2>&1)" || rc=$?
check    "9479 T3: unarmed, a refusal is still exit 2" "$rc" "2"
contains "9479 T3: unarmed, the rows print first" "$out" "[FAIL]"
contains "9479 T3: unarmed, the quota line follows them" "$out" "QUOTA-PAUSE"
rm -rf "$tmp/quota"
rc=0; out="$(STUB_MSS=BEHIND run 2>&1)" || rc=$?
check    "9479 T3: a real FAIL with no refused read is still exit 1" "$rc" "1"
contains "9479 T3: a real FAIL still prints its row" "$out" "[FAIL] 1."
contains "9479 T3: a real FAIL still ends READY-CHECK FAIL" "$out" "READY-CHECK FAIL"
check    "9479 I4: a real FAIL leaves no marker" "$(find "$tmp/quota/blocked" -type f 2>/dev/null | wc -l | tr -d ' ')" "0"
rm -rf "$tmp/quota"
rc=0; out="$(RUN_MODE=none run 2>&1)" || rc=$?
check    "9479 I4: a usage error is exit 2" "$rc" "2"
check    "9479 I4: a usage error leaves no marker" "$(find "$tmp/quota/blocked" -type f 2>/dev/null | wc -l | tr -d ' ')" "0"
mkdir -p "$tmp/nojq"
for f_nj in /bin/* /usr/bin/*; do [ "${f_nj##*/}" = jq ] || ln -sf "$f_nj" "$tmp/nojq/${f_nj##*/}"; done
rc=0; out="$(PATH="$tmp/bin:$tmp/nojq" run 2>&1)" || rc=$?
check    "9479 I4: a missing jq is exit 2" "$rc" "2"
contains "9479 I4: a missing jq names jq" "$out" "jq not found"
check    "9479 I4: a missing jq leaves no marker" "$(find "$tmp/quota/blocked" -type f 2>/dev/null | wc -l | tr -d ' ')" "0"
reset_stubs

reset_stubs
r1_shared="$tmp/lock-cache-r1"; mkdir -p "$r1_shared"
r1_fails0=$fails
env GH_PR_SNAPSHOT_CACHE_DIR="$r1_shared" GH_LOG="$tmp/holder.log" STUB_HEAD="$SHA" \
    STUB_NWO="$NWO" STUB_ROLLUP="$GREEN_ROLLUP" STUB_COMMITS="$GREEN_COMMITS" \
    STUB_GH_STALL=3 bash "$HERE/../../lib/gh-pr-snapshot.sh" "$NWO" 0 "$PR" > /dev/null 2>&1 &
r1_holder=$!
r1_took=no
for _ in $(seq 1 50); do
    if compgen -G "$r1_shared/*.lock/pid" > /dev/null; then r1_took=yes; break; fi
    sleep 0.1
done
check "R1: the holder took the snapshot lock" "$r1_took" "yes"
r1_alive=no; kill -0 "$r1_holder" 2>/dev/null && r1_alive=yes
check "R1: the holder still holds the lock when the run starts" "$r1_alive" "yes"
: > "$GH_LOG"
rc=0; out="$(GH_PR_SNAPSHOT_LOCK_WAIT=30 RUN_CACHE="$r1_shared" run)" || rc=$?
check "R1: a run that meets a held lock exits 0" "$rc" "0"
contains "R1: the verdict is PASS" "$out" "READY-CHECK PASS"
for r1_item in 1 2 3 4 5 6; do
    check "R1: item $r1_item passes" "$(grep -c "^\[PASS\] $r1_item\." <<< "$out" | tr -d ' ')" "1"
done
r1_reads=$(grep -Ec '^(repo view|pr view|api graphql)' "$GH_LOG" || true)
check "R1: the wait adds no gh read (at most 2 snapshot-shaped reads, saw ${r1_reads:-0})" "$([ "${r1_reads:-0}" -le 2 ] && echo yes || echo no)" "yes"
r1_hrc=0; wait "$r1_holder" || r1_hrc=$?
check "R1: the holder finished its read" "$r1_hrc" "0"
[ "$fails" -eq "$r1_fails0" ] || grep -E '^\[(PASS|FAIL)\] (1|2|3|4|5|6|16)\.' <<< "$out"
reset_stubs
# shellcheck source=scripts/lib/timeout-bin.sh
. "$HERE/../../lib/timeout-bin.sh"
REAL_TIMEOUT="$_TIMEOUT_BIN"
if [ -z "$REAL_TIMEOUT" ]; then
  echo "ok - deadline rows skipped: no GNU timeout on this host (ready-check runs without the deadline there)"
else
mkdir -p "$tmp/dl-bin"
cat > "$tmp/dl-bin/timeout" <<STUB
#!/usr/bin/env bash
[ "\$1" = "--version" ] || echo "\$*" >> "$tmp/timeout.log"
exec "$REAL_TIMEOUT" "\$@"
STUB
chmod +x "$tmp/dl-bin/timeout"
: > "$tmp/timeout.log"
rc=0; out="$(PATH="$tmp/dl-bin:$PATH" run)" || rc=$?
check "deadline: default run still passes" "$rc" "0"
check "deadline: the default is 450 s" "$(grep -c -E '^-k 5 450 bash .*ready-check\.sh ' "$tmp/timeout.log" | tr -d ' ')" "1"
: > "$tmp/timeout.log"
rc=0; out="$(READY_CHECK_DEADLINE=7 PATH="$tmp/dl-bin:$PATH" run)" || rc=$?
check "deadline: the override reaches the wrapper" "$(grep -c -E '^-k 5 7 bash .*ready-check\.sh ' "$tmp/timeout.log" | tr -d ' ')" "1"
check "deadline: the override run passes" "$rc" "0"
: > "$tmp/timeout.log"
rc=0; out="$(READY_CHECK_DEADLINE=0 PATH="$tmp/dl-bin:$PATH" run)" || rc=$?
check "deadline: 0 means no wrapper" "$(grep -c -E '^-k 5 [0-9]+ bash [^ ]*ready-check\.sh ' "$tmp/timeout.log" | tr -d ' ')" "0"
check "deadline: 0 still passes" "$rc" "0"
rc=0; out="$(READY_CHECK_DEADLINE=2 STUB_GH_STALL=30 run 2>&1)" || rc=$?
check "deadline: a stalled gh read exits 2 (nothing was judged)" "$rc" "2"
contains "deadline: the line names the deadline and its variable" "$out" "no verdict within the 2 s deadline (READY_CHECK_DEADLINE)"
contains "11402: a cut with no timed-out read names the local work" "$out" "no GitHub read had timed out"
notcontains "11402: a cut with no timed-out read blames no read" "$out" "stalled"
check "deadline: a cut with no refused read leaves no marker (it may be local)" "$(find "$tmp/quota/blocked" -type f 2>/dev/null | wc -l | tr -d ' ')" "0"
check "deadline: a cut prints no FAIL row" "$(grep -c '\[FAIL\]\|READY-CHECK FAIL' <<< "$out" | tr -d ' ')" "0"
rm -rf "$tmp/quota"
mkdir -p "$tmp/st-bin"
# shellcheck disable=SC2016  # the stub body must expand at run time, not here
printf '#!/usr/bin/env bash\n[ ! -s "${GH_READ_REFUSED_FILE:-/dev/null}" ] || sleep 60\nexec "%s" "$@"\n' "$(command -v jq)" > "$tmp/st-bin/jq"
chmod +x "$tmp/st-bin/jq"
st_t0=$SECONDS
rc=0; out="$(PATH="$tmp/st-bin:$PATH" GH_READ_TIMEOUT=2 READY_CHECK_DEADLINE=40 STUB_OR_SNAP_SLEEP=30 run 2>&1)" || rc=$?
st_took=$((SECONDS - st_t0))
check "11402: a timed-out read ends the run (exit 2)" "$rc" "2"
contains "11402: the output names the timed-out read" "$out" "GH-STALL github read timed out"
check "11402: the run ends on the read, not on the deadline (took $st_took s)" "$([ "$st_took" -lt 25 ] && echo yes || echo no)" "yes"
contains "11402: the marker says stall" "$(cat "$tmp/quota/blocked/$PR.$SHA" 2>/dev/null)" "reason=stall"
rm -rf "$tmp/quota"

opt_read "a required read (the PR's files)" '/files --jq \.\[\] \| \{filename' 2
opt_read "check 15, the CodeRabbit status" '/statuses' same
export RUN_MODE=only7
opt_read "check 14, the title under --only 7" '--json title' same
unset RUN_MODE
export STUB_MSS=BLOCKED
opt_read "the note that names what blocks: the base" '\[\.base\.ref,' same
export STUB_OR_RD=REVIEW_REQUIRED
opt_read "the note that names what blocks: the rules" 'rules/branches/' same
unset STUB_MSS STUB_OR_RD
export STUB_GO_GATE=1 STUB_ROLLUP='[{"name":"build","status":"COMPLETED","conclusion":"FAILURE"}]'
opt_read "the note on a held CI" ' R=1 ' same
unset STUB_GO_GATE STUB_ROLLUP
rm -f "$GH_LOG.seq"
rc=0; out="$(STUB_SNAP_SEQ='UNKNOWN 124 CLEAN' run 2>&1)" || rc=$?
check "11402 F1 a snapshot read again: a timed-out one is made good by the next" "$rc $(grep -c '^GH-STALL' <<< "$out")" "0 0"
rm -f "$GH_LOG.seq"
rc=0; out="$(STUB_SNAP_SEQ='UNKNOWN 124 124 124 124 124' run 2>&1)" || rc=$?
check "11402 F1 a snapshot read again: a state that stays unread is not judged" "$rc $(grep -c '^GH-STALL' <<< "$out")" "2 1"
rm -f "$GH_LOG.seq"
rc=0; out="$(STUB_SNAP_SEQ='UNKNOWN 124 UNKNOWN UNKNOWN UNKNOWN UNKNOWN' run 2>&1)" || rc=$?
check "11402 F1 a snapshot read again: an early time-out outlives later UNKNOWN answers" "$rc $(grep -c '^GH-STALL' <<< "$out")" "2 1"
rm -rf "$tmp/quota" "$GH_LOG.seq"

wr_dir="$tmp/wrap/scripts/handover/chief-kit"
wr="$wr_dir/ready-check.sh"
mkdir -p "$wr_dir"
cp -R "$HERE/../../lib" "$tmp/wrap/scripts/lib"
awk '/^usage\(\) \{/ { exit } { print }' "$SCRIPT" > "$wr"
cat >> "$wr" <<'TAIL'
row() { printf 'read graphql stall\n' >> "$GH_READ_REFUSED_FILE"; }
away() { ( set -m; sleep 90 & echo "$!" > "$WR_PID"; wait ); }
case "$WORK" in
    late) row; echo "READY-CHECK PASS"; exit 0 ;;
    away) away & sleep 1; row; sleep 40 ;;
    cut) away & sleep 40 ;;
    stall) row; sleep 40 ;;
    hold) sleep 40 ;;
    quick) echo "READY-CHECK PASS" ;;
esac
TAIL
export WR_PID="$tmp/wr.pid"
wr_run() { env WORK="$1" TMPDIR="$tmp" HIMMEL_QUOTA_DIR="$tmp/quota" GHQ_REPO="$NWO" "${@:2}" bash "$wr" "$PR" "$SHA" 2>&1; }
wr_child() {
    local p n=0
    p=$(cat "$WR_PID" 2>/dev/null) || { echo "never started"; return 0; }
    while [ "$n" -lt 20 ] && kill -0 "$p" 2>/dev/null; do sleep 0.1; n=$((n + 1)); done
    if kill -0 "$p" 2>/dev/null; then kill "$p"; echo alive; else echo gone; fi
    rm -f "$WR_PID"
}
rc=0; out="$(wr_run late)" || rc=$?
check "11402 F3 a read that times out in the last second still counts" "$rc $(grep -c 'READY-CHECK PASS' <<< "$out")" "2 0"
rc=0; out="$(wr_run away)" || rc=$?
check "11402 F3 a timed-out read also ends a child in its own process group" "$rc $(wr_child)" "2 gone"
rc=0; out="$(wr_run cut READY_CHECK_DEADLINE=5)" || rc=$?
check "11402 F3 the limit also ends a child in its own process group" "$rc $(wr_child)" "2 gone"
contains "11402 F3 and it names the limit" "$out" "no verdict within the 5 s deadline (READY_CHECK_DEADLINE)"
st_t0=$SECONDS
rc=0; out="$(wr_run stall READY_CHECK_DEADLINE=0)" || rc=$?
check "11402 F3 with no limit a timed-out read still ends the run" "$rc $([ $((SECONDS - st_t0)) -lt 25 ] && echo soon || echo late)" "2 soon"
WORK=hold TMPDIR="$tmp" HIMMEL_QUOTA_DIR="$tmp/quota" bash "$wr" "$PR" "$SHA" >/dev/null 2>&1 &
wr_pid=$!
sleep 2
kill "$wr_pid"; wait "$wr_pid" 2>/dev/null
sleep 2
check "11402 F3 a cancelled run leaves no process behind" "$(pgrep -f "$wr" | wc -l | tr -d ' ')" "0"
st_t0=$SECONDS
rc=0; out="$(wr_run hold _CHIEF_RELAY_UNTIL="$(($(date +%s) + 46))")" || rc=$?
check "11402 F2 in the waiter's relay the check ends 40 s before the relay" "$rc $([ $((SECONDS - st_t0)) -lt 25 ] && echo soon || echo late)" "2 soon"
contains "11402 F2 and says that nothing was judged" "$out" "left in the chief waiter's relay; no GitHub read had timed out; the local work was slow or hung, or a GitHub read was still waiting. Nothing was judged"
rc=0; out="$(wr_run quick _CHIEF_RELAY_UNTIL="$(($(date +%s) + 20))")" || rc=$?
check "11402 F2 a relay with no time left judges nothing" "$rc $(grep -c 'Nothing was judged' <<< "$out")" "2 1"
rc=0; out="$(wr_run quick _CHIEF_RELAY_UNTIL="$(($(date +%s) - 600))")" || rc=$?
check "11402 F2 a relay that is long over does not bind" "$rc $out" "0 READY-CHECK PASS"
rm -rf "$tmp/quota"
r2_shared="$tmp/lock-cache-r2"; mkdir -p "$r2_shared"
env GH_PR_SNAPSHOT_CACHE_DIR="$r2_shared" GH_LOG="$tmp/holder2.log" STUB_HEAD="$SHA" \
    STUB_NWO="$NWO" STUB_ROLLUP="$GREEN_ROLLUP" STUB_COMMITS="$GREEN_COMMITS" \
    STUB_GH_STALL=600 "$REAL_TIMEOUT" -k 2 12 bash "$HERE/../../lib/gh-pr-snapshot.sh" "$NWO" 0 "$PR" > /dev/null 2>&1 &
r2_holder=$!
r2_took=no
for _ in $(seq 1 50); do
    if compgen -G "$r2_shared/*.lock/pid" > /dev/null; then r2_took=yes; break; fi
    sleep 0.1
done
check "R2: the holder took the snapshot lock" "$r2_took" "yes"
r2_t0=$SECONDS
rc=0; out="$(GH_PR_SNAPSHOT_LOCK_WAIT=2 RUN_CACHE="$r2_shared" run)" || rc=$?
r2_elapsed=$((SECONDS - r2_t0))
check "R2: a lock that never frees fails the run" "$rc" "1"
contains "R2: the verdict is FAIL" "$out" "READY-CHECK FAIL"
notcontains "R2: never a PASS verdict" "$out" "READY-CHECK PASS"
for r2_item in 1 2 3 5 6; do
    check "R2: item $r2_item fails closed" "$(grep -c "^\[FAIL\] $r2_item\." <<< "$out" | tr -d ' ')" "1"
done
check "R2: the run ended on the lock wait, inside the holder's life (took $r2_elapsed s)" "$([ "$r2_elapsed" -lt 12 ] && echo yes || echo no)" "yes"
contains "R2: item 1 names why the snapshot was unreadable" "$out" "still held by pid"
wait "$r2_holder" 2>/dev/null || true
r2_left=no; compgen -G "$r2_shared/*.lock" > /dev/null && r2_left=yes
check "R2: the killed holder's trap freed its lock" "$r2_left" "no"
reset_stubs
r4_shared="$tmp/lock-cache-r4"; mkdir -p "$r4_shared"
r4_mark="$tmp/r4-holder.pid"; rm -f "$r4_mark"
r4_t0=$SECONDS
rc=0; out="$(STUB_MSS=UNKNOWN STUB_HOLD_MARK="$r4_mark" STUB_HOLD_TIMEOUT="$REAL_TIMEOUT" STUB_HOLD_LIFE=90 STUB_HOLD_LIB="$HERE/../../lib/gh-pr-snapshot.sh" RUN_CACHE="$r4_shared" run)" || rc=$?
r4_elapsed=$((SECONDS - r4_t0))
check "R4: the peer read was started" "$([ -s "$r4_mark" ] && echo yes || echo no)" "yes"
check "R4: a mergeStateStatus that stays UNKNOWN fails the run" "$rc" "1"
check "R4: item 1 fails on UNKNOWN, not on an unreadable PR" "$(grep -c '^\[FAIL\] 1\. .*mergeStateStatus=UNKNOWN' <<< "$out" | tr -d ' ')" "1"
for r4_item in 2 3 5 6; do
    check "R4: item $r4_item still judges the last good read" "$(grep -c "^\[PASS\] $r4_item\." <<< "$out" | tr -d ' ')" "1"
done
notcontains "R4: no cannot read" "$out" "cannot read"
contains "R4: item 1 names the re-read's 5 s lock wait" "$out" "after 5 s"
check "R4: the re-reads ended inside the peer's life (took $r4_elapsed s)" "$([ "$r4_elapsed" -lt 90 ] && echo yes || echo no)" "yes"
r4_hpid=$(cat "$r4_mark" 2>/dev/null) || r4_hpid=""
[ -z "$r4_hpid" ] || kill "$r4_hpid" 2>/dev/null || true
for _ in $(seq 1 100); do compgen -G "$r4_shared/*.lock" > /dev/null || break; sleep 0.1; done
r4_left=no; compgen -G "$r4_shared/*.lock" > /dev/null && r4_left=yes
check "R4: the killed peer's trap freed its lock" "$r4_left" "no"
fi
reset_stubs

C20="$tmp/c20"
git init -q --bare "$tmp/c20-origin.git"
git init -q -b main "$C20"
git -C "$C20" config user.email t@example.com; git -C "$C20" config user.name t; git -C "$C20" config commit.gpgsign false
printf 'a\nkeep\n' > "$C20/f.sh"
git -C "$C20" add f.sh; git -C "$C20" commit -q -m "chore: init"
git -C "$C20" remote add origin "$tmp/c20-origin.git"
git -C "$C20" push -q origin main
git -C "$C20" checkout -q -b feat/b
printf 'branch\nkeep\n' > "$C20/f.sh"; git -C "$C20" commit -q -am "feat(x): [$KP-1] branch edit"
C20_BRANCH_TIP=$(git -C "$C20" rev-parse HEAD)
git -C "$C20" checkout -q main
printf 'main\nkeep\n' > "$C20/f.sh"; git -C "$C20" commit -q -am "fix(y): [$KP-2] other edit (#12)"
git -C "$C20" push -q origin main
git -C "$C20" checkout -q feat/b
git -C "$C20" merge -q main >/dev/null 2>&1
printf 'branch and main\nkeep\n' > "$C20/f.sh"; git -C "$C20" add f.sh; git -C "$C20" commit -q --no-edit
C20_MERGED=$(git -C "$C20" rev-parse HEAD)
git -C "$C20" checkout -q -b feat/ours "$C20_BRANCH_TIP"
git -C "$C20" merge -q main >/dev/null 2>&1
git -C "$C20" checkout -q --ours f.sh; git -C "$C20" add f.sh; git -C "$C20" commit -q --no-edit
C20_OURS=$(git -C "$C20" rev-parse HEAD)
C20_LINE='\n## Conflicts resolved\n- f.sh vs #12: kept both edits, the branch line and main line\n'

reset_stubs
rc=0; out="$(REPO="$C20" SHA="$C20_MERGED" run)" || rc=$?
contains "item 20: a conflicted f.sh with no body line FAILs" "$out" "[FAIL] 20."
contains "item 20: no body line: prints the line to add" "$out" "- f.sh vs #12: <what you kept and why>"

reset_stubs
rc=0; out="$(STUB_BODY="$GREEN_BODY$C20_LINE" REPO="$C20" SHA="$C20_MERGED" run)" || rc=$?
contains "item 20: the body line for f.sh PASSes" "$out" "[PASS] 20."
notcontains "item 20: with the line: no FAIL" "$out" "[FAIL] 20."

reset_stubs
rc=0; out="$(STUB_BODY="$GREEN_BODY$C20_LINE" REPO="$C20" SHA="$C20_OURS" run)" || rc=$?
c20_warn=$(grep '^\[WARN\] 20\.' <<< "$out" || true)
contains "item 20: an ours resolution WARNs" "$c20_warn" "ours"
contains "item 20: the ours WARN names #12" "$c20_warn" "#12"
notcontains "item 20: an ours resolution with its line is no FAIL" "$out" "[FAIL] 20."

C20_STUB_ANCHOR="$tmp/c20-stub-anchor"
cp -R "$TP_ANCHOR" "$C20_STUB_ANCHOR"
printf 'import sys\nsys.exit(2)\n' > "$C20_STUB_ANCHOR/scripts/eval/conflicts/conflicts.py"
reset_stubs
rc=0; out="$(READY_CHECK_ANCHOR="$C20_STUB_ANCHOR" REPO="$C20" SHA="$C20_MERGED" run)" || rc=$?
contains "item 20: a detector exiting 2 WARNs conflicts unknown" "$out" "[WARN] 20. conflicts unknown"
notcontains "item 20: a detector exiting 2 is never a FAIL" "$out" "[FAIL] 20."

reset_stubs
rc=0; out="$(STUB_HEAD="$C20_MERGED" REPO="$C20" run7)" || rc=$?
c20_fail=$(grep '^\[FAIL\] 20\.' <<< "$out" || true)
contains "item 20 under --only 7: runs on the item-7 head and FAILs" "$out" "[FAIL] 20."
contains "item 20 under --only 7: names f.sh" "$out" "- f.sh vs #12: <what you kept and why>"
contains "item 20 under --only 7: the FAIL line names the head" "$c20_fail" "${C20_MERGED:0:7}"
check "item 20 under --only 7: the lint fails" "$rc" "1"
contains "item 20 under --only 7: says COVERAGE-LINT FAIL" "$out" "COVERAGE-LINT FAIL"
reset_stubs

git -C "$REPO" config ghstub.nwo "$NWO"
NOWHERE="$tmp/nowhere"; mkdir -p "$NOWHERE"
DECOY="$tmp/decoy"; mkdir -p "$DECOY"
git -C "$DECOY" init -q
git -C "$DECOY" config ghstub.nwo other/luna
export STUB_NWO_BY_CWD=1
reset_stubs
rc=0; base_out="$(run)" || rc=$?; base_rc=$rc
check "anchor: control from the checkout passes" "$base_rc" "0"
contains "anchor: control says READY-CHECK PASS" "$base_out" "READY-CHECK PASS"

: > "$GH_LOG"
rc=0; out="$(RUN_CWD="$NOWHERE" run)" || rc=$?
check "anchor R1: from a directory outside any repo, same exit as the checkout" "$rc" "$base_rc"
check "anchor R1: from a directory outside any repo, same output as the checkout" "$out" "$base_out"
notcontains "anchor R1: no cannot-resolve refusal from nowhere" "$out" "cannot resolve owner/repo"

: > "$GH_LOG"
rc=0; out="$(RUN_CWD="$DECOY" run)" || rc=$?
check "anchor R2: from a decoy repo, same exit as the checkout" "$rc" "$base_rc"
check "anchor R2: from a decoy repo, same output as the checkout" "$out" "$base_out"
check "anchor R2: no gh call names the decoy's repo" "$(grep -c 'other/luna' "$GH_LOG")" "0"

: > "$GH_LOG"
rc=0; out="$(GIT_DIR="$DECOY/.git" GIT_WORK_TREE="$DECOY" run)" || rc=$?
check "anchor R15: an inherited GIT_DIR on a decoy gives the checkout's exit" "$rc" "$base_rc"
check "anchor R15: an inherited GIT_DIR on a decoy gives the checkout's output" "$out" "$base_out"
check "anchor R15: no gh call names the decoy's repo" "$(grep -c 'other/luna' "$GH_LOG")" "0"

mkdir -p "$tmp/empty-objects"
rc=0; out="$(GIT_OBJECT_DIRECTORY="$tmp/empty-objects" run)" || rc=$?
check "anchor: an inherited GIT_OBJECT_DIRECTORY gives the checkout's exit" "$rc" "$base_rc"
check "anchor: an inherited GIT_OBJECT_DIRECTORY gives the checkout's output" "$out" "$base_out"

: > "$GH_LOG"
rc=0; out="$(GIT_CONFIG_PARAMETERS="'ghstub.nwo=other/luna'" run)" || rc=$?
check "anchor: an inherited GIT_CONFIG_PARAMETERS gives the checkout's exit" "$rc" "$base_rc"
check "anchor: an inherited GIT_CONFIG_PARAMETERS gives the checkout's output" "$out" "$base_out"
check "anchor: an inherited GIT_CONFIG_PARAMETERS names no decoy repo to gh" "$(grep -c 'other/luna' "$GH_LOG")" "0"

mkdir -p "$tmp/nodebin"
export NODE_LOG="$tmp/node.log"; : > "$NODE_LOG"
cat > "$tmp/nodebin/node" <<'STUB'
#!/usr/bin/env bash
echo "$1" >> "$NODE_LOG"
exit 1
STUB
chmod +x "$tmp/nodebin/node"
rc=0; out="$(PATH="$tmp/nodebin:$PATH" RUN_JIRA_CMD="" RUN_CWD="$NOWHERE" STUB_BODY="$BO_GOOD" STUB_PR_TITLE='fix(x): ['"$KP"'-900] thing' run)" || rc=$?
check "anchor: no jira CLI call is made through a bare /scripts path" "$(grep -c '^/scripts/jira' "$NODE_LOG")" "0"
check "anchor: the jira CLI is called through the script's own primary checkout" "$([ "$(grep -c "^$test_primary/scripts/jira/dist/index.js\$" "$NODE_LOG")" -ge 1 ] && echo yes)" "yes"

RW="$tmp/rel-tree"
mkdir -p "$RW/scripts/handover/chief-kit"
cp "$SCRIPT" "$RW/scripts/handover/chief-kit/ready-check.sh"
cp -R "$REPO_ROOT/scripts/lib" "$RW/scripts/lib"
printf 'echo REL-TREE-LIB-MARKER\n' >> "$RW/scripts/lib/non-gating-contexts.sh"
rc=0; out="$(RUN_CWD="$RW" RUN_SCRIPT=scripts/handover/chief-kit/ready-check.sh run)" || rc=$?
contains "anchor R10: relative entry from the tree root reaches the checks" "$out" "[PASS] 1."
contains "anchor R10: the relative entry loads its own tree's lib" "$out" "REL-TREE-LIB-MARKER"

PRIM="$tmp/prim-repo"; LINKED="$tmp/prim-linked"
git init -q "$PRIM"
git -C "$PRIM" config user.email t@example.com
git -C "$PRIM" config user.name tester
git -C "$PRIM" commit -q --allow-empty -m "chore: init"
git -C "$PRIM" config ghstub.nwo "$NWO"
git -C "$PRIM" worktree add -q --detach "$LINKED"
mkdir -p "$LINKED/scripts/handover/chief-kit"
cp "$SCRIPT" "$LINKED/scripts/handover/chief-kit/ready-check.sh"
cp -R "$REPO_ROOT/scripts/lib" "$LINKED/scripts/lib"
export STUB_CWD_LOG="$tmp/stub-cwd.log"; : > "$STUB_CWD_LOG"
rc=0; out="$(RUN_CWD="$NOWHERE" RUN_HIMMEL_REPO="" RUN_SCRIPT="$LINKED/scripts/handover/chief-kit/ready-check.sh" run)" || rc=$?
contains "anchor: with HIMMEL_REPO empty the script reaches the checks from any cwd" "$out" "[PASS] 1."
check "anchor: with HIMMEL_REPO empty gh reads the primary checkout, not the linked worktree the script sits in" "$(sort -u "$STUB_CWD_LOG")" "$(cd "$PRIM" && pwd -P)"

rc=0; out="$(cd "$NOWHERE" && HIMMEL_REPO=rel/path bash "$SCRIPT" --observe "$PR" "$SHA" 2>&1)" || rc=$?
check "anchor: a relative HIMMEL_REPO is refused with exit 2" "$rc" "2"
contains "anchor: the refusal names HIMMEL_REPO" "$out" "HIMMEL_REPO"
contains "anchor: the relative refusal is the exact line" "$out" "ready-check: HIMMEL_REPO (rel/path) is not an absolute path - refusing to let it pick the gated checkout; nothing was judged"
rc=0; out="$(cd "$NOWHERE" && HIMMEL_REPO="$NOWHERE/gone" bash "$SCRIPT" --observe "$PR" "$SHA" 2>&1)" || rc=$?
check "anchor: a HIMMEL_REPO that is not a directory is refused with exit 2" "$rc" "2"
contains "anchor: the not-a-directory refusal is the exact line" "$out" "ready-check: the gated checkout HIMMEL_REPO ($NOWHERE/gone) is not a directory; nothing was judged"

mkdir -p "$DECOY/sub"
git -C "$DECOY" remote add origin git@github.com:Other/LUNA.git
: > "$GH_LOG"; : > "$STUB_CWD_LOG"
rc=0; out="$(RUN_CWD="$NOWHERE" RUN_MODE=outside run 2>&1)" || rc=$?
check "Q1 control: --outside with no --target exits 0" "$rc" "0"
check "Q1 control: --outside with no --target reads HIMMEL_REPO's repo" "$(sort -u "$STUB_CWD_LOG")" "$(cd "$REPO" && pwd -P)"
check "Q1 control: --outside with no --target names HIMMEL_REPO's slug to gh" "$([ "$(grep -c "$NWO" "$GH_LOG")" -ge 1 ] && echo yes)" "yes"
: > "$GH_LOG"; : > "$STUB_CWD_LOG"
rc=0; out="$(RUN_CWD="$NOWHERE" RUN_MODE=outside RUN_OUTSIDE_FLAGS="--target $DECOY/sub" run 2>&1)" || rc=$?
check "Q1 --target <other repo> --outside: exit 0" "$rc" "0"
contains "Q1 --target <other repo> --outside: prints the predicate" "$out" "outside-pr: "
check "Q1 --target <other repo> --outside: gh repo view runs in the target's top level, not HIMMEL_REPO" "$(sort -u "$STUB_CWD_LOG")" "$(cd "$DECOY" && pwd -P)"
check "Q1 --target <other repo> --outside: the PR read names the target's slug" "$([ "$(grep -c 'other/luna' "$GH_LOG")" -ge 1 ] && echo yes)" "yes"
check "Q1 --target <other repo> --outside: no gh call names HIMMEL_REPO's slug" "$(grep -c "$NWO" "$GH_LOG")" "0"
rc=0; out="$(RUN_CWD="$NOWHERE" RUN_MODE=outside RUN_OUTSIDE_FLAGS="--target $NOWHERE" run 2>&1)" || rc=$?
check "Q1 --target outside any work tree: exit 2" "$rc" "2"
contains "Q1 --target outside any work tree: the refusal names it" "$out" "ready-check: the target ($NOWHERE) is not inside a git work tree; nothing was judged"
rc=0; out="$(RUN_CWD="$NOWHERE" RUN_MODE=outside RUN_OUTSIDE_FLAGS="--target $DECOY --target $REPO" run 2>&1)" || rc=$?
check "Q1 a repeated --target: exit 2" "$rc" "2"
contains "Q1 a repeated --target: the refusal names it" "$out" "ready-check: --target is given once"
rc=0; out="$(cd "$NOWHERE" && HIMMEL_REPO="$REPO" bash "$SCRIPT" --target 2>&1)" || rc=$?
check "Q1 --target with no directory: exit 2" "$rc" "2"
contains "Q1 --target with no directory: the refusal names it" "$out" "ready-check: --target takes a directory"
for url in ssh://git@github.com:2222/other/luna https://github.com/other/luna.git; do
    git -C "$DECOY" remote set-url origin "$url"
    rc=0; out="$(RUN_MODE=outside RUN_OUTSIDE_FLAGS="--target $DECOY" run 2>&1)" || rc=$?
    check "Q1 --target accepts $url" "$rc" "0"
done
for url in https://github.com/other/fork.git "$tmp/repo-origin.git"; do
    git -C "$DECOY" remote set-url origin "$url"
    : > "$GH_LOG"
    rc=0; out="$(RUN_MODE=outside RUN_OUTSIDE_FLAGS="--target $DECOY" run 2>&1)" || rc=$?
    check "Q1 --target whose origin ($url) is not gh's repository: exit 2" "$rc" "2"
    contains "Q1 --target rejects the origin" "$out" "is not other/luna, the repository gh resolves"
    check "Q1 --target mismatched origin: no PR read" "$(grep -vc '^repo view ' "$GH_LOG")" "0"
done
git -C "$DECOY" config --add remote.origin.url https://github.com/other/luna.git
: > "$GH_LOG"
rc=0; out="$(RUN_MODE=outside RUN_OUTSIDE_FLAGS="--target $DECOY" run 2>&1)" || rc=$?
contains "Q1 two origin URLs: the refusal names the count" "$out" "the target's origin has 2 URLs; exactly one is required"
check "Q1 multiple origin URLs, last matches gh: exit 2" "$rc" "2"
check "Q1 multiple origin URLs: no PR read" "$(grep -vc '^repo view ' "$GH_LOG")" "0"
rmdir "$DECOY/sub"
unset STUB_NWO_BY_CWD
reset_stubs

OR_GATE="$REPO_ROOT/scripts/ci/codeowner-review-gate.mjs"
OR_BASE_SHA=0123456789abcdef0123456789abcdef01234567
OR_MOVED=fedcba9876543210fedcba9876543210fedcba98
or_rollup() { printf '[{"name":"codeowner-review-gate","workflowName":"codeowner-review-gate","status":"COMPLETED","conclusion":"%s"}]' "$1"; }
cat > "$tmp/gate-error.mjs" <<'GATE'
console.log('codeowner-review-gate: ERROR — boom');
process.exit(2);
GATE
cat > "$tmp/gate-fail.mjs" <<'GATE'
console.log('codeowner-review-gate: FAIL — o is an outside contributor; code-owner approval at the current head is required from: @alice (no review)');
process.exit(1);
GATE
or_reset() {
    unset STUB_OR_RD STUB_OR_PERM STUB_OR_AUTHOR STUB_OR_AUTHOR_TYPE STUB_OR_REVIEWS STUB_OR_FILES STUB_OR_CODEOWNERS STUB_OR_NOGATE
    unset STUB_OR_RULES_FAIL STUB_OR_RATELIMIT STUB_OR_BASE_FAIL STUB_OR_GATE_FAIL STUB_OR_MOVE_HEAD STUB_OR_MOVE_BASE STUB_OR_HANG STUB_OR_SNAP_SLEEP STUB_OR_GQL STUB_OR_GQL_RATE STUB_OR_BAD_PR OR_ARGS
    export STUB_OR_GATE_FILE="$OR_GATE" READY_CHECK_GATE_SCRIPT="$OR_GATE"
    rm -f "$STUB_OR_DIR"/*.count "$STUB_OR_DIR"/*.log "$tmp/quota/quota.tsv"
    reset_stubs
}
or_go() { rc=0; out="$(RUN_MODE=owner run 2>/dev/null)" || rc=$?; }
or_is() { check "$1: exit" "$rc" "$2"; contains "$1: the line" "$out" "$3"; }
or_outside() { STUB_OR_PERM=read STUB_OR_AUTHOR=outsider; export STUB_OR_PERM STUB_OR_AUTHOR; }

for mode in "--owner-review" "--only 7"; do
    : > "$GH_LOG"
    read -r -a mode_args <<< "$mode"
    rc=0; out="$(HIMMEL_REPO="$REPO" GH_CMD="$tmp/bin/gh" bash "$SCRIPT" --target "$REPO" "${mode_args[@]}" "$PR" 2>&1)" || rc=$?
    check "Q1 --target with $mode: exit 2" "$rc" "2"
    check "Q1 --target with $mode: no gh call" "$(gh_log)" ""
done
printf '%s\n' 'import {writeFileSync} from "node:fs"; writeFileSync(process.env.GATE_CANARY, "ran");' > "$tmp/gate-canary.mjs"
for mode in "no seam" canary; do
    or_reset
    if [ "$mode" = canary ]; then READY_CHECK_GATE_SCRIPT="$tmp/gate-canary.mjs"; else unset READY_CHECK_GATE_SCRIPT; fi
    rc=0; out="$(GATE_CANARY="$tmp/ran" STUB_ROLLUP="$(or_rollup SKIPPED)" RUN_FLAGS="--target $REPO --observe" run 2>&1)" || rc=$?
    contains "Q1 --target full READY, $mode: owner-review unknown" "$out" "owner-review: unknown (gate: not run for a --target repository)"
    contains "Q1 --target full READY, $mode: the line is advisory" "$out" "READY-CHECK PASS"
    check "Q1 --target full READY, $mode: exit 0" "$rc" "0"
    if [ "$mode" = canary ]; then
        check "Q1 --target full READY: the gate canary never runs" "$([ -f "$tmp/ran" ] && echo ran)" ""
    else
        check "Q1 --target full READY, no seam: no gate-program request" "$([ -s "$STUB_OR_DIR/gate-fetch.log" ] && echo fetched)" ""
    fi
done

or_reset
STUB_ROLLUP="$(or_rollup SKIPPED)" or_go
or_is "OR1 an owner PR with the gate required" 0 "owner-review: not-required (rule-a: yotamleo has admin permission; check at head: SKIPPED)"

or_reset; STUB_ROLLUP="$(or_rollup FAILURE)" or_go
or_is "OR1n a rule-a PASS whose head check is FAILURE" 2 "owner-review: unknown (gate-mismatch:"
or_reset; STUB_OR_RULES_FAIL=1 or_go
or_is "OR1r the required-set read fails" 2 "owner-review: unknown (required-set:"
or_reset
mkdir -p "$tmp/quota"
printf 'main\tcore\t10\t5000\t%s\t%s\tok\n' "$(( $(date +%s) + 3000 ))" "$(date +%s)" > "$tmp/quota/quota.tsv"
or_go
or_is "OR1q the fixture quota paused" 2 "owner-review: unknown (required-set: QUOTA-PAUSE"
or_reset; STUB_SNAPSHOT_FAIL=1 or_go
or_is "OR1s the snapshot fails" 2 "owner-review: unknown (snapshot:"
or_reset; READY_CHECK_GATE_SCRIPT="$tmp/gate-error.mjs" STUB_ROLLUP="$(or_rollup SKIPPED)" or_go
or_is "OR1g the gate script prints ERROR" 2 "owner-review: unknown (gate: codeowner-review-gate: ERROR"
or_reset; READY_CHECK_GATE_SCRIPT="$tmp/gate-fail.mjs" STUB_ROLLUP="$(or_rollup SKIPPED)" or_go
or_is "OR1x the gate script FAILs an owner whose head check is SKIPPED" 2 "owner-review: unknown (gate-mismatch:"
or_reset; STUB_OR_MOVE_HEAD="$OR_MOVED" or_go
or_is "OR1v the head moves between the snapshot and the re-read" 2 "owner-review: unknown (snapshot:"
or_reset; unset READY_CHECK_GATE_SCRIPT; STUB_ROLLUP="$(or_rollup SKIPPED)" or_go
or_is "OR1f no seam: the script is fetched through the contents API" 0 "owner-review: not-required (rule-a:"
contains "OR1f: the fetch is pinned at base.sha" "$(cat "$STUB_OR_DIR/gate-fetch.log")" "?ref=$OR_BASE_SHA"
or_reset; unset READY_CHECK_GATE_SCRIPT; STUB_OR_GATE_FAIL=1 or_go
or_is "OR1fn the contents read fails" 2 "owner-review: unknown (gate: script unreadable"
or_reset; STUB_OR_BASE_FAIL=1 or_go
or_is "OR1b the pulls/<n> base read fails" 2 "owner-review: unknown (snapshot:"
or_reset; STUB_OR_MOVE_BASE="$OR_MOVED" or_go
or_is "OR1vb the base moves between the base read and the re-read" 2 "owner-review: unknown (snapshot:"

or_reset; or_outside; STUB_ROLLUP="$(or_rollup FAILURE)" or_go
or_is "OR2 an outside author with no approval" 0 "owner-review: required (owed: outsider is an outside contributor; code-owner approval at the current head is required from: @alice (no review))"
or_reset; or_outside; STUB_OR_NOGATE=1 or_go
or_is "OR2n the same author, gate not required" 0 "owner-review: not-required (no-rule:"
or_reset; STUB_OR_AUTHOR='dependabot[bot]' STUB_OR_AUTHOR_TYPE=Bot STUB_AUTHOR=app/dependabot STUB_ROLLUP="$(or_rollup FAILURE)"
export STUB_OR_AUTHOR STUB_OR_AUTHOR_TYPE
or_go
or_is "OR2b a Bot author" 0 "owner-review: required (owed:"
rc=0; out="$(RUN_MODE=outside run 2>/dev/null)" || rc=$?
contains "OR2b: --outside on the same stubs says outside-pr: no" "$out" "outside-pr: no"
unset STUB_AUTHOR STUB_OR_AUTHOR STUB_OR_AUTHOR_TYPE
or_reset; or_outside; STUB_OR_CODEOWNERS='docs/ @alice\n' STUB_ROLLUP="$(or_rollup FAILURE)" or_go
or_is "OR2x no covering owner" 0 "owner-review: required (blocked:"

or_reset; STUB_OR_RD=REVIEW_REQUIRED STUB_ROLLUP="$(or_rollup SKIPPED)" or_go
or_is "OR3 REVIEW_REQUIRED" 0 "owner-review: required (owed: GitHub reviewDecision REVIEW_REQUIRED)"
or_reset; STUB_OR_RD=CHANGES_REQUESTED or_go
or_is "OR3c CHANGES_REQUESTED" 0 "owner-review: required (changes-requested:"
or_reset; or_outside; STUB_OR_RD=APPROVED STUB_ROLLUP="$(or_rollup FAILURE)" or_go
or_is "OR3a APPROVED, an outside author missing approvals" 0 "owner-review: required (owed:"
or_reset; STUB_OR_RD=APPROVED STUB_ROLLUP="$(or_rollup SKIPPED)" or_go
or_is "OR3a APPROVED on an owner" 0 "owner-review: required (satisfied: GitHub reviewDecision APPROVED)"
or_reset; STUB_ROLLUP="$(or_rollup SKIPPED)" or_go
notcontains "OR3n an empty reviewDecision is not required" "$out" "owner-review: required"

or_reset; export STUB_OR_GQL=1; OR_ARGS="77 78" STUB_ROLLUP="$(or_rollup SKIPPED)" or_go
or_is "OR4 two PRs" 0 "#77 owner-review: not-required (rule-a:"
contains "OR4: the second PR has its own prefixed line" "$out" "#78 owner-review: not-required (rule-a:"
check "OR4: one GraphQL snapshot query" "$(wc -l < "$STUB_OR_DIR/gql.count" | tr -d ' ')" "1"
or_reset; export STUB_OR_GQL=1; OR_ARGS="101 102 103 104 105 106 107 108 109 110 111 112" or_go
check "OR4c: twelve PRs, twelve lines" "$(grep -c '^#1[01][0-9] owner-review: ' <<< "$out")" "12"
check "OR4c: two GraphQL snapshot queries (chunks of 10)" "$(wc -l < "$STUB_OR_DIR/gql.count" | tr -d ' ')" "2"
or_reset; export STUB_OR_GQL=1 STUB_OR_BAD_PR=79; OR_ARGS="77 78 79" or_go
or_is "OR4r the batch fails: the PR that fails alone is unknown" 2 "#79 owner-review: unknown (snapshot:"
contains "OR4r: the others are retried alone and answer" "$out" "#77 owner-review: not-required"
contains "OR4r: the second other too" "$out" "#78 owner-review: not-required"

or_reset; STUB_OR_RATELIMIT=1 or_go
or_is "OR5r the rules read answers a rate limit" 2 "owner-review: unknown (required-set:"
notcontains "OR5r: no quota line replaces it" "$out" "QUOTA"
or_reset; export STUB_OR_GQL=1 STUB_OR_GQL_RATE=1 OR_ARGS="77 78"; : > "$tmp/or5s-refused"
GH_READ_REFUSED_FILE="$tmp/or5s-refused" or_go
or_is "OR5s a rate-limited snapshot read" 2 "#77 owner-review: unknown (snapshot:"
check "OR5s: the caller's refused-read file stays empty" "$(wc -c < "$tmp/or5s-refused" | tr -d ' ')" "0"
cat > "$tmp/gate-hang.mjs" <<'GATE'
setInterval(() => {}, 1000);
GATE
or_reset; READY_CHECK_GATE_SCRIPT="$tmp/gate-hang.mjs"; export READY_CHECK_GATE_SCRIPT
t0=$(date +%s); or_go; t1=$(date +%s)
or_is "OR5t a gate script that never ends" 2 "owner-review: unknown (gate: timeout after 30 s)"
check "OR5t: it ends inside 45 s" "$([ $((t1 - t0)) -le 45 ] && echo yes)" "yes"
or_reset; export STUB_OR_HANG=1; OR_ARGS="--deadline 3 77"
t0=$(date +%s); or_go; t1=$(date +%s)
or_is "OR5d --deadline 3 over a hung base read" 2 "owner-review: unknown (gate: deadline)"
check "OR5d: it ends inside 8 s" "$([ $((t1 - t0)) -le 8 ] && echo yes)" "yes"
or_reset; export STUB_OR_SNAP_SLEEP=4; OR_ARGS="--deadline 3 77"
t0=$(date +%s); or_go; t1=$(date +%s)
or_is "OR5e --deadline 3 over a snapshot read that outlasts it" 2 "owner-review: unknown (gate: deadline)"
check "OR5e: it ends inside 10 s" "$([ $((t1 - t0)) -le 10 ] && echo yes)" "yes"

or_reset; export STUB_OR_BASE_FAIL=1
rc=0; out="$(run 2>/dev/null)" || rc=$?
check "OR6 the full run exits 0 with an unknown line" "$rc" "0"
contains "OR6: the line is printed" "$out" "owner-review: unknown (snapshot:"
or_pos=$(grep -n '^owner-review:' <<< "$out" | cut -d: -f1)
dd_pos=$(grep -n '^The three-dot diff read' <<< "$out" | cut -d: -f1)
tp_pos=$(grep -n '^TRUST-PATH:' <<< "$out" | cut -d: -f1)
vd_pos=$(grep -n '^READY-CHECK ' <<< "$out" | cut -d: -f1)
check "OR6: after the three-dot-diff line, before TRUST-PATH and the verdict" "$((dd_pos < or_pos && or_pos < tp_pos && tp_pos < vd_pos))" "1"
or_reset; export STUB_OR_BASE_FAIL=1; STUB_FILES="scripts/lib/fixtures/anything.txt"
rc=0; out="$(run 2>/dev/null)" || rc=$?
check "OR6: with TRUST-PATH yes the full run still exits 0" "$rc" "0"
or_pos=$(grep -n '^owner-review:' <<< "$out" | cut -d: -f1)
tp_pos=$(grep -n '^TRUST-PATH: yes' <<< "$out" | cut -d: -f1)
check "OR6: the line sits before TRUST-PATH: yes" "$((or_pos < tp_pos))" "1"
or_reset; export STUB_OR_BASE_FAIL=1; STUB_MSS=BLOCKED
rc=0; out="$(run 2>/dev/null)" || rc=$?
check "OR6n another item fails: exit 1" "$rc" "1"
contains "OR6n: the line is unchanged" "$out" "owner-review: unknown (snapshot:"
or_reset; export STUB_OR_RATELIMIT=1; STUB_MSS=BLOCKED
rc=0; out="$(run 2>/dev/null)" || rc=$?
check "OR6r another item fails and the rules read is rate limited: exit 1, not 2" "$rc" "1"
contains "OR6r: the line is unknown (required-set:" "$out" "owner-review: unknown (required-set:"
check "OR6r: no blocked mark in the fixture quota dir" "$(find "$tmp/quota" -type f ! -name quota.tsv 2>/dev/null | wc -l | tr -d ' ')" "0"

or_reset
t0=$(date +%s); rc=0; out="$(run 2>/dev/null)" || rc=$?; t1=$(date +%s)
or_base_rc=$rc; or_base_s=$((t1 - t0))
or_reset; export STUB_OR_HANG=1
t0=$(date +%s); rc=0; out="$(run 2>/dev/null)" || rc=$?; t1=$(date +%s)
contains "OR6t the hung owner-review reads print the deadline line" "$out" "owner-review: unknown (gate: deadline)"
check "OR6t: the exit code equals the baseline's" "$rc" "$or_base_rc"
check "OR6t: the run ends within baseline + 22 s" "$([ $((t1 - t0)) -le $((or_base_s + 22)) ] && echo yes)" "yes"

OR7_ROOT="$tmp/or7-root"; mkdir -p "$OR7_ROOT"
printf 'himmel_github_token_vm2=or7dummytok\n' > "$OR7_ROOT/.env"
or_reset
t0=$(date +%s); rc=0; out="$(GH_READ_ENV_ROOT="$OR7_ROOT" STUB_ROLLUP="$(or_rollup SKIPPED)" RUN_MODE=owner run 2>/dev/null)" || rc=$?; t1=$(date +%s)
or_is "OR7 the real shim and gate" 0 "owner-review: not-required (rule-a:"
check "OR7: under 5 s" "$([ $((t1 - t0)) -lt 5 ] && echo yes)" "yes"
check "OR7: each gate call reaches the stub once" "$(wc -l < "$STUB_OR_DIR/gate-calls.log" | tr -d ' ')" "2"
check "OR7: every gate call carries the read token" "$(grep -c '^GH_TOKEN=or7dummytok ' "$STUB_OR_DIR/gate-calls.log")" "2"
or_reset

RC19_H="$tmp/rc19-handover"; mkdir -p "$RC19_H"
RC19_GLOG="$RC19_H/.locks/interaction/gate.log"
RC19_CALLS="$tmp/rc19-calls.log"
RC19_BASE="$tmp/rc19-base"
git init -q --bare "$tmp/rc19-origin.git"
git init -q "$RC19_BASE"
mkdir -p "$RC19_BASE/scripts/lib" "$RC19_BASE/scripts/handover/chief-kit"
cp "$HERE/../../lib/interaction-call.sh" "$HERE/../../lib/timeout-bin.sh" "$HERE/../../lib/himmel-tmp.sh" "$HERE/../../lib/handover-path.sh" "$RC19_BASE/scripts/lib/"
: > "$RC19_BASE/scripts/handover/chief-kit/go.sh"
cat > "$RC19_BASE/scripts/handover/chief-kit/current-base-interaction.sh" <<'IHELPER'
#!/usr/bin/env bash
[ -z "${STUB_RC19_LOG:-}" ] || printf '%s\n' "$*" >> "$STUB_RC19_LOG"
tip=$(git -C "$(dirname "$0")/../../.." ls-remote origin refs/heads/main | cut -f1)
case "${STUB_RC19:-ok}" in
    ok) printf 'INTERACTION base=%s class=DISJOINT proof=-\n' "$tip"; exit 0 ;;
    weird) printf 'INTERACTION base=%s class=WEIRD proof=-\n' "$tip"; exit 0 ;;
    hang) sleep 60; exit 0 ;;
    *) printf 'INTERACTION-REFUSED reason=needs-proof\nNEXT: bash scripts/handover/chief-kit/current-base-interaction.sh prove %s %s\n' "$2" "$3"; exit 1 ;;
esac
IHELPER
git -C "$RC19_BASE" add -A
git -C "$RC19_BASE" -c user.name=t -c user.email=t@t commit -q -m init
git -C "$RC19_BASE" remote add origin https://github.com/acme/repo.git
git -C "$RC19_BASE" config "url.$tmp/rc19-origin.git.insteadOf" https://github.com/acme/repo.git
git -C "$RC19_BASE" push -q origin HEAD:refs/heads/main 2>/dev/null
git -C "$tmp/rc19-origin.git" symbolic-ref HEAD refs/heads/main
git -C "$RC19_BASE" fetch -q origin
git -C "$RC19_BASE" remote set-head origin main > /dev/null
rc19_anchor() {
    local d="$tmp/rc19-$1"
    cp -R "$RC19_BASE" "$d"
    sed "s/^INTERACTION_GATE=.*/INTERACTION_GATE=$2/" "$HERE/../../lib/interaction-gate.sh" > "$d/scripts/lib/interaction-gate.sh"
    printf '%s' "$d"
}
cat > "$tmp/bin/gh19" <<'STUB'
#!/usr/bin/env bash
case " $* " in
    *" --json baseRefName "*)
        [ "${STUB_BASE19:-main}" != fail ] || exit 1
        [ "${STUB_BASE19:-main}" != stall ] || { [ -z "${GH_READ_REFUSED_FILE:-}" ] || [ "${GH_READ_TIMEOUT:-120}" -ge 15 ] || printf 'read graphql stall\n' >> "$GH_READ_REFUSED_FILE"; exit 124; }
        printf '%s\n' "${STUB_BASE19:-main}"; exit 0 ;;
esac
exec "$STUB_REAL_GH19" "$@"
STUB
chmod +x "$tmp/bin/gh19"
export STUB_REAL_GH19="$tmp/bin/gh" STUB_RC19_LOG="$RC19_CALLS"
unset RC19_HD
rc19_run() {
    reset_stubs
    RC=0
    OUT="$(READY_CHECK_ANCHOR="$1" GH_CMD="$tmp/bin/gh19" HANDOVER_DIR="${RC19_HD-$RC19_H}" RUN_FLAGS="${RC19_FLAGS-}" run 2>/dev/null)" || RC=$?
}
RC19_ENF=$(rc19_anchor enf enforce)
RC19_SHD=$(rc19_anchor shd shadow)
check "RC19 fixture: the enforce anchor's phase line is explicit" "$(grep -c '^INTERACTION_GATE=enforce$' "$RC19_ENF/scripts/lib/interaction-gate.sh")" "1"
check "RC19 fixture: the shadow anchor's phase line is explicit" "$(grep -c '^INTERACTION_GATE=shadow$' "$RC19_SHD/scripts/lib/interaction-gate.sh")" "1"

for rc19_p in enforce shadow; do
    rc19_a=$(rc19_anchor "nolib-$rc19_p" "$rc19_p"); rm -f "$rc19_a/scripts/lib/interaction-call.sh"
    rc19_run "$rc19_a"
    contains "RC19-1 $rc19_p: an unreadable call library fails item 19" "$OUT" "[FAIL] 19. interaction: gate-unavailable"
done
rc19_a=$(rc19_anchor nolib-nonharness enforce); rm -f "$rc19_a/scripts/lib/interaction-call.sh" "$rc19_a/scripts/handover/chief-kit/go.sh"
rc19_run "$rc19_a"
notcontains "RC19-1n: a non-harness anchor without the library prints no item-19 line" "$OUT" "19. interaction"
contains "RC19-1n: and ready-check still reaches its verdict" "$OUT" "READY-CHECK "
rc19_a=$(rc19_anchor nolib-other enforce); rm -f "$rc19_a/scripts/lib/interaction-call.sh"
git -C "$rc19_a" remote set-url origin https://github.com/other/thing.git
rc19_run "$rc19_a"
notcontains "RC19-1o: a PR on another repo than the anchor's prints no item-19 line" "$OUT" "19. interaction"
contains "RC19-1o: and ready-check still reaches its verdict" "$OUT" "READY-CHECK "

rc19_a=$(rc19_anchor notool-enf enforce); printf '_TIMEOUT_BIN=""\n' > "$rc19_a/scripts/lib/timeout-bin.sh"
rc19_run "$rc19_a"
contains "RC19-2 enforce: a missing timeout tool fails item 19" "$OUT" "[FAIL] 19. interaction: blocked-retry:timeout-tool-missing"
rc19_a=$(rc19_anchor notool-shd shadow); printf '_TIMEOUT_BIN=""\n' > "$rc19_a/scripts/lib/timeout-bin.sh"
rc19_run "$rc19_a"
contains "RC19-2 shadow: a missing timeout tool only warns" "$OUT" "[WARN] 19. interaction (shadow): blocked-retry:timeout-tool-missing"

STUB_BASE19=fail rc19_run "$RC19_ENF"
contains "RC19-3 enforce: an unreadable base fails item 19" "$OUT" "[FAIL] 19. interaction: blocked-retry:target-unknown"
STUB_BASE19=fail rc19_run "$RC19_SHD"
contains "RC19-3 shadow: an unreadable base only warns" "$OUT" "[WARN] 19. interaction (shadow): blocked-retry:target-unknown"

STUB_RC19=hang READY_CHECK_ITEM19_BOUND=1 rc19_run "$RC19_ENF"
contains "RC19-4: an outer timeout fails item 19" "$OUT" "[FAIL] 19. interaction: blocked-retry:gate-timeout"

STUB_RC19=weird rc19_run "$RC19_ENF"
contains "RC19-5: an abnormal gate answer fails item 19, naming it" "$OUT" "[FAIL] 19. interaction: blocked-retry:gate-abnormal:class"

STUB_BASE19=release rc19_run "$RC19_ENF"
notcontains "RC19-6: a non-target PR prints no item-19 line" "$OUT" "19. interaction"
contains "RC19-6: and ready-check still reaches its verdict" "$OUT" "READY-CHECK "

STUB_RC19=needs-proof rc19_run "$RC19_ENF"
contains "RC19-7 enforce: the refusal prints the prove command" "$OUT" "       INTERACTION-NEXT: bash scripts/handover/chief-kit/current-base-interaction.sh prove $PR $SHA"
STUB_RC19=needs-proof rc19_run "$RC19_SHD"
contains "RC19-7 shadow: the would-refuse prints the prove command" "$OUT" "       INTERACTION-NEXT: bash scripts/handover/chief-kit/current-base-interaction.sh prove $PR $SHA"
contains "RC19-7 shadow: the line is a shadow warning" "$OUT" "[WARN] 19. interaction (shadow): needs-proof"

RC19_FLAGS=--observe rc19_run "$RC19_ENF"
rc19_base_rc=$RC
RC19_FLAGS=--observe STUB_RC19=needs-proof rc19_run "$RC19_ENF"
contains "RC19-8: under --observe an enforce refusal is a warning" "$OUT" "[WARN] 19. interaction (observe): needs-proof"
notcontains "RC19-8: and not a failure" "$OUT" "[FAIL] 19. interaction"
check "RC19-8: and the READY exit equals the passing run's" "$RC" "$rc19_base_rc"
RC19_FLAGS=--observe STUB_BASE19=stall rc19_run "$RC19_ENF"
contains "11402 F1 interaction base under --observe: only a warning" "$OUT" "[WARN] 19. interaction (observe): blocked-retry:target-unknown"
check "11402 F1 interaction base under --observe: the exit equals the passing run's" "$RC" "$rc19_base_rc"
STUB_BASE19=stall rc19_run "$RC19_ENF"
check "11402 F1 interaction base, enforced: the refusal is not judged" "$RC" "2"
rm -rf "$tmp/quota"

rm -f "$RC19_GLOG"
rc19_run "$RC19_ENF"
contains "RC19-9: a pass prints the audit without its prefix" "$OUT" "[PASS] 19. interaction: ok class=DISJOINT live="
notcontains "RC19-9: the prefix is gone" "$OUT" "interaction: INTERACTION"
check "RC19-9: the gate log has a ready-check line" "$([ "$(grep -c 'ready-check' "$RC19_GLOG" 2>/dev/null)" -ge 1 ] && echo yes)" "yes"

rm -f "$RC19_GLOG"
RC19_HD="$tmp/rc19-no-such-root" rc19_run "$RC19_ENF"
contains "RC19-11: an unresolvable handover root still gives a target PR its verdict" "$OUT" "] 19. interaction"
check "RC19-11: and no gate log lands under any root" "$(find "$RC19_ENF" "$RC19_H" "$tmp/rc19-no-such-root" -name gate.log 2>/dev/null | wc -l | tr -d ' ')" "0"
STUB_BASE19=release RC19_HD="$tmp/rc19-no-such-root" rc19_run "$RC19_ENF"
notcontains "RC19-11: a non-target PR prints no item-19 line on an unresolvable root" "$OUT" "19. interaction"

rm -f "$RC19_GLOG"; : > "$RC19_CALLS"
RUN_MODE=only7 rc19_run "$RC19_ENF"
notcontains "RC19-10: an --only 7 run prints no item-19 line" "$OUT" "19. interaction"
check "RC19-10: and makes no helper call" "$(wc -l < "$RC19_CALLS" | tr -d ' ')" "0"
check "RC19-10: and writes no gate-log line" "$([ -e "$RC19_GLOG" ] && echo present || echo absent)" "absent"

EV25_MIR="$tmp/ev25-mirror"
EV25_LOG="$tmp/ev25-comments.log"
EV25_COMMENTS="$tmp/ev25-comments.json"
EV25_NEXT="$tmp/bin/gh"
mkdir -p "$EV25_MIR" "$tmp/ev25bin"
printf '## Proof\n\nRun the suite and read the output.\n' > "$EV25_MIR/$KP-100.md"
printf '## Proof\n\nEvidence: none (class: macos; paths: scripts/) — macOS-only keychain path\n' > "$EV25_MIR/$KP-101.md"
printf '## Proof\n\nEvidence: none (class: macos; paths: scripts/) — macOS-only keychain path\nEvidence: before-after\n' > "$EV25_MIR/$KP-103.md"
cat > "$tmp/ev25bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in
    "api repos/"*"/issues/"*"/comments"*)
        echo "$*" >> "$EV25_LOG"
        [ -z "${EV25_RL:-}" ] || { echo "GraphQL: API rate limit already exceeded for user ID 1. (RATE_LIMIT)" >&2; exit 1; }
        cat "$EV25_COMMENTS"; exit 0 ;;
esac
exec "$EV25_NEXT" "$@"
STUB
chmod +x "$tmp/ev25bin/gh"
EV25_SHA256=$(printf '%064d' 7)
ev25_comments() {
    jq -n --arg b "$(printf 'before and after\n[manifest.json](u) sha256 \140%s\140\n\n<!-- himmel:evidence-%s -->\n' "$EV25_SHA256" "$SHA")" --arg a "$1" \
        '[{author_association:$a,html_url:"https://example.invalid/c/1",body:$b}]' > "$EV25_COMMENTS"
}
ev25() {
    local rc=0
    : > "$EV25_LOG"
    out="$(PATH="$tmp/ev25bin:$PATH" EV25_LOG="$EV25_LOG" EV25_COMMENTS="$EV25_COMMENTS" EV25_NEXT="$EV25_NEXT" RUN_JIRA_MIRROR="$EV25_MIR" run 2>&1)" || rc=$?
    ev25_rc=$rc
    ev25_line=$(grep -F ' 25. ' <<< "$out" || true)
}
ev25_reads() { wc -l < "$EV25_LOG" | tr -d ' '; }

reset_stubs
printf '[]\n' > "$EV25_COMMENTS"
ev25
check "25 (a): a behaviour path with no marker FAILs" "$ev25_line" "[FAIL] 25. evidence: FAIL no trusted before/after evidence for head ${SHA:0:12}"
contains "25 (a): and READY-CHECK FAIL" "$out" "READY-CHECK FAIL"
check "25 (a): one comment read" "$(ev25_reads)" "1"
ev25_comments MEMBER
ev25
check "25 (b): a trusted marker passes" "$ev25_line" "[PASS] 25. evidence: ok https://example.invalid/c/1"
ev25_comments NONE
ev25
contains "25 (b): an untrusted author FAILs" "$ev25_line" "[FAIL] 25. evidence: FAIL no trusted"
STUB_FILES="docs/x.md" ev25
check "25 (c): docs-only is exempt" "$ev25_line" "[PASS] 25. evidence: not required (exempt: docs/test/chore only)"
check "25 (c): and no comment read" "$(ev25_reads)" "0"
STUB_FILES="docs/x.md" STUB_RENAMES="docs/x.md scripts/x/run.sh" ev25
contains "25 (c): a rename out of a behaviour path still needs evidence" "$ev25_line" "[FAIL] 25. evidence: FAIL no trusted"
STUB_PR_TITLE="feat(x): [$KP-101] thing" ev25
check "25 (d): the opt-out line passes" "$ev25_line" "[PASS] 25. evidence: not required (opt-out: macOS-only keychain path)"
check "25 (d): and no comment read" "$(ev25_reads)" "0"
printf '## Proof\n\nEvidence: before-after\n' > "$EV25_MIR/$KP-104.md"
chmod 000 "$EV25_MIR/$KP-104.md"
if [ ! -r "$EV25_MIR/$KP-104.md" ]; then
    STUB_FILES="docs/x.md" STUB_PR_TITLE="feat(x): [$KP-104] thing" ev25
    check "25 (e): a mirror that cannot be read FAILs, never exempt" "$ev25_line" "[FAIL] 25. evidence: unread ($KP-104: cannot read the Proof section of its jira mirror)"
fi
chmod 600 "$EV25_MIR/$KP-104.md"
STUB_PR_TITLE="feat(x): [$KP-198] thing" ev25
check "25 (e): a missing mirror file FAILs" "$ev25_line" "[FAIL] 25. evidence: unread ($KP-198 jira mirror)"
check "25 (e): and no comment read" "$(ev25_reads)" "0"
EV25_RL=1 ev25
check "25 (f): a refused comment read is exit 2" "$ev25_rc" "2"
contains "25 (f): the quota line" "$out" "QUOTA-PAUSE"
notcontains "25 (f): and no 25 row" "$out" "[FAIL] 25."
RUN_MODE=only7 ev25
check "25 (g): --only 7 prints no 25 line" "$ev25_line" ""
STUB_PR_TITLE="feat(x): [$KP-103] thing" ev25
check "25 (h): conflicting Evidence lines FAIL" "$ev25_line" "[FAIL] 25. evidence: unreadable input ($KP-103: conflicting Evidence lines)"
for ev25_f in AGENTS.md scripts/hooks/initiative-runbook.md; do
    printf '[]\n' > "$EV25_COMMENTS"
    STUB_FILES="$ev25_f" ev25
    contains "25 (i): $ev25_f alone needs evidence" "$ev25_line" "[FAIL] 25. evidence: FAIL no trusted"
done
for ev25_f in package.json requirements.txt; do
    STUB_AUTHOR=app/dependabot STUB_FILES="$ev25_f" STUB_PR_TITLE='chore(deps): bump x from 1.0.0 to 1.0.1' ev25
    check "25 (j): a Dependabot $ev25_f PR is exempt" "$ev25_line" "[PASS] 25. evidence: not required (exempt: dependency-only PR)"
    check "25 (j): and no comment read" "$(ev25_reads)" "0"
done
STUB_FILES=package.json STUB_PR_TITLE='chore(deps): bump x from 1.0.0 to 1.0.1' ev25
check "25 (j): the same keyless PR by another author FAILs" "$ev25_line" "[FAIL] 25. evidence: no ticket key in the title (put the ticket key in the PR title as [KEY])"
STUB_PR_TITLE='chore: tidy with no key' ev25
check "25 (k): a keyless title FAILs" "$ev25_line" "[FAIL] 25. evidence: no ticket key in the title (put the ticket key in the PR title as [KEY])"
STUB_PR_TITLE="feat(x): [$KP-101] [$KP-100] thing" ev25
contains "25 (l): the stricter second key requires evidence" "$ev25_line" "[FAIL] 25. evidence: FAIL no trusted"
ev25_comments MEMBER
STUB_PR_TITLE="feat(x): [$KP-101] [$KP-100] thing" ev25
check "25 (l): with a trusted marker it passes" "$ev25_line" "[PASS] 25. evidence: ok https://example.invalid/c/1"
STUB_PR_TITLE="feat(x): [$KP-101] [$KP-199] thing" ev25
check "25 (l): the second key's missing mirror FAILs" "$ev25_line" "[FAIL] 25. evidence: unread ($KP-199 jira mirror)"
check "25 (l): and no comment read" "$(ev25_reads)" "0"

echo "---"
if [ "$fails" -eq 0 ]; then
    echo "ALL PASS"
    exit 0
else
    echo "$fails FAILED"
    exit 1
fi
