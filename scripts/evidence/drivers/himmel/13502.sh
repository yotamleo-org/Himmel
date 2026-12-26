#!/usr/bin/env bash
# evidence: provider-instances.sh --apply leaves a T3 profile as it is while a session on it works or waits for a background run, writes the other profiles, writes nothing when a working session names no profile or T3's state cannot be read, names the command that applies the rest on purpose, and applies as before when no session works or T3 does not run; the compaction limit no longer flips between a run with HANDOVER_DIR and one without
# verify: fix
# mutate: scripts/t3/provider-instances.sh::if [ "$MODE" = apply ] && [ "$CHANGED" = 1 ] && [ "$CLOSE" = 0 ]; then hold_back; fi
# shellcheck disable=SC2016
set -u
# not-shown: a running T3 Code server (https://github.com/pingdotgg/t3code) that keeps its sessions; a stand-in holds the same lock file and the state database is made up. Not covered: a session that starts between the check and the write, and a handover folder that is recorded nowhere

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
tree="$PWD"
[ -f "$tree/scripts/t3/provider-instances.sh" ] || fail "run this driver from the repository root"
w="$(mktemp -d "${TMPDIR:?}/ev-13502.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
hold=""
trap '[ -z "$hold" ] || { kill "$hold"; wait "$hold"; } 2>/dev/null; rm -rf "$w"' EXIT
export HOME="$w/home" HIMMEL_TMP_ROOT="$w/disk"
unset HIMMEL_PROFILE HIMMELCTL_CACHE_DIR HIMMEL_CONFIG_DIR CLAUDE_CONFIG_DIR CODEX_HOME
export HANDOVER_DIR="$w/src/handovers"
u="$w/t3/userdata"
cache="$HOME/.claude/himmel"
mkdir -p "$cache" "$u" "$HANDOVER_DIR" "$w/repo/handovers" || fail "fixture folders"
printf '{"handover":{"mode":"inline"}}\n' > "$cache/install-profile.json"
(cd "$HANDOVER_DIR" && touch .context-defaults-off) || fail "fixture switch"
git init -q "$w/repo" || fail "fixture repository"
src="$w/src"
mkdir -p "$src/scripts/himmelctl" || fail "fixture checkout"
for d in lib lanes t3 codex guardrails antigravity himmelctl/lib; do
    cp -R "$tree/scripts/$d" "$src/scripts/$d" || fail "fixture checkout: scripts/$d"
done
cp "$tree/scripts/chokepoints.json" "$src/scripts/chokepoints.json" || fail "fixture checkout: chokepoints.json"
printf '#!/bin/sh\n[ "${2:-}" = --mcp-config ] || echo "/stable/h1/$1.json"\n' > "$src/scripts/lanes/profile-settings.sh"
for f in t3/antigravity-profiles.sh codex/codex-profiles.sh; do
    printf '#!/bin/sh\n[ "$1" = --purposes ] && echo "{}"\nexit 0\n' > "$src/scripts/$f"
done
chmod +x "$src/scripts/lanes/profile-settings.sh" || fail "fixture resolver"
git -C "$src" init -q || fail "fixture checkout: git init"
export T3_PI_PROFILES=chief,worker

printf '%s\n' '{"providerInstances":{"claudeAgent":{"driver":"claudeAgent","enabled":true},"claudeAgent_chief":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings /old/chief.json"}},"claudeAgent_worker":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings /old/worker.json"}}}}' > "$w/seed.json"
all="claudeAgent, claudeAgent_chief, claudeAgent_worker"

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
name = "{}" if case == "nameless" else json.dumps({"providerInstanceId": "claudeAgent_chief"})
c.execute("INSERT INTO orchestration_v2_projection_threads VALUES ('a','p','A','1','1',NULL,NULL,?)", (name,))
c.execute("INSERT INTO orchestration_v2_projection_runs VALUES ('r','a',0,?,?)", ("running" if case in ("working", "nameless") else "completed", name))
tasks = [{"taskId": "b", "kind": "command"}] if case == "background" else []
c.execute("INSERT INTO orchestration_v2_projection_provider_threads VALUES ('pt','a',?)", (json.dumps(dict(json.loads(name), pendingBackgroundTasks=tasks)),))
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
    cp "$w/seed.json" "$u/settings.json"
    rm -rf "$u"/settings.json.* "$w/disk"
    python3 -I "$w/state.py" "$u" "$state" || fail "fixture state $state"
    out="$(bash "$gen/scripts/t3/provider-instances.sh" --apply "$@" --settings-file "$u/settings.json" 2>&1)"; rc=$?
    if cmp -s "$w/seed.json" "$u/settings.json"; then got=unchanged
    else got="$(jq -r --slurpfile s "$w/seed.json" '.providerInstances as $n | $s[0].providerInstances as $o | [($n + $o) | keys[] | select($n[.] != $o[.])] | join(", ")' "$u/settings.json")"; fi
    [ -z "$(find "$u" -name 'settings.json.bak.*')" ] || got="$got +backup"
    [ -z "$(find "$w/disk" -name 'session.t3-*' 2>/dev/null)" ] || got="$got +folders"
}
mutant() {
    local file="$1" from="$2" to="$3" m="$w/mutant" f
    rm -rf "$m"; mkdir -p "$m/scripts/t3"
    for f in "$src"/scripts/*; do [ "${f##*/}" = t3 ] || ln -s "$f" "$m/scripts/"; done
    for f in "$src"/scripts/t3/*; do [ "${f##*/}" = "$file" ] || ln -s "$f" "$m/scripts/t3/"; done
    python3 -I - "$src/scripts/t3/$file" "$m/scripts/t3/$file" "$from" "$to" <<'PY' || fail "the mutant line is not in $file once: $from"
import sys
text = open(sys.argv[1]).read()
if text.count(sys.argv[3]) != 1:
    sys.exit(1)
open(sys.argv[2], "w").write(text.replace(sys.argv[3], sys.argv[4]))
PY
}

echo "1. T3 runs (a stand-in holds its owner lock)"
t3_up
for state in working background; do
    turn "$src" "$state"
    echo "   a session on claudeAgent_chief, state $state: exit $rc, written $got"
    [ "$rc:$got" = "5:claudeAgent, claudeAgent_worker +backup +folders" ] || fail "not exactly the two idle profiles were written while the session state was $state"
    grep -q '2 profiles are written: claudeAgent, claudeAgent_worker. 1 waits, because its sessions work: claudeAgent_chief (1)\. .* close those sessions: bash .*--close-working-sessions --only claudeAgent_chief ' <<<"$out" || fail "the two groups or the command are missing for $state"
done
for state in nameless unreadable; do
    turn "$src" "$state"
    echo "   session state $state: exit $rc, settings $got"
    [ "$rc:$got" = 5:unchanged ] || fail "the settings changed while the session state was $state"
    grep -q '3 .*wait, because .* close those sessions: bash .*--close-working-sessions' <<<"$out" || fail "the reason or the command is missing for $state"
done
turn "$src" idle
echo "   no session works: exit $rc, written $got"
[ "$rc:$got" = "0:$all +backup +folders" ] || fail "an idle T3 was not updated"
turn "$src" working --close-working-sessions
echo "   a session works, applied on purpose: exit $rc, written $got"
[ "$rc:$got" = "0:$all +backup +folders" ] || fail "the option did not apply the change"

echo "2. T3 was killed, its old row still says running"
t3_down
turn "$src" working
echo "   exit $rc, written $got"
[ "$rc:$got" = "0:$all +backup +folders" ] || fail "a stopped T3 blocks the update"

echo "3. runs with and without HANDOVER_DIR in turns, the recorded folder holds the switch"
flips=0
lim() { ( cd "$w/repo" && env "$@" bash "$src/scripts/t3/provider-instances.sh" --apply --settings-file "$w/lim.json" >/dev/null 2>&1 ) || { echo "exit $?"; return; }; cksum < "$w/lim.json"; }
printf '{"providerInstances":{}}\n' > "$w/lim.json"
first="$(lim)"
case "$first" in exit*) fail "a run with HANDOVER_DIR ends with $first" ;; esac
for _ in 1 2; do
    [ "$(lim -u HANDOVER_DIR)" = "$first" ] || flips=$((flips + 1))
    [ "$(lim)" = "$first" ] || flips=$((flips + 1))
done
echo "   the file changed $flips times in 4 runs"
[ "$flips" = 0 ] || fail "the compaction limit flips"

echo "4. each rule, taken out of a copy, is noticed"
mutant provider-instances.sh 'if [ "$MODE" = apply ] && [ "$CHANGED" = 1 ] && [ "$CLOSE" = 0 ]; then hold_back; fi' ':'
t3_up
turn "$w/mutant" working; echo "   without the wait: $got"
[ "$got" = "$all +backup +folders" ] || fail "the mutant without the wait is not noticed"
mutant provider-instances.sh 'if ($x | has($id)) then .providerInstances[$id] = $x[$id]' 'if ($x | has($id)) then .'
turn "$w/mutant" working; echo "   the busy profile is written too: $got"
[ "$got" = "$all +backup +folders" ] || fail "the mutant that writes the busy profile is not noticed"
mutant provider-instances.sh '($busy.unnamed > 0 or ($busy.instances[.] // 0) > 0)' 'true'
turn "$w/mutant" working; echo "   the idle profiles wait too: $got"
[ "$got" = unchanged ] || fail "the mutant that stops the idle profiles is not noticed"
mutant thread-list.sh 'not t["taskId"].startswith(PR_WATCH) for t in thread["pendingBackgroundTasks"])' 'False for t in ())'
turn "$w/mutant" background; echo "   without the background rule: $got"
[ "$got" = "$all +backup +folders" ] || fail "the mutant without the background rule is not noticed"
mutant provider-instances.sh 'UNREAD="$(printf' 'return 0; UNREAD="$(printf'
turn "$w/mutant" unreadable; echo "   without the unreadable rule: $got"
[ "$got" != unchanged ] || fail "the mutant without the unreadable rule is not noticed"
t3_down
mutant thread-list.sh 'if everywhere and not server_runs(argv[2]):' 'if False:'
turn "$w/mutant" working; echo "   without the test for a running T3: $got"
[ "$got" = "claudeAgent, claudeAgent_worker +backup +folders" ] || fail "the mutant without the test for a running T3 is not noticed"
echo "EVIDENCE-CLAIM holds"
