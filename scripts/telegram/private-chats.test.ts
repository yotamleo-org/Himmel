import { afterAll, expect, spyOn, test } from "bun:test";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { appendLine, sessionDir } from "./bus";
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
