#!/usr/bin/env bash
# Promise: a kill aimed at a live claude (or a window holding one) is denied, including a -0 probe followed by a lethal signal flag.
# Usage: bash scripts/quiet-run.sh suite -- bash scripts/hooks/test-guard-chief-kill.sh
# shellcheck disable=SC2016
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK="$SCRIPT_DIR/guard-chief-kill.sh"
BASH_BIN="$(command -v bash)"

# shellcheck source=../lib/himmel-tmp.sh
. "$SCRIPT_DIR/../lib/himmel-tmp.sh"
TMP="$(mktemp -d "$(himmel_tmp_root)/himmel-chief-kill.XXXXXX")" || exit 1
trap 'chmod -R u+rwx "$TMP" 2>/dev/null; rm -rf "$TMP"' EXIT

pass=0
fail=0
ok()  { echo "ok   $1"; pass=$((pass + 1)); }
bad() { echo "FAIL $1"; fail=$((fail + 1)); }

mkproc() {
    local root=$1 pid=$2 comm=$3 ppid=$4 state=$5
    shift 5
    mkdir -p "$root/$pid"
    printf '%s (%s) %s %s 0 0 0 0\n' "$pid" "$comm" "$state" "$ppid" > "$root/$pid/stat"
    if [ "$#" -gt 0 ]; then
        printf '%s\0' "$@" > "$root/$pid/cmdline"
    else
        printf '%s\0' "$comm" > "$root/$pid/cmdline"
    fi
}

build_fixture() {
    local root=$1
    mkproc "$root" 1 init 0 S
    mkproc "$root" 7000 konsole 1 S konsole --separate -p tabtitle=HIMMEL-tabs-X
    mkproc "$root" 7001 claude 7000 S claude -n ACME-1-N2-a
    mkproc "$root" 7100 sleep 1 S sleep 60
    mkproc "$root" 7900 claude 1 S claude -n HIMMEL-nextleg-2026-12-02ZZ-recovery-chief
    mkproc "$root" 7901 claude 7900 S claude -n ACME-1-N9-sub
}

FX="$TMP/fx"
build_fixture "$FX/proc"
cat > "$FX/pgrep" <<'EOF'
#!/bin/sh
[ -z "${PGREP_RC:-}" ] || exit "$PGREP_RC"
printf '%s\n' 7001 7900 7901
EOF
chmod +x "$FX/pgrep"
printf 'claude\0-n\0ACME-1-N3-w\0' > "$TMP/cmdline-worker"

OUT="" RC=0

run_payload() {
    local payload=$1
    shift
    OUT=$(printf '%s' "$payload" | env \
        HIMMEL_CONSOLE_DOC=/x/N-chief.md CHIEF_KILL_OK= CLAUDE_PID=7900 \
        SESSION_NAME_CMDLINE_FILE="$FX/proc/7900/cmdline" SESSION_NAME_REGISTRY_FILE="$TMP/none.json" \
        CLAUDE_SESSIONS_PROC="$FX/proc" CLAUDE_SESSIONS_PGREP="$FX/pgrep" PGREP_RC= \
        "$@" "$BASH_BIN" "$HOOK" 2>&1)
    RC=$?
}

run() {
    local cmd=$1 payload
    shift
    payload=$(jq -nc --arg c "$cmd" '{tool_name:"Bash",tool_input:{command:$c}}')
    run_payload "$payload" "$@"
}

[ -f "$HOOK" ] || { bad "hook present: $HOOK"; echo "$pass passed, $fail failed"; exit 1; }

deny() {
    local label=$1 cmd=$2 needle=${3:-}
    shift 3 2>/dev/null || shift $#
    run "$cmd" "$@"
    if [ "$RC" != 2 ]; then bad "$label - expected deny rc=2, got rc=$RC: $OUT"; return; fi
    case "$OUT" in *'"permissionDecision":"deny"'*) ;; *) bad "$label - no permissionDecision deny JSON: $OUT"; return ;; esac
    if [ -n "$needle" ] && [[ $OUT != *"$needle"* ]]; then bad "$label - output lacks '$needle': $OUT"; return; fi
    ok "$label (denied)"
}

allow() {
    local label=$1 cmd=$2
    shift 2
    run "$cmd" "$@"
    if [ "$RC" != 0 ]; then bad "$label - expected allow rc=0, got rc=$RC: $OUT"; return; fi
    ok "$label (allowed)"
}

deny "K1 kill <window pid> names the claude" 'kill 7000' 'claude pid=7001 session=ACME-1-N2-a'
deny "K1 the refusal names --reap-window" 'kill 7000' 'close-wrapped-worker.sh --reap-window <pid>'
deny "K1 the refusal names close-wrapped-worker.sh <doc>" 'kill 7000' 'close-wrapped-worker.sh <doc>'
deny "K1 the refusal names stop-worker-processes.sh" 'kill 7000' 'stop-worker-processes.sh <scratchpad dir> --live'
deny "K1 the refusal names the bypass" 'kill 7000' 'CHIEF_KILL_OK=1'

for c in 'kill 7001' 'kill -TERM 7000' 'kill -15 7000' 'kill -SIGTERM 7000' 'kill -s TERM 7000' \
         'kill -n 15 7000' '/bin/kill -s HUP 7000' 'env kill 7000' "bash -c 'kill 7000'" "k'i'll 7000" "flock f -c \"k'i'll 7000\""; do
    deny "K2 $c" "$c" 'claude pid='
done
allow "K2 kill -15 7100 (no claude)" 'kill -15 7100'
allow "K2 kill -s TERM 7100 (no claude)" 'kill -s TERM 7100'

for c in 'kill $PID' 'kill $(pgrep konsole)' 'kill `cat p`' 'kill -- -7000' 'kill -TERM 7100 -7000' \
         'kill 0' 'kill 1' 'kill' 'kill -TERM' \
         'CLAUDE_PID=7001; kill "$CLAUDE_PID"' 'export CLAUDE_PID=7001 && kill $CLAUDE_PID' \
         'CLAUDE_PID+=1; kill $CLAUDE_PID' 'for CLAUDE_PID in 7001; do kill $CLAUDE_PID; done' \
         'echo $CLAUDE_PID; kill $CLAUDE_PID' 'printf -v CLAUDE_PID 7001; kill $CLAUDE_PID' \
         ': ${CLAUDE_PID:=7001}; kill $CLAUDE_PID' 'kill 7100 7000'; do
    deny "K3 $c" "$c"
done
allow 'K3 kill $CLAUDE_PID $CLAUDE_PID (the name rule passes)' 'kill $CLAUDE_PID $CLAUDE_PID'

for c in 'a=CLAUDE_; b=PID; printf -v "$a$b" 7001; kill $CLAUDE_PID' \
         'n=CLAUDE_PI; read -r "${n}D" <<<7001; kill $CLAUDE_PID' \
         'v=CLAUDE_PI; v+=D=7001; (( v )); kill $CLAUDE_PID' \
         'v=CLAUDE_PI; v+=D=7001; declare -i w=v; kill $CLAUDE_PID' \
         'declare CLAUDE_{PID,X}=7001; kill $CLAUDE_PID' \
         "eval 'printf -v CLAUDE_P\"\"ID 7001'; kill \$CLAUDE_PID" \
         '. ./pid.sh; kill $CLAUDE_PID' \
         'sleep 1; kill $CLAUDE_PID'; do
    deny "K3c computed name: $c" "$c" 'nothing but kill commands'
done
deny 'K3c computed name: an assignment-only arithmetic sink' 'v=CLAUDE_PI; v+=D=7001; x=$((v)); kill $CLAUDE_PID' ''
allow 'K3c counter-row: two plain self-kills' 'kill -TERM $CLAUDE_PID; kill $CLAUDE_PID'

for c in 'pkill konsole' 'killall claude' 'snice +19 claude' 'fuser -k /dev/pts/3' \
         'loginctl kill-session 3' 'loginctl terminate-session 3' 'tmux kill-server' \
         'echo 7100 | xargs kill' 'pgrep x | xargs kill' 'find /proc -name x -exec kill {} +' \
         'echo $(kill 7100)' 'k=kill; $k 7100' 'git grep kill' 'kill 7100; echo kill' 'kill() { :; }; kill 7100'; do
    deny "K4 $c" "$c"
done
allow "K4 timeout --kill-after=5 ls passes" 'timeout --kill-after=5 ls'
allow "K4 git grep skill passes (skill is not a kill word)" 'git grep skill'
allow "K4 fix(skill) commit message passes" 'git commit -m "fix(skill): rename the intake skill"'

nest='kill 7100'
for _ in 1 2 3 4 5 6 7 8 9; do nest="bash -c '${nest//\'/\'\\\'\'}'"; done
for c in 'kill 7000 ;; x' 'kill ${P:-7000}' 'echo "kill 7000" "unterminated' \
         $'bash <<EOF\nkill 7000\nEOF' 'bash <(echo kill 7000)' "$nest"; do
    deny "K4b ${c//$'\n'/ }" "$c"
done
allow 'K4b counter-row: echo "x" "unterminated' 'echo "x" "unterminated'
allow 'K4b counter-row: echo ${P:-x} ;; y' 'echo ${P:-x} ;; y'

build_fixture "$TMP/fx-unreadable/proc"
mkproc "$TMP/fx-unreadable/proc" 7002 sleep 1 S sleep 9
chmod 000 "$TMP/fx-unreadable/proc/7002/stat"
if [ -r "$TMP/fx-unreadable/proc/7002/stat" ]; then
    bad "K5 setup: chmod 000 did not make the stat entry unreadable"
else
    deny "K5 an unreadable stat entry" 'kill 7100' 'process table' CLAUDE_SESSIONS_PROC="$TMP/fx-unreadable/proc"
fi
deny "K5 claude_sessions rc 3" 'kill 7100' 'claude_sessions' PGREP_RC=3
run_payload 'not json at all'
if [ "$RC" = 2 ] && [[ $OUT == *'permissionDecision'* ]] && [[ $OUT == *'payload'* ]]; then ok "K5 an unparseable payload (denied, names the payload)"; else bad "K5 an unparseable payload: rc=$RC $OUT"; fi
mkdir -p "$TMP/nojq"
payload=$(jq -nc --arg c 'kill 7100' '{tool_name:"Bash",tool_input:{command:$c}}')
OUT=$(printf '%s' "$payload" | env HIMMEL_CONSOLE_DOC=/x/N-chief.md CHIEF_KILL_OK= CLAUDE_PID=7900 \
    SESSION_NAME_CMDLINE_FILE="$FX/proc/7900/cmdline" CLAUDE_SESSIONS_PROC="$FX/proc" CLAUDE_SESSIONS_PGREP="$FX/pgrep" \
    PATH="$TMP/nojq" "$BASH_BIN" "$HOOK" 2>&1)
RC=$?
if [ "$RC" = 2 ] && [[ $OUT == *'permissionDecision'* ]] && [[ $OUT == *'jq'* ]]; then ok "K5 a PATH with no jq (denied, names jq)"; else bad "K5 a PATH with no jq: rc=$RC $OUT"; fi

allow 'K6 kill 7100' 'kill 7100'
allow 'K6 kill -0 7000 (probe)' 'kill -0 7000'
allow 'K6 kill -s 0 7000 (probe)' 'kill -s 0 7000'
allow 'K6 kill -s 0 -s 0 7000 (every signal is 0: probe)' 'kill -s 0 -s 0 7000'
deny 'K6 kill -0 -s TERM 7000 (a later lethal signal)' 'kill -0 -s TERM 7000' 'claude pid=7001'
deny 'K6 kill -s 0 -s TERM 7000 (a later lethal signal)' 'kill -s 0 -s TERM 7000' 'claude pid=7001'
deny 'K6 kill -n 0 -n 15 7000 (a later lethal signal)' 'kill -n 0 -n 15 7000' 'claude pid=7001'
deny 'K6 /bin/kill -0 -s KILL 7000 (a later lethal signal)' '/bin/kill -0 -s KILL 7000' 'claude pid=7001'
deny 'K6 env kill -0 -s TERM 7000 (a later lethal signal)' 'env kill -0 -s TERM 7000' 'claude pid=7001'
deny 'K6 /bin/kill -0 --signal TERM 7000 (util-linux long option)' '/bin/kill -0 --signal TERM 7000' 'claude pid=7001'
deny 'K6 env kill -0 --signal KILL 7000 (util-linux long option)' 'env kill -0 --signal KILL 7000' 'claude pid=7001'
deny 'K6 timeout 5 kill -0 --signal KILL 7000 (util-linux long option)' 'timeout 5 kill -0 --signal KILL 7000' 'claude pid=7001'
deny 'K6 exec kill -0 --signal KILL 7000 (util-linux long option)' 'exec kill -0 --signal KILL 7000' 'claude pid=7001'
deny 'K6 /bin/kill -0 --timeout 100 KILL 7000 (util-linux long option)' '/bin/kill -0 --timeout 100 KILL 7000' 'claude pid=7001'
allow 'K6 kill -l' 'kill -l'
allow 'K6 kill %1 (job)' 'kill %1'
allow 'K6 kill -TERM "$CLAUDE_PID"' 'kill -TERM "$CLAUDE_PID"'
allow 'K6 kill $CLAUDE_PID' 'kill $CLAUDE_PID'
allow 'K6 kill 7900 (the chief itself)' 'kill 7900'
allow 'K6 kill 4242 (no such pid)' 'kill 4242'
allow 'K6 ls' 'ls'
deny 'K6 kill 7901 (a claude under the chief)' 'kill 7901' 'claude pid=7901 session=ACME-1-N9-sub'

MUT="$TMP/mut"
mkdir -p "$MUT/scripts/hooks"
for f in "$SCRIPT_DIR"/*; do ln -s "$f" "$MUT/scripts/hooks/${f##*/}"; done
rm "$MUT/scripts/hooks/guard-chief-kill.sh"
ln -s "$SCRIPT_DIR/../lib" "$MUT/scripts/lib"
ln -s "$SCRIPT_DIR/../lanes" "$MUT/scripts/lanes"
sed 's/^own_pid_exempt=1$/own_pid_exempt=0/' "$HOOK" > "$MUT/scripts/hooks/guard-chief-kill.sh"
if cmp -s "$HOOK" "$MUT/scripts/hooks/guard-chief-kill.sh"; then
    bad "K6 mutant: the own-pid exemption marker was not found in the guard"
else
    HOOK_SAVE=$HOOK
    HOOK="$MUT/scripts/hooks/guard-chief-kill.sh"
    deny 'K6 mutant: kill -TERM "$CLAUDE_PID" denies without the exemption' 'kill -TERM "$CLAUDE_PID"'
    deny 'K6 mutant: kill $CLAUDE_PID denies without the exemption' 'kill $CLAUDE_PID'
    deny 'K6 mutant: kill 7900 denies without the exemption' 'kill 7900'
    HOOK=$HOOK_SAVE
fi

allow 'K7 a worker session: kill 7000' 'kill 7000' SESSION_NAME_CMDLINE_FILE="$TMP/cmdline-worker"
allow 'K7 HIMMEL_CONSOLE_DOC unset: kill 7000' 'kill 7000' HIMMEL_CONSOLE_DOC=
allow 'K7 an unreadable name: kill 7100 (no claude)' 'kill 7100' SESSION_NAME_CMDLINE_FILE="$TMP/none" CLAUDE_PID=999999
deny  'K7 an unreadable name: kill 7000 (a claude)' 'kill 7000' 'claude pid=7001' SESSION_NAME_CMDLINE_FILE="$TMP/none" CLAUDE_PID=999999
payload=$(jq -nc --arg c 'kill 7000' '{tool_name:"Read",tool_input:{command:$c}}')
run_payload "$payload"
if [ "$RC" = 0 ]; then ok "K7 a non-Bash tool is left alone"; else bad "K7 a non-Bash tool: rc=$RC $OUT"; fi

allow 'K8 CHIEF_KILL_OK=1: kill 7000' 'kill 7000' CHIEF_KILL_OK=1
deny  'K8 CHIEF_KILL_OK=0: kill 7000' 'kill 7000' 'claude pid=7001' CHIEF_KILL_OK=0

deny  'F32 Ran: kill 4242 in a chief-route reply is refused' 'node scripts/handover/chief-route.ts reply "Stopped the stale waiter (pid 4242). Ran: kill 4242"'
allow 'F32 Ran: stopped pid 4242 with TERM in a chief-route reply passes' 'node scripts/handover/chief-route.ts reply "Stopped the stale waiter (pid 4242). Ran: stopped pid 4242 with TERM"'

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
