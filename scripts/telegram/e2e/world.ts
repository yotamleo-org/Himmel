import { existsSync, readdirSync, readFileSync, realpathSync, rmSync, statSync, writeFileSync } from "node:fs";
import { basename, join } from "node:path";
import type { FakeTelegram } from "./fake-telegram";

export const REPO = join(import.meta.dir, "..", "..", "..");
export const OPERATOR = 4242001;
export const DIRECT = -1001000000001;
export const NEEDS_YOU = -1001000000002;
export const FIXTURE_THREAD = "11111111-2222-3333-4444-555555555555";
export const OLD_THREAD = "99999999-2222-3333-4444-555555555555";
export const CHIEF = "e2e-chief";
export const PROJECT = "e2e-project";

export type Call = { ts: number; verb: string; id: string | null; text: string; rc: number };
export type Trace = { pushed: number; picked: number; messageId: number; chat: number; marked?: number; first?: number; thread?: number; answered?: number };
export type Delivery = Trace & { sends: Call[]; lines: string[]; listCalls: number };
export type Setup = { defaultChief?: string; registry?: Record<string, string>; pointer?: string | null; sendDelayMs?: number; otherLive?: boolean };

export type World = ReturnType<typeof makeWorld>;

export function makeWorld(dir: string, tg: FakeTelegram, thread: string, real?: { bin: string; home: string; thread: string; alias: string }) {
  const consoles = join(dir, "bridge", "consoles");
  const callsFile = join(dir, "calls.jsonl");
  let nextMessageId = 1;

  const t3Calls = (): Call[] => existsSync(callsFile) ? readFileSync(callsFile, "utf8").split("\n").filter(Boolean).map((l) => JSON.parse(l)) : [];

  const threadRow = (threadId: string, chief: boolean) => ({
    threadId, projectId: PROJECT, title: chief ? CHIEF : "e2e old chief", status: "idle", latestRunId: "run:1",
    providerInstanceId: "claudeAgent_claude_chief", settled: !chief, pinned: chief, parentThreadId: null, updatedAt: new Date().toISOString(),
  });

  function setup(o: Setup = {}) {
    for (const f of ["e2e-chief.t3.json", "chief-neon.t3.json", "live-chief.json"]) rmSync(join(consoles, f), { force: true });
    writeFileSync(join(dir, "home", ".himmel", "config.json"), JSON.stringify({ telegram: {
      default_chief: o.defaultChief ?? `chief:${basename(REPO).toLowerCase()}`,
      chats: { "direct-chief": { id: String(DIRECT), profile: "chief-inbox" }, "needs-you": { id: String(NEEDS_YOU), state: "reply" } },
    } }));
    for (const [name, id] of Object.entries(o.registry ?? {})) writeFileSync(join(consoles, `${name}.t3.json`), JSON.stringify({ thread: id }));
    const pointer = o.pointer === undefined ? thread : o.pointer;
    const checkout = realpathSync(REPO);
    if (pointer) writeFileSync(join(consoles, "live-chief.json"), JSON.stringify({ checkout, project: basename(checkout).toLowerCase(), thread: pointer, name: CHIEF, since: new Date().toISOString() }));
    writeFileSync(join(dir, "threads.json"), JSON.stringify({ threads: [threadRow(thread, true), { ...threadRow(OLD_THREAD, false), settled: !o.otherLive }], real, sendDelayMs: o.sendDelayMs ?? 0 }));
  }

  async function until(done: () => boolean, ms = real ? 180_000 : 60_000): Promise<void> {
    const end = Date.now() + ms;
    while (!done()) {
      if (Date.now() > end) throw new Error("harness: timed out waiting for the poller");
      await Bun.sleep(20);
    }
  }

  async function quiet(ms = 400): Promise<void> {
    let seen = -1;
    let since = Date.now();
    await until(() => {
      const n = tg.calls.length + t3Calls().length;
      if (n !== seen) { seen = n; since = Date.now(); }
      return Date.now() - since >= ms;
    });
  }

  function drained(): boolean {
    const inbound = join(dir, "bridge", "inbound.jsonl");
    if (!existsSync(inbound)) return true;
    const cursor = `${inbound}.cursor`;
    return existsSync(cursor) && Number(readFileSync(cursor, "utf8")) >= statSync(inbound).size;
  }

  function linesWaiting(): boolean {
    const held = join(consoles, "held");
    return existsSync(held) && readdirSync(held).some((f) => f.endsWith(".json"));
  }

  function push(chat: number,fields: Record<string, unknown>) {
    const messageId = nextMessageId++;
    const pushed = Date.now();
    const update = tg.push({ message: { message_id: messageId, date: Math.floor(pushed / 1000), chat: { id: chat }, from: { id: OPERATOR }, ...fields } });
    return { update, messageId, pushed, chat };
  }

  async function settle(update: number): Promise<number> {
    await until(() => tg.picked.has(update));
    const polls = tg.polls();
    await until(() => tg.polls() > polls);
    await until(() => drained() && !linesWaiting());
    await quiet();
    return tg.picked.get(update)!;
  }

  function observe(p: { pushed: number; chat: number; messageId: number; picked: number }, callsBefore: number, tgBefore: number): Delivery {
    const calls = t3Calls().slice(callsBefore);
    const sends = calls.filter((c) => c.verb === "send");
    const sent = calls.findIndex((c) => c.verb === "send" && c.rc === 0);
    const onPath = sent < 0 ? calls : calls.slice(0, sent);
    const out = tg.calls.slice(tgBefore).filter((c) => c.chat === p.chat);
    const mark = out.find((c) => c.method === "setMessageReaction" && c.body.message_id === p.messageId && c.body.reaction?.length);
    return {
      ...p, sends, listCalls: onPath.filter((c) => c.verb === "list").length,
      lines: out.filter((c) => c.method === "sendMessage").map((c) => String(c.body.text)),
      marked: mark?.ts, first: out.find((c) => c === mark || /^(sendMessage|sendDocument)$/.test(c.method))?.ts, thread: sends.find((s) => s.rc === 0)?.ts,
    };
  }

  async function say(chat: number, fields: Record<string, unknown>): Promise<Delivery> {
    const callsBefore = t3Calls().length;
    const tgBefore = tg.calls.length;
    const p = push(chat, fields);
    const picked = await settle(p.update);
    return observe({ ...p, picked }, callsBefore, tgBefore);
  }

  async function tap(chat: number, data: string): Promise<void> {
    const update = tg.push({ callback_query: { id: `cb-${data}`, from: { id: OPERATOR }, message: { message_id: nextMessageId++, chat: { id: chat } }, data } });
    await settle(update);
  }

  async function run(cmd: string[], env: Record<string, string> = {}, stdin = "") {
    const p = Bun.spawn(cmd, { cwd: dir,env: { ...process.env, ...env }, stdin: Buffer.from(stdin), stdout: "pipe", stderr: "pipe" });
    const [out, err, rc] = await Promise.all([new Response(p.stdout).text(), new Response(p.stderr).text(), p.exited]);
    return { rc, out, err };
  }

  const route = (args: string[], env: Record<string, string> = {}) => run([process.execPath, "--no-env-file", join(REPO, "scripts", "telegram", "chief-route.ts"), ...args], env);

  async function chiefSends(args: string[], env: Record<string, string> = {}) {
    const tgBefore = tg.calls.length;
    const res = await route(args, env);
    await quiet();
    const sent = tg.calls.slice(tgBefore).filter((c) => c.method === "sendMessage" || c.method === "setMessageReaction");
    return { ...res, sent };
  }

  async function answer(d: Delivery): Promise<void> {
    if (!d.thread) return;
    const { sent } = await chiefSends(["reply", "--chief", CHIEF, "--kind", "chief-reply", String(d.chat), `answer to ${d.messageId}`]);
    d.answered = sent.find((c) => c.chat === d.chat)?.ts;
  }

  return { dir, tg, thread, setup, say, tap, run, route, chiefSends, answer, quiet, push, settle, observe, t3Calls };
}
