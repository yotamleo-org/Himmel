import { randomUUID } from "node:crypto";
import { accessSync, constants, mkdirSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import { mkdir, readFile, rm, stat } from "node:fs/promises";
import { homedir } from "node:os";
import { basename, dirname, join, resolve } from "node:path";
import { atomicWrite, defaultRoot } from "./bus";
import { killTree, SPAWN_OWN_GROUP } from "../lib/kill-tree.mjs";
import { gitCleanEnv } from "../lanes/git-clean.mjs";
import { BASH_BIN } from "./run";

const UUID = "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}";
const PART = "[A-Za-z0-9_.%-]+";
export const T3_THREAD_ID = new RegExp(`^(?=.{1,512}$)(?:${UUID}|mcp:(?:${UUID}|launch:[0-9a-f]{64})|import:[A-Za-z0-9]+:${UUID}|thread:(?:mcp|project|delegated-task)(?::${PART})+)$`);
const CHIEF_PROFILE = /(^|_)chief$/;
const T3_CLI_KILL_MS = 90_000;

export type LiveChief = { project: string; checkout: string; thread: string; name: string; since: string };
export type T3Cli = (args: string[]) => Promise<string>;

export const projectPath = (): string => process.env.T3_SEND_PROJECT || resolve(import.meta.dir, "../..");
export const liveChiefPath = (root: string): string => join(root, "consoles", "live-chief.json");

const retiredPath = (root: string): string => join(root, "consoles", "retired-chiefs.json");

export function readRetired(root: string): Set<string> {
  try {
    const ids = JSON.parse(readFileSync(retiredPath(root), "utf8"));
    if (!Array.isArray(ids)) throw new Error();
    return new Set(ids.filter((id) => typeof id === "string"));
  } catch (e) {
    if ((e as NodeJS.ErrnoException).code !== "ENOENT") console.error("[live-chief] the retired list cannot be read; going by the replies alone");
    return new Set();
  }
}

function writeRetired(root: string, ids: Iterable<string>): void {
  try {
    const file = retiredPath(root);
    const tmp = `${file}.${randomUUID()}.tmp`;
    mkdirSync(dirname(file), { recursive: true });
    writeFileSync(tmp, JSON.stringify([...ids]), { mode: 0o600 });
    renameSync(tmp, file);
  } catch (e) { console.error(`[live-chief] the retired list is not written: ${(e as NodeJS.ErrnoException).code ?? "unknown"}`); }
}

export function markRetired(root: string, thread: string): void {
  const ids = readRetired(root);
  if (!ids.has(thread)) writeRetired(root, ids.add(thread));
}

export function handOver(root: string, now: string, was: string): void {
  const ids = readRetired(root);
  ids.delete(now);
  if (was !== now) ids.add(was);
  writeRetired(root, ids);
}

function forgetEnded(root: string, list: any[]): void {
  const ids = readRetired(root);
  if (!list.length || !ids.size) return;
  const open = new Set(list.filter((t) => t?.settled !== true).map((t) => t?.threadId));
  const keep = [...ids].filter((id) => open.has(id));
  if (keep.length !== ids.size) writeRetired(root, keep);
}

const allows = (file: string, mode: number): boolean => { try { accessSync(file, mode); return true; } catch { return false; } };

function t3Command(): { cmd: string[]; env: Record<string, string | undefined> } {
  const { T3_SEND_BIN, T3_ACP_MCP_NODE, T3_ACP_MCP_ENTRYPOINT } = process.env;
  if (T3_SEND_BIN) return { cmd: [T3_SEND_BIN], env: process.env };
  if (T3_ACP_MCP_NODE && T3_ACP_MCP_ENTRYPOINT && allows(T3_ACP_MCP_NODE, constants.X_OK) && allows(T3_ACP_MCP_ENTRYPOINT, constants.R_OK)) return { cmd: [T3_ACP_MCP_NODE, T3_ACP_MCP_ENTRYPOINT], env: { ...process.env, ELECTRON_RUN_AS_NODE: "1" } };
  return { cmd: [join(homedir(), ".t3", "bin", "t3")], env: process.env };
}

export const hasT3Program = (): boolean => Bun.which(t3Command().cmd[0], { PATH: process.env.PATH ?? "" }) !== null;

const t3Cli = (msLeft: () => number): T3Cli => async (args) => {
  const ms = msLeft();
  if (ms <= 0) throw new Error("no time is left to ask t3");
  const { cmd, env } = t3Command();
  const p = Bun.spawn([...cmd, ...args], { ...SPAWN_OWN_GROUP, env, stdin: "ignore", stdout: "pipe", stderr: "ignore" });
  let timer: ReturnType<typeof setTimeout> | undefined;
  const timedOut = new Promise<null>((done) => { timer = setTimeout(() => { killTree(p.pid, (s: string) => p.kill(s as any)); done(null); }, ms); });
  const out = await Promise.race([Promise.all([new Response(p.stdout).text(), p.exited]), timedOut]).finally(() => clearTimeout(timer));
  if (!out || out[1] !== 0) throw new Error(`t3 ${args.slice(0, 2).join(" ")} ${out ? `exited ${out[1]}` : "timed out"}`);
  return out[0];
};
export const spawnT3Cli: T3Cli = t3Cli(() => T3_CLI_KILL_MS);

export async function readLiveChief(root: string, checkout = projectPath()): Promise<{ chief: LiveChief; ageMs: number } | null> {
  try {
    const file = liveChiefPath(root);
    const chief = JSON.parse(await readFile(file, "utf8"));
    if (typeof chief?.thread !== "string" || !T3_THREAD_ID.test(chief.thread) || typeof chief.name !== "string" || chief.checkout !== checkout || chief.project !== basename(checkout).toLowerCase() || readRetired(root).has(chief.thread)) return null;
    return { chief, ageMs: Date.now() - (await stat(file)).mtimeMs };
  } catch { return null; }
}

async function ask(cli: T3Cli, args: string[]): Promise<any> {
  const out = await cli(args);
  try { return JSON.parse(out); }
  catch { throw new Error(`t3 did not print JSON for ${args.slice(0, 2).join(" ")}`); }
}

async function retired(cli: T3Cli, thread: string): Promise<boolean> {
  const show = await ask(cli, ["thread", "show", thread, "--messages", "20", "--json"]);
  return (show?.messages ?? []).some((m: any) => m?.role === "assistant" && typeof m.text === "string" && m.text.startsWith("RETIRED"));
}

const unread = new Set<string>();
export const repliesUnread = (thread: string): boolean => unread.has(thread);

async function derive(root: string, cli: T3Cli, skip?: string): Promise<Omit<LiveChief, "since"> | null> {
  const project = projectPath();
  const readList = async (): Promise<any[]> => {
    const rows = await ask(cli, ["thread", "list", "--json", "--project", project]);
    if (!Array.isArray(rows)) throw new Error("t3 thread list did not print a JSON array");
    return rows;
  };
  const list = await readList();
  forgetEnded(root, list);
  const chiefs = list
    .filter((t: any) => t?.settled === false && !t.parentThreadId && CHIEF_PROFILE.test(t.providerInstanceId ?? "") && T3_THREAD_ID.test(t.threadId ?? "") && t.threadId !== skip)
    .sort((a: any, b: any) => Number(b.pinned === true) - Number(a.pinned === true) || String(b.createdAt).localeCompare(String(a.createdAt)));
  let found: Omit<LiveChief, "since"> | null = null;
  for (const t of chiefs) {
    if (readRetired(root).has(t.threadId)) continue;
    try {
      const gone = await retired(cli, t.threadId);
      unread.delete(t.threadId);
      if (gone) { markRetired(root, t.threadId); continue; }
    } catch (e) {
      unread.add(t.threadId);
      if (found) continue;
      if ((await readList()).some((x) => x?.threadId === t.threadId && x.settled !== true)) throw e;
      continue;
    }
    found ??= { project: basename(project).toLowerCase(), checkout: project, thread: t.threadId, name: String(t.title ?? "").replace(/\s+/g, " ").trim().slice(0, 60) || t.threadId.slice(0, 8) };
  }
  return found;
}

const inflight = new Map<string, Promise<LiveChief | null>>();

export function refreshLiveChief(root: string, cli: T3Cli = spawnT3Cli, skip?: string): Promise<LiveChief | null> {
  const key = `${root}\0${skip ?? ""}`;
  let run = inflight.get(key);
  if (run) return run;
  run = (async () => {
    const found = await derive(root, cli, skip);
    const file = liveChiefPath(root);
    if (!found) { await rm(file, { force: true }); return null; }
    const was = await readLiveChief(root);
    const chief = { ...found, since: was?.chief.thread === found.thread ? was.chief.since : new Date().toISOString() };
    await mkdir(dirname(file), { recursive: true });
    await atomicWrite(file, JSON.stringify(chief));
    return chief;
  })().finally(() => inflight.delete(key));
  inflight.set(key, run);
  return run;
}

export async function askLiveChief(root: string, cli: T3Cli, skip?: string): Promise<LiveChief | null> {
  await inflight.get(`${root}\0${skip ?? ""}`)?.catch(() => null);
  return refreshLiveChief(root, cli, skip);
}

async function within<T>(ms: number, work: Promise<T>, late: () => T): Promise<T> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  const limit = new Promise<T>(done => { timer = setTimeout(() => done(late()), ms); });
  return await Promise.race([work, limit]).finally(() => clearTimeout(timer));
}

const pointsAt = (root: string, checkout: string): boolean => {
  try { return JSON.parse(readFileSync(liveChiefPath(root), "utf8"))?.checkout === checkout; } catch { return false; }
};

async function sendAlert(root: string, timeout: number, key?: string): Promise<number> {
  const end = Date.now() + timeout;
  const here = resolve(import.meta.dir, "../..");
  const git = Bun.spawnSync(["git", "-C", here, "rev-parse", "--path-format=absolute", "--git-common-dir"], {
    stdin: "ignore", stdout: "pipe", stderr: "ignore",
    env: gitCleanEnv(),
  });
  const common = git.stdout.toString().trimEnd();
  if (git.exitCode !== 0 || !common.endsWith("/.git")) return 3;
  const anchor = dirname(common);
  const tool = process.env.T3_SEND_BIN;
  const targets = tool ? ["chief-alert-t3", root, tool] : ["--real", "chief-alert-t3"];
  const guard = join(anchor, "scripts/lib/test-run-guard");
  if (Bun.spawnSync([BASH_BIN, guard, "check", "--quiet", ...targets], { stdin: "ignore", stdout: "ignore", stderr: "ignore" }).exitCode === 77) return 77;
  const project = process.env.T3_SEND_PROJECT || anchor;
  if (!pointsAt(root, project)) return 3;
  const text = await Bun.stdin.text();
  if (!text.trim()) return 2;
  const env = { ...process.env };
  const send = (thread: string): Promise<number> => {
    const left = Math.max(0, end - Date.now());
    // t3-send makes up to three capped calls and a 5 s read; they must end before the kill
    const each = Math.max(1, Math.floor((left / 1000 - 5) / 3));
    const idempotency = key ? ["--idempotency-key", key] : [];
    const p = Bun.spawn([BASH_BIN, join(anchor, "scripts/t3/t3-send.sh"), ...idempotency, "--refuse-settled", "--refuse-retired", thread, "-"], {
      ...SPAWN_OWN_GROUP, env: { ...env, T3_SEND_TIMEOUT: String(each) }, stdin: Buffer.from(text), stdout: "ignore", stderr: "ignore",
    });
    return within(left, p.exited, () => { killTree(p.pid, s => p.kill(s as NodeJS.Signals)); return 1; });
  };
  const known = (await readLiveChief(root, project))?.chief.thread;
  let rc = known ? await send(known) : 6;
  if (rc === 4 || rc === 6) {
    process.env.T3_SEND_PROJECT = project;
    let next: LiveChief | null;
    try { next = await refreshLiveChief(root, t3Cli(() => end - Date.now() - 8000)); } catch { return 1; }
    if (!next || next.thread === known) return 3;
    rc = await send(next.thread);
  }
  if (rc === 0) return 0;
  if ([2, 4, 6].includes(rc)) return 3;
  return rc === 96 ? 77 : 1;
}

if (import.meta.main) {
  const [verb, now, was] = process.argv.slice(2);
  if (verb === "hand-over" && T3_THREAD_ID.test(now ?? "") && T3_THREAD_ID.test(was ?? "")) { handOver(defaultRoot(), now, was); process.exit(0); }
  if (verb === "alert") {
    const seconds = Number(now);
    const timeout = Number.isSafeInteger(seconds) && seconds > 0 && seconds <= 2_147_483 ? seconds * 1000 : 30_000;
    process.exit(await sendAlert(defaultRoot(), timeout, was));
  }
  if (verb !== "refresh") { console.error("usage: bun live-chief.ts refresh | hand-over <new thread> <old thread> | alert <timeout-seconds> [key] < text"); process.exit(1); }
  try {
    const chief = await refreshLiveChief(defaultRoot());
    console.log(chief ? JSON.stringify(chief) : "no live chief");
  } catch (e) { console.error(`[live-chief] ${e instanceof Error ? e.message : e}`); process.exit(1); }
}
