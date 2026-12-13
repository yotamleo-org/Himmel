#!/usr/bin/env bun
import { spawn, spawnSync } from "node:child_process";
import { appendFileSync, existsSync, linkSync, mkdirSync, readFileSync, renameSync, unlinkSync, writeFileSync } from "node:fs";
import { homedir, hostname } from "node:os";
import { dirname, join } from "node:path";

import cgroup from "../himmelctl/lib/cgroup.js";
import { CHROME_UNIT, defaultProbes, parsePsi, readGroupDetail, readSampleHistory, userServiceRoot, type GroupDetail, type Probes } from "../config-ui/station-pressure";

type Env = Record<string, string | undefined>;
export type Class = "chief" | "worker" | "unknown";
export type Group = Partial<GroupDetail> & { class?: Class };
export type Row = { ts: string; boot_id: string | null; psi: { memory?: { full?: number | null }; io?: unknown }; groups: Record<string, Group>; [k: string]: unknown };
export type Event = { ts: string; cause: string; unit: string; class?: string };
export type Abort = { unit: string; class: string; reason: string };
export type Options = { env: Env; probes?: Probes; notify?: (argv: string[]) => void; stopped?: string[]; journal?: (unit: string, since: string) => string | null };

const SOURCE = "sampler";
const INTERVAL_MS = 60_000;
const STOP_WINDOW_MS = 5_000;
const PRUNE_EVERY = 60;
const RUN_GAP_MS = 3 * INTERVAL_MS;
const DEDUP_MS = 10 * INTERVAL_MS;
const KEEP_DAYS = { samples: 14, events: 90 };

const home = (env: Env) => env.HOME || homedir();
const samplesFile = (env: Env) => env.HIMMEL_CGROUP_SAMPLES || join(home(env), ".himmel", "cgroup-samples.jsonl");
const eventsFile = (env: Env) => env.HIMMEL_CGROUP_EVENTS_LEDGER || join(home(env), ".himmel", "cgroup-events.jsonl");
const unitFile = (env: Env) => join(env.XDG_CONFIG_HOME || join(home(env), ".config"), "systemd", "user", "himmel-cgroup-sampler.service");

function readClasses(env: Env): Record<string, Class> {
  try {
    return JSON.parse(readFileSync(join(home(env), ".himmel", "state", "cgroup-warden", "classes.json"), "utf8"));
  } catch {
    return {};
  }
}

function layout(p: Probes) {
  const root = userServiceRoot(p);
  const app = `${root}/app.slice`;
  const agents = `${app}/app-t3code.slice/app-t3code-agents.slice`;
  const scopes: Array<{ unit: string; dir: string }> = [];
  for (const slice of p.listDir(agents) ?? []) {
    if (!/^app-t3code-agents-[\w-]+\.slice$/.test(slice)) continue;
    for (const unit of p.listDir(`${agents}/${slice}`) ?? []) if (/^t3code-[\w.-]+\.scope$/.test(unit)) scopes.push({ unit, dir: `${agents}/${slice}/${unit}` });
  }
  const chrome = (p.listDir(app) ?? []).filter((n) => CHROME_UNIT.test(n)).map((unit) => ({ unit, dir: `${app}/${unit}` }));
  const batch = `${root}/himmel.slice/himmel-batch.slice`;
  const fixed = [
    ...["plasma-kwin_wayland.service", "plasma-kwin_x11.service"].map((unit) => ({ unit, dir: `${root}/session.slice/${unit}` })),
    { unit: "app-t3code.slice", dir: `${app}/app-t3code.slice` },
    { unit: "app-t3code-agents.slice", dir: agents },
    { unit: "himmel-batch.slice", dir: batch },
    { unit: "himmel-ui.service", dir: `${app}/himmel-ui.service` },
    { unit: "cronie.service", dir: "/sys/fs/cgroup/system.slice/cronie.service" },
  ];
  return { fixed: fixed.concat(chrome), scopes, batch };
}

function holdsRunner(p: Probes, dir: string): boolean {
  return (p.readText(`${dir}/cgroup.procs`) ?? "").split("\n").filter(Boolean).some((pid) => {
    const argv = (p.readText(`/proc/${pid}/cmdline`) ?? "").split("\0").filter(Boolean);
    const script = /(^|\/)(ba)?sh$/.test(argv[0] ?? "") ? argv.slice(1).find((a) => !a.startsWith("-")) : argv[0];
    return /(^|\/)run-shell-tests\.sh$/.test(script ?? "");
  });
}

export function collectSample(p: Probes, classes: Record<string, Class>, before: string[]): Row & { batch_capped: boolean; counts: Record<string, number> } {
  const { fixed, scopes, batch } = layout(p);
  const groups: Record<string, Group> = {};
  for (const { unit, dir } of fixed) {
    const g = readGroupDetail(p, dir);
    if (g) groups[unit] = g;
  }
  const counts = { capped: 0, protected: 0, unknown: 0, runner_scopes: 0, batch_suite_units: 0, stopped_workers: 0 };
  for (const { unit, dir } of scopes) {
    const g = readGroupDetail(p, dir);
    if (!g) continue;
    const cls: Class = classes[unit] === "chief" || classes[unit] === "worker" ? classes[unit] : "unknown";
    groups[unit] = { class: cls, ...g };
    if (g.capped) counts.capped++;
    if ((g.low ?? 0) > 0) counts.protected++;
    if (cls === "unknown") counts.unknown++;
    if (holdsRunner(p, dir)) counts.runner_scopes++;
  }
  counts.batch_suite_units = (p.listDir(batch) ?? []).filter((n) => n.startsWith("himmel-batch-suite-")).length;
  const live = new Set(scopes.map((s) => s.unit));
  counts.stopped_workers = before.filter((u) => !live.has(u) && classes[u] !== "chief").length;
  const psi = (kind: string) => {
    const parsed = parsePsi(p.readText(`/proc/pressure/${kind}`));
    return { some: parsed?.some?.avg10 ?? null, full: parsed?.full?.avg10 ?? null };
  };
  return {
    v: 1,
    ts: new Date(p.now()).toISOString(),
    host: hostname(),
    source: SOURCE,
    kind: "cgroup-sample",
    boot_id: p.readText("/proc/sys/kernel/random/boot_id")?.trim() ?? null,
    psi: { memory: psi("memory"), io: psi("io") },
    batch_capped: groups["himmel-batch.slice"]?.capped === true,
    groups,
    counts,
  };
}

const watched = (unit: string, cls: string | undefined) => cls === "chief" || CHROME_UNIT.test(unit) || /^plasma-kwin_/.test(unit) || unit === "himmel-ui.service";

export function abortSignals(history: Row[], cur: Row, events: Event[], recent: Event[], journal: (unit: string, since: string) => string | null = () => ""): Abort[] {
  const prev = history[history.length - 1];
  const out = new Map<string, Abort>();
  const add = (a: Abort) => {
    if (!recent.some((r) => r.cause === "abort" && r.unit === a.unit && Date.parse(cur.ts) - Date.parse(r.ts) < DEDUP_MS)) out.set(a.unit, a);
  };
  for (const [unit, g] of Object.entries(cur.groups)) {
    if (watched(unit, g.class) && (cgroup.groupDelta(prev, cur, unit, "oom_kill") ?? 0) > 0) add({ unit, class: g.class ?? "unknown", reason: `oom_kill on ${unit}` });
  }
  for (const [unit, g] of prev && prev.boot_id === cur.boot_id ? Object.entries(prev.groups) : []) {
    if (!watched(unit, g.class) || cur.groups[unit]?.cgroup_id === g.cgroup_id) continue;
    const log = journal(unit, prev.ts);
    if (log === null) add({ unit, class: g.class ?? "unknown", reason: `${unit} is gone and its journal cannot be read` });
    else if (log.includes("killed by the OOM killer")) add({ unit, class: g.class ?? "unknown", reason: `oom_kill on ${unit}` });
  }
  const since = (prev ? Date.parse(prev.ts) : Date.parse(cur.ts) - INTERVAL_MS) - 1000;
  for (const e of events) {
    if (e.cause === "cgroup-oom" && Date.parse(e.ts) > since && watched(e.unit, e.class)) add({ unit: e.unit, class: e.class ?? "unknown", reason: `cgroup-oom for ${e.unit}` });
  }
  const { psi_full_avg10: limit, psi_samples: need } = cgroup.loadValues().class_values.gate;
  const rows = history.concat([cur]);
  let run = 0;
  for (let i = rows.length - 1; i >= 0; i--) {
    const newer = rows[i + 1];
    if ((rows[i].psi.memory?.full ?? 0) <= limit) break;
    if (newer && (newer.boot_id !== rows[i].boot_id || Date.parse(newer.ts) - Date.parse(rows[i].ts) > RUN_GAP_MS)) break;
    run++;
  }
  if (run === need) add({ unit: "station", class: "unknown", reason: `PSI memory full avg10 above ${limit}% for ${need} samples` });
  return [...out.values()];
}

export const telegramArgv = (text: string): string[] => ["reply", "operator", text];

function sendTelegram(argv: string[]) {
  const child = spawn(process.execPath, [join(import.meta.dir, "..", "telegram", "chief-route.ts"), ...argv], { stdio: ["ignore", "ignore", "inherit"] });
  child.on("error", (e) => console.error(`cgroup-sampler: Telegram line not sent: ${e.message}`));
  child.on("exit", (code) => { if (code !== 0) console.error(`cgroup-sampler: Telegram line not sent: chief-route exit ${code}`); });
}

function append(path: string, row: unknown) {
  mkdirSync(dirname(path), { recursive: true });
  appendFileSync(path, `${JSON.stringify(row)}\n`);
}

const rowsOf = (path: string) => readFileSync(path, "utf8").split("\n").filter(Boolean);
const joined = (rows: string[]) => rows.map((l) => `${l}\n`).join("");
const identity = (line: string) => {
  try {
    const { reviewed, ...row } = JSON.parse(line);
    return JSON.stringify(row);
  } catch {
    return line;
  }
};

export function prune(env: Env, now: number, settle: () => void = () => Bun.sleepSync(1000)) {
  for (const [path, days] of [[samplesFile(env), KEEP_DAYS.samples], [eventsFile(env), KEEP_DAYS.events]] as const) {
    if (!existsSync(path)) continue;
    const old = `${path}.old`;
    const expired = (l: string) => {
      try { return Date.parse(JSON.parse(l).ts) < now - days * 86_400_000; } catch { return false; }
    };
    const carry = () => {
      const have = new Set(rowsOf(path).map(identity));
      const lost = rowsOf(old).filter((l) => !have.has(identity(l)) && !expired(l));
      if (!lost.length) return;
      appendFileSync(path, (readFileSync(path, "utf8").endsWith("\n") ? "" : "\n") + joined(lost));
    };
    if (existsSync(old)) carry();
    const all = rowsOf(path);
    const kept = all.filter((l) => !expired(l));
    if (kept.length === all.length) continue;
    const tmp = `${path}.${process.pid}.tmp`;
    writeFileSync(tmp, joined(kept));
    if (existsSync(old)) unlinkSync(old);
    linkSync(path, old);
    renameSync(tmp, path);
    settle();
    carry();
  }
}

function readJournal(unit: string, since: string): string | null {
  const from = `@${Math.floor(Date.parse(since) / 1000)}`;
  const r = spawnSync("journalctl", ["--user", `--unit=${unit}`, `--since=${from}`, "--output=cat", "--no-pager"], { encoding: "utf8", timeout: 5000 });
  return r.status === 0 ? r.stdout : null;
}

export function tick(o: Options): Row {
  const p = o.probes ?? defaultProbes();
  const history = readSampleHistory<Row>(samplesFile(o.env), cgroup.loadValues().class_values.gate.psi_samples);
  const row = collectSample(p, readClasses(o.env), o.stopped ?? []);
  append(samplesFile(o.env), row);
  const events: Event[] = cgroup.readJsonl(eventsFile(o.env));
  for (const a of abortSignals(history, row, events, events.filter((e) => e.cause === "abort"), o.journal ?? readJournal)) {
    append(eventsFile(o.env), { v: 1, ts: row.ts, host: hostname(), source: SOURCE, kind: "cgroup-event", unit: a.unit, class: a.class, cause: "abort", reason: a.reason });
    (o.notify ?? sendTelegram)(telegramArgv(`cgroup ABORT: ${a.reason}. Run himmelctl cgroup gate --stage 1a and the rollback block it prints.`));
  }
  return row;
}

export async function main(o: { env: Env; once?: boolean }): Promise<number> {
  if (!existsSync(unitFile(o.env))) {
    console.error(`cgroup-sampler: not armed (${unitFile(o.env)} is missing): nothing sampled`);
    return 0;
  }
  for (let n = 0; ; n++) {
    try {
      if (n % PRUNE_EVERY === 0) prune(o.env, Date.now());
      const before = layout(defaultProbes()).scopes.map((s) => s.unit);
      await Bun.sleep(o.once || n === 0 ? 0 : STOP_WINDOW_MS);
      tick({ env: o.env, stopped: before });
    } catch (e) {
      console.error(`cgroup-sampler: sample failed: ${e instanceof Error ? e.message : e}`);
    }
    if (o.once) return 0;
    await Bun.sleep(INTERVAL_MS - STOP_WINDOW_MS);
  }
}

if (import.meta.main) process.exit(await main({ env: process.env, once: process.argv.includes("--once") }));
