// ticket-estimate.ts: what a running ticket will probably use, written down once, and how often that was right. The hourly station
// job runs it after the use per ticket is collected. Rules and limits: docs/internals/usage-records.md, "Estimates".
import { execFileSync } from "node:child_process";
import { appendFileSync, existsSync, readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { mirroredProjects } from "./projects";
import { bucketOf, mirrorEntry } from "./roadmap";
import { collectTicketUse, readTicketUse, useFile, type TicketUse } from "./ticket-use";
import { settingsEnv } from "./tracker-sources";

type Env = Record<string, string | undefined>;
type Range = [low: number, middle: number, high: number];
export type Closing = { at: string; outcome: "done" | "dropped" };
export type Work = TicketUse & { ticket: string; closing: Closing | null };
/** at is the moment the estimate speaks for, written the moment it was stored; they are far apart only for work from before the first run. */
export type Estimate = { kind: "estimate"; ticket: string; at: string; written: string; basis: number; usd: Range; hours: Range };
export type Result = { kind: "result"; ticket: string; at: string; outcome: Closing["outcome"] | "reopened"; usd: number; hours: number; unpriced: number };
export type Rate = { right: number; below: number; above: number; of: number };
export type HitRate = { usd: Rate; hours: Rate; dropped: number; days: number };

const BASIS = 30, LEAST = 20, LOW = 0.06, HIGH = 0.94, DAYS = 30;
export const estimateFile = (env: Env) => join(dirname(useFile(env)), "ticket-estimates.jsonl");

/** Tickets that one merge names together are one piece of work under the first; a ticket that also stands first somewhere keeps its own. */
export function leadsOf(subjects: string[]): (ticket: string) => string {
  const named = subjects.map((s) => [...s.matchAll(/\[([A-Z][A-Z0-9]*-\d+)\]/g)].map((m) => m[1])).filter((k) => k.length);
  const first = new Set(named.map((k) => k[0])), lead = new Map<string, string>();
  for (const [head, ...rest] of named) for (const k of rest) if (!first.has(k)) lead.set(k, head);
  return (ticket) => lead.get(ticket) ?? ticket;
}

function closingsOf(env: Env, tickets: Iterable<string>): Map<string, Closing> {
  const dirs = new Map(mirroredProjects(env).map((p) => [p.key, p.dir]));
  const out = new Map<string, Closing>();
  for (const ticket of tickets) {
    const project = ticket.slice(0, ticket.lastIndexOf("-")), file = join(dirs.get(project) ?? "", `${ticket}.md`);
    if (!dirs.has(project) || !existsSync(file)) continue;
    const { head, parsed } = mirrorEntry(file, project);
    const at = Date.parse(/^resolved: "([^"]+)"/m.exec(head)?.[1] ?? ""), bucket = parsed ? bucketOf(parsed) : "todo";
    if (Number.isFinite(at) && (bucket === "done" || bucket === "wont")) out.set(ticket, { at: new Date(at).toISOString(), outcome: bucket === "done" ? "done" : "dropped" });
  }
  return out;
}

const pick = (sorted: number[], share: number) => sorted[Math.min(sorted.length - 1, Math.floor(sorted.length * share))];
const tidy = (n: number) => Math.round(n * 100) / 100;
function rangeOf(values: number[]): Range {
  const sorted = [...values].sort((a, b) => a - b);
  return [tidy(pick(sorted, LOW)), tidy(pick(sorted, 0.5)), tidy(pick(sorted, HIGH))];
}

/** From the last finished work before `at` only. null = too few of them. */
export function estimateAt(at: string, works: Work[]): Pick<Estimate, "basis" | "usd" | "hours"> | null {
  const past = works.filter((w) => w.reached && w.closing?.outcome === "done" && w.closing.at < at)
    .sort((a, b) => (a.closing!.at < b.closing!.at ? -1 : 1)).slice(-BASIS);
  return past.length < LEAST ? null : { basis: past.length, usd: rangeOf(past.map((w) => w.usd)), hours: rangeOf(past.map((w) => w.hours)) };
}

export function readEstimates(env: Env): { estimates: Map<string, Estimate>; results: Map<string, Result> } {
  const estimates = new Map<string, Estimate>(), results = new Map<string, Result>();
  if (!existsSync(estimateFile(env))) return { estimates, results };
  for (const line of readFileSync(estimateFile(env), "utf8").split("\n").filter(Boolean)) {
    const row = JSON.parse(line) as Estimate | Result;
    if (row.kind === "result") results.set(row.ticket, row);
    else if (!estimates.has(row.ticket)) estimates.set(row.ticket, row);
  }
  return { estimates, results };
}

/** tooFew counts the running tickets that got no estimate because fewer than 20 were finished before them. Work on a ticket that was closed before its first dollar is no running ticket. */
export function writeEstimates(env: Env, works: Work[], now = Date.now()): { lines: number; tooFew: number } {
  const { estimates, results } = readEstimates(env), rows: (Estimate | Result)[] = [];
  let tooFew = 0;
  for (const w of works) {
    const known = estimates.has(w.ticket);
    if (!w.reached || (!known && w.closing && w.closing.at < w.reached)) continue;
    const found = known ? null : estimateAt(w.reached, works);
    if (found) rows.push({ kind: "estimate", ticket: w.ticket, at: w.reached, written: new Date(now).toISOString(), ...found });
    if (!found && !known) {
      if (!w.closing) tooFew += 1;
      continue;
    }
    const last = results.get(w.ticket), real = { usd: tidy(w.usd), hours: tidy(w.hours), unpriced: w.unpriced };
    if (w.closing && (last?.at !== w.closing.at || last.outcome !== w.closing.outcome)) rows.push({ kind: "result", ticket: w.ticket, ...w.closing, ...real });
    if (!w.closing && last && last.outcome !== "reopened") rows.push({ kind: "result", ticket: w.ticket, at: new Date(now).toISOString(), outcome: "reopened", ...real });
  }
  if (rows.length) appendFileSync(estimateFile(env), rows.map((r) => `${JSON.stringify(r)}\n`).join(""));
  return { lines: rows.length, tooFew };
}

/** Work with a turn that has no price is left out of the dollars: its real sum is not known. */
export function hitRate(env: Env, now = Date.now()): HitRate {
  const { estimates, results } = readEstimates(env), since = new Date(now - DAYS * 86_400_000).toISOString();
  const rate = (): Rate => ({ right: 0, below: 0, above: 0, of: 0 });
  const out: HitRate = { usd: rate(), hours: rate(), dropped: 0, days: DAYS };
  const count = (to: Rate, real: number, [low, , high]: Range) => { to.of += 1; to[real < low ? "below" : real > high ? "above" : "right"] += 1; };
  for (const r of results.values()) {
    const e = estimates.get(r.ticket);
    if (!e || r.at < since || r.outcome === "reopened") continue;
    if (r.outcome === "dropped") { out.dropped += 1; continue; }
    if (!r.unpriced) count(out.usd, r.usd, e.usd);
    count(out.hours, r.hours, e.hours);
  }
  return out;
}

export function readWorks(env: Env, root: string): Work[] {
  const subjects = execFileSync("git", ["-C", root, "log", "--first-parent", "--since=90 days ago", "--format=%s", "HEAD"], { encoding: "utf8", maxBuffer: 64 * 1024 * 1024 }).split("\n");
  const use = readTicketUse(env, leadsOf(subjects))?.tickets ?? new Map<string, TicketUse>();
  const closings = closingsOf(env, use.keys());
  return [...use].map(([ticket, u]) => ({ ticket, ...u, closing: closings.get(ticket) ?? null }));
}

const said = (name: string, r: Rate) => `${name}: ${r.right} of ${r.of} inside the first range, ${r.below} below, ${r.above} above`;

if (import.meta.main) {
  const root = join(import.meta.dir, "..", ".."), env = settingsEnv(root, process.env), at = process.argv.indexOf("--budget-seconds");
  const r = collectTicketUse(env, at < 0 ? Infinity : Number(process.argv[at + 1]) * 1000);
  if (r.state !== "ok") console.log(r.state === "nostore" ? "no T3 Code store on this computer" : `filling, closed up to ${r.until}; estimates follow when it is full`);
  else {
    const { lines, tooFew } = writeEstimates(env, readWorks(env, root)), h = hitRate(env);
    console.log(`${lines} new lines${tooFew ? `; ${tooFew} running tickets have no estimate, because fewer than ${LEAST} tickets were finished before them` : ""}; last ${h.days} days, ${said("dollars", h.usd)}; ${said("hours", h.hours)}; ${h.dropped} dropped`);
  }
}
