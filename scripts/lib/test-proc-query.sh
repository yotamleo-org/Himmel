#!/usr/bin/env bash
# Promise: with /proc unavailable (macOS) a live process's parent, start, command and cwd are still read, and a gone pid is not.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export PROC_QUERY_PORTABLE=1
# shellcheck source=scripts/lib/proc-query.sh
. "$HERE/proc-query.sh" || { echo "FAIL - proc-query.sh does not load"; exit 1; }

TMP="$(mktemp -d "${TMPDIR:-$HOME}/himmel-proc-query.XXXXXX")" || exit 1
TMP="$(cd -P "$TMP" && pwd -P)" || exit 1
pid=""
trap '[ -z "$pid" ] || kill -KILL "$pid" 2>/dev/null; rm -rf "$TMP"' EXIT

fails=0
check() { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails + 1)); fi; }

(cd "$TMP" && exec sleep 30) &
pid=$!
n=0
while [ "$(proc_comm "$pid")" != sleep ] && [ "$n" -lt 50 ]; do sleep 0.1; n=$((n + 1)); done

check "portable path is the one under test" "$(proc_has_procfs && echo procfs || echo portable)" portable
check "parent of a live process" "$(proc_ppid "$pid")" "$$"
check "command name" "$(proc_comm "$pid")" sleep
check "command line" "$(proc_cmdline "$pid")" "sleep 30"
check "working directory" "$(proc_cwd "$pid")" "$TMP"
start="$(proc_start "$pid")"
shape=word
case "$start" in ''|*[[:space:]]*) shape=bad ;; esac
check "start is one non-empty word" "$shape" word
check "start is stable" "$(proc_start "$pid")" "$start"

kill -KILL "$pid"
wait "$pid" 2>/dev/null
check "HIMMEL_FORCE_DARWIN=1 also selects the portable path" "$(PROC_QUERY_PORTABLE=0 HIMMEL_FORCE_DARWIN=1 bash -c '. "$1" && { proc_has_procfs && echo procfs || echo portable; }' _ "$HERE/proc-query.sh")" portable
check "a gone pid has no start" "$(proc_start "$pid" || echo none)" none
check "a gone pid has no command line" "$(proc_cmdline "$pid" || echo none)" none
check "a non-numeric pid is refused" "$(proc_ppid 'x;1' || echo none)" none
pid=""

sp="$TMP/claude-$(id -u)/proj/sess/scratchpad"
mkdir -p "$sp"
(cd "$sp" && exec sleep 30) &
pid=$!
n=0
while [ "$(proc_cwd "$pid")" != "$sp" ] && [ "$n" -lt 50 ]; do sleep 0.1; n=$((n + 1)); done
out="$(env -u HIMMEL_WORKER -u HIMMEL_CONSOLE_LEG STOP_WORKER_PROCESSES_ROOT="$TMP" bash "$HERE/../handover/chief-kit/stop-worker-processes.sh" "$sp" --live 2>&1)"
check "stop-worker-processes ends the scratchpad's process" "${out##*$'\n'}" "matched=1 stopped=1 killed=0 remaining=0"
wait "$pid" 2>/dev/null
check "the process ended by TERM" "$?" 143
pid=""

if [ "$fails" -eq 0 ]; then echo "PASS - test-proc-query.sh"; exit 0; fi
echo "FAIL - test-proc-query.sh ($fails failure(s))"
exit 1
