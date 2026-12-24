#!/usr/bin/env bash
# evidence: provider-instances.sh --apply writes nothing while a T3 session works, waits for a background run or cannot be read, names the command that applies it on purpose, and applies as before when no session works or T3 does not run; the compaction limit no longer flips between a run with HANDOVER_DIR and one without
# verify: fix
# mutate: scripts/t3/provider-instances.sh::if [ "$MODE" = apply ] && [ "$CHANGED" = 1 ] && [ "$CLOSE" = 0 ]; then wait_for_sessions; fi
# shellcheck disable=SC2016
set -u
# not-shown: a running T3 Code server (https://github.com/pingdotgg/t3code) that keeps its sessions; a stand-in holds the same lock file and the state database is made up. Not covered: a session that starts between the check and the write, and a handover folder that is recorded nowhere

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
tree="$PWD"
[ -f "$tree/scripts/t3/provider-instances.sh" ] || fail "run this driver from the repository root"
w="$(mktemp -d "${TMPDIR:?}/ev-13502.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
hold=""
trap '[ -z "$hold" ] || { kill "$hold"; wait "$hold"; } 2>/dev/null; rm -rf "$w"' EXIT
export HOME="$w/home" HIMMELCTL_CACHE_DIR="$w/cache" HIMMEL_TMP_ROOT="$w/disk"
unset HIMMEL_PROFILE
export HIMMEL_CONFIG_DIR="$w/config" HANDOVER_DIR="$w/off"
u="$w/t3/userdata"
mkdir -p "$HOME" "$HIMMEL_CONFIG_DIR" "$HIMMELCTL_CACHE_DIR" "$u" "$w/off" "$w/repo/handovers" || fail "fixture folders"
printf "HANDOVER_DIR=%s\n" "$w/off" > "$w/config/himmel.conf"
touch "$w/off/.context-defaults-off"
git init -q "$w/repo" || fail "fixture repository"
printf '#!/bin/sh\n[ "${2:-}" = --mcp-config ] || echo "/stable/h1/$1.json"\n' > "$w/resolver.sh"
printf '#!/bin/sh\n[ "$1" = --purposes ] && echo "{}"\nexit 0\n' > "$w/none.sh"
chmod +x "$w/resolver.sh" "$w/none.sh"
export T3_PI_RESOLVER="$w/resolver.sh" T3_PI_PROFILES=chief T3_PI_AGY_PROFILES="$w/none.sh" T3_PI_CODEX_PROFILES="$w/none.sh"

cat > "$w/state.py" <<'PY'
import json, os, sqlite3, sys, time
folder, case = sys.argv[1], sys.argv[2]
if case == "hold":
    lock = sqlite3.connect(os.path.join(folder, "server-owner.sqlite"), isolation_level=None)
    lock.execute("BEGIN EXCLUSIVE")
    open(sys.argv[3], "w").write("ready")
    time.sleep(300)
db = os.path.join(folder, "statev2.sqlite")
if os.path.exists(db):
    os.remove(db)
if case == "unreadable":
    open(db, "w").write("not a database\n" * 300)
    sys.exit()
c = sqlite3.connect(db)
c.executescript("""
CREATE TABLE projection_projects (project_id TEXT, workspace_root TEXT, deleted_at TEXT);
CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT, project_id TEXT, title TEXT, created_at TEXT, updated_at TEXT, archived_at TEXT, deleted_at TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_runs (run_id TEXT, thread_id TEXT, ordinal INTEGER, status TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT, thread_id TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_turn_items (turn_item_id TEXT, thread_id TEXT, run_id TEXT, type TEXT, status TEXT, payload_json TEXT);
""")
c.execute("INSERT INTO orchestration_v2_projection_threads VALUES ('a','p','A','1','1',NULL,NULL,'{}')")
c.execute("INSERT INTO orchestration_v2_projection_runs VALUES ('r','a',0,?,'{}')", ("running" if case == "working" else "completed",))
tasks = [{"taskId": "b", "kind": "command"}] if case == "background" else []
c.execute("INSERT INTO orchestration_v2_projection_provider_threads VALUES ('pt','a',?)", (json.dumps({"pendingBackgroundTasks": tasks}),))
c.commit()
PY

t3_up() {
    local i=0
    rm -f "$w/ready"
    python3 -I "$w/state.py" "$u" hold "$w/ready" & hold=$!
    while [ ! -s "$w/ready" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
    [ -s "$w/ready" ] || fail "the stand-in server did not start"
}
t3_down() { kill -9 "$hold"; wait "$hold" 2>/dev/null; hold=""; }
turn() {
    local gen="$1" state="$2"; shift 2
    printf '{"providerInstances":{}}\n' > "$u/settings.json"
    rm -rf "$u"/settings.json.* "$w/disk"
    python3 -I "$w/state.py" "$u" "$state" || fail "fixture state $state"
    out="$(bash "$gen/scripts/t3/provider-instances.sh" --apply "$@" --settings-file "$u/settings.json" 2>&1)"; rc=$?
    if [ "$(cat "$u/settings.json")" = '{"providerInstances":{}}' ]; then got=unchanged; else got=applied; fi
    [ -z "$(find "$u" -name 'settings.json.bak.*')" ] || got="$got+backup"
    [ -z "$(find "$w/disk" -name 'session.t3-*' 2>/dev/null)" ] || got="$got+folders"
}
mutant() {
    local file="$1" from="$2" to="$3" m="$w/mutant" f
    rm -rf "$m"; mkdir -p "$m/scripts/t3"
    for f in "$tree"/scripts/*; do [ "${f##*/}" = t3 ] || ln -s "$f" "$m/scripts/"; done
    for f in "$tree"/scripts/t3/*; do [ "${f##*/}" = "$file" ] || ln -s "$f" "$m/scripts/t3/"; done
    python3 -I - "$tree/scripts/t3/$file" "$m/scripts/t3/$file" "$from" "$to" <<'PY' || fail "the mutant line is not in $file once: $from"
import sys
text = open(sys.argv[1]).read()
if text.count(sys.argv[3]) != 1:
    sys.exit(1)
open(sys.argv[2], "w").write(text.replace(sys.argv[3], sys.argv[4]))
PY
}

echo "1. T3 runs (a stand-in holds its owner lock)"
t3_up
for state in working background unreadable; do
    turn "$tree" "$state"
    echo "   session state $state: exit $rc, settings $got"
    [ "$got" = unchanged ] || fail "the settings changed while the session state was $state"
    grep -q 'This waits, because .* To apply it now: bash .*--close-working-sessions' <<<"$out" || fail "the reason or the command is missing for $state"
done
turn "$tree" idle
echo "   no session works: exit $rc, settings $got"
[ "$got" = applied+backup+folders ] || fail "an idle T3 was not updated"
turn "$tree" working --close-working-sessions
echo "   a session works, applied on purpose: exit $rc, settings $got"
[ "$got" = applied+backup+folders ] || fail "the option did not apply the change"

echo "2. T3 was killed, its old row still says running"
t3_down
turn "$tree" working
echo "   exit $rc, settings $got"
[ "$got" = applied+backup+folders ] || fail "a stopped T3 blocks the update"

echo "3. runs with and without HANDOVER_DIR in turns, the configured folder holds the switch"
flips=0
lim() { ( cd "$w/repo" && env "$@" bash "$tree/scripts/t3/provider-instances.sh" --apply --settings-file "$w/lim.json" >/dev/null 2>&1 ); cksum < "$w/lim.json"; }
printf '{"providerInstances":{}}\n' > "$w/lim.json"
first="$(lim)"
for _ in 1 2; do
    [ "$(lim -u HANDOVER_DIR)" = "$first" ] || flips=$((flips + 1))
    [ "$(lim)" = "$first" ] || flips=$((flips + 1))
done
echo "   the file changed $flips times in 4 runs"
[ "$flips" = 0 ] || fail "the compaction limit flips"

echo "4. each rule, taken out of a copy, is noticed"
mutant provider-instances.sh 'if [ "$MODE" = apply ] && [ "$CHANGED" = 1 ] && [ "$CLOSE" = 0 ]; then wait_for_sessions; fi' ':'
t3_up
turn "$w/mutant" working; echo "   without the wait: $got"
[ "$got" != unchanged ] || fail "the mutant without the wait is not noticed"
mutant thread-list.sh 'not t["taskId"].startswith(PR_WATCH) for t in thread["pendingBackgroundTasks"])' 'False for t in ())'
turn "$w/mutant" background; echo "   without the background rule: $got"
[ "$got" != unchanged ] || fail "the mutant without the background rule is not noticed"
mutant provider-instances.sh 'if ! busy="$(bash "$HERE/thread-list.sh" --working "$dir" 2>&1)"; then' 'if ! busy="$(bash "$HERE/thread-list.sh" --working "$dir" 2>&1)"; then return 0'
turn "$w/mutant" unreadable; echo "   without the unreadable rule: $got"
[ "$got" != unchanged ] || fail "the mutant without the unreadable rule is not noticed"
t3_down
mutant thread-list.sh 'if everywhere and not server_runs(argv[2]):' 'if False:'
turn "$w/mutant" working; echo "   without the test for a running T3: $got"
[ "$got" = unchanged ] || fail "the mutant without the test for a running T3 is not noticed"
echo "EVIDENCE-CLAIM holds"
