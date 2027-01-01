#!/usr/bin/env bash
# Promise: the state DB CLI, lifecycle, shadow assessors, roster, clock and metrics pass LC1 to LC12 and SD1 to SD22.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
if [ "$(uname -s)" != Linux ]; then
  echo "SKIP - the state DB CLI needs flock and /proc (Linux)"
  exit 0
fi
# shellcheck source=../lib/himmel-tmp.sh
. "$REPO/scripts/lib/himmel-tmp.sh"
scratch="$(himmel_tmp_mkdir state-shadow)" || exit 1
running="$scratch/running"
pid=""
trap '[ -z "$pid" ] || kill -KILL -- "-$pid" 2>/dev/null; rm -rf "$scratch"' EXIT
echo 'setup, before the first case' > "$running" || exit 1
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
set -m
STATE_SHADOW_RUNNING="$running" node "$REPO/scripts/state/tests/shadow.test.mjs" </dev/null &
pid=$!
set +m
wait "$pid"
rc=$?
name="$(cat "$running")" || name='unknown, marker unreadable'
if [ "$rc" -gt 128 ] || [ -n "$name" ]; then
  signal=none
  [ "$rc" -le 128 ] || signal="SIG$(kill -l "$rc")"
  echo "FAIL state-shadow: the test process ended early: exit code $rc, signal $signal, test running: ${name:-none}"
  [ "$rc" -ne 0 ] || rc=1
fi
exit "$rc"
