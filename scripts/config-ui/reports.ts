// reports.ts — the read side of the Morning report page: the dated morning-report-YYYY-MM-DD.md files that
// scripts/handover/generate-morning-briefing.sh writes under the handover root, parsed into blocks the page renders,
// plus the "so far" view (today's closed shifts, read live from shifts.jsonl; never a report and never saved).
import { existsSync, readdirSync, readFileSync, statSync } from "node:fs";
import { join } from "node:path";

type ShiftRow = { id: string; name: string; opened: string; closed: string; why: string; chiefs: { prs: number[] }[]; shipped?: number };
const MIN = 60_000;
const p2 = (n: number) => String(n).padStart(2, "0");
const zoneOf = (offMin: number) => `${offMin < 0 ? "-" : "+"}${p2(Math.floor(Math.abs(offMin) / 60))}:${p2(Math.abs(offMin) % 60)}`;
function iso(ms: number, offMin: number): string {
  const d = new Date(Math.floor(ms / MIN) * MIN + offMin * MIN);
  return `${d.getUTCFullYear()}-${p2(d.getUTCMonth() + 1)}-${p2(d.getUTCDate())}T${p2(d.getUTCHours())}:${p2(d.getUTCMinutes())}${zoneOf(offMin)}`;
}
export const shiftsFile = (env: Record<string, string | undefined>) => env.SHIFTS_FILE || join(env.HANDOVER_DIR || "", "shifts.jsonl");
function readShifts(file: string): ShiftRow[] {
  let text: string;
  try { text = readFileSync(file, "utf8"); } catch { return []; }
  const seen = new Map<string, ShiftRow>();
  for (const line of text.split("\n")) {
    try { const r = JSON.parse(line); if (r && typeof r.id === "string" && !seen.has(r.id)) seen.set(r.id, r); } catch { }
  }
  return [...seen.values()].sort((a, b) => Date.parse(a.opened) - Date.parse(b.opened));
}

export type Block = { t: "p"; text: string } | { t: "ul"; items: string[] } | { t: "table"; head: string[]; rows: string[][] } | { t: "code"; text: string };
export type Section = { title: string; blocks: Block[] };
export type ReportView =
  | { state: "ok"; day: string; bar: string[]; notes: string[]; sections: Section[]; writtenAt?: string; ageMin?: number }
  | { state: "none"; day: string };
export type ReportList = { days: string[]; newest: string | null; ageHours: number | null; today: string };
export type SoFar = { day: string; shifts: { id: string; name: string; opened: string; closed: string; why: string; chiefs: number; prs: number; shipped: number }[] };

const DAY_SHAPE = /^\d{4}-\d{2}-\d{2}$/;
export const DAY = { test: (s: string) => { const t = Date.parse(`${s}T00:00:00Z`); return DAY_SHAPE.test(s) && !Number.isNaN(t) && new Date(t).toISOString().slice(0, 10) === s; } };
const FILE = /^morning-report-(\d{4}-\d{2}-\d{2})\.md$/;

const cells = (line: string) => line.trim().replace(/^\||\|$/g, "").split("|").map((c) => c.trim());

export function parseReport(md: string, day: string): ReportView {
  const bar: string[] = [], notes: string[] = [], sections: Section[] = [];
  let cur: Section | null = null;
  let fence: string[] | null = null;
  let writtenAt: string | undefined;
  const lines = md.split(/\r?\n/);
  const push = (b: Block) => { if (cur) cur.blocks.push(b); };
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    if (fence) { if (/^```/.test(line)) { push({ t: "code", text: fence.join("\n") }); fence = null; } else fence.push(line); continue; }
    if (/^```/.test(line)) { fence = []; continue; }
    const h = /^(#{2,3}) (.*)$/.exec(line);
    if (h) { cur = { title: h[2].trim(), blocks: [] }; sections.push(cur); continue; }
    if (/^# /.test(line)) continue;
    if (!cur) {
      const q = /^> ?(.*)$/.exec(line);
      if (!q) continue;
      const t = q[1].trim();
      if (!t) continue;
      const w = /^Written: (\d{4}-\d\d-\d\dT\d\d:\d\d\S*)$/.exec(t);
      if (w && !Number.isNaN(Date.parse(w[1]))) writtenAt = w[1];
      else if (t.startsWith("⚠")) notes.push(t.replace(/^⚠️?\s*/, ""));
      else if (/^(The tiles|Day starts)/.test(t)) bar.push(t);
      continue;
    }
    if (/^\|/.test(line) && i + 1 < lines.length && /^\|[\s:|-]+\|?$/.test(lines[i + 1])) {
      const head = cells(line); const rows: string[][] = []; i += 2;
      while (i < lines.length && /^\|/.test(lines[i])) rows.push(cells(lines[i++]));
      i--; push({ t: "table", head, rows }); continue;
    }
    const bullet = /^(\s*)- (.*)$/.exec(line);
    if (bullet) {
      const last = cur.blocks.at(-1);
      if (last && last.t === "ul") last.items.push(bullet[2]); else push({ t: "ul", items: [bullet[2]] });
      continue;
    }
    if (line.trim() && !/^>/.test(line)) push({ t: "p", text: line.trim() });
  }
  return { state: "ok", day, bar, notes, sections, ...(writtenAt ? { writtenAt } : {}) };
}

export function listReports(dir: string, now: number, today: string): ReportList {
  let days: string[] = [];
  try { days = readdirSync(dir).map((f) => FILE.exec(f)?.[1]).filter((d): d is string => !!d && DAY.test(d)).sort().reverse(); } catch { }
  const newest = days[0] ?? null;
  let ageHours: number | null = null;
  if (newest) { try { ageHours = Math.round((now - statSync(join(dir, `morning-report-${newest}.md`)).mtimeMs) / 3_600_000); } catch { } }
  return { days, newest, ageHours, today };
}

export function readReport(dir: string, day: string, now = Date.now()): ReportView {
  if (!DAY.test(day)) return { state: "none", day };
  const file = join(dir, `morning-report-${day}.md`);
  if (!existsSync(file)) return { state: "none", day };
  try {
    const view = parseReport(readFileSync(file, "utf8"), day);
    if (view.state !== "ok") return view;
    const mtime = statSync(file).mtimeMs;
    const writtenAt = view.writtenAt ?? iso(mtime, -new Date(mtime).getTimezoneOffset());
    return { ...view, writtenAt, ageMin: Math.max(0, Math.floor((now - Date.parse(writtenAt)) / 60_000)) };
  } catch { return { state: "none", day }; }
}

export function soFar(shiftsFile: string, day: string, utc = false): SoFar {
  let rows: ShiftRow[] = [];
  try { rows = readShifts(shiftsFile); } catch { }
  const dayOf = (closed: string) => { const t = Date.parse(closed); return utc && !Number.isNaN(t) ? new Date(t).toISOString().slice(0, 10) : closed.slice(0, 10); };
  return { day, shifts: rows.filter((r) => dayOf(r.closed) === day).map((r) => {
    const prs = new Set(r.chiefs.flatMap((c) => c.prs)).size;
    return { id: r.id, name: r.name, opened: r.opened, closed: r.closed, why: r.why, chiefs: r.chiefs.length, prs, shipped: typeof r.shipped === "number" ? r.shipped : prs };
  }) };
}
