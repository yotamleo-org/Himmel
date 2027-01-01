#!/usr/bin/env bash
# Promise: the 10944, 10306 and 11834 held-hi, close-candidate and pool-disposition rows keep running in CI, in their own suite so neither half nears the 600 s cap.
# shellcheck disable=SC2015,SC2059,SC2153,SC2154,SC2336
set -uo pipefail
KP=HIMMEL

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../../lib/portable-time.sh
. "$HERE/../../lib/portable-time.sh" || exit 1
if ! { [ -r "$HERE/tick-test-fixture.sh" ] && . "$HERE/tick-test-fixture.sh"; } 2>/dev/null; then
    printf 'FAIL - %s (tick-test-fixture.sh missing, unreadable or failing to load)\n' "$(basename "$0")"
    exit 1
fi
hh="$W/hh10944"; hh_kit="$hh/scripts/handover/chief-kit"
mkdir -p "$hh_kit" "$hh/mirror/HIMMEL"
for hh_f in "$HERE"/*; do ln -s "$hh_f" "$hh_kit/${hh_f##*/}"; done
for hh_f in "$HERE"/../*; do [ "${hh_f##*/}" = chief-kit ] || ln -s "$hh_f" "$hh/scripts/handover/${hh_f##*/}"; done
for hh_f in "$HERE"/../../*; do [ "${hh_f##*/}" = handover ] || ln -s "$hh_f" "$hh/scripts/${hh_f##*/}"; done
rm -f "$hh_kit/next-dispatchable.sh"
# shellcheck disable=SC2016  # the stub expands its own variable
printf '#!/usr/bin/env bash\ncat "$HH_ND_ROWS"\n' > "$hh_kit/next-dispatchable.sh"
cp -r "$W/repo" "$hh/repo"
hh_doc="$W/handover/hh-chief.md"
unset TICK_HELD_OLD_DAYS
printf '%s\n' '# HH — CHIEF' '' '## Results' > "$hh_doc"
hh_same() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$3' got '$2')"; fi; }
hh_issue() {
    printf '%s\n' '---' "key: \"$1\"" 'type: "Bug"' 'status: "To Do"' 'statusCategory: "To Do"' "priority: \"$2\"" "labels: [$3]" "fixVersions: [$4]" "created: \"$(date -u -d "-$5 days" +%Y-%m-%dT%H:%M:%S.000+0000)\"" '---' '' "# $1: t" '' '## Description' '' 'x' > "$hh/mirror/HIMMEL/$1.md"
}
hh_scope() { printf 'NEEDS-CHIEF-NOTE %s: merged PR #7 has no Remaining: line and no deferred line under ## Ticket coverage, needs a chief note before it is dispatched\n' "$1"; }
hh_tick() {
    local state="$hh/state-$1" rows="$2"
    shift 2
    env NEXT_DISPATCH_MIRROR="$hh/mirror/HIMMEL" TICK_STATE_DIR="$state" HH_ND_ROWS="$rows" REPO="$hh/repo" TICK_POOL_WAIT=60 TOKEN='' \
        bash "$hh_kit/tick.sh" "$@" --doc "$hh_doc" 2>/dev/null
    for hh_lock in "$state"/tick-pool-*.lock; do
        [ ! -e "$hh_lock" ] || flock -w 60 "$hh_lock" true
    done
}
hh_one() {
    hh_scope "$2" > "$hh/$1.rows"
    hh_tick "$1" "$hh/$1.rows"
}
hh_issue $KP-1 High '' '' 2
out="$(hh_one t1 "$KP-1")"
contains '(10944 T1) a held High merged-no-remainder key is on the tick line' "$out" ' held-hi='"$KP"'-1'
contains '(10944 T1) and has its section line' "$out" '# held-hi '"$KP"'-1 merged-no-remainder prio=High age=2d ver=-'
hh_issue $KP-2 Medium '' '' 10
out="$(hh_one t2 "$KP-2")"
not_contains '(10944 T2) a Medium versionless key 10 days old prints no held-hi' "$out" 'held-hi'
contains '(10944 T2) control: the snapshot was read' "$out" ' pool='
hh_issue $KP-3 Medium '' '"v1"' 40
out="$(hh_one t3 "$KP-3")"
contains '(10944 T3) a Medium key with a fixVersion 40 days old is held' "$out" '# held-hi '"$KP"'-3 merged-no-remainder prio=Medium age=40d ver=v1'
out="$(TICK_HELD_OLD_DAYS=60 hh_one t3b "$KP-3")"
not_contains '(10944 T3) TICK_HELD_OLD_DAYS raises the age bound' "$out" 'held-hi'
hh_issue $KP-4 Low '"operator-directed"' '' 1
out="$(hh_one t4 "$KP-4")"
contains '(10944 T4) an operator-directed versionless key is held' "$out" ' held-hi='"$KP"'-4'
out="$(hh_one t5 "$KP-5")"
contains '(10944 T5) a key whose mirror file is missing is held with prio=?' "$out" '# held-hi '"$KP"'-5 merged-no-remainder prio=? age=?d ver=-'
hh_one t6 $KP-1 > /dev/null
portable_touch_ago 120 "$hh"/state-t6/tick-pool-*.rows
out="$(TICK_POOL_MIN_SECS=999999 hh_tick t6 "$hh/t6.rows")"
contains '(10944 T6) a stale snapshot prints held-hi=?' "$out" ' held-hi=?'
not_contains '(10944 T6) and no section line' "$out" '# held-hi '
printf '# quota-pause QUOTA-PAUSE x\n' > "$hh/t7.rows"
out="$(hh_tick t7 "$hh/t7.rows")"
contains '(10944 T7) a quota-paused snapshot prints held-hi=?' "$out" ' held-hi=?'
printf '# gh-stall GH-STALL x\n' > "$hh/t7b.rows"
out="$(hh_tick t7b "$hh/t7b.rows")"
contains '(10944 T7) a stalled snapshot prints held-hi=?' "$out" ' held-hi=?'
printf 'NEEDS-CHIEF-NOTE '"$KP"'-1: merged PR #7 has no Remaining: line and no deferred line under ## Ticket coverage, needs a chief note before it is dispatched\n' > "$hh/t9.rows"
out="$(hh_tick t9 "$hh/t9.rows")"
contains '(10944 T9) a merged PR with no remainder is class merged-no-remainder' "$out" '# held-hi '"$KP"'-1 merged-no-remainder prio=High'
hh_issue $KP-6 Highest '' '' 1
hh_issue $KP-7 High '' '' 9
{ hh_scope $KP-1; hh_scope $KP-7; hh_scope $KP-6; } > "$hh/sort.rows"
out="$(hh_tick sort "$hh/sort.rows")"
contains '(10944) the set is sorted by priority, then oldest first' "$out" ' held-hi='"$KP"'-6,'"$KP"'-7,'"$KP"'-1'
hh_prio="$(python3 -I -c 'import ast,re,sys; print("\n".join("%s %d" % kv for kv in ast.literal_eval(re.search(r"^PRIO = (\{.*\})$", open(sys.argv[1]).read(), re.M)[1]).items()))' "$HERE/next-dispatchable.sh")"
: > "$hh/t10.rows"; hh_n=100; hh_want=()
while read -r hh_name hh_rank; do
    hh_n=$((hh_n + 1))
    hh_issue "HIMMEL-$hh_n" "$hh_name" '' '' 3
    hh_scope "HIMMEL-$hh_n" >> "$hh/t10.rows"
    [ "$hh_rank" -gt 1 ] || hh_want+=("HIMMEL-$hh_n")
done <<< "$hh_prio"
out="$(hh_tick t10 "$hh/t10.rows")"
hh_got="$(printf '%s\n' "$out" | tr ' ' '\n' | sed -n 's/^held-hi=//p' | tr ',' '\n' | LC_ALL=C sort | tr '\n' ' ')"
hh_same "(10944 T10) the tick's priority set is the dispatcher's rank 1 or better" "$hh_got" "$(printf '%s\n' "${hh_want[@]}" | LC_ALL=C sort | tr '\n' ' ')"
mkdir -p "$hh/t8-mirror/HIMMEL" "$hh/t8-workers"
cp "$hh/mirror/HIMMEL/${KP}-1.md" "$hh/t8-mirror/HIMMEL/"
printf '\nDoD\n- the row is green\n\nProof\n- a RED row that fails before the change\n' >> "$hh/t8-mirror/HIMMEL/${KP}-1.md"
printf '#!/usr/bin/env bash\nexit 0\n' > "$hh/gh-empty"; chmod +x "$hh/gh-empty"
mkdir -p "$hh/t8-git" "$hh/t8-jira"
git -C "$hh/t8-git" init -q -b main
GIT_CONFIG_GLOBAL=/dev/null git -C "$hh/t8-git" -c user.name=t -c user.email=t@e.x commit -q --allow-empty -m init
cat > "$hh/t8-jira/index.js" <<'STUB'
const a = process.argv.slice(2);
if (a[0] === 'release' && a[1] === 'core-check') for (const k of a.slice(a.indexOf('--key') + 1)) console.log('NOT-CORE ' + k);
else { console.error('stub jira: unknown command ' + a.join(' ')); process.exit(2); }
STUB
NEXT_DISPATCH_JIRA_CLI="$hh/t8-jira/index.js" NEXT_DISPATCH_GIT_DIR="$hh/t8-git" NEXT_DISPATCH_MAIN_REF=main NEXT_DISPATCH_BODY_CACHE=off \
    NEXT_DISPATCH_MIRROR="$hh/t8-mirror/HIMMEL" NEXT_DISPATCH_GH_CMD="$hh/gh-empty" bash "$HERE/next-dispatchable.sh" --dispositions --top 1000 --workers-dir "$hh/t8-workers" --no-classify > "$hh/t8.rows" 2>/dev/null
contains '(10944 T8) control: the real dispatcher lists the ticket naming no file with an unknown scope' "$(cat "$hh/t8.rows")" "$KP-1"$'\t'
contains '(10944 T8) and its row ends in files=?' "$(grep -F "$KP-1"$'\t' "$hh/t8.rows")" 'files=?'
not_contains '(10944 T8) the real dispatcher raises no chief note for a ticket naming no file' "$(cat "$hh/t8.rows")" 'NEEDS-CHIEF-NOTE'
out="$(hh_tick t8 "$hh/t8.rows")"
not_contains '(10944 T8) so the tick holds no key and has no no-scope class' "$out" 'held-hi'
printf 'NEEDS-CHIEF-NOTE '"$KP"'-1: no readable scope: its description names no file, needs a chief note before it is dispatched\n' > "$hh/t8-old.rows"
out="$(hh_tick t8old "$hh/t8-old.rows")"
not_contains '(11834 P2) an old no-readable-scope line is no held-hi class' "$out" 'held-hi'
not_contains '(11834 P2) and the tick prints no no-scope word' "$out" 'no-scope'
git init -q -b main "$hh/repo"
printf '# disposition '"$KP"'-101 blocker '"$KP"'-103 (In Progress, live), '"$KP"'-102 (To Do, live)\n# disposition '"$KP"'-104 blocker '"$KP"'-102 (To Do); blocker-unknown '"$KP"'-109\n# disposition '"$KP"'-105 blocker '"$KP"'-10 (To Do)\n' > "$hh/c.rows"
GIT_CONFIG_GLOBAL=/dev/null git -C "$hh/repo" -c user.name=t -c user.email=t@e.x commit -q --allow-empty -m "$(printf 'feat: x\n\n## Ticket coverage\n- %s-102 the thing: done\n- %s-103 the other: done\n- %s-100 not ten: done\n' "$KP" "$KP" "$KP")"
hh_sha="$(git -C "$hh/repo" log -1 --format=%H | cut -c1-7)"
out="$(hh_tick c3 "$hh/c.rows")"
not_contains '(10944 C3) with no origin/main there is no close candidate' "$out" 'close-cand'
contains '(10944 C3) control: the tick ran' "$out" 'TICK '
git -C "$hh/repo" update-ref refs/remotes/origin/main HEAD
mkdir -p "$hh/shim"
printf '#!/usr/bin/env bash\ncase "$*" in *--grep=*) echo x >> "%s" ;; esac\nexec "%s" "$@"\n' "$hh/gitlog" "$(command -v git)" > "$hh/shim/git"
chmod +x "$hh/shim/git"
PATH="$hh/shim:$PATH" hh_tick c1 "$hh/c.rows" > /dev/null
hh_calls="$(grep -c . "$hh/gitlog" 2>/dev/null)"
out="$(PATH="$hh/shim:$PATH" TICK_POOL_MIN_SECS=999999 hh_tick c1 "$hh/c.rows")"
contains '(10944 C1) a done-but-open blocker is listed with its dependants, by a tick that does not rebuild' "$out" "# close-candidate ${KP}-102 blocks ${KP}-101,${KP}-104 done-in $hh_sha"
hh_same '(10944 C1) the tick line lists it; an In Progress blocker and a longer key are not' "$(printf '%s\n' "$out" | tr ' ' '\n' | grep '^close-cand=')" 'close-cand='"$KP"'-102'
hh_same '(10944 C1) exactly one candidate' "$(printf '%s\n' "$out" | grep -c '^# close-candidate ')" '1'
hh_same '(10944 C4) the rebuild ran git log and the second tick ran none' "$([ "${hh_calls:-0}" -gt 0 ] && echo ran):$(grep -c . "$hh/gitlog" 2>/dev/null)" "ran:${hh_calls:-0}"
mkdir -p "$hh/shim-order" "$hh/shim-dead"
printf '#!/usr/bin/env bash\ncase "$*" in *--grep=*) if compgen -G "%s/state-c6/tick-pool-*.rows" > /dev/null; then echo published; else echo held-back; fi >> "%s" ;; esac\nexec "%s" "$@"\n' "$hh" "$hh/order" "$(command -v git)" > "$hh/shim-order/git"
# shellcheck disable=SC2016  # the stub expands its own variable
printf '#!/usr/bin/env bash\ncase "$*" in *--grep=*) echo x >> "%s"; kill -TERM "$PPID"; exit 1 ;; esac\nexec "%s" "$@"\n' "$hh/killed" "$(command -v git)" > "$hh/shim-dead/git"
chmod +x "$hh/shim-order/git" "$hh/shim-dead/git"
PATH="$hh/shim-order:$PATH" hh_tick c6 "$hh/c.rows" > /dev/null
{ order="$(env LC_ALL=C sort -u "$hh/order")"; } 2>/dev/null
hh_same '(10944 C6) the snapshot rows are published before the git scan starts' "$order" 'published'
mkdir -p "$hh/shim-old"
printf '#!/usr/bin/env bash\ncase "$*" in *--grep=*) if compgen -G "%s/state-c1/tick-pool-*.closecand" > /dev/null; then echo old-cache; else echo no-cache; fi >> "%s" ;; esac\nexec "%s" "$@"\n' "$hh" "$hh/during" "$(command -v git)" > "$hh/shim-old/git"
chmod +x "$hh/shim-old/git"
PATH="$hh/shim-old:$PATH" TICK_POOL_MIN_SECS=0 TICK_POOL_MAX_SKIP_SECS=0 hh_tick c1 "$hh/c.rows" > /dev/null
{ during="$(env LC_ALL=C sort -u "$hh/during")"; } 2>/dev/null
hh_same '(10944 C8) no older cache is readable beside new rows while the scan runs' "$during" 'no-cache'
PATH="$hh/shim-dead:$PATH" TICK_POOL_MIN_SECS=0 TICK_POOL_MAX_SKIP_SECS=0 hh_tick c1 "$hh/c.rows" > /dev/null
out="$(TICK_POOL_MIN_SECS=999999 hh_tick c1 "$hh/c.rows")"
not_contains '(10944 C7) a scan that dies leaves no older candidate beside the new rows' "$out" 'close-cand'
contains '(10944 C7) control: the rows were still published' "$out" ' pool=3/'
hh_same '(10944 C7) control: the killed scan really ran' "$([ -s "$hh/killed" ] && echo ran)" 'ran'
: > "$hh/p250.rows"
for hh_n in $(seq 1 200); do printf 'LOCAL\t%s-%s\tMedium\tv1\trow\tfiles=r%s.sh\n' "$KP" "$((8000 + hh_n))" "$hh_n" >> "$hh/p250.rows"; done
for hh_n in $(seq 201 250); do printf 'LOCAL\t%s-%s\tMedium\tv1\trow\tfiles=?\n' "$KP" "$((8000 + hh_n))" >> "$hh/p250.rows"; done
out="$(TICK_STATE_DIR="$hh/state-p250" bash "$hh_kit/tick.sh" --pool-dispositions < "$hh/p250.rows" 2>/dev/null)"
hh_same '(11834 P2) a snapshot of 250 listed rows, 50 with an unknown scope, is 250 dispatchable keys' "$(printf '%s\n' "$out" | grep -c '^# pool-dispatchable ')" '250'
not_contains '(11834 P2) and none of it is a no-scope key' "$out" 'no-scope'
not_contains '(11834 P2) and none of it is a held-hi key' "$out" 'held-hi'
GIT_CONFIG_GLOBAL=/dev/null git -C "$hh/repo" -c user.name=t -c user.email=t@e.x commit -q --allow-empty -m "$(printf 'feat: y\n\n## Ticket coverage\n- APP2-10 the thing: done\n')"
git -C "$hh/repo" update-ref refs/remotes/origin/main HEAD
printf '# disposition APP2-11 blocker APP2-10 (To Do)\n' > "$hh/c9.rows"
hh_tick c9 "$hh/c9.rows" > /dev/null
out="$(TICK_POOL_MIN_SECS=999999 hh_tick c9 "$hh/c9.rows")"
contains '(10944 C9) a blocker of a project key holding a digit is listed with its dependant' "$out" '# close-candidate APP2-10 blocks APP2-11 done-in '
GIT_CONFIG_GLOBAL=/dev/null git -C "$hh/repo" -c user.name=t -c user.email=t@e.x commit -q --allow-empty -m "$(printf 'feat: z\n\n## Ticket coverage\n- MY_APP-102 the thing: done\n- MY_APP-902 the other: done\n- APP2-902 the third: done\n- APP-902 a different project: done\n')"
git -C "$hh/repo" update-ref refs/remotes/origin/main HEAD
printf '# disposition MY_APP-104 blocker MY_APP-102 (To Do)\n# disposition %s-110 blocker MY_APP-902 (To Do)\n# disposition APP2-12 blocker APP2-902 (To Do)\n' "$KP" > "$hh/c10.rows"
hh_tick c10 "$hh/c10.rows" > /dev/null
out="$(TICK_POOL_MIN_SECS=999999 hh_tick c10 "$hh/c10.rows")"
contains '(10306) an underscore blocker is listed with its underscore dependant' "$out" '# close-candidate MY_APP-102 blocks MY_APP-104 done-in '
contains '(10306) an underscore blocker of another project records its whole key' "$out" "# close-candidate MY_APP-902 blocks $KP-110 done-in "
contains '(10306) a digit blocker is listed beside them' "$out" '# close-candidate APP2-902 blocks APP2-12 done-in '
not_contains '(10306) an underscore blocker is never cut down to its tail' "$out" '# close-candidate APP-902'

if [ "$fails" -eq 0 ]; then
    printf '%s\n' 'PASS - test-tick-pool-close.sh'
    exit 0
fi
printf 'FAIL - test-tick-pool-close.sh (%s failure(s))\n' "$fails"
exit 1
