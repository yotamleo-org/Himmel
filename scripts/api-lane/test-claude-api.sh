#!/usr/bin/env bash
# API launcher fixtures, dummy secrets and a stub claude only. Also runs the
# shift-spend readers (shift-spend.test.mjs): vendor-doc response fixtures, no live call.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
LANE="$REPO/scripts/api-lane"
LOGS="$(mktemp -d -t test-claude-api.XXXXXX)" || exit 1
trap 'rm -f "$LOGS"/*.log "$LOGS"/*.rc; rmdir "$LOGS"' EXIT

JOBS="${API_LANE_TEST_JOBS:-}"
if [[ ! "$JOBS" =~ ^[1-9][0-9]?$ ]]; then
  JOBS="$(getconf _NPROCESSORS_ONLN 2>/dev/null)"
  [[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || JOBS=3
  [ "$JOBS" -ge 3 ] || JOBS=3
  [ "$JOBS" -le 8 ] || JOBS=8
fi

SPECS=(
  "judge-call|1/4|judge-call.test.mjs"
  "judge-call|2/4|judge-call.test.mjs"
  "judge-call|3/4|judge-call.test.mjs"
  "judge-call|4/4|judge-call.test.mjs"
  "claude-api|1/6|claude-api.test.mjs"
  "claude-api|2/6|claude-api.test.mjs"
  "claude-api|3/6|claude-api.test.mjs"
  "claude-api|4/6|claude-api.test.mjs"
  "claude-api|5/6|claude-api.test.mjs"
  "claude-api|6/6|claude-api.test.mjs"
  "bulk-call|1/2|bulk-call.test.mjs"
  "bulk-call|2/2|bulk-call.test.mjs"
  "gemini-api|1/2|gemini-api.test.mjs"
  "gemini-api|2/2|gemini-api.test.mjs"
  "openai-api|1/1|openai-api.test.mjs"
  "station-fallback and shift-spend|1/1|station-fallback.test.mjs shift-spend.test.mjs"
)

run_shard() {
  local idx="$1" part="$2" files="$3" f paths=()
  for f in $files; do paths+=("$LANE/$f"); done
  CLAUDE_API_TEST_PART="$part" node --test --test-concurrency=2 "${paths[@]}" >"$LOGS/$idx.log" 2>&1
  echo "$?" >"$LOGS/$idx.rc"
}

show() {
  local i name part files
  for i in "${!SPECS[@]}"; do
    IFS='|' read -r name part files <<<"${SPECS[$i]}"
    [ -e "$LOGS/$i.log" ] || continue
    echo "== $name part $part"
    cat "$LOGS/$i.log"
  done
}

pids=()
trap 'for p in ${pids[@]+"${pids[@]}"}; do pkill -P "$p" 2>/dev/null; kill "$p" 2>/dev/null; done; show; exit 143' TERM INT
running=()
for i in "${!SPECS[@]}"; do
  IFS='|' read -r name part files <<<"${SPECS[$i]}"
  while [ "${#running[@]}" -ge "$JOBS" ]; do
    still=()
    for p in "${running[@]}"; do kill -0 "$p" 2>/dev/null && still+=("$p"); done
    running=(${still[@]+"${still[@]}"})
    [ "${#running[@]}" -lt "$JOBS" ] || sleep 0.2
  done
  run_shard "$i" "$part" "$files" &
  pids+=("$!")
  running+=("$!")
done
for p in "${pids[@]}"; do wait "$p"; done

rc=0
for i in "${!SPECS[@]}"; do
  [ "$(cat "$LOGS/$i.rc" 2>/dev/null)" = 0 ] || rc=1
done
show
exit "$rc"
