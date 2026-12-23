import { mkdir, readFile, rm, stat } from "node:fs/promises";
import { homedir } from "node:os";
import { basename, dirname, join, resolve } from "node:path";
import { atomicWrite, defaultRoot } from "./bus";
import { killTree, SPAWN_OWN_GROUP } from "../lib/kill-tree.mjs";

const UUID = "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}";
const PART = "[A-Za-z0-9_.%-]+";
export const T3_THREAD_ID = new RegExp(`^(?=.{1,512}$)(?:${UUID}|mcp:(?:${UUID}|launch:[0-9a-f]{64})|import:[A-Za-z0-9]+:${UUID}|thread:(?:mcp|project|delegated-task)(?::${PART})+)$`);
const CHIEF_PROFILE = /(^|_)chief$/;
const T3_CLI_KILL_MS = 90_000;
const REFRESH_EVERY_MS = 120_000;

export type LiveChief = { project: string; thread: string; name: string; since: string };
export type T3Cli = (args: string[]) => Promise<string>;

const projectPath = (): string => process.env.T3_SEND_PROJECT || resolve(import.meta.dir, "../..");
export const liveChiefPath = (root: string): string => join(root, "consoles", "live-chief.json");

function t3Command(): { cmd: string[]; env: Record<string, string | undefined> } {
  const { T3_SEND_BIN, T3_ACP_MCP_NODE, T3_ACP_MCP_ENTRYPOINT } = process.env;
  if (T3_SEND_BIN) return { cmd: [T3_SEND_BIN], env: process.env };
  if (T3_ACP_MCP_NODE && T3_ACP_MCP_ENTRYPOINT) return { cmd: [T3_ACP_MCP_NODE, T3_ACP_MCP_ENTRYPOINT], env: { ...process.env, ELECTRON_RUN_AS_NODE: "1" } };
  return { cmd: [join(homedir(), ".t3", "bin", "t3")], env: process.env };
}

export const spawnT3Cli: T3Cli = async (args) => {
  const { cmd, env } = t3Command();
  const p = Bun.spawn([...cmd, ...args], { ...SPAWN_OWN_GROUP, env, stdin: "ignore", stdout: "pipe", stderr: "ignore" });
  let timer: ReturnType<typeof setTimeout> | undefined;
  const timedOut = new Promise<null>((done) => { timer = setTimeout(() => { killTree(p.pid, (s: string) => p.kill(s as any)); done(null); }, T3_CLI_KILL_MS); });
  const out = await Promise.race([Promise.all([new Response(p.stdout).text(), p.exited]), timedOut]).finally(() => clearTimeout(timer));
  if (!out || out[1] !== 0) throw new Error(`t3 ${args.slice(0, 2).join(" ")} ${out ? `exited ${out[1]}` : "timed out"}`);
  return out[0];
};

export async function readLiveChief(root: string): Promise<{ chief: LiveChief; ageMs: number } | null> {
  try {
    const file = liveChiefPath(root);
    const chief = JSON.parse(await readFile(file, "utf8"));
    if (typeof chief?.thread !== "string" || !T3_THREAD_ID.test(chief.thread) || typeof chief.name !== "string" || typeof chief.project !== "string") return null;
    return { chief, ageMs: Date.now() - (await stat(file)).mtimeMs };
  } catch { return null; }
}

async function retired(cli: T3Cli, thread: string): Promise<boolean> {
  const show = JSON.parse(await cli(["thread", "show", thread, "--messages", "20", "--json"]));
  const last = (show?.messages ?? []).filter((m: any) => m?.role === "assistant").at(-1);
  return typeof last?.text === "string" && last.text.startsWith("RETIRED");
}

async function derive(cli: T3Cli): Promise<Omit<LiveChief, "since"> | null> {
  const project = projectPath();
  const list = JSON.parse(await cli(["thread", "list", "--json", "--project", project]));
  if (!Array.isArray(list)) throw new Error("t3 thread list did not print a JSON array");
  const chiefs = list
    .filter((t: any) => t?.settled === false && !t.parentThreadId && CHIEF_PROFILE.test(t.providerInstanceId ?? "") && T3_THREAD_ID.test(t.threadId ?? ""))
    .sort((a: any, b: any) => Number(b.pinned === true) - Number(a.pinned === true) || String(b.createdAt).localeCompare(String(a.createdAt)));
  for (const t of chiefs) {
    if (await retired(cli, t.threadId)) continue;
    const name = String(t.title ?? "").replace(/\s+/g, " ").trim().slice(0, 60) || t.threadId.slice(0, 8);
    return { project: basename(project).toLowerCase(), thread: t.threadId, name };
  }
  return null;
}

const inflight = new Map<string, Promise<LiveChief | null>>();

export function refreshLiveChief(root: string, cli: T3Cli = spawnT3Cli): Promise<LiveChief | null> {
  let run = inflight.get(root);
  if (run) return run;
  run = (async () => {
    const found = await derive(cli);
    const file = liveChiefPath(root);
    if (!found) { await rm(file, { force: true }); return null; }
    const was = await readLiveChief(root);
    const chief = { ...found, since: was?.chief.thread === found.thread ? was.chief.since : new Date().toISOString() };
    await mkdir(dirname(file), { recursive: true });
    await atomicWrite(file, JSON.stringify(chief));
    return chief;
  })().finally(() => inflight.delete(root));
  inflight.set(root, run);
  return run;
}

export function keepLiveChiefFresh(root: string, cli: T3Cli = spawnT3Cli, everyMs = REFRESH_EVERY_MS): () => void {
  const tick = () => { refreshLiveChief(root, cli).catch((e) => console.error(`[live-chief] refresh failed: ${e instanceof Error ? e.message : e}`)); };
  tick();
  const timer = setInterval(tick, everyMs);
  timer.unref?.();
  return () => clearInterval(timer);
}

if (import.meta.main) {
  if (process.argv[2] !== "refresh") { console.error("usage: bun live-chief.ts refresh"); process.exit(1); }
  try {
    const chief = await refreshLiveChief(defaultRoot());
    console.log(chief ? JSON.stringify(chief) : "no live chief");
  } catch (e) { console.error(`[live-chief] ${e instanceof Error ? e.message : e}`); process.exit(1); }
}
