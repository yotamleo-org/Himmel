import { afterAll, beforeAll, expect, test } from "bun:test";
import { appendFileSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { archiveOldContext, capNote, contextBlock, loadProfiles, NOTE_MAX_BYTES, profileFor, recordTurns, type Turn } from "./profiles";
import { buildPrompt, type BusPaths } from "./run";
import { ensureSession, writeMeta, sessionDir, appendLine } from "./bus";
import { handleInbound, makeRunFn, routeInbound, replyViaOutbox, flushOutboxes, type ChatRoutes } from "./poller";
import { dispatchChiefInbox, dispatchClip, type ClipRun, type ReplyChatDeps } from "./reply-chat";
import type { ConsoleRouteGate } from "./chief-route";
import type { Access } from "./gate";
import type { Routes } from "./routes";

const OP = 7;
const DESK = -5318357352;
const DIRECT = -5551227424;
const CLIPS = -1009990001;
const SALUS = -5207743432;
const CHIEF = "HIMMEL-nextleg-2026-11-28C-chief";
const ACCESS: Access = { allowFrom: [String(OP)], groups: { [String(DESK)]: { allowFrom: [String(OP)] }, [String(DIRECT)]: { allowFrom: [String(OP)] }, [String(CLIPS)]: { allowFrom: [String(OP)] }, [String(SALUS)]: {} } };
const ROUTES: Routes = {
  chats: {
    "front-desk": { value: String(DESK), profile: "front-desk", from: "config.json" },
    "direct-chief": { value: String(DIRECT), profile: "chief-inbox", from: "config.json" },
    clippings: { value: String(CLIPS), profile: "clip", from: "config.json" },
  },
  defaultChief: CHIEF, problem: null,
};
const profiles = loadProfiles();

let conf = "";
const saved: Record<string, string | undefined> = {};
beforeAll(() => {
  conf = mkdtempSync(join(tmpdir(), "profiles-conf-"));
  writeFileSync(join(conf, "config.json"), JSON.stringify({ telegram: { default_chief: CHIEF, chats: { "front-desk": { id: DESK, profile: "front-desk" } } } }));
  writeFileSync(join(conf, "access.json"), JSON.stringify(ACCESS));
  for (const [k, v] of Object.entries({ HIMMEL_CONFIG_DIR: conf, TELEGRAM_ACCESS_PATH: join(conf, "access.json") })) { saved[k] = process.env[k]; process.env[k] = v; }
});
afterAll(() => { for (const [k, v] of Object.entries(saved)) { if (v === undefined) Reflect.deleteProperty(process.env, k); else process.env[k] = v; } });

function bridge(): string {
  const r = mkdtempSync(join(tmpdir(), "profiles-"));
  mkdirSync(join(r, "consoles"), { recursive: true });
  const f = join(r, "consoles", `${CHIEF}.md`);
  writeFileSync(f, "");
  writeFileSync(f + ".wait", `hb=${Math.floor(Date.now() / 1000)} pid=123 key=- tick=- state=waiting\n`);
  writeFileSync(f + ".meta.json", JSON.stringify({ bucket: "himmel", project: "/repos/himmel" }));
  return r;
}
const inbox = (r: string) => readFileSync(join(r, "consoles", `${CHIEF}.md`), "utf8");

test("profiles ship narrowing only: general has web, front-desk has none, chief-inbox and clip run no model", () => {
  expect(profiles.get("general")!.tools).toEqual(["Bash", "WebFetch", "WebSearch"]);
  const desk = profiles.get("front-desk")!;
  for (const t of ["Bash", "WebFetch", "WebSearch"]) expect(desk.tools).not.toContain(t);
  expect(desk.autoBash).toBe(false);
  expect(profiles.get("chief-inbox")!.handler).toBe("chief-inbox");
  expect(profiles.get("clip")!.handler).toBe("clip");
  const bad = join(mkdtempSync(join(tmpdir(), "profiles-bad-")), "p.json");
  const raw = JSON.parse(readFileSync(join(import.meta.dir, "profiles.json"), "utf8"));
  for (const wide of ["Edit", "Write", "mcp__obsidian", "Bash(rm -rf /)"]) {
    writeFileSync(bad, JSON.stringify({ ...raw, "front-desk": { ...raw["front-desk"], tools: [wide] } }));
    expect(() => loadProfiles(bad), wide).toThrow("not a tool an unprofiled run has");
  }
});

test("the DM runs general, a configured chat its profile, Salus none, and an unknown name refuses", () => {
  expect(profileFor(OP, ACCESS, ROUTES, profiles)?.name).toBe("general");
  expect(profileFor(DESK, ACCESS, ROUTES, profiles)?.name).toBe("front-desk");
  expect(profileFor(SALUS, ACCESS, ROUTES, profiles)).toBeNull();
  const odd: Routes = { ...ROUTES, chats: { "front-desk": { value: String(DESK), profile: "wide-open", from: "config.json" } } };
  expect(profileFor(DESK, ACCESS, odd, profiles)?.handler).toBe("refuse");
});

test("10 000 turns: the prompt a profiled run gets stays flat", async () => {
  const r = bridge();
  const sd = join(r, "s");
  mkdirSync(sd, { recursive: true });
  const p = profiles.get("front-desk")!;
  const paths: BusPaths = { inbox: join(sd, "inbox.pending.jsonl"), outbox: join(sd, "outbox.jsonl"), context: join(sd, "context.md"), cwd: r };
  const promptAfter = async () => {
    const block = await contextBlock(sd, p);
    return buildPrompt("group_-1", paths, null, false, -1, { profile: p.name, rules: p.rules, ...block }).length;
  };
  const turn = (i: number): Turn => ({ who: i % 2 ? "out" : "in", text: `turn ${String(i).padStart(6, "0")} ${"word ".repeat(80)}` });
  let fed = 0;
  const feed = async (n: number) => {
    for (let b = 0; b < n; b += 100) {
      await recordTurns(sd, Array.from({ length: 100 }, (_, k) => turn(fed + k)), p.turns);
      for (let k = 0; k < 100; k++) appendFileSync(join(sd, "context.md"), `note line ${String(fed + k).padStart(6, "0")} ${"x".repeat(200)}\n`);
      await capNote(sd);
      fed += 100;
    }
  };
  await feed(100);
  const early = await promptAfter();
  await feed(9900);
  expect(fed).toBe(10_000);
  const late = await promptAfter();
  expect(Math.abs(late - early)).toBeLessThan(64);
  expect(Buffer.byteLength(readFileSync(join(sd, "context.md")), "utf8")).toBeLessThanOrEqual(NOTE_MAX_BYTES);
  expect(readFileSync(join(sd, "turns.jsonl"), "utf8").trim().split("\n")).toHaveLength(p.turns);
});

test("first use archives an oversized context.md whole to memory-archive/ and keeps its newest 8 KB", async () => {
  const r = bridge();
  const sd = join(r, "sessions", "group_-1");
  mkdirSync(sd, { recursive: true });
  const big = Array.from({ length: 4000 }, (_, i) => `line ${i} ${"y".repeat(90)}`).join("\n") + "\n";
  writeFileSync(join(sd, "context.md"), big);
  const archived = await archiveOldContext(r, sd, "group_-1");
  expect(archived).not.toBeNull();
  expect(readFileSync(archived!, "utf8")).toBe(big);
  const note = readFileSync(join(sd, "context.md"), "utf8");
  expect(Buffer.byteLength(note, "utf8")).toBeLessThanOrEqual(NOTE_MAX_BYTES);
  expect(note).toContain("line 3999");
  expect(await archiveOldContext(r, sd, "group_-1")).toBeNull();
  expect(readdirSync(join(r, "memory-archive"))).toHaveLength(1);
});

const gate = (r: string): ConsoleRouteGate => ({ authorize: (from) => from === OP, reply: (chat, text, name, replyTo) => replyViaOutbox(r, chat, text, name, replyTo) });
const deps = (r: string): ReplyChatDeps => ({ root: r, access: () => ACCESS, routes: () => ROUTES, gate: gate(r), locked: () => false, log: () => {} });

async function viaRoutes(r: string, msg: Record<string, unknown>, clip: ClipRun) {
  const ran: string[] = []; const replies: string[] = [];
  const m = { from: OP, text: "", ts: Math.floor(Date.now() / 1000), caption: false, forwarded: false, message_id: 55, ...msg } as any;
  const routes: ChatRoutes = {
    reply: async () => false,
    noModel: async (x) => {
      const p = profileFor(x.chat_id, ACCESS, ROUTES, profiles);
      if (!p || p.handler === "run") return false;
      if (p.handler === "chief-inbox") await dispatchChiefInbox(deps(r), x);
      else await dispatchClip(deps(r), x, null, clip);
      return true;
    },
  };
  await routeInbound(m, routes, (x) => handleInbound(r, x, async (s) => { ran.push(s); }, undefined, async () => "spawn-high", (from) => from === OP, undefined, undefined, undefined, gate(r)));
  await flushOutboxes(r, async (_c, text) => { replies.push(text); return 900; });
  return { ran, replies };
}

test("the clippings chat starts no model: telegram-clip files the message and the chat hears saved: <title>", async () => {
  const r = bridge();
  const calls: { args: string[]; text: string }[] = [];
  const clip: ClipRun = async (args, text) => { calls.push({ args, text }); return { code: 0, out: "✓ telegram-clip: wrote Clippings/a.md\n", title: "A good read" }; };
  const { ran, replies } = await viaRoutes(r, { chat_id: CLIPS, text: "https://example.com/post", forwarded: true }, clip);
  expect(ran).toEqual([]);
  expect(calls).toHaveLength(1);
  expect(calls[0].args).toEqual(expect.arrayContaining(["--sender", String(OP), "--msg-id", "55", "--chat-id", String(CLIPS)]));
  expect(calls[0].text).toBe("https://example.com/post");
  expect(replies).toEqual(["saved: A good read"]);
  const other = await viaRoutes(bridge(), { chat_id: CLIPS, text: "x", from: 999 }, clip);
  expect(other.replies).toEqual([]);
  expect(calls).toHaveLength(1);
});

test("the direct-chief chat appends to the default chief's inbox with no model", async () => {
  const r = bridge();
  const { ran } = await viaRoutes(r, { chat_id: DIRECT, text: "start the release notes" }, async () => ({ code: 0, out: "", title: null }));
  expect(ran).toEqual([]);
  expect(inbox(r)).toContain(`chat=${DIRECT}] start the release notes\n`);
});

async function deskSession(r: string, text: string) {
  const s = `group_${DESK}`;
  await ensureSession(r, s);
  await writeMeta(r, s, { chat_id: DESK, status: "idle", last_run_pid: null, last_run_at: null, task_name: null });
  await appendLine(join(sessionDir(r, s), "inbox.jsonl"), JSON.stringify({ text, from: OP, ts: 1, operator: true }));
  return s;
}

test("front-desk: a forward line sends the operator's own words to default_chief, tagged, and never a paraphrase", async () => {
  const r = bridge();
  const s = await deskSession(r, "can the chief move ACME-11176 into v1.1.3?");
  const prompts: string[] = [];
  const run = makeRunFn(r, r, async (prompt, _cwd, _m, _l, _o, _s, _ob, _e, _mcp, spawn) => {
    prompts.push(prompt);
    expect(spawn?.profile?.name).toBe("front-desk");
    writeFileSync(join(sessionDir(r, s), "forward.jsonl"), JSON.stringify({ forward: "chief", why: "a version move needs the chief" }) + "\n");
    appendFileSync(join(sessionDir(r, s), "outbox.jsonl"), JSON.stringify({ text: "Passed to the chief." }) + "\n");
    return { code: 0, capped: false, pid: 1 };
  }, undefined, undefined, undefined, undefined, undefined, undefined, undefined, ACCESS, () => false, { profileOf: (c) => profileFor(c, ACCESS, ROUTES, profiles) });
  await run(s);
  expect(prompts[0]).toContain("runs the front-desk profile");
  expect(prompts[0]).toContain(join(sessionDir(r, s), "forward.jsonl"));
  expect(prompts[0]).not.toContain("First, read your cross-run memory");
  expect(inbox(r)).toContain(`chat=${DESK}] [front-desk, not operator] can the chief move ACME-11176 into v1.1.3? ⏎ (front desk: a version move needs the chief)\n`);
  const turns = readFileSync(join(sessionDir(r, s), "turns.jsonl"), "utf8");
  expect(turns).toContain("can the chief move ACME-11176");
  expect(turns).toContain("Passed to the chief.");
});

test("a bounded run waits when the usage preflight says SKIPPED-BANK, and runs on PROCEED", async () => {
  for (const [verdict, runs] of [["SKIPPED-BANK", 0], ["PROCEED", 1], ["BANK-STALE", 1]] as const) {
    const r = bridge();
    const s = await deskSession(r, "status?");
    let n = 0;
    const run = makeRunFn(r, r, async () => { n++; return { code: 0, capped: false, pid: 1 }; }, undefined, undefined, undefined, undefined, undefined, undefined, undefined, ACCESS, () => false,
      { profileOf: (c) => profileFor(c, ACCESS, ROUTES, profiles), preflight: async () => verdict });
    await run(s);
    expect(n, verdict).toBe(runs);
  }
});

async function salusRun(r: string, text: string, onRun: (prompt: string, spawn: any) => void = () => {}) {
  const s = `group_${SALUS}`;
  await ensureSession(r, s);
  await writeMeta(r, s, { chat_id: SALUS, status: "idle", last_run_pid: null, last_run_at: null, task_name: null });
  await appendLine(join(sessionDir(r, s), "inbox.jsonl"), JSON.stringify({ text, from: OP, ts: 1, operator: true }));
  const run = makeRunFn(r, r, async (prompt, _c, _m, _l, _o, _s, _ob, _e, _mcp, spawn) => {
    onRun(prompt, spawn);
    appendFileSync(join(sessionDir(r, s), "outbox.jsonl"), JSON.stringify({ text: `ack ${text}` }) + "\n");
    return { code: 0, capped: false, pid: 1 };
  }, undefined, undefined, undefined, undefined, undefined, undefined, undefined, ACCESS, () => false, { profileOf: (c) => profileFor(c, ACCESS, ROUTES, profiles) });
  await run(s);
  return sessionDir(r, s);
}

test("an unprofiled group stays profile-less but gets bounded memory and neutral prompt wording", async () => {
  const r = bridge();
  let profile: unknown = "unset"; let prompt = "";
  const sd = await salusRun(r, "file this", (p, spawn) => { prompt = p; profile = spawn?.profile; });
  expect(profile).toBeUndefined();
  expect(prompt).toContain("This chat keeps its recent turns");
  expect(prompt).not.toContain("runs the");
  expect(prompt).not.toContain("First, read your cross-run memory");
  const turns = readFileSync(join(sd, "turns.jsonl"), "utf8");
  expect(turns).toContain("file this");
  expect(turns).toContain("ack file this");
});

test("an oversized context.md in an unprofiled group is archived whole and the prompt carries only the newest 8 KB", async () => {
  const r = bridge();
  const sd = sessionDir(r, `group_${SALUS}`);
  mkdirSync(sd, { recursive: true });
  const big = Array.from({ length: 4000 }, (_, i) => `fact ${i} ${"y".repeat(90)}`).join("\n") + "\nLIVE-FACT-LAST\n";
  writeFileSync(join(sd, "context.md"), big);
  let prompt = "";
  await salusRun(r, "hi", (p) => { prompt = p; });
  const [name] = readdirSync(join(r, "memory-archive"));
  expect(readFileSync(join(r, "memory-archive", name), "utf8")).toBe(big);
  expect(prompt).toContain("LIVE-FACT-LAST");
  expect(prompt).not.toContain("fact 0 ");
  expect(Buffer.byteLength(readFileSync(join(sd, "context.md"), "utf8"), "utf8")).toBeLessThanOrEqual(NOTE_MAX_BYTES);
});

test("repeated turns in an unprofiled group keep only the last 10", async () => {
  const r = bridge();
  let sd = "";
  for (let i = 0; i < 12; i++) sd = await salusRun(r, `msg ${i}`);
  const lines = readFileSync(join(sd, "turns.jsonl"), "utf8").trim().split("\n");
  expect(lines).toHaveLength(10);
  expect(lines.at(-1)).toContain("ack msg 11");
  expect(lines.join("\n")).not.toContain("msg 0\"");
});

test("deterministic routes never load or touch context.md", async () => {
  for (const [chat, profile] of [[DIRECT, "chief-inbox"], [CLIPS, "clip"]] as const) {
    const r = bridge();
    const s = `group_${chat}`;
    await ensureSession(r, s);
    await writeMeta(r, s, { chat_id: chat, status: "idle", last_run_pid: null, last_run_at: null, task_name: null });
    const sd = sessionDir(r, s);
    const big = "z".repeat(NOTE_MAX_BYTES * 3);
    writeFileSync(join(sd, "context.md"), big);
    await appendLine(join(sd, "inbox.jsonl"), JSON.stringify({ text: "x", from: OP, ts: 1, operator: true }));
    let ran = 0;
    const run = makeRunFn(r, r, async () => { ran++; return { code: 0, capped: false, pid: 1 }; },
      undefined, undefined, undefined, undefined, undefined, undefined, undefined, ACCESS, () => false, { profileOf: (c) => profileFor(c, ACCESS, ROUTES, profiles) });
    await run(s);
    expect(ran, profile).toBe(0);
    expect(readFileSync(join(sd, "context.md"), "utf8"), profile).toBe(big);
    expect(existsSync(join(sd, "turns.jsonl")), profile).toBe(false);
    expect(existsSync(join(r, "memory-archive")), profile).toBe(false);
  }
});
