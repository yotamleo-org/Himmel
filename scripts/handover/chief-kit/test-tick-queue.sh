#!/usr/bin/env bash
# PLATFORM GUARD: The chief kit is Linux-only
# (pgrep, atq, flock and stat -c); this Bash suite exercises that platform-specific script.
# test-tick-queue.sh — the tick's pool snapshot read carries --queue, tick.sh
# --emit-fp prints the snapshot's ranked queue lines (or one `unavailable` head) after
# board-fp=, and board_fp folds the head and each line's n, key, priority and state, never its
# title. A skeleton copy of the kit runs the real tick.sh beside a stub next-dispatchable.sh, so
# no real reader, Jira or GitHub read runs. Every seeded snapshot comes from the shared fixture
# fixtures/queue-lines/expected.txt.
#
# Run: bash scripts/handover/chief-kit/test-tick-queue.sh
# shellcheck disable=SC2154  # fails is set by the sourced tick-test-fixture.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../../lib/canon-path.sh
. "$HERE/../../lib/canon-path.sh" || exit 1
if ! { [ -r "$HERE/tick-test-fixture.sh" ] && . "$HERE/tick-test-fixture.sh"; } 2>/dev/null; then
    printf 'FAIL - %s (tick-test-fixture.sh missing, unreadable or failing to load)\n' "$(basename "$0")"
    exit 1
fi
export HIMMEL_SUITE_SEMAPHORE_DIR="$W/suite-semaphore"
unset TICK_NO_SCAN
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2' got '$3')"; fi; }
KP=HIMMEL
TAB=$'\t'
. "$HERE/testlib-kp-fixtures.sh"
QF="$W/queue-lines"
kp_materialize "$HERE/fixtures/queue-lines" "$QF" "$KP"

tq="$W/tq"; kit="$tq/scripts/handover/chief-kit"
mkdir -p "$kit" "$tq/mirror/$KP" "$tq/state"
for f in "$HERE"/*; do ln -s "$f" "$kit/${f##*/}"; done
for f in "$HERE"/../*; do [ "${f##*/}" = chief-kit ] || ln -s "$f" "$tq/scripts/handover/${f##*/}"; done
for f in "$HERE"/../../*; do [ "${f##*/}" = handover ] || ln -s "$f" "$tq/scripts/${f##*/}"; done
rm -f "$kit/next-dispatchable.sh"
# shellcheck disable=SC2016  # the stub expands its own variables
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" --- >> "$TQ_ARGS"\nprintf "%%s\\n" "${NEXT_DISPATCH_DEADLINE:-unset}" > "$TQ_ARGS.deadline"\nsleep "${TQ_SLEEP:-0}"\ncat "$TQ_ROWS"\n' > "$kit/next-dispatchable.sh"
cp -RP "$W/repo" "$tq/repo"
TM="$tq/mirror/$KP" TS="$tq/state"
TQDOC="$W/handover/tq-chief.md"
cp "$QF/chief-doc.md" "$TQDOC"
export TQ_ARGS="$tq/args.log" TQ_ROWS="$tq/rows.txt"
: > "$TQ_ARGS"; cp "$QF/expected.txt" "$TQ_ROWS"
base="$TS/tick-pool-$(printf '%s\n%s' "$(canon_path_partial "$TQDOC")" "$TM" | cksum | cut -d' ' -f1)"

tick_q() {
    env -u WORKERS_FROM NEXT_DISPATCH_MIRROR="$TM" TICK_STATE_DIR="$TS" REPO="$tq/repo" TICK_POOL_WAIT="${TQ_WAIT:-0}" \
        TICK_POOL_MIN_SECS="${TQ_MIN:-99999}" TOKEN='' bash "$kit/tick.sh" --doc "$TQDOC" "$@" 2>/dev/null
}
settle() { for l in "$TS"/tick-pool-*.lock; do [ ! -e "$l" ] || flock -w 60 "$l" true; done; }
after_fp() { printf '%s\n' "$1" | sed -n '/^board-fp=/,$p' | tail -n +2; }
fp_of() { printf '%s\n' "$1" | sed -n 's/^board-fp=//p'; }
board_of() { printf '%s\n' "$1" | grep -m1 '^TICK ' | grep -oE '(^| )board=[^ ]*' | tr -d ' '; }
tick_rest() { printf '%s\n' "$1" | grep -m1 '^TICK ' | sed -E 's/(^| )(board|orphans-wip-age)=[^ ]*//g'; }
launches() { awk '$0 == "---" { n += hit; hit = 0; next } $0 == "--dispositions" { hit = 1 } END { print n + 0 }' "$TQ_ARGS"; }
seed() { cp "$1" "$base.rows"; }

seed "$QF/expected.txt"
t1="$(tick_q --emit-fp)"
check 'T1 RED: --emit-fp prints the queue lines verbatim after board-fp=' "$(cat "$QF/expected.txt")" "$(after_fp "$t1")"
fp1="$(fp_of "$t1")"

printf '{\n  "freshness": {\n    "board_fp": "%s"\n  }\n}\n' "$fp1" > "${TQDOC%.md}.board.json"
t2ok="$(tick_q)"
check 'T2 control: the board holding the current board_fp reads board=ok' 'board=ok' "$(board_of "$t2ok")"
variant() {
    sed "$2" "$QF/expected.txt" > "$tq/variant.txt"
    seed "$tq/variant.txt"
    local e t
    e="$(tick_q --emit-fp)"; t="$(tick_q)"
    if [ "$(fp_of "$e")" != "$fp1" ]; then pass "T2 RED: $1 moves board-fp"; else fail "T2 RED: $1 moves board-fp (still $fp1)"; fi
    case "$(board_of "$t")" in board=STALE:*) pass "T2: $1 turns board= STALE" ;; *) fail "T2: $1 turns board= STALE (got '$(board_of "$t")')" ;; esac
    check "T2: $1 leaves every other TICK field as it was" "$(tick_rest "$t2ok")" "$(tick_rest "$t")"
}
variant 'a changed priority' "s/${TAB}${KP}-104${TAB}Highest${TAB}/${TAB}${KP}-104${TAB}Low${TAB}/"
variant 'a state flipped to in-flight' "s/${TAB}${KP}-104${TAB}Highest${TAB}incoming${TAB}/${TAB}${KP}-104${TAB}Highest${TAB}in-flight${TAB}/"
variant 'two swapped numbers' "s/^# queue${TAB}1${TAB}${KP}-103/# queue${TAB}2${TAB}${KP}-103/; s/^# queue${TAB}2${TAB}${KP}-104/# queue${TAB}1${TAB}${KP}-104/"
variant 'a changed pline' "s/pline=59e73a8a/pline=00000000/"
variant 'a changed doc' "s/doc=chief-doc/doc=other-chief/"
sed "s/${TAB}q highest\$/${TAB}q highest renamed/" "$QF/expected.txt" > "$tq/variant.txt"
seed "$tq/variant.txt"
check 'T2: a title-only change leaves board-fp unchanged' "$fp1" "$(fp_of "$(tick_q --emit-fp)")"
check 'T2: a title-only change leaves board=ok' 'board=ok' "$(board_of "$(tick_q)")"
rm -f "${TQDOC%.md}.board.json"

seed "$QF/expected.txt"; touch -d '10 seconds ago' "$base.rows"  # gnu-ok: chief kit is Linux-only
check 'T3: a stale snapshot reads unavailable snapshot-stale' "# queue-head${TAB}unavailable${TAB}snapshot-stale" "$(TICK_POOL_TTL=1 tick_q --emit-fp | sed -n '/^board-fp=/,$p' | tail -n +2)"

printf '# disposition %s-104 listed LOCAL\n# disposition %s-103 in-flight owned by the --owners list\nLOCAL\t%s-104\tHighest\tv9\tq highest\tfiles=scripts/lib/q104.sh\n' "$KP" "$KP" "$KP" > "$tq/dispo.txt"
cat "$tq/dispo.txt" "$QF/expected.txt" > "$tq/dispo-queue.txt"
t4_plain="$(DOC='' bash "$kit/tick.sh" --pool-dispositions --doc "$TQDOC" < "$tq/dispo.txt" 2>/dev/null)"
contains 'T4 control: the reading without queue lines lists the dispatchable row' "$t4_plain" '# pool-dispatchable '"${KP}"'-104'
check 'T4: --pool-dispositions ignores the queue lines' "$t4_plain" \
    "$(DOC='' bash "$kit/tick.sh" --pool-dispositions --doc "$TQDOC" < "$tq/dispo-queue.txt" 2>/dev/null)"

printf '# gh-stall GH-STALL main graphql next-dispatchable stall 2026-12-02T00:00:00Z\n' > "$tq/stall.txt"; seed "$tq/stall.txt"
check 'T5: a gh-stall snapshot reads unavailable paused' "# queue-head${TAB}unavailable${TAB}paused" "$(after_fp "$(tick_q --emit-fp)")"
printf '# quota-pause QUOTA-PAUSE main graphql next-dispatchable 2026-12-02T00:00:00Z\n' > "$tq/pause.txt"; seed "$tq/pause.txt"
check 'T5: a quota-pause snapshot reads unavailable paused' "# queue-head${TAB}unavailable${TAB}paused" "$(after_fp "$(tick_q --emit-fp)")"

seed "$tq/dispo.txt"
check 'T6: a snapshot with no queue head reads unavailable no-queue' "# queue-head${TAB}unavailable${TAB}no-queue" "$(after_fp "$(tick_q --emit-fp)")"

check 'T7: no --doc reads unavailable no-doc' "# queue-head${TAB}unavailable${TAB}no-doc" \
    "$(after_fp "$(env -u WORKERS_FROM DOC='' NEXT_DISPATCH_MIRROR="$TM" TICK_STATE_DIR="$TS" REPO="$tq/repo" TOKEN='' bash "$kit/tick.sh" --emit-fp 2>/dev/null)")"
check 'T7: a missing mirror reads unavailable no-mirror' "# queue-head${TAB}unavailable${TAB}no-mirror" \
    "$(after_fp "$(env -u WORKERS_FROM NEXT_DISPATCH_MIRROR="$tq/no-such-mirror" TICK_STATE_DIR="$TS" REPO="$tq/repo" TOKEN='' bash "$kit/tick.sh" --doc "$TQDOC" --emit-fp 2>/dev/null)")"

seed "$QF/expected.txt"
check 'T8: a tick without --emit-fp prints no queue line' 0 "$(tick_q | grep -c -E "^# queue(-head)?${TAB}")"

rm -f "$base".*; : > "$TQ_ARGS"
t9="$(TQ_SLEEP=2 TQ_MIN=600 tick_q --emit-fp)"
settle
check 'T9: with no snapshot the queue reads unavailable no-snapshot' "# queue-head${TAB}unavailable${TAB}no-snapshot" "$(after_fp "$t9")"
check 'T9: the tick launched one snapshot' 1 "$(launches)"

t11="$(awk '$0 == "---" { if (pool) exit; out = ""; prev = ""; next } $0 == "--dispositions" { pool = 1 } { v = prev == "--doc" ? "<doc>" : prev == "--owners" ? "<keys>" : $0; out = out (out == "" ? "" : " ") v; prev = $0 } END { print out }' "$TQ_ARGS")"
check 'T11: the snapshot read gets the argument set tick-args.txt records' "$(cat "$QF/tick-args.txt")" "$t11"
check 'T12 RED: the snapshot read gets a deadline under the 300 s cap, so it cuts itself and writes rows' 270 "$(cat "$TQ_ARGS.deadline" 2>/dev/null)"

check 'T10 control: the launched snapshot wrote its fingerprint' 1 "$([ -s "$base.fp" ] && echo 1 || echo 0)"
touch -d '20 minutes ago' "$base.rows"  # gnu-ok: chief kit is Linux-only
TQ_MIN=600 tick_q > /dev/null; settle
check 'T10 control: an unchanged fingerprint past the floor is re-touched, no launch' 1 "$(launches)"
sed 's/|queue=1$//' "$base.fp" > "$base.fp.old" && mv "$base.fp.old" "$base.fp"
touch -d '20 minutes ago' "$base.rows"  # gnu-ok: chief kit is Linux-only
TQ_MIN=600 tick_q > /dev/null; settle
check 'T10: a pre-upgrade fingerprint launches a new snapshot' 2 "$(launches)"

rm -f "$base".*
mkdir -p "$tq/cap-shim"
# shellcheck disable=SC2016  # the shim expands its own arguments
printf '#!/usr/bin/env bash\n[ "$3" != 300 ] || set -- -k 2 1 "${@:4}"\nexec %q "$@"\n' "$(command -v timeout)" > "$tq/cap-shim/timeout"
chmod +x "$tq/cap-shim/timeout"
t13="$(PATH="$tq/cap-shim:$PATH" TQ_SLEEP=5 TQ_MIN=600 TQ_WAIT=15 tick_q --emit-fp)"
settle
check 'T13 RED: a pass killed at its cap leaves a pool-timeout row' '# pool-timeout POOL-TIMEOUT next-dispatchable ran past cap=300s' "$(head -n 1 "$base.rows" 2>/dev/null | cut -d' ' -f1-7)"
check 'T13: the capped pass writes no rows of its own' 1 "$(wc -l < "$base.rows" 2>/dev/null | tr -d ' ')"
check 'T13: the capped pass leaves a fingerprint no input matches, so the next tick past the floor retries' timeout "$(cat "$base.fp" 2>/dev/null)"
check 'T13: the tick that waited reads the capped snapshot as unavailable timeout' "# queue-head${TAB}unavailable${TAB}timeout" "$(after_fp "$t13")"
check 'T13: the timeout row counts nothing' 1 "$(tick_q | grep -c -E '^TICK .* pool=\? ')"
rm -f "$base".*

NEXT_DISPATCH_DEADLINE=40 TQ_MIN=600 tick_q > /dev/null; settle
check 'T14 RED: a smaller caller deadline reaches the snapshot read unchanged' 40 "$(cat "$TQ_ARGS.deadline" 2>/dev/null)"
rm -f "$base".*
NEXT_DISPATCH_DEADLINE=400 TQ_MIN=600 tick_q > /dev/null; settle
check 'T14: a caller deadline over the cap is cut to 270' 270 "$(cat "$TQ_ARGS.deadline" 2>/dev/null)"
rm -f "$base".*

# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\nm=pool; case " $* " in *" --resume-only "*) m=resume ;; esac\necho "start $m" >> "$TQ_ARGS.order"\nsleep 2\necho "end $m" >> "$TQ_ARGS.order"\ncat "$TQ_ROWS"\n' > "$kit/next-dispatchable.sh"
order() { tr '\n' ' ' < "$TQ_ARGS.order" | sed 's/ $//'; }
rm -f "$base".* "$TS"/tick-resume-*; : > "$TQ_ARGS.order"
TICK_SECTION_WAIT=0 TQ_WAIT=60 TQ_MIN=600 tick_q > /dev/null || fail 'T15: tick failed'
for l in "$TS"/tick-{pool,resume}-*.lock; do
    [ ! -e "$l" ] || flock -w 60 "$l" true || fail 'T15: scan did not finish'
done
t15="$(order)"
case "$t15" in
    'start resume end resume start pool end pool'|'start pool end pool start resume end resume')
        pass 'T15 RED: the resume scan and the pool scan never run at the same time' ;;
    *) fail "T15: overlapping or missing scans ($t15)" ;;
esac

rm -f "$base".* "$TS"/tick-resume-*; : > "$TQ_ARGS.order"; seed "$QF/expected.txt"
t16="$(TICK_NO_SCAN=1 TQ_WAIT=60 TQ_MIN=0 tick_q --emit-fp)" || fail 'T16: tick failed'
sleep 1
for l in "$TS"/tick-{pool,resume}-*.lock; do
    [ ! -e "$l" ] || flock -w 60 "$l" true || fail 'T16: scan did not finish'
done
check 'T16 RED: TICK_NO_SCAN=1 starts no scan' '' "$(order)"
check 'T16: and still serves the last snapshot' "$(cat "$QF/expected.txt")" "$(after_fp "$t16")"
rm -f "$base".*

printf '\n%d failure(s)\n' "$fails"
[ "$fails" -eq 0 ]
