#!/usr/bin/env bash
# API launcher fixtures, dummy secrets and a stub claude only. Also runs the
# shift-spend readers (shift-spend.test.mjs): vendor-doc response fixtures, no live call.
# Platform guard: bash + node on local files; Linux verified.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
if [ "$(uname -s)" = Darwin ]; then
  echo "SKIP - macOS lacks flock and /proc, which bulk-call.sh needs; tracked by HIMMEL-7252 (the shift-spend readers need neither and still run)"
  exec node --test "$REPO/scripts/api-lane/shift-spend.test.mjs"
fi
PARTS=3
LOGS="$(mktemp -d "${TMPDIR:-/tmp}/test-claude-api.XXXXXX")" || exit 1
trap 'rm -f "$LOGS"/*.log; rmdir "$LOGS"' EXIT
pids=()
for k in $(seq 1 "$PARTS"); do
  CLAUDE_API_TEST_PART="$k/$PARTS" node --test "$REPO/scripts/api-lane/claude-api.test.mjs" >"$LOGS/part$k.log" 2>&1 &
  pids+=("$!")
done
node --test --test-concurrency=2 "$REPO/scripts/api-lane/judge-call.test.mjs" "$REPO/scripts/api-lane/station-fallback.test.mjs" "$REPO/scripts/api-lane/bulk-call.test.mjs" "$REPO/scripts/api-lane/shift-spend.test.mjs" "$REPO/scripts/api-lane/openai-api.test.mjs" "$REPO/scripts/api-lane/gemini-api.test.mjs" >"$LOGS/rest.log" 2>&1 &
pids+=("$!")
show() {
  for k in $(seq 1 "$PARTS"); do echo "== claude-api.test.mjs part $k/$PARTS"; cat "$LOGS/part$k.log"; done
  echo "== the other api-lane test files"; cat "$LOGS/rest.log"
}
trap 'kill "${pids[@]}" 2>/dev/null; show; exit 143' TERM INT
rc=0
for p in "${pids[@]}"; do wait "$p" || rc=1; done
show
exit "$rc"
