#!/usr/bin/env bash
# verify: fix
# mutate: scripts/t3/thread-list.sh::OWNERS="$OWNERS${owner%% *} "
# tools: jq
# evidence: the thread list, over a made-up /proc (https://man7.org) and T3 userdata folder, names on stderr the process id of a running T3 server that has no provider registry record, keeps its JSON on stdout, and prints no line when the server has a record
# not-shown: a station's live T3 Code server (https://github.com/pingdotgg/t3code) and its note, the files here being made up, and macOS, where the process half of the list is empty
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/t3/thread-list.sh ] || fail "no thread list at this ref"
command -v jq >/dev/null 2>&1 || fail "no jq"
list="$PWD/scripts/t3/thread-list.sh"
w="$(mktemp -d "${TMPDIR:?}/ev-13331.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

printf '#!/bin/sh\necho "[]"\n' >"$w/t3"
chmod +x "$w/t3"
mkdir -p "$w/proc/sys/kernel/random" "$w/proc/500" "$w/bare" "$w/known/provider-processes"
echo "boot-1" >"$w/proc/sys/kernel/random/boot_id"
echo "btime 1700000000" >"$w/proc/stat"
echo "500 (t3code) S 1 500 500 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 500 0" >"$w/proc/500/stat"
ln -s / "$w/proc/500/cwd"
for d in bare known; do printf '{"pid":500,"startedAt":"2023-11-14T22:13:30.123Z"}\n' >"$w/$d/server-runtime.json"; done
echo '{"version":1,"instanceId":"a","owner":{"pid":500,"startTime":"boot-1:500"},"processes":[]}' >"$w/known/provider-processes/a.json"

run() { T3_SEND_BIN="$w/t3" T3_SEND_PROJECT="$w" T3_PROC="$w/proc" T3_USERDATA="$w/$1" bash "$list" >"$w/$1.out" 2>"$w/$1.err"; }

bad=0
check() { if [ "$2" -eq 0 ]; then echo "   ok   $1"; else echo "   FAIL $1"; bad=1; fi; }

echo "One running T3 server, listed once without and once with its provider registry record"
run bare; check "without a record the list still exits 0" $?
run known; check "with a record the list exits 0" $?
[ "$(grep -c 'pid 500.*no provider registry record' "$w/bare.err")" = 1 ]; check "without a record one stderr line names the server's process id" $?
[ ! -s "$w/known.err" ]; check "with a record there is no line" $?
[ -s "$w/bare.out" ] && cmp -s "$w/bare.out" "$w/known.out"; check "the JSON on stdout is the same in both" $?
jq -e . "$w/bare.out" >/dev/null 2>&1; check "stdout is JSON" $?
[ "$bad" -eq 0 ] || { cat "$w/bare.err" "$w/known.err"; fail "the thread list did not name the server that has no record"; }
echo "EVIDENCE-CLAIM holds"
