#!/usr/bin/env bash
# Throwaway: one case of the rented-machine check, line by line.
set -u
export TRC="$RUNNER_TEMP/trc"; mkdir -p "$TRC" "$RUNNER_TEMP/h"
start=$SECONDS
HOME="$RUNNER_TEMP/h" bash scripts/cr/test-pr-check-offbox.sh "$NAME" > "$RUNNER_TEMP/out" 2>&1
echo "AB|after|$NAME|rc $?|seconds $((SECONDS - start))"
grep '^FAIL' "$RUNNER_TEMP/out" | head
python3 -I scripts/ci/off-sum.py "$TRC"
