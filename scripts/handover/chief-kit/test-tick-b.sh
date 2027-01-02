#!/usr/bin/env bash
# test-tick-b.sh — the second half of test-tick.sh: the batched chief tick rows from the UNVERIFIED lock state on.
# PLATFORM GUARD: Linux-only (pgrep, atq, and claudex/konsole); Bash 3.2 suite.
# selector: names chokepoint-seam-guard.sh claude-sessions.sh orphan-loops.sh
# shellcheck disable=SC2015  # `[ cond ] && pass || fail`: pass() cannot fail, so A && B || C is if-then-else here
# shellcheck disable=SC2153  # REPO is exported by the sourced tick-test-fixture.sh
# shellcheck disable=SC2059
set -uo pipefail
KP=HIMMEL
kp=$(printf '%s' "$KP" | tr '[:upper:]' '[:lower:]')
tick_part=a
if [ "${1:-}" = --part ]; then
    case "${2:-}" in
        a|b|c) tick_part="$2" ;;
        *) echo "test-tick-b.sh: --part takes a, b or c" >&2; exit 2 ;;
    esac
    shift 2
fi
_part() { [ "$tick_part" = "$1" ]; }


HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../../lib/portable-time.sh
. "$HERE/../../lib/portable-time.sh" || exit 1
# shellcheck source=../../lib/canon-path.sh
. "$HERE/../../lib/canon-path.sh" || exit 1
if ! { [ -r "$HERE/tick-test-fixture.sh" ] && . "$HERE/tick-test-fixture.sh"; } 2>/dev/null; then
    printf 'FAIL - %s (tick-test-fixture.sh missing, unreadable or failing to load)\n' "$(basename "$0")"
    exit 1
fi
iso_ago() { date -u -d "-$1 min" +%Y-%m-%dT%H:%M:%SZ; }
b3361="${KP}-3361-N361-board-2026-09-21-RESUME"
printf '%s\n' '# worker' '- 12:00 LIVE — working' > "$W/handover/$b3361.md"
mkcmdline 361 claude --model claude-sonnet-5 --autocompact 200000 -n $KP-3361-N361-board work
mk_pgrep_x "$W/bin-3361" 361
same() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (got '$2', want '$3')"; fi; }

if _part a; then
u3290="${KP}-3380-N380-unverified-2026-09-22-RESUME"
printf '%s\n' '# worker' '- 12:00 LIVE — working' '- 12:30 WRAPPED — released' > "$W/handover/$u3290.md"
contains 'an unattributable lock reads UNVERIFIED, not FREE/WRAPPED/UNKNOWN' "$(bash "$SUT" --workers "$W/handover/$u3290.md" 2>/dev/null)" 'workers=N380:UNVERIFIED '

d5541="${KP}-5541-N390-stale-dead-2026-10-01-RESUME"
printf '%s\n' '# worker' '- 12:00 LIVE — working' > "$W/handover/$d5541.md"
out5541="$(bash "$SUT" --workers "$W/handover/$d5541.md" 2>/dev/null)"
contains 'a past-TTL dead-owner lock reads STALE-DEAD' "$out5541" 'workers=N390:STALE-DEAD '
not_contains 'a STALE-DEAD lock is not folded into STALE' "$out5541" 'workers=N390:STALE '

board3361="$W/handover/chief.board.json"
rm -f "$board3361"
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
write_console3361() {
    printf '%s\n' '# chief' '' '## Live state' '' \
        'workers: `N361:J-N361-0a1b2c9d:cachyos-x8664-pid361:361`' 'queue: N361 (3361)' "last GO: $1" 'acked: none' ${3:+"$3"} '' \
        '## Results (newest at the bottom)' '- 12:00 DISPATCH N361' ${2:+"$2"} \
        > "$W/handover/chief.md"
}
t3361() { PATH="$W/bin-3361:$PATH" bash "$SUT" --workers "$W/handover/$b3361.md" "$@"; }
out="$(bash "$SUT")"
write_console3361 none
contains 'a chief with no board file reads board=MISSING' "$(t3361)" ' board=MISSING'
contains 'no chief doc reads board=skip' "$out" ' board=skip'
contains '--verbose labels the board' "$(t3361 --verbose)" 'board: MISSING'
fp3361="$(t3361 --emit-fp | sed -n '2p')"
case "$fp3361" in
    board-fp=[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) pass '--emit-fp prints the fingerprint on line 2' ;;
    *) fail "--emit-fp line 2 is not board-fp=<16 hex> ('$fp3361')" ;;
esac
printf '%s\n' '{' ' "freshness": {' '  "board_fp": "0000000000000000"' ' }' '}' > "$board3361"
touch -d '3 hours ago' "$board3361"  # gnu-ok: chief kit is Linux-only
contains 'a board with another fingerprint reads board=STALE:<age>' "$(t3361)" ' board=STALE:3h'
touch -d '12 minutes ago' "$board3361"  # gnu-ok: chief kit is Linux-only
contains 'a young stale board ages in minutes' "$(t3361)" ' board=STALE:12m'
if command -v node >/dev/null 2>&1; then
    rm -f "$board3361" "$W/handover/chief.board.lock"
    lock3361="$W/handover/chief.board.lock"
    t3361 >/dev/null
    contains 'a plain tick (no TICK_BOARD_RENDER) takes no render lock' "$([ -e "$lock3361" ] && echo present || echo absent)" 'absent'
    sleep 1
    contains 'a plain tick (no TICK_BOARD_RENDER) renders no board' "$([ -e "$board3361" ] && echo present || echo absent)" 'absent'
    BOARD_TICK="$SUT" TICK_BOARD_RENDER=1 t3361 --emit-fp >/dev/null
    BOARD_TICK="$SUT" TICK_BOARD_RENDER=1 TICK_FAST=1 t3361 >/dev/null
    contains '--emit-fp and TICK_FAST ticks take no render lock (the recursion guards)' "$([ -e "$lock3361" ] && echo present || echo absent)" 'absent'
    sleep 1
    contains '--emit-fp and TICK_FAST ticks render no board (the recursion guards)' "$([ -e "$board3361" ] && echo present || echo absent)" 'absent'
    BOARD_TICK="$SUT" TICK_BOARD_RENDER=1 t3361 >/dev/null
    for _ in $(seq 1 100); do [ -f "$board3361" ] && break; sleep 0.2; done
    contains 'a tick with TICK_BOARD_RENDER=1 produces the board json with no chief call' "$([ -f "$board3361" ] && echo present || echo absent)" 'present'
    contains 'and the next tick reads board=ok' "$(t3361)" ' board=ok'
    sleep 1
    m3361="$(stat -c %Y "$board3361")"  # gnu-ok: chief kit is Linux-only
    l3361="$(stat -c %Y "$lock3361")"  # gnu-ok: chief kit is Linux-only
    # shellcheck disable=SC2016  # backtick span, literal fixture text
    write_console3361 '`1023:abc`'
    BOARD_TICK="$SUT" TICK_BOARD_RENDER=1 t3361 >/dev/null
    contains 'a second render inside the throttle window does not touch the render lock' "$(stat -c %Y "$lock3361")" "$l3361"  # gnu-ok: chief kit is Linux-only
    sleep 2
    contains 'a second render inside the throttle window leaves the board json alone' "$(stat -c %Y "$board3361")" "$m3361"  # gnu-ok: chief kit is Linux-only
    contains 'and the board stays STALE until the next window' "$(t3361)" ' board=STALE:'
    write_console3361 none
    rm -f "$board3361"
    bpath3361="$(PATH="$W/bin-3361:$PATH" BOARD_TICK="$SUT" node "$HERE/board.mjs" --doc "$W/handover/chief.md" --workers "$W/handover/$b3361.md" --repo "$REPO" 2>"$W/board3361.err")"
    if [ "$bpath3361" = "$board3361" ] && [ -f "$board3361" ]; then
        pass 'board.mjs writes the board JSON next to the chief doc'
    else
        fail "board.mjs did not write the board ($bpath3361 $(cat "$W/board3361.err"))"
    fi
    contains 'board.mjs reports only the time of each part beside the path' "<$(sed -E 's/=[0-9]+ms/=/g' "$W/board3361.err")>" '<board: tick parts setup= workers= prs= pool= checks= usage= fleet= rest= output= observe=>'
    contains 'a board rendered from the current state reads board=ok' "$(t3361)" ' board=ok'
    if compgen -G "$W/handover/*.html" >/dev/null; then fail 'board.mjs left an html page in the bucket'; fi
    contains 'a board with no static page on disk still reads board=ok' "$(t3361)" ' board=ok'
    write_console3361 none '- 12:05 RULING nothing about state'
    contains 'a Results bullet does not stale the board' "$(t3361)" ' board=ok'
    # shellcheck disable=SC2016  # backtick span, literal fixture text
    write_console3361 '`1023:abc`'
    contains 'a new last GO stales the board' "$(t3361)" ' board=STALE:'
    write_console3361 none '' 'epics: '"$KP"'-3332=5'
    contains 'a new epics: line stales the board' "$(t3361)" ' board=STALE:'
    write_console3361 none '' 'decisions: widen the fleet cap?'
    contains 'a new decisions: line stales the board' "$(t3361)" ' board=STALE:'
    write_console3361 none
    printf '%s\n' '- 12:30 READY 1023 abc GREEN' >> "$W/handover/$b3361.md"
    contains 'a worker phase change stales the board' "$(t3361)" ' board=STALE:'
    # shellcheck disable=SC2016  # backtick worker spans, literal fixture text
    printf '%s\n' '# chief' '' '## Live state' '' \
        'workers: `N1:J-N1-0a1b2c9d:cachyos-x8664-pid1001:1001` a note `procs:2` `N2b:J-N2b-0a1b2c9d:cachyos-x8664-pid1002:1002`' \
        '  `N3_x.y-z:J-N3-0a1b2c9d:cachyos-x8664-pid1003:1003` `N4:J-N4-0a1b2c9d:cachyos-x8664-pid1004` `N5::J-N5-0a1b2c9d:1005`' \
        '> quoted `N8:J-N8-0a1b2c9d:cachyos-x8664-pid1008:1008` after a > terminator' \
        'workers: `N7:J-N7-0a1b2c9d:cachyos-x8664-pid1007:1007`' \
        '- detail `N6:J-N6-0a1b2c9d:cachyos-x8664-pid1006:1006` under the block' \
        'queue: none' 'last GO: none' 'acked: none' '' '## Results' '- 12:00 DISPATCH' \
        > "$W/handover/chief.md"
    tickset3366="$(PATH="$W/bin-3361:$PATH" bash "$SUT" --doc "$W/handover/chief.md" | sed -n 's/.* workerset=STALE:unarmed=\([^ ;]*\).*/\1/p' | tr '+' '\n' | sort)"
    PATH="$W/bin-3361:$PATH" BOARD_TICK="$SUT" node "$HERE/board.mjs" --doc "$W/handover/chief.md" --repo "$REPO" >/dev/null 2>&1
    boardset3366="$(grep -o '"worker": "[^"]*"' "$W/handover/chief.board.json" | sed 's/^"worker": "//; s/"$//' | sort -u)"
    contains 'the tick reads a label with _ . - as a worker' "$tickset3366" 'N3_x.y-z'
    if [ -n "$tickset3366" ] && [ "$tickset3366" = "$boardset3366" ]; then
        pass 'tick.sh and board.mjs read one Live-state block as the same worker set'
    else
        fail "tick.sh and board.mjs read different worker sets (tick: $(printf '%s' "$tickset3366" | tr '\n' ' ') board: $(printf '%s' "$boardset3366" | tr '\n' ' '))"
    fi
else
    printf 'SKIP - board round-trip (node not installed)\n'
fi

w3747a="${KP}-3747-N640-closable-2026-09-27-RESUME"
printf '%s\n' '# worker' '- 12:00 LIVE — working' '- 12:30 WRAPPED — released' > "$W/handover/$w3747a.md"
mkcmdline 140 claude --model claude-sonnet-5 --autocompact 200000 -n $KP-3747-N640-closable-2026-09-27 work
mk_pgrep_x "$W/bin-3747a" 140
o3747a="$(PATH="$W/bin-3747a:$PATH" bash "$SUT" --workers "$W/handover/$w3747a.md")"
contains 'a WRAPPED worker whose session process is still alive reads CLOSABLE' "$o3747a" 'workers=N640:CLOSABLE'

w3747b="${KP}-3747-N641-gone-2026-09-27-RESUME"
printf '%s\n' '# worker' '- 12:00 LIVE — working' '- 12:30 WRAPPED — released' > "$W/handover/$w3747b.md"
mk_pgrep_x "$W/bin-3747b"
o3747b="$(PATH="$W/bin-3747b:$PATH" bash "$SUT" --workers "$W/handover/$w3747b.md")"
contains 'a WRAPPED worker whose session process is gone stays WRAPPED, not CLOSABLE' "$o3747b" 'workers=N641:WRAPPED'

w3747c="${KP}-3747-N642-unproven-2026-09-27-RESUME"
printf '%s\n' '# worker' '- 12:00 LIVE — working' '- 12:30 WRAPPED — released' > "$W/handover/$w3747c.md"
mkcmdline 141 claude --model claude-sonnet-5 --autocompact 200000 -n $KP-3747-N642-unproven-2026-09-27 work
mkdir -p "$W/bin-3747c"
cat > "$W/bin-3747c/pgrep" <<'STUB'
#!/usr/bin/env bash
exit 2
STUB
chmod +x "$W/bin-3747c/pgrep"
o3747c="$(PATH="$W/bin-3747c:$PATH" bash "$SUT" --workers "$W/handover/$w3747c.md")"
contains 'a fatal census must not promote a live-looking worker to CLOSABLE' "$o3747c" 'workers=N642:WRAPPED'

w5923a="${KP}-5923-N650-relaunch-2026-10-16-RESUME"
printf '%s\n' '# worker' '- 12:00 LIVE — working' '- 12:30 WRAPPED — released' > "$W/handover/$w5923a.md"
mkcmdline 142 claude --model claude-sonnet-5 --autocompact 200000 -n $KP-5923-N650-relaunch-2026-10-16-r1 work
mk_pgrep_x "$W/bin-5923a" 142
portable_touch_ago 20 "$W/handover/$w5923a.md"
o5923a="$(PATH="$W/bin-5923a:$PATH" bash "$SUT" --workers "$W/handover/$w5923a.md")"
contains 'a WRAPPED worker running as <name>-r1 reads CLOSABLE' "$o5923a" 'workers=N650:CLOSABLE'
contains 'an old CLOSABLE worker is counted in closable=1' "$o5923a" ' closable=1'
touch "$W/handover/$w5923a.md"
o5923b="$(PATH="$W/bin-5923a:$PATH" bash "$SUT" --workers "$W/handover/$w5923a.md")"
contains 'a freshly WRAPPED CLOSABLE worker is still CLOSABLE' "$o5923b" 'workers=N650:CLOSABLE'
case "$o5923b" in *' closable='*) fail 'a fresh CLOSABLE worker must not be counted in closable=' ;; *) pass 'a fresh CLOSABLE worker is not counted in closable=' ;; esac
o5923c="$(PATH="$W/bin-3747b:$PATH" bash "$SUT" --workers "$W/handover/$w3747b.md")"
case "$o5923c" in *' closable='*) fail 'no CLOSABLE leg: closable= must be absent' ;; *) pass 'no CLOSABLE leg: closable= is absent' ;; esac

w8949a="${KP}-8949-N660-handoff-2026-11-04"
s8949="$W/handover/${KP}-8949-N660b-handoff-2026-11-04-RESUME.md"
printf '%s\n' '# successor' '' '## Results' '' '- 13:05 LIVE — resumed' > "$s8949"
printf '%s\n' '# worker' '' '## Results' '' '- 12:00 LIVE — working' "- 13:00 BLOCKED — context 80 %, RESUME written: $s8949" > "$W/handover/$w8949a.md"
mkcmdline 143 claude --model claude-sonnet-5 --autocompact 200000 -n $KP-8949-N660-handoff-2026-11-04 work
mk_pgrep_x "$W/bin-8949" 143
portable_touch_ago 20 "$W/handover/$w8949a.md"
o8949a="$(PATH="$W/bin-8949:$PATH" bash "$SUT" --workers "$W/handover/$w8949a.md")"
contains 'a BLOCKED hand-off naming its successor with its lock free reads CLOSABLE' "$o8949a" 'workers=N660:CLOSABLE'
contains 'a BLOCKED hand-off naming its successor with its lock free is counted in closable=1' "$o8949a" ' closable=1'
w8949b="${KP}-8949-N661-odd-name-2026-11-04"
s8949b="$W/handover/${KP}-8949-N661b-odd-name-2026-11-04-RESUME.md"
printf '%s\n' '# successor' '' '## Results' '' '- 13:05 LIVE — resumed' > "$s8949b"
printf '%s\n' '# worker' '' '## Results' '' '- 12:00 LIVE — working' "- 13:00 BLOCKED — context 80 %, RESUME written: $s8949b" > "$W/handover/$w8949b.md"
mkcmdline 144 claude --model claude-sonnet-5 --autocompact 200000 -n $KP-8949-N661-odd-name-2026-11-04 work
mk_pgrep_x "$W/bin-8949b" 144
portable_touch_ago 20 "$W/handover/$w8949b.md"
o8949b="$(PATH="$W/bin-8949b:$PATH" bash "$SUT" --workers "$W/handover/$w8949b.md")"
case "$o8949b" in *'N661:CLOSABLE'*|*' closable='*) fail 'a BLOCKED hand-off with its lock held must not be closable' ;; *) pass 'a BLOCKED hand-off with its lock held is not closable (closable=0)' ;; esac
printf '%s\n' '- 13:30 LIVE — working again' '- 14:00 BLOCKED — waiting on CI' >> "$W/handover/$w8949a.md"
portable_touch_ago 20 "$W/handover/$w8949a.md"
o8949c="$(PATH="$W/bin-8949:$PATH" bash "$SUT" --workers "$W/handover/$w8949a.md")"
case "$o8949c" in *'N660:CLOSABLE'*|*' closable='*) fail 'a later ordinary BLOCKED after the hand-off must not be closable' ;; *) pass 'a later ordinary BLOCKED after the hand-off is not closable (closable=0)' ;; esac

mkdenial() {
    ts="$(date -u -d "-${2} minutes" +%Y-%m-%dT%H:%M:%SZ)"
    printf '{"ts":"%s","session_title":"%s","input_head":"%s"}\n' "$ts" "$3" "$4" >> "$1"
}

d3724a="$W/denials-3724a.jsonl"
: > "$d3724a"
mkdenial "$d3724a" 5 worker-a 'git push origin main'
o3724a="$(HIMMEL_CLASSIFIER_DENIALS_LOG="$d3724a" bash "$SUT" 2>/dev/null)"
contains 'a denied ship-step command reads SHIP-STEP' "$o3724a" 'denials=worker-a:1:SHIP-STEP'

d3724b="$W/denials-3724b.jsonl"
: > "$d3724b"
mkdenial "$d3724b" 5 worker-a 'ls -la'
mkdenial "$d3724b" 3 worker-a 'cat foo'
o3724b="$(HIMMEL_CLASSIFIER_DENIALS_LOG="$d3724b" bash "$SUT" 2>/dev/null)"
contains '2 non-ship denials in the window read REPEAT' "$o3724b" 'denials=worker-a:2:REPEAT'

d3724c="$W/denials-3724c.jsonl"
: > "$d3724c"
mkdenial "$d3724c" 5 worker-a 'ls -la'
mkdenial "$d3724c" 4 worker-a 'cat foo'
mkdenial "$d3724c" 3 worker-a 'pwd'
o3724c="$(HIMMEL_CLASSIFIER_DENIALS_LOG="$d3724c" bash "$SUT" 2>/dev/null)"
contains '3+ non-ship denials in the window read PAUSE-RISK' "$o3724c" 'denials=worker-a:3:PAUSE-RISK'

d3724d="$W/denials-3724d.jsonl"
: > "$d3724d"
i=0
while [ "$i" -lt 17 ]; do
    mkdenial "$d3724d" 90 worker-a 'ls -la'
    i=$((i + 1))
done
mkdenial "$d3724d" 5 worker-a 'pwd'
o3724d="$(HIMMEL_CLASSIFIER_DENIALS_LOG="$d3724d" bash "$SUT" 2>/dev/null)"
contains 'an all-time total approaching 20 reads PAUSE-RISK even with 1 in-window' "$o3724d" 'denials=worker-a:1:PAUSE-RISK'

d3724e="$W/denials-3724e.jsonl"
: > "$d3724e"
mkdenial "$d3724e" 90 worker-a 'ls -la'
o3724e="$(HIMMEL_CLASSIFIER_DENIALS_LOG="$d3724e" bash "$SUT" 2>/dev/null)"
contains 'a denial older than the window is excluded, reading none' "$o3724e" 'denials=none'

d3724f="$W/denials-3724f.jsonl"
: > "$d3724f"
o3724f="$(HIMMEL_CLASSIFIER_DENIALS_LOG="$d3724f" bash "$SUT" 2>/dev/null)"
contains 'an empty log reads none' "$o3724f" 'denials=none'

o3724g="$(HIMMEL_CLASSIFIER_DENIALS_LOG="$W/denials-3724-missing.jsonl" bash "$SUT" 2>/dev/null)"
contains 'a missing log reads none, not skip: no log means no denials' "$o3724g" 'denials=none'

mksess() {
    ts="$(date -u -d "-${2} minutes" +%Y-%m-%dT%H:%M:%SZ)"
    printf '{"ts":"%s","session_title":"%s","session_id":"%s","cwd":"%s","input_head":"%s"}\n' "$ts" "$3" "$4" "$5" "$6" >> "$1"
}
d3724s="$W/denials-3724s.jsonl"
: > "$d3724s"
mksess "$d3724s" 6 repo aaaaaaaa11111111 /home/u/repo 'ls'
mksess "$d3724s" 5 repo aaaaaaaa11111111 /home/u/repo 'cat x'
mksess "$d3724s" 4 repo bbbbbbbb22222222 /home/u/repo 'pwd'
o3724s="$(HIMMEL_CLASSIFIER_DENIALS_LOG="$d3724s" bash "$SUT" 2>/dev/null)"
contains 'two sessions in one non-worktree cwd get separate labels' "$o3724s" 'denials=repo#aaaaaaaa:2:REPEAT,repo#bbbbbbbb:1'
not_contains 'and the second session does not inherit the first one count' "$o3724s" 'PAUSE-RISK'
d3724w="$W/denials-3724w.jsonl"
: > "$d3724w"
mksess "$d3724w" 5 feat+foo cccccccc33333333 /r/.claude/worktrees/feat+foo 'ls'
o3724w="$(HIMMEL_CLASSIFIER_DENIALS_LOG="$d3724w" bash "$SUT" 2>/dev/null)"
contains 'a worktree row keeps the bare slug as its label' "$o3724w" 'denials=feat+foo:1 '

d3724x="$W/denials-3724x.jsonl"
: > "$d3724x"
mksess "$d3724x.1" 6 repo dddddddd44444444 /home/u/repo 'ls'
mksess "$d3724x" 4 repo dddddddd44444444 /home/u/repo 'cat x'
o3724x="$(HIMMEL_CLASSIFIER_DENIALS_LOG="$d3724x" bash "$SUT" 2>/dev/null)"
contains 'a denial rotated into <log>.1 still counts inside the window' "$o3724x" 'denials=repo#dddddddd:2:REPEAT'

d3724r="$W/denials-3724r.jsonl"
: > "$d3724r"
ts="$(date -u -d '-3 minutes' +%Y-%m-%dT%H:%M:%SZ)"
printf '{"ts":"%s","session_title":"worker-r","input_head":"UNIQUE-HEAD-7f3a git push","reason_tag":"[UNIQUE-TAG-9c1e]"}\n' "$ts" >> "$d3724r"
o3724r="$(HIMMEL_CLASSIFIER_DENIALS_LOG="$d3724r" bash "$SUT" 2>/dev/null)"
contains 'a ship-step row still classifies SHIP-STEP' "$o3724r" 'denials=worker-r:1:SHIP-STEP'
not_contains 'the tick line never echoes input_head' "$o3724r" 'UNIQUE-HEAD-7f3a'
not_contains 'the tick line never echoes reason_tag' "$o3724r" 'UNIQUE-TAG-9c1e'

d3724h="$W/denials-3724h.jsonl"
: > "$d3724h"
mkdenial "$d3724h" 5 worker-a 'git push origin main'
printf '%s\n' '5' '[1]' >> "$d3724h"
o3724h="$(HIMMEL_CLASSIFIER_DENIALS_LOG="$d3724h" bash "$SUT" 2>/dev/null)"
contains 'scalar and array lines in the log keep denials= populated' "$o3724h" 'denials=worker-a:1:SHIP-STEP'

d3724i="$W/denials-3724i.jsonl"
: > "$d3724i"
mkdenial "$d3724i" 5 worker-a 'git push origin main'
printf '%s\n' '{"ts":"2099-01-01T00:00:00Z","session_title":"worker-b","input_head":5}' >> "$d3724i"
o3724i="$(HIMMEL_CLASSIFIER_DENIALS_LOG="$d3724i" bash "$SUT" 2>/dev/null)"
contains 'a non-string input_head row is skipped, denials= stays populated' "$o3724i" 'denials=worker-a:1:SHIP-STEP'

mkreason() {
    ts="$(date -u -d "-${2} minutes" +%Y-%m-%dT%H:%M:%SZ)"
    printf '{"ts":"%s","session_title":"%s","input_head":"%s","reason_tag":"%s"}\n' "$ts" "$3" "$4" "$5" >> "$1"
}
d11765a="$W/denials-11765a.jsonl"
: > "$d11765a"
mkreason "$d11765a" 5 worker-u 'cat a' 'Classifier unavailable: overloaded'
mkreason "$d11765a" 4 worker-u 'sed -n 1p b' 'Classifier unavailable: overloaded'
mkreason "$d11765a" 3 worker-u 'git push origin main' 'Classifier unavailable'
o11765a="$(HIMMEL_CLASSIFIER_DENIALS_LOG="$d11765a" bash "$SUT" 2>/dev/null)"
contains '(11765) three unavailable denials, a ship step among them, read none' "$o11765a" 'denials=none'
contains '(11765) ... and name the leg on denial-unavail=, with the epoch the read tail reaches back to' "$o11765a" " denial-unavail=worker-u@$(date -u -d "$(head -n 1 "$d11765a" | jq -r .ts)" +%s) "
not_contains '(11765) ... with no reason text on the line' "$o11765a" 'overloaded'
d11765o="$W/denials-11765o.jsonl"
: > "$d11765o"
mkreason "$d11765o" 10 worker-o 'cat a' 'Classifier unavailable'
mkreason "$d11765o" 50 worker-o 'cat b' 'Classifier unavailable'
o11765o="$(HIMMEL_CLASSIFIER_DENIALS_LOG="$d11765o" bash "$SUT" 2>/dev/null)"
contains '(11765) the reach is the first row the tail read, not an older row appended late' "$o11765o" " denial-unavail=worker-o@$(date -u -d "$(head -n 1 "$d11765o" | jq -r .ts)" +%s) "
d11765b="$W/denials-11765b.jsonl"
: > "$d11765b"
mkreason "$d11765b" 6 worker-m 'cat a' 'Classifier unavailable'
mkreason "$d11765b" 5 worker-m 'cat b' 'Classifier unavailable'
mkreason "$d11765b" 4 worker-m 'rm -rf x' '[Destructive or Unwanted Actions]'
mkreason "$d11765b" 3 worker-m 'git push origin main' '[Undermining Oversight]'
o11765b="$(HIMMEL_CLASSIFIER_DENIALS_LOG="$d11765b" bash "$SUT" 2>/dev/null)"
contains '(11765) a real ship-step denial beside unavailable ones still reads SHIP-STEP, counting only the real rows' "$o11765b" 'denials=worker-m:2:SHIP-STEP'
not_contains '(11765) ... and a leg with a real denial is not on denial-unavail=' "$o11765b" 'denial-unavail='
d11765c="$W/denials-11765c.jsonl"
: > "$d11765c"
i=0
while [ "$i" -lt 17 ]; do
    mkreason "$d11765c" 90 worker-t 'ls -la' 'Classifier unavailable'
    i=$((i + 1))
done
mkreason "$d11765c" 5 worker-t 'pwd' '[Undermining Oversight]'
o11765c="$(HIMMEL_CLASSIFIER_DENIALS_LOG="$d11765c" bash "$SUT" 2>/dev/null)"
contains '(11765) 17 old unavailable rows do not lift one real denial to PAUSE-RISK' "$o11765c" 'denials=worker-t:1 '

mkdir -p "$W/repo/scripts/ci"
cat > "$W/repo/scripts/ci/queue-latency.sh" <<'STUB'
#!/usr/bin/env bash
printf 'x\n' >> "${STUB_CIQ_CALLS:-/dev/null}"
[ -z "${STUB_CIQ_SLEEP:-}" ] || sleep "$STUB_CIQ_SLEEP"
printf '%s\n' "$STUB_CIQ_OUT"
STUB
chmod +x "$W/repo/scripts/ci/queue-latency.sh"
ciq_full='ci-queue: jobs_in_progress=20/20 macos=3/5 queued=4 oldest_wait=62m'
ciq_idle='ci-queue: jobs_in_progress=0/20 macos=0/5 queued=0 oldest_wait=0m'
ciq_calls="$W/ciq-calls.txt"
ciq_tick() { STUB_CIQ_OUT="$1" STUB_CIQ_CALLS="$ciq_calls" bash "$SUT" 2>/dev/null; }

rm -rf "$W/state"; : > "$ciq_calls"
o3840a="$(ciq_tick "$ciq_idle")"
contains 'an idle queue prints the compact ciq= field' "$o3840a" 'ciq=0/20,mac=0/5,q=0,wait=0m'
not_contains 'an idle queue is not flagged SATURATED' "$o3840a" 'SATURATED'
calls="$(wc -l < "$ciq_calls" | tr -d '[:space:]')"
if [ "$calls" = 1 ]; then pass 'one tick runs the probe exactly once'; else fail "probe calls per tick = $calls, want 1"; fi

rm -rf "$W/state"
o3840b="$(ciq_tick "$ciq_full")"
contains 'one full tick prints the field' "$o3840b" 'ciq=20/20,mac=3/5,q=4,wait=62m'
not_contains 'one full tick is not yet SATURATED' "$o3840b" 'SATURATED'
o3840c="$(ciq_tick "$ciq_full")"
contains 'two consecutive full ticks read SATURATED' "$o3840c" 'ciq=20/20,mac=3/5,q=4,wait=62m,SATURATED'
ciq_tick "$ciq_idle" >/dev/null
o3840e="$(ciq_tick "$ciq_full")"
not_contains 'a non-full tick between two full ones resets the streak' "$o3840e" 'SATURATED'

rm -rf "$W/state"
ciq_tick "$ciq_full" >/dev/null
o3840f="$(ciq_tick 'ci-queue: unknown')"
contains 'a failed probe prints ciq=unknown' "$o3840f" 'ciq=unknown'
o3840g="$(ciq_tick "$ciq_full")"
contains 'unknown does not clear the saturation state' "$o3840g" 'SATURATED'
rm -rf "$W/state"
ciq_tick "$ciq_full" >/dev/null
ciq_tick "$ciq_idle" >/dev/null
ciq_tick 'ci-queue: unknown' >/dev/null
o3840h="$(ciq_tick "$ciq_full")"
not_contains 'unknown does not set the saturation state' "$o3840h" 'SATURATED'

o3840k="$(ciq_tick 'ci-queue: jobs_in_progress=/20 macos=0/5 queued=0 oldest_wait=0m')"
contains 'an empty numeric field reads ciq=unknown' "$o3840k" 'ciq=unknown'

if [ -n "$_TIMEOUT_BIN" ]; then
    rm -rf "$W/state"
    ciq_tick "$ciq_full" >/dev/null
    t0="$(date +%s)"
    o3840i="$(STUB_CIQ_SLEEP=30 TICK_CIQ_TIMEOUT=1 STUB_CIQ_OUT="$ciq_full" bash "$SUT" 2>/dev/null)"
    t1="$(date +%s)"
    contains 'a hung probe reads ciq=unknown' "$o3840i" 'ciq=unknown'
    if [ $((t1 - t0)) -lt 15 ]; then pass 'a hung probe is cut off inside the bound'; else fail "hung probe took $((t1 - t0))s"; fi
    o3840j="$(ciq_tick "$ciq_full")"
    contains 'a timed-out probe leaves the saturation state untouched' "$o3840j" 'SATURATED'
else
    skip 'probe timeout rows: no timeout binary'
fi
fi

if _part b; then
if command -v python3 >/dev/null 2>&1; then
    t3933_dir="$W/tracker3933"
    t3933_plan="$t3933_dir/plan"
    t3933_mir="$t3933_dir/mirror"
    t3933_out="$W/handover/roadmap-tracker.html"
    mkdir -p "$t3933_plan/stage1" "$t3933_plan/stage3" "$t3933_mir"
    printf '%s\n' '{"main_sha_at_build":"abcdef123456"}' > "$t3933_plan/stage3/meta.json"
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' version load_bugs load_enhancements load_features load_misc load_audit load_total est_legs \
        v1.0.1 0.1 0 0 0 0 0.1 1 > "$t3933_plan/stage3/versions.tsv"
    printf '%s\t%s\t%s\t%s\n' key version layer effort_mid $KP-1 v1.0.1 bugs 1 > "$t3933_plan/stage3/placement.tsv"
    printf '%s\t%s\t%s\n' key close_flag close_evidence > "$t3933_plan/stage3/closures.tsv"
    printf '%s\t%s\n' key reason > "$t3933_plan/stage3/unplaced.tsv"
    printf '%s\t%s\n' key theme $KP-1 tooling > "$t3933_plan/stage1/C01.tsv"
    write_mirror3933() {
        printf '%s\n' '---' 'key: "'"$KP"'-1"' "updated: \"$1\"" "statusCategory: \"$2\"" 'fixVersions: ["v1.0.1"]' 'type: "Bug"' '---' '# '"$KP"'-1: a planned bug' \
            > "$t3933_mir/${KP}-1.md"
    }
    # shellcheck disable=SC2016  # backtick worker span, literal fixture text
    write_console3933() {
        printf '%s\n' '# chief' '' '## Live state' '' \
            'workers: `N361:J-N361-0a1b2c9d:cachyos-x8664-pid361:361`' 'queue: N361 (3361)' 'last GO: none' 'acked: none' \
            ${1:+"tracker: $1"} "tracker-plan: $t3933_plan" '' \
            '## Results (newest at the bottom)' '- 12:00 DISPATCH N361' > "$W/handover/chief.md"
    }
    t3933() { PATH="$W/bin-3361:$PATH" TICK_TRACKER_MIRROR_DIR="$t3933_mir" TRACKER_HANDOVERS_DIR="$W/tracker3933/luna/handovers/tester/himmel" bash "$SUT" --workers "$W/handover/$b3361.md" "$@"; }
    t3933_render() { python3 "$HERE/tracker.py" --plan-dir "$t3933_plan" --out "$t3933_out" --luna-map "$W/tracker3933/luna-map.json" --mirror-dir "$t3933_mir" --luna-root "$W/tracker3933/luna" --handovers "$W/tracker3933/luna/handovers/tester/himmel" >/dev/null; }
    rm -f "$t3933_out" "$t3933_out.fp"
    write_mirror3933 2026-09-30T10:00:00.000+0000 'To Do'
    write_console3933
    contains 'a chief with no tracker: line reads tracker=skip' "$(t3933)" ' tracker=skip'
    write_console3933 none
    contains 'tracker: none reads tracker=skip' "$(t3933)" ' tracker=skip'
    write_console3933 'https://claude.ai/artifact/x'
    contains 'a tracker: line with no rendered page reads tracker=MISSING' "$(t3933)" ' tracker=MISSING'
    contains '--verbose labels the tracker' "$(t3933 --verbose)" 'tracker: MISSING'
    t3933_render
    contains 'a freshly rendered tracker reads tracker=ok' "$(t3933)" ' tracker=ok'
    write_mirror3933 2026-09-30T11:30:00.000+0000 Done
    touch -d '3 hours ago' "$t3933_out"  # gnu-ok: chief kit is Linux-only
    contains 'a mirror that moved past the render reads tracker=STALE:<age>' "$(t3933)" ' tracker=STALE:3h'
    t3933_render
    contains 're-rendering after the change reads tracker=ok again' "$(t3933)" ' tracker=ok'
    printf '%s\t%s\t%s\t%s\n' $KP-2 v1.0.1 bugs 1 >> "$t3933_plan/stage3/placement.tsv"
    contains 'a plan file change reads tracker=STALE' "$(t3933)" ' tracker=STALE:'
    sed '$d' "$t3933_plan/stage3/placement.tsv" > "$t3933_plan/stage3/placement.tmp" && mv "$t3933_plan/stage3/placement.tmp" "$t3933_plan/stage3/placement.tsv"
    t3933_render
    touch -d '5 hours ago' "$t3933_out.published" || exit 1  # gnu-ok: chief kit is Linux-only
    touch -d '2 hours ago' "$t3933_out" || exit 1  # gnu-ok: chief kit is Linux-only
    contains 'a page newer than its publish stamp reads tracker=REPUBLISH:<age>' "$(t3933)" ' tracker=REPUBLISH:2h'
    touch "$t3933_out.published" || exit 1
    contains 'a publish stamp newer than the page reads tracker=ok' "$(t3933)" ' tracker=ok'
    touch -d '1 hour' "$t3933_out" || exit 1  # gnu-ok: chief kit is Linux-only
    rm -f "$t3933_out.published"
    contains 'no publish stamp keeps reading tracker=ok' "$(t3933)" ' tracker=ok'
    t7508_state() { printf 'status=ok\nstage=\ngen=3\ndirty=\nsha8=%s\nsdrift=0:0\nver=%s\nts=1\n' "$1" "${2:-}" > "$W/handover/focus-state"; }
    t7508_doc() { write_console3933 'https://claude.ai/artifact/x'; sed -i "/^tracker-plan:/a $1" "$W/handover/chief.md"; }  # gnu-ok: chief kit is Linux-only
    t3933_render || exit 1
    printf '%s\n' stale-all-versions-fp > "$t3933_out.fp"
    printf '%s\n' 0a1b2c3d4e5f6071 > "$t3933_out.vfp"
    t7508_state 0a1b2c3d
    t7508_doc 'focus-version: v1.0.1'
    contains 'a focus-owned doc whose .vfp matches the focus state reads tracker=ok' "$(t3933)" ' tracker=ok'
    t7508_doc 'release: v1.0'
    contains 'a doc with a release: line and no focus-version: line is focus-owned too' "$(t3933)" ' tracker=ok'
    t7508_state 0a1b2c3d v1.0.1
    t7508_doc 'focus-version: v1.0.1'
    contains 'a focus state recording the pinned version reads tracker=ok' "$(t3933)" ' tracker=ok'
    t7508_state 0a1b2c3d v1.0.0
    contains 'a focus-version switched since the last refresh reads tracker=STALE' "$(t3933)" ' tracker=STALE:'
    t7508_doc 'focus-version: auto'
    contains 'focus-version: auto keeps the recorded version out of the compare' "$(t3933)" ' tracker=ok'
    t7508_doc 'release: v1.0'
    contains 'a release-only doc keeps the recorded version out of the compare' "$(t3933)" ' tracker=ok'
    t7508_state 0a1b2c3d
    printf '%s\n' ffffffff00000000 > "$t3933_out.vfp"
    contains 'a focus-owned page whose .vfp differs from the focus state reads tracker=STALE' "$(t3933)" ' tracker=STALE:'
    printf '%s\n' 0a1b2c3d4e5f6071 > "$t3933_out.vfp"
    t7508_doc 'focus-version: none'
    contains 'a doc the focus refresh does not own keeps the .fp comparison' "$(t3933)" ' tracker=STALE:'
    t7508_doc 'focus-version: v1.0.1'
    rm -f "$W/handover/focus-state"
    contains 'no focus state falls back to the .fp comparison' "$(t3933)" ' tracker=STALE:'
    rm -f "$t3933_out.vfp"
else
    skip 'tracker= rows: no python3'
fi

if command -v python3 >/dev/null 2>&1; then
    p4051="$W/pi4051"; p4051_plan="$p4051/plan"; p4051_mir="$p4051/mirror"; p4051_out="$p4051/out"; p4051_calls="$p4051/qmd-calls"
    mkdir -p "$p4051_plan/stage1" "$p4051_plan/stage3" "$p4051_mir"
    printf 'key\ttheme\tepic\tgoals\timpact\timpact_evidence\talignment\tdeps\tdup_of\tclose_flag\tclose_evidence\tnotes\n'"$KP"'-111\tKnowledge substrate\t'"$KP"'-100\tG7\t2\te\t0.5\t\t\tnone\t\tn\n' > "$p4051_plan/stage1/C01.tsv"
    printf 'key\tuser_impact\tissue_plain\n'"$KP"'-111\tinternal\tA plain sentence.\n' > "$p4051_plan/stage1/C01.explain.tsv"
    printf 'key\troi\tconfidence\teffort_mid\trank\tversion\tcommit\tslice_effort\tlayer\treason\n'"$KP"'-111\t1\t1\t1\t1\tv1.0.1\tcommitted\t\tbugs\twhy-one\n' > "$p4051_plan/stage3/placement.tsv"
    printf '{"stage":3}\n' > "$p4051_plan/stage3/meta.json"
    echo one > "$p4051_mir/${KP}-111.md"
    cat > "$p4051/qmd" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$QMD_CALLS"
reg="$QMD_CALLS.registered"
case "$1 ${2:-}" in
    "collection list") [ -f "$reg" ] && echo "roadmap-plan (3 files)"; exit 0 ;;
    "collection add") printf '%s\n' "$3" > "$reg"; exit 0 ;;
    "collection show") [ -f "$reg" ] && echo "Path: $(cat "$reg")"; exit 0 ;;
esac
if [ -n "${QMD_GO:-}" ] && [ "$1" = embed ]; then
    : > "$QMD_CALLS.held"
    for ((i = 0; i < 600; i++)); do [ ! -e "$QMD_GO" ] || break; sleep 0.1; done
    : > "$QMD_CALLS.done"
fi
if [ "${QMD_FAIL:-0}" = 1 ] && [ "$1" = embed ]; then exit 3; fi
exit 0
STUB
    chmod +x "$p4051/qmd"
    # shellcheck disable=SC2016  # backtick worker span, literal fixture text
    write_console4051() {
        printf '%s\n' '# chief' '' '## Live state' '' \
            'workers: `N361:J-N361-0a1b2c9d:cachyos-x8664-pid361:361`' 'queue: N361 (3361)' 'last GO: none' 'acked: none' \
            ${1:+"tracker-plan: $1"} '' \
            '## Results (newest at the bottom)' '- 12:00 DISPATCH N361' > "$W/handover/chief.md"
    }
    bump4051() { sed -i.bak "s/why-[a-z0-9]*/why-$1/" "$p4051_plan/stage3/placement.tsv"; rm -f "$p4051_plan/stage3/placement.tsv.bak"; }
    t4051() {
        PATH="$W/bin-3361:$PATH" QMD_CALLS="$p4051_calls" ROADMAP_QMD_BIN="$p4051/qmd" TICK_PLAN_INDEX_OUT="$p4051_out" \
            TICK_TRACKER_MIRROR_DIR="$p4051_mir" bash "$SUT" --workers "$W/handover/$b3361.md" "$@"
    }
    wait4051() {
        local i=0
        while { [ ! -f "$p4051_out/.last-run" ] || [ -d "$p4051_out/.launch" ]; } && [ "$i" -lt 150 ]; do sleep 0.1; i=$((i + 1)); done
    }
    write_console4051
    not_contains 'no plan dir configured omits plan-index=' "$(t4051)" ' plan-index='
    [ ! -e "$p4051_out" ] && pass 'skip touches no state' || fail 'skip created the out dir'
    write_console4051 "$p4051/missing"
    not_contains 'a configured but absent plan dir omits plan-index=' "$(t4051)" ' plan-index='

    write_console4051 "$p4051_plan"
    contains 'a never-built index reads plan-index=REFRESHING' "$(t4051)" ' plan-index=REFRESHING'
    wait4051
    contains 'the detached refresh embedded the collection' "$(cat "$p4051_calls" 2>/dev/null)" 'embed -c roadmap-plan'
    not_contains 'after the refresh the tick omits healthy plan-index=' "$(t4051)" ' plan-index='
    contains '--verbose labels the plan index' "$(t4051 --verbose)" 'plan-index: ok'
    n4051="$(wc -l < "$p4051_calls")"
    t4051 >/dev/null
    [ "$(wc -l < "$p4051_calls")" -eq "$n4051" ] && pass 'an unchanged index never relaunches qmd' || fail 'ok tick called qmd'

    echo two >> "$p4051_mir/${KP}-111.md"
    contains 'stale but inside the minimum interval reads plan-index=ok:pending' "$(t4051)" ' plan-index=ok:pending'
    [ "$(wc -l < "$p4051_calls")" -eq "$n4051" ] && pass 'ok:pending launches no refresh' || fail 'pending tick called qmd'
    rm -f "$p4051_out/.last-run"
    contains 'stale and due (interval 0) reads plan-index=REFRESHING' "$(TICK_PLAN_INDEX_MIN_SECS=0 t4051)" ' plan-index=REFRESHING'
    wait4051
    not_contains 'the due refresh made the index healthy again' "$(t4051)" ' plan-index='

    echo three >> "$p4051_mir/${KP}-111.md"; bump4051 three
    rm -f "$p4051_out/.last-run"
    TICK_PLAN_INDEX_MIN_SECS=0 QMD_FAIL=1 t4051 >/dev/null
    wait4051
    contains 'a failed refresh reads plan-index=FAIL:' "$(t4051)" ' plan-index=FAIL:'
    n4051="$(wc -l < "$p4051_calls")"
    t4051 >/dev/null; sleep 0.3
    [ "$(wc -l < "$p4051_calls")" -eq "$n4051" ] && pass 'a recent failure is not relaunched' || fail 'failure relaunched inside the backoff'

    echo four >> "$p4051_mir/${KP}-111.md"; bump4051 four
    rm -f "$p4051_out/.last-fail" "$p4051_out/.last-run"
    o4051="$(TICK_PLAN_INDEX_MIN_SECS=0 QMD_GO="$p4051/go" t4051)"
    contains 'a slow qmd still reads plan-index=REFRESHING' "$o4051" ' plan-index=REFRESHING'
    [ ! -e "$p4051_calls.done" ] && pass 'the tick does not wait on the refresh' || fail 'the tick came back only after qmd had ended'
    for ((i = 0; i < 600; i++)); do [ ! -e "$p4051_calls.held" ] || break; sleep 0.1; done
    [ -e "$p4051_calls.held" ] && pass 'the detached refresh reaches qmd' || fail 'the detached refresh did not reach qmd within a minute'
    contains 'while the refresh holds the lock the tick reads REFRESHING' "$(t4051)" ' plan-index=REFRESHING'
    : > "$p4051/go"
    wait4051
    [ -e "$p4051_calls.done" ] && pass 'the held refresh ends when it is let go' || fail 'the held refresh never reached qmd'

    echo five >> "$p4051_mir/${KP}-111.md"
    mkdir "$p4051_out/.launch"; echo 77 > "$p4051_out/.last-run"
    n4051="$(wc -l < "$p4051_calls")"
    contains 'a held launch lock reads plan-index=REFRESHING' "$(TICK_PLAN_INDEX_MIN_SECS=0 t4051)" ' plan-index=REFRESHING'
    wrap4059="$(dirname "$SUT")/plan-index-launch.sh"
    [ -f "$wrap4059" ] && pass 'the launch wrapper is its own script' || fail 'plan-index-launch.sh is missing'
    bash "$wrap4059" "$p4051_out" bash -c 'echo clobbered > "$1/.last-run"' _ "$p4051_out"
    [ -f "$wrap4059" ] && [ "$(cat "$p4051_out/.last-run")" = 77 ] && [ "$(wc -l < "$p4051_calls")" -eq "$n4051" ] && pass 'a held launch lock blocks a duplicate refresh' || fail 'duplicate refresh ran past .launch'
    touch -t 202001010000 "$p4051_out/.launch"
    bash "$wrap4059" "$p4051_out" bash -c 'exit 5'
    [ "$(cat "$p4051_out/.last-run" 2>/dev/null)" = 5 ] && [ ! -d "$p4051_out/.launch" ] && pass 'the wrapper records rc and releases .launch' || fail 'wrapper did not record rc / release .launch'
    rm -f "$p4051_out/.last-run" "$p4051_out/.last-fail"

    mkdir "$p4051_out/.lock" "$p4051_out/.launch"; touch -t 202001010000 "$p4051_out/.lock" "$p4051_out/.launch"
    contains 'locks left by a killed run: the tick starts a refresh' "$(TICK_PLAN_INDEX_MIN_SECS=0 t4051)" ' plan-index=REFRESHING'
    wait4051
    [ ! -d "$p4051_out/.lock" ] || fail 'the old lock is still there after the refresh'
    not_contains 'and that refresh makes the index healthy' "$(t4051)" ' plan-index='
    rm -f "$p4051_out/.last-run" "$p4051_out/.last-fail"

    echo refused >> "$p4051_mir/${KP}-111.md"
    # shellcheck disable=SC2016  # $1 expands in the child bash
    bash "$wrap4059" "$p4051_out" bash -c 'echo "$1"; exit 1' _ 'a real failure line'
    [ "$(cat "$p4051_out/.last-fail" 2>/dev/null)" = 'a real failure line' ] && pass 'exit 1 still writes .last-fail' || fail 'exit 1 wrote no .last-fail'
    contains 'exit 1 still reads plan-index=FAIL:' "$(t4051)" ' plan-index=FAIL:'
    rm -f "$p4051_out/.last-run" "$p4051_out/.last-fail"
    # shellcheck disable=SC2016  # $1 expands in the child bash
    bash "$wrap4059" "$p4051_out" bash -c 'echo "$1"; exit 77' _ 'plan-index: refused by the test guard'
    [ ! -e "$p4051_out/.last-fail" ] && [ "$(cat "$p4051_out/.last-run" 2>/dev/null)" = 77 ] && pass 'exit 77 records rc and writes no .last-fail' || fail 'exit 77 wrote .last-fail or lost rc'
    not_contains 'exit 77 never reads plan-index=FAIL:' "$(t4051)" ' plan-index=FAIL:'
    wait4051
    rm -f "$p4051_out/.last-run" "$p4051_out/.last-fail"

    p4051_out_save="$p4051_out"
    # shellcheck disable=SC2016  # the $( is a literal hostile path component
    p4051_out="$p4051/o\"x\$(touch $p4051/PWNED)"
    t4051 >/dev/null; wait4051
    [ ! -e "$p4051/PWNED" ] && [ -f "$p4051_out/.last-run" ] && [ ! -d "$p4051_out/.launch" ] && pass 'a hostile --out path is cleaned up without running text' || fail 'hostile --out path left .launch or ran text'
    p4051_out="$p4051_out_save"

    p4051_out="$p4051/o4734"; mkdir -p "$p4051_out"
    sed "s/^trap '/trap 'sleep 1; /" "$wrap4059" > "$p4051/launch4734.sh"
    bash "$p4051/launch4734.sh" "$p4051_out" true &
    wait4051
    [ -f "$p4051_out/.last-run" ] && [ ! -d "$p4051_out/.launch" ] && pass 'wait4051 waits out the .last-run-to-.launch-release gap' || fail 'wait4051 returned while .launch was still held'
    wait
    p4051_out="$p4051_out_save"

    p4051_out="$p4051/out-nolauncher"
    contains 'a missing launcher reads plan-index=FAIL:no-launcher' "$(TICK_PLAN_INDEX_LAUNCHER=no-such-launcher-4059 t4051)" ' plan-index=FAIL:no-launcher'
    [ -s "$p4051_out/.last-fail" ] && pass 'a missing launcher writes .last-fail' || fail 'no .last-fail for a missing launcher'
    rm -rf "$p4051_out"
    contains 'a half-installed launcher reads plan-index=FAIL:no-launcher' "$(TICK_PLAN_INDEX_LAUNCHER='env no-such-launcher-4059' t4051)" ' plan-index=FAIL:no-launcher'
    rm -rf "$p4051_out"
    contains 'a blank launcher reads plan-index=FAIL:no-launcher' "$(TICK_PLAN_INDEX_LAUNCHER=' ' t4051)" ' plan-index=FAIL:no-launcher'
    p4051_out="$p4051_out_save"
else
    skip 'plan-index= rows: no python3'
fi

cat > "$W/repo/scripts/lanes/openrouter-cost.sh" <<'STUB'
#!/usr/bin/env bash
printf 'read\n' >> "$OR_READS"
printf '%s\n' "${OR_READING-balance=7.50:key-limit_remaining spend=?}"
STUB
export OR_READS="$W/or-reads"
not_contains 'no live OpenRouter worker omits or=' \
  "$(STUB_FLEET_LINE='bank-preflight: FLEET native=1 claudex=0 openrouter=0 reserved=0 total=1/8' bash "$SUT")" ' or='
[ ! -e "$OR_READS" ] && pass 'no OpenRouter worker skips all cost reads' || fail 'cost helper read without OpenRouter worker'
contains 'live OpenRouter worker surfaces smaller key cap and label' \
  "$(STUB_FLEET_LINE='bank-preflight: FLEET native=1 claudex=0 openrouter=1 reserved=0 total=2/8' bash "$SUT")" ' or=7.50:key-limit_remaining'
[ -f "$OR_READS" ] && pass 'live OpenRouter worker reads cost helper' || fail 'no balance read for OpenRouter worker'
contains 'unknown balance is honest' \
  "$(OR_READING='balance=? spend=?' STUB_FLEET_LINE='bank-preflight: FLEET native=0 claudex=0 openrouter=1 reserved=0 total=1/8' bash "$SUT")" ' or=?'
contains 'verbose labels metered balance' \
  "$(STUB_FLEET_LINE='bank-preflight: FLEET native=0 claudex=0 openrouter=1 reserved=0 total=1/8' bash "$SUT" --verbose)" 'OpenRouter: 7.50:key-limit_remaining'

contains 'OpenRouter tick bank is the lane verdict, not subscription usage' \
  "$(CADENCE_USAGE_LANE=openrouter STUB_PF_VERDICT=SKIPPED-BANK bash "$SUT")" ' usage=openrouter:SKIPPED-BANK '
case "$(CADENCE_BANK_LANE=openrouter STUB_PF_VERDICT=SKIPPED-BANK bash "$SUT")" in # old-term-ok
  *' usage=openrouter:'*) fail 'the retired CADENCE_BANK_LANE selected the OpenRouter lane' ;; # old-term-ok
  *) pass 'the retired CADENCE_BANK_LANE selects no lane' ;; # old-term-ok
esac
contains 'OpenRouter worker marker selects lane verdict' \
  "$(CADENCE_USAGE_LANE='' WORKER_SESSION_LANE=openrouter STUB_PF_VERDICT=BANK-UNKNOWN bash "$SUT")" ' usage=openrouter:BANK-UNKNOWN '
contains 'OpenRouter funded verdict surfaces without changing raw balance' \
  "$(CADENCE_USAGE_LANE=openrouter STUB_FLEET_LINE='bank-preflight: FLEET native=0 claudex=0 openrouter=1 reserved=0 total=1/8' bash "$SUT")" ' usage=openrouter:PROCEED '

cat > "$W/repo/scripts/lib/usage-monitor.sh" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" = "--spare" ] || exit 2
printf '%s\n' "${STUB_SPARE-seven_day_reset_in=?  unspent_at_reset=?}"
STUB
spare_has() { case "$2" in *' spare='*) fail "$1 (out='$2')" ;; *) pass "$1" ;; esac; }
spare_out="$(HIMMEL_SUITE_SEMAPHORE_DIR="$W/sem" STUB_SPARE='seven_day_reset_in=6.4h unspent_at_reset=33.7' bash "$SUT")"
contains 'spare= shows when spare >= 10 and reset <= 24h' "$spare_out" ' fails=? vmrun=off overdue-proofs=0 spare=33@6h'
spare_has 'spare= is absent below the spare threshold' "$(STUB_SPARE='seven_day_reset_in=6.4h unspent_at_reset=9.9' bash "$SUT")"
spare_has 'spare= is absent when the reset is more than 24h out' "$(STUB_SPARE='seven_day_reset_in=24.5h unspent_at_reset=60.0' bash "$SUT")"
spare_has 'spare= is absent when the monitor reads ?' "$(STUB_SPARE='seven_day_reset_in=? unspent_at_reset=?' bash "$SUT")"
contains 'TICK_SPARE_MIN moves the spare threshold' \
  "$(TICK_SPARE_MIN=5 STUB_SPARE='seven_day_reset_in=6.4h unspent_at_reset=9.9' bash "$SUT")" ' spare=9@6h'
contains 'TICK_SPARE_HOURS moves the reset window' \
  "$(TICK_SPARE_HOURS=48 STUB_SPARE='seven_day_reset_in=30.0h unspent_at_reset=60.0' bash "$SUT")" ' spare=60@30h'
contains 'verbose labels spare' \
  "$(STUB_SPARE='seven_day_reset_in=6.4h unspent_at_reset=33.7' bash "$SUT" --verbose)" 'spare: 33@6h'
rm -f "$W/repo/scripts/lib/usage-monitor.sh"
spare_has 'a missing usage-monitor.sh leaves spare= absent and the tick intact' "$(bash "$SUT")"

d4568="$W/handover/${KP}-4568-N568-stale-ready-2026-10-06.md"
head4568=0123456789abcdef0123456789abcdef01234567
printf '%s\n' '# worker' '- 10:00 LIVE — working' "- 10:40 READY 4568 $head4568 GREEN" > "$d4568"
tail4568() { bash "$SUT" --workers "$d4568" 2>/dev/null | sed -E 's/.* tails=([^ ]*) .*/\1/'; }
contains 'a fresh READY with no GO reads plain READY' "$(tail4568)" 'N568:READY'
case "$(tail4568)" in *'!stale'*) fails=$((fails+1)); printf 'FAIL - a fresh READY must not be stale\n' ;; *) printf 'ok - a fresh READY is not stale\n' ;; esac
portable_touch_ago 31 "$d4568"
contains 'a READY older than 30 minutes with no GO file reads READY!stale' "$(tail4568)" 'N568:READY!stale'
mkdir -p "$W/handover/.locks/go"
printf 'pr=4568\nhead=%s\n' "$head4568" > "$W/handover/.locks/go/4568.$head4568"
[ "$(tail4568)" = N568:READY ] && printf 'ok - a READY with its GO file present is plain READY however old\n' || { fails=$((fails+1)); printf 'FAIL - GO-present READY went stale\n'; }
rm -f "$W/handover/.locks/go/4568.$head4568"
printf '%s\n' '# worker' "- 10:40 READY 4568 $head4568 GREEN" '- 10:41 LIVE — fixing a review finding' > "$d4568"
portable_touch_ago 31 "$d4568"
[ "$(tail4568)" = N568:LIVE ] && printf 'ok - an old LIVE tail is never marked stale\n' || { fails=$((fails+1)); printf 'FAIL - old LIVE went stale\n'; }
printf '%s\n' '# worker' '## Results' "- 10:40 READY 4568 $head4568 GREEN" '## Notes' '- READY is what to write once it is green' > "$d4568"
portable_touch_ago 31 "$d4568"
contains 'a READY bullet in a later section does not hide a stale READY' "$(tail4568)" 'N568:READY!stale'
printf '%s\n' '# worker' '## Results' "- 10:41 LIVE — holding at READY 4568 $head4568" '## Resume' '- a later step' > "$d4568"
contains 'a later section does not hide a LIVE that holds at READY' "$(tail4568)" 'N568:READY'

d6292="$W/handover/${KP}-6292-N6292-acts-2026-10-19.md"
head6292=0123456789abcdef0123456789abcdef01234567
acts6292() { bash "$SUT" --workers "$d6292" 2>/dev/null | sed -n -E 's/.* acts=([^ ]*).*/\1/p'; }
printf '%s\n' '# worker' '- 10:00 LIVE — working' "- 10:40 READY 6292 $head6292 GREEN" > "$d6292"
same 'acts= names a READY bullet' "$(acts6292)" 'N6292:READY#1'
printf '%s\n' '# worker' "- 10:40 READY 6292 $head6292 GREEN" '- 10:41 LIVE — fixing a review finding' > "$d6292"
same 'acts= keeps a READY a later LIVE bullet buries' "$(acts6292)" 'N6292:READY#1'
printf '%s\n' '# worker' "- 10:40 READY 6292 $head6292 GREEN" '- 10:41 SUCCESSION accepted — relay from the old chief' > "$d6292"
same 'acts= keeps a READY a later SUCCESSION bullet buries' "$(acts6292)" 'N6292:READY#1'
printf '%s\n' '# worker' '- 10:00 BLOCKED — q1' '- 10:05 RESOLVED — ruling received' '- 10:20 BLOCKED — q2' > "$d6292"
same 'acts= counts a second BLOCKED so it wakes again' "$(acts6292)" 'N6292:BLOCKED#2'
printf '%s\n' '# worker' '- 10:00 LIVE — working' > "$d6292"
same 'acts= is absent for a worker with no actionable bullet' "$(acts6292)" ''
fi

if _part c; then
printf '%s\n' '# chief' '' '## Live state' '' 'queue: none' 'last GO: none' 'acked: none' '' '## Results' > "$W/handover/chief.md"
pk_rows="$W/pool-series.rows"
printf 'SERIES\tLOCAL\t'"$KP"'-801,'"$KP"'-802\tHigh\tv1\tfiles=a.sh\n%s\n%s\n%s\n%s\n%s\n' \
    'STACKABLE '"$KP"'-803 scripts/lib/a.sh' \
    '# disposition '"$KP"'-801 listed SERIES '"$KP"'-801' \
    '# disposition '"$KP"'-803 stackable on N9 (2/4)' \
    '# disposition '"$KP"'-804 collision a.sh held by series s1' \
    'LOCAL	'"$KP"'-805	High	v1	plain row' > "$pk_rows"
pk_out="$(bash "$SUT" --pool-dispositions < "$pk_rows" 2>/dev/null)"
not_contains '(8349) a stackable-on ticket is not pool-unresolved' "$pk_out" 'pool-unresolved stackable '"$KP"'-803 '
not_contains '(8349) a ticket held by a series is not pool-unresolved' "$pk_out" 'pool-unresolved collision '"$KP"'-804 '
contains '(8349) a SERIES row prints its keys' "$pk_out" '# pool-keys 1 SERIES '"$KP"'-801,'"$KP"'-802'
contains '(8349) a STACKABLE row prints its key' "$pk_out" '# pool-keys 2 STACKABLE '"$KP"'-803'
contains '(8349) a held-by-series disposition prints its key' "$pk_out" '# pool-keys 5 # '"$KP"'-804'
same '(8349) a plain row and a listed disposition print no pool-keys line' "$(printf '%s\n' "$pk_out" | grep -c '^# pool-keys ')" '3'

kg_state="$W/kg-state"; mkdir -p "$kg_state"
kg_pd() { TICK_STATE_DIR="$kg_state" NEXT_DISPATCH_MIRROR="$W/kg-mirror" bash "$SUT" --pool-dispositions "$@" 2>/dev/null; }
kg_hash() { printf '%s' "$1" | sha256sum | cut -c1-12; }
for kg in APP2 MY_APP; do
    kg_rows="$W/kg-$kg.rows"
    printf 'SERIES\tLOCAL\t%s-801,%s-802\tHigh\tv1\tfiles=a.sh\nSTACKABLE %s-803 scripts/lib/a.sh\n# disposition %s-801 listed SERIES %s-801\n# disposition %s-804 collision a.sh held by series s1\nLOCAL\t%s-805\tHigh\tv1\tplain row\n' \
        "$kg" "$kg" "$kg" "$kg" "$kg" "$kg" "$kg" > "$kg_rows"
    kg_out="$(kg_pd < "$kg_rows")"
    contains "(10306) $kg: a SERIES row prints its keys" "$kg_out" "# pool-keys 1 SERIES $kg-801,$kg-802"
    contains "(10306) $kg: a STACKABLE row prints its key" "$kg_out" "# pool-keys 2 STACKABLE $kg-803"
    contains "(10306) $kg: a held-by-series disposition prints its key" "$kg_out" "# pool-keys 4 # $kg-804"
    contains "(10306) $kg: a SERIES row's keys are dispatchable" "$kg_out" "# pool-dispatchable $kg-802"
    contains "(10306) $kg: a LOCAL row's key is dispatchable" "$kg_out" "# pool-dispatchable $kg-805"
    contains "(10306) $kg: both disposition rows are read, the held one is disposed" "$kg_out" '# pool-counts 2/0/1/1'
    printf '# disposition %s-104 blocker %s-902 (In Progress, live)\n' "$kg" "$kg" > "$kg_rows"
    contains "(10306) $kg: a live blocker disposes its key" "$(kg_pd < "$kg_rows")" '# pool-counts 1/0/1/0'
    printf '# disposition %s-105 blocker-unknown %s-902\n' "$kg" "$kg" > "$kg_rows"
    contains "(10306) $kg: an unknown blocker disposes its key" "$(kg_pd < "$kg_rows")" '# pool-counts 1/0/1/0'
    kg_dir="$W/kg-$kg"; mkdir -p "$kg_dir"
    kg_doc="$kg_dir/chief.md"
    kg_l1="$kg-101 slice $kg-901 then the rest"
    kg_l3="$kg-103 question decision 12"
    kg_l6="$kg-106 slice $kg-902 then the rest"
    kg_l7="$kg-107 slice $kg-903 then the rest"
    printf '%s\n' '# KG — CHIEF' '' '## Live state' '' "pool-disposition: $kg_l1" "pool-disposition: $kg_l3" "pool-disposition: $kg_l6" "pool-disposition: $kg_l7" '' '## Results' > "$kg_doc"
    printf 'CLOSE-OR-DISPATCH %s-103 nothing\n' "$kg" > "$kg_dir/focus-drift.txt"
    for n in 101 103 106 107; do printf '# disposition %s-%s listed LOCAL\n' "$kg" "$n"; done > "$kg_rows"
    kg_mir="$(canon_path_partial "$W/kg-mirror")"
    kg_sf="$kg_state/tick-pool-stale-$(printf '%s\n%s' "$(canon_path_partial "$kg_doc")" "$kg_mir" | cksum | cut -d' ' -f1).out"
    printf 'STALE-DISPOSITION %s-106 line=%s %s-902=Done\nCHANGED-DISPOSITION %s-107 line=%s %s-903=open since %s-903 abc1234 via %s-903 abc1234 [%s-903] first\n' \
        "$kg" "$(kg_hash "$kg_l6")" "$kg" "$kg" "$(kg_hash "$kg_l7")" "$kg" "$kg" "$kg" "$kg" > "$kg_sf"
    kg_out="$(kg_pd --doc "$kg_doc" < "$kg_rows")"
    contains "(10306) $kg: a slice onto a key of its own project is owned and disposed" "$kg_out" '# pool-counts 4/0/1/3'
    not_contains "(10306) $kg: and is not listed unresolved" "$kg_out" "# pool-unresolved unowned $kg-101 "
    contains "(10306) $kg: a CLOSE-OR-DISPATCH row marks a question with no end" "$kg_out" "# pool-unresolved stale $kg-103 its question decision names no end"
    contains "(10306) $kg: a carried STALE-DISPOSITION row is read back" "$kg_out" "# pool-unresolved stale $kg-106 its pool-disposition target is gone: $kg-902=Done;"
    contains "(10306) $kg: a carried CHANGED-DISPOSITION row is read back" "$kg_out" "# pool-unresolved changed $kg-107 $kg-903 merged abc1234 since the line was written"
done
same '(10306) no tick.sh or chief-wait.sh project-key pattern is the letters-only grammar' \
    "$(grep -cF -e '[A-Z]+-\d+' -e '[A-Z]+-[0-9]+' "$HERE/tick.sh")|$(grep -cF -e '[A-Z]+-\d+' -e '[A-Z]+-[0-9]+' "$HERE/chief-wait.sh")" '0|0'

dc_rel1='specs/decisions/chief-direction-2026-11-07-p1.md'
dc_rel2='specs/decisions/chief-direction-2026-11-07-p2.md'
dc_doc="$W/handover/chief-dc9502.md"
printf '%s\n' '# DC — CHIEF' '' '## Current direction' '' "Full original text of every ruling below, byte for byte, is in 2 files under the bucket ($dc_rel1 $dc_rel2). READ ALL OF THEM in your first turn." 'OPERATOR 11-05 AB, decision 5: reading.' '' '## Results' > "$dc_doc"
dc_stamp="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
dc_read() { printf '{"type":"assistant","timestamp":"%s","message":{"content":[{"type":"tool_use","id":"dc-%s","name":"Read","input":{"file_path":"%s/%s"}}]}}\n' "$dc_stamp" "$1" "$W/handover" "$2"; }
dc_tick() { TOKEN='' bash "$SUT" --doc "$dc_doc" 2>/dev/null; }
printf '{"type":"custom-title","customTitle":"chief-dc9502"}\n{"type":"assistant","timestamp":"%s","message":{"content":[{"type":"tool_use","id":"dc-0","name":"Read","input":{"file_path":"%s/chief-dc9502.md"}}]}}\n' "$dc_stamp" "$W/handover" > "$TICK_PROJECTS_DIR/p/dc9502.jsonl"
dc_out="$(dc_tick)"
contains '(9502) a chief transcript that never Reads the companions is flagged with the count' "$dc_out" 'ACTION direction-companions-unread=2/2'
contains '(9502) the flag names each unread companion' "$dc_out" "$dc_rel2"
dc_read 1 "$dc_rel1" >> "$TICK_PROJECTS_DIR/p/dc9502.jsonl"
dc_out="$(dc_tick)"
contains '(9502) one companion Read of two leaves one flagged' "$dc_out" 'ACTION direction-companions-unread=1/2'
not_contains '(9502) the companion that was Read is not named' "$dc_out" "$dc_rel1"
dc_read 2 "$dc_rel2" >> "$TICK_PROJECTS_DIR/p/dc9502.jsonl"
not_contains '(9502) a chief that Read every companion is not flagged' "$(dc_tick)" 'direction-companions-unread'
printf '{"type":"custom-title","customTitle":"chief-dc9502"}\n{"type":"assistant","timestamp":"%s","message":{"content":[{"type":"text","text":"next I read %s"},{"type":"tool_use","id":"dc-9","name":"Read","input":{"file_path":"%s/%s"}}]}}\n' "$dc_stamp" "$dc_rel2" "$W/handover" "$dc_rel1" > "$TICK_PROJECTS_DIR/p/dc9502.jsonl"
dc_out="$(dc_tick)"
contains '(9502) a companion named only in message text, beside a Read of the other, is still flagged' "$dc_out" 'ACTION direction-companions-unread=1/2'
not_contains '(9502) the companion that was Read in that message is not named' "$dc_out" "$dc_rel1"
printf '{"type":"custom-title","customTitle":"someone-else"}\n' > "$TICK_PROJECTS_DIR/p/dc9502.jsonl"
not_contains '(9502) no transcript with the chief title: no guess, no flag' "$(dc_tick)" 'direction-companions-unread'
printf '{"type":"custom-title","customTitle":"chief-dc9502"}\n' > "$TICK_PROJECTS_DIR/p/dc9502.jsonl"
printf '%s\n' '# DC — CHIEF' '' '## Current direction' '' 'In work: the fixture.' '' '## Results' > "$dc_doc"
not_contains '(9502) a doc with no Full original text line is not flagged' "$(dc_tick)" 'direction-companions-unread'
rm -f "$TICK_PROJECTS_DIR/p/dc9502.jsonl" "$dc_doc"

uw_m="$W/uw-mirror/HIMMEL"; mkdir -p "$uw_m" "$W/uw-tmp" "$W/uw-dir"
uw_doc="$W/uw-dir/uw-chief.md"
uw_mirror() {
    printf '%s\n' '---' "key: \"$1\"" "statusCategory: \"$2\"" 'links:' "  blocks: ${4:-[]}" "  blocked_by: $3" '  relates: []' '---' '' "# $1" > "$uw_m/$1.md"
}
uw_live() { printf '%s\n' '# UW — CHIEF' '' '## Live state' '' "$@" '' '## Results' > "$uw_doc"; }
uw_tick() { NEXT_DISPATCH_MIRROR="$uw_m" TMPDIR="$W/uw-tmp" TOKEN='' bash "$SUT" "$@" --doc "$uw_doc" 2>/dev/null; }
uw_chains() { uw_tick --verbose | sed -n 's/^chains: //p'; }
uw_mirror $KP-1 'In Progress' '[]'
uw_mirror $KP-2 'To Do' '[]'
uw_live 'pool-disposition: '"$KP"'-2 question after '"$KP"'-1 merges'
contains '(9860) an after disposition with no blocked-by link in the mirror prints chains=UNWIRED:1' "$(uw_tick)" ' chains=UNWIRED:1'
contains '(9860) the verbose tick names the same unwired count' "$(uw_tick --verbose)" 'chains: UNWIRED:1'
uw_mirror $KP-2 'To Do' '["'"$KP"'-1"]'
not_contains '(9860) the wired twin ('"$KP"'-2 blocked by '"$KP"'-1 in the mirror) prints no UNWIRED value' "$(uw_tick)" 'UNWIRED'
uw_mirror $KP-2 'To Do' '[]'
uw_mirror $KP-1 'In Progress' '[]' '["'"$KP"'-2"]'
not_contains '(9860) a link read from the blocking side ('"$KP"'-1 blocks '"$KP"'-2) is wired too' "$(uw_tick)" 'UNWIRED'
uw_mirror $KP-1 'Done' '[]'
not_contains '(9860) a closed key does not count' "$(uw_tick)" 'UNWIRED'
uw_mirror $KP-1 'In Progress' '[]'
uw_live 'pool-disposition: '"$KP"'-2 slice after '"$KP"'-1 lands'
contains '(9860) a slice disposition counts like a question disposition' "$(uw_tick)" ' chains=UNWIRED:1'
uw_mirror MY_APP-110 'In Progress' '[]'
uw_mirror MY_APP-101 'To Do' '[]'
uw_live 'pool-disposition: MY_APP-101 question after MY_APP-110 merges'
contains '(10193) an underscore project key is read like any other key' "$(uw_tick)" ' chains=UNWIRED:1'
rm -f "$uw_m/MY_APP-110.md" "$uw_m/MY_APP-101.md"
uw_live 'pool-disposition: '"$KP"'-2 question when '"$KP"'-1 merges'
not_contains '(9860) a disposition with no after clause counts nothing' "$(uw_tick)" 'UNWIRED'
uw_live 'pool-disposition: '"$KP"'-2 question after '"$KP"'-1 merges'
chmod 000 "$uw_m/${KP}-2.md"
if [ -r "$uw_m/${KP}-2.md" ]; then
    rm -f "$uw_m/${KP}-2.md"
fi
not_contains '(9860) an unreadable mirror file counts nothing' "$(uw_tick)" 'UNWIRED'
rm -f "$uw_m/${KP}-2.md"; uw_mirror $KP-2 'To Do' '[]'
mkdir -p "$W/uw-tmp/himmel-chain-links-$UID"
printf '%s\n' ''"$KP"'-1 blocks '"$KP"'-2' > "$W/uw-tmp/himmel-chain-links-$UID/$(realpath -- "$uw_doc" | sha256sum | cut -d' ' -f1)"
not_contains '(9860) a pair live-state.sh recorded as final counts nothing' "$(uw_tick)" 'UNWIRED'
rm -rf "$W/uw-tmp"
uw_mirror $KP-5 'Done' '[]'
printf '%s\n' '[{"name":"c","steps":[{"key":"'"$KP"'-1"},{"key":"'"$KP"'-5"}]}]' > "$W/uw-dir/focus-chains.json"
contains '(9860) a stale focus chain and an unwired pair print chains=STALE:<n>/<m>,UNWIRED:<k>' "$(uw_tick)" ' chains=STALE:1/2,UNWIRED:1'
uw_mirror $KP-2 'To Do' '["'"$KP"'-1"]'
uw_stale="$(uw_chains)"
printf '%s\n' '[{"name":"c","steps":[{"key":"'"$KP"'-1"},{"key":"'"$KP"'-2"}]}]' > "$W/uw-dir/focus-chains.json"
uw_ok="$(uw_chains)"
printf '%s\n' '[{"name":"c","steps":[{"key":"'"$KP"'-1"},{"key":"'"$KP"'-99"}]}]' > "$W/uw-dir/focus-chains.json"
uw_skip="$(uw_chains)"
[ "$uw_stale|$uw_ok|$uw_skip" = 'STALE:1/2|ok|skip' ] && pass '(9860) with only a wired pair the STALE, ok and skip values stay byte-identical' || fail "(9860) with only a wired pair chains read $uw_stale|$uw_ok|$uw_skip, not STALE:1/2|ok|skip"
for kg in APP2 MY_APP; do
    uw_mirror "$kg-1" 'In Progress' '[]'
    uw_mirror "$kg-5" 'Done' '[]'
    printf '%s\n' '[{"name":"c","steps":[{"key":"'"$kg"'-1"},{"key":"'"$kg"'-5"}]}]' > "$W/uw-dir/focus-chains.json"
    same "(10306) $kg: a focus chain step on a key with a digit or an underscore counts as stale when Done" "$(uw_chains)" 'STALE:1/2'
    rm -f "$uw_m/$kg-1.md" "$uw_m/$kg-5.md"
done
rm -rf "$W/uw-tmp" "$W/uw-mirror" "$W/uw-dir"

export OWED_STALE_SECS=14400
ow_m="$W/ow-mirror/HIMMEL"; mkdir -p "$ow_m" "$W/ow-tmp" "$W/ow-dir"
ow_doc="$W/ow-dir/ow-chief.md"
printf '%s\n' '# OW — CHIEF' '' '## Live state' '' '## Results' > "$ow_doc"
ow_tick() { NEXT_DISPATCH_MIRROR="$ow_m" TMPDIR="$W/ow-tmp" TOKEN='' bash "$SUT" "$@" --doc "$ow_doc" 2>/dev/null; }
ow_add() { local meta='{}'; [ "$2" != proof ] || meta='{"due":"2099-01-01"}'; OWE_NOW_EPOCH="$(( $(date +%s) - $1 ))" bash "$HERE/owe.sh" add --bucket "$W/ow-dir" --chief OW --kind "$2" --text "$3" --metadata "$meta" > /dev/null; }
not_contains '(10006) no owed ledger prints no owed=' "$(ow_tick)" ' owed='
ow_add 3600 ticket 'file the fold bug'
ow_add 1800 proof 'run the live succession'
ow_out="$(ow_tick)"
contains '(10006) two open rows print owed=2:1h, the oldest age' "$ow_out" ' owed=2:1h '
not_contains '(10006) a keyless ticket row under 4 hours wakes nothing' "$ow_out" 'ACTION owed-stale'
contains '(10006) the verbose tick names the owed count and age' "$(ow_tick --verbose)" 'owed: 2:1h'
ow_add 18000 proof 'sign the spec'
not_contains '(10006) a proof row past 4 hours is aged but never an owed-stale action' "$(ow_tick)" 'ACTION owed-stale'
ow_add 18000 ticket 'file the lost proof ticket'
ow_out="$(ow_tick)"
contains '(10006) a keyless ticket row past 4 hours prints ACTION owed-stale= naming its id' "$ow_out" 'ACTION owed-stale=1:o4: '
contains '(10006) the action names the owe.sh close command' "$ow_out" 'close --bucket'
contains '(10006) the oldest age follows the 5 hour row' "$ow_out" ' owed=4:5h '
bash "$HERE/owe.sh" close --bucket "$W/ow-dir" --id o4 --key $KP-99999 > /dev/null
ow_out="$(ow_tick)"
not_contains '(10006) closing the stale ticket with a key stops the owed-stale action' "$ow_out" 'ACTION owed-stale'
contains '(10006) the closed row leaves the count' "$ow_out" ' owed=3:5h '
ow_out="$(OWED_STALE_SECS=60 ow_tick)"
contains '(10006) OWED_STALE_SECS moves the stale line for a still-open ticket row' "$ow_out" 'ACTION owed-stale=1:o1: '
ow_out="$(OWED_STALE_SECS=0090 ow_tick)"
contains '(10006) a zero-padded OWED_STALE_SECS reads as decimal, not octal' "$ow_out" 'ACTION owed-stale=1:o1: a ticket you owe has no key after 0h'
bash "$HERE/owe.sh" close --bucket "$W/ow-dir" --id o1 --key fixture-closed > /dev/null
for ow_id in o2 o3; do OWE_JIRA_CLI="$HERE/fixtures/jira-comments-stub.sh" OWE_STUB_DIR="$W" bash "$HERE/owe.sh" close --bucket "$W/ow-dir" --id "$ow_id" --key fixture-closed --proof-result PASS --proof-artifact doc:1 --ticket "$KP-1" > /dev/null; done
not_contains '(10006) every row closed hides owed=' "$(ow_tick)" ' owed='
ow_yesterday="$(date -u -d yesterday +%F)"
ow_tomorrow="$(date -u -d tomorrow +%F)"
bash "$HERE/owe.sh" add --bucket "$W/ow-dir" --chief OW --kind step --key $KP-10210 --text "run the live proof by $ow_tomorrow" >/dev/null
not_contains '(10210) a future keyed step has no due event' "$(ow_tick)" 'ACTION owed-notify='
bash "$HERE/owe.sh" add --bucket "$W/ow-dir" --chief OW --kind step --key $KP-10210 --text "sign the spec by $ow_yesterday" >/dev/null
ow_out="$(ow_tick)"
contains '(10210) a past-due keyed step raises owed-stale' "$ow_out" 'ACTION owed-stale=1:o6:'
contains '(10210) the past-due step row itself is the notification input' "$ow_out" 'ACTION owed-notify=o6'
ow_stale="$(grep '^ACTION owed-stale=' <<<"$ow_out" || true)"
case "$ow_stale" in
    *'file it'*) fail "(10194) a past-due step's owed-stale line gives the step advice, not \"file it\": $ow_stale" ;;
    'ACTION owed-stale=1:o6: an owed step is past its due date (o6): do it and close the row with its evidence (bash '*'owe.sh close --bucket '*'owe.sh add --bucket '*)
        pass "(10194) a past-due step's owed-stale line gives the step advice, not \"file it\"" ;;
    *) fail "(10194) a past-due step's owed-stale line gives the step advice, not \"file it\": $ow_stale" ;;
esac
bash "$HERE/owe.sh" close --bucket "$W/ow-dir" --id o6 --key ${KP}-10210 >/dev/null
not_contains '(10210) a closed step stops notifying' "$(ow_tick)" 'ACTION owed-notify='
bash "$HERE/owe.sh" add --bucket "$W/ow-dir" --chief OW --kind step --key ${KP}-10210 --text 'date evidence missing' >/dev/null
contains '(10210) missing due evidence is explicit reconciliation' "$(ow_tick)" 'ACTION owed-invalid=o7'
ow_t="$(OWE_NOW_EPOCH="$(( $(date +%s) - 18000 ))" bash "$HERE/owe.sh" add --bucket "$W/ow-dir" --chief OW --kind ticket --text 'file the second lost ticket')"
ow_s="$(bash "$HERE/owe.sh" add --bucket "$W/ow-dir" --chief OW --kind step --key drain-proof --text "run the drain proof by $ow_yesterday")"
ow_out="$(ow_tick)"
ow_stale="$(grep '^ACTION owed-stale=' <<<"$ow_out" || true)"
case "$ow_stale" in
    "ACTION owed-stale=2:$ow_t,$ow_s: a ticket you owe has no key after 4h ($ow_t): file it, then bash "*" (chief-sections/owed.md); an owed step is past its due date ($ow_s): do it and close "*)
        pass '(10194) a stale ticket row and a past-due step row print count 2, the ticket clause first, each clause naming only its own id in brackets' ;;
    *) fail "(10194) a stale ticket row and a past-due step row print count 2, the ticket clause first, each clause naming only its own id in brackets: $ow_stale" ;;
esac
bash "$HERE/owe.sh" close --bucket "$W/ow-dir" --id "$ow_s" --key drain-proof >/dev/null
ow_lines="$(wc -l < "$W/ow-dir/owed.jsonl")"
ow_out="$(ow_tick)"
ow_n="$(bash "$HERE/owe.sh" list --bucket "$W/ow-dir" --json | jq 'length')"
if [[ "$ow_out" != *'an owed step is past its due date'* && "$ow_out" == *" owed=$ow_n:"* && "$(wc -l < "$W/ow-dir/owed.jsonl")" == "$ow_lines" ]]; then
    pass '(10194) after the step is closed, the next tick has no step clause, counts the open rows and writes none'
else
    fail "(10194) after the step is closed, the next tick has no step clause, counts the open rows and writes none (open rows $ow_n): $ow_out"
fi
printf '%s\n' 'not json' >> "$W/ow-dir/owed.jsonl"
contains '(10006) an unreadable ledger prints owed=?' "$(ow_tick)" ' owed=?'
rm -rf "$W/ow-tmp" "$W/ow-mirror" "$W/ow-dir"

sp_root="$W/sp root"; sp_hd="$sp_root/handover"; sp_state="$sp_root/state"
mkdir -p "$sp_hd/sp bucket" "$sp_state" "$sp_root/bin" "$sp_root/mirror/HIMMEL" "$sp_root/tmp"
sp_doc="$sp_hd/sp bucket/sp-chief.md"; printf '# chief\n' > "$sp_doc"
sp_body="## Ticket coverage
- a: done
- the live proof: owed $(printf '\342\206\222') proof by $(date -u -d '+3 days' +%F)"  # gnu-ok: chief kit is Linux-only
printf '%s\n' "$sp_body" > "$sp_root/body.md"
# shellcheck disable=SC2016  # the stub body is single-quoted on purpose: "$*" and "$@" expand when it runs
printf '#!/usr/bin/env bash\nif [ "$*" = "pr view 91 --repo acme/repo --json body -q .body" ]; then cat %q; exit 0; fi\nexec %q "$@"\n' \
    "$sp_root/body.md" "$W/bin/gh" > "$sp_root/bin/gh"
chmod +x "$sp_root/bin/gh"
sp_owed() {
    printf '%s\n' "$sp_body" | python3 -I "$HERE/../../lib/pr_remainder.py" --owed-lines | \
        python3 -I "$HERE/owed-events.py" spool --key "$2" --pr 91 --repo acme/repo --spool "$1"
}
sp_tick() { PATH="$sp_root/bin:$PATH" HANDOVER_DIR="$sp_hd" TICKET_STATUS_STATE_DIR="$sp_state" NEXT_DISPATCH_MIRROR="$sp_root/mirror/HIMMEL" TMPDIR="$sp_root/tmp" TOKEN='' bash "$SUT" --doc "$sp_doc" 2>/dev/null; }
sp_spool="$(TICKET_STATUS_STATE_DIR="$sp_state" bash -c '. "$1" && ts_state_dir' _ "$HERE/../../lib/ticket-status.sh")/owe-spool.jsonl"
sp_key="$(printf '%s-%s' HIMMEL 374)"
sp_owed "$sp_spool" "$sp_key"
sp_id="$(jq -r .identity "$sp_spool")"
sp_tick > /dev/null
if bash "$HERE/owe.sh" list --bucket "$sp_hd/sp bucket" --json 2>/dev/null | jq -e --arg i "$sp_id" --arg k "$sp_key" \
    'length == 1 and (.[0] | .kind == "step" and .key == $k and .identity == $i and .chief == "sp-chief")' >/dev/null 2>&1; then
    pass '(10194) one tick drains a spooled owed line into the chief'"'"'s ledger'
else
    fail "(10194) one tick drains a spooled owed line into the chief's ledger: $(cat "$sp_hd/sp bucket/owed.jsonl" 2>&1)"
fi
sp_state="$sp_root/state two"; sp_spool="$sp_state/owe-spool.jsonl"
sp_owed "$sp_spool" ACME-5
IFS= read -r sp_line1 < "$sp_spool" # read-sink-ok: the suite's own temp spool
printf '%s' '{"kind":"owed","schema":1,"ts":"2026-' >> "$sp_spool"
sp_sum="$(cksum < "$sp_spool")"
sp_act="$(sp_tick | grep '^ACTION owed-spool-bad=')"
case "$sp_act" in
    'ACTION owed-spool-bad=2: '*) pass '(10194) a torn spool line prints ACTION owed-spool-bad=2' ;;
    *) fail "(10194) a torn spool line prints ACTION owed-spool-bad=2: $sp_act" ;;
esac
sp_check="$(sed -n 's/^ACTION owed-spool-bad=[^:]*: \(.*\) lists them; rebuild a lost row with .*/\1/p' <<<"$sp_act")"
sp_rebuild="$(sed -n 's/.* rebuild a lost row with \(.*\), then drop the bad line with .*/\1/p' <<<"$sp_act")"
sp_drop="$(sed -n 's/.*, then drop the bad line with \(.*\) (chief-sections\/owed\.md)$/\1/p' <<<"$sp_act")"
# read-sink-ok: the suite's own temp spool
[ "$(bash -c "$sp_check" 2>&1)" = 2 ] && [ "$(cksum < "$sp_spool")" = "$sp_sum" ] \
    && pass '(10194) the printed --check runs verbatim, lists the torn line and leaves the spool unchanged' \
    || fail "(10194) the printed --check runs verbatim, lists the torn line and leaves the spool unchanged: $sp_check"
bash -c "${sp_drop//<line>/2}" 2>/dev/null
printf '%s\n' "$sp_line1" | cmp -s - "$sp_spool" \
    && pass '(10194) the printed --drop removes only the torn line, byte for byte' \
    || fail "(10194) the printed --drop removes only the torn line, byte for byte: $sp_drop"
sp_rebuild="${sp_rebuild//<n>/91}"; sp_rebuild="${sp_rebuild//<owner\/name>/acme/repo}"
PATH="$sp_root/bin:$PATH" bash -c "${sp_rebuild//<KEY>/$sp_key}" 2>/dev/null
sp_owed "$sp_root/expect.jsonl" "$sp_key"
# read-sink-ok: the suite's own temp spool
if [ "$(head -n 1 "$sp_spool")" = "$sp_line1" ] && [ "$(wc -l < "$sp_spool")" -eq 2 ] \
    && [ "$(sed -n 2p "$sp_spool" | jq -c 'del(.ts)')" = "$(jq -c 'del(.ts)' "$sp_root/expect.jsonl")" ]; then
    pass '(10194) the printed rebuild pipeline appends the row the spool verb computes for that PR body'
else
    fail "(10194) the printed rebuild pipeline appends the row the spool verb computes for that PR body: $sp_rebuild"
fi
rm -rf "$sp_root"

if [ -n "$_TIMEOUT_BIN" ]; then
    cut_m="$W/cut/HIMMEL"; mkdir -p "$cut_m" "$W/cut-bin" "$W/cut/releases"
    printf 'v1.1.3\tfalse\t\tfalse\n' > "$W/cut/HIMMEL.versions.tsv"
    cut_i=0
    while [ "$cut_i" -lt 16 ]; do
        cut_i=$((cut_i + 1))
        printf -- '---\nkey: "HIMMEL-%s"\ntype: "Task"\nstatus: "To Do"\nstatusCategory: "x"\npriority: "Medium"\nlabels: ["residual"]\nfixVersions: ["v1.1.3"]\nparent: null\n---\n\n# HIMMEL-%s: fixture\n' "$cut_i" "$cut_i" > "$cut_m/HIMMEL-$cut_i.md"
    done
    # shellcheck disable=SC2016  # the stub body is single-quoted on purpose: its variables expand when it runs
    printf '#!/usr/bin/env bash\n[ -z "${CAP_MIRROR:-}" ] || [ -z "${CUT_PY_SLEEP:-}" ] || exec sleep "$CUT_PY_SLEEP"\n[ -z "${CAP_MIRROR:-}" ] || [ -z "${CUT_PY_FAIL:-}" ] || exit 1\nexec %s "$@"\n' "$(command -v python3)" > "$W/cut-bin/python3"
    printf '#!/usr/bin/env bash\n[ "$*" = "R8843 --json" ] || exit 9\nsleep 5\n' > "$W/cut/rmq-sleep.sh"
    printf '#!/usr/bin/env bash\nexit 1\n' > "$W/cut/rmq-fail.sh"
    cat > "$W/cut/rmq-ok.sh" <<'STUB'
#!/usr/bin/env bash
[ "$*" = "R8843 --json" ] || exit 9
printf '{"status":"OK","versions":[],"lease":{"released":true},"requests":{"open":["Q-1"],"claimed":[],"oldest_open":"%s"}}\n' "$(date -u -d '10 min ago' +%Y-%m-%dT%H:%M:%SZ)"
STUB
    cat > "$W/cut-bin/gh" <<STUB
#!/usr/bin/env bash
case "\$*" in
    "variable get CI_GO_GATE"*) [ -z "\${CUT_CRF_SLEEP:-}" ] || sleep "\$CUT_CRF_SLEEP"; echo on ;;
    "api repos/acme/repo/pulls/3101") [ -z "\${CUT_CRF_FAIL:-}" ] || exit 1; echo '{"state":"open","head":{"sha":"deadbeef01","repo":{"full_name":"acme/repo","fork":false}},"base":{"repo":{"full_name":"acme/repo"}}}' ;;
    "api repos/acme/repo/commits/deadbeef01") printf '{"commit":{"committer":{"date":"%s"}}}\n' "\$(date -u +%Y-%m-%dT%H:%M:%SZ)" ;;
    "api --paginate repos/acme/repo/commits/deadbeef01/check-runs"*) echo '{"check_runs":[{"id":1,"name":"lint","status":"completed","conclusion":"failure","completed_at":"2026-10-23T10:03:00Z"}]}' ;;
    "api --paginate repos/acme/repo/issues/3101/events"*) echo '[]' ;;
    *) exec "$W/bin/gh" "\$@" ;;
esac
STUB
    cat > "$W/cut-bin/timeout" <<STUB
#!/usr/bin/env bash
case "\$*" in *cr_first_sweep*) [ -z "\${CUT_LIMIT:-}" ] || echo "\$3" > "\$CUT_LIMIT" ;; esac
exec "$(command -v timeout)" "\$@"
STUB
    chmod +x "$W/cut-bin/timeout" "$W/cut-bin/python3" "$W/cut/rmq-sleep.sh" "$W/cut/rmq-fail.sh" "$W/cut/rmq-ok.sh" "$W/cut-bin/gh"
    git -C "$W/repo" init -q 2>/dev/null
    git -C "$W/repo" remote add origin https://github.com/acme/repo.git
    printf '# chief\nrelease: R8843\n' > "$W/handover/cut-chief.md"
    cut_rows="$(printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\\n' 3101 feat/"$kp"-8843-x false me false "$(iso_ago 1)" 0 deadbeef01 '')"
    cut_tick() { PATH="$W/cut-bin:$PATH" HIMMEL_SUITE_SEMAPHORE_DIR="$W/sem" TICK_RMRUN_LAUNCHER=no-such-launcher-8843 NEXT_DISPATCH_MIRROR="$cut_m" HIMMEL_RELEASE_STATE_DIR="$W/cut/releases" STUB_PR_ROWS="$cut_rows" TICK_RMQ_PROBE="$W/cut/rmq-${CUT_RMQ:-ok}.sh" TOKEN='' bash "$SUT" --doc "$W/handover/cut-chief.md" "$@" 2>/dev/null; printf '%s\n' "$?" > "$W/cut/rc"; }
    cut_exit() { [ "$(cat "$W/cut/rc")" = 0 ] && pass "(8843) $1 exits 0" || fail "(8843) $1 exits $(cat "$W/cut/rc")"; }
    cut_healthy="$(cut_tick | sed 's/cheap-red:[0-9]*s/cheap-red:Ns/')"
    cut_exit 'a healthy tick'
    case "$cut_healthy" in *' residual-cap=v1.1.3:16 open=v1.1.3:16 close-tracks=? overdue-proofs=0 rm-queue=1,10m crfirst=#3101:cheap-red:Ns') pass '(8843) a healthy tick ends in the residual-cap, open, close-tracks, overdue-proofs, rm-queue and crfirst fields' ;; *) fail "(8843) a healthy tick changed its residual-cap, open, close-tracks, overdue-proofs, rm-queue or crfirst fields: $cut_healthy" ;; esac
    cut_verbose="$(cut_tick --verbose)"
    cut_exit 'a healthy verbose tick'
    contains '(8843) a healthy verbose tick prints the residual-cap line' "$cut_verbose" 'residual-cap: v1.1.3:16'
    contains '(10260) a healthy verbose tick prints the open line' "$cut_verbose" 'open: v1.1.3:16'
    contains '(8843) a healthy verbose tick prints the release-queue line' "$cut_verbose" 'rm-queue: 1,10m'
    contains '(8843) a healthy verbose tick prints the held CI-release head' "$cut_verbose" 'crfirst: #3101:cheap-red:'
    contains '(8843) a healthy tick prints the residual-cap count' "$cut_healthy" ' residual-cap=v1.1.3:16'
    contains '(10260) a healthy tick prints the open count' "$cut_healthy" ' open=v1.1.3:16'
    contains '(8843) a healthy tick prints the release queue' "$cut_healthy" ' rm-queue=1,10m'
    contains '(8843) a healthy tick prints the held CI-release head' "$cut_healthy" ' crfirst=#3101:cheap-red:Ns'
    cut_cap="$(CUT_PY_SLEEP=5 TICK_DEADLINE_SEC=1 cut_tick)"
    cut_exit 'a tick whose cap read the deadline cuts'
    contains '(8843) a cap read the deadline cuts prints residual-cap=?' "$cut_cap" ' residual-cap=?'
    contains '(10260) a read the deadline cuts prints open=?' "$cut_cap" ' open=?'
    cut_cap="$(CUT_PY_FAIL=1 cut_tick)"
    cut_exit 'a tick whose cap read fails'
    not_contains '(8843) a failed cap read still leaves residual-cap= off' "$cut_cap" ' residual-cap='
    not_contains '(10260) a failed read leaves open= off' "$cut_cap" ' open='
    cut_rmq="$(CUT_RMQ=sleep TICK_DEADLINE_SEC=1 cut_tick)"
    cut_exit 'a tick whose release-queue read the deadline cuts'
    contains '(8843) a release-queue read the deadline cuts prints rm-queue=?' "$cut_rmq" ' rm-queue=?'
    cut_rmq="$(CUT_RMQ=fail cut_tick)"
    cut_exit 'a tick whose release-queue read fails'
    contains '(8843) a failed release-queue read still reads rm-queue=off' "$cut_rmq" ' rm-queue=off'
    cut_crf="$(CUT_CRF_SLEEP=1.5 TICK_CRFIRST_FLOOR_SEC=1 TICK_DEADLINE_SEC=2 cut_tick)"
    cut_exit 'a tick whose CI-release sweep the bound cuts'
    contains '(8843) a CI-release sweep the bound cuts prints crfirst=?' "$cut_crf" ' crfirst=?'
    cut_crf="$(CUT_LIMIT="$W/cut/limit" TICK_CRFIRST_FLOOR_SEC=50 cut_tick)"
    cut_exit 'a tick whose sweep gets its floor'
    contains '(8843) a sweep whose share of the time left is under its floor gets the floor' "limit=$(cat "$W/cut/limit")." 'limit=50.'
    contains '(8843) and prints its heads' "$cut_crf" ' crfirst=#3101:cheap-red:'
    cut_crf="$(CUT_CRF_FAIL=1 cut_tick)"
    cut_exit 'a tick whose sweep cannot read the pull request'
    contains '(14878) a sweep that cannot read a pull request prints crfirst=?' "$cut_crf" ' crfirst=?'
    cut_crf="$(STUB_PR_FAIL=1 cut_tick)"
    cut_exit 'a tick whose pr read fails'
    not_contains '(8843) a failed pr read leaves crfirst= off' "$cut_crf" 'crfirst='
    cut_rows="$(printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\\n' 3101 dependabot/pip/x-1.0 false app/dependabot false "$(iso_ago 20)" 0 deadbeef01 "$(iso_ago 20)" '')"
    cut_dep="$(cut_tick)"
    cut_exit 'a tick over a Dependabot PR'
    contains 'D11 a Dependabot PR keeps its CR-first row' "$cut_dep" ' crfirst=#3101:cheap-red:'
    contains 'D11 the same PR is named in dependabot=' "$cut_dep" ' dependabot=1:20m:20m:#3101 '
    rm -rf "$W/repo/.git" "$W/cut" "$W/cut-bin" "$W/handover/cut-chief.md"
else
    skip '(8843) cut-read rows: no timeout binary'
fi

help_out="$(bash "$SUT" --help 2>&1)"
help_cites="$(printf '%s\n' "$help_out" | grep -oE 'HIMMEL-[0-9]+|decision [0-9]+' | sort -u | tr '\n' ' ')"
if [ -n "$help_cites" ]; then
    fail "(9823) tick.sh --help cites a ticket key or decision number: $help_cites"
else
    pass '(9823) tick.sh --help cites no ticket key and no decision number'
fi
contains '(9823) tick.sh --help still prints the usage line' "$help_out" 'usage: tick.sh [--verbose]'
for help_field in 'fleet=<live>/<cap>' 'flakes=<rows>/<suites>' 'parked=<leg>' 'holds=<leg>' 'hreg=<n>/<n>/<n>' 'chains=UNWIRED:<k>' 'review=<date>' 'cadence=<name>' 'pool-stale=<n>' 'wt-orphans=<n|unknown>'; do
    contains "(9823) tick.sh --help still documents $help_field" "$help_out" "$help_field"
done
fi

if [ "$fails" -eq 0 ]; then
    printf '%s\n' 'PASS - test-tick-b.sh'
    exit 0
fi
printf 'FAIL - test-tick-b.sh (%s failure(s))\n' "$fails"
exit 1
