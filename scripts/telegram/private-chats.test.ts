import { afterAll, expect, spyOn, test } from "bun:test";
import { existsSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { appendLine, appendOutboxLine, openChat, sessionDir } from "./bus";
import { flushOutboxes, handleInbound, replyViaOutbox } from "./poller";

const made: string[] = [];
const root = () => { const d = mkdtempSync(join(tmpdir(), "private-chats-")); made.push(d); return d; };
afterAll(() => { for (const d of made) rmSync(d, { recursive: true, force: true }); });

test("an answer goes back to the private chat it came from", async () => {
  const r = root(), sent: [number, string][] = [], ran: string[] = [];
  const run = async (s: string) => { ran.push(s); await appendLine(join(sessionDir(r, s), "outbox.jsonl"), JSON.stringify({ text: `answer ${ran.length}` })); };
  await handleInbound(r, { from: 11, chat_id: 11, text: "hello", update_id: 1 }, run);
  await handleInbound(r, { from: 22, chat_id: 22, text: "hello", update_id: 2 }, run);
  await replyViaOutbox(r, 22, "one more");
  await flushOutboxes(r, async (chat, text) => { sent.push([chat, text]); return sent.length; });
  expect(sent.sort()).toEqual([[11, "answer 1"], [22, "answer 2"], [22, "one more"]]);
  expect(ran).toEqual(["__chat__", "chat_22"]);
});

test("a chat taken off the list gets nothing that waited for it; the message stays queued and is sent once when it is back", async () => {
  const r = root(), sent: [number, string][] = [], list = new Set([11, 22]);
  const react = { allowed: (c: number) => list.has(c), mayReceive: async (c: number) => list.has(c), send: async () => true };
  const flush = () => flushOutboxes(r, async (chat, text) => { sent.push([chat, text]); return sent.length; }, undefined, async () => {}, react);
  await replyViaOutbox(r, 11, "for 11");
  await replyViaOutbox(r, 22, "for 22");
  list.delete(22);
  const log = spyOn(console, "error").mockImplementation(() => {});
  try {
    await flush(); await flush();
    expect(sent).toEqual([[11, "for 11"]]);
    expect(log.mock.calls.filter((c) => String(c[0]).includes("is held")).length).toBe(1);
  } finally { log.mockRestore(); }
  list.add(22);
  await flush(); await flush();
  expect(sent).toEqual([[11, "for 11"], [22, "for 22"]]);
});

test("a notice for a group that may no longer receive goes to the private chat named with it", async () => {
  const r = root(), sent: [number, string][] = [];
  const react = { allowed: (c: number) => c === 11, mayReceive: async (c: number) => c === 11, send: async () => true };
  await replyViaOutbox(r, -50, "a warning", undefined, undefined, undefined, undefined, undefined, undefined, { chat: 11, group: "errors" });
  for (let i = 0; i < 2; i++) await flushOutboxes(r, async (chat, text) => { sent.push([chat, text]); return sent.length; }, undefined, async () => {}, react);
  expect(sent).toEqual([[11, "(the errors group did not take this) a warning"]]);
});

test("two private chats that write first at the same time never share a session", async () => {
  for (let i = 0; i < 40; i++) {
    const r = root(), chats = [11, 22, 33];
    const opened = await Promise.all(chats.map((c) => openChat(r, c)));
    expect(new Set(opened.map((o) => o.session)).size).toBe(3);
    expect(opened.map((o) => o.meta.chat_id)).toEqual(chats);
    const one = root(), same = await Promise.all([11, 11, 11, 11].map((c) => openChat(one, c)));
    expect(same.map((o) => o.session)).toEqual(Array(4).fill("__chat__"));
  }
});

test("a line about a ticket another private chat started is not passed on, and its writer is told", async () => {
  const r = root(), ran: string[] = [], notes: [number, string][] = [];
  const run = async (s: string) => { ran.push(s); };
  const say = (chat: number, text: string, id: number) => handleInbound(r, { from: chat, chat_id: chat, text, update_id: id }, run, undefined, undefined, () => true, async (c, t) => { notes.push([c, t]); });
  await say(11, "work on ABC-1", 1);
  await say(22, "ABC-1: how far is it", 2);
  expect(ran).toEqual(["ABC-1"]);
  expect(notes.map(([c]) => c)).toEqual([22]);
  expect(notes[0]![1]).toContain("ABC-1 was started in another chat");
  await say(11, "ABC-1: how far is it", 3);
  expect(ran).toEqual(["ABC-1", "ABC-1"]);
});

test("a plain answer is not lost when its chat leaves the list while it is being sent", async () => {
  const r = root(), sent: number[] = []; let asked = 0;
  const react = { allowed: () => true, mayReceive: async () => ++asked === 1, send: async () => true };
  await replyViaOutbox(r, 11, "for 11");
  await flushOutboxes(r, async (chat) => { sent.push(chat); return 1; }, undefined, async () => {}, react);
  expect(sent).toEqual([11]);
});

test("a numbered message does not go to a private chat that was taken off the list since the start", async () => {
  const hex = "e".repeat(64), r = root(), sent: number[] = [], list = new Set([-50]);
  const react = { allowed: () => true, mayReceive: async (c: number) => list.has(c), send: async () => true };
  await appendOutboxLine(r, -50, { text: "ask", console: "chief-x", request_id: `${hex}-0`, request_hash: hex, fallback_chat: 11, fallback_group: "errors" });
  const outbox = join(sessionDir(r, "group_-50"), "outbox.jsonl"), again = () => writeFileSync(`${outbox}.retry-${hex}-0`, JSON.stringify({ attempts: 2, next: 0 }));
  const flush = () => flushOutboxes(r, async (chat) => { sent.push(chat); return chat === 11 ? 77 : undefined; }, undefined, async () => {}, react);
  again(); await flush();
  expect(sent).toEqual([-50]);
  list.add(11);
  again(); await flush();
  expect(sent).toEqual([-50, -50, 11]);
  expect(existsSync(`${outbox}.retry-${hex}-0`)).toBe(false);
});
