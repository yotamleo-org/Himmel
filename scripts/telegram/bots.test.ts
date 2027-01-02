// Promise: two bots on one computer each answer only the owner, or their own people when the owner allows it, one switched off leaves the other running, and a further bot gets none of the first one's rights, chats or key.
import { afterEach, beforeAll, beforeEach, describe, expect, test } from "bun:test";
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { botEnv, readBots, warnFirstBot } from "./bots";
import { lockdownEnabled } from "./lockdown";
import { loadBotEnv, makeRunFn } from "./poller";
import { readBotProject, readRoutes } from "./routes";
import { bridgeEnvelope, isLegacyBridgeChat } from "./run";
import { makeBots, parsePidfile, MAX_FAILS, type BotProc } from "./supervisor";

const KEYS = ["TELEGRAM_BOT", "BRIDGE_ROOT", "TELEGRAM_ACCESS_PATH", "TELEGRAM_ENV", "HIMMEL_CONFIG_DIR"];
let saved: Record<string, string | undefined>, home: string;
beforeEach(() => {
  saved = Object.fromEntries(KEYS.map((k) => [k, process.env[k]]));
  home = realpathSync(mkdtempSync(join(tmpdir(), "bots-")));
  mkdirSync(join(home, "channel"));
  delete process.env.TELEGRAM_BOT;
  Object.assign(process.env, { BRIDGE_ROOT: join(home, "bridge"), TELEGRAM_ACCESS_PATH: join(home, "channel", "access.json"), TELEGRAM_ENV: join(home, "channel", "env"), HIMMEL_CONFIG_DIR: home });
});
afterEach(() => {
  for (const [k, v] of Object.entries(saved)) { if (v === undefined) delete process.env[k]; else process.env[k] = v; }
  rmSync(home, { recursive: true, force: true });
});
const config = (telegram: unknown) => writeFileSync(join(home, "config.json"), JSON.stringify({ telegram }));
const become = (name: string) => Object.assign(process.env, botEnv(name));

test("only a bot with a plain name that is switched on runs; settings that cannot be read stop nobody", () => {
  expect(readBots()).toEqual([]);
  config({ bots: { family: { on: true }, work: { on: false }, "../x": { on: true }, late: {} } });
  expect(readBots()).toEqual(["family"]);
  writeFileSync(join(home, "config.json"), "{");
  expect(readBots()).toBeNull();
});

test("a further bot has folders, chats and a project of its own, and the first bot keeps its own", () => {
  config({ project: home, default_chief: "main", bridgeLegacyChats: "*", chats: { clippings: { id: -1 }, "needs-you": { id: -2 } },
    bots: { family: { on: true, chats: { clippings: { id: -3 }, "needs-you": { id: -4 }, "direct-chief": { id: -5 } } } } });
  expect([readRoutes().chats.clippings?.value, readRoutes().chats["needs-you"]?.value, readRoutes().defaultChief, readBotProject().path, isLegacyBridgeChat(42)]).toEqual(["-1", "-2", "main", home, true]);
  become("family");
  expect([process.env.BRIDGE_ROOT, process.env.TELEGRAM_ACCESS_PATH]).toEqual([join(home, "bridge", "bots", "family"), join(home, "channel", "bots", "family", "access.json")]);
  expect(readRoutes()).toEqual({ chats: { clippings: { value: "-3", from: "config.json" } }, defaultChief: null, problem: null });
  expect([readBotProject().path, isLegacyBridgeChat(42)]).toEqual([null, false]);
});

test("the emergency stop of the first bot stops a further one too", () => {
  become("family");
  const own = process.env.BRIDGE_ROOT!;
  mkdirSync(own, { recursive: true });
  expect(lockdownEnabled(own)).toBe(false);
  writeFileSync(join(home, "bridge", "lockdown"), "locked\n");
  expect(lockdownEnabled(own)).toBe(true);
});

test("a further bot's warning goes to the first bot's first person", async () => {
  writeFileSync(join(home, "channel", "access.json"), JSON.stringify({ allowFrom: ["41"] }));
  become("family");
  await warnFirstBot("it does not start");
  const sessions = join(home, "bridge", "sessions");
  const sent = readdirSync(sessions).map((s) => readFileSync(join(sessions, s, "outbox.jsonl"), "utf8")).join("");
  expect(sent).toContain("it does not start");
  expect(existsSync(join(home, "bridge", "bots", "family", "sessions"))).toBe(false);
});

test("the people of one bot cannot have the other bots' messages or the key file read to them", () => {
  const first = join(home, "bridge"), own = join(first, "bots", "family"), work = join(first, "bots", "work");
  for (const d of [join(first, "sessions"), work, join(own, "sessions", "__chat__"), join(home, "primary"), join(home, "project"), join(home, "handovers")]) mkdirSync(d, { recursive: true });
  const rights = () => JSON.parse(bridgeEnvelope({ cwd: join(home, "project"), spawn: { session: "__chat__", chat: 42, routed: true, releaseWrite: false },
    seams: { home, configDir: join(home, ".claude"), managedSettings: join(home, "none.json"), himmelDir: home, primary: join(home, "primary"), handoverRoot: join(home, "handovers"), releaseRoot: join(home, "none"), hostNs: join(home, "host-ns"), jiraHost: null } }));
  become("family");
  writeFileSync(join(home, "key-elsewhere"), "TELEGRAM_BOT_TOKEN=1:first\n");
  process.env.TELEGRAM_ENV = join(home, "key-elsewhere");
  mkdirSync(join(home, "channel", "bots"));
  const closed = [join(first, "sessions"), work, join(home, "channel"), join(home, "key-elsewhere")];
  const { sandbox, permissions } = rights();
  expect(sandbox.filesystem.denyRead).toEqual(closed);
  for (const p of closed.slice(0, 3)) expect(permissions.deny).toContain(`Read(/${p}/**)`);
  expect(permissions.deny).toContain(`Read(/${closed[3]})`);
  expect(permissions.deny.filter((r: string) => r.startsWith(`Read(/${own}`))).toEqual([]);
  delete process.env.TELEGRAM_BOT;
  mkdirSync(join(first, "sessions", "__chat__"));
  process.env.BRIDGE_ROOT = first;
  process.env.TELEGRAM_ACCESS_PATH = join(home, "channel", "access.json");
  expect(rights().sandbox.filesystem.denyRead).toEqual([join(first, "bots"), join(home, "channel", "bots")]);
  rmSync(join(first, "bots"), { recursive: true });
  expect(rights().sandbox.filesystem.denyRead).toContain(join(first, "bots"));
});

test("the first person of a further bot gets no right to write tickets", async () => {
  const access = { dmPolicy: "allowlist", allowFrom: ["42"], groups: {} };
  const right = async (root: string): Promise<unknown> => {
    const dir = join(root, "sessions", "__chat__");
    mkdirSync(dir, { recursive: true });
    writeFileSync(join(dir, "meta.json"), JSON.stringify({ chat_id: 42, status: "idle", last_run_pid: null, last_run_at: null, task_name: null, retry_at: null }));
    writeFileSync(join(dir, "inbox.jsonl"), '{"text":"file it","operator":true}\n');
    let given: unknown;
    const run = (async (...args: unknown[]) => { given = (args.at(-1) as { releaseWrite: boolean }).releaseWrite; return { code: 0, capped: false, pid: 0, tail: "" }; }) as Parameters<typeof makeRunFn>[2];
    await makeRunFn(root, home, run, undefined, undefined, undefined, undefined, undefined, undefined, undefined, access as Parameters<typeof makeRunFn>[10])("__chat__");
    return given;
  };
  expect(await right(join(home, "bridge"))).toBe(true);
  become("family");
  expect(await right(process.env.BRIDGE_ROOT!)).toBe(false);
});

test("a bot without a key, or with the key of another bot, does not start", async () => {
  config({ bots: { family: { on: true }, work: { on: true } } });
  writeFileSync(process.env.TELEGRAM_ENV!, "TELEGRAM_BOT_TOKEN=1:first\n");
  const held = (keys: Record<string, string>) => async () => keys;
  become("work");
  expect((await loadBotEnv("work", held({ TELEGRAM_BOT_TOKEN_WORK: "3:work", TELEGRAM_BOT_TOKEN_FAMILY: "2:family" }))).TELEGRAM_BOT_TOKEN).toBe("3:work");
  expect(loadBotEnv("work", held({}))).rejects.toThrow("has no key");
  expect(loadBotEnv("work", held({ TELEGRAM_BOT_TOKEN_WORK: "1:first" }))).rejects.toThrow("the same key as your first bot");
  expect(loadBotEnv("work", held({ TELEGRAM_BOT_TOKEN_WORK: "2:family", TELEGRAM_BOT_TOKEN_FAMILY: "2:family" }))).rejects.toThrow("the same key as family");
  become("family");
  expect(loadBotEnv("family", held({ TELEGRAM_BOT_TOKEN_WORK: "2:family", TELEGRAM_BOT_TOKEN_FAMILY: "2:family" }))).rejects.toThrow("the same key as work");
});

test("a bot that keeps failing is tried again and warned about once, and the other one is not touched", async () => {
  let on: string[] | null = ["bad", "good"];
  const warned: string[] = [], started: string[] = [], killed: string[] = [];
  const start = (name: string): BotProc => {
    started.push(name);
    if (name === "bad") return { pid: 1, exited: Promise.resolve(1), kill: () => {} };
    let end: (code: number) => void;
    return { pid: 2, exited: new Promise<number>((r) => { end = r; }), kill: () => { killed.push(name); end(0); } };
  };
  let rounds = 0, tried = () => {};
  const enough = new Promise<void>((r) => { tried = r; });
  const bots = makeBots({ on: () => on, start, changed: () => {}, warn: (n) => warned.push(n), now: () => 0,
    wait: () => { if (++rounds < MAX_FAILS + 3) return Promise.resolve(); tried(); return new Promise(() => {}); } });
  bots.sync();
  bots.sync();
  await enough;
  expect(started.filter((n) => n === "bad").length).toBe(MAX_FAILS + 3);
  expect([warned, started.filter((n) => n === "good").length, bots.pids()]).toEqual([["bad"], 1, [2]]);
  on = null;
  bots.sync();
  expect(killed).toEqual([]);
  on = ["bad"];
  bots.sync();
  expect([killed, bots.pids()]).toEqual([["good"], []]);
});

const TELEGRAM = `
const real = globalThis.fetch;
globalThis.fetch = (url, init) => real(String(url).replace("https://api.telegram.org", process.env.MADE_UP_TELEGRAM), init);
Bun.plugin({ name: "host-ns-in-the-made-up-home", setup(build) {
  build.onLoad({ filter: /\\/release\\/fence-ancestry\\.ts$/ }, async ({ path }) => ({ loader: "ts", contents: (await Bun.file(path).text()).replace("join(passwdHome(),", "join(process.env.HOME,") }));
} });
`;
const CLAUDE = `#!/bin/sh
for a in "$@"; do last=$a; done
out=$(printf '%s' "$last" | grep -o '/[^ ]*outbox\\.jsonl' | head -n 1)
who=; grep -q '"operator":true' "$(dirname "$out")/inbox.pending.jsonl" && who=' to its operator'
printf '{"text":"answer of %s%s"}\\n' "\${TELEGRAM_BOT:-first}" "$who" >> "$out"
`;

describe("two bots at the same time", () => {
  let home: string, side: { first: string[]; family: string[]; note: string[]; steer: string[]; further: number | undefined }, others: string[], off: { asked: number[]; family: number; first: number }, hostNs: boolean;
  beforeAll(async () => {
  home = realpathSync(mkdtempSync(join(tmpdir(), "two-bots-")));
  const sent: { key: string; chat: number; text: string }[] = [], asked: Record<string, number> = {};
  const queue: Record<string, { update_id: number }[]> = { "1:first": [], "2:family": [] };
  const server = Bun.serve({ port: 0, hostname: "127.0.0.1", idleTimeout: 60, fetch: async (req) => {
    const [, key, method] = /^\/bot([^/]+)\/(\w+)/.exec(new URL(req.url).pathname) ?? [];
    const args = Object.fromEntries(new URL(req.url).searchParams), body = await req.text();
    try { Object.assign(args, JSON.parse(body)); } catch {}
    if (method === "getMe") return Response.json({ ok: true, result: { id: 1, username: "made_up_bot" } });
    if (method === "sendMessage") { sent.push({ key, chat: Number(args.chat_id), text: String(args.text) }); return Response.json({ ok: true, result: { message_id: sent.length } }); }
    if (method !== "getUpdates") return Response.json({ ok: true, result: true });
    asked[key] = (asked[key] ?? 0) + 1;
    await Bun.sleep(200);
    return Response.json({ ok: true, result: (queue[key] ?? []).filter((u) => u.update_id >= Number(args.offset ?? 0)) });
  } });
  let id = 0;
  const write = (key: string, from: number, text = "how are you today") => {
    id += 1;
    queue[key].push({ update_id: id, message: { message_id: id, date: Math.floor(Date.now() / 1000), chat: { id: from, type: "private" }, from: { id: from, first_name: "someone" }, text } } as { update_id: number });
  };
  const until = async (what: string, ok: () => boolean) => {
    for (const end = Date.now() + 40_000; !ok();) { if (Date.now() > end) throw new Error(`waited in vain: ${what}\n${log()}`); await Bun.sleep(100); }
  };
  const log = () => { try { return readFileSync(join(home, "log"), "utf8").slice(-3000); } catch { return ""; } };
  const answers = (key: string) => sent.filter((m) => m.key === key && m.text.includes("answer of")).map((m) => `${m.chat}: ${m.text}`);
  const settings = (on: boolean, othersMayAsk?: boolean) => {
    mkdirSync(join(home, ".himmel"), { recursive: true });
    writeFileSync(join(home, ".himmel", "config.json"), JSON.stringify({ version: 1, telegram: { bridgeLegacyChats: "*", bots: { family: { on, othersMayAsk, bridgeLegacyChats: "*" } } } }));
  };
  const channel = join(home, ".claude", "channels", "telegram"), bin = join(home, "bin");
  for (const d of [join(channel, "bots", "family"), bin, join(home, "handovers")]) mkdirSync(d, { recursive: true });
  writeFileSync(join(channel, ".env"), "TELEGRAM_BOT_TOKEN=1:first\n");
  writeFileSync(join(channel, "access.json"), JSON.stringify({ allowFrom: ["41", "44"] }));
  writeFileSync(join(channel, "bots", "family", "access.json"), JSON.stringify({ allowFrom: ["42", "41"] }));
  writeFileSync(join(home, "telegram.js"), TELEGRAM);
  writeFileSync(join(bin, "claude"), CLAUDE);
  writeFileSync(join(bin, "bun"), `#!/bin/sh\nexec "${process.execPath}" --preload "${join(home, "telegram.js")}" "$@"\n`);
  for (const f of ["claude", "bun"]) chmodSync(join(bin, f), 0o755);
  settings(true);
  write("1:first", 41); write("1:first", 44, "work on ABC-5"); write("2:family", 42); write("2:family", 43); write("2:family", 41);
  const bridge = Bun.spawn([process.execPath, "supervisor.ts"], { cwd: import.meta.dir, stdin: "ignore", stdout: "ignore", stderr: Bun.file(join(home, "log")),
    env: { PATH: `${bin}:${dirname(process.execPath)}:${process.env.PATH}`, HOME: home, LANG: "C.UTF-8", TMPDIR: tmpdir(), HANDOVER_DIR: join(home, "handovers"), HIMMEL_POLICY_FOLLOWS_HOME: "1",
      HIMMEL_SECRETS_KEYRING: "off", TELEGRAM_BOT_TOKEN_FAMILY: "2:family", TELEGRAM_CLAUDE_MODEL: "haiku", MADE_UP_TELEGRAM: `http://127.0.0.1:${server.port}` } });
  const pidfile = join(home, ".claude", "handover", "bridge", "supervisor.pid");
  try {
    await until("both answers", () => answers("1:first").length > 0 && answers("2:family").length > 0);
    await until("the answer to the command of somebody else", () => sent.some((m) => m.chat === 44));
    const polls = asked["2:family"];
    await until("three more looks of the further bot", () => asked["2:family"] > polls + 3);
    side = { first: answers("1:first"), family: answers("2:family"), note: sent.filter((m) => m.key === "2:family" && m.text.startsWith("I answer only")).map((m) => `${m.chat}: ${m.text}`), steer: sent.filter((m) => m.chat === 44).map((m) => m.text), further: parsePidfile(readFileSync(pidfile, "utf8"))?.bots?.length };
    hostNs = existsSync(join(dirname(pidfile), "host-ns"));
    settings(true, true);
    await until("the answer to somebody else, once the owner allows it", () => answers("2:family").length > 1);
    others = answers("2:family").slice(1);
    settings(false);
    await until("the further bot to stop", () => parsePidfile(readFileSync(pidfile, "utf8"))?.bots === undefined);
    const before = asked["2:family"];
    write("2:family", 42); write("1:first", 41);
    await until("the second answer of the first bot", () => answers("1:first").length > 1);
    off = { asked: [before, asked["2:family"]], family: answers("2:family").length, first: answers("1:first").length };
    console.log(`two bots: ${answers("1:first").concat(answers("2:family")).join(" | ")}; the further bot was switched off, the first one went on`);
  } finally {
    const rec = existsSync(pidfile) ? parsePidfile(readFileSync(pidfile, "utf8")) : null;
    bridge.kill("SIGKILL");
    for (const pid of [rec?.poller, ...(rec?.bots ?? [])]) if (pid) { try { process.kill(pid, "SIGKILL"); } catch {} }
    await bridge.exited;
    server.stop(true);
    rmSync(home, { recursive: true, force: true });
  }
  }, 120_000);
  test("each answers only the owner, and only the first bot has an operator", () => {
    expect(side).toEqual({ first: ["41: answer of first to its operator"], family: ["41: answer of family"], note: ["42: I answer only the owner of this computer."], steer: ["work on is operator-only"], further: 1 });
  });
  test("once the owner allows it, the further bot answers its other people too", () => {
    expect(others).toEqual(["42: answer of family"]);
  });
  test("the trial writes nothing into the home of the account", () => {
    expect(hostNs).toBe(existsSync("/proc/self/ns/pid"));
  });
  test("one switched off reads nothing more, and the other goes on", () => {
    expect(off).toEqual({ asked: [off.asked[0], off.asked[0]], family: 2, first: 2 });
  });
});
