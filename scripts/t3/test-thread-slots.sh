#!/usr/bin/env bash
# Promise: every T3 row and unbound thread gets exactly one class; an unplaced row holds its slot; an unreadable list is never zero.
# Layer: fixture suite on thread-slots.sh with a stub thread list. Nearest test: test-waiting-threads.sh classifies waiting threads, never slot holders, so it cannot hold this promise.
# Seen failing: 57 rows red with the script absent. Deterministic: scratch buckets and a stub list, no network, no fixed wait, same from a worktree.
set -u
export JIRA_PROJECT_KEY=ACME
unset HIMMEL_T3_CHIEF_TITLES THREAD_SLOTS_LIST T3_SEND_PROJECT
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO="$(cd "$HERE/../.." && pwd -P)"
SUT="$HERE/thread-slots.sh"
T="$(mktemp -d -t thread-slots-test.XXXXXX)" || exit 1
trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); echo "ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL $1"; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want: $2 | got: $3)"; fi; }

PNAME="$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir)"; PNAME="${PNAME%/*}"; PNAME="${PNAME##*/}"
B="$T/b/$PNAME"
mkdir -p "$B" "$T/bin"
printf '#!/bin/sh\necho "$*" >> "%s/gh.calls"\n' "$T" > "$T/bin/gh"; chmod +x "$T/bin/gh"
cat > "$T/list-stub.sh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "${T3_SEND_PROJECT:-}" >> "$STUB_ENVLOG"
[ -z "${STUB_SLEEP:-}" ] || sleep "$STUB_SLEEP"
[ "${STUB_RC:-0}" = 0 ] || exit "$STUB_RC"
cat "$STUB_LIST"
STUB
export THREAD_SLOTS_LIST="bash $T/list-stub.sh" STUB_LIST="$T/list.json" STUB_ENVLOG="$T/env.log"
export PATH="$T/bin:$PATH"

N=0
reset() {
    rm -rf "$B"; mkdir -p "$B"
    : > "$T/threads.ndjson"; : > "$T/rows.ndjson"; : > "$T/env.log"; rm -f "$T/gh.calls"
    TOMBS='[]'; N=0
    unset STUB_RC STUB_SLEEP
}
th() {
    jq -nc --arg id "$1" --arg st "$2" --arg wo "$3" --arg run "$4" --arg title "$5" --argjson pr "${6:-0}" --argjson bg "${7:-0}" --arg cr "${8:-2026-12-11T10:00:00Z}" \
        '{threadId: $id, title: $title, state: $st, waitingOn: (if $wo == "-" then null else $wo end), latestRunId: (if $run == "-" then null else $run end),
          pullRequests: $pr, backgroundTasks: $bg, createdAt: $cr}' >> "$T/threads.ndjson"
}
row() {
    N=$((N+1))
    local doc="$B/ACME-$((100+N))-N$((100+N))-worker.md"
    printf -- '---\ndescription: fixture\n---\n' > "$doc"
    [ -z "${3:-}" ] || printf -- '%s\n' "$3" >> "$doc"
    jq -nc --arg d "$doc" --arg l "$1" --arg t "$2" '{doc: $d, label: $l, lane: "t3", registration: "ok"} + (if $t == "-" then {} else {t3_thread: $t} end)' >> "$T/rows.ndjson"
    ROWDOC="$doc"
}
build() {
    jq -s --argjson tomb "$TOMBS" '{control: {}, workers: ., t3_tombstones: $tomb}' "$T/rows.ndjson" > "$B/chief.fleet.json"
    jq -s '{threads: .}' "$T/threads.ndjson" > "$T/list.json"
}
slots() { build; bash "$SUT" --bucket "$B" > "$T/out" 2>"$T/err"; RC=$?; }
cls() { awk -F'\t' -v id="$1" '$4 == id { print $1 }' "$T/out" | tr '\n' ',' | sed 's/,$//'; }
total() { grep '^slots ' "$T/out"; }
ledger() { printf '%s\n' "$1" >> "$B/fill-ledger.jsonl"; }
open_run() { ledger '{"run_id":"ab12cd34ef56","ts":1}'; ledger "{\"run_id\":\"ab12cd34ef56\",\"key\":\"$1\",\"label\":\"$2\",\"ts\":2}"; }

reset
th a1 running - r1 'ACME-101 a'; row N101 a1
th a2 waiting - - 'ACME-102 b'; row N102 a2
th a3 blocked - r3 'ACME-103 c'; row N103 a3
th a4 waiting reply r4 'ACME-104 d' 1; row N104 a4 '- 10:00 READY 7 abc'
th a5 waiting reply r5 'ACME-105 e' 1; row N105 a5 '- 10:00 BLOCKED needs a ruling'
th a6 waiting reply r6 'ACME-106 f' 1; row N106 a6 '- 10:00 PARKED-BANK'
th a7 waiting reply r7 'ACME-107 g' 1; row N107 a7 '- 10:00 LIVE QUESTION which base?'
th a8 waiting reply r8 'ACME-108 h' 0; row N108 a8
th a9 settled - r9 'ACME-109 i'; row N109 a9
th a10 running - r10 'ACME-110 j'; row N110 a10; TOMBS='[{"thread":"a10","reason":"x","at":"t"}]'
th a11 waiting reply r11 'ACME-111 k'; row N111 a11 '- 10:00 WRAPPED done'
row N112 pending
th a13 waiting reply r13 'ACME-113 m' 1 1; row N113 a13 '- 10:00 READY 7 abc'
slots
eq "TS-classify rc" 0 "$RC"
eq "TS-classify running" occupied "$(cls a1)"
eq "TS-classify first run not started" occupied "$(cls a2)"
eq "TS-classify blocked" held "$(cls a3)"
eq "TS-classify READY" ci-wait "$(cls a4)"
eq "TS-classify BLOCKED" held "$(cls a5)"
eq "TS-classify PARKED-BANK" held "$(cls a6)"
eq "TS-classify live question" held "$(cls a7)"
eq "TS-classify no pr no marker" idle "$(cls a8)"
eq "TS-classify settled" free "$(cls a9)"
eq "TS-classify tombstoned" free "$(cls a10)"
eq "TS-classify WRAPPED" free "$(cls a11)"
eq "TS-classify pending row" occupied/pending "$(awk -F'\t' '$4 == "-" { print $1 "/" $6 }' "$T/out")"
eq "TS-classify READY with a background task" ci-wait "$(cls a13)"
eq "TS-classify total" "slots t3=2 pending=1 ciwait=2 held=4 idle=1" "$(total)"
eq "TS-classify one row per class cell" 13 "$(grep -vc '^slots ' "$T/out")"

reset
th c1 waiting thread r1 'ACME-101 a' 0; row N101 c1
th c2 waiting reply r2 'ACME-102 b' 0 2; row N102 c2
th c3 waiting thread r3 'ACME-103 c' 0; row N103 c3 '- 10:00 BLOCKED x'
th c4 waiting reply r4 'ACME-104 d' 0 2; row N104 c4 '- 10:00 BLOCKED x'
th c5 waiting thread r5 'ACME-105 e' 0; row N105 c5 '- 10:00 READY 7 abc'
th c6 waiting reply r6 'ACME-106 f' 0 2; row N106 c6 '- 10:00 READY 7 abc'
slots
eq "TS-childwait waitingOn thread is occupied" occupied "$(cls c1)"
eq "TS-childwait background tasks is occupied" occupied "$(cls c2)"
eq "TS-childwait BLOCKED wins (thread)" held "$(cls c3)"
eq "TS-childwait BLOCKED wins (tasks)" held "$(cls c4)"
eq "TS-childwait READY wins (thread)" ci-wait "$(cls c5)"
eq "TS-childwait READY wins (tasks)" ci-wait "$(cls c6)"

reset
th q1 waiting reply r1 'ACME-101 a' 1; row N101 q1 '- 10:00 LIVE JUDGE-REQUEST 7 abc123'
th q2 waiting reply r2 'ACME-102 b' 1; row N102 q2 '- 10:00 LIVE PUSH-REQUEST 7 abc123'
slots
eq "TS-request judge request is ci-wait" ci-wait "$(cls q1)"
eq "TS-request push request is ci-wait" ci-wait "$(cls q2)"

reset
th m1 waiting reply r1 'ACME-101 a' 1; row N101 m1 '- 10:00 READY 7 abc'
th m2 waiting reply r2 'ACME-102 b' 1; row N102 m2 '- 10:00 READY 7 abc
- 10:30 LIVE tests are running'
slots
eq "TS-marker READY is ci-wait" ci-wait "$(cls m1)"
eq "TS-marker a newer plain LIVE line fails closed" occupied "$(cls m2)"
eq "TS-marker no gh call" "" "$(cat "$T/gh.calls" 2>/dev/null)"

reset
th p1 running - r1 'ACME-1 build [fill:ab12cd34:w1]'; row w1 pending
open_run ACME-1 w1
slots
eq "TS-pair thread counts once as occupied" occupied "$(cls p1)"
eq "TS-pair total" "slots t3=1 pending=0 ciwait=0 held=0 idle=0" "$(total)"
eq "TS-pair one row" 1 "$(grep -vc '^slots ' "$T/out")"

reset
th d1 running - r1 'ACME-1-N1 slug [fill:ab12cd34:N1]' 0 0 2026-12-11T10:00:00Z
th d2 running - r2 'ACME-1-N1 slug [fill:ab12cd34:N1]' 0 0 2026-12-11T10:01:00Z
row N1 pending
open_run ACME-1 N1
slots
eq "TS-dup older thread pairs" occupied "$(cls d1)"
eq "TS-dup newer thread is unbound" unbound "$(cls d2)"
eq "TS-dup total" "slots t3=2 pending=0 ciwait=0 held=0 idle=0" "$(total)"
eq "TS-dup both rows carry the key" "ACME-1,ACME-1" "$(awk -F'\t' '$4 ~ /^d[12]$/ { print $5 }' "$T/out" | tr '\n' ',' | sed 's/,$//')"

reset
th p1 running - r1 'ACME-1 build [fill:ab12cd34:w1]'; row w1 pending
open_run ACME-1 w1
ledger '{"run_id":"ab12cd34ef56","state":"attached","ts":3}'
slots
eq "TS-pair a closed run does not pair" "unbound" "$(cls p1)"
eq "TS-pair a closed run leaves the row pending" "slots t3=1 pending=1 ciwait=0 held=0 idle=0" "$(total)"

reset
th u1 running - r1 'ACME-2 hand launch'
th u2 running - r2 'ACME-3 b'; row w1 u2
th u3 running - r3 'ACME-4 b [fill:ab12cd34:w1]'
open_run ACME-3 w1
slots
eq "TS-unbound hand launch" unbound "$(cls u1)"
eq "TS-unbound a token that matches no pending row" unbound "$(cls u3)"

reset
th h1 running - r1 'ACME-1 critic review'
th h2 running - r2 'ACME-1 judge verdict'
th h3 running - r3 'ACME-1 signer'
th h4 running - r4 'build with no ticket'
th h5 running - r5 'WIDGET-3 build'
th h6 running - r6 'ACME-3 build'
slots
eq "TS-helper critic is unbound" unbound "$(cls h1)"
eq "TS-helper judge is unbound" unbound "$(cls h2)"
eq "TS-helper signer is unbound" unbound "$(cls h3)"
eq "TS-helper no key gives no row" "" "$(cls h4)"
eq "TS-helper another project's key gives no row" "" "$(cls h5)"
eq "TS-helper the project key is unbound" unbound "$(cls h6)"
JIRA_PROJECT_KEY=WIDGET slots
eq "TS-helper with JIRA_PROJECT_KEY=WIDGET the WIDGET thread is unbound" unbound "$(cls h5)"
eq "TS-helper with JIRA_PROJECT_KEY=WIDGET an ACME thread gives no row" "" "$(cls h6)"

reset
th f1 waiting reply r1 'ACME-101 a' 1; row N101 f1 '- 10:00 LIVE working'
th f2 waiting reply r2 'ACME-102 b' 1; row N102 f2 '- 10:00 READY 7 abc'; rm -f "$ROWDOC"
row N103 gone
slots
eq "TS-failclosed open PR with a plain LIVE marker" occupied "$(cls f1)"
eq "TS-failclosed an unreadable doc" occupied "$(cls f2)"
eq "TS-failclosed a bound id the list lacks is occupied" occupied "$(cls gone)"
eq "TS-failclosed the absent row says so" absent "$(awk -F'\t' '$4 == "gone" { print $6 }' "$T/out")"

reset
th k1 running - r1 'ACME-5 builder-chief'
th k2 running - r2 'ACME-5 builder-Console'
th k4 running - r4 'Sub-chief 9 ACME-5'
th k5 running - r5 'subchief ACME-5'
th k6 running - r6 'lane-chief ACME-5 template'
th k7 running - r7 'ACME-5 lane-chief template'
th k8 running - r8 'ACME-5-N5 lane-chief-template [fill:ab12cd34:N5]' 0 0 2026-12-11T10:00:00Z
th k9 running - r9 'ACME-5-N5 lane-chief-template [fill:ab12cd34:N5]' 0 0 2026-12-11T10:01:00Z
row N5 pending
open_run ACME-5 N5
slots
eq "TS-chief -chief" "" "$(cls k1)"
eq "TS-chief -Console" "" "$(cls k2)"
eq "TS-chief Sub-chief" "" "$(cls k4)"
eq "TS-chief subchief" "" "$(cls k5)"
eq "TS-chief lane-chief at the start" "" "$(cls k6)"
eq "TS-chief a builder with the words after its key is unbound" unbound "$(cls k7)"
eq "TS-chief paired builder is occupied" occupied "$(cls k8)"
eq "TS-chief duplicate builder is unbound" unbound "$(cls k9)"
th k10 running - r10 'ACME-5 builder-title'
HIMMEL_T3_CHIEF_TITLES=$'ACME-5 builder-title\nother' slots
eq "TS-chief a HIMMEL_T3_CHIEF_TITLES line" "" "$(cls k10)"

reset
th w1 running - r1 'ACME-1 build'
FX="$T/fix"; mkdir -p "$FX"
git -c core.hooksPath=/dev/null init -q "$FX/$PNAME" 2>/dev/null
git -C "$FX/$PNAME" -c core.hooksPath=/dev/null -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
git -C "$FX/$PNAME" -c core.hooksPath=/dev/null worktree add -q "$FX/wt" 2>/dev/null
for d in scripts/t3 scripts/lib scripts/handover/chief-kit; do mkdir -p "$FX/wt/$d"; done
cp "$SUT" "$FX/wt/scripts/t3/"
cp "$REPO/scripts/lib/jira-project.sh" "$REPO/scripts/lib/load-dotenv.sh" "$REPO/scripts/lib/timeout-bin.sh" "$REPO/scripts/lib/prim.sh" "$FX/wt/scripts/lib/"
cp "$REPO/scripts/handover/chief-kit/holds.py" "$FX/wt/scripts/handover/chief-kit/"
build
bash "$FX/wt/scripts/t3/thread-slots.sh" --bucket "$B" > "$T/out" 2>"$T/err"
PRIM="$(cd "$FX/$PNAME" && pwd -P)"
eq "TS-worktree the list stub sees the primary checkout" "$PRIM" "$(tail -n 1 "$T/env.log")"
eq "TS-worktree the bucket named like the primary reads the stub's threads" unbound "$(cls w1)"
mkdir -p "$T/nogit/scripts/t3" "$T/nogit/scripts/lib" "$T/nogit/scripts/handover/chief-kit"
cp "$SUT" "$T/nogit/scripts/t3/"
cp "$REPO/scripts/lib/jira-project.sh" "$REPO/scripts/lib/load-dotenv.sh" "$REPO/scripts/lib/timeout-bin.sh" "$REPO/scripts/lib/prim.sh" "$T/nogit/scripts/lib/"
GIT_CEILING_DIRECTORIES="$T" bash "$T/nogit/scripts/t3/thread-slots.sh" --bucket "$B" > "$T/out" 2>"$T/err"; RC=$?
eq "TS-worktree outside any git repo is unreadable no-primary" "unreadable no-primary 2" "$(cat "$T/out") $RC"

reset
th n1 running - r1 'ACME-1 a'
STUB_RC=3 slots
eq "TS-no-t3 exit 3 prints none no-t3-cli" "none no-t3-cli 0" "$(cat "$T/out") $RC"
mkdir -p "$T/offb/elsewhere"; build; : > "$T/env.log"
bash "$SUT" --bucket "$T/offb/elsewhere" > "$T/out" 2>"$T/err"; RC=$?
eq "TS-no-t3 an off-project bucket" "none off-project bucket=elsewhere project=$PNAME 0" "$(cat "$T/out") $RC"
eq "TS-no-t3 an off-project bucket makes no list call" 0 "$(wc -l < "$T/env.log" | tr -d ' ')"

reset
th n1 running - r1 'ACME-1 a'
t0=$SECONDS; STUB_SLEEP=10 slots; dt=$((SECONDS - t0))
eq "TS-unreadable a hung list is unreadable timeout" "unreadable timeout 2" "$(cat "$T/out") $RC"
if [ "$dt" -lt 7 ]; then ok "TS-unreadable returns inside the bound (${dt}s)"; else bad "TS-unreadable took ${dt}s"; fi
reset; build; printf '{}' > "$T/list.json"; bash "$SUT" --bucket "$B" > "$T/out" 2>"$T/err"; RC=$?
eq "TS-unreadable a list with no threads array" "unreadable bad-list 2" "$(cat "$T/out") $RC"
STUB_RC=1 slots
eq "TS-unreadable a failing list command" "unreadable exit 1 2" "$(cat "$T/out") $RC"

patch() { jq -c --arg id "$1" "if .threadId == \$id then $2 else . end" "$T/threads.ndjson" > "$T/threads.new" && mv "$T/threads.new" "$T/threads.ndjson"; }
rel() { patch "$1" '.relationshipToParent = "subagent"'; }
pend() { local p="$1"; shift; local kids; kids="$(printf '%s\n' "$@" | jq -Rsc 'split("\n") | map(select(. != "") | {taskId: ., kind: "subagent", childThreadId: .})')"; patch "$p" ".pendingBackgroundTasks = $kids"; }
second() { jq -s '{control: {}, workers: .}' "$T/rows.ndjson" > "$B/$1.fleet.json"; : > "$T/rows.ndjson"; }

reset
th d1 running - r1 'ACME-1 a'; row N101 d1; row N101b d1
slots
eq "TS-dupbind one manifest counts once" "slots t3=1 pending=0 ciwait=0 held=0 idle=0" "$(total)"
eq "TS-dupbind one row" occupied "$(cls d1)"
eq "TS-dupbind one manifest is no conflict" "" "$(awk -F'\t' '$4 == "d1" { print $6 }' "$T/out")"

reset
th d1 running - r1 'ACME-1 a'; row N101 d1; second other; row N102 d1
slots
eq "TS-dupbind across manifests counts once" "slots t3=1 pending=0 ciwait=0 held=0 idle=0" "$(total)"
eq "TS-dupbind across manifests flags a conflict" conflict "$(awk -F'\t' '$4 == "d1" { print $6 }' "$T/out")"

reset
th d1 waiting reply r1 'ACME-1 a' 0; row N101 d1; second other; row N102 d1 '- 10:00 WRAPPED done'
slots
eq "TS-dupbind the most occupying class wins" idle "$(cls d1)"
eq "TS-dupbind a free twin is no conflict" "" "$(awk -F'\t' '$4 == "d1" { print $6 }' "$T/out")"

reset
row w1 pending; row w2 -; second other; cp "$B/other.fleet.json" "$B/copy.fleet.json"
slots
eq "TS-dupbind unbound rows group by doc and label" "slots t3=1 pending=1 ciwait=0 held=0 idle=0" "$(total)"

reset
th s1 running - r1 'ACME-1 a'; row N101 s1 '- 10:00 WRAPPED done'
th s2 waiting reply r2 'ACME-2 b' 0 1; row N102 s2 '- 10:00 WRAPPED done'
th s3 waiting reply r3 'ACME-3 c' 0; row N103 s3 '- 10:00 WRAPPED done'
th par running - r4 'ACME-4 parent'; row N104 par
th s5 waiting reply r5 'ACME-5 e' 0; row N105 s5 '- 10:00 WRAPPED done'
row N106 gone '- 10:00 WRAPPED done'
th s7 waiting reply r7 'ACME-7 g' 0; row N107 s7
pend par s3 s7
slots
eq "TS-wrapped a running thread stays occupied" occupied "$(cls s1)"
eq "TS-wrapped a thread with background tasks stays occupied" occupied "$(cls s2)"
eq "TS-wrapped a parent-listed child stays occupied" occupied "$(cls s3)"
eq "TS-wrapped a quiet thread is free" free "$(cls s5)"
eq "TS-wrapped an unreadable bound thread stays occupied" occupied "$(cls gone)"
eq "TS-wrapped a parent-listed child with no marker is not idle" occupied "$(cls s7)"

reset
th p running - r1 'ACME-1 parent'; row N101 p
th idle1 waiting reply - 'helper one'; rel idle1
th busy1 waiting reply - 'helper two'; rel busy1
th run1 running - r2 'delegate with no key'; rel run1
th done1 settled - r3 'done helper'; rel done1
pend p busy1 done1 ghost
slots
eq "TS-child an idle native subagent is not counted" "" "$(cls idle1)"
eq "TS-child a parent-listed subagent is unbound" unbound "$(cls busy1)"
eq "TS-child a running unkeyed child is unbound" unbound "$(cls run1)"
eq "TS-child a settled listed child is not counted" "" "$(cls done1)"
eq "TS-child a listed child the list lacks is unbound" unbound "$(cls ghost)"
eq "TS-child an unkeyed row carries -" "-" "$(awk -F'\t' '$4 == "run1" { print $5 }' "$T/out")"
eq "TS-child total" "slots t3=4 pending=0 ciwait=0 held=0 idle=0" "$(total)"

cat > "$T/bin/t3stub" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$STUB_ARGS"
case "$STUB_HOST" in
    old) case "$*" in *--unsettled*) echo "Unrecognized flag: --also in command t3 thread list"; echo "Unrecognized flag: --unsettled in command t3 thread list"; exit 1 ;; esac ;;
esac
echo '[]'
STUB
chmod +x "$T/bin/t3stub"
reset; row N101 'thread:a%3Ab'; row N102 b2; row N103 pending; build
: > "$T/args"
( unset THREAD_SLOTS_LIST; STUB_ARGS="$T/args" STUB_HOST=new T3_SEND_BIN="$T/bin/t3stub" bash "$SUT" --bucket "$B" ) > "$T/out" 2>"$T/err"; RC=$?
eq "TS-census rc" 0 "$RC"
case "$(cat "$T/args")" in *"--unsettled --include-subagents --also b2,thread:a%3Ab"*) ok "TS-census asks for unsettled, subagents and the bound ids" ;; *) bad "TS-census args: $(cat "$T/args")" ;; esac
old_host() { ( unset THREAD_SLOTS_LIST; STUB_ARGS="$T/args" STUB_HOST=old T3_USERDATA="$1" T3_SEND_BIN="$T/bin/t3stub" bash "$SUT" --bucket "$B" ) > "$T/out" 2>"$T/err"; RC=$?; }
old_host "$T/nodb"
eq "TS-census an older host with no database is unreadable" "unreadable no-census 2" "$(cat "$T/out") $RC"

PRIMARY_DIR="$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir)"; PRIMARY_DIR="${PRIMARY_DIR%/*}"
mkdir -p "$T/ud"
python3 -I -c '
import json, sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.executescript("""
CREATE TABLE projection_projects (project_id TEXT, workspace_root TEXT, deleted_at TEXT);
CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT, project_id TEXT, title TEXT, created_at TEXT, updated_at TEXT, archived_at TEXT, deleted_at TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_runs (run_id TEXT, thread_id TEXT, ordinal INTEGER, status TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT, thread_id TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_turn_items (turn_item_id TEXT, thread_id TEXT, run_id TEXT, type TEXT, status TEXT, payload_json TEXT);
""")
c.execute("INSERT INTO projection_projects VALUES (?, ?, NULL)", ("p", sys.argv[2]))
when = "2026-12-12T00:00:00.000Z"
def thread(tid, title, status, settled=False, sub=None):
    payload = {"settledOverride": "settled" if settled else None, "lineage": {"parentThreadId": sub, "relationshipToParent": "subagent" if sub else None}}
    c.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?,?,?,NULL,NULL,?)", (tid, "p", title, when, when, json.dumps(payload)))
    c.execute("INSERT INTO orchestration_v2_projection_runs VALUES (?,?,0,?,?)", ("r-" + tid, tid, status, "{}"))
thread("parent", "ACME-1 parent", "completed")
thread("kid", "helper", "running", sub="parent")
thread("done", "ACME-2 done", "completed", settled=True)
thread("stray", "ACME-3 settled stray", "completed", settled=True)
c.execute("INSERT INTO orchestration_v2_projection_turn_items VALUES (?,?,?,?,?,?)", ("i", "parent", "r-parent", "subagent", "running", json.dumps({"childThreadId": "kid", "origin": "app_owned", "subagentId": "s"})))
c.commit()
' "$T/ud/statev2.sqlite" "$PRIMARY_DIR"
reset; row N101 'done'; row N102 -; build
old_host "$T/ud"
eq "TS-census-db rc" 0 "$RC"
eq "TS-census-db a settled bound row is free" free "$(cls 'done')"
eq "TS-census-db the running delegate and its parent are unbound" "unbound,unbound" "$(cls kid),$(cls parent)"
eq "TS-census-db a settled unbound thread is not counted" "" "$(cls stray)"
eq "TS-census-db an unbound reservation stays occupied" "unbound-row" "$(awk -F'\t' '$4 == "-" { print $6 }' "$T/out")"
eq "TS-census-db total" "slots t3=3 pending=0 ciwait=0 held=0 idle=0" "$(total)"

echo "thread-slots: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
