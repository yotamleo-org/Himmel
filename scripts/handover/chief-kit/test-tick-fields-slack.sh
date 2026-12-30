#!/usr/bin/env bash
# Promise: the tick reads capacity= from the FLEET line's slack= when it has one, caches per doc and bucket, and falls back to cap - live when it has none.
# Layer: shell suite, stub and real preflight. Nearest test: test-tick-fields.sh never feeds a slack= line. Seen failing: 16 rows red on the base tick.sh. Deterministic: scratch home, stub list, no network, no fixed wait.
# PLATFORM GUARD: the chief kit is Linux-only (pgrep, atq, konsole); this Bash 3.2 suite exercises that platform-specific script.
# shellcheck disable=SC2154,SC2016  # fails is set by the sourced fixture; stub bodies are written unexpanded
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/../../lib/portable-time.sh" || exit 1
if ! { [ -r "$HERE/tick-test-fixture.sh" ] && . "$HERE/tick-test-fixture.sh"; } 2>/dev/null; then
    printf 'FAIL - %s (tick-test-fixture.sh missing, unreadable or failing to load)\n' "$(basename "$0")"
    exit 1
fi
same() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (got '$2', want '$3')"; fi; }
export JIRA_PROJECT_KEY=HIMMEL
PNAME="$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir)"; PNAME="${PNAME%/*}"; PNAME="${PNAME##*/}"
SB="$(cd "$W" && pwd -P)/sb" || exit 1
mkdir -p "$SB"

if [ "$(uname -s)" = Darwin ]; then
    cat > "$W/bin/stat" <<'STUB'
#!/bin/sh
case "$1 $2" in
    '-c %Y') shift 2; exec /usr/bin/stat -f %m "$@" ;;
    '-L -c')
        if [ "$3" = '%n %s %z' ]; then
            shift 3
            exec /usr/bin/stat -L -f '%N %z %.9Fc' "$@"
        fi ;;
esac
exec /usr/bin/stat "$@"
STUB
    chmod +x "$W/bin/stat" || exit 1
fi

stub_tick() { STUB_FLEET_LINE="$1" TICK_LAUNCH_DIR="$W/no-launch-dir-slack" bash "$SUT" "${@:2}" 2>/dev/null; }
field() { printf '%s\n' "$1" | tr ' ' '\n' | grep "^$2=" | head -n 1; }

fl_line() { printf 'bank-preflight: FLEET native=%s claudex=0 openrouter=0 reserved=0 %stotal=%s' "$1" "$2" "$3"; }
t3w='t3=0 pending=0 ciwait=0 held=0 mode=active'

t="$(stub_tick "$(fl_line 30 "$t3w occupied=30/40 slack=10 " 30/40)")"
same 'T-slack stub: slack=10 gives capacity=UNDERFILLED:10' "$(field "$t" capacity)" 'capacity=UNDERFILLED:10'
same 'T-slack stub: ciwait= is printed' "$(field "$t" ciwait)" 'ciwait=0'
same 'T-slack stub: held= is printed' "$(field "$t" held)" 'held=0'
t="$(stub_tick "$(fl_line 30 "$t3w occupied=40/40 slack=0 " 40/40)")"
same 'T-slack stub: slack=0 gives capacity=ok' "$(field "$t" capacity)" 'capacity=ok'

t="$(stub_tick 'bank-preflight: FLEET native=30 claudex=0 openrouter=0 reserved=0 t3=? total=30/40')"
same 'T-unread-fallback control: slack= absent keeps cap - live' "$(field "$t" capacity)" 'capacity=UNDERFILLED:10'
same 'T-unread-fallback no ciwait= field' "$(field "$t" ciwait)" ''
same 'T-unread-fallback no held= field' "$(field "$t" held)" ''

gate_log="$W/chief-work/chain/ACME-9-N1-gate.launch.log"; : > "$gate_log"
t="$(STUB_FLEET_LINE="$(fl_line 30 "$t3w occupied=30/40 slack=5 " 30/40)" TICK_LAUNCH_DIR="$W/chief-work" bash "$SUT" 2>/dev/null)"
same 'T-gate control: a launch log younger than TICK_UNDERFILL_MIN gives capacity=ok' "$(field "$t" capacity)" 'capacity=ok'
portable_touch_ago 120 "$gate_log" || exit 1

WP="$(cd "$W" && pwd -P)" || exit 1
PDOC="$WP/handover/slack-pool.md"
{ printf '%s\n' '# chief' '' '## Live state'
  for n in 8001 8002; do printf 'pool-disposition: ACME-%s question decision 936 chief live proof owed (S 11-14 20:35Z re-read)\n' "$n"; done
  printf '%s\n' '' '## Results'; } > "$PDOC"
printf '# dropped from v1: 3 of 3 To Do (listed 3)\n' > "$W/pool3.rows"
for n in 8001 8002 8003; do printf 'LOCAL\tACME-%s\tMedium\tv1\trow %s\tfiles=f%s.sh\n' "$n" "$n" "$n" >> "$W/pool3.rows"; done
for n in 8001 8002 8003; do printf '# disposition ACME-%s listed LOCAL\n' "$n" >> "$W/pool3.rows"; done
TM="$WP/tick-mirror/HIMMEL"; mkdir -p "$TM"; TS="$W/tick-state"; mkdir -p "$TS"
cp "$W/pool3.rows" "$TS/tick-pool-$(printf '%s\n%s' "$PDOC" "$TM" | cksum | cut -d' ' -f1).rows"
pool_tick() { STUB_FLEET_LINE="$1" NEXT_DISPATCH_MIRROR="$TM" TICK_STATE_DIR="$TS" TICK_POOL_WAIT=0 TICK_POOL_MIN_SECS=99999 TICK_LAUNCH_DIR="$W/no-launch-dir-slack" bash "$SUT" --doc "$PDOC" 2>/dev/null; }
t="$(pool_tick "$(fl_line 30 "$t3w occupied=37/40 slack=3 " 30/40)")"
same 'T-supply slack=3 with one free row: capacity=UNDERFILLED:3' "$(field "$t" capacity)" 'capacity=UNDERFILLED:3'
same 'T-supply slack=3 with one free row: supply=SHORT:1' "$(field "$t" supply)" 'supply=SHORT:1'
t="$(pool_tick "$(fl_line 30 "$t3w occupied=40/40 slack=0 " 30/40)")"
same 'T-supply slack=0: capacity=ok' "$(field "$t" capacity)" 'capacity=ok'
same 'T-supply slack=0: no supply= field' "$(field "$t" supply)" ''

cat > "$W/repo/scripts/lib/usage-preflight.sh" <<'STUB'
#!/usr/bin/env bash
printf 'doc=%s manifest=%s\n' "${FLEET_LAUNCH_DOC:-unset}" "${FLEET_LAUNCH_MANIFEST:-unset}" > "$STUB_PF_ENV"
printf '%s\n' "${STUB_FLEET_LINE-bank-preflight: FLEET native=1 claudex=0 openrouter=0 reserved=0 total=1/8}" >&2
printf '%s\n' PROCEED
STUB
printf '#!/bin/sh\nprintf "doc=%%s manifest=%%s\\n" "${FLEET_LAUNCH_DOC:-unset}" "${FLEET_LAUNCH_MANIFEST:-unset}" > "$STUB_BUN_ENV"\nprintf "%%s\\n" "claudex funded measured 5h used=12%% free=88%%; weekly used=34%% free=66%%"\n' > "$W/bin/bun"
export STUB_PF_ENV="$W/pf.env" STUB_BUN_ENV="$W/bun.env"
sdoc="$W/handover/slack-loc.md"; sman="$W/handover/slack-loc.fleet.json"
printf '%s\n' '# chief' > "$sdoc"; printf '{"schema":1,"workers":[]}\n' > "$sman"
: > "$W/pf.env"; : > "$W/bun.env"
stub_tick "$(fl_line 30 "$t3w occupied=30/40 slack=10 " 30/40)" --doc "$sdoc" --workers-from "$sman" > /dev/null
same 'T-locators the preflight call sees both locators' "$(cat "$W/pf.env")" "doc=$sdoc manifest=$sman"
: > "$W/pf.env"
DOC='' stub_tick "$(fl_line 30 "$t3w occupied=30/40 slack=10 " 30/40)" --workers-from "$sman" > /dev/null
same 'T-locators no --doc: the preflight call sees neither' "$(cat "$W/pf.env")" "doc=unset manifest=unset"
if [ -s "$W/bun.env" ]; then same 'T-locators a later child of the tick sees neither' "$(cat "$W/bun.env")" "doc=unset manifest=unset"; else skip 'T-locators the later child (bun stub) was not run by this tick'; fi

mv "$W/repo/scripts/lib" "$W/repo/scripts/lib.stub"
ln -s "$HERE/../../lib" "$W/repo/scripts/lib"
[ -e "$W/repo/scripts/t3" ] || ln -s "$HERE/../../t3" "$W/repo/scripts/t3"
mkdir -p "$HOME/.himmel"
printf '{"policy":{"HIMMEL_FLEET_CAP":50}}\n' > "$HOME/.himmel/config.json"
printf '%s' '{"oauthAccount":{"accountUuid":"uuid-slack-test"}}' > "$HOME/.claude.json"
export HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_FLEET_SLOTS="$W/slots-slack" CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_CACHE="$W/bank.json"
export FLEET_PS_CMD="$W/slack-ps/ps" FLEET_PROC="$W/slack-ps/proc"
printf '#!/usr/bin/env bash\ncat "%s/slack-ps/ps.data"\n' "$W" > "$W/slack-ps.sh"
printf '#!/bin/sh\necho x >> "%s/tl.calls"\ncat "$TL_FILE"\n' "$W" > "$W/tl-stub.sh"
export THREAD_SLOTS_LIST="bash $W/tl-stub.sh"

s_bucket() {
    SBK="$SB/$1/$PNAME"; mkdir -p "$SBK"; SDOC="$SBK/chief.md"; SMAN="$SBK/chief.fleet.json"; SN=0
    printf '%s\n' '# chief' > "$SDOC"; : > "$SBK/threads.ndjson"; : > "$SBK/rows.ndjson"
    local i atts='{}'
    for ((i=1; i<=$3; i++)); do atts="$(jq -c --arg id "a$i" --arg d "$SBK/n$i.md" '. + {($id): {attempt_id: $id, phase: "launched", doc: $d, initial_marker: ""}}' <<< "$atts")"; done
    jq -n --argjson a "$atts" --argjson t "$2" '{schema: 1, family: "fam", mode: "active", generation: 1, target: $t, updated: "2026-12-11T00:00:00Z", reason: "t", attempts: $a}' > "$SBK/fleet-control.json"
    s_manifest
}
s_manifest() { jq -s --arg a "$SBK/fleet-control.json" '{schema: 1, workers: ., control: {family: "fam", anchor: $a}}' "$SBK/rows.ndjson" > "$SMAN"; }
s_t3() {
    SN=$((SN+1)); local d="$SBK/HIMMEL-$((400+SN))-N$((400+SN))-worker.md"
    printf -- '---\ndescription: s\n---\n' > "$d"; [ -z "${3:-}" ] || printf -- '%s\n' "$3" >> "$d"
    jq -nc --arg d "$d" --arg t "$1" --arg l "N$((400+SN))" '{doc: $d, label: $l, lane: "t3"} + (if $t == "pending" then {t3_thread: "pending"} else {t3_thread: $t} end)' >> "$SBK/rows.ndjson"
    [ "$1" = pending ] || jq -nc --arg id "$1" --arg st "$2" --arg title "HIMMEL-$((400+SN)) w" \
        '{threadId: $id, title: $title, state: $st, waitingOn: (if $st == "waiting" then "reply" else null end), latestRunId: "r", pullRequests: (if $st == "waiting" then 1 else 0 end), backgroundTasks: 0, createdAt: "2026-12-11T10:00:00Z"}' >> "$SBK/threads.ndjson"
}
s_done() { s_manifest; jq -s '{threads: .}' "$SBK/threads.ndjson" > "$SBK/tl.json"; }
s_ps() {
    local i; mkdir -p "$W/slack-ps/proc"; : > "$W/slack-ps/ps.data"
    for ((i=1; i<=$1; i++)); do echo "$((9100+i)) --model claude-opus-5 -n HIMMEL-t$((2000+i))-worker load doc" >> "$W/slack-ps/ps.data"; mkdir -p "$W/slack-ps/proc/$((9100+i))"; printf claude > "$W/slack-ps/proc/$((9100+i))/comm"; done
    cp "$W/slack-ps.sh" "$W/slack-ps/ps"; chmod +x "$W/slack-ps/ps"
}
real_tick() { REPO="$W/repo" TL_FILE="$SBK/tl.json" HIMMEL_FLEET_CAP=50 TICK_LAUNCH_DIR="$W/no-launch-dir-slack" bash "$SUT" --doc "$SDOC" --workers-from "$SMAN" 2>/dev/null; }

s_bucket full 40 30; for i in 1 2 3 4 5 6 7 8 9 10; do s_t3 "r$i" running; done; s_done; s_ps 30
t="$(real_tick)"
same 'T-slack real preflight: 30 native and 10 running T3 rows give capacity=ok' "$(field "$t" capacity)" 'capacity=ok'
s_bucket under 40 22; for i in 1 2 3 4 5 6 7 8; do s_t3 "r$i" running; done; for i in 1 2 3 4 5 6 7 8; do s_t3 "w$i" waiting '- 10:00 READY 7 abc'; done; s_done; s_ps 22
t="$(real_tick)"
same 'T-slack real preflight: 22 native, 8 running and 8 ci-wait T3 rows give UNDERFILLED:10' "$(field "$t" capacity)" 'capacity=UNDERFILLED:10'
same 'T-slack real preflight: ciwait=8' "$(field "$t" ciwait)" 'ciwait=8'
same 'T-slack real preflight: held=0' "$(field "$t" held)" 'held=0'
same 'T-display with locators the tick prints fleet=<n>/40 and no policy-cap note' "$(field "$t" fleet)" 'fleet=30/40'
tn="$(DOC='' REPO="$W/repo" TL_FILE="$SBK/tl.json" HIMMEL_FLEET_CAP=50 TICK_LAUNCH_DIR="$W/no-launch-dir-slack" bash "$SUT" --workers-from "$SMAN" 2>/dev/null)"
same 'T-display without locators the same fixture prints the policy-cap note' "$(field "$tn" fleet)" 'fleet=22/40(policy-cap=50)'

export TICK_FLEET_CENSUS_TTL=240
rm -f "$W/tl.calls" "$W"/state/tick-fleet-census-*
t="$(real_tick)"; calls1="$(wc -l < "$W/tl.calls" | tr -d ' ')"
t="$(real_tick)"; calls2="$(wc -l < "$W/tl.calls" | tr -d ' ')"
same 'T-cache an unchanged bucket hits: no second list call' "$calls2" "$calls1"
s_t3 pending - ; s_done
t="$(real_tick)"
same 'T-cache a pending row added to the manifest misses and prints the new capacity' "$(field "$t" capacity)" 'capacity=UNDERFILLED:9'
same 'T-cache the miss made a new list call' "$(wc -l < "$W/tl.calls" | tr -d ' ')" "$((calls1 + 1))"
first_cap="$(field "$t" capacity)"
s_bucket second 40 30; for i in 1 2 3 4 5 6 7 8 9 10; do s_t3 "r$i" running; done; s_done; s_ps 30
t="$(real_tick)"
same 'T-cache a second doc never reads the first doc line' "$(field "$t" capacity)" 'capacity=ok'
same 'T-cache the first doc line was UNDERFILLED' "$first_cap" 'capacity=UNDERFILLED:9'
jq '.target = 45' "$SBK/fleet-control.json" > "$SBK/fc.tmp" && mv "$SBK/fc.tmp" "$SBK/fleet-control.json"
t="$(real_tick)"
same 'T-cache a changed fleet-control.json target misses and prints the new capacity' "$(field "$t" capacity)" 'capacity=UNDERFILLED:5'
jq '.target = 40' "$SBK/fleet-control.json" > "$SBK/fc.tmp" && mv "$SBK/fc.tmp" "$SBK/fleet-control.json"
amb_tick() { REPO="$W/repo" TL_FILE="${1%/*}/tl.json" HIMMEL_FLEET_CAP=50 TICK_LAUNCH_DIR="$W/no-launch-dir-slack" FLEET_LAUNCH_DOC="$1" FLEET_LAUNCH_MANIFEST="${1%.md}.fleet.json" bash "$SUT" 2>/dev/null; }
rm -f "$W"/state/tick-fleet-census-*
amb_tick "$SB/under/$PNAME/chief.md" > /dev/null
t="$(amb_tick "$SDOC")"
same 'T-cache without locators an ambient launch doc never reads another doc line' "$(field "$t" capacity)" 'capacity=ok'
calls1="$(wc -l < "$W/tl.calls" | tr -d ' ')"; amb_tick "$SDOC" > /dev/null
same 'T-cache without locators an ambient launch doc is never served from the cache' "$(wc -l < "$W/tl.calls" | tr -d ' ')" "$((calls1 + 1))"
export TICK_FLEET_CENSUS_TTL=0

echo "test-tick-fields-slack: $fails failure(s)"
[ "$fails" -eq 0 ]
