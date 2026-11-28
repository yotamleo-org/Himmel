import { expect, test } from "bun:test";
import { mkdtempSync, mkdirSync, writeFileSync, readFileSync, existsSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { handleInbound, routeInbound, replyViaOutbox, flushOutboxes, type ChatRoutes } from "./poller";
import { rememberSent, sentRecord, pruneSentLedger, sentLedgerPath, SENT_LEDGER_MAX_RECORDS, type ConsoleRouteGate } from "./chief-route";
import { dispatchReplyChat, replyGroupOf } from "./reply-chat";
import type { Access } from "./gate";
import type { Routes } from "./routes";

const OP = 7;
const NEEDS = -5412364578;
const GO = -5194193080;
const NAME = "HIMMEL-nextleg-2026-11-28A-chief";
const OTHER = "HIMMEL-nextleg-2026-11-28B-chief";
const ACCESS: Access = { allowFrom: [String(OP)], groups: { [String(NEEDS)]: { mode: "reply", allowFrom: [String(OP)] }, [String(GO)]: { mode: "reply", allowFrom: [String(OP)] } } };
const ROUTES = (defaultChief: string | null = OTHER): Routes => ({
  chats: { "needs-you": { value: String(NEEDS), state: "reply", from: "config.json" }, "go-grants": { value: String(GO), state: "reply", from: "config.json" } },
  defaultChief, problem: null,
});

function bridge(): string {
  const r = mkdtempSync(join(tmpdir(), "reply-chat-"));
  mkdirSync(join(r, "consoles"), { recursive: true });
  for (const n of [NAME, OTHER]) {
    const f = join(r, "consoles", `${n}.md`);
    writeFileSync(f, "");
    writeFileSync(f + ".wait", `hb=${Math.floor(Date.now() / 1000)} pid=123 key=- tick=- state=waiting\n`);
    writeFileSync(f + ".meta.json", JSON.stringify({ bucket: "himmel", project: "/repos/himmel" }));
  }
  return r;
}
const inbox = (r: string, n: string) => readFileSync(join(r, "consoles", `${n}.md`), "utf8");
const msg = (text: string, extra: Record<string, unknown> = {}) => ({ from: OP, chat_id: NEEDS, text, ts: Math.floor(Date.now() / 1000), caption: false, forwarded: false, message_id: 900, ...extra });

async function deliver(r: string, m: ReturnType<typeof msg>, routes = ROUTES()) {
  const replies: string[] = []; const ran: string[] = [];
  const gate: ConsoleRouteGate = { authorize: (from, chat) => from === OP && [OP, NEEDS, GO].includes(chat), reply: (chat, text, name, replyTo) => replyViaOutbox(r, chat, text, name, replyTo) };
  const chatRoutes: ChatRoutes = {
    reply: async (x) => {
      const group = replyGroupOf(x.chat_id, ACCESS, routes);
      if (!group) return false;
      await dispatchReplyChat({ root: r, access: () => ACCESS, routes: () => routes, gate, locked: () => false, log: () => {} }, x, group);
      return true;
    },
  };
  await routeInbound(m, chatRoutes, (x) => handleInbound(r, x, async (s) => { ran.push(s); }, { authorize: gate.authorize, enabledOps: new Set(["arm-resume"]), fire: () => {} }, async () => "spawn-high", (from) => from === OP, undefined, undefined, undefined, gate));
  await flushOutboxes(r, async (_chat, text) => { replies.push(text); return 777; });
  return { replies, ran };
}

test("a reply to a held line reaches the chief that sent it, word for word, with no run", async () => {
  const r = bridge();
  await rememberSent(r, NEEDS, 500, { console: NAME, kind: "hold-ask-operator", text: "HIMMEL-11176 held: pick A or B" });
  const { ran } = await deliver(r, msg("take B\nand keep the tests", { reply_to_message_id: 500, reply_to_bot: true }));
  expect(inbox(r, NAME)).toContain(`[telegram from=${OP} chat=${NEEDS} reply_to=500`);
  expect(inbox(r, NAME)).toContain("] take B ⏎ and keep the tests\n");
  expect(inbox(r, OTHER)).toBe("");
  expect(ran).toEqual([]);
});

test("a line with no console goes to default_chief, never to the newest chief", async () => {
  const r = bridge();
  await deliver(r, msg("what is blocking the release?"));
  expect(inbox(r, OTHER)).toContain("] what is blocking the release?\n");
  expect(inbox(r, NAME)).toBe("");
  const none = bridge();
  const { replies } = await deliver(none, msg("anyone?"), ROUTES(null));
  expect(inbox(none, NAME) + inbox(none, OTHER)).toBe("");
  expect(replies.join("\n")).toContain("telegram.default_chief is not set");
});

test("/go, /push, /halt and /chief in a reply chat do nothing", async () => {
  for (const text of ["/go N1490", "/push N1490", "/halt", `/chief ${NAME} go`]) {
    const r = bridge();
    const { ran, replies } = await deliver(r, msg(text));
    expect(inbox(r, NAME) + inbox(r, OTHER), text).toBe("");
    expect(ran, text).toEqual([]);
    expect(replies.join("\n"), text).toContain("does not run in a reply group");
  }
});

test("a non-operator, an anonymous admin, a sent-as-chat post, a forward or a caption in a reply chat is ignored", async () => {
  for (const extra of [{ from: 999 }, { from: 1087968824 }, { sender_chat: NEEDS }, { forwarded: true }, { caption: true }]) {
    const r = bridge();
    await rememberSent(r, NEEDS, 500, { console: NAME, text: "held" });
    const { ran, replies } = await deliver(r, msg("take B", { reply_to_message_id: 500, reply_to_bot: true, ...extra }));
    expect(inbox(r, NAME) + inbox(r, OTHER), JSON.stringify(extra)).toBe("");
    expect(ran).toEqual([]);
    expect(replies).toEqual([]);
  }
});

test("a code-shaped line in a reply chat is held, never copied to a chief", async () => {
  for (const text of ["approve abcdefgh K7QF 123456", "K7QF 123 456", "123456"]) {
    const r = bridge();
    await rememberSent(r, NEEDS, 500, { console: NAME, text: "held" });
    const { replies } = await deliver(r, msg(text, { reply_to_message_id: 500, reply_to_bot: true }));
    expect(inbox(r, NAME) + inbox(r, OTHER), text).toBe("");
    expect(replies.join("\n"), text).toContain("held");
  }
  const r = bridge();
  await deliver(r, msg("ship it on 2026-12-01 after PR 6237"));
  expect(inbox(r, OTHER)).toContain("] ship it on 2026-12-01 after PR 6237\n");
});

test("go-grants forwards nothing: bypass-launchd reads the go from the inbound journal", async () => {
  const r = bridge();
  const { ran, replies } = await deliver(r, msg("go ABC234", { chat_id: GO }));
  expect(inbox(r, NAME) + inbox(r, OTHER)).toBe("");
  expect(ran).toEqual([]);
  expect(replies).toEqual([]);
});

test("the DM path is unchanged: a DM line still starts a bounded run", async () => {
  const r = bridge();
  const { ran } = await deliver(r, msg("hello there", { chat_id: OP }));
  expect(ran).toEqual(["__chat__"]);
  expect(inbox(r, NAME) + inbox(r, OTHER)).toBe("");
});

test("a chat listed without mode reply, or a config chat that is not state reply, is not a reply chat", () => {
  const plain: Access = { allowFrom: [String(OP)], groups: { [String(NEEDS)]: {} } };
  expect(replyGroupOf(NEEDS, plain, ROUTES())).toBeNull();
  const out: Routes = { chats: { "needs-you": { value: String(NEEDS), state: "out", from: "config.json" } }, defaultChief: null, problem: null };
  expect(replyGroupOf(NEEDS, ACCESS, out)).toBeNull();
  expect(replyGroupOf(NEEDS, ACCESS, ROUTES())).toBe("needs-you");
});

test("the flush writes a sent record with kind, console, ticket, PR and the first 1 KB of text", async () => {
  const r = bridge();
  await replyViaOutbox(r, NEEDS, `PR 6237 not merged for HIMMEL-11176 ${"x".repeat(3000)}`, NAME, undefined, undefined, undefined, undefined, true, undefined, "merge-blocked");
  await flushOutboxes(r, async () => 4242);
  const rec = await sentRecord(r, NEEDS, 4242);
  expect(rec).toMatchObject({ message_id: 4242, chat: NEEDS, kind: "merge-blocked", console: NAME, ticket: "HIMMEL-11176", pr: 6237 });
  expect(Buffer.byteLength(rec!.text, "utf8")).toBeLessThanOrEqual(1024);
  expect(existsSync(join(r, "consoles", "replies", `${NEEDS}_4242.json`))).toBe(true);
});

test("the sent ledger is pruned at 14 days and at 5000 records", async () => {
  const r = bridge();
  const now = Date.parse("2026-11-28T12:00:00Z");
  const rows = [JSON.stringify({ at: new Date(now - 15 * 86400_000).toISOString(), message_id: 1, chat: OP, text: "old" })];
  for (let i = 0; i < SENT_LEDGER_MAX_RECORDS + 10; i++) rows.push(JSON.stringify({ at: new Date(now - 60_000).toISOString(), message_id: 10 + i, chat: OP, text: "t" }));
  writeFileSync(sentLedgerPath(r), rows.join("\n") + "\n");
  await pruneSentLedger(r, now);
  const kept = readFileSync(sentLedgerPath(r), "utf8").trim().split("\n").map((l) => JSON.parse(l));
  expect(kept).toHaveLength(SENT_LEDGER_MAX_RECORDS);
  expect(kept.some((k) => k.text === "old")).toBe(false);
  expect(kept.at(-1).message_id).toBe(10 + SENT_LEDGER_MAX_RECORDS + 9);
});

test("a record appended while the ledger is being pruned is kept", async () => {
  const r = bridge();
  const now = Date.parse("2026-11-28T12:00:00Z");
  const rows: string[] = [];
  for (let i = 0; i < 2000; i++) rows.push(JSON.stringify({ at: new Date(now - 60_000).toISOString(), message_id: 10 + i, chat: OP, text: "t" }));
  writeFileSync(sentLedgerPath(r), rows.join("\n") + "\n");
  const appended = Array.from({ length: 5 }, (_, i) => rememberSent(r, OP, 90_000 + i, { text: `late ${i}` }, now));
  await Promise.all([pruneSentLedger(r, now), ...appended]);
  const ids = readFileSync(sentLedgerPath(r), "utf8").trim().split("\n").map((l) => JSON.parse(l).message_id);
  for (let i = 0; i < 5; i++) expect(ids).toContain(90_000 + i);
});
