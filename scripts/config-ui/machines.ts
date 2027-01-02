import { spawn } from "node:child_process";
import { existsSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

type Env = Record<string, string | undefined>;
type Run = (cmd: string, args: string[], input?: string) => Promise<{ rc: number | null; out: string }>;
export type Plan = { left: number; total: number; from: number; renews: number };
export type Machine = { name: string; unit: "hours" | "dollars" } & ({ read: false } | { read: true; left: number; total: number; since: string; renews: string; lasts: string | null; early: number });
export type Machines = { listed: boolean; machines: Machine[] };

const DAY = 86_400_000, PACE_DAYS = 3, READ_LIMIT_MS = 60_000, KEEP_MS = 600_000;
const day = (ms: number) => new Date(ms).toISOString().slice(0, 10);
const startOf = (ms: number) => Math.floor(ms / DAY) * DAY;

/** lasts: the day the plan is empty at the average pace since it renewed, or null before three days are counted. early: how many days before the renewal that is. */
export function lasting({ left, total, from, renews }: Plan, now: number) {
  const days = (now - from) / DAY, used = total - left;
  const empty = left <= 0 ? now : days < PACE_DAYS ? null : used <= 0 ? Infinity : now + (left / used) * days * DAY;
  const lasts = empty === null ? null : day(Math.min(empty, renews));
  return { left, total, since: day(from), renews: day(renews), lasts, early: lasts ? Math.round((startOf(renews) - Date.parse(lasts)) / DAY) : 0 };
}

const amount = (v: unknown): v is number => typeof v === "number" && Number.isFinite(v) && v >= 0;
const plan = (left: unknown, total: unknown, from: number, renews: number): Plan | null =>
  amount(left) && amount(total) && total > 0 && left <= total && from < renews ? { left, total, from, renews } : null;
function monthBefore(ms: number): number {
  const d = new Date(ms), date = d.getUTCDate();
  d.setUTCMonth(d.getUTCMonth() - 1);
  if (d.getUTCDate() !== date) d.setUTCDate(0);
  return d.getTime();
}
const parsed = (text: string): any => { try { return JSON.parse(text); } catch { return null; } };

export function boatPlan(text: string): Plan | null {
  const p = parsed(text)?.planIncluded, renews = Date.parse(p?.periodEnd);
  return Number.isFinite(renews) ? plan(p.vmHoursRemaining, p.vmHours, monthBefore(renews), renews) : null;
}
export function instaboxPlan(usage: string, figures: string): Plan | null {
  const c = parsed(usage)?.cost, from = Date.parse(c?.periodStart), renews = Date.parse(c?.periodEnd);
  return plan(parsed(figures)?.allowance, c?.allowanceUSD, from, renews);
}

export function runner(env: Env, timeoutMs = READ_LIMIT_MS): Run {
  const own = { HOME: env.HOME, PATH: env.PATH, LANG: "C", BOAT_NO_UPDATE: "1", INSTABOX_NO_UPDATE_CHECK: "1", INSTABOX_NO_TELEMETRY: "1" };
  return (cmd, args, input = "") => new Promise((resolve) => {
    let out = "";
    const child = spawn(cmd, args, { env: own as unknown as NodeJS.ProcessEnv, stdio: ["pipe", "pipe", "ignore"], timeout: timeoutMs, killSignal: "SIGKILL" });
    child.stdout.on("data", (d) => { out += d; });
    child.stdin.on("error", () => {});
    child.on("error", () => resolve({ rc: null, out: "" }));
    child.on("close", (rc) => resolve({ rc, out }));
    child.stdin.end(input);
  });
}

export async function readMachines(env: Env, root: string, run: Run, now: number): Promise<Machines> {
  const places = join(root, "scripts", "lib", "vm-places.sh"), listed = await run("bash", [places, "list"]);
  const unset = listed.rc === 3;
  if (listed.rc !== 0 && !unset) return { listed: false, machines: [] };
  const kinds = unset ? (existsSync(join(env.HOME || homedir(), ".himmel", "vm", "boat", "config.json")) ? ["boat"] : []) : listed.out.split("\n");
  const answer = async (cmd: string, args: string[]) => { const r = await run(cmd, args); return r.rc === 0 ? r.out : ""; };
  const row = (name: string, unit: Machine["unit"], p: Plan | null): Machine => (p ? { name, unit, read: true, ...lasting(p, now) } : { name, unit, read: false });
  const boat = async () => row("Boat", "hours", boatPlan(await answer(env.CONFIG_UI_BOAT_CLI || "boat", ["limits", "--json"])));
  const instabox = async () => {
    const org = parsed(await answer("bash", [places, "entry", "instabox"]))?.org;
    const usage = org ? await answer(env.CONFIG_UI_INSTABOX_CLI || "instabox", ["usage", "--org", org, "--json"]) : "";
    const figures = usage ? (await run("jq", ["-L", join(root, "scripts", "evidence"), "-c", 'include "instabox-usage"; figures'], usage)).out : "";
    return row("InstaBox", "dollars", instaboxPlan(usage, figures));
  };
  return { listed: true, machines: await Promise.all([...(kinds.includes("boat") ? [boat()] : []), ...(kinds.includes("instabox") ? [instabox()] : [])]) };
}

/** Keeps one answer for ten minutes, so an open page does not ask the two services again and again. */
export function machinesReader(env: Env, root: string, now: () => number, run = runner(env)) {
  let kept: { at: number; answer: Promise<Machines> } | null = null;
  return () => {
    if (!kept || now() - kept.at >= KEEP_MS) kept = { at: now(), answer: readMachines(env, root, run, now()) };
    return kept.answer;
  };
}
