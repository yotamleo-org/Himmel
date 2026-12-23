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
bun run - "$tmp/rows.json" <<'JS' || fail "the table is not what the claim says"
const rows = await Bun.file(process.argv.at(-1)).json();
for (const r of rows) console.log(`   ${r.id} ${r.status}`);
const ids = "1.1 1.2 1.3 1.4a 1.4b 1.4c 1.4d 1.5 1.6 1.7 1.8 1.9 1.10 1.11 1.12 1.13 1.14 1.15 1.16 M1 M2 2.1 2.2 2.3 2.4 2.5 2.6 2.7 2.8 2.9 2.10".split(" ");
const row = (id) => rows.find((r) => r.id === id);
const gone = ids.filter((id) => !row(id));
const why = gone.length ? `missing from the table: ${gone}` : ["1.6", "1.13"].some((id) => row(id).status === "fail") ? "the command or approval row failed" : row("1.6").ms.thread === null ? "the command was not delivered to the thread" : "";
if (why) { console.log(why); process.exit(1); }
JS
[ "$rc" -eq 0 ] || fail "a row failed"
echo "2. the HTTP front, and sudo refused in the harness"
TMPDIR="$tmp" bun test ./scripts/telegram/e2e/harness.test.ts -t 'HTTP|sudo|row 1' >"$tmp/test" 2>&1
rc=$?
echo "   exit $rc"
[ "$rc" -eq 0 ] || fail "the HTTP front or sudo tests failed: $(tail -c 400 "$tmp/test")"
echo "EVIDENCE-CLAIM holds"
