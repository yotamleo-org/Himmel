import { afterAll, describe, expect, spyOn, test } from "bun:test";
import { Database } from "bun:sqlite";
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync, symlinkSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { chiefDeliveriesIdle, ackLastLine, makeChiefTap, rememberSent, consoleReplyTarget, registerT3Chief, routeToConsole, spawnT3Send, type ConsoleRoute, type T3Send } from "./chief-route";
import { liveChiefPath, readLiveChief, refreshLiveChief, T3_THREAD_ID, type T3Cli } from "./live-chief";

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
    const { sent, send } = sender();
    await route(r, cli, send, plain("hi"));
    expect(sent.map((s) => s.thread)).toEqual([OLD]);
    expect(calls).toEqual([]);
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
    expect(out).toEqual([{ text: "→ T3 chief Chief 2", name: NEW }]);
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
    const r = root(); const { cli } = fakeT3([thread(OLD, { pinned: true }), thread(NEW)]);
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
    const { send } = sender({ [OLD]: { ok: false, detail: "settled", settled: true } });
    const out = await route(r, cli, send, plain("hi"));
    expect(out.map((o) => o.text)).toEqual(["⚠️ no live chief — nothing was sent."]);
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
    await route(r, cli, sender({ [OLD]: { ok: false, detail: "boom" } }).send, plain("two"), { message_id: 41 });
    await ackLastLine(r, OLD);
    expect(readFileSync(outbox(r), "utf8")).toBe('{"reaction":"👍","message_id":40}\n'.repeat(2));
  });

  test("queues one reaction line for the last line the thread received, and no text", async () => {
    const r = root(); const { cli } = fakeT3([thread(OLD)]); const { send } = sender();
    await route(r, cli, send, plain("one"), { message_id: 40 });
    await route(r, cli, send, plain("two"), { message_id: 41 });
    await ackLastLine(r, OLD);
    expect(readFileSync(outbox(r), "utf8")).toBe('{"reaction":"👍","message_id":41}\n');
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
    expect(lines[1]).toMatchObject({ text: "done", console: OLD });
  });
});

function stubT3(dir: string) {
  const db = new Database(join(dir, "t3.sqlite"));
  db.run("CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT, provider_instance_id TEXT, payload_json TEXT)");
  db.run("INSERT INTO orchestration_v2_projection_threads VALUES (?, 'claudeAgent_claude_chief', '{}')", [OLD]);
  db.close();
  mkdirSync(join(dir, "userdata"));
  writeFileSync(join(dir, "userdata", "settings.json"), JSON.stringify({ providerInstances: { claudeAgent_claude_chief: { driver: "claudeAgent", enabled: true } } }));
  const row = JSON.stringify({ threadId: OLD, title: "c", status: "idle", settled: false, latestRunId: "r1" });
  const stub = [
    "#!/usr/bin/env bash",
    'case "$2" in',
    `list) echo '[${row}]' ;;`,
    `show) echo '{"thread":${row},"messages":[]}' ;;`,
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
    expect(sent).toEqual([{ thread: OLD, text: "[telegram from=7 chat=7] status please" }]);
    expect(leftovers(r)).toEqual([]);
    expect(said(r)).toEqual([{ text: "→ T3 chief Chief 1", console: OLD, reply_to_message_id: 41 }]);
  });

  test("an exit after the send and before the removal: the replay is dropped by t3-send's ledger", async () => {
    const r = root(); const { env, arrived } = stubT3(r);
    expect(await child(r, `await line("only once", 41, async (to, text, key) => { const out = await spawnT3Send(to, text, key); process.exit(out.ok ? 143 : 1); }); await chiefDeliveriesIdle();`, env)).toBe(143);
    expect(arrived()).toBe("[telegram from=7 chat=7] only once");
    expect(leftovers(r).length).toBe(1);
    const saved = Object.keys(env).map((k) => [k, process.env[k]] as const);
    Object.assign(process.env, env);
    try { await restart(r, spawnT3Send); }
    finally { for (const [k, v] of saved) if (v === undefined) delete process.env[k]; else process.env[k] = v; }
    expect(arrived()).toBe("[telegram from=7 chat=7] only once");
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

describe("spawnT3Send against the real t3-send.sh", () => {
  test("delivers once, with or without t3-send's --refuse-settled flag", async () => {
    const dir = root(); const { env } = stubT3(dir);
    const saved = Object.keys(env).map((k) => [k, process.env[k]] as const);
    Object.assign(process.env, env);
    try {
      expect(await spawnT3Send(OLD, "hello there")).toMatchObject({ ok: true });
      expect(readFileSync(join(dir, "sent"), "utf8")).toBe("hello there");
    } finally { for (const [k, v] of saved) if (v === undefined) delete process.env[k]; else process.env[k] = v; }
  });
});
