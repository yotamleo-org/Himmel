#!/usr/bin/env bash
# verify: feature
# mutate: scripts/telegram/chief-route.ts::await appendOutboxLine(root, last.chat as number, { reaction: "👍", message_id: last.message_id });
# tools: bun
# evidence: a plain Telegram line reaches the chief thread T3 names with nothing registered, and ack queues one reaction line for it with no text, and the merge step's trust list now covers the live chief file and its test. (reaction: https://core.telegram.org/bots/api#setmessagereaction)
# not-shown: a real T3 server, and Telegram showing the reaction (both are faked; the reaction call is https://core.telegram.org/bots/api#setmessagereaction)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

w="$(mktemp -d "${TMPDIR:?}/ev-live-chief.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

cat >"$w/probe.ts" <<'TS'
const { routeToConsole, ackLastLine, chiefDeliveriesIdle } = await import(`${process.cwd()}/scripts/telegram/chief-route.ts`);
const root = process.argv[2];
const thread = "11111111-1111-4111-8111-111111111111";
const t3 = async (args: string[]) => JSON.stringify(args[1] === "list"
  ? [{ threadId: thread, title: "Epoch chief", providerInstanceId: "claudeAgent_claude_chief", settled: false, pinned: true, parentThreadId: null }]
  : { messages: [] });
const sent: string[] = [];
const said: string[] = [];
await routeToConsole(root, { from: 7, chat_id: 7, message_id: 41 }, { kind: "console", name: "", text: "status please" },
  async (_chat: number, text: string) => { said.push(text); }, async (to: string, text: string) => { sent.push(`${to} ${text}`); return { ok: true, detail: "" }; }, { t3 });
await chiefDeliveriesIdle?.();
console.log(`told the operator: ${said.join(" | ")}`);
console.log(`sent to T3: ${sent.join(" | ") || "nothing"}`);
if (said.join() !== "→ T3 chief Epoch chief" || sent.length !== 1 || !sent[0].startsWith(thread)) process.exit(1);
await ackLastLine(root, thread);
const line = (await Bun.file(`${root}/sessions/__chat__/outbox.jsonl`).text().catch(() => "")).trim();
console.log(`outbox after ack: ${line || "empty"}`);
if (line !== '{"reaction":"👍","message_id":41}') process.exit(1);
TS

printf '{"allowFrom":["7"]}' >"$w/access.json"
TELEGRAM_ACCESS_PATH="$w/access.json" T3_SEND_BIN=/nonexistent BRIDGE_ROOT="$w/bridge" bun "$w/probe.ts" "$w/bridge" || fail "the line did not reach the chief thread, or ack did not queue the one reaction line"

list="${EVIDENCE_REPO:-.}/scripts/ci/ci-trust-paths.txt"
[ -r "$list" ] || { echo "EVIDENCE-SETUP no trust list at $list"; exit 2; }
patterns="$(grep -vE '^[[:space:]]*(#|$)' "$list")" || { echo "EVIDENCE-SETUP the trust list is empty"; exit 2; }
listed() {
    local got=no
    if grep -qE -- "$patterns" <<<"scripts/telegram/$2"; then got=yes; fi
    echo "scripts/telegram/$2: trust path $got (want $1)"
    [ "$got" = "$1" ] || fail "the trust list does not cover exactly the live chief file and its test"
}
listed yes chief-route.ts
listed yes live-chief.ts
listed yes live-chief.test.ts
listed no live-chief.md

echo "EVIDENCE-CLAIM holds"
