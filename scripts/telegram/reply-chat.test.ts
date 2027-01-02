import { expect, test } from "bun:test";
import { Database } from "bun:sqlite";
import { mkdtempSync, mkdirSync, writeFileSync, readdirSync, readFileSync, existsSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { handleInbound, routeInbound, replyViaOutbox, flushOutboxes, type ChatRoutes } from "./poller";
import { chiefDeliveriesIdle, registerT3Chief, rememberSent, sentRecord, pruneSentLedger, sentLedgerPath, SENT_LEDGER_MAX_RECORDS, type ConsoleRouteGate } from "./chief-route";
import { dispatchChiefInbox, dispatchClip, dispatchReplyChat, replyGroupOf, type ClipRun } from "./reply-chat";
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
  await routeInbound(m, chatRoutes, (x) => handleInbound(r, x, async (s) => { ran.push(s); }, { authorize: gate.authorize, enabledOps: new Set(["arm-resume"]), fire: () => {} }, (from) => from === OP, undefined, undefined, undefined, gate));
  await chiefDeliveriesIdle();
  await flushOutboxes(r, async (_chat, text) => { replies.push(text); return 777; });
  return { replies, ran };
}

test("a reply to a held line reaches the chief that sent it, word for word, with no run", async () => {
  const r = bridge();
  await rememberSent(r, NEEDS, 500, { console: NAME, kind: "hold-ask-operator", text: "ACME-11176 held: pick A or B" });
  const { ran } = await deliver(r, msg("take B\nand keep the tests", { reply_to_message_id: 500, reply_to_bot: true }));
  expect(inbox(r, NAME)).toContain(`[telegram from=${OP} chat=${NEEDS} reply_to=500`);
  expect(inbox(r, NAME)).toContain("] take B ⏎ and keep the tests\n");
  expect(inbox(r, OTHER)).toBe("");
  expect(ran).toEqual([]);
});

test("a line with no console goes to default_chief, never to the newest chief", async () => {
  const r = bridge();
  await deliver(r, msg("what is blocking the release?"));
  expect(inbox(r, OTHER)).toContain("] what is blocking the release?");
  expect(inbox(r, NAME)).toBe("");
});

test("with no default_chief the plain line goes to routeToConsole, which picks the chief", async () => {
  const none = bridge();
  rmSync(join(none, "consoles"), { recursive: true, force: true });
  const { replies } = await deliver(none, msg("anyone?"), ROUTES(null));
  expect(replies.join("\n")).toBe("⚠️ no live chief — nothing was sent.");
  const live = bridge();
  await deliver(live, msg("anyone?"), ROUTES(null));
  expect(inbox(live, OTHER)).toContain("] anyone?\n");
});

test("/go, /push, /halt and /chiefs in a reply chat do nothing", async () => {
  for (const text of ["/go N1490", "/push N1490", "/halt", "/chiefs"]) {
    const r = bridge();
    const { ran, replies } = await deliver(r, msg(text));
    expect(inbox(r, NAME) + inbox(r, OTHER), text).toBe("");
    expect(ran, text).toEqual([]);
    expect(replies.join("\n"), text).toContain("does not run in a reply group");
  }
});

test("a non-operator, an anonymous admin or a sent-as-chat post in a reply chat is ignored", async () => {
  for (const extra of [{ from: 999 }, { from: 1087968824 }, { sender_chat: NEEDS }]) {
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

async function viaChiefInbox(r: string, m: ReturnType<typeof msg>) {
  const replies: string[] = [];
  const gate: ConsoleRouteGate = { authorize: (from, chat) => from === OP && [OP, NEEDS, GO].includes(chat), reply: (chat, text, name, replyTo) => replyViaOutbox(r, chat, text, name, replyTo) };
  await dispatchChiefInbox({ root: r, access: () => ACCESS, routes: () => ROUTES(), gate, locked: () => false, log: () => {} }, m);
  await chiefDeliveriesIdle();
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

const WORK_ORDER = "Wave order for today:\n1. ACME-11998 and ACME-12009 first, after PR 6431 lands\n2. kill the stuck worker, PID 414524\n3. file the audit tickets per decision 1375, then ACME-11941";

test("a work order with ticket keys, PR numbers, a labelled PID and a decision number reaches the chief whole", async () => {
  for (const x of await bothPaths(WORK_ORDER)) {
    expect(x.inbox, x.path).toContain("PID 414524");
    expect(x.inbox, x.path).toContain("ACME-11998 and ACME-12009 first, after PR 6431 lands");
    expect(x.inbox, x.path).toContain("decision 1375");
    expect(x.replies, x.path).not.toContain("held");
  }
});

test("a label word, a hash or a ticket key right before six digits marks them as a number, not a code", async () => {
  for (const text of ["pid 414524 is stuck", "PR 414524 is open", "see #414524", "decision 414524 stands", "ACME-414524 is open"]) {
    for (const x of await bothPaths(text)) {
      expect(x.inbox, `${x.path}: ${text}`).toContain(`] ${text}\n`);
      expect(x.replies, `${x.path}: ${text}`).not.toContain("held");
    }
  }
});

test("an unlabelled six-digit run is redacted, the rest is delivered, and the notice shows only the last two digits", async () => {
  for (const x of await bothPaths("kill 414524 then ship it, ACME-11998 is next")) {
    expect(x.inbox, x.path).toContain("] kill [number held] then ship it, ACME-11998 is next\n");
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
      expect(x.inbox, `${x.path}: ${text}`).toContain("] kill [number held] now\n");
      expect(x.replies, `${x.path}: ${text}`).toContain("••••56");
    }
  }
});

test("go-grants forwards nothing", async () => {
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
  await replyViaOutbox(r, NEEDS, `PR 6237 not merged for ACME-11176 ${"x".repeat(3000)}`, NAME, undefined, undefined, undefined, undefined, true, undefined, "merge-blocked");
  await flushOutboxes(r, async () => 4242);
  const rec = await sentRecord(r, NEEDS, 4242);
  expect(rec).toMatchObject({ message_id: 4242, chat: NEEDS, kind: "merge-blocked", console: NAME, ticket: "ACME-11176", pr: 6237 });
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

test("in the group that saves links, a link of somebody else is saved too, but nothing else they send", async () => {
  const said: string[] = [], clips: [string, string][] = [];
  const clip: ClipRun = async (args, text) => { clips.push([args[1], text]); return { code: 0, out: "", title: "t" }; };
  const access = { allowFrom: [String(OP)], groups: { "-70": {}, "-71": { allowFrom: [String(OP)] } } };
  const gate = { authorize: () => false, reply: async (_c: number, t: string) => { said.push(t); } };
  const deps = { root: "/nonexistent-clip-root", access: () => access, routes: () => ROUTES(), gate, locked: () => false, log: () => {} };
  const send = (text: string, more: object) => dispatchClip(deps, msg(text, { from: 77, chat_id: -70, ...more }), null, clip);
  await send("good read https://example.org/a", { document_path: "/x/a.pdf" });
  expect([clips, said]).toEqual([[["77", "good read https://example.org/a"]], ["saved: t"]]);
  await send("nice weather", {});
  await send("look", { image_path: "/x/a.png" });
  await send("https://example.org/b", { chat_id: -71 });
  await send("https://example.org/c", { chat_id: -72 });
  await send("https://example.org/d", { chat_id: 77 });
  await send("https://example.org/e", { sender_chat: -70 });
  expect([clips.length, said.length]).toEqual([1, 1]);
});

test("dispatchClip holds a line that is only a code and saves a code inside other text masked", async () => {
  const said: string[] = []; const clips: string[] = [];
  const gate: ConsoleRouteGate = { authorize: () => true, reply: async (_c, text) => { said.push(text); return 1; } } as any;
  const clip: ClipRun = async (_a, text) => { clips.push(text); return { code: 0, out: "", title: "t" }; };
  const deps = { root: "/nonexistent-clip-root", access: () => ACCESS, routes: () => ROUTES(), gate, locked: () => false, log: () => {} };
  await dispatchClip(deps, msg("K7QF 123456", { chat_id: OP }), null, clip);
  expect(clips).toEqual([]);
  expect(said.some((s) => s.includes("never saved"))).toBe(true);
  await dispatchClip(deps, msg("done 123456 ok", { chat_id: OP }), null, clip);
  expect(clips).toHaveLength(1);
  expect(clips[0]).not.toContain("123456");
  await dispatchClip(deps, msg("see file", { chat_id: OP, document_path: "/x/a.pdf", document_name: "approve abcdefgh K7QF 123456.pdf" }), null, clip);
  expect(clips).toHaveLength(2);
  expect(clips[1]).toBe("see file\nattachment: /x/a.pdf (approve abcdefgh [number held].pdf)");
});

const T3_ID = "4842b4c3-6ad4-4f7f-b9b4-009772e580c8";
const T3_NAME = "chief-neon";

function t3Stub(r: string, fail: boolean | "send" = false): string {
  const dir = join(r, "t3stub");
  mkdirSync(dir, { recursive: true });
  writeFileSync(join(dir, "list.json"), JSON.stringify([{ threadId: T3_ID, title: "Chief Neon", status: "idle", settled: false, latestRunId: "run-1" }]));
  mkdirSync(join(dir, "home", "userdata"), { recursive: true });
  writeFileSync(join(dir, "home", "userdata", "settings.json"), JSON.stringify({ providerInstances: { "claudeAgent_chief": { driver: "claudeAgent", enabled: true, config: { launchArgs: "--settings /x/chief.json" } } } }));
  rmSync(join(dir, "threads.sqlite"), { force: true });
  const db = new Database(join(dir, "threads.sqlite"));
  db.run("CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, provider_instance_id TEXT, payload_json TEXT, active_provider_thread_id TEXT)");
  db.run("INSERT INTO orchestration_v2_projection_threads VALUES (?, 'claudeAgent_chief', '{}', 'p1')", [T3_ID]);
  db.close();
  writeFileSync(join(dir, "t3"), `#!/usr/bin/env bash\ncase "$1 $2" in\n  "thread list") ${fail === true ? "echo 'server unreachable' >&2; exit 1" : `cat "${dir}/list.json"`} ;;\n  "thread show") ${fail === true ? "echo 'server unreachable' >&2; exit 1" : `echo '{"thread":{"threadId":"${T3_ID}","status":"idle","settled":false,"latestRunId":"run-1"},"messages":[]}'`} ;;\n  "thread send") ${fail === "send" ? `cat >/dev/null; printf 'x%.0s' $(seq 1 400) >&2; echo >&2; exit 1` : `echo "$3" >> "${dir}/ids"; cat >> "${dir}/sent"`} ;;\nesac\n`, { mode: 0o755 });
  return dir;
}
async function withT3<T>(r: string, fail: boolean | "send", fn: () => Promise<T>): Promise<T> {
  const dir = t3Stub(r, fail);
  const keys = ["T3_SEND_BIN", "T3_SEND_PROJECT", "T3_SEND_LEDGER", "T3_SEND_LOCKDIR", "T3_SEND_DB", "T3_SEND_TIMEOUT", "T3CODE_HOME", "T3M_DB", "HIMMEL_PROFILE_SETTINGS_DIR", "TELEGRAM_ACCESS_PATH"] as const;
  const saved = keys.map((k) => process.env[k]);
  delete process.env.T3M_DB; delete process.env.HIMMEL_PROFILE_SETTINGS_DIR;
  Object.assign(process.env, { T3_SEND_BIN: join(dir, "t3"), T3_SEND_PROJECT: dir, T3_SEND_LEDGER: join(dir, "ledger.jsonl"), T3_SEND_LOCKDIR: join(dir, "locks"), T3_SEND_DB: join(dir, "threads.sqlite"), T3_SEND_TIMEOUT: "20", T3CODE_HOME: join(dir, "home"), TELEGRAM_ACCESS_PATH: join(dir, "access.json") });
  writeFileSync(join(dir, "access.json"), JSON.stringify(ACCESS));
  try { return await fn(); } finally { keys.forEach((k, i) => { if (saved[i] === undefined) delete process.env[k]; else process.env[k] = saved[i]; }); }
}
const t3Sent = (r: string) => { const f = join(r, "t3stub", "sent"); return existsSync(f) ? readFileSync(f, "utf8") : ""; };

test("a reply to a T3 chief's line reaches its T3 thread through t3-send.sh, with no Konsole inbox", async () => {
  const r = bridge();
  await registerT3Chief(r, T3_NAME, T3_ID);
  await rememberSent(r, NEEDS, 500, { console: T3_NAME, kind: "chief-ask", text: "ACME-12396 Needs you: pick A or B" });
  const { replies, ran } = await withT3(r, false, () => deliver(r, msg("take B", { reply_to_message_id: 500, reply_to_bot: true })));
  expect(t3Sent(r)).toContain(`[telegram from=${OP} chat=${NEEDS} reply_to=500`);
  expect(t3Sent(r)).toContain("] take B");
  expect(readFileSync(join(r, "t3stub", "ids"), "utf8").trim()).toBe(T3_ID);
  expect(replies).toEqual([`→ T3 chief chief-neon`]);
  expect(inbox(r, NAME) + inbox(r, OTHER)).toBe("");
  expect(ran).toEqual([]);
});

test("default_chief naming a T3 chief delivers there", async () => {
  const r = bridge();
  await registerT3Chief(r, T3_NAME, T3_ID);
  await withT3(r, false, () => deliver(r, msg("what is blocking the release?"), ROUTES(T3_NAME)));
  expect(t3Sent(r)).toContain("] what is blocking the release?");
  expect(inbox(r, NAME) + inbox(r, OTHER)).toBe("");
});

test("/chief <t3 chief> <text> in the chief inbox chat delivers to the T3 thread", async () => {
  const r = bridge();
  await registerT3Chief(r, T3_NAME, T3_ID);
  const { replies } = await withT3(r, false, () => viaChiefInbox(r, msg(`/chief ${T3_NAME} status?`)));
  expect(t3Sent(r)).toContain("] status?");
  expect(replies).toEqual([`→ T3 chief chief-neon`]);
});

test("the guards still hold on the T3 path: a non-operator, a stale line and a code are never sent to T3", async () => {
  const r = bridge();
  await registerT3Chief(r, T3_NAME, T3_ID);
  await rememberSent(r, NEEDS, 500, { console: T3_NAME, text: "held" });
  const reply = { reply_to_message_id: 500, reply_to_bot: true };
  const cases: [string, ReturnType<typeof msg>, string?][] = [
    ["non-operator", msg("take B", { from: 999, ...reply })],
    ["forwarded", msg("take B", { forwarded: true, ...reply })],
    ["stale", msg("take B", { ts: Math.floor(Date.now() / 1000) - 3600, ...reply }), "stale"],
    ["code", msg("K7QF 123 456", reply), "held"],
  ];
  for (const [label, m, note] of cases) {
    const { replies } = await withT3(r, false, () => deliver(r, m));
    expect(t3Sent(r), label).toBe("");
    if (note) expect(replies.join("\n"), label).toContain(note);
  }
  const masked = await withT3(r, false, () => deliver(r, msg("ship it with 123456 then", reply)));
  expect(t3Sent(r)).toContain("[number held]");
  expect(t3Sent(r)).not.toContain("123456");
  expect(masked.replies.join("\n")).toContain("held");
});

test("an unreachable T3 server keeps the line and says nothing yet", async () => {
  const r = bridge();
  await registerT3Chief(r, T3_NAME, T3_ID);
  await rememberSent(r, NEEDS, 500, { console: T3_NAME, text: "held" });
  const { replies } = await withT3(r, true, () => deliver(r, msg("take B", { reply_to_message_id: 500, reply_to_bot: true })));
  expect(t3Sent(r)).toBe("");
  expect(replies).toEqual([]);
  expect(readdirSync(join(r, "consoles", "held")).length).toBe(1);
});

test("a T3 send that fails with a long diagnostic still tells the operator the write state is unknown", async () => {
  const r = bridge();
  await registerT3Chief(r, T3_NAME, T3_ID);
  await rememberSent(r, NEEDS, 500, { console: T3_NAME, text: "held" });
  const { replies } = await withT3(r, "send", () => deliver(r, msg("take B", { reply_to_message_id: 500, reply_to_bot: true })));
  expect(replies.join("\n")).toContain("may have arrived");
});

async function bothChiefChats(extra: Record<string, unknown>, text: string) {
  const a = bridge();
  const reply = await deliver(a, msg(text, extra));
  const b = bridge();
  const chiefInbox = await viaChiefInbox(b, msg(text, extra));
  return [
    { path: "reply-chat", inbox: inbox(a, NAME) + inbox(a, OTHER), replies: reply.replies.join("\n") },
    { path: "chief-inbox", inbox: inbox(b, NAME) + inbox(b, OTHER), replies: chiefInbox.replies.join("\n") },
  ];
}

test("/chief <name> <text> is delivered from every chief chat", async () => {
  for (const x of await bothChiefChats({}, `/chief ${NAME} take B`)) {
    expect(x.inbox, x.path).toContain("] take B\n");
    expect(x.replies, x.path).toContain(`→ chief ${NAME}`);
  }
});

test("a voice transcript, a photo and a file reach the chief with their path, message id and reply-to", async () => {
  const cases: [Record<string, unknown>, string, string][] = [
    [{ voice_path: "/att/1.oga" }, "[voice transcript] ship it", "[voice message_id=900 path=/att/1.oga] [voice transcript] ship it"],
    [{ image_path: "/att/2.jpg" }, "look at this", "[photo message_id=900 path=/att/2.jpg] look at this"],
    [{ document_path: "/att/3.pdf", document_name: "a.pdf" }, "[document: a.pdf]", "[file message_id=900 path=/att/3.pdf] [document: a.pdf]"],
    [{ document_name: "big.pdf" }, "[document: big.pdf]", "[file message_id=900 not downloaded] [document: big.pdf]"],
  ];
  for (const [media, text, line] of cases) {
    for (const x of await bothChiefChats({ caption: true, reply_to_message_id: 44, ...media }, text)) {
      expect(x.inbox, x.path).toContain("reply_to=44");
      expect(x.inbox, x.path).toContain(`] ${line}\n`);
    }
  }
});

test("a forward of the operator's gets one plain line in a chief chat and reaches no chief", async () => {
  for (const x of await bothChiefChats({ forwarded: true }, "take B")) {
    expect(x.inbox, x.path).toBe("");
    expect(x.replies, x.path).toBe("⚠️ a forwarded message is not passed to a chief; nothing was sent. Type it, or record it yourself.");
  }
});

test("a code spoken or captioned is masked, and the file path is not", async () => {
  for (const x of await bothChiefChats({ caption: true, image_path: "/att/123456.jpg" }, "pin is 654321 ok")) {
    expect(x.inbox, x.path).not.toContain("654321");
    expect(x.inbox, x.path).toContain("path=/att/123456.jpg] pin is [number held] ok");
  }
});

test("an approve line that is a caption is refused out loud and stores nothing", async () => {
  const r = bridge();
  const { replies } = await deliver(r, msg("approve 12 abcdef1", { caption: true, image_path: "/att/1.jpg" }));
  expect(replies.join("\n")).toContain("must be a typed message");
  expect(inbox(r, NAME) + inbox(r, OTHER)).toBe("");
});

test("a photo captioned with a path is delivered, and one captioned with a command is still refused", async () => {
  const media = { caption: true, image_path: "/att/2.jpg" };
  for (const x of await bothChiefChats(media, "/srv/report.pdf looks wrong")) {
    expect(x.inbox, x.path).toContain("path=/att/2.jpg] /srv/report.pdf looks wrong\n");
  }
  const r = bridge();
  const { replies } = await deliver(r, msg("/halt", media));
  expect(inbox(r, NAME) + inbox(r, OTHER)).toBe("");
  expect(replies.join("\n")).toContain("does not run in a reply group");
});

test("a photo whose caption quotes a transcript tag is still a photo", async () => {
  for (const x of await bothChiefChats({ caption: true, image_path: "/att/2.jpg" }, "why [voice transcript] here?")) {
    expect(x.inbox, x.path).toContain("[photo message_id=900 path=/att/2.jpg]");
  }
});

test("a caption that only looks like a command is delivered with its photo", async () => {
  for (const x of await bothChiefChats({ caption: true, image_path: "/att/2.jpg" }, "/srv looks wrong")) {
    expect(x.inbox, x.path).toContain("path=/att/2.jpg] /srv looks wrong\n");
  }
});

test("a transcript tag in a caption never makes an attachment voice; a voice record stays voice", async () => {
  for (const [media, kind] of [[{}, "photo"], [{ voice: true }, "voice"]] as const) {
    for (const x of await bothChiefChats({ caption: true, ...media }, "why [voice transcript] here?")) {
      expect(x.inbox, x.path).toContain(`[${kind} message_id=900 not downloaded]`);
    }
  }
});
