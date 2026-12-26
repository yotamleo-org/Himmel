#!/usr/bin/env bash
# evidence: The Telegram harness saves its report in the caller's folder for a relative --json path, with one result per path, a stored approval and a command delivered to the thread.
# verify: fix
# not-shown: a real chat on the Bot API (https://core.telegram.org/bots/api), a real T3 thread (the --throwaway-thread flag), and the model runs behind the private chat and the front desk
# mutate: scripts/telegram/e2e/harness.ts::args[jsonIdx + 1] = resolve(
# tools: bun
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || exit 2
harness="$PWD/scripts/telegram/e2e/harness.ts"
[ -f "$harness" ] || exit 2

tmp="$(mktemp -d "${TMPDIR:?}/ev-tg-e2e.XXXXXX")" || exit 2 # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'find "$tmp" -delete 2>/dev/null' EXIT

echo "1. every row against the real poller with a relative report path"
(cd "$tmp" && TMPDIR="$tmp" bun "$harness" --json rows.json) >"$tmp/table" 2>"$tmp/err"
rc=$?
echo "   exit $rc"
[ "$rc" -eq 0 ] || exit 2
[ -s "$tmp/rows.json" ] || fail "no report in the caller's folder"
bun run - "$tmp/rows.json" 2>"$tmp/err" <<'JS' || exit 2
const rows = await Bun.file(process.argv.at(-1)).json();
for (const r of rows) console.log(`   ${r.id} ${r.status}`);
const ids = "1.1 1.2 1.3 1.4a 1.4b 1.4c 1.4d 1.5 1.6 1.7 1.8 1.9 1.10 1.11 1.12 1.13 1.14 1.15 1.16 M1 M2 2.1 2.2 2.3 2.4 2.5 2.6 2.7 2.8 2.9 2.10".split(" ");
const row = (id) => rows.find((r) => r.id === id);
const gone = ids.filter((id) => !row(id));
const why = gone.length ? `missing from the table: ${gone}` : ["1.6", "1.13"].some((id) => row(id).status === "fail") ? "the command or approval row failed" : row("1.6").ms.thread === null ? "the command was not delivered to the thread" : "";
if (why) { console.log(why); process.exit(1); }
JS
echo "2. the HTTP front, and sudo refused in the harness"
TMPDIR="$tmp" bun test ./scripts/telegram/e2e/harness.test.ts -t 'HTTP|sudo|row ' >"$tmp/test" 2>&1
rc=$?
echo "   exit $rc"
[ "$rc" -eq 0 ] || exit 2
echo "EVIDENCE-CLAIM holds"
