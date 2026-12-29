#!/usr/bin/env bash
# verify: fix
# mutate: scripts/telegram/chief-route.ts::if (sent.down && w.file && (c.cli || held.waits)) return park(w, why);
# tools: bun
# evidence: a Telegram line written while T3 is down arrives once after T3 is back, under the id of its Telegram message, with no notice while it waits and one naming the chief when it arrives, and a line that waits when lockdown is set is never sent. (message id: https://core.telegram.org/bots/api#message)
# not-shown: a real T3 server, a real Telegram chat, the live bridge and its one-second timer (T3 and the clock of the retry are faked), and how long a real T3 outage lasts (the notice call is https://core.telegram.org/bots/api#sendmessage)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

w="$(mktemp -d "${TMPDIR:?}/ev-line-waits.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

cat >"$w/probe.ts" <<'TS'
import { rmSync, writeFileSync } from "node:fs";
const { registerT3Chief, routeToConsole, chiefDeliveriesIdle, sendWaiting, noteLockdown } = await import(`${process.cwd()}/scripts/telegram/chief-route.ts`);
const root = process.argv[2];
let now = Date.now();
Date.now = () => now;
const thread = "11111111-1111-4111-8111-111111111111";
await registerT3Chief(root, "demo-chief", thread);
let up = true;
const sent: string[] = [];
const said: string[] = [];
const t3 = async (args: string[]) => {
  if (!up) throw new Error("down");
  return JSON.stringify(args[1] === "list"
    ? [{ threadId: thread, title: "Epoch chief", providerInstanceId: "claudeAgent_claude_chief", settled: false, pinned: true, parentThreadId: null }]
    : { messages: [] });
};
const send = async (_to: string, text: string, key?: string) => {
  if (!up) return { ok: false, detail: "thread show failed", down: true };
  sent.push(`${key} ${text}`);
  return { ok: true, detail: "" };
};
const write = async (id: number, text: string) => {
  await routeToConsole(root, { from: 7, chat_id: 7, message_id: id }, { kind: "console", name: "demo-chief", text, thread: true }, async (_chat: number, line: string) => { said.push(line); }, send, { t3 });
  await chiefDeliveriesIdle?.();
};
const retry = async () => { sendWaiting?.(root, Date.now() + 60_000); await chiefDeliveriesIdle?.(); };

up = false;
await write(41, "status please");
await retry();
console.log(`told the operator while T3 is down: ${said.join(" | ") || "nothing"}`);
if (said.length) process.exit(1);
up = true;
await retry();
await retry();
console.log(`sent to T3 after it is back: ${sent.join(" | ") || "nothing"}`);
console.log(`told the operator then: ${said.join(" | ") || "nothing"}`);
if (sent.length !== 1 || sent[0] !== "tg:7:41 [telegram from=7 chat=7 msg=41] status please" || said.join() !== "→ T3 chief demo-chief") process.exit(1);
said.length = 0;

up = false;
await write(42, "go ahead");
writeFileSync(`${root}/lockdown`, "locked\n");
await retry();
rmSync(`${root}/lockdown`);
up = true;
await retry();
console.log(`sent to T3 after a lockdown: ${sent.slice(1).join(" | ") || "nothing"}`);
if (sent.length !== 1) process.exit(1);

up = false;
now += 1000;
await write(43, "and this one");
if (said.length !== 1) process.exit(1);
writeFileSync(`${root}/lockdown`, "locked\n");
noteLockdown?.(root);
rmSync(`${root}/lockdown`);
up = true;
await retry();
console.log(`sent to T3 after a lockdown that was lifted before the next retry: ${sent.slice(1).join(" | ") || "nothing"}`);
if (sent.length !== 1) process.exit(1);
TS

printf '{"allowFrom":["7"]}' >"$w/access.json"
TELEGRAM_ACCESS_PATH="$w/access.json" T3_SEND_BIN=/nonexistent BRIDGE_ROOT="$w/bridge" bun "$w/probe.ts" "$w/bridge" || fail "the line did not wait for T3 and arrive once, or a waiting line outlived a lockdown"

echo "EVIDENCE-CLAIM holds"
