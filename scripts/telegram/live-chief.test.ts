import { afterAll, describe, expect, spyOn, test } from "bun:test";
import { Database } from "bun:sqlite";
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync, symlinkSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { chiefDeliveriesIdle, recordAsk, ackLastLine, makeChiefTap, rememberSent, consoleReplyTarget, registerT3Chief, routeToConsole, spawnT3Send, type ConsoleRoute, type T3Send } from "./chief-route";
import { liveChiefPath, readLiveChief, refreshLiveChief, repliesUnread, T3_THREAD_ID, type T3Cli } from "./live-chief";

const OLD = "11111111-1111-4111-8111-111111111111";
const NEW = "22222222-2222-4222-8222-222222222222";
const NEXT = "33333333-3333-4333-8333-333333333333";

const dirs: string[] = [];
const root = () => { const d = mkdtempSync(join(tmpdir(), "live-chief-")); dirs.push(d); return d; };
afterAll(() => { for (const d of dirs) rmSync(d, { recursive: true, force: true }); });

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

async function route(r: string, cli: T3Cli, send: T3Send, what: ConsoleRoute, msg: { message_id?: number; reply_to_message_id?: number; reply_to_text?: string } = {}) {
  const out: { text: string; name?: string }[] = [];
  await routeToConsole(r, { from: 7, chat_id: 7, ...msg }, what, async (_c, text, name) => { out.push({ text, name }); }, send, { t3: cli });
  await chiefDeliveriesIdle();
  return out;
}
const plain = (text: string, name = "", isThread = false): ConsoleRoute => ({ kind: "console", name, text, thread: isThread });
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
    expect(Object.keys(JSON.parse(readFileSync(liveChiefPath(r), "utf8"))).sort()).toEqual(["name", "project", "since", "thread"]);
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

  test("a send that reports retired is remembered, and a later line to that thread is copied without a warning", async () => {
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
    expect(sent).toEqual([OLD, NEW, NEW, OLD, NEW]);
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
      process.env.T3_SEND_PROJECT = "/x/Himmel";
      try {
        const out = await route(r, cli, send, what);
        expect(sent.map((s) => s.thread)).toEqual([OLD]);
        expect(sent[0].text).toContain("hi");
        expect(sent[0].text).not.toContain("chief:himmel");
        expect(out).toEqual([{ text: "→ T3 chief Chief 1", name: OLD }]);
      } finally { delete process.env.T3_SEND_PROJECT; }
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

  test("with no chief, or with T3 not answering, one plain line and nothing is sent", async () => {
    const none = await route(root(), fakeT3([]).cli, sender().send, plain("hi"));
    expect(none.map((o) => o.text)).toEqual(["⚠️ no live chief — nothing was sent."]);
    const { sent, send } = sender();
    const down = await route(root(), async () => { throw new Error("down"); }, send, plain("hi"));
    expect(down.map((o) => o.text)).toEqual(["⚠️ T3 did not say who the live chief is — nothing was sent."]);
    expect(sent).toEqual([]);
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
    expect(out).toEqual([{ text: "→ T3 chief Chief 2 (Chief 1 handed over)", name: NEW }]);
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
    expect(warning).toBe('⚠️ T3 chief "Chief 2" did not take the message (boom) — only the retired chief has it.');
  });

  test("the check behind a send does not hold up the next line", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD)]); const { sent, send } = sender();
    await refreshLiveChief(r, cli);
    let release!: () => void;
    const gate = new Promise<void>((done) => { release = done; });
    const silent: T3Cli = async (args) => { await gate; return cli(args); };
    for (const text of ["first", "second"]) await routeToConsole(r, { from: 7, chat_id: 7 }, plain(text), async () => {}, send, { t3: silent });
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
    expect(out.map((o) => o.text)).toEqual(["→ T3 chief Chief 2"]);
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
    const waiting = readdirSync(join(r, "consoles", "held"));
    release();
    await chiefDeliveriesIdle();
    expect(waiting.length).toBe(1);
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

  test("/chiefs and the button say that T3 did not answer", async () => {
    const down: T3Cli = async () => { throw new Error("down"); };
    const r = root();
    const out = await route(r, down, sender().send, { kind: "consoles" });
    expect(out.map((o) => o.text)).toEqual(["⚠️ T3 did not say who the live chief is."]);
    const answers: string[] = [];
    const tap = makeChiefTap({ root: r, t3: down, authorize: () => true, prompt: async () => null, picker: async () => true, answer: async (_i, text) => { answers.push(text); } });
    tap({ callback_id: "a", from: 7, chat_id: 7, data: "chief:send" });
    await tap.idle();
    expect(answers).toEqual(["T3 did not answer."]);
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
    await refreshLiveChief(r, cli);
    process.env.T3_SEND_PROJECT = "/x/elsewhere";
    try { expect(await readLiveChief(r)).toBeNull(); } finally { delete process.env.T3_SEND_PROJECT; }
  });

  test("a settled target with no successor says so and keeps the ask open", async () => {
    const r = root(); const { cli, threads } = fakeT3([thread(OLD)]);
    await refreshLiveChief(r, cli);
    threads[0].settled = true;
    await recordAsk(r, 7, "Needs you: sign the notes.");
    const { sent, send } = sender({ [OLD]: { ok: false, detail: "settled", settled: true } });
    const out = await route(r, cli, send, plain("hi"));
    expect(out.map((o) => o.text)).toEqual(["⚠️ no live chief — nothing was sent."]);
    expect(sent[0].text).toContain("answers=1");
    expect(readFileSync(join(r, "consoles", "asks.ndjson"), "utf8")).not.toContain('"answered"');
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
    await route(r, cli, gone.send, plain("yes", bound!, true), { reply_to_message_id: 500, reply_to_text: "a question from the second thread" });
    expect(gone.sent.map((s) => s.thread)).toEqual([NEW, OLD]);
    expect(gone.sent[1].text).toContain('quote="a question from the second thread"');
  });

  test("the Send to chief and Choose chief buttons reach it", async () => {
    const r = root(); const { cli } = fakeT3([thread(`mcp:${OLD}`, { title: "Mcp chief" })]);
    const prompts: string[] = []; const pickers: any[] = []; const answers: string[] = [];
    const tap = makeChiefTap({
      root: r, t3: cli, authorize: () => true,
      prompt: async (_c, text) => { prompts.push(text); return 900; },
      picker: async (_c, _t, markup) => { pickers.push(markup); return true; },
      answer: async (_i, text) => { answers.push(text); },
    });
    tap({ callback_id: "a", from: 7, chat_id: 7, data: "chief:pick" });
    await tap.idle();
    expect(pickers[0].inline_keyboard).toEqual([[{ text: "Mcp chief", callback_data: "chief:send" }]]);
    tap({ callback_id: "b", from: 7, chat_id: 7, data: "chief:send" });
    await tap.idle();
    expect(prompts).toEqual(["Message for chief Mcp chief:"]);
    expect(await consoleReplyTarget(r, 7, 900)).toBe(`mcp:${OLD}`);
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

  test("the CLI verb reads the thread from T3CODE_THREAD_ID, and a reply from a thread is bound to it", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD)]); const { send } = sender();
    await route(r, cli, send, plain("hi"), { message_id: 7 });
    const run = async (env: Record<string, string>, ...args: string[]) => {
      const p = Bun.spawn(["bun", join(import.meta.dir, "chief-route.ts"), ...args], { env: { ...process.env, BRIDGE_ROOT: r, ...env }, stdout: "pipe", stderr: "pipe" });
      return { code: await p.exited, out: await new Response(p.stdout).text(), err: await new Response(p.stderr).text() };
    };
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

function stubT3(dir: string, opts: { settled?: boolean; unlisted?: boolean; gone?: boolean; theirs?: string; said?: string } = {}) {
  const db = new Database(join(dir, "t3.sqlite"));
  db.run("CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT, provider_instance_id TEXT, payload_json TEXT)");
  db.run("INSERT INTO orchestration_v2_projection_threads VALUES (?, 'claudeAgent_claude_chief', '{}')", [OLD]);
  db.close();
  mkdirSync(join(dir, "userdata"));
  writeFileSync(join(dir, "userdata", "settings.json"), JSON.stringify({ providerInstances: { claudeAgent_claude_chief: { driver: "claudeAgent", enabled: true } } }));
  const row = JSON.stringify({ threadId: OLD, title: "c", status: "idle", projectId: opts.theirs, settled: opts.settled === true, latestRunId: "r@" });
  const messages = JSON.stringify(opts.said ? [{ role: "assistant", text: opts.said }] : []);
  const stub = [
    "#!/usr/bin/env bash",
    `n=$(cat '${join(dir, "sent")}' 2>/dev/null | wc -c | tr -d ' ')`,
    'case "$2" in',
    `list) echo '[${opts.unlisted ? "" : row}]' | sed "s/r@/r$n/" ;;`,
    opts.gone ? "show) echo 'that thread is no longer available' >&2; exit 1 ;;" : `show) echo '{"thread":${row},"messages":${messages}}' | sed "s/r@/r$n/" ;;`,
    `send) cat >> '${join(dir, "sent")}' ;;`,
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
    makeChiefTap({ root: r, authorize: () => true, prompt: async () => null, picker: async () => true, answer: async () => {}, t3: cli, t3Send: send, operator: async () => 7 });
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
    expect(said(r)).toEqual([{ text: "→ T3 chief Chief 1", console: OLD, reply_to_message_id: 41 }]);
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
      expect(said(r).map((l) => l.text).filter((t) => t.startsWith("⚠️"))).toEqual(["⚠️ stale — it may have arrived, check the thread before you send it again."]);
      expect(leftovers(r)).toEqual([]);
    }
  });

  test("a line that was already being sent is never reported as not sent", async () => {
    for (const [locked, told] of [
      [false, "may have arrived, check the thread"],
      [true, "⚠️ lockdown is on — not sent again, but it may have arrived, check the thread."],
    ] as const) {
      const r = root();
      mkdirSync(held(r), { recursive: true });
      writeFileSync(join(held(r), "001.json"), JSON.stringify({ msg: { from: 7, chat_id: 7, ts: Math.floor(Date.now() / 1000), message_id: 41 }, key: "tg:7:41", body: "go ahead", thread: OLD, label: "Chief 1", tried: true }));
      if (locked) writeFileSync(join(r, "lockdown"), "locked\n");
      await restart(r, async () => ({ ok: false, detail: "thread show failed" }));
      const text = said(r).map((l) => l.text).join("\n");
      expect(text).toContain(told);
      expect(text).not.toContain("nothing was sent");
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
    makeChiefTap({ root: r, authorize: () => false, prompt: async () => null, picker: async () => true, answer: async () => {}, t3: cli, t3Send: send, operator: async () => null });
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
    expect(await spawnT3Send(OLD, "hello")).toMatchObject({ ok: false, settled: true });
    expect(existsSync(join(dir, "sent"))).toBe(false);
  }));

  test("does not read the real script's exit 4 as settled", () => withStub({ unlisted: true }, async (dir) => {
    expect(await spawnT3Send(OLD, "hello")).toMatchObject({ ok: false, settled: false });
    expect(existsSync(join(dir, "sent"))).toBe(false);
  }));

  test("reads the real script's RETIRED warning", () => withStub({ said: "RETIRED: handed over" }, async () => {
    expect(await spawnT3Send(OLD, "hello")).toMatchObject({ ok: true, retired: true });
  }));
});
