// Promise: operator lines reach the live chief once, in order, even after a bridge restart.
import { afterAll, beforeAll, describe, expect, spyOn, test } from "bun:test";
import { Database } from "bun:sqlite";
import { cpSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync, symlinkSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import * as bus from "./bus";
import { chiefDeliveriesIdle, recordAsk, ackLastLine, makeChiefTap, rememberSent, consoleReplyTarget, registerT3Chief, routeToConsole, sendWaiting, spawnT3Send, type ConsoleRoute, type T3Send } from "./chief-route";
import { scratchEnv } from "./e2e/scratch";
import { hasT3Program, liveChiefPath, readLiveChief, projectPath, refreshLiveChief, repliesUnread, T3_THREAD_ID, type T3Cli } from "./live-chief";

const OLD = "11111111-1111-4111-8111-111111111111";
const NEW = "22222222-2222-4222-8222-222222222222";
const NEXT = "33333333-3333-4333-8333-333333333333";

const dirs: string[] = [];
const gate = () => { let open!: () => void; const shut = new Promise<void>((done) => { open = done; }); return { open, shut }; };
const root = () => { const d = mkdtempSync(join(tmpdir(), "live-chief-")); dirs.push(d); return d; };
afterAll(() => { for (const d of dirs) rmSync(d, { recursive: true, force: true }); });

const accessList = (allowFrom: string[]) => { const file = join(root(), "access.json"); writeFileSync(file, JSON.stringify({ allowFrom })); return file; };
const accessBefore = process.env.TELEGRAM_ACCESS_PATH;
beforeAll(() => { process.env.TELEGRAM_ACCESS_PATH = accessList(["7"]); });
afterAll(() => { if (accessBefore === undefined) delete process.env.TELEGRAM_ACCESS_PATH; else process.env.TELEGRAM_ACCESS_PATH = accessBefore; });

type Thread = { threadId: string; title?: string; providerInstanceId?: string; settled?: boolean; pinned?: boolean; parentThreadId?: string | null; createdAt?: string; last?: string; said?: string[] };
const thread = (threadId: string, extra: Partial<Thread> = {}): Thread => ({ threadId, title: `Chief ${threadId[0]}`, providerInstanceId: "claudeAgent_claude_chief", settled: false, pinned: false, parentThreadId: null, createdAt: "2026-12-01T00:00:00Z", ...extra });

function fakeT3(threads: Thread[]) {
  const calls: string[] = [];
  const cli: T3Cli = async (args) => {
    calls.push(args.slice(0, 2).join(" "));
    if (args[1] === "list") return JSON.stringify(threads);
    const t = threads.find((x) => x.threadId === args[2]);
    return JSON.stringify({ messages: [...(t?.said ?? [t?.last ?? "ok"]).map((text) => ({ role: "assistant", text })), { role: "user", text: "later line" }] });
  };
  return { cli, calls, threads };
}

function sender(results: Record<string, { ok: boolean; detail: string; settled?: boolean }> = {}) {
  const sent: { thread: string; text: string }[] = [];
  const send: T3Send = async (to, text) => { sent.push({ thread: to, text }); return results[to] ?? { ok: true, detail: "" }; };
  return { sent, send };
}

async function route(r: string, cli: T3Cli, send: T3Send, what: ConsoleRoute, msg: { chat_id?: number; ts?: number; message_id?: number; reply_to_message_id?: number; reply_to_text?: string } = {}) {
  const out: { text: string; name?: string }[] = [];
  await routeToConsole(r, { from: 7, chat_id: 7, ...msg }, what, async (_c, text, name) => { out.push({ text, name }); }, send, { t3: cli });
  await chiefDeliveriesIdle();
  return out;
}
const plain = (text: string, name = "", isThread = false): ConsoleRoute => ({ kind: "console", name, text, thread: isThread });
const until = async (ready: () => boolean) => { for (let i = 0; i < 400 && !ready(); i++) await Bun.sleep(5); };
async function withEnv<T>(env: Record<string, string | undefined>, work: () => Promise<T>): Promise<T> {
  const set = (values: Record<string, string | undefined>) => { for (const [k, v] of Object.entries(values)) if (v === undefined) delete process.env[k]; else process.env[k] = v; };
  const saved = Object.fromEntries(Object.keys(env).map((k) => [k, process.env[k]]));
  set(env);
  try { return await work(); } finally { set(saved); }
}
const age = (r: string, ms: number) => { const at = new Date(Date.now() - ms); utimesSync(liveChiefPath(r), at, at); };

describe("who the live chief is", () => {
  test("pinned first, then newest; settled, child, non-chief and RETIRED threads are skipped", async () => {
    const r = root();
    const { cli, threads } = fakeT3([
      thread(OLD, { pinned: true }),
      thread(NEW, { providerInstanceId: "antigravity_chief", createdAt: "2026-12-09T00:00:00Z" }),
      thread(NEXT, { pinned: true, createdAt: "2026-12-09T00:00:00Z", last: "RETIRED: handed to the successor" }),
      thread("44444444-4444-4444-8444-444444444444", { settled: true, pinned: true }),
      thread("55555555-5555-4555-8555-555555555555", { parentThreadId: OLD, pinned: true }),
      thread("66666666-6666-4666-8666-666666666666", { providerInstanceId: "claudeAgent_worker-impl", pinned: true }),
    ]);
    expect((await refreshLiveChief(r, cli))?.thread).toBe(OLD);
    expect(Object.keys(JSON.parse(readFileSync(liveChiefPath(r), "utf8"))).sort()).toEqual(["checkout", "name", "project", "since", "thread"]);
    threads[0].pinned = false; threads[2].settled = true;
    expect((await refreshLiveChief(r, cli))?.thread).toBe(NEW);
  });

  test("a pinned thread that said RETIRED and answered once more is not picked", async () => {
    const r = root();
    const { cli, threads } = fakeT3([thread(OLD, { pinned: true, said: ["RETIRED: handed over", "a late child report"] }), thread(NEW)]);
    expect((await refreshLiveChief(r, cli))?.thread).toBe(NEW);
    threads[0].said = ["the RETIRED reply has moved out of the fetched messages"];
    expect((await refreshLiveChief(r, cli))?.thread).toBe(NEW);
  });

  test("a retired thread ranked below the live chief is remembered too", async () => {
    const r = root();
    const { cli, threads } = fakeT3([thread(OLD, { said: ["RETIRED: handed over"] }), thread(NEW, { pinned: true })]);
    expect((await refreshLiveChief(r, cli))?.thread).toBe(NEW);
    threads[0].said = ["later"];
    threads[1].settled = true;
    expect(await refreshLiveChief(r, cli)).toBeNull();
  });

  test("only a settled or unlisted thread is forgotten, and an unreadable list falls back to the replies", async () => {
    const r = root();
    const { cli, threads } = fakeT3([thread(OLD, { pinned: true, said: ["RETIRED: handed over"] }), thread(NEW)]);
    const live = async () => (await refreshLiveChief(r, cli))?.thread;
    expect(await live()).toBe(NEW);
    threads[0].said = ["back"];
    await expect(refreshLiveChief(r, async () => "not json")).rejects.toThrow();
    expect(await live()).toBe(NEW);
    threads[0].settled = true;
    expect(await live()).toBe(NEW);
    threads[0].settled = false;
    expect(await live()).toBe(OLD);
    writeFileSync(join(r, "consoles", "retired-chiefs.json"), "{torn");
    threads[0].said = ["RETIRED: again", "late"];
    expect(await live()).toBe(NEW);
    threads[0].said = ["back"];
    await refreshLiveChief(r, async () => "[]");
    expect(await live()).toBe(NEW);
    const [old] = threads.splice(0, 1);
    await live();
    threads.unshift(old);
    expect(await live()).toBe(OLD);
  });

  test("a later line to a known retired thread goes only to its successor", async () => {
    const r = root();
    const { cli } = fakeT3([thread(OLD, { pinned: true }), thread(NEW)]);
    await refreshLiveChief(r, cli);
    const sent: string[] = [];
    let warn = true;
    const send: T3Send = async (to) => { sent.push(to); return { ok: true, detail: "", retired: warn && to === OLD }; };
    await route(r, cli, send, plain("first"));
    warn = false;
    await route(r, cli, send, plain("second"));
    await route(r, cli, send, plain("to the old one", OLD));
    expect(sent).toEqual([OLD, NEW, NEW, NEW]);
  });

  test("a failed T3 answer never quotes what T3 said", async () => {
    await expect(refreshLiveChief(root(), async () => "SECRETTOKEN")).rejects.toThrow("t3 did not print JSON");
  });

  test("no chief removes the pointer; a T3 that cannot be asked leaves it", async () => {
    const r = root();
    const { cli, threads } = fakeT3([thread(OLD)]);
    await refreshLiveChief(r, cli);
    await expect(refreshLiveChief(r, async () => { throw new Error("down"); })).rejects.toThrow("down");
    expect((await readLiveChief(r))?.chief.thread).toBe(OLD);
    threads[0].settled = true;
    expect(await refreshLiveChief(r, cli)).toBeNull();
    expect(existsSync(liveChiefPath(r))).toBe(false);
  });

  test("every thread id form T3 uses is accepted and anything with a shell or path character is refused", () => {
    for (const ok of [
      OLD,
      `mcp:${OLD}`,
      `mcp:launch:${"0a".repeat(32)}`,
      `import:claudeAgent:${OLD}`,
      `import:codex:${OLD}`,
      `thread:project:${OLD}:${NEW}`,
      `thread:mcp:${OLD}:himmel-cost-audit-v1:0`,
      `thread:delegated-task:command%3Amcp%3A${OLD}%3Adelegate-task%3Ae15-t1-ship_queue.1`,
    ]) expect(ok).toMatch(T3_THREAD_ID);
    for (const bad of [
      "", "chief-neon", "-x", `-${OLD}`, `${OLD}\n`, `${OLD} `, "AAAAAAAA-1111-4111-8111-111111111111", `${OLD}; id`, "$(id)", `../${OLD}`,
      `mcp:${OLD}/..`, "mcp:", "mcp:launch:zz", `chief:${OLD}`, "thread:mcp", "thread:mcp:a b", "thread:mcp:a|b",
      "thread:mcp:a`id`", "thread:mcp:a\\b", "thread:mcp:a'b", "thread:other:x", `thread:mcp:${"a".repeat(600)}`,
    ]) expect(bad).not.toMatch(T3_THREAD_ID);
  });
});

describe("routing follows the live chief", () => {
  test("every thread id form can be registered and targeted by id", async () => {
    for (const id of [`mcp:${OLD}`, `mcp:launch:${"0a".repeat(32)}`, `import:claudeAgent:${OLD}`, `thread:delegated-task:command%3Amcp%3A${OLD}%3Adelegate-task%3Aship_queue.1`]) {
      const r = root(); const { cli } = fakeT3([]); const { sent, send } = sender();
      await registerT3Chief(r, "neon", id);
      await route(r, cli, send, plain("by id", id));
      await route(r, cli, send, plain("by name", "neon"));
      expect(sent.map((s) => s.thread)).toEqual([id, id]);
    }
  });

  test("a plain line, the alias, a bare /chief and an unset-inbox default all reach it with no registration", async () => {
    for (const what of [plain("chief:himmel hi"), plain("first hi"), plain("hi", "epoch-gone", true), plain("hi", "chief:himmel")]) {
      const r = root(); const { cli } = fakeT3([thread(OLD)]); const { sent, send } = sender();
      await withEnv({ T3_SEND_PROJECT: "/x/Himmel" }, async () => {
        const out = await route(r, cli, send, what);
        expect(sent.map((s) => s.thread)).toEqual([OLD]);
        expect(sent[0].text).toContain("hi");
        expect(sent[0].text).not.toContain("chief:himmel");
        expect(out.map((o) => o.text)).toEqual([expect.stringMatching(/^→ T3 chief [^(]+$/)]);
      });
    }
  });

  test("/chiefs lists it", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD)]);
    const out = await route(r, cli, sender().send, { kind: "consoles" });
    expect(out[0].text).toContain("Chief 1 — T3 thread 11111111");
  });

  test("an alias for another project sends nothing", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD)]); const { sent, send } = sender();
    const out = await route(r, cli, send, plain("chief:nobody hi"));
    expect(sent).toEqual([]);
    expect(out[0].text).toContain('no live chief for "chief:nobody"');
  });

  test("with no chief, one plain line and nothing is sent", async () => {
    const none = await route(root(), fakeT3([]).cli, sender().send, plain("hi"));
    expect(none.map((o) => o.text)).toEqual(["⚠️ no live chief — nothing was sent."]);
  });

  test("a fresh pointer is used without asking for the thread list", async () => {
    const r = root(); const { cli, calls } = fakeT3([thread(OLD)]);
    await refreshLiveChief(r, cli);
    calls.length = 0;
    const sent: string[] = [];
    let askedBeforeSend = -1;
    await route(r, cli, async (to) => { askedBeforeSend = calls.length; sent.push(to); return { ok: true, detail: "" }; }, plain("hi"));
    expect(sent).toEqual([OLD]);
    expect(askedBeforeSend).toBe(0);
  });

  test("a missing or old pointer is refreshed behind the message, never while it is held", async () => {
    const r = root(); const { cli, threads } = fakeT3([thread(OLD)]);
    await refreshLiveChief(r, cli);
    age(r, 3_600_000);
    threads[0].settled = true; threads.push(thread(NEW));
    let release!: () => void;
    const gate = new Promise<void>((done) => { release = done; });
    const slow: T3Cli = async (args) => { await gate; return cli(args); };
    const { sent, send } = sender();
    await routeToConsole(r, { from: 7, chat_id: 7 }, plain("hi"), async () => {}, send, { t3: slow });
    expect(sent).toEqual([]);
    release();
    await chiefDeliveriesIdle();
    expect(sent.map((s) => s.thread)).toEqual([NEW]);
  });

  test("a settled target refreshes the pointer and delivers to the successor", async () => {
    const r = root(); const { cli, threads } = fakeT3([thread(OLD)]);
    await refreshLiveChief(r, cli);
    threads[0].settled = true; threads.push(thread(NEW));
    const { sent, send } = sender({ [OLD]: { ok: false, detail: "settled", settled: true } });
    const out = await route(r, cli, send, plain("hi"));
    expect(sent.map((s) => s.thread)).toEqual([OLD, NEW]);
    expect(out.map((o) => o.text)).toEqual([expect.stringMatching(/^→ T3 chief .+ \(.+ handed over\)$/)]);
    expect((await readLiveChief(r))?.chief.thread).toBe(NEW);
  });

  test("a line that reached a RETIRED chief also goes to the successor", async () => {
    const r = root(); const { cli, threads } = fakeT3([thread(OLD)]);
    await refreshLiveChief(r, cli);
    threads[0].pinned = true; threads.push(thread(NEW));
    const sent: string[] = [];
    await route(r, cli, async (to) => { sent.push(to); return { ok: true, detail: "", retired: to === OLD }; }, plain("hi"));
    expect(sent).toEqual([OLD, NEW]);
  });

  test("the copy for the successor is never copied again", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD, { pinned: true }), thread(NEW), thread(NEXT, { createdAt: "2026-11-01T00:00:00Z" })]);
    await refreshLiveChief(r, cli);
    const sent: string[] = [];
    await route(r, cli, async (to) => { sent.push(to); return { ok: true, detail: "", retired: true }; }, plain("hi"));
    expect(sent).toEqual([OLD, NEW]);
  });

  test("a failed copy to the successor does not say nothing was sent", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD, { pinned: true }), thread(NEW)]);
    await refreshLiveChief(r, cli);
    const out = await route(r, cli, async (to) => to === OLD ? { ok: true, detail: "", retired: true } : { ok: false, detail: "boom" }, plain("hi"));
    const warning = out.map((m) => m.text).find((t) => t.includes("did not take"));
    expect(warning).toBe('⚠️ T3 chief "Chief 2" did not take the message (boom) — only the retired chief has the line.');
  });

  test("the check behind a send does not hold up the next line", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD)]); const { sent, send } = sender();
    await refreshLiveChief(r, cli);
    let release!: () => void;
    const gate = new Promise<void>((done) => { release = done; });
    const silent: T3Cli = async (args) => { await gate; return cli(args); };
    for (const text of ["first", "second"]) await routeToConsole(r, { from: 7, chat_id: 7 }, plain(text), async () => {}, send, { t3: silent });
    await until(() => sent.length === 2);
    const atOnce = sent.length;
    release();
    await chiefDeliveriesIdle();
    expect(atOnce).toBe(2);
  });

  test("a line to a retired chief with no successor says only the retired chief has it", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD)]);
    await refreshLiveChief(r, cli);
    const out = await route(r, cli, async () => ({ ok: true, detail: "", retired: true }), plain("hi"));
    expect(out.map((o) => o.text)).toContain("⚠️ Chief 1 has retired and there is no successor yet — only the retired chief has the line.");
  });

  test("a chief found retired after a send by the pointer gets a copy to the successor", async () => {
    for (const bound of [false, true]) {
      const r = root(); const { cli, threads, calls } = fakeT3([thread(OLD)]);
      await refreshLiveChief(r, cli);
      threads[0].pinned = true; threads[0].said = ["RETIRED: handed over", "a late child report"]; threads.push(thread(NEW));
      calls.length = 0;
      const sent: string[] = [];
      let askedBeforeSend = -1;
      await route(r, cli, async (to) => { if (!sent.length) askedBeforeSend = calls.length; sent.push(to); return { ok: true, detail: "" }; }, bound ? plain("hi", OLD, true) : plain("hi"));
      expect(sent).toEqual([OLD, NEW]);
      expect(askedBeforeSend).toBe(0);
    }
  });

  test("two copies reach the successor in the order the lines were written", async () => {
    for (let i = 0; i < 40; i++) {
      const r = root(); const { cli, threads } = fakeT3([thread(OLD)]);
      await refreshLiveChief(r, cli);
      threads[0].pinned = true; threads[0].said = ["RETIRED: handed over", "a late child report"]; threads.push(thread(NEW));
      let release!: () => void;
      const gate = new Promise<void>((done) => { release = done; });
      const slow: T3Cli = async (args) => { await gate; return cli(args); };
      const { sent, send } = sender();
      for (const text of ["one", "two"]) await routeToConsole(r, { from: 7, chat_id: 7 }, plain(text), async () => {}, send, { t3: slow });
      release();
      await chiefDeliveriesIdle();
      expect(sent.filter((s) => s.thread === NEW).map((s) => s.text.split("] ")[1])).toEqual(["one", "two"]);
    }
  });

  test("a line for the successor waits for the copy of an earlier line that is still on its way", async () => {
    const r = root(); const { cli, threads } = fakeT3([thread(OLD)]); const { sent, send } = sender();
    await refreshLiveChief(r, cli);
    let release!: () => void;
    const gate = new Promise<void>((done) => { release = done; });
    const slow: T3Send = async (to, text, key) => { const out = send(to, text, key); if (to === OLD) await gate; return out; };
    await routeToConsole(r, { from: 7, chat_id: 7 }, plain("one"), async () => {}, slow, { t3: cli });
    await until(() => sent.length === 1);
    threads[0].pinned = true; threads[0].said = ["RETIRED: handed over", "a late child report"]; threads.push(thread(NEW), thread(NEXT, { createdAt: "2026-11-01T00:00:00Z" }));
    await refreshLiveChief(r, cli);
    await routeToConsole(r, { from: 7, chat_id: 7 }, plain("two"), async () => {}, slow, { t3: cli });
    await routeToConsole(r, { from: 7, chat_id: 7 }, plain("sent after two was held back", NEXT, true), async () => {}, slow, { t3: cli });
    await until(() => sent.some((s) => s.thread === NEXT));
    expect(sent.map((s) => s.thread)).toEqual([OLD, NEXT]);
    release();
    await chiefDeliveriesIdle();
    expect(sent.filter((s) => s.thread === NEW).map((s) => s.text.split("] ")[1])).toEqual(["one", "two"]);
  });

  test("a reply to a retired chief that is no longer the pointer is copied to the live one", async () => {
    const r = root(); const { cli, threads } = fakeT3([thread(OLD), thread(NEW, { createdAt: "2026-12-09T00:00:00Z" })]);
    expect((await refreshLiveChief(r, cli))?.thread).toBe(NEW);
    threads[0].said = ["RETIRED: handed over", "a late child report"];
    const { sent, send } = sender();
    await route(r, cli, send, plain("yes", OLD, true));
    expect(sent.map((s) => s.thread)).toEqual([OLD, NEW]);
  });

  test("when the check for a retired chief fails, the operator is told the line may sit unread", async () => {
    for (const how of ["T3 does not list", "T3 does not show that thread"]) {
      const r = root(); const { cli } = fakeT3([thread(OLD), thread(NEW, { createdAt: "2026-12-09T00:00:00Z" })]);
      await refreshLiveChief(r, cli);
      const failing: T3Cli = async (args) => { if (how === "T3 does not list" || args[2] === OLD) throw new Error("timed out"); return cli(args); };
      const { sent, send } = sender();
      const out = await route(r, failing, send, plain("hi", OLD, true));
      expect(sent.map((s) => s.thread)).toEqual([OLD]);
      expect(out.map((o) => o.text)).toContain('⚠️ your line went to T3 chief "11111111", but T3 did not say whether it is still working. If no answer comes, send the line again.');
    }
  });

  test("an ordinary line still goes to the live chief when the retired one's replies cannot be read", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD), thread(NEW, { createdAt: "2026-12-09T00:00:00Z" })]);
    await refreshLiveChief(r, cli);
    age(r, 3_600_000);
    const failing: T3Cli = async (args) => { if (args[2] === OLD) throw new Error("timed out"); return cli(args); };
    const { sent, send } = sender();
    const out = await route(r, failing, send, plain("hi"));
    expect(sent.map((s) => s.thread)).toEqual([NEW]);
    expect(out.map((o) => o.text)).toEqual([expect.stringMatching(/^→ T3 chief [^(]+$/)]);
  });

  test("a copy the send calls for does not overtake the copy still waiting for its check", async () => {
    const r = root(); const { cli, threads } = fakeT3([thread(OLD)]);
    await refreshLiveChief(r, cli);
    threads[0].pinned = true; threads[0].said = ["RETIRED: handed over", "a late child report"]; threads.push(thread(NEW));
    let release!: () => void;
    const gate = new Promise<void>((done) => { release = done; });
    const slow: T3Cli = async (args) => { await gate; return cli(args); };
    const successor: string[] = [];
    const send: T3Send = async (to, text) => {
      if (to === NEW) successor.push(text.split("] ")[1]);
      return { ok: true, detail: "", retired: to === OLD && text.endsWith("two") };
    };
    for (const text of ["one", "two"]) await routeToConsole(r, { from: 7, chat_id: 7 }, plain(text), async () => {}, send, { t3: slow });
    release();
    await chiefDeliveriesIdle();
    expect(successor).toEqual(["one", "two"]);
  });

  test("with no check pending, the copy a send calls for is held at once", async () => {
    const r = root(); const { cli, threads } = fakeT3([thread(OLD)]);
    await refreshLiveChief(r, cli);
    threads[0].pinned = true; threads.push(thread(NEW));
    let release!: () => void;
    const gate = new Promise<void>((done) => { release = done; });
    const slow: T3Cli = async (args) => { await gate; return cli(args); };
    await routeToConsole(r, { from: 7, chat_id: 7 }, plain("hi"), async () => {}, async (to) => ({ ok: true, detail: "", retired: to === OLD }), { t3: slow });
    const waiting = () => readdirSync(join(r, "consoles", "held")).filter((f) => f.endsWith(".json")).map((f) => JSON.parse(readFileSync(join(r, "consoles", "held", f), "utf8")));
    await until(() => waiting().some((h) => h.copy));
    const [held] = waiting();
    release();
    await chiefDeliveriesIdle();
    expect(held).toMatchObject({ copy: true, ended: OLD });
    expect(held.check).toBeUndefined();
  });

  test("a second refresh does not wipe a thread that could not be read before the check looks", async () => {
    const r = root(); const { cli } = fakeT3([thread(NEW, { createdAt: "2026-12-09T00:00:00Z" }), thread(OLD, { createdAt: "2026-12-05T00:00:00Z" }), thread(NEXT)]);
    let release!: () => void; let reached!: () => void;
    const gate = new Promise<void>((done) => { release = done; });
    const third = new Promise<void>((done) => { reached = done; });
    const first = refreshLiveChief(r, async (args) => {
      if (args[2] === OLD) throw new Error("timed out");
      if (args[2] === NEXT) { reached(); await gate; }
      return cli(args);
    });
    await third;
    let listed!: () => void;
    const reading = new Promise<void>((done) => { listed = done; });
    const second = refreshLiveChief(r, async (args) => { if (args[1] !== "list") { listed(); await gate; } return cli(args); }, NEXT);
    await reading;
    const between = repliesUnread(OLD);
    release();
    await Promise.all([first, second]);
    expect(between).toBe(true);
  });

  test("under lockdown a line is not sent and the operator is told", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD)]); const { sent, send } = sender();
    await refreshLiveChief(r, cli);
    writeFileSync(join(r, "lockdown"), "locked\n");
    const out = await route(r, cli, send, plain("hi"));
    expect(sent).toEqual([]);
    expect(out.map((o) => o.text)).toEqual(["⚠️ lockdown is on — nothing was sent."]);
  });

  test("a line still waiting for T3 when lockdown is set is not sent", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD)]); const { sent, send } = sender();
    let release!: () => void;
    const gate = new Promise<void>((done) => { release = done; });
    const said: string[] = [];
    await routeToConsole(r, { from: 7, chat_id: 7 }, plain("go ahead"), async (_c, text) => { said.push(text); }, send, { t3: async (args) => { await gate; return cli(args); } });
    writeFileSync(join(r, "lockdown"), "locked\n");
    release();
    await chiefDeliveriesIdle();
    expect(sent).toEqual([]);
    expect(said).toEqual(["⚠️ lockdown is on — nothing was sent."]);
  });

  test("no copy goes to the successor once lockdown is set", async () => {
    for (const how of ["send says retired", "the check behind the send finds it"]) {
      const r = root(); const { cli, threads } = fakeT3([thread(OLD)]);
      await refreshLiveChief(r, cli);
      threads[0].pinned = true; threads.push(thread(NEW));
      if (how !== "send says retired") threads[0].said = ["RETIRED: handed over"];
      const sent: string[] = [];
      const out = await route(r, cli, async (to) => {
        sent.push(to);
        writeFileSync(join(r, "lockdown"), "locked\n");
        return { ok: true, detail: "", retired: how === "send says retired" };
      }, plain("hi"));
      expect(sent).toEqual([OLD]);
      expect(out.map((o) => o.text)).toContain("⚠️ lockdown is on — only the retired chief has the line.");
    }
  });

  test("/chiefs says that T3 did not answer", async () => {
    const down: T3Cli = async () => { throw new Error("down"); };
    const r = root();
    const out = await route(r, down, sender().send, { kind: "consoles" });
    expect(out.map((o) => o.text)).toEqual(["⚠️ T3 did not say who the live chief is."]);
  });

  test("a station with no t3 program answers as it did before T3 chiefs", async () => {
    const saved = process.env.T3_SEND_BIN;
    process.env.T3_SEND_BIN = join(root(), "no-such-t3");
    try {
      for (const what of [plain("hi"), { kind: "consoles" } as ConsoleRoute]) {
        const r = root(); const said: string[] = [];
        await routeToConsole(r, { from: 7, chat_id: 7 }, what, async (_c, text) => { said.push(text); }, sender().send);
        await chiefDeliveriesIdle();
        expect(said).toEqual(["⚠️ no live chief — nothing was sent."]);
      }
    } finally { if (saved === undefined) delete process.env.T3_SEND_BIN; else process.env.T3_SEND_BIN = saved; }
  });

  test("a pointer of another project is not used", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD)]);
    await withEnv({ T3_SEND_PROJECT: "/x/himmel" }, async () => { await refreshLiveChief(r, cli); });
    await withEnv({ T3_SEND_PROJECT: "/y/himmel" }, async () => { expect(await readLiveChief(r)).toBeNull(); });
    await withEnv({ T3_SEND_PROJECT: "/x/elsewhere" }, async () => { expect(await readLiveChief(r)).toBeNull(); });
    await withEnv({ T3_SEND_PROJECT: "/x/himmel" }, async () => { expect((await readLiveChief(r))?.chief.thread).toBe(OLD); });
  });

  test("a settled target with no successor says so and keeps the ask open", async () => {
    const r = root(); const { cli, threads } = fakeT3([thread(OLD)]);
    await refreshLiveChief(r, cli);
    threads[0].settled = true;
    await recordAsk(r, 7, "Needs you: sign the notes.");
    const { sent, send } = sender({ [OLD]: { ok: false, detail: "settled", settled: true } });
    const out = await route(r, cli, send, plain("hi"), { ts: Math.floor(Date.now() / 1000) + 1 });
    expect(out.map((o) => o.text)).toEqual(["⚠️ no live chief — nothing was sent."]);
    expect(sent[0].text).toContain("answers=1");
    expect(readFileSync(join(r, "consoles", "asks.ndjson"), "utf8")).not.toContain('"answered"');
  });

  test("a plain yes answers the numbered question that was asked last", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD)]);
    await refreshLiveChief(r, cli);
    await recordAsk(r, 7, "Needs you 12: sign the notes?");
    const { sent, send } = sender();
    await route(r, cli, send, plain("yes"), { ts: Math.floor(Date.now() / 1000) + 1 });
    expect(sent[0].text).toContain("answers=1");
  });

  test("a reply bound to a thread id survives a rename, and a reply to an ended thread goes to the live chief with the quote", async () => {
    const r = root(); const { cli, threads } = fakeT3([thread(OLD), thread(NEW, { createdAt: "2026-11-01T00:00:00Z" })]);
    await rememberSent(r, 7, 500, { console: NEW, text: "a question from the second thread" });
    threads[1].title = "Renamed";
    const bound = await consoleReplyTarget(r, 7, 500);
    expect(bound).toBe(NEW);
    const { sent, send } = sender();
    await route(r, cli, send, plain("yes", bound!, true), { reply_to_message_id: 500, reply_to_text: "a question from the second thread" });
    expect(sent.map((s) => s.thread)).toEqual([NEW]);
    const gone = sender({ [NEW]: { ok: false, detail: "settled", settled: true } });
    threads[1].settled = true;
    const out = await route(r, cli, gone.send, plain("yes", bound!, true), { reply_to_message_id: 500, reply_to_text: "a question from the second thread" });
    expect(out.map((o) => o.text)).toEqual(["→ T3 chief Chief 1 (22222222 handed over)"]);
    expect(gone.sent.map((s) => s.thread)).toEqual([NEW, OLD]);
    expect(gone.sent[1].text).toContain('quote="a question from the second thread"');
  });
});

describe("ack", () => {
  const outbox = (r: string) => join(r, "sessions", "__chat__", "outbox.jsonl");

  test("an ack made while the send is still running marks that message, and a failed send leaves the earlier one", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD)]);
    await route(r, cli, async () => { await ackLastLine(r, OLD); return { ok: true, detail: "" }; }, plain("one"), { message_id: 40 });
    await route(r, cli, sender().send, plain("two"), { message_id: 41 });
    await route(r, cli, sender({ [OLD]: { ok: false, detail: "boom" } }).send, plain("three"), { message_id: 42 });
    await ackLastLine(r, OLD);
    expect(readFileSync(outbox(r), "utf8")).toBe('{"reaction":"👍","message_id":40}\n{"reaction":"👍","message_id":41}\n');
    await expect(ackLastLine(r, OLD)).rejects.toThrow("there is nothing to mark");
  });

  test("the line carries its message id, ack <id> marks that one, and a bare ack never guesses between two", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD)]); const { sent, send } = sender();
    await route(r, cli, send, plain("one"), { message_id: 40 });
    await route(r, cli, send, plain("stop"), { message_id: 41 });
    expect(sent.map((s) => s.text)).toEqual(["[telegram from=7 chat=7 msg=40] one", "[telegram from=7 chat=7 msg=41] stop"]);
    await expect(ackLastLine(r, OLD)).rejects.toThrow("2 Telegram lines in this thread have no mark");
    await expect(ackLastLine(r, OLD, 39)).rejects.toThrow("message 39 did not go to this thread");
    expect(existsSync(outbox(r))).toBe(false);
    await ackLastLine(r, OLD, 40);
    expect(readFileSync(outbox(r), "utf8")).toBe('{"reaction":"👍","message_id":40}\n');
  });

  test("after ack <id>, a bare ack still refuses while two lines have no mark", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD)]); const { send } = sender();
    await route(r, cli, send, plain("one"), { message_id: 40 });
    await route(r, cli, send, plain("two"), { message_id: 41 });
    await ackLastLine(r, OLD, 40);
    await route(r, cli, send, plain("stop"), { message_id: 42 });
    await expect(ackLastLine(r, OLD)).rejects.toThrow("2 Telegram lines in this thread have no mark");
    await ackLastLine(r, OLD, 42);
    expect((await ackLastLine(r, OLD)).message_id).toBe(41);
  });

  test("a line file with one count for all lines is still read", async () => {
    const r = root();
    mkdirSync(join(r, "consoles", "t3-last"), { recursive: true });
    writeFileSync(join(r, "consoles", "t3-last", `${OLD}.json`), JSON.stringify({ lines: [{ chat: 7, message_id: 40 }, { chat: 7, message_id: 41 }], fresh: 1 }));
    expect((await ackLastLine(r, OLD)).message_id).toBe(41);
  });

  test("a line with no message id does not block a bare ack", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD)]); const { send } = sender();
    await route(r, cli, send, plain("a note with no id"));
    await route(r, cli, send, plain("one"), { message_id: 40 });
    expect((await ackLastLine(r, OLD)).message_id).toBe(40);
  });

  test("fails plainly for a thread with no line, a line with no message id and a bad id", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD)]); const { send } = sender();
    await expect(ackLastLine(r, OLD)).rejects.toThrow("no Telegram line reached this thread");
    await expect(ackLastLine(r, "../../x")).rejects.toThrow("no Telegram line reached this thread");
    await route(r, cli, send, plain("front desk forward"));
    await expect(ackLastLine(r, OLD)).rejects.toThrow("no message id");
    expect(existsSync(outbox(r))).toBe(false);
  });

  const cliRun = (r: string) => async (env: Record<string, string>, ...args: string[]) => {
    const p = Bun.spawn(["bun", join(import.meta.dir, "chief-route.ts"), ...args], { env: { ...process.env, BRIDGE_ROOT: r, ...env }, stdout: "pipe", stderr: "pipe" });
    return { code: await p.exited, out: await new Response(p.stdout).text(), err: await new Response(p.stderr).text() };
  };

  test("reply with the words alone goes to the chat of the thread's last line, under that message", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD)]); const { send } = sender(); const run = cliRun(r);
    await route(r, cli, send, plain("one"), { message_id: 40 });
    await route(r, cli, send, plain("two"), { message_id: 41 });
    expect((await run({ T3CODE_THREAD_ID: OLD }, "reply", "all merged")).code).toBe(0);
    const lines = () => readFileSync(outbox(r), "utf8").trim().split("\n").map((l) => JSON.parse(l));
    expect(lines()).toEqual([expect.objectContaining({ text: "all merged", console: OLD, kind: "chief-reply", reply_to_message_id: 41 })]);
    const none = await run({ T3CODE_THREAD_ID: NEW }, "reply", "all merged");
    expect(none.code).toBe(1);
    expect(none.err).toContain("no Telegram line reached this thread");
    expect((await run({ T3CODE_THREAD_ID: OLD }, "reply", "7")).code).toBe(1);
    expect(lines()).toHaveLength(1);
  });

  const sentBy = (r: string, session: string): any[] => {
    const file = join(r, "sessions", session, "outbox.jsonl");
    return existsSync(file) ? readFileSync(file, "utf8").trim().split("\n").map((l) => JSON.parse(l)).filter((l) => l.text) : [];
  };

  const withGroup = (work: () => Promise<void>) => {
    const file = join(root(), "access.json");
    writeFileSync(file, JSON.stringify({ allowFrom: ["7"], groups: { "-100": {} } }));
    return withEnv({ TELEGRAM_ACCESS_PATH: file }, work);
  };

  test("a reply with the words alone sends nothing when unmarked lines came from two chats", () => withGroup(async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD)]); const { send } = sender(); const run = cliRun(r);
    await route(r, cli, send, plain("one"), { message_id: 40 });
    await route(r, cli, send, plain("two"), { chat_id: -100, message_id: 41 });
    const out = await run({ T3CODE_THREAD_ID: OLD }, "reply", "all merged");
    expect(out.code).toBe(1);
    expect(out.err).toContain("name the chat");
    expect([...sentBy(r, "__chat__"), ...sentBy(r, "group_-100")]).toEqual([]);
  }));

  test("a reply with the words alone goes to the unmarked line, not to a later marked one in another chat", () => withGroup(async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD)]); const { send } = sender(); const run = cliRun(r);
    await route(r, cli, send, plain("one"), { message_id: 40 });
    await route(r, cli, send, plain("two"), { chat_id: -100, message_id: 41 });
    await ackLastLine(r, OLD, 41);
    expect((await run({ T3CODE_THREAD_ID: OLD }, "reply", "all merged")).code).toBe(0);
    expect(sentBy(r, "__chat__")).toEqual([expect.objectContaining({ text: "all merged", reply_to_message_id: 40 })]);
    expect(sentBy(r, "group_-100")).toEqual([]);
  }));

  test("the CLI verb reads the thread from T3CODE_THREAD_ID, and a reply from a thread is bound to it", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD)]); const { send } = sender();
    await route(r, cli, send, plain("hi"), { message_id: 7 });
    const run = cliRun(r);
    expect(await run({ T3CODE_THREAD_ID: OLD }, "ack")).toMatchObject({ code: 0, out: "acked 7 7\n" });
    const none = await run({ T3CODE_THREAD_ID: NEW }, "ack");
    expect(none).toMatchObject({ code: 1, out: "" });
    expect(none.err).toContain("nothing to mark");
    expect((await run({ T3CODE_THREAD_ID: OLD }, "reply", "7", "done")).code).toBe(0);
    const lines = readFileSync(outbox(r), "utf8").trim().split("\n").map((l) => JSON.parse(l));
    expect(lines[0]).toEqual({ reaction: "👍", message_id: 7 });
    expect((await run({ T3CODE_THREAD_ID: OLD }, "ack", "7")).out).toBe("acked 7 7\n");
    expect(lines[1]).toMatchObject({ text: "done", console: OLD });
  });
});

function stubT3(dir: string, opts: { settled?: boolean; unlisted?: boolean; gone?: boolean; dead?: boolean; theirs?: string; said?: string; onShow?: string; records?: boolean } = {}) {
  const db = new Database(join(dir, "t3.sqlite"));
  db.run("CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT, provider_instance_id TEXT, payload_json TEXT)");
  db.run("INSERT INTO orchestration_v2_projection_threads VALUES (?, 'claudeAgent_claude_chief', '{}')", [OLD]);
  if (opts.records) db.run("CREATE TABLE orchestration_v2_projection_messages (message_id TEXT, thread_id TEXT, role TEXT, payload_json TEXT, created_at TEXT)");
  db.close();
  mkdirSync(join(dir, "userdata"));
  writeFileSync(join(dir, "userdata", "settings.json"), JSON.stringify({ providerInstances: { claudeAgent_claude_chief: { driver: "claudeAgent", enabled: true } } }));
  const row = JSON.stringify({ threadId: OLD, title: "c", status: "idle", projectId: opts.theirs, settled: opts.settled === true, latestRunId: "r@" });
  const messages = JSON.stringify(opts.said ? [{ role: "assistant", text: opts.said }] : []);
  const stub = [
    "#!/usr/bin/env bash",
    `n=$(cat '${join(dir, "sent")}' 2>/dev/null | wc -c | tr -d ' ')`,
    opts.dead ? "echo 'server unreachable' >&2; exit 1" : "",
    'case "$2" in',
    `list) echo '[${opts.unlisted ? "" : row}]' | sed "s/r@/r$n/" ;;`,
    opts.gone ? "show) echo 'that thread is no longer available' >&2; exit 1 ;;" : `show) ${opts.onShow ?? ":"}; echo '{"thread":${row},"messages":${messages}}' | sed "s/r@/r$n/" ;;`,
    opts.records
      ? `send) cat > '${join(dir, "last")}'; cat '${join(dir, "last")}' >> '${join(dir, "sent")}'; sqlite3 '${join(dir, "t3.sqlite")}' "INSERT INTO orchestration_v2_projection_messages VALUES ('m' || abs(random()), '$3', 'user', json_object('text', CAST(readfile('${join(dir, "last")}') AS TEXT)), strftime('%Y-%m-%dT%H:%M:%fZ','now'))" ;;`
      : `send) cat >> '${join(dir, "sent")}' ;;`,
    "esac",
  ];
  writeFileSync(join(dir, "t3"), stub.join("\n") + "\n", { mode: 0o755 });
  const env: Record<string, string> = { T3_SEND_BIN: join(dir, "t3"), T3_SEND_PROJECT: dir, T3_SEND_LEDGER: join(dir, "ledger.jsonl"), T3_SEND_LOCKDIR: join(dir, "locks"), T3_SEND_DB: join(dir, "t3.sqlite"), T3CODE_HOME: dir };
  return { env, arrived: () => readFileSync(join(dir, "sent"), "utf8") };
}

describe("a delivery that waits outlives the process", () => {
  const held = (r: string) => join(r, "consoles", "held");
  const leftovers = (r: string) => existsSync(held(r)) ? readdirSync(held(r)).sort() : [];
  const child = async (r: string, body: string, env: Record<string, string> = {}) => {
    const script = join(r, "child.ts");
    writeFileSync(script, [
      `const { routeToConsole, chiefDeliveriesIdle, spawnT3Send } = await import(${JSON.stringify(join(import.meta.dir, "chief-route.ts"))});`,
      `const root = ${JSON.stringify(r)};`,
      `const t3 = async (args) => { await Bun.sleep(300); return JSON.stringify(args[1] === "list" ? ${JSON.stringify([thread(OLD)])} : { messages: [] }); };`,
      `const line = (text, id, send) => routeToConsole(root, { from: 7, chat_id: 7, message_id: id }, { kind: "console", name: "", text }, async () => {}, send, { t3 });`,
      body,
    ].join("\n"));
    const p = Bun.spawn(["bun", script], { env: { ...process.env, ...env }, stdout: "inherit", stderr: "inherit" });
    return p.exited;
  };
  const restart = async (r: string, send: T3Send, during: () => Promise<unknown> = async () => {}) => {
    const { cli } = fakeT3([thread(OLD)]);
    makeChiefTap({ root: r, authorize: () => true, answer: async () => {}, t3: cli, t3Send: send, operator: async () => 7 });
    await during();
    await chiefDeliveriesIdle();
  };
  const said = (r: string) => existsSync(join(r, "sessions", "__chat__", "outbox.jsonl")) ? readFileSync(join(r, "sessions", "__chat__", "outbox.jsonl"), "utf8").trim().split("\n").map((l) => JSON.parse(l)) : [];
  const ok = "const ok = async () => ({ ok: true, detail: '' });";

  test("an exit between the return and the delivery: the next start sends it, once", async () => {
    const r = root();
    expect(await child(r, `${ok} await line("status please", 41, ok); process.exit(143);`)).toBe(143);
    expect(leftovers(r).length).toBe(1);
    expect(statSync(join(held(r), leftovers(r)[0])).mode & 0o777).toBe(0o600);
    const { sent, send } = sender();
    await restart(r, send);
    expect(sent).toEqual([{ thread: OLD, text: "[telegram from=7 chat=7 msg=41] status please" }]);
    expect(leftovers(r)).toEqual([]);
    expect(said(r).map((l) => l.text)).toEqual([expect.stringMatching(/^→ T3 chief [^(]+$/)]);
  });

  test("an exit after the send and before the removal: the replay is dropped by t3-send's ledger", async () => {
    const r = root(); const { env, arrived } = stubT3(r);
    expect(await child(r, `await line("only once", 41, async (to, text, key) => { const out = await spawnT3Send(to, text, key); process.exit(out.ok ? 143 : 1); }); await chiefDeliveriesIdle();`, env)).toBe(143);
    expect(arrived()).toBe("[telegram from=7 chat=7 msg=41] only once");
    expect(leftovers(r).length).toBe(1);
    const saved = Object.keys(env).map((k) => [k, process.env[k]] as const);
    Object.assign(process.env, env);
    try { await restart(r, spawnT3Send); }
    finally { for (const [k, v] of saved) if (v === undefined) delete process.env[k]; else process.env[k] = v; }
    expect(arrived()).toBe("[telegram from=7 chat=7 msg=41] only once");
    expect(leftovers(r)).toEqual([]);
  });

  test("leftovers go first and in order, ahead of a line that arrives during the replay", async () => {
    const r = root();
    await child(r, `${ok} await line("one", 41, ok); await line("two", 42, ok); process.exit(143);`);
    const { sent, send } = sender(); const { cli } = fakeT3([thread(OLD)]);
    await restart(r, send, () => routeToConsole(r, { from: 7, chat_id: 7, message_id: 43 }, plain("three", OLD), async () => {}, send, { t3: cli }));
    expect(sent.map((s) => s.text.split("] ")[1])).toEqual(["one", "two", "three"]);
    expect(leftovers(r)).toEqual([]);
  });

  test("an unreadable leftover is set aside with one line and does not block the next", async () => {
    const r = root();
    await child(r, `${ok} await line("good", 41, ok); process.exit(143);`);
    writeFileSync(join(held(r), "000000000000000-bad.json"), "{not json");
    const { sent, send } = sender();
    await restart(r, send);
    expect(sent.map((s) => s.thread)).toEqual([OLD]);
    expect(leftovers(r)).toEqual(["000000000000000-bad.json.unreadable"]);
    expect(said(r).filter((l) => l.text.includes("could not be read")).length).toBe(1);
  });

  test("a broken leftover is not quoted in the log, a symlink is not followed and a temp file is removed", async () => {
    const r = root();
    mkdirSync(held(r), { recursive: true });
    writeFileSync(join(held(r), "001.json"), "SECRETTOKEN");
    writeFileSync(join(r, "outside"), JSON.stringify({ msg: { from: 7, chat_id: 7 }, key: "k", body: "from outside", thread: OLD }));
    symlinkSync(join(r, "outside"), join(held(r), "002.json"));
    writeFileSync(join(held(r), "003.json.0.tmp"), "half a line");
    const logged: string[] = [];
    const spy = spyOn(console, "error").mockImplementation((...a: unknown[]) => { logged.push(a.join(" ")); });
    const { sent, send } = sender();
    try { await restart(r, send); } finally { spy.mockRestore(); }
    expect(logged.join("\n")).not.toContain("SECRET");
    expect(sent).toEqual([]);
    expect(leftovers(r)).toEqual(["001.json.unreadable", "002.json.unreadable"]);
  });

  test("a line waiting when lockdown is set is not sent, and its file goes away", async () => {
    const r = root();
    await child(r, `${ok} await line("go ahead", 41, ok); process.exit(143);`);
    writeFileSync(join(r, "lockdown"), "locked\n");
    const { sent, send } = sender();
    await restart(r, send);
    expect(sent).toEqual([]);
    expect(said(r).map((l) => l.text)).toEqual(["⚠️ lockdown is on — nothing was sent."]);
    expect(leftovers(r)).toEqual([]);
  });

  test("a copy waiting over a restart is not sent under lockdown", async () => {
    const r = root();
    mkdirSync(held(r), { recursive: true });
    writeFileSync(join(held(r), "001.json"), JSON.stringify({ msg: { from: 7, chat_id: 7, ts: Math.floor(Date.now() / 1000), message_id: 41 }, key: "tg:7:41", body: "go ahead", ended: NEW, was: "Chief 2", copy: true }));
    writeFileSync(join(r, "lockdown"), "locked\n");
    const { sent, send } = sender();
    await restart(r, send);
    expect(sent).toEqual([]);
    expect(said(r).map((l) => l.text)).toEqual(["⚠️ lockdown is on — only the retired chief has the line."]);
    expect(leftovers(r)).toEqual([]);
  });

  test("a held line keeps its time, and an old one is refused like a stale inbound line", async () => {
    const r = root();
    const at = Math.floor(Date.now() / 1000) - 3600;
    await child(r, `${ok} await routeToConsole(root, { from: 7, chat_id: 7, message_id: 41, ts: ${at} }, { kind: "console", name: "", text: "go ahead" }, async () => {}, ok, { t3 }); process.exit(143);`);
    expect(JSON.parse(readFileSync(join(held(r), leftovers(r)[0]), "utf8")).msg.ts).toBe(at);
    const { sent, send } = sender();
    await restart(r, send);
    expect(sent).toEqual([]);
    expect(said(r)).toEqual([{ text: "⚠️ stale, resend — nothing was queued.", reply_to_message_id: 41 }]);
    expect(leftovers(r)).toEqual([]);
  });

  test("a stale line that was already being sent says it may have arrived", async () => {
    for (const copy of [false, true]) {
      const r = root();
      const body = copy
        ? `const t3b = async (args) => JSON.stringify(args[1] === "list" ? ${JSON.stringify([thread(OLD, { pinned: true }), thread(NEW)])} : { messages: [] });
           await routeToConsole(root, { from: 7, chat_id: 7, message_id: 41 }, { kind: "console", name: "", text: "go ahead" }, async () => {}, async (to) => { if (to === "${NEW}") process.exit(143); return { ok: true, detail: "", retired: true }; }, { t3: t3b });
           await chiefDeliveriesIdle();`
        : `await line("go ahead", 41, async () => process.exit(143)); await chiefDeliveriesIdle();`;
      expect(await child(r, body)).toBe(143);
      expect(leftovers(r).length).toBe(1);
      const file = join(held(r), leftovers(r)[0]);
      const waiting = JSON.parse(readFileSync(file, "utf8"));
      expect(waiting.copy === true).toBe(copy);
      waiting.msg.ts -= 3600;
      writeFileSync(file, JSON.stringify(waiting));
      const { sent, send } = sender();
      await restart(r, send);
      expect(sent).toEqual([]);
      expect(said(r).map((l) => l.text).filter((t) => t.startsWith("⚠️"))).toEqual(["⚠️ stale — it may have arrived, so it is not sent again. If no answer comes, send the line again."]);
      expect(leftovers(r)).toEqual([]);
    }
  });

  test("a line that was already being sent is never reported as not sent", async () => {
    for (const [locked, told] of [
      [false, "did not take the message (thread show failed) — it may have arrived, so it is not sent again."],
      [true, "⚠️ lockdown is on — it may have arrived, so it is not sent again."],
    ] as const) {
      const r = root();
      mkdirSync(held(r), { recursive: true });
      writeFileSync(join(held(r), "001.json"), JSON.stringify({ msg: { from: 7, chat_id: 7, ts: Math.floor(Date.now() / 1000), message_id: 41 }, key: "tg:7:41", body: "go ahead", thread: OLD, label: "Chief 1", tried: true }));
      if (locked) writeFileSync(join(r, "lockdown"), "locked\n");
      await restart(r, async () => ({ ok: false, detail: "thread show failed" }));
      const text = said(r).map((l) => l.text).join("\n");
      expect(text).toContain(told);
      expect(text).not.toContain("nothing was sent");
      expect(text).not.toContain("check the thread");
    }
  });

  test("the mark of a refused target does not travel on to the successor", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD), thread(NEW)]);
    let lists = 0; let release!: () => void; let asked!: () => void;
    const gate = new Promise<void>((done) => { release = done; });
    const again = new Promise<void>((done) => { asked = done; });
    const t3: T3Cli = async (args) => {
      if (args[1] === "list" && ++lists > 1) { asked(); await gate; }
      return cli(args);
    };
    const { send } = sender({ [NEW]: { ok: false, detail: "settled", settled: true }, [OLD]: { ok: false, detail: "settled", settled: true } });
    await routeToConsole(r, { from: 7, chat_id: 7, message_id: 41 }, plain("go ahead"), async () => {}, send, { t3 });
    await again;
    const waiting = JSON.parse(readFileSync(join(held(r), leftovers(r)[0]), "utf8"));
    release();
    await chiefDeliveriesIdle();
    expect(waiting.ended).toBeDefined();
    expect(waiting.tried).toBeUndefined();
  });

  test("with an empty or unreadable access list the held lines stay where they are", async () => {
    const r = root();
    await child(r, `${ok} await line("go ahead", 41, ok); process.exit(143);`);
    const before = leftovers(r);
    const { sent, send } = sender(); const { cli } = fakeT3([thread(OLD)]);
    makeChiefTap({ root: r, authorize: () => false, answer: async () => {}, t3: cli, t3Send: send, operator: async () => null });
    await chiefDeliveriesIdle();
    expect(sent).toEqual([]);
    expect(leftovers(r)).toEqual(before);
  });

  test("when the file cannot be written the send happens before the return", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD)]); const { sent, send } = sender();
    mkdirSync(join(r, "consoles"), { recursive: true });
    writeFileSync(held(r), "not a folder");
    await routeToConsole(r, { from: 7, chat_id: 7 }, plain("now"), async () => {}, send, { t3: cli });
    expect(sent.map((s) => s.thread)).toEqual([OLD]);
    const said: string[] = [];
    await routeToConsole(r, { from: 7, chat_id: 7 }, plain("later", OLD), async (_c, text) => { said.push(text); }, async () => ({ ok: false, detail: "thread show failed", down: true }), { t3: cli });
    expect(said).toEqual(['⚠️ T3 chief "Chief 1" did not take the message (thread show failed) — nothing was sent.']);
  });
});


describe("a line T3 did not take", () => {
  const heldAt = (r: string) => join(r, "consoles", "held");
  const kept = (r: string) => existsSync(heldAt(r)) ? readdirSync(heldAt(r)).sort() : [];
  const outbox = (r: string): any[] => existsSync(join(r, "sessions", "__chat__", "outbox.jsonl")) ? readFileSync(join(r, "sessions", "__chat__", "outbox.jsonl"), "utf8").trim().split("\n").map((l) => JSON.parse(l)) : [];
  const texts = (r: string) => outbox(r).map((l) => l.text);
  const now = () => Math.floor(Date.now() / 1000);

  function station(threads = [thread(OLD)]) {
    const t3 = fakeT3(threads);
    const s = {
      up: true, ...t3, sent: [] as { thread: string; text: string; key?: string }[], said: [] as string[],
      ask: (async (args) => { if (!s.up) throw new Error("down"); return t3.cli(args); }) as T3Cli,
      send: (async (to, text, key) => {
        if (!s.up) return { ok: false, detail: "thread show failed", down: true };
        if (threads.find((t) => t.threadId === to)?.settled) return { ok: false, detail: "settled", settled: true };
        s.sent.push({ thread: to, text, key });
        return { ok: true, detail: "" };
      }) as T3Send,
      write: async (r: string, what: ConsoleRoute, id?: number, ts?: number) => {
        await routeToConsole(r, { from: 7, chat_id: 7, message_id: id, ts }, what, async (_c, text) => { s.said.push(text); }, s.send, { t3: s.ask });
        await chiefDeliveriesIdle();
      },
      retry: async (r: string) => { sendWaiting(r, Date.now() + 60_000); await chiefDeliveriesIdle(); },
      start: async (r: string) => {
        makeChiefTap({ root: r, authorize: () => true, answer: async () => {}, t3: s.ask, t3Send: s.send, operator: async () => 7 });
        await chiefDeliveriesIdle();
      },
      bodies: (to?: string) => s.sent.filter((x) => !to || x.thread === to).map((x) => x.text.split("] ")[1]),
    };
    return s;
  }
  const leftover = (r: string, held: object, name = "001.json") => { mkdirSync(heldAt(r), { recursive: true }); writeFileSync(join(heldAt(r), name), JSON.stringify(held)); };
  const line = (extra: object = {}, ts = now()) => ({ msg: { from: 7, chat_id: 7, ts, message_id: 41 }, key: "tg:7:41", body: "go ahead", project: join(import.meta.dir, "../.."), ...extra });

  test("it arrives once when T3 is back, under one id, with no notice until it arrives", async () => {
    for (const what of [plain("status please"), plain("status please", OLD, true)]) {
      const r = root(); const s = station();
      s.up = false;
      await s.write(r, what, 41);
      await s.retry(r);
      await s.retry(r);
      expect(s.said).toEqual([]);
      expect(kept(r).length).toBe(1);
      s.up = true;
      await s.retry(r);
      await s.retry(r);
      expect(s.sent).toEqual([{ thread: OLD, text: "[telegram from=7 chat=7 msg=41] status please", key: "tg:7:41" }]);
      expect(s.said).toEqual([expect.stringMatching(/^→ T3 chief [^(]+$/)]);
      expect(kept(r)).toEqual([]);
    }
  });

  test("a line waiting for T3 is not sent once its sender's access is taken away", async () => {
    const r = root(); const s = station();
    s.up = false;
    await s.write(r, plain("go ahead", OLD, true), 41);
    await withEnv({ TELEGRAM_ACCESS_PATH: accessList(["8"]) }, async () => { s.up = true; await s.retry(r); });
    expect(s.sent).toEqual([]);
    expect(kept(r)).toEqual([]);
    expect(texts(r)).toEqual(["⚠️ a line was not sent: its sender is no longer allowed — nothing was sent."]);
  });

  test("a waiting line is kept, not sent, while the access list cannot be read", async () => {
    const r = root(); const s = station();
    s.up = false;
    await s.write(r, plain("go ahead", OLD, true), 41);
    await withEnv({ TELEGRAM_ACCESS_PATH: join(root(), "missing.json") }, async () => { s.up = true; await s.retry(r); });
    expect(s.sent).toEqual([]);
    expect(kept(r).length).toBe(1);
    await s.retry(r);
    expect(s.sent.map((x) => x.thread)).toEqual([OLD]);
  });

  for (const [how, down, want] of [["is not sent once it is stale behind a slow send", false, 1], ["keeps its 60 minutes behind a line T3 did not take", true, 2]] as const) {
    test(`a line that was fresh when it was queued ${how}`, async () => {
      const r = root(); const { cli } = fakeT3([thread(OLD)]); const said: string[] = []; const sent: string[] = [];
      let up = !down, tries = 0; const slow = gate();
      const send: T3Send = async (_to, text) => {
        tries++;
        if (!down) await slow.shut;
        if (!up) return { ok: false, detail: "thread show failed", down: true };
        sent.push(text);
        return { ok: true, detail: "" };
      };
      for (const [id, ts] of [[41, now()], [42, now() - 299]]) await routeToConsole(r, { from: 7, chat_id: 7, message_id: id, ts }, plain("go ahead", OLD, true), async (_c, text) => { said.push(text); }, send, { t3: cli });
      await until(() => tries > 0);
      const later = Date.now() + 2000;
      const clock = spyOn(Date, "now").mockImplementation(() => later);
      try {
        up = true; slow.open();
        await chiefDeliveriesIdle();
        sendWaiting(r, later + 60_000);
        await chiefDeliveriesIdle();
      } finally { clock.mockRestore(); }
      expect(sent.length).toBe(want);
      expect(said.filter((x) => x.startsWith("⚠️"))).toEqual(down ? [] : ["⚠️ stale — nothing was sent. If no answer comes, send the line again."]);
    });
  }

  test("a line whose send timed out is not replayed when neither the warning nor its copy can be written", async () => {
    const r = root(); const s = station();
    const real = bus.atomicWrite; let full = false;
    const disk = spyOn(bus, "atomicWrite").mockImplementation((path, data) => (full ? Promise.reject(new Error("no space left")) : real(path, data)));
    try {
      await routeToConsole(r, { from: 7, chat_id: 7, message_id: 41 }, plain("go ahead", OLD, true), async () => { throw new Error("outbox down"); },
        async () => { full = true; return { ok: false, detail: "the T3 send timed out; WRITE_STATE: unknown" }; }, { t3: s.ask });
      await chiefDeliveriesIdle();
    } finally { disk.mockRestore(); }
    expect(full).toBe(true);
    expect(kept(r)).toEqual([]);
  });

  test("it waits over a restart, up to 60 minutes from when it was written, and carries that time", async () => {
    const r = root(); const s = station();
    s.up = false;
    const at = now() - 1200;
    await s.write(r, plain("status please"), 41, at);
    expect(JSON.parse(readFileSync(join(heldAt(r), kept(r)[0]), "utf8"))).toMatchObject({ waits: true, msg: { ts: at } });
    const again = root(); const t = station();
    leftover(again, JSON.parse(readFileSync(join(heldAt(r), kept(r)[0]), "utf8")));
    leftover(again, line({ body: "and this" }, at + 5), "002.json");
    await t.start(again);
    const written = new Date(at * 1000).toISOString().slice(0, 19);
    expect(t.sent[0].text).toBe(`[telegram from=7 chat=7 msg=41 written=${written}Z] status please`);
    expect(t.bodies()).toEqual(["status please", "and this"]);
    expect(texts(again)).toEqual([expect.stringMatching(/^→ T3 chief [^(]+$/), expect.stringMatching(/^→ T3 chief [^(]+$/)]);
  });

  test("after 60 minutes there is one notice and no send", async () => {
    const r = root(); const s = station();
    s.up = false;
    await s.write(r, plain("go ahead"), 41);
    const later = Date.now() + 3_601_000;
    const clock = spyOn(Date, "now").mockImplementation(() => later);
    s.up = true;
    try { await s.retry(r); await s.retry(r); } finally { clock.mockRestore(); }
    expect(s.sent).toEqual([]);
    expect(s.said).toEqual(["⚠️ T3 did not take your line within 60 minutes (T3 did not say who the live chief is) — nothing was sent. Send it again if it still matters."]);
    expect(kept(r)).toEqual([]);
    const over = root();
    leftover(over, line({ waits: true }, now() - 3700));
    await s.start(over);
    expect(s.sent).toEqual([]);
    expect(texts(over)).toEqual(["⚠️ T3 did not take your line within 60 minutes — nothing was sent. Send it again if it still matters."]);
  });

  test("lockdown drops every waiting line, and lifting it before T3 is back sends none of them", async () => {
    const r = root(); const s = station([thread(OLD), thread(NEW)]);
    s.up = false;
    await s.write(r, plain("to a thread", NEW, true), 41);
    await s.write(r, plain("go ahead"), 42);
    await s.write(r, plain("one more"), 43);
    writeFileSync(join(r, "lockdown"), "locked\n");
    sendWaiting(r);
    await chiefDeliveriesIdle();
    expect(kept(r)).toEqual([]);
    rmSync(join(r, "lockdown"));
    s.up = true;
    await s.retry(r);
    expect(s.sent).toEqual([]);
    expect(s.said).toEqual(Array(3).fill("⚠️ lockdown is on — nothing was sent."));
  });

  test("lockdown set while a retry is under way stops it before the send", async () => {
    const r = root(); const s = station();
    s.up = false;
    await s.write(r, plain("go ahead"), 41);
    s.up = true;
    Object.defineProperty(s.threads[0], "last", { get: () => { writeFileSync(join(r, "lockdown"), "locked\n"); return "ok"; } });
    await s.retry(r);
    expect(existsSync(join(r, "lockdown"))).toBe(true);
    expect(s.sent).toEqual([]);
    expect(s.said).toEqual(["⚠️ lockdown is on — nothing was sent."]);
    expect(kept(r)).toEqual([]);
  });

  test("lockdown set after a retry has started stops it right before the send", async () => {
    const r = root(); const s = station();
    s.up = false;
    await s.write(r, plain("go ahead", OLD, true), 41);
    s.up = true;
    sendWaiting(r, Date.now() + 60_000);
    writeFileSync(join(r, "lockdown"), "locked\n");
    await chiefDeliveriesIdle();
    expect(s.sent).toEqual([]);
    expect(s.said).toEqual(["⚠️ lockdown is on — nothing was sent."]);
    expect(kept(r)).toEqual([]);
  });

  test("a lockdown that is set and lifted while T3 hangs still stops the line and the copy behind it", async () => {
    for (const hung of ["the send", "the check"]) {
      const r = root(); const s = station([thread(OLD, { said: ["RETIRED: handed over", "late"] }), thread(NEW, { createdAt: "2026-11-01T00:00:00Z" })]);
      let release!: () => void; let tries = 0;
      const gate = new Promise<void>((done) => { release = done; });
      const send: T3Send = async (to, text) => { if (hung === "the send" && !tries++) { await gate; return { ok: false, detail: "thread show failed", down: true }; } return s.send(to, text); };
      const slow: T3Cli = async (args) => { await gate; return s.cli(args); };
      const said: string[] = [];
      await routeToConsole(r, { from: 7, chat_id: 7, message_id: 41 }, plain("go ahead", OLD, true), async (_c, text) => { said.push(text); }, send, { t3: slow });
      await until(() => tries > 0 || said.length > 0);
      writeFileSync(join(r, "lockdown"), "locked\n");
      sendWaiting(r);
      rmSync(join(r, "lockdown"));
      release();
      await chiefDeliveriesIdle();
      await s.retry(r);
      expect(s.sent.map((x) => x.thread)).toEqual(hung === "the send" ? [] : [OLD]);
      expect(said.at(-1)).toBe(`⚠️ lockdown was on — ${hung === "the send" ? "nothing was sent" : "only the retired chief has the line"}.`);
      expect(kept(r)).toEqual([]);
    }
  });

  test("a line written after a lockdown was lifted is sent", async () => {
    const r = root(); const s = station();
    writeFileSync(join(r, "lockdown"), "locked\n");
    sendWaiting(r);
    rmSync(join(r, "lockdown"));
    const later = Date.now() + 1000;
    const clock = spyOn(Date, "now").mockImplementation(() => later);
    try { await s.write(r, plain("status please"), 41); } finally { clock.mockRestore(); }
    expect(s.bodies()).toEqual(["status please"]);
  });

  test("a waiting line under lockdown is not sent after a restart either", async () => {
    const r = root(); const s = station();
    leftover(r, line({ waits: true }, now() - 600));
    writeFileSync(join(r, "lockdown"), "locked\n");
    await s.start(r);
    rmSync(join(r, "lockdown"));
    await s.retry(r);
    expect(s.sent).toEqual([]);
    expect(texts(r)).toEqual(["⚠️ lockdown is on — nothing was sent."]);
  });

  test("it never goes to a chief of another project, even one whose folder has the same name", async () => {
    for (const what of [plain("yes, delete it"), plain("yes, delete it", OLD, true)]) {
      const r = root(); const s = station();
      s.up = false;
      await withEnv({ T3_SEND_PROJECT: "/one/himmel" }, () => s.write(r, what, 41));
      const file = readFileSync(join(heldAt(r), kept(r)[0]), "utf8");
      s.up = true;
      const again = root();
      leftover(again, JSON.parse(file));
      await withEnv({ T3_SEND_PROJECT: "/two/himmel" }, async () => { await s.retry(r); await s.start(again); });
      const told = "⚠️ the bridge now works for another project than when you wrote this line — nothing was sent.";
      expect(s.sent).toEqual([]);
      expect(s.said).toEqual([told]);
      expect(texts(again)).toEqual([told]);
    }
  });

  test("lines of one thread arrive in the order they were written, also around a plain line that waits for its chief", async () => {
    for (const lines of [[plain("one", OLD, true), plain("two"), plain("three", OLD, true)], [plain("one"), plain("two", OLD, true), plain("three")]]) {
      const r = root(); const s = station();
      s.up = false;
      for (const [i, what] of lines.entries()) await s.write(r, what, 41 + i);
      s.up = true;
      await s.retry(r);
      await s.retry(r);
      expect(s.bodies()).toEqual(["one", "two", "three"]);
    }
  });

  test("a hung send holds back only the lines of its own thread", async () => {
    const r = root(); const s = station([thread(OLD), thread(NEW)]);
    let release!: () => void;
    const gate = new Promise<void>((done) => { release = done; });
    const send: T3Send = async (to, text) => { if (to === OLD) await gate; return s.send(to, text); };
    const written = (async () => { for (const [text, to] of [["one", OLD], ["two", OLD], ["three", NEW]]) await routeToConsole(r, { from: 7, chat_id: 7 }, plain(text, to, true), async () => {}, send, { t3: s.ask }); })();
    await until(() => s.sent.length > 0);
    const meanwhile = s.bodies();
    release();
    await written;
    await chiefDeliveriesIdle();
    expect(meanwhile).toEqual(["three"]);
    expect(s.bodies(OLD)).toEqual(["one", "two"]);
  });

  test("a chief that was settled during the outage hands the line on", async () => {
    const r = root(); const s = station([thread(OLD), thread(NEW, { createdAt: "2026-11-01T00:00:00Z" })]);
    s.up = false;
    await s.write(r, plain("yes", OLD, true), 41);
    s.up = true;
    s.threads[0].settled = true;
    await s.retry(r);
    expect(s.sent.map((x) => x.thread)).toEqual([NEW]);
    expect(s.said).toEqual([expect.stringMatching(/^→ T3 chief .+ \(.+ handed over\)$/)]);
  });

  test("a line that may have arrived is not sent again and does not ask the operator to look", async () => {
    const r = root(); const s = station(); let sends = 0;
    const said: string[] = [];
    await routeToConsole(r, { from: 7, chat_id: 7, message_id: 41 }, plain("go ahead", OLD, true), async (_c, text) => { said.push(text); }, async () => { sends++; return { ok: false, detail: "WRITE_STATE: unknown" }; }, { t3: s.ask });
    await chiefDeliveriesIdle();
    await s.retry(r);
    expect(sends).toBe(1);
    expect(said).toEqual(['⚠️ T3 chief "11111111" did not take the message (WRITE_STATE: unknown) — it may have arrived, so it is not sent again.']);
  });

  test("a folder among the waiting lines stops none of them, and one notice names it", async () => {
    const r = root(); const s = station();
    mkdirSync(join(heldAt(r), "x.tmp"), { recursive: true });
    writeFileSync(join(heldAt(r), "x.tmp", "inside"), "");
    leftover(r, line());
    await s.start(r);
    expect(s.bodies()).toEqual(["go ahead"]);
    expect(texts(r).filter((t: string) => t.includes("x.tmp"))).toEqual(["⚠️ left behind in consoles/held, because it could not be read or removed: x.tmp. The other waiting lines go on."]);
    expect(kept(r)).toEqual(["x.tmp"]);
  });

  test("a reply to a retired chief with no successor gives one notice", async () => {
    const r = root(); const s = station([thread(OLD, { said: ["RETIRED: handed over", "a late child report"] })]);
    await s.write(r, plain("yes", OLD, true), 41);
    await s.retry(r);
    expect(s.said).toEqual([expect.stringMatching(/^→ T3 chief [^(]+$/), "⚠️ 11111111 has retired and there is no successor yet — only the retired chief has the line."]);
  });

  test("a check that a restart cut off is made at the next start", async () => {
    for (const retired of [true, false]) {
      const r = root(); const s = station([thread(OLD, { said: [retired ? "RETIRED: handed over" : "ok", "late"] }), thread(NEW, { createdAt: "2026-11-01T00:00:00Z" })]);
      const script = join(r, "child.ts");
      writeFileSync(script, `const { routeToConsole } = await import(${JSON.stringify(join(import.meta.dir, "chief-route.ts"))});
        await routeToConsole(${JSON.stringify(r)}, { from: 7, chat_id: 7, message_id: 41 }, { kind: "console", name: "${OLD}", text: "go ahead", thread: true }, async () => {}, async () => ({ ok: true, detail: "" }), { t3: async () => { await Bun.sleep(300); process.exit(143); } });
        await Bun.sleep(5000);`);
      expect(await Bun.spawn(["bun", script], { env: { ...process.env }, stdout: "inherit", stderr: "inherit" }).exited).toBe(143);
      await s.start(r);
      expect(s.sent.map((x) => x.thread)).toEqual(retired ? [NEW] : []);
      expect(texts(r)).toEqual([]);
      expect(kept(r)).toEqual([]);
    }
  });

  test("a restart in the middle of a send to a retired chief still brings the successor its copy", async () => {
    const r = root(); const s = station([thread(OLD, { said: ["RETIRED: handed over"] }), thread(NEW, { createdAt: "2026-11-01T00:00:00Z" })]);
    leftover(r, line({ thread: OLD, label: "Chief 1", tried: true }));
    await s.start(r);
    expect(s.sent.map((x) => x.thread)).toEqual([OLD, NEW]);
  });

  test("a copy uses the chief the check has just found and asks for no second list", async () => {
    const r = root(); const s = station([thread(OLD, { said: ["RETIRED: handed over", "late"] }), thread(NEW, { createdAt: "2026-11-01T00:00:00Z" })]);
    await s.write(r, plain("go ahead", OLD, true), 41);
    expect(s.sent.map((x) => x.thread)).toEqual([OLD, NEW]);
    expect(s.calls.filter((c) => c === "thread list").length).toBe(1);
  });

  test("a chief that retires or is settled while a refresh is reading is not missed", async () => {
    for (const how of ["retires", "is settled"]) {
      const r = root(); const s = station([thread(OLD), thread(NEW, { createdAt: "2026-11-01T00:00:00Z" })]);
      let release!: () => void; let reached!: () => void;
      const gate = new Promise<void>((done) => { release = done; });
      const second = new Promise<void>((done) => { reached = done; });
      const early = refreshLiveChief(r, async (args) => { const out = await s.cli(args); if (args[2] === NEW) { reached(); await gate; } return out; });
      await second;
      if (how === "retires") s.threads[0].said = ["RETIRED: handed over", "late"]; else s.threads[0].settled = true;
      const written = s.write(r, plain("go ahead", OLD, true), 41);
      await until(() => kept(r).filter((f) => f.endsWith(".json")).some((f) => JSON.parse(readFileSync(join(heldAt(r), f), "utf8")).ended));
      release();
      await Promise.all([early, written]);
      expect(s.sent.map((x) => x.thread)).toEqual(how === "retires" ? [OLD, NEW] : [NEW]);
    }
  });

  test("a chief that leaves T3's list between the list and its replies does not stop the search", async () => {
    const r = root(); const s = station([thread(OLD, { pinned: true }), thread(NEW)]);
    const cli: T3Cli = async (args) => { if (args[2] === OLD) { s.threads.splice(0, 1); throw new Error("no longer available"); } return s.cli(args); };
    expect((await refreshLiveChief(r, cli))?.thread).toBe(NEW);
    await expect(refreshLiveChief(root(), async (args) => { if (args[1] === "show") throw new Error("timed out"); return s.cli(args); })).rejects.toThrow("timed out");
  });

  test("the t3 program is found the way t3-send.sh finds it", async () => {
    const home = root(); const bin = join(home, ".t3", "bin");
    mkdirSync(bin, { recursive: true });
    writeFileSync(join(bin, "t3"), "#!/bin/sh\n", { mode: 0o755 });
    const none = { T3_SEND_BIN: undefined, T3_ACP_MCP_NODE: undefined, T3_ACP_MCP_ENTRYPOINT: undefined, HOME: home };
    await withEnv({ ...none, T3_ACP_MCP_NODE: join(home, "gone"), T3_ACP_MCP_ENTRYPOINT: join(bin, "t3") }, async () => { expect(hasT3Program()).toBe(true); });
    await withEnv({ ...none, T3_SEND_BIN: "t3", PATH: bin }, async () => { expect(hasT3Program()).toBe(true); });
    await withEnv({ ...none, T3_SEND_BIN: "t3", PATH: home }, async () => { expect(hasT3Program()).toBe(false); });
  });
});

describe("which chief a reply from a thread is bound to", () => {
  test("a Konsole inbox name is kept, an owed reply is not bound, any other --chief is replaced", async () => {
    const r = root();
    mkdirSync(join(r, "consoles"), { recursive: true });
    writeFileSync(join(r, "consoles", "neon.md"), "");
    writeFileSync(join(r, "doc.md"), "");
    const run = async (...args: string[]) => {
      const p = Bun.spawn(["bun", join(import.meta.dir, "chief-route.ts"), "reply", ...args], { env: { ...process.env, BRIDGE_ROOT: r, T3CODE_THREAD_ID: OLD, CHIEF_ROUTE_RECEIPT_WAIT_SEC: "0" }, stdout: "ignore", stderr: "ignore" });
      return p.exited;
    };
    await run("--chief", "neon", "7", "kept");
    await run("--chief", "epoch-gone", "7", "replaced");
    await run("--chief", "owner", "--owed", "k1", "--doc", join(r, "doc.md"), "--kind", "chief-reply", "7", "owed");
    const lines = readFileSync(join(r, "sessions", "__chat__", "outbox.jsonl"), "utf8").trim().split("\n").map((l) => JSON.parse(l));
    expect(lines.map((l) => l.console)).toEqual(["neon", OLD, "owner"]);
  });
});

describe("a reply never reaches a chief of another project", () => {
  for (const form of ["T3 names another project", "the project check cannot run", "T3 no longer knows the thread"]) {
    test(`a reply to a live thread outside this project's list, ${form}`, async () => {
      const gone = form === "T3 no longer knows the thread";
      const dir = root(); const { env } = stubT3(dir, { unlisted: true, gone, theirs: form === "T3 names another project" ? "another" : undefined });
      if (form === "T3 names another project") {
        const db = new Database(join(dir, "t3.sqlite"));
        db.run("CREATE TABLE projection_projects (project_id TEXT, workspace_root TEXT, deleted_at TEXT)");
        db.run("INSERT INTO projection_projects VALUES ('ours', ?, NULL)", [dir]);
        db.close();
      }
      const saved = Object.keys(env).map((k) => [k, process.env[k]] as const);
      Object.assign(process.env, env);
      try {
        const r = root(); const { cli: known } = fakeT3([thread(NEW)]);
        const cli: T3Cli = async (args) => { if (gone && args[2] === OLD) throw new Error("t3 thread show exited 1: no longer available"); return known(args); };
        const tried: string[] = [];
        const out = await route(r, cli, async (to, text, key) => { tried.push(to); return spawnT3Send(to, text, key); }, plain("yes, delete it", OLD, true), { message_id: 41 });
        expect(tried).toEqual([OLD]);
        expect(existsSync(join(dir, "sent"))).toBe(false);
        expect(out.map((o) => o.text).join("\n")).toContain("nothing was sent");
      } finally { for (const [k, v] of saved) if (v === undefined) delete process.env[k]; else process.env[k] = v; }
    });
  }
});

describe("spawnT3Send against the real t3-send.sh", () => {
  const withStub = async (opts: Parameters<typeof stubT3>[1], work: (dir: string) => Promise<void>) => {
    const dir = root(); const { env } = stubT3(dir, opts);
    const saved = Object.keys(env).map((k) => [k, process.env[k]] as const);
    Object.assign(process.env, env);
    try { await work(dir); }
    finally { for (const [k, v] of saved) if (v === undefined) delete process.env[k]; else process.env[k] = v; }
  };

  test("delivers once", () => withStub({}, async (dir) => {
    expect(await spawnT3Send(OLD, "hello there")).toMatchObject({ ok: true, retired: false });
    expect(readFileSync(join(dir, "sent"), "utf8")).toBe("hello there");
  }));

  test("reads a settled target from the real script's exit 6", () => withStub({ settled: true }, async (dir) => {
    expect(await spawnT3Send(OLD, "hello")).toMatchObject({ ok: false, settled: true, down: false });
    expect(existsSync(join(dir, "sent"))).toBe(false);
  }));

  test("does not read the real script's exit 4 as settled", () => withStub({ unlisted: true }, async (dir) => {
    expect(await spawnT3Send(OLD, "hello")).toMatchObject({ ok: false, settled: false, down: false });
    expect(existsSync(join(dir, "sent"))).toBe(false);
  }));

  test("a T3 that does not answer counts as down", () => withStub({ dead: true }, async () => {
    expect(await spawnT3Send(OLD, "hello")).toMatchObject({ ok: false, settled: false, down: true });
  }));

  test("a watched file written after the given one stops the send", () => withStub({}, async (dir) => {
    const since = join(dir, "since"); const access = join(dir, "watched"); const past = new Date(Date.now() - 60_000);
    writeFileSync(since, "x"); utimesSync(since, past, past); writeFileSync(access, "y");
    expect(await spawnT3Send(OLD, "hello", undefined, undefined, { lockdown: join(dir, "lockdown"), lockdownSeen: join(dir, "seen"), access, since })).toMatchObject({ ok: false, halted: true });
    expect(existsSync(join(dir, "sent"))).toBe(false);
  }));

  test("a RETIRED reply stops the actual send", () => withStub({ said: "RETIRED: handed over" }, async (dir) => {
    expect(await spawnT3Send(OLD, "hello")).toMatchObject({ ok: false, settled: true });
    expect(existsSync(join(dir, "sent"))).toBe(false);
  }));
});

describe("a line that waits is not lost, doubled or let past a lockdown", () => {
  const heldAt = (r: string) => join(r, "consoles", "held");
  const texts = (r: string): string[] => existsSync(join(r, "sessions", "__chat__", "outbox.jsonl")) ? readFileSync(join(r, "sessions", "__chat__", "outbox.jsonl"), "utf8").trim().split("\n").map((l) => JSON.parse(l).text) : [];
  const now = () => Math.floor(Date.now() / 1000);
  const put = (r: string, held: object, name = "001.json") => { mkdirSync(heldAt(r), { recursive: true }); writeFileSync(join(heldAt(r), name), JSON.stringify(held)); };
  const line = (extra: object = {}, ts = now()) => ({ msg: { from: 7, chat_id: 7, ts, message_id: 41 }, key: "tg:7:41", body: "go ahead", project: join(import.meta.dir, "../.."), ...extra });
  const start = async (r: string, cli: T3Cli, send: T3Send, operator: () => Promise<number | null> = async () => 7) => {
    makeChiefTap({ root: r, authorize: () => true, answer: async () => {}, t3: cli, t3Send: send, operator });
    await chiefDeliveriesIdle();
  };
  const older = { createdAt: "2026-11-01T00:00:00Z" };

  test("a lockdown set and lifted before the send starts stops the line", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD)]); const { sent, send } = sender(); const said: string[] = [];
    await routeToConsole(r, { from: 7, chat_id: 7, message_id: 41 }, plain("go ahead", OLD, true), async (_c, text) => { said.push(text); }, send, { t3: cli });
    writeFileSync(join(r, "consoles", "lockdown-seen"), String(Date.now()));
    await chiefDeliveriesIdle();
    expect(sent).toEqual([]);
    expect(said).toEqual(["⚠️ lockdown was on — nothing was sent."]);
  });

  test("an ask opened after a line was written is not answered by it", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD)]); const { sent, send } = sender();
    await recordAsk(r, 7, "Needs you: sign the notes.");
    await routeToConsole(r, { from: 7, chat_id: 7, message_id: 41, ts: now() - 60 }, plain("yes", OLD, true), async () => {}, send, { t3: cli });
    await chiefDeliveriesIdle();
    expect(sent.map((s) => s.text.includes("answers="))).toEqual([false]);
  });

  test("a notice is stored before it is told, so a stop in between does not send the line again", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD)]); const stored: unknown[] = [];
    await routeToConsole(r, { from: 7, chat_id: 7, message_id: 41 }, plain("go ahead", OLD, true), async () => { for (const f of readdirSync(heldAt(r))) stored.push(JSON.parse(readFileSync(join(heldAt(r), f), "utf8")).say); }, async () => ({ ok: false, detail: "timed out" }), { t3: cli });
    await chiefDeliveriesIdle();
    expect(stored).toEqual([expect.stringContaining("did not take the message (timed out)")]);
  });

  test("a lockdown notice that could not be queued is told at the next start", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD)]); const { sent, send } = sender();
    await routeToConsole(r, { from: 7, chat_id: 7, message_id: 41 }, plain("go ahead", OLD, true), async () => { throw new Error("no room"); }, send, { t3: cli });
    writeFileSync(join(r, "lockdown"), "locked\n");
    await chiefDeliveriesIdle();
    rmSync(join(r, "lockdown"));
    await start(r, cli, send);
    expect(sent).toEqual([]);
    expect(texts(r)).toEqual([expect.stringMatching(/^⚠️ lockdown (is|was) on — nothing was sent\.$/)]);
    expect(readdirSync(heldAt(r))).toEqual([]);
  });

  test("an ask opened in the second a line was written is not answered by it", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD)]); const { sent, send } = sender();
    await recordAsk(r, 7, "Needs you: sign the notes.");
    const ts = Math.floor(Date.parse(JSON.parse(readFileSync(join(r, "consoles", "asks.ndjson"), "utf8").split("\n")[0]).at) / 1000);
    await routeToConsole(r, { from: 7, chat_id: 7, message_id: 41, ts }, plain("yes", OLD, true), async () => {}, send, { t3: cli });
    await chiefDeliveriesIdle();
    expect(sent.map((s) => s.text.includes("answers="))).toEqual([false]);
  });

  test("access taken away while the send waits drops the line and tells the operator", async () => {
    const list = accessList(["7"]);
    await withEnv({ TELEGRAM_ACCESS_PATH: list }, async () => {
      const r = root(); const { cli } = fakeT3([thread(OLD)]);
      const send: T3Send = async () => { writeFileSync(list, JSON.stringify({ allowFrom: ["8"] })); return { ok: false, detail: "halted", halted: true }; };
      await routeToConsole(r, { from: 7, chat_id: 7, message_id: 41 }, plain("go ahead", OLD, true), async () => {}, send, { t3: cli });
      await chiefDeliveriesIdle();
      expect(texts(r)).toEqual(["⚠️ a line was not sent: its sender is no longer allowed — nothing was sent."]);
      expect(readdirSync(heldAt(r))).toEqual([]);
    });
  });

  test("a plain line does not overtake a reply that waits for T3 while its chief settles", async () => {
    const r = root(); const { cli, threads } = fakeT3([thread(OLD), thread(NEW, older)]);
    await refreshLiveChief(r, cli);
    let up = false; const got: string[] = [];
    const send: T3Send = async (to, text) => {
      if (!up) return { ok: false, detail: "thread show failed", down: true };
      if (to === OLD) return { ok: false, detail: "settled", settled: true };
      got.push(text.split("] ")[1]);
      return { ok: true, detail: "" };
    };
    await routeToConsole(r, { from: 7, chat_id: 7, message_id: 41, reply_to_message_id: 9 }, plain("one", OLD, true), async () => {}, send, { t3: cli });
    await chiefDeliveriesIdle();
    threads[0].settled = true; up = true;
    await refreshLiveChief(r, cli);
    await routeToConsole(r, { from: 7, chat_id: 7, message_id: 42 }, plain("two"), async () => {}, send, { t3: cli });
    await chiefDeliveriesIdle();
    expect(got).toEqual([]);
    sendWaiting(r, Date.now() + 60_000);
    await chiefDeliveriesIdle();
    expect(got).toEqual(["one", "two"]);
  });

  test("a notice that could not be queued is told at the next start, and its line is not sent", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD)]); const { sent, send } = sender();
    await routeToConsole(r, { from: 7, chat_id: 7, message_id: 41 }, plain("go ahead", OLD, true), async () => { throw new Error("no room"); }, async () => ({ ok: false, detail: "timed out" }), { t3: cli });
    await chiefDeliveriesIdle();
    await start(r, cli, send);
    expect(sent).toEqual([]);
    expect(texts(r)).toEqual([expect.stringContaining("did not take the message (timed out)")]);
    expect(readdirSync(heldAt(r))).toEqual([]);
  });

  test("a copy queued while a restart still loads later lines is sent before them", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD, { said: ["RETIRED: handed over"] }), thread(NEW, older)]);
    const { sent, send } = sender(); const rest = gate(); let asked = 0;
    put(r, line({ ended: OLD, was: "Chief 1", copy: true, check: true, body: "first" }));
    mkdirSync(heldAt(r), { recursive: true });
    writeFileSync(join(heldAt(r), "002.json"), "not json");
    put(r, line({ thread: NEW, label: "Chief 2", body: "second", key: "tg:7:42" }), "003.json");
    makeChiefTap({ root: r, authorize: () => true, answer: async () => {}, t3: cli, t3Send: send, operator: async () => { if (++asked === 2) await rest.shut; return 7; } });
    await until(() => !JSON.parse(readFileSync(join(heldAt(r), "001.json"), "utf8")).check);
    rest.open();
    await chiefDeliveriesIdle();
    expect(sent.map((s) => s.text.split("] ")[1])).toEqual(["first", "second"]);
  });

  test("a line that cannot be stored before its send waits and goes out once", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD)]); const { sent, send } = sender(); const t3 = gate();
    await routeToConsole(r, { from: 7, chat_id: 7, message_id: 41 }, plain("go ahead"), async () => {}, send, { t3: async (args) => { await t3.shut; return cli(args); } });
    const file = join(heldAt(r), readdirSync(heldAt(r))[0]);
    rmSync(file);
    mkdirSync(file);
    t3.open();
    await chiefDeliveriesIdle();
    expect(sent).toEqual([]);
    rmSync(file, { recursive: true });
    sendWaiting(r, Date.now() + 60_000);
    await chiefDeliveriesIdle();
    expect(sent.length).toBe(1);
  });

  test("a line replayed while the t3 program is missing goes out once it is back", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD)]); const { sent, send } = sender(); let there: T3Cli | undefined;
    put(r, line({}, now() - 10));
    await withEnv({ T3_SEND_BIN: undefined }, async () => {
      makeChiefTap({ root: r, authorize: () => true, answer: async () => {}, get t3() { return there; }, t3Send: send, operator: async () => 7 });
      await chiefDeliveriesIdle();
      expect(sent).toEqual([]);
      there = cli;
      sendWaiting(r, Date.now() + 60_000);
      await chiefDeliveriesIdle();
    });
    expect(sent.map((s) => s.thread)).toEqual([OLD]);
  });

  test("a lockdown that came and went while the line stayed on disk still stops it at the next start", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD)]); const { sent, send } = sender();
    put(r, line({ thread: OLD, label: "Chief 1" }, now() - 100));
    writeFileSync(join(r, "lockdown"), "locked\n");
    await start(r, cli, send, async () => null);
    sendWaiting(r);
    await chiefDeliveriesIdle();
    rmSync(join(r, "lockdown"));
    const again = root();
    cpSync(join(r, "consoles"), join(again, "consoles"), { recursive: true });
    await start(again, cli, send);
    expect(sent).toEqual([]);
    expect(texts(again)).toEqual(["⚠️ lockdown was on — nothing was sent."]);
  });

  test("a line older than five minutes that waited through a whole lockdown is not sent after the lift", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD)]); const { sent, send } = sender();
    const t3 = gate(); const said: string[] = [];
    await routeToConsole(r, { from: 7, chat_id: 7, message_id: 41, ts: now() - 600 }, plain("go ahead"), async (_c, text) => { said.push(text); }, send, { t3: async (args) => { await t3.shut; return cli(args); } });
    writeFileSync(join(r, "lockdown"), "locked\n");
    sendWaiting(r);
    rmSync(join(r, "lockdown"));
    t3.open();
    await chiefDeliveriesIdle();
    expect(sent).toEqual([]);
    expect(said).toEqual(["⚠️ lockdown was on — nothing was sent."]);
  });

  test("a copy whose check a restart brought back is not sent after a lockdown that passed during an earlier check", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD, { said: ["RETIRED: handed over"] }), thread(NEXT, { said: ["RETIRED: handed over"] }), thread(NEW, older)]);
    const { sent, send } = sender(); const t3 = gate(); let hung = false;
    put(r, line({ ended: OLD, was: "Chief 1", copy: true, check: true }));
    put(r, line({ ended: NEXT, was: "Chief 3", copy: true, check: true, key: "tg:7:42" }), "002.json");
    makeChiefTap({ root: r, authorize: () => true, answer: async () => {}, t3: async (args) => { if (!hung) { hung = true; await t3.shut; } return cli(args); }, t3Send: send, operator: async () => 7 });
    await until(() => hung);
    writeFileSync(join(r, "lockdown"), "locked\n");
    sendWaiting(r);
    rmSync(join(r, "lockdown"));
    t3.open();
    await chiefDeliveriesIdle();
    expect(sent).toEqual([]);
  });

  test("a send is handed the access list to watch and the held file to measure from", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD)]); const guards: any[] = [];
    await routeToConsole(r, { from: 7, chat_id: 7, message_id: 41 }, plain("go ahead", OLD, true), async () => {}, async (_to, _text, _key, _ms, guard) => { guards.push(guard); return { ok: true, detail: "" }; }, { t3: cli });
    await chiefDeliveriesIdle();
    expect(guards).toHaveLength(1);
    expect(guards[0].access).toBe(process.env.TELEGRAM_ACCESS_PATH!);
    expect(guards[0].since).toStartWith(join(r, "consoles", "held"));
  });

  test("a send that is under way does not arrive when the access list is rewritten while T3 answers", async () => {
    const r = root(); const dir = root(); const { env } = stubT3(dir, { onShow: `touch -t 203701010000 "$TELEGRAM_ACCESS_PATH"` }); const { cli } = fakeT3([thread(OLD)]);
    await withEnv({ ...env, TELEGRAM_ACCESS_PATH: accessList(["7"]) }, async () => {
      await routeToConsole(r, { from: 7, chat_id: 7, message_id: 41 }, plain("go ahead", OLD, true), async () => {}, spawnT3Send, { t3: cli });
      await chiefDeliveriesIdle();
    });
    expect(existsSync(join(dir, "sent"))).toBe(false);
  });

  test("a send that is under way waits when the access list is removed while T3 answers, and arrives once it is back", async () => {
    const r = root(); const dir = root(); const { env } = stubT3(dir, { records: true, onShow: `[ -e '${join(dir, "removed")}' ] || { rm -f "$TELEGRAM_ACCESS_PATH"; : > '${join(dir, "removed")}'; }` }); const { cli } = fakeT3([thread(OLD)]);
    const list = accessList(["7"]);
    await withEnv({ ...env, TELEGRAM_ACCESS_PATH: list }, async () => {
      await routeToConsole(r, { from: 7, chat_id: 7, message_id: 41 }, plain("go ahead", OLD, true), async () => {}, spawnT3Send, { t3: cli });
      await chiefDeliveriesIdle();
      expect(existsSync(join(dir, "sent"))).toBe(false);
      expect(readdirSync(join(r, "consoles", "held")).filter((f) => f.endsWith(".json"))).toHaveLength(1);
      writeFileSync(list, JSON.stringify({ allowFrom: ["7"] }));
      const before = new Date(Date.now() - 2000);
      utimesSync(list, before, before);
      sendWaiting(r, Date.now() + 60_000);
      await chiefDeliveriesIdle();
    });
    expect(readFileSync(join(dir, "sent"), "utf8").split("go ahead")).toHaveLength(2);
    expect(readdirSync(join(r, "consoles", "held")).filter((f) => f.endsWith(".json"))).toEqual([]);
  });

  test("after a hand-over the old thread takes no plain line, although it stays pinned", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD, { pinned: true }), thread(NEW)]); const { sent, send } = sender();
    const p = Bun.spawn(["bun", join(import.meta.dir, "live-chief.ts"), "hand-over", NEW, OLD], { env: { ...process.env, BRIDGE_ROOT: r } });
    expect(await p.exited).toBe(0);
    await route(r, cli, send, plain("one"), { message_id: 40 });
    expect(sent.map((s) => s.thread)).toEqual([NEW]);
  });

  test("a line delivered again while it is still stored is queued once", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD)]); let tries = 0;
    const down: T3Send = async () => { tries += 1; return { ok: false, down: true, detail: "down" }; };
    await route(r, cli, down, plain("one"), { message_id: 40 });
    await route(r, cli, down, plain("one"), { message_id: 40 });
    expect(readdirSync(join(r, "consoles", "held")).filter((f) => f.endsWith(".json"))).toHaveLength(1);
    expect(tries).toBeGreaterThan(0);
  });

  test("a reply with the words alone asks for the chat when the only waiting line may not have arrived", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD)]);
    await route(r, cli, async () => ({ ok: false, detail: "WRITE_STATE: unknown" }), plain("one"), { message_id: 40 });
    const p = Bun.spawn(["bun", join(import.meta.dir, "chief-route.ts"), "reply", "all merged"], { env: { ...process.env, BRIDGE_ROOT: r, T3CODE_THREAD_ID: OLD }, stdout: "pipe", stderr: "pipe" });
    expect(await p.exited).toBe(1);
    expect(await new Response(p.stderr).text()).toContain("may not have arrived");
  });

  test("a line left on disk under an unreadable access list is sent once the list is back", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD)]); const { sent, send } = sender(); let chat: number | null = null;
    mkdirSync(join(r, "consoles", "held"), { recursive: true });
    writeFileSync(join(r, "consoles", "held", "000000000000001-000001-aaaaaaaa.json"), JSON.stringify({ msg: { from: 7, chat_id: 7, message_id: 41, ts: Math.floor(Date.now() / 1000) }, key: "tg:7:41", body: "kept", project: projectPath() }));
    makeChiefTap({ root: r, authorize: () => true, answer: async () => {}, t3: cli, t3Send: send, operator: async () => chat });
    await chiefDeliveriesIdle();
    expect(sent).toEqual([]);
    chat = 7;
    sendWaiting(r);
    await chiefDeliveriesIdle();
    expect(sent.map((s) => s.thread)).toEqual([OLD]);
  });

  for (const [how, mark] of [["is set", "lockdown"], ["is set and lifted", "consoles/lockdown-seen"]]) {
    test(`a send that is under way does not arrive when a lockdown ${how} while T3 answers`, async () => {
      const r = root(); const dir = root(); const { env } = stubT3(dir, { onShow: `echo ${Date.now() + 60_000} > '${join(r, mark)}'` }); const { cli } = fakeT3([thread(OLD)]);
      const said: string[] = [];
      await withEnv(env, async () => {
        await routeToConsole(r, { from: 7, chat_id: 7, message_id: 41 }, plain("go ahead", OLD, true), async (_c, text) => { said.push(text); }, spawnT3Send, { t3: cli });
        await chiefDeliveriesIdle();
      });
      expect(existsSync(join(dir, "sent"))).toBe(false);
      expect(said).toHaveLength(1);
      expect(said[0]).toMatch(/^⚠️ lockdown (is|was) on — nothing was sent\.$/);
    });
  }

  for (const others of [[], [thread(NEW)]]) {
    test(`a line that may have arrived keeps saying so when its chief is settled after a restart, with ${others.length} successor`, async () => {
      const r = root(); const { cli } = fakeT3([thread(OLD, { settled: true }), ...others]); const tried: string[] = [];
      put(r, line({ thread: OLD, label: "Chief 1", tried: true }));
      await start(r, cli, async (to) => { tried.push(to); return to === OLD ? { ok: false, detail: "settled", settled: true } : { ok: true, detail: "" }; });
      expect(tried).toEqual([OLD]);
      expect(texts(r)).toEqual(['⚠️ T3 chief "Chief 1" is settled now and your line may have arrived before the restart — it is not sent again.']);
    });
  }

  const stoppedAfterSend = async (r: string, env: Record<string, string>) => {
    const script = join(r, "child.ts");
    writeFileSync(script, `import { rmSync } from "node:fs";
      const { routeToConsole, chiefDeliveriesIdle, spawnT3Send } = await import(${JSON.stringify(join(import.meta.dir, "chief-route.ts"))});
      await routeToConsole(${JSON.stringify(r)}, { from: 7, chat_id: 7, message_id: 41 }, { kind: "console", name: "${OLD}", text: "only once", thread: true }, async () => {},
        async (...a) => { const out = await spawnT3Send(...a); rmSync(process.env.T3_SEND_LEDGER, { force: true }); process.exit(out.ok ? 143 : 1); }, { t3: async () => "[]" });
      await chiefDeliveriesIdle();`);
    expect(await Bun.spawn(["bun", script], { env: { ...process.env, ...env }, stdout: "inherit", stderr: "inherit" }).exited).toBe(143);
  };

  test("a bridge stopped after T3 took the line and before the send was recorded does not send it twice", async () => {
    const r = root(); const dir = root(); const { env, arrived } = stubT3(dir, { records: true });
    await stoppedAfterSend(r, env);
    await withEnv(env, () => start(r, fakeT3([thread(OLD)]).cli, spawnT3Send));
    expect(arrived()).toBe("[telegram from=7 chat=7 msg=41] only once");
    expect(texts(r)).toEqual([expect.stringMatching(/^→ T3 chief [^(]+$/)]);
    expect(readdirSync(heldAt(r))).toEqual([]);
  });

  test("a line that may have arrived is not sent again when the thread cannot be read back", async () => {
    const r = root(); const dir = root(); const { env, arrived } = stubT3(dir, { records: true });
    await stoppedAfterSend(r, env);
    const db = new Database(join(dir, "t3.sqlite")); db.run("DROP TABLE orchestration_v2_projection_messages"); db.close();
    await withEnv(env, () => start(r, fakeT3([thread(OLD)]).cli, spawnT3Send));
    expect(arrived()).toBe("[telegram from=7 chat=7 msg=41] only once");
    expect(texts(r)).toEqual(['⚠️ T3 chief "11111111" may have taken your line before the restart — it is not sent again.']);
    expect(readdirSync(heldAt(r))).toEqual([]);
  });

  test("a copy whose successor has itself just retired is reported and not copied further", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD, { said: ["RETIRED: handed over"] }), thread(NEW), thread(NEXT, older)]);
    const tried: string[] = [];
    const out = await route(r, cli, async (to) => { tried.push(to); return { ok: true, detail: "", retired: true }; }, plain("go ahead", OLD, true), { message_id: 41 });
    expect(tried).toEqual([OLD, NEW]);
    expect(out.at(-1)!.text).toBe('⚠️ T3 chief "Chief 2" has retired as well — your line was not copied further. If no answer comes, send it again.');
  });

  for (const how of ["retired", "settled"]) {
    test(`a plain line does not overtake an earlier reply to a ${how} chief`, async () => {
      const r = root(); const { cli } = fakeT3([thread(OLD, { settled: how === "settled", said: [how === "retired" ? "RETIRED: handed over" : "ok"] }), thread(NEW)]);
      const t3 = gate(); const got: string[] = [];
      const send: T3Send = async (to, text) => {
        if (to === OLD) { await t3.shut; if (how === "settled") return { ok: false, detail: "settled", settled: true }; }
        got.push(`${to === NEW ? "new" : "old"} ${text.split("] ")[1]}`);
        return { ok: true, detail: "", retired: to === OLD };
      };
      await routeToConsole(r, { from: 7, chat_id: 7, message_id: 41, reply_to_message_id: 9 }, plain("one", OLD, true), async () => {}, send, { t3: cli });
      await routeToConsole(r, { from: 7, chat_id: 7, message_id: 42 }, plain("two"), async () => {}, send, { t3: cli });
      await until(() => got.length > 0);
      t3.open();
      await chiefDeliveriesIdle();
      expect(got.filter((g) => g.startsWith("new"))).toEqual(["new one", "new two"]);
    });
  }

  test("with no t3 program a second line to a busy thread does not hold up the caller", async () => {
    const r = root(); const t3 = gate(); const got: string[] = [];
    const send: T3Send = async (_to, text) => { await t3.shut; got.push(text.split("] ")[1]); return { ok: true, detail: "" }; };
    await withEnv({ T3_SEND_BIN: undefined }, async () => {
      const say = (text: string, id: number) => routeToConsole(r, { from: 7, chat_id: 7, message_id: id }, plain(text, OLD, true), async () => {}, send);
      const first = say("one", 41);
      await until(() => existsSync(heldAt(r)) && readdirSync(heldAt(r)).length > 0);
      await say("two", 42);
      expect(got).toEqual([]);
      t3.open();
      await first;
      await chiefDeliveriesIdle();
    });
    expect(got).toEqual(["one", "two"]);
  });
});

describe.if(process.platform !== "win32")("an alert from a script", () => {
  const row = (threadId: string, settled = false) => ({ ...thread(threadId, { settled }), status: "idle", latestRunId: "run:1", projectId: "e2e-project" });
  async function alert(threads: object[], o: { checkout?: string; retired?: string[]; seconds?: number; sendDelayMs?: number; listDelayMs?: number } = {}) {
    const dir = root();
    const env = scratchEnv(dir, "1:e2e-fake-token");
    const checkout = o.checkout ?? env.T3_SEND_PROJECT!;
    const file = liveChiefPath(join(dir, "bridge"));
    const pointer = JSON.stringify({ checkout, project: checkout.split("/").at(-1)!.toLowerCase(), thread: OLD, name: "old", since: "2026-12-01T00:00:00Z" });
    writeFileSync(join(dir, "threads.json"), JSON.stringify({ threads, sendDelayMs: o.sendDelayMs, listDelayMs: o.listDelayMs }));
    writeFileSync(file, pointer);
    if (o.retired) writeFileSync(join(dir, "bridge", "consoles", "retired-chiefs.json"), JSON.stringify(o.retired));
    const p = Bun.spawn([process.execPath, "--no-env-file", join(import.meta.dir, "live-chief.ts"), "alert", String(o.seconds ?? 30), "k"], { cwd: dir, env, stdin: Buffer.from("an alert"), stdout: "ignore", stderr: "ignore" });
    const rc = await p.exited;
    if (o.listDelayMs) await Bun.sleep(o.listDelayMs);
    const log = join(dir, "calls.jsonl");
    const calls = existsSync(log) ? readFileSync(log, "utf8").trim().split("\n").map((l) => JSON.parse(l)) : [];
    return { rc, calls, sent: calls.filter((c) => c.verb === "send").map((c) => c.id), kept: existsSync(file) && readFileSync(file, "utf8") === pointer, left: readdirSync(join(dir, "tmp")) };
  }

  const cases: [string, Parameters<typeof alert>, object][] = [
    ["after a hand-over it reaches the new chief", [[row(OLD), row(NEW)], { retired: [OLD] }], { rc: 0, sent: [NEW] }],
    ["a settled chief is passed over for the one that runs", [[row(OLD, true), row(NEW)]], { rc: 0, sent: [NEW] }],
    ["with no other chief nothing is sent and the caller takes its old path", [[row(OLD, true)]], { rc: 3, sent: [] }],
    ["the pointer of another checkout is neither used nor replaced", [[row(OLD), row(NEW)], { checkout: "/x/other" }], { rc: 3, calls: [], kept: true }],
    ["when T3 names the new chief too late, the delivery is unknown and no T3 program is left running", [[row(OLD), row(NEW)], { retired: [OLD], seconds: 11, listDelayMs: 6_000 }], { rc: 1, calls: [] }],
    ["when no time is left to ask T3 for the new chief, the delivery is unknown", [[row(OLD), row(NEW)], { retired: [OLD], seconds: 7 }], { rc: 1, calls: [] }],
    ["a slow send ends by itself before the kill, so it is checked and cleaned up", [[row(OLD)], { seconds: 14, sendDelayMs: 30_000 }], { rc: 1, left: [] }],
  ];
  for (const [name, args, expected] of cases) {
    describe(name, () => {
      let seen: Awaited<ReturnType<typeof alert>>;
      beforeAll(async () => { seen = await alert(...args); }, 40_000);
      test("ends as expected", () => { expect(seen).toMatchObject(expected); });
    });
  }
});
