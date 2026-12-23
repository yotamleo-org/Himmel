#!/usr/bin/env bash
# evidence: The harness runs the real bridge poller against a fake of the Bot API (https://core.telegram.org/bots/api) and a stub T3 command, prints one row per Telegram path with no failing row, shows a reply-group approval stored and a chief command delivered to the thread, and reports unbuilt slices as not built.
# verify: feature
# not-shown: a real chat on the Bot API (https://core.telegram.org/bots/api), a real T3 thread (the --throwaway-thread flag), and the model runs behind the private chat and the front desk
# mutate: scripts/telegram/e2e/world.ts::thread: sends.find(
# tools: bun
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/telegram/e2e/harness.ts ] || fail "no harness at this ref"

tmp="$(mktemp -d "${TMPDIR:?}/ev-tg-e2e.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'find "$tmp" -delete 2>/dev/null' EXIT

echo "1. every row against the real poller"
TMPDIR="$tmp" bun scripts/telegram/e2e/harness.ts --json "$tmp/rows.json" >"$tmp/table" 2>"$tmp/err"
rc=$?
echo "   exit $rc"
[ -s "$tmp/rows.json" ] || fail "no result file: $(head -c 400 "$tmp/err")"
jq -r '.[] | "   \(.id) \(.status)"' "$tmp/rows.json"
[ "$rc" -eq 0 ] || fail "a row failed"
[ "$(jq '[.[].id] | unique | length' "$tmp/rows.json")" -ge 31 ] || fail "a path is missing from the table"
[ "$(jq '[.[] | select(.id == "1.6" or .id == "1.13") | select(.status != "fail")] | length' "$tmp/rows.json")" = 2 ] || fail "the command or approval row failed"
[ "$(jq '[.[] | select(.id == "1.6") | .ms.thread | select(. != null)] | length' "$tmp/rows.json")" = 1 ] || fail "the command was not delivered to the thread"
echo "2. the HTTP front and the poller behind it"
TMPDIR="$tmp" bun test ./scripts/telegram/e2e/harness.test.ts -t 'HTTP|HTTP callers share' >"$tmp/test" 2>&1
rc=$?
echo "   exit $rc"
[ "$rc" -eq 0 ] || fail "the HTTP front tests failed: $(tail -c 400 "$tmp/test")"
echo "EVIDENCE-CLAIM holds"
