import { expect, test } from "bun:test";
import { mkdtempSync, mkdirSync, writeFileSync, readFileSync, existsSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { handleInbound, routeInbound, replyViaOutbox, flushOutboxes, type ChatRoutes } from "./poller";
import { rememberSent, sentRecord, pruneSentLedger, sentLedgerPath, SENT_LEDGER_MAX_RECORDS, type ConsoleRouteGate } from "./chief-route";
import { dispatchChiefInbox, dispatchReplyChat, replyGroupOf, type ReplyChatMsg } from "./reply-chat";
import { makeAfkSudoPromptReply, makeAfkSudoPrompts } from "./afk-sudo-route";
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

async function deliver(r: string, m: ReturnType<typeof msg>, routes = ROUTES(), afkPrompt?: (x: ReplyChatMsg) => boolean) {
  const replies: string[] = []; const ran: string[] = [];
  const gate: ConsoleRouteGate = { authorize: (from, chat) => from === OP && [OP, NEEDS, GO].includes(chat), reply: (chat, text, name, replyTo) => replyViaOutbox(r, chat, text, name, replyTo) };
  const chatRoutes: ChatRoutes = {
    reply: async (x) => {
      const group = replyGroupOf(x.chat_id, ACCESS, routes);
      if (!group) return false;
      await dispatchReplyChat({ root: r, access: () => ACCESS, routes: () => routes, gate, locked: () => false, log: () => {}, afkPrompt }, x, group);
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

function sudoPrompt(r: string) {
  const calls: { args: string[]; stdin: string }[] = [];
  const prompts = makeAfkSudoPrompts();
  prompts.add(NEEDS, 77, "abcdefgh", "deny");
  const afkPrompt = makeAfkSudoPromptReply({
    access: () => ACCESS, installed: () => true, sudoChat: () => null, replyChat: (c) => c === NEEDS, log: () => {},
    runHelper: async (args, stdin) => { calls.push({ args, stdin }); return { code: 0, stdout: "result=denied id=abcdefgh\n" }; },
    reply: async (chat, text) => { await replyViaOutbox(r, chat, text); },
  }, prompts);
  return { calls, afkPrompt };
}
const toPrompt = (text: string, extra: Record<string, unknown> = {}) => msg(text, { reply_to_message_id: 77, reply_to_bot: true, reply_to_text: "Deny abcdefgh: reply to this message with the 4-character nonce from the notice bot's message.", ...extra });

test("a nonce reply to a sudo prompt in a reply chat goes to the sudo broker, never to a chief", async () => {
  const r = bridge();
  const { calls, afkPrompt } = sudoPrompt(r);
  const { replies } = await deliver(r, toPrompt("K7QF"), ROUTES(), afkPrompt);
  expect(calls).toEqual([{ args: ["deny", "abcdefgh", "--from", String(OP), "--chat", String(NEEDS)], stdin: "K7QF\n" }]);
  expect(inbox(r, NAME) + inbox(r, OTHER)).toBe("");
  expect(replies.join("\n")).not.toContain("held");
});

test("the same nonce reply from a second account in the reply chat leaves the request pending", async () => {
  for (const extra of [{ from: 999 }, { forwarded: true }, { sender_chat: NEEDS }]) {
    const r = bridge();
    const { calls, afkPrompt } = sudoPrompt(r);
    await deliver(r, toPrompt("K7QF", extra), ROUTES(), afkPrompt);
    expect(calls, JSON.stringify(extra)).toEqual([]);
    expect(inbox(r, NAME) + inbox(r, OTHER), JSON.stringify(extra)).toBe("");
  }
});

async function viaChiefInbox(r: string, m: ReturnType<typeof msg>) {
  const replies: string[] = [];
  const gate: ConsoleRouteGate = { authorize: (from, chat) => from === OP && [OP, NEEDS, GO].includes(chat), reply: (chat, text, name, replyTo) => replyViaOutbox(r, chat, text, name, replyTo) };
  await dispatchChiefInbox({ root: r, access: () => ACCESS, routes: () => ROUTES(), gate, locked: () => false, log: () => {} }, m);
  await flushOutboxes(r, async (_chat, text) => { replies.push(text); return 777; });
  return { replies };
}

async function bothPaths(text: string) {
  const a = bridge();
  const reply = await deliver(a, msg(text));
  const b = bridge();
  const inboxPath = await viaChiefInbox(b, msg(text));
  return [
    { path: "reply-chat", inbox: inbox(a, OTHER), replies: reply.replies.join("\n") },
    { path: "chief-inbox", inbox: inbox(b, OTHER), replies: inboxPath.replies.join("\n") },
  ];
}

const WORK_ORDER = "Wave order for today:\n1. HIMMEL-11998 and HIMMEL-12009 first, after PR 6431 lands\n2. kill the stuck worker, PID 414524\n3. file the audit tickets per decision 1375, then HIMMEL-11941";

test("a work order with ticket keys, PR numbers, a labelled PID and a decision number reaches the chief whole", async () => {
  for (const x of await bothPaths(WORK_ORDER)) {
    expect(x.inbox, x.path).toContain("PID 414524");
    expect(x.inbox, x.path).toContain("HIMMEL-11998 and HIMMEL-12009 first, after PR 6431 lands");
    expect(x.inbox, x.path).toContain("decision 1375");
    expect(x.replies, x.path).not.toContain("held");
  }
});

test("a label word, a hash or a ticket key right before six digits marks them as a number, not a code", async () => {
  for (const text of ["pid 414524 is stuck", "PR 414524 is open", "see #414524", "decision 414524 stands", "HIMMEL-414524 is open"]) {
    for (const x of await bothPaths(text)) {
      expect(x.inbox, `${x.path}: ${text}`).toContain(`] ${text}\n`);
      expect(x.replies, `${x.path}: ${text}`).not.toContain("held");
    }
  }
});

test("an unlabelled six-digit run is redacted, the rest is delivered, and the notice shows only the last two digits", async () => {
  for (const x of await bothPaths("kill 414524 then ship it, HIMMEL-11998 is next")) {
    expect(x.inbox, x.path).toContain("] [number held] then ship it, HIMMEL-11998 is next\n");
    expect(x.inbox, x.path).not.toContain("414524");
    expect(x.replies, x.path).toContain("••••24");
    expect(x.replies, x.path).not.toContain("4145");
    expect(x.replies, x.path).not.toContain("414524");
  }
});

test("a nonce and code pair inside a message is redacted, never delivered", async () => {
  for (const x of await bothPaths("tell him K7QF 123 456 now")) {
    expect(x.inbox, x.path).toContain("] tell him [number held] now\n");
    expect(x.inbox.split("] ").slice(1).join("] "), x.path).not.toMatch(/123|456|K7QF/);
    expect(x.replies, x.path).toContain("••••56");
    expect(x.replies, x.path).not.toMatch(/K7QF|123/);
  }
});

test("a code on a line of its own in a longer message is redacted and the other lines are delivered", async () => {
  for (const x of await bothPaths("please confirm the grant\n123456\nthanks")) {
    expect(x.inbox, x.path).toContain("please confirm the grant ⏎ [number held] ⏎ thanks");
    expect(x.inbox, x.path).not.toContain("123456");
  }
});

test("a message that is only a code, a pair or several codes is held whole, and the command shapes still are", async () => {
  for (const text of ["123456", "123 456", "K7QF 123 456", "123456 654321", "approve abcdefgh K7QF 123456", "approve abcdefg K7QF 123456", "/afk-lockdown", "/op cron-entry action=set"]) {
    for (const x of await bothPaths(text)) {
      expect(x.inbox, `${x.path}: ${text}`).toBe("");
      expect(x.replies, `${x.path}: ${text}`).toContain("held");
    }
  }
});

test("a fullwidth or Arabic-Indic six-digit run is redacted like an ASCII one", async () => {
  for (const text of ["kill １２３４５６ now", "kill ١٢٣٤٥٦ now"]) {
    for (const x of await bothPaths(text)) {
      expect(x.inbox, `${x.path}: ${text}`).toContain("] [number held] now\n");
      expect(x.replies, `${x.path}: ${text}`).toContain("••••56");
    }
  }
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
