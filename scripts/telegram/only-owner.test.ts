// Promise: by default only the owner of this computer starts an answer; what others write is read along with the owner's next question and never answered by itself.
import { afterEach, beforeEach, expect, test } from "bun:test";
import { appendFileSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { deliverAllPending, handleInbound, makeRunFn, rightsList, whoAsks, type DeliveredMsg } from "./poller";
import { dispatchClip, type ClipMsg } from "./reply-chat";
import { othersMayAsk } from "./routes";

const OWNER = 41, OTHER = 42, GROUP = -7, SESSION = "group_-7";
let root: string, id: number, asked: string[], told: string[], open: boolean;
beforeEach(() => { root = realpathSync(mkdtempSync(join(tmpdir(), "only-owner-"))); id = 0; asked = []; told = []; open = false; });
afterEach(() => rmSync(root, { recursive: true, force: true }));

const access = { allowFrom: [String(OWNER)], groups: { [GROUP]: {} } };
const file = (name: string, session = SESSION) => join(root, "sessions", session, name);
const write = (from: number, text: string, chat_id = GROUP) =>
  handleInbound(root, { from, chat_id, text, ts: 0, update_id: ++id } as DeliveredMsg, async (s) => { asked.push(s); }, undefined, () => false,
    async (chat, line) => { told.push(`${chat}: ${line}`); }, undefined, undefined, undefined, whoAsks(OWNER, access, () => open));
type Impl = NonNullable<Parameters<typeof makeRunFn>[2]>;
const runs: { prompt: string; lines: { text: string; owner?: boolean }[] }[] = [];
const answers = (code = 0, during = () => {}): ReturnType<typeof makeRunFn> => {
  runs.length = 0;
  const impl = (async (prompt: string) => {
    runs.push({ prompt, lines: readFileSync(file("inbox.pending.jsonl"), "utf8").trim().split("\n").map((l) => JSON.parse(l)) });
    during();
    return { code, capped: false, pid: 0, tail: "" };
  }) as Impl;
  return makeRunFn(root, root, impl, undefined, undefined, 1, undefined, undefined, undefined, undefined, access, undefined, { othersMayAsk: () => open });
};
const later = (run: ReturnType<typeof makeRunFn>) => deliverAllPending(root, run, new Date(), async () => [SESSION]);

test("somebody else starts no answer, now or later, and is told so once", async () => {
  await write(OTHER, "what is on the disk?");
  await write(OTHER, "hello?");
  const run = answers();
  await later(run);
  await later(run);
  expect([asked, runs.length, told.length]).toEqual([[], 0, 1]);
  expect(told[0]).toStartWith(`${GROUP}: I answer only the owner of this computer.`);
});

test("the owner's question is answered and sees what others wrote before it", async () => {
  await write(OTHER, "let us meet at six");
  await write(OWNER, "when do we meet?");
  expect(asked).toEqual([SESSION]);
  await later(answers());
  expect(runs.map((r) => r.lines.map((l) => [l.text, l.owner]))).toEqual([[["let us meet at six", undefined], ["when do we meet?", true]]]);
  expect(runs[0].prompt).toContain('Answer only the lines that carry "owner":true');
});

test("with the setting on, others are answered as before", async () => {
  open = true;
  await write(OTHER, "what is new?");
  await later(answers());
  expect([asked, runs.length, told]).toEqual([[SESSION], 1, []]);
  expect(runs[0].prompt).not.toContain("Answer only the lines");
});

test("somebody else does not wake an answer that failed", async () => {
  await write(OWNER, "summarize this");
  await later(answers(1, () => appendFileSync(file("inbox.jsonl"), '{"text":"and mine"}\n')));
  const status = () => JSON.parse(readFileSync(file("meta.json"), "utf8")).status;
  expect([runs.length, status()]).toEqual([1, "failed"]);
  await write(OTHER, "still there?");
  await later(answers());
  expect([runs.length, status()]).toEqual([0, "failed"]);
  await write(OWNER, "again please");
  await later(answers());
  expect(runs.length).toBe(1);
});

test("a talk among others does not grow without end, and the newest lines stay", async () => {
  await write(OTHER, "first");
  appendFileSync(file("inbox.jsonl"), Array.from({ length: 300 }, (_, i) => `{"text":"línea ${i}"}\n`).join(""));
  await later(answers());
  await write(OWNER, "what did they say?");
  await later(answers());
  expect([runs[0].lines.length, runs[0].lines[0].text, runs[0].lines.at(-1)!.text]).toEqual([101, "línea 200", "what did they say?"]);
});

test("in the private chat of somebody else nothing is answered either", async () => {
  await write(OTHER, "hi", OTHER);
  expect([asked, told]).toEqual([[], [`${OTHER}: I answer only the owner of this computer.`]]);
});

test("on a bot made for somebody else, an anonymous post counts as the owner's only when the owner is on that bot", () => {
  const list = (allowFrom: string[]) => ({ allowFrom, groups: { [GROUP]: { trustAnonymousAdmins: true } } });
  const anonymous = (owner: number | null, allowFrom: string[]) => whoAsks(owner, list(allowFrom), () => false).isOwner(1087968824, GROUP);
  expect([anonymous(OWNER, ["42", "41"]), anonymous(OWNER, ["42"]), anonymous(null, ["42"])]).toEqual([true, false, false]);
});

test("on a bot made for somebody else, the group that saves links keeps files and words of the owner, not of the first person of that bot", async () => {
  const saved: string[] = [], made = { allowFrom: [String(OTHER), String(OWNER)], groups: { [GROUP]: {} } };
  const deps = { root, access: () => rightsList(OWNER, made, () => open), locked: () => false, log: () => {}, gate: { reply: async () => {} } } as unknown as Parameters<typeof dispatchClip>[0];
  const send = (from: number, text: string) => dispatchClip(deps, { from, chat_id: GROUP, text, ts: 0, message_id: 1, image_path: "/made/up.jpg" } as ClipMsg, null, async (_, said) => { saved.push(said); return { code: 0, out: "", title: null }; });
  await send(OTHER, "just words");
  await send(OTHER, "https://example.com");
  await send(OWNER, "just words");
  expect(saved).toEqual(["https://example.com", "just words\nattachment: /made/up.jpg"]);
});

test("the setting counts only as a plain yes, and for each bot by itself", () => {
  const saved = process.env.TELEGRAM_BOT, config = (text: string) => writeFileSync(join(root, "config.json"), text);
  const read = (bot?: string) => { if (bot) process.env.TELEGRAM_BOT = bot; else delete process.env.TELEGRAM_BOT; return othersMayAsk(root); };
  mkdirSync(root, { recursive: true });
  try {
    expect(read()).toBe(false);
    config('{"telegram":{"othersMayAsk":true,"bots":{"family":{"on":true},"work":{"othersMayAsk":true}}}}');
    expect([read(), read("family"), read("work")]).toEqual([true, false, true]);
    config('{"telegram":{"othersMayAsk":"no"}}');
    expect(read()).toBe(false);
    config("{");
    expect(read()).toBe(false);
  } finally { if (saved === undefined) delete process.env.TELEGRAM_BOT; else process.env.TELEGRAM_BOT = saved; }
});
