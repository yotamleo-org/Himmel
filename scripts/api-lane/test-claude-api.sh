#!/usr/bin/env bash
# API launcher fixtures, dummy secrets and a stub claude only. Also runs the
# shift-spend readers (shift-spend.test.mjs): vendor-doc response fixtures, no live call.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
LANE="$REPO/scripts/api-lane"
LOGS="$(mktemp -d -t test-claude-api.XXXXXX)" || exit 1
trap 'rm -f "$LOGS"/*.log "$LOGS"/*.rc "$LOGS/bin/sleep"; rmdir "$LOGS/bin" "$LOGS"' EXIT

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
  "claude-api|1/2|claude-api.test.mjs"
  "claude-api|2/2|claude-api.test.mjs"
  "claude-api-ledger|1/2|claude-api-ledger.test.mjs"
  "claude-api-ledger|2/2|claude-api-ledger.test.mjs"
  "claude-api-routing|1/2|claude-api-routing.test.mjs"
  "claude-api-routing|2/2|claude-api-routing.test.mjs"
  "claude-api-chain|1/2|claude-api-chain.test.mjs"
  "claude-api-chain|2/2|claude-api-chain.test.mjs"
  "bulk-call|1/2|bulk-call.test.mjs"
  "bulk-call|2/2|bulk-call.test.mjs"
  "gemini-api|1/2|gemini-api.test.mjs"
  "gemini-api|2/2|gemini-api.test.mjs"
  "openai-api|1/1|openai-api.test.mjs"
  "station-fallback and shift-spend|1/1|station-fallback.test.mjs shift-spend.test.mjs"
)

mkdir "$LOGS/bin" || exit 1
cat >"$LOGS/bin/sleep" <<EOF
#!/bin/sh
real="$(command -v sleep)"
EOF
cat >>"$LOGS/bin/sleep" <<'EOF'
if [ -n "${STUB_HOLD:-}" ] && [ "${QMD_KILL_GRACE_SECS:-}" = 1 ]; then
  n=0
  if [ "$1" = 2 ]; then
    while [ ! -s "$STUB_LOG" ] && [ "$n" -lt 600 ]; do "$real" 0.1; n=$((n + 1)); done
    "$real" 2
    : >"$STUB_HOLD.deadline"
    exit 0
  elif [ "$1" = 1 ] && [ -e "$STUB_HOLD.deadline" ]; then
    while ! grep -q '"status": *"settled"' "$HIMMEL_API_CREDIT_STATE" 2>/dev/null && [ "$n" -lt 600 ]; do "$real" 0.1; n=$((n + 1)); done
  fi
fi
exec "$real" "$@"
EOF
chmod +x "$LOGS/bin/sleep"
export PATH="$LOGS/bin:$PATH"

run_shard() {
  local idx="$1" part="$2" files="$3" f paths=()
  for f in $files; do paths+=("$LANE/$f"); done
  CLAUDE_API_TEST_PART="$part" bash "$REPO/scripts/lib/js-tests-end.sh" -- node --test --test-concurrency=2 "${paths[@]}" >"$LOGS/$idx.log" 2>&1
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
  if grep -qF "✔ $LANE/" "$LOGS/$i.log" 2>/dev/null; then echo "FAIL: ${SPECS[$i]} registered no case in one of its files"; rc=1; fi
done
show
exit "$rc"
