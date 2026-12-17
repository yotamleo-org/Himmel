// soaks.ts — the read-only feed behind GET /api/soaks: live soaks and shadow-to-primary rollouts.
// Reads himmel-state through its read-only `status` and `shadow-status` verbs plus an optional ~/.himmel/state/soaks.json registry.
// It never opens a database, writes, or runs a flip.
import { spawn } from "node:child_process";
import { closeSync, fstatSync, openSync, readSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

type Env = Record<string, string | undefined>;
export type SoakState = "running" | "errored" | "ready-to-flip" | "promoted";
export type SourceNote = { state: "ok" | "absent" | "error"; reason?: string; skipped?: number };
export type SoakItem = {
  id: string; name: string; kind: "shadow" | "registry"; state: SoakState;
  targetMs: number; elapsedMs: number; errors: number; diffs: number; detail: string; nextAction: string;
  facts: Record<string, unknown>;
};
export type SoakFeed = {
  generatedAt: string; defaultTargetHours: number;
  summary: { total: number; erroredCount: number; readyToFlipCount: number; runningCount: number; promotedCount: number };
  items: SoakItem[]; sources: { stateDb: SourceNote; registry: SourceNote };
};
export type StateRun = (verb: string) => Promise<{ state: "ok"; json: Record<string, any> } | { state: "absent" } | { state: "error"; reason: string }>;
type Override = { id: string; name: string; startedAt: number | null; targetHours: number | null; errors: number; diffs: number; promoted: boolean; flipAction: string | null };

const HOUR = 3_600_000, DAY = 24 * HOUR;
export const DEFAULT_TARGET_HOURS = 24;
const STATE_ID = "himmel-state";
const CLI_TIMEOUT_MS = 5000;
const REGISTRY_MAX_BYTES = 256 * 1024;

export function classify({ promoted, errors, elapsedMs, targetMs }: { promoted: boolean; errors: number; elapsedMs: number; targetMs: number }): SoakState {
  if (promoted) return "promoted";
  if (errors > 0) return "errored";
  return elapsedMs >= targetMs ? "ready-to-flip" : "running";
}

const hours = (ms: number) => `${Math.floor(Math.max(0, ms) / (HOUR / 10)) / 10}h`;
const plural = (n: number, w: string) => `${n} ${w}${n === 1 ? "" : "s"}`;

type ActionIn = { elapsedMs: number; targetMs: number; errors: number; diffs: number; causes: string[]; flipAction: string | null };
function nextAction(state: SoakState, i: ActionIn): string {
  if (state === "promoted") return "Promoted; nothing to do.";
  if (state === "errored") return `${i.causes.join("; ")}. Clear ${plural(i.errors + i.diffs, "fault")} so the clean clock can reach ${hours(i.targetMs)}.`;
  if (state === "ready-to-flip") return `Clean for ${hours(i.elapsedMs)} (target ${hours(i.targetMs)}). ${i.flipAction ?? "Flip it from shadow to primary."}`;
  return `Soaking clean for ${hours(i.elapsedMs)} of ${hours(i.targetMs)}; ready to flip in ${hours(i.targetMs - i.elapsedMs)}.`;
}

export function targetHours(env: Env): number {
  const n = Number(env.HIMMEL_SOAK_TARGET_HOURS);
  return Number.isFinite(n) && n > 0 && n <= 24 * 365 ? n : DEFAULT_TARGET_HOURS;
}

const count = (v: unknown) => (Number.isSafeInteger(v) && (v as number) >= 0 ? (v as number) : 0);

function shadowItem(status: Record<string, any>, shadow: Record<string, any>, override: Override | undefined, defaultHours: number, now: number): SoakItem {
  const spool = status.spool ?? {};
  const open: { state?: string }[] = Array.isArray(shadow.open) ? shadow.open : [];
  const unexplained = open.filter((r) => r.state === "open").length;
  const gaps = Array.isArray(shadow.gaps) ? shadow.gaps.length : 0;
  const losses = Array.isArray(shadow.pending_losses) ? shadow.pending_losses.length : 0;
  const drops = count(spool.drop), overflow = count(spool.overflow);
  const active = String(shadow.active ?? status.active ?? "ok");
  const since = typeof shadow.clean_since === "string" ? Date.parse(shadow.clean_since) : NaN;
  const elapsedMs = shadow.state === "running" && Number.isFinite(since) && now >= since ? now - since : 0;
  const causes: string[] = [];
  if (unexplained) causes.push(`${plural(unexplained, "unexplained shadow difference")}: explain each with \`himmel-state shadow explain <class> <subject> <reason>\``);
  if (gaps) causes.push(plural(gaps, "open observation gap"));
  if (losses) causes.push(`${plural(losses, "dropped or overflowed spool record")}: read \`himmel-state status\``);
  if (active !== "ok") causes.push(`the active hint is ${active}`);
  const clock: string[] = [];
  if (shadow.state === "running") {
    const stale = (Array.isArray(shadow.pairs) ? shadow.pairs : []).filter((p: { fresh?: boolean }) => p && p.fresh === false).length;
    if (!shadow.roster_confirmed) clock.push("the roster is not confirmed");
    if (count(shadow.roster_dirty)) clock.push("the roster changed since it was confirmed");
    if (stale) clock.push(plural(stale, "observation pair") + " not fresh");
    if (!clock.length && !causes.length && typeof shadow.clean_days === "number" && shadow.clean_days === 0 && elapsedMs >= DAY) clock.push("himmel-state's own clean clock is not counting (an overdue pending subject or a stale spool)");
  }
  causes.push(...clock);
  const errors = losses + gaps + clock.length + (active !== "ok" ? 1 : 0);
  const targetMs = Math.max(override?.targetHours ?? defaultHours, 24) * HOUR;
  const state = classify({ promoted: override?.promoted ?? false, errors: errors + unexplained, elapsedMs, targetMs });
  const pending = count(status.pending_migrations);
  return {
    id: STATE_ID, name: override?.name || "himmel-state shadow rollout", kind: "shadow", state, targetMs, elapsedMs, errors, diffs: unexplained,
    detail: `generation ${count(status.generation)} · schema ${count(status.schema_version)}${pending ? ` (${pending} pending)` : ""} · spool obs ${count(spool.obs)} / drop ${drops} / overflow ${overflow}`,
    nextAction: nextAction(state, { elapsedMs, targetMs, errors, diffs: unexplained, causes, flipAction: override?.flipAction ?? null }),
    facts: { shadowState: shadow.state ?? null, generation: count(status.generation), schemaVersion: count(status.schema_version), pendingMigrations: pending,
      spool: { obs: count(spool.obs), drop: drops, overflow }, openDiffs: open.length, unexplainedDiffs: unexplained, gaps, pendingLosses: losses, active, cleanSince: shadow.clean_since ?? null },
  };
}

function registryItem(o: Override, defaultHours: number, now: number): SoakItem {
  const elapsedMs = o.startedAt !== null && now >= o.startedAt ? now - o.startedAt : 0;
  const targetMs = (o.targetHours ?? defaultHours) * HOUR;
  const causes = [o.errors ? plural(o.errors, "recorded error") : "", o.diffs ? plural(o.diffs, "recorded difference") : ""].filter(Boolean);
  const state = classify({ promoted: o.promoted, errors: o.errors + o.diffs, elapsedMs, targetMs });
  return {
    id: o.id, name: o.name, kind: "registry", state, targetMs, elapsedMs, errors: o.errors, diffs: o.diffs,
    detail: o.startedAt === null ? "no start time recorded" : `started ${new Date(o.startedAt).toISOString()}`,
    nextAction: nextAction(state, { elapsedMs, targetMs, errors: o.errors, diffs: o.diffs, causes, flipAction: o.flipAction }),
    facts: { startedAt: o.startedAt === null ? null : new Date(o.startedAt).toISOString() },
  };
}

const ID_RE = /^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$/;
function readRegistry(env: Env): { note: SourceNote; entries: Override[] } {
  const file = env.HIMMEL_SOAKS_FILE || join(env.HOME || homedir(), ".himmel", "state", "soaks.json");
  const none = (state: "absent" | "error", reason: string) => ({ note: { state, reason } as SourceNote, entries: [] as Override[] });
  let text: string;
  try {
    const fd = openSync(file, "r");
    try {
      const size = fstatSync(fd).size;
      if (size > REGISTRY_MAX_BYTES) return none("error", "soak registry is too large");
      const buf = Buffer.alloc(size);
      readSync(fd, buf, 0, size, 0);
      text = buf.toString("utf8");
    } finally { closeSync(fd); }
  } catch (e) {
    return (e as { code?: string })?.code === "ENOENT" ? none("absent", "no soak registry") : none("error", "soak registry unreadable");
  }
  let rows: unknown;
  try { rows = (JSON.parse(text) as { soaks?: unknown })?.soaks; } catch { return none("error", "soak registry is not JSON"); }
  if (!Array.isArray(rows)) return none("error", "soak registry has no soaks list");
  const byId = new Map<string, Override>();
  let skipped = 0;
  for (const r of rows as Record<string, unknown>[]) {
    const id = r && typeof r.id === "string" ? r.id : "";
    const started = typeof r?.startedAt === "string" ? Date.parse(r.startedAt) : NaN;
    const th = r?.targetHours;
    if (!ID_RE.test(id) || (th !== undefined && !(typeof th === "number" && Number.isFinite(th) && th > 0 && th <= 24 * 365))) { skipped++; continue; }
    byId.set(id, {
      id, name: typeof r.name === "string" && r.name ? r.name.slice(0, 80) : id, startedAt: Number.isFinite(started) ? started : null,
      targetHours: typeof th === "number" ? th : null, errors: count(r.errors), diffs: count(r.diffs), promoted: r.promoted === true,
      flipAction: typeof r.flipAction === "string" && r.flipAction ? r.flipAction.slice(0, 200) : null,
    });
  }
  return { note: { state: "ok", ...(skipped ? { skipped } : {}) }, entries: [...byId.values()] };
}

export function spawnStateCli(cli: string, env: Env, timeoutMs = CLI_TIMEOUT_MS): StateRun {
  return (verb) => new Promise((resolve) => {
    let out = "", done = false;
    const child = spawn("node", [cli, verb, "--json"], { env: env as NodeJS.ProcessEnv, detached: true, stdio: ["ignore", "pipe", "ignore"] });
    const finish = (r: Awaited<ReturnType<StateRun>>) => { if (!done) { done = true; clearTimeout(timer); resolve(r); } };
    const timer = setTimeout(() => { try { process.kill(-child.pid!, "SIGKILL"); } catch { } finish({ state: "error", reason: `${verb} timed out` }); }, timeoutMs);
    child.stdout.on("data", (d) => { out += d; });
    child.on("error", () => finish({ state: "error", reason: "the state CLI failed to start" }));
    child.on("close", (rc) => {
      if (rc !== 0) return finish({ state: "error", reason: `${verb} exited ${rc}` });
      if (!out.trim()) return finish({ state: "absent" });
      try { finish({ state: "ok", json: JSON.parse(out) }); } catch { finish({ state: "error", reason: `${verb} printed no JSON` }); }
    });
  });
}

export async function readSoaks(env: Env, run: StateRun, now = Date.now()): Promise<SoakFeed> {
  const defaultHours = targetHours(env);
  const reg = readRegistry(env);
  const [st, sh] = await Promise.all([run("status"), run("shadow-status")]);
  const items: SoakItem[] = [];
  const override = reg.entries.find((e) => e.id === STATE_ID);
  let stateDb: SourceNote;
  if (st.state === "ok" && sh.state === "ok") {
    if (st.json.enabled === false || sh.json.state === "disabled") stateDb = { state: "absent", reason: "shadow rollout is disabled" };
    else { items.push(shadowItem(st.json, sh.json, override, defaultHours, now)); stateDb = { state: "ok" }; }
  } else if (st.state === "error" || sh.state === "error") {
    const reason = st.state === "error" ? st.reason : sh.state === "error" ? sh.reason : "unreadable";
    stateDb = { state: "error", reason };
    items.push({
      id: STATE_ID, name: override?.name || "himmel-state shadow rollout", kind: "shadow", state: "errored", targetMs: (override?.targetHours ?? defaultHours) * HOUR,
      elapsedMs: 0, errors: 1, diffs: 0, detail: reason, nextAction: `The state database could not be read (${reason}). Run \`himmel-state status\` to see why.`, facts: {},
    });
  } else stateDb = { state: "absent", reason: "no state database" };
  for (const e of reg.entries) if (e.id !== STATE_ID) items.push(registryItem(e, defaultHours, now));
  const n = (s: SoakState) => items.filter((i) => i.state === s).length;
  return {
    generatedAt: new Date(now).toISOString(), defaultTargetHours: defaultHours,
    summary: { total: items.length, erroredCount: n("errored"), readyToFlipCount: n("ready-to-flip"), runningCount: n("running"), promotedCount: n("promoted") },
    items, sources: { stateDb, registry: reg.note },
  };
}
