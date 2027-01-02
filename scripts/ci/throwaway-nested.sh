#!/usr/bin/env bash
# Throwaway: one test with a clock on every line of it and of the bash programs it starts.
set -u
suite="$1"
w="$RUNNER_TEMP/times"
export HOME="$w/home"
mkdir -p "$HOME"
TIMEFORMAT='PLAIN real %R user %U sys %S'
time bash "$suite" > "$w/plain" 2>&1
echo "RC $? cases $(grep -ciE '^ *(ok|pass)' "$w/plain")"
mkfifo "$w/trace"
python3 scripts/ci/throwaway-nested.py "$w/trace" "$(basename "$suite")" &
exec 97> "$w/trace"
TIMEFORMAT='TRACED real %R'
export BASH_XTRACEFD=97 PS4='+@${EPOCHREALTIME} ${BASH_SOURCE[0]##*/}:${LINENO} ${BASH_LINENO[@]: -2:1} @ '
time env SHELLOPTS=xtrace bash "$suite" > "$w/out" 2>&1
echo "RC $?"
exec 97>&-
wait
