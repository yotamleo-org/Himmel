// shift.ts — the shift helper: the one place that decides when a fleet shift opens and closes, writes
// shifts.jsonl, and works out each chief's span and the PRs credited to it. The Shift page and the Morning
// report both read what it writes and never append themselves.
//
// Contract:
//  - opened and closed are ISO-8601 with a zone offset, to the minute; the zone is fixed when the shift opens.
//  - windows are half-open, [opened, closed): a PR merged at the close minute belongs to the next shift. An open shift uses now.
//  - one writer under a lock (lock.ts's link(2) lock beside the file); appends are idempotent on id.
//  - fleet-wide: a queue lock in any bucket (roadmap, voice) keeps the shift open, and a chief in any bucket opens it.
//  - the close time is the last lock release, declared once idleMin minutes pass with nothing held, never idleMin later.
//  - one span function: first LIVE to last WRAPPED/HALTED; a doc with no LIVE starts at its predecessor's end, marked approx.
//
import { appendFileSync, mkdirSync, readFileSync, readdirSync, renameSync, statSync, writeFileSync } from "node:fs";
import { basename, dirname, join, relative, sep } from "node:path";
import { execFile } from "node:child_process";
import { findDoc, readBoardFile } from "./agui/board";
import { acquireLock } from "./lock";
import type { Owed, OwedItem } from "./board";
import type { StatusModel } from "./status-types";
import type { T3Tree } from "./agui-web/src/fleet-model";
import { REDACTED } from "../himmelctl/lib/redact.js";

export type Opts = { idleMin: number; cuts: string[]; minHours: number };
export const DEFAULTS: Opts = { idleMin: 60, cuts: ["08:00", "20:00"], minHours: 4 };

export type Lock = { bucket: string; role: "chief" | "worker"; doc: string; at: number };
export type Obs = { now: number; locks: Lock[]; lastEnd: number | null; chiefLiveAt: number | null };
export type Open = { opened: number; lastHeld: number; buckets: string[]; offsetMin: number };
export type State = { open: Open | null; closedAt: number | null; at?: number };
export type Span = { name: string; bucket: string; start: number; end: number | null; approx: boolean; exact?: boolean; unmarked?: boolean };
export type Gap = { pr: number; chiefs: [string, string] };
export type Chief = { name: string; bucket: string; span: { start: string; end: string | null; approx: boolean; open?: boolean }; prs: number[] };
export type Row = { id: string; name: "day" | "night"; opened: string; closed: string; why: "idle" | "cut"; zone: string; chiefs: Chief[]; buckets: string[]; gap: Gap[]; carried?: Carried[]; carriedUnread?: boolean; waiting?: WaitingSnap[]; shipped?: number; boards?: "file" | "built" };
export type WaitingSnap = { kind: string; ticket: string | null; title: string; chief: string; since: string | null };
export type Pr = { number: number; mergedAt: string; [k: string]: unknown };

const MIN = 60_000, DAY = 86_400_000;
const p2 = (n: number) => String(n).padStart(2, "0");

export const zoneOf = (offMin: number) => `${offMin < 0 ? "-" : "+"}${p2(Math.floor(Math.abs(offMin) / 60))}:${p2(Math.abs(offMin) % 60)}`;
export function iso(ms: number, offMin: number): string {
  const d = new Date(Math.floor(ms / MIN) * MIN + offMin * MIN);
  return `${d.getUTCFullYear()}-${p2(d.getUTCMonth() + 1)}-${p2(d.getUTCDate())}T${p2(d.getUTCHours())}:${p2(d.getUTCMinutes())}${zoneOf(offMin)}`;
}
const hm = (s: string) => { const [h, m] = s.split(":").map(Number); return h * 60 + m; };
const dayMinute = (ms: number, offMin: number) => (((Math.floor(ms / MIN) + offMin) % 1440) + 1440) % 1440;

export function nameOf(opened: number, offMin: number, o: Opts): "day" | "night" {
  const m = dayMinute(opened, offMin);
  return m >= hm(o.cuts[0]) && m < hm(o.cuts[1]) ? "day" : "night";
}

export function nextCut(opened: number, offMin: number, o: Opts): number {
  const from = opened + o.minHours * 60 * MIN;
  const dayStart = Math.floor((from + offMin * MIN) / DAY) * DAY - offMin * MIN;
  const cuts = o.cuts.map((c) => hm(c) * MIN).sort((a, b) => a - b);
  for (let d = 0; d < 3; d++) for (const c of cuts) if (dayStart + d * DAY + c >= from) return dayStart + d * DAY + c;
  return from;
}

const rowOf = (open: Open, closed: number, why: "idle" | "cut", o: Opts): Row => ({
  id: iso(open.opened, open.offsetMin), name: nameOf(open.opened, open.offsetMin, o), opened: iso(open.opened, open.offsetMin),
  closed: iso(closed, open.offsetMin), why, zone: zoneOf(open.offsetMin), chiefs: [], buckets: [...open.buckets].sort(), gap: [],
});

export function step(st: State, obs: Obs, o: Opts, offMin: number): { state: State; closed?: Row } {
  const { now } = obs;
  const held = obs.locks.length > 0;
  const seen = obs.locks.map((l) => l.bucket);
  let open = st.open;
  if (!open) {
    if (obs.chiefLiveAt === null) return { state: st };
    const opened = Math.max(obs.chiefLiveAt, st.closedAt ?? 0);
    open = { opened, lastHeld: held ? now : opened, buckets: [], offsetMin: offMin };
  }
  const buckets = [...new Set([...open.buckets, ...seen])];
  const lastHeld = held ? now : Math.max(open.lastHeld, Math.min(obs.lastEnd ?? 0, now));
  open = { ...open, buckets, lastHeld };
  const idleMs = o.idleMin * MIN;
  const cutAt = nextCut(open.opened, open.offsetMin, o);
  const idleDue = !held && now - lastHeld >= idleMs;
  if (idleDue && (now < cutAt || lastHeld + idleMs <= cutAt)) return { state: { open: null, closedAt: lastHeld }, closed: rowOf(open, lastHeld, "idle", o) };
  if (now >= cutAt) return { state: held ? { open: { ...open, opened: cutAt, offsetMin: offMin }, closedAt: st.closedAt } : { open: null, closedAt: cutAt }, closed: rowOf(open, cutAt, "cut", o) };
  return { state: { open, closedAt: st.closedAt } };
}

export function mergedIn<T extends Pr>(prs: T[], opened: number, closed: number | null, now: number): T[] {
  return prs.filter((p) => { const t = Date.parse(p.mergedAt); return t >= opened && (closed === null ? t <= now : t < closed); });
}

type Doc = { name: string; bucket: string; text: string };
const PRED = /successor to `?([^\s`]+?)(?:\.md)?`?[\s(]/;

export function chiefSpans(docs: Doc[], offMin: number, held?: Set<string>): Span[] {
  const stamped = docs.flatMap((d) => {
    const date = /(\d{4})-(\d{2})-(\d{2})/.exec(d.name);
    if (!date) return [];
    const base = Date.UTC(Number(date[1]), Number(date[2]) - 1, Number(date[3])) - offMin * MIN;
    let add = 0, prev = -1;
    const marks: { at: number; mark: string }[] = [];
    for (const m of d.text.matchAll(/^- (\d{2}):(\d{2}) (\S+)/gm)) {
      const mins = Number(m[1]) * 60 + Number(m[2]);
      if (mins < prev) add++;
      prev = mins;
      marks.push({ at: base + add * DAY + mins * MIN, mark: m[3].replace(/[^A-Za-z-]/g, "") });
    }
    const markedEnd = marks.filter((m) => m.mark === "WRAPPED" || m.mark === "HALTED").at(-1)?.at;
    return [{ d, marks, markedEnd, pred: PRED.exec(d.text)?.[1] ?? null }];
  });
  const ends = new Map<string, number | null>();
  for (const s of stamped) ends.set(s.d.name, s.markedEnd ?? (held && !held.has(s.d.name) ? s.marks.at(-1)?.at ?? null : null));
  const out: Span[] = [];
  for (const s of stamped) {
    const live = s.marks.find((m) => m.mark === "LIVE")?.at;
    const predEnd = s.pred ? ends.get(s.pred) ?? null : null;
    const start = live ?? predEnd ?? s.marks[0]?.at;
    if (start === undefined) continue;
    out.push({ name: s.d.name, bucket: s.d.bucket, start, end: ends.get(s.d.name) ?? null, approx: live === undefined, ...(s.markedEnd === undefined && { unmarked: true }) });
  }
  return out.sort((a, b) => a.start - b.start);
}

export type ActiveChief = { id: string; threadId: string | null; doc: string | null; registeredAt: number | null };

export function readActiveChief(env: Record<string, string | undefined>): ActiveChief | null {
  const dir = env.CP_STATE_DIR || (env.HOME ? join(env.HOME, ".himmel", "state", "cp") : "");
  if (!dir) return null;
  try {
    const reg = JSON.parse(readFileSync(join(dir, "chief-target.json"), "utf8"));
    if (!reg || reg.v !== 1 || !reg.chiefs || typeof reg.chiefs !== "object") return null;
    const at = (e: Record<string, unknown>) => { const t = Date.parse(String(e.registered_at ?? "")); return Number.isFinite(t) ? t : null; };
    const top = Object.entries(reg.chiefs as Record<string, Record<string, unknown>>)
      .filter(([, e]) => e && typeof e === "object" && e.state === "active")
      .sort(([, a], [, b]) => Number(b.primary === true) - Number(a.primary === true) || (at(b) ?? 0) - (at(a) ?? 0))[0];
    if (!top) return null;
    const [id, e] = top;
    return {
      id,
      threadId: typeof e.threadId === "string" && e.threadId ? e.threadId : null,
      doc: typeof e.doc === "string" && e.doc ? basename(e.doc).replace(/\.md$/, "") : null,
      registeredAt: at(e),
    };
  } catch { return null; }
}

export function applyActiveChief(spans: Span[], chief: ActiveChief | null): Span[] {
  if (!chief || chief.registeredAt === null) return spans;
  const at = chief.registeredAt;
  const own = (s: Span) => s.name === chief.id || s.name === chief.doc;
  const clamped = spans
    .filter((s) => own(s) || s.start < at)
    .map((s) => (own(s) || (s.end !== null && s.end + MIN <= at) ? s : { ...s, end: at, exact: true }));
  const mine = clamped.filter(own);
  const latest = mine.length ? mine.reduce((a, b) => (b.start > a.start ? b : a)) : null;
  const synthetic = (): Span[] => [...clamped.map((s) => (s === latest && s.end !== null && s.end + MIN > at ? { ...s, end: at, exact: true } : s)), { name: chief.id, bucket: "t3", start: at, end: null, approx: false }].sort((a, b) => a.start - b.start);
  if (!latest || (latest.end !== null && latest.end < at)) return synthetic();
  return clamped.map((s) => (s === latest ? { ...s, start: Math.min(s.start, at), end: null } : s));
}

export function attribute(spans: Span[], prs: Pr[], now: number): { perChief: Record<string, number[]>; gap: Gap[]; total: number } {
  const perChief: Record<string, number[]> = Object.fromEntries(spans.map((s) => [s.name, [] as number[]]));
  const gap: Gap[] = [];
  const bucketOf = new Map(spans.map((s) => [s.name, s.bucket]));
  for (const p of prs) {
    const t = Date.parse(p.mergedAt);
    const holders = spans.filter((s) => t >= s.start && t < (s.end ?? now) + (s.exact ? 0 : MIN));
    if (holders.length) { for (const h of holders) perChief[h.name].push(p.number); continue; }
    for (const b of new Set(bucketOf.values())) {
      const inB = spans.filter((s) => s.bucket === b);
      for (let i = 0; i + 1 < inB.length; i++) {
        const [a, c] = [inB[i], inB[i + 1]];
        if (a.end !== null && t >= a.end + MIN && t < c.start) { perChief[a.name].push(p.number); perChief[c.name].push(p.number); gap.push({ pr: p.number, chiefs: [a.name, c.name] }); }
      }
    }
  }
  return { perChief, gap, total: prs.length };
}

export function chiefsOf(spans: Span[], prs: Pr[], opened: number, closed: number | null, now: number, offMin: number): { chiefs: Chief[]; gap: Gap[]; shipped: number } {
  const end = closed ?? now;
  const inShift = spans.filter((s) => s.start < end && (s.end === null || s.end + MIN > opened));
  const a = attribute(inShift, mergedIn(prs, opened, closed, now), now);
  return {
    chiefs: inShift.map((s) => ({
      name: s.name, bucket: s.bucket, prs: a.perChief[s.name],
      span: { start: iso(Math.max(s.start, opened), offMin), end: s.end === null || (closed !== null && s.end >= closed) ? null : iso(s.end, offMin), approx: s.approx, ...((s.end === null || s.unmarked) && { open: true }) },
    })),
    gap: a.gap,
    shipped: a.total,
  };
}

export function readLocks(root: string): Lock[] {
  const dir = join(root, ".locks", "queue");
  let names: string[];
  try { names = readdirSync(dir).filter((n) => n.endsWith(".lock")); } catch { return []; }
  const out: Lock[] = [];
  for (const n of names) {
    try {
      const o = JSON.parse(readFileSync(join(dir, n, "owner.json"), "utf8"));
      const doc = String(o.handover ?? "");
      const parts = relative(root, doc).split(sep);
      const bucket = parts.length >= 3 && parts[0] !== ".." ? parts[1] : basename(dirname(doc));
      const at = Date.parse(o.heartbeat ?? o.started);
      out.push({ bucket, role: /-chief\.md$/.test(doc) ? "chief" : "worker", doc: basename(doc).replace(/\.md$/, ""), at: Number.isFinite(at) ? at : 0 });
    } catch { }
  }
  return out;
}

export const liveChiefs = (spans: Span[], locks: Lock[]): Span[] => spans.filter((s) => s.end === null && locks.some((l) => l.role === "chief" && l.doc === s.name));

export function readChiefDocs(root: string, since: number): Doc[] {
  const out: Doc[] = [];
  const walk = (dir: string, depth: number) => {
    let ents: import("node:fs").Dirent[];
    try { ents = readdirSync(dir, { withFileTypes: true }); } catch { return; }
    for (const e of ents) {
      const p = join(dir, e.name);
      if (e.isDirectory()) { if (depth < 2 && !e.name.startsWith(".") && e.name !== "archive") walk(p, depth + 1); continue; }
      if (!/-chief\.md$/.test(e.name)) continue;
      try { if (statSync(p).mtimeMs < since) continue; out.push({ name: e.name.replace(/\.md$/, ""), bucket: basename(dir), text: readFileSync(p, "utf8") }); } catch { }
    }
  };
  walk(root, 0);
  return out;
}

async function withLock<T>(file: string, fn: () => T): Promise<T> {
  const path = `${file}.lock`;
  for (const end = Date.now() + 15_000; ;) {
    const l = acquireLock(path);
    if (!("busy" in l)) { try { return fn(); } finally { l.release(); } }
    if (Date.now() > end) throw new Error(`shifts.jsonl is locked: ${l.busy}`);
    await Bun.sleep(15 + Math.random() * 25);
  }
}

export function readShifts(file: string): Row[] {
  let text: string;
  try { text = readFileSync(file, "utf8"); } catch { return []; }
  const seen = new Map<string, Row>();
  for (const line of text.split("\n")) {
    try { const r = JSON.parse(line); if (r && typeof r.id === "string" && !seen.has(r.id)) seen.set(r.id, r); } catch { }
  }
  return [...seen.values()].sort((a, b) => Date.parse(a.opened) - Date.parse(b.opened));
}

const appendRow = (file: string, row: Row): "added" | "exists" => {
  if (readShifts(file).some((r) => r.id === row.id)) return "exists";
  mkdirSync(dirname(file), { recursive: true });
  appendFileSync(file, JSON.stringify(row) + "\n");
  return "added";
};
export const appendShift = (file: string, row: Row) => withLock(file, () => appendRow(file, row));

export type Tick = { root: string; file: string; now: number; opts?: Opts; readOnly?: boolean; chief?: ActiveChief | null; merged: (fromMs: number, toMs: number) => Promise<Pr[] | null>; boards?: (locks: Lock[], spans: Span[]) => Promise<Live>; t3?: () => Promise<T3Tree | null | undefined> };
export type Snapshot = { state: State; spans: Span[]; locks: Lock[]; offsetMin: number };

const stateFile = (file: string) => `${file}.state.json`;
const readState = (file: string): State => {
  try { const s = JSON.parse(readFileSync(stateFile(file), "utf8")); if (s && typeof s === "object") return { open: s.open ?? null, closedAt: s.closedAt ?? null, at: typeof s.at === "number" ? s.at : undefined }; } catch { }
  return { open: null, closedAt: null };
};

export async function tick(t: Tick): Promise<Snapshot & { closed: Row[] }> {
  const o = t.opts ?? DEFAULTS;
  const offsetMin = -new Date(t.now).getTimezoneOffset();
  const locks = readLocks(t.root);
  const state0 = readState(t.file);
  const spans = chiefSpans(readChiefDocs(t.root, t.now - 3 * DAY), state0.open?.offsetMin ?? offsetMin, new Set(locks.filter((l) => l.role === "chief").map((l) => l.doc)));
  const credited = applyActiveChief(spans, t.chief ?? null);
  if (t.readOnly) return { state: state0, spans: credited, locks, offsetMin, closed: [] };
  const live = liveChiefs(spans, locks).map((s) => s.start);
  const ends = spans.map((s) => s.end).filter((e): e is number => e !== null);
  const obs: Obs = { now: t.now, locks, lastEnd: ends.length ? Math.max(...ends) : null, chiefLiveAt: live.length ? Math.min(...live) : null };
  const prs = await t.merged(state0.open?.opened ?? t.now - 3 * DAY, t.now + MIN);
  const live0 = await t.boards?.(locks, spans);
  const cutDue = step(state0, obs, o, offsetMin).closed?.why === "cut";
  const tree = cutDue && prs !== null ? await t.t3?.() : undefined;
  const rows0 = rowsOf(live0?.boards ?? [], [], tree);
  const carried = rows0.running.map((r): Carried => ({ ticket: r.ticket, title: r.title, stage: r.stage, pr: r.pr, url: r.url }));
  const waiting = rows0.waiting.map((w): WaitingSnap => ({ kind: w.kind, ticket: w.ticket, title: w.title, chief: w.chief, since: w.since }));
  return withLock(t.file, () => {
    let st = readState(t.file);
    const closed: Row[] = [];
    if (st.at !== undefined && t.now < st.at) return { state: st, spans: credited, locks, offsetMin, closed };
    for (let i = 0; i < 8; i++) {
      const r = step(st, obs, o, offsetMin);
      if (r.closed && (prs === null || (r.closed.why === "cut" && !cutDue))) return { state: st, spans: credited, locks, offsetMin, closed };
      st = r.state;
      if (!r.closed) break;
      const off = (r.closed.zone[0] === "-" ? -1 : 1) * (Number(r.closed.zone.slice(1, 3)) * 60 + Number(r.closed.zone.slice(4, 6)));
      const full = { ...r.closed, ...(live0?.from ? { boards: live0.from } : {}), carried: r.closed.why === "cut" ? carried : [], waiting: r.closed.why === "cut" ? waiting : [], ...(r.closed.why === "cut" && tree === null ? { carriedUnread: true } : {}), ...chiefsOf(credited, prs ?? [], Date.parse(r.closed.opened), Date.parse(r.closed.closed), t.now, off) };
      appendRow(t.file, full);
      closed.push(full);
    }
    mkdirSync(dirname(t.file), { recursive: true });
    const tmp = `${stateFile(t.file)}.${process.pid}.tmp`;
    writeFileSync(tmp, JSON.stringify({ ...st, at: t.now }));
    renameSync(tmp, stateFile(t.file));
    return { state: st, spans: credited, locks, offsetMin, closed };
  });
}

export const shiftsFile = (env: Record<string, string | undefined>) => env.SHIFTS_FILE || join(env.HANDOVER_DIR || "", "shifts.jsonl");

export const MERGED_LIMIT = 200;
const utc = (ms: number) => new Date(Math.floor(ms / MIN) * MIN).toISOString().replace(".000Z", "Z");
const readPage = (env: Record<string, string | undefined>, cwd: string, from: number, to: number): Promise<Pr[] | null> => {
  return new Promise((done) => {
    execFile(env.GH_CMD || "gh", ["pr", "list", "--state", "merged", "--search", `merged:${utc(from)}..${utc(to)}`, "--limit", String(MERGED_LIMIT), "--json", "number,title,mergedAt,headRefName,url"],
      { cwd, env: env as NodeJS.ProcessEnv, timeout: 20_000, maxBuffer: 16 * 1024 * 1024 }, (err, out) => {
        try { const j = err ? null : JSON.parse(String(out)); done(Array.isArray(j) ? j.filter((p) => p && typeof p.number === "number" && typeof p.mergedAt === "string") : null); } catch { done(null); }
      });
  });
};

export async function readMerged(env: Record<string, string | undefined>, cwd: string, from: number, to: number): Promise<Pr[] | null> {
  const page = await readPage(env, cwd, from, to);
  if (page === null || page.length < MERGED_LIMIT) return page;
  if (to - from <= 2 * MIN) return null;
  const mid = from + Math.floor((to - from) / 2);
  const lo = await readMerged(env, cwd, from, mid), hi = await readMerged(env, cwd, mid, to);
  return lo === null || hi === null ? null : [...new Map([...lo, ...hi].map((p) => [p.number, p])).values()];
}

type Leg = { worker: string; ticket?: string | null; goal?: string | null; description?: string | null; state?: string; stage?: string; stages?: Record<string, string | null>; pr?: { number?: number | null; url?: string | null } | null };
type Need = { worker: string; verb?: string; action?: string; detail?: string; since?: string | null };
export type Board = { console?: { name?: string }; workers?: Leg[]; needs_you?: Need[] };
export type Waiting = { kind: string; ticket: string | null; title: string; detail: string; action: string; since: string | null; pr: number | null; chief: string };
export type Running = { ticket: string | null; title: string; stage: "building" | "in review" | "running"; since: string | null; pr: number | null; url?: string | null };
export type Carried = { ticket: string | null; title: string; stage: string; pr: number | null; url?: string | null };
export type View = {
  state: "open" | "idle" | "none";
  shift: { id: string; name: string; opened: string; closed: string | null; why: string | null; zone: string; nextCut: string | null; minutes: number } | null;
  chiefs: Chief[]; buckets: string[];
  mergedUnread: boolean;
  boardMissing: string[]; boardError: { chief: string; error: string }[];
  waiting: Waiting[]; running: Running[]; shipped: { number: number; title: string; mergedAt: string; chief: string | null; url?: string | null }[]; carried: Carried[]; gap: Gap[];
  owedUnread?: string | null;
  t3Unread?: boolean;
  carriedUnread?: boolean;
  t3At?: number;
  pager: { prev: string | null; next: string | null };
  last: { id: string; name: string; opened: string; closed: string; chiefs: number; shipped: number | null } | null;
};

const prOf = (l?: Leg) => (typeof l?.pr?.number === "number" ? l.pr.number : null);
const titleOf = (l?: Leg) => String(l?.goal || l?.description || "").slice(0, 200);

const PLAIN_ASK: Record<OwedItem["source"], [kind: string, action: string]> = {
  "unsigned spec": ["spec", "Sign the spec, or rule on its findings"],
  "operator-critical finding": ["finding", "Rule on each open finding"],
  handoff: ["question", "Answer it"],
  "owed ledger": ["to do", "Do what it asks"],
  "pool hold": ["hold", "Check that the hold is still right"],
  "chief doc": ["note", "Act on what it names"],
  "owed undelivered": ["message", "Read it"],
  "unclosed worker": ["worker", "Close it"],
};
const RECORD_FILE = /[\w./-]*(?:critic|verdict|handoff|owed)[\w./-]*\.(?:md|txt|jsonl?)\b/gi;
function plainAsk(i: OwedItem): { kind: string; title: string; action: string } {
  const [kind, action] = PLAIN_ASK[i.source];
  const said = i.source === "chief doc" ? i.ctx.replace(new RegExp(`^${i.key}\\b`), "") : i.title;
  const title = said.replace(/`/g, "").replace(RECORD_FILE, "").replace(/\b[a-zA-Z]-?\d+ \((?:ask|proof|step)\)/g, "")
    .replace(/\((?:see|in|per)?\s*\)/gi, "").replace(/\s+([,.;:?!)])/g, "$1").replace(/\s{2,}/g, " ").replace(/^[\s:;,.–—-]+|[\s:;,–—-]+$/g, "");
  return { kind, title: title || `A ${kind} with no title`, action: i.act === "run the proof" ? "Run the proof" : action };
}

function t3Running(tree: T3Tree, seen: Running[]): Running[] {
  const keys = new Set(seen.map((r) => r.ticket));
  return tree.nodes.filter((n) => n.state === "running" && n.role !== "chief" && !(n.ticket && keys.has(n.ticket))).map((n) => {
    const pr = n.prs.find((p) => p.open);
    const title = n.ticket ? n.title.replace(new RegExp(`\\[?\\b${n.ticket}\\b\\]?[\\s:–—-]*`), "").trim() : n.title;
    const stage = n.role === "judge" || (n.role === "builder" && pr) ? "in review" : n.role === "builder" ? "building" : "running";
    return { ticket: n.ticket, title: title || n.title, stage, since: n.createdAt === null ? null : new Date(n.createdAt).toISOString(), pr: pr?.number ?? null, url: pr?.url ?? null };
  });
}

export function rowsOf(boards: Board[], owed: OwedItem[] = [], t3: T3Tree | null = null): { waiting: Waiting[]; running: Running[] } {
  const waiting: Waiting[] = [], running: Running[] = [];
  const byKey = new Map<string, Waiting>();
  for (const i of owed) {
    if (i.actor !== "operator") continue;
    const ask = plainAsk(i), seen = i.key ? byKey.get(i.key) : undefined;
    if (seen) {
      if (!seen.detail.split(" · ").includes(ask.title)) seen.detail += ` · ${ask.title}`;
      if (!seen.action.split("; ").includes(ask.action)) seen.action += `; ${ask.action}`;
      const at = i.since === undefined ? null : new Date(i.since * 1000).toISOString();
      if (at && (!seen.since || at < seen.since)) seen.since = at;
      continue;
    }
    const w: Waiting = { kind: ask.kind, ticket: i.key, title: i.title, detail: ask.title, action: ask.action, since: i.since === undefined ? null : new Date(i.since * 1000).toISOString(), pr: null, chief: "" };
    waiting.push(w);
    if (i.key) byKey.set(i.key, w);
  }
  for (const b of boards) {
    const waits = new Set<string>();
    for (const n of b.needs_you ?? []) waits.add(n.worker);
    for (const l of b.workers ?? []) {
      if (waits.has(l.worker) || l.state === "ready-for-go" || l.state === "blocked") continue;
      if (l.stage !== "live" && l.stage !== "pr") continue;
      running.push({ ticket: l.ticket ?? null, title: titleOf(l), stage: l.stage === "pr" ? "in review" : "building", since: l.stages?.live ?? null, pr: prOf(l), url: l.pr?.url ?? null });
    }
  }
  if (t3) {
    for (const r of running) {
      if (r.url || !r.ticket || r.pr === null) continue;
      const pr = t3.nodes.filter((n) => n.ticket === r.ticket).flatMap((n) => n.prs).find((p) => p.url && p.number === r.pr);
      if (pr) r.url = pr.url;
    }
    running.push(...t3Running(t3, running));
  }
  const t = (s: string | null) => (s ? Date.parse(s) : Infinity);
  waiting.sort((a, b) => t(a.since) - t(b.since));
  running.sort((a, b) => t(a.since) - t(b.since));
  return { waiting, running };
}

export function viewOf(o0: { now: number; rows: Row[]; snap: Snapshot; id: string | null; merged: Pr[] | null; boards: Board[]; boardMissing?: string[]; boardError?: { chief: string; error: string }[]; opts?: Opts; owed?: Owed; needs?: Pick<StatusModel, "asks" | "owed">; t3?: T3Tree | null; t3At?: number }): View {
  const o = { ...o0, merged: o0.merged ?? [] };
  const opts = o.opts ?? DEFAULTS;
  const empty: View = { state: "none", shift: null, chiefs: [], buckets: [], mergedUnread: o0.merged === null, boardMissing: [], boardError: [], waiting: [], running: [], shipped: [], carried: [], gap: [], pager: { prev: null, next: null }, last: null };
  const closedRows = o.rows;
  const open = o.snap.state.open;
  const pager = (id: string | null) => {
    const i = id === null ? closedRows.length : closedRows.findIndex((r) => r.id === id);
    return { prev: i > 0 ? closedRows[i - 1].id : null, next: id === null ? null : i + 1 < closedRows.length ? closedRows[i + 1].id : open ? "now" : null };
  };
  const titleBy = new Map(o.merged.map((p) => [p.number, String(p.title ?? "")]));
  const shipped = (opened: number, closed: number | null, chiefs: Chief[]) => mergedIn(o.merged, opened, closed, o.now)
    .sort((a, b) => Date.parse(b.mergedAt) - Date.parse(a.mergedAt))
    .map((p) => ({ number: p.number, title: titleBy.get(p.number) ?? "", mergedAt: p.mergedAt, chief: chiefs.find((c) => c.prs.includes(p.number))?.name ?? null, url: typeof p.url === "string" ? p.url : null }));
  if (o.id !== null) {
    const r = closedRows.find((x) => x.id === o.id);
    if (!r) return empty;
    const sh = shipped(Date.parse(r.opened), Date.parse(r.closed), r.chiefs);
    return { ...empty, state: "none", shift: { id: r.id, name: r.name, opened: r.opened, closed: r.closed, why: r.why, zone: r.zone, nextCut: null, minutes: Math.round((Date.parse(r.closed) - Date.parse(r.opened)) / MIN) },
      chiefs: r.chiefs, buckets: r.buckets, gap: r.gap, shipped: sh, carried: r.carried ?? [], carriedUnread: r.carriedUnread, waiting: [], pager: pager(r.id) };
  }
  const lastRow = closedRows.at(-1);
  const last = lastRow ? { id: lastRow.id, name: lastRow.name, opened: lastRow.opened, closed: lastRow.closed, chiefs: lastRow.chiefs.length, shipped: lastRow.shipped ?? (lastRow.chiefs.length ? new Set(lastRow.chiefs.flatMap((c) => c.prs)).size : null) } : null;
  if (!open) return { ...empty, state: "idle", last, pager: pager(null) };
  const off = open.offsetMin;
  const c = chiefsOf(o.snap.spans, o.merged, open.opened, null, o.now, off);
  const { waiting: boardWaiting, running } = rowsOf(o.boards, o.owed?.state === "ok" ? o.owed.items : [], o.t3);
  const waiting = o.needs?.asks.map((a) => ({
    kind: "step", ticket: a.key, title: a.title || a.text, detail: [a.text, ...a.also].join(" · "),
    action: a.part === undefined ? a.todo : a.todo.replaceAll("\u2424", " ").replace(/`\.$/, "`").replaceAll("`", ""),
    since: null, pr: null, chief: "",
  })) ?? boardWaiting;
  const source = o.needs?.owed;
  return {
    ...empty, state: "open", last, pager: pager(null), chiefs: c.chiefs, gap: c.gap, buckets: open.buckets, boardMissing: o.boardMissing ?? [], boardError: o.boardError ?? [], waiting, running, t3Unread: o.t3 === null, t3At: o.t3 ? o.t3At : undefined,
    owedUnread: source ? source.reason ?? (source.outsideMissing || source.reading?.includes("questions") ? "Some questions are still unavailable" : null)
      : !o.owed ? null : o.owed.state !== "ok" ? o.owed.reason : o.owed.unread.length ? o.owed.unread.join(", ") : null,
    shipped: shipped(open.opened, null, c.chiefs),
    shift: { id: iso(open.opened, off), name: nameOf(open.opened, off, opts), opened: iso(open.opened, off), closed: null, why: null, zone: zoneOf(off), nextCut: iso(nextCut(open.opened, off, opts), off), minutes: Math.round((o.now - open.opened) / MIN) },
  };
}

const CHIEF_DOC = /^[A-Z][A-Z0-9]*-[a-z]+-\d{4}-\d{2}-\d{2}[A-Z]{1,3}(?:-[a-z]+)+-chief$/;
const keep = (orig: string | null, out: string | null): string | null => (orig !== null && out === REDACTED && orig.length <= 80 && CHIEF_DOC.test(orig) ? orig : out);
export function redactShift(view: View, redact: <T>(v: T) => T): View {
  const out = redact(view);
  out.chiefs.forEach((c, i) => { c.name = keep(view.chiefs[i].name, c.name)!; });
  out.waiting.forEach((w, i) => { w.chief = keep(view.waiting[i].chief, w.chief)!; });
  out.boardMissing.forEach((c, i) => { out.boardMissing[i] = keep(view.boardMissing[i], c)!; });
  out.boardError.forEach((e, i) => { e.chief = keep(view.boardError[i].chief, e.chief)!; });
  out.shipped.forEach((p, i) => { p.chief = keep(view.shipped[i].chief, p.chief); });
  out.gap.forEach((g, i) => { g.chiefs = [keep(view.gap[i].chiefs[0], g.chiefs[0])!, keep(view.gap[i].chiefs[1], g.chiefs[1])!]; });
  return out;
}

export type BoardReader = (doc: string) => Promise<Board | { error: string } | null>;
export type Live = { boards: Board[]; missing: string[]; error: { chief: string; error: string }[]; from?: "file" | "built" };

export const fileReader: BoardReader = async (doc) => ((await readBoardFile(doc))?.body as Board | undefined) ?? null;

export const LOCK_TTL_MS = 6 * 3_600_000;

export async function liveBoards(root: string, locks: Lock[], spans: Span[], read: BoardReader, now = Date.now()): Promise<Live> {
  const out: Live = { boards: [], missing: [], error: [] };
  for (const s of liveChiefs(spans, locks)) {
    if (locks.some((l) => l.role === "chief" && l.doc === s.name && now - l.at >= LOCK_TTL_MS)) continue;
    const doc = await findDoc(root, s.name);
    const b = doc ? await read(doc) : null;
    if (b === null) out.missing.push(s.name);
    else if ("error" in b) out.error.push({ chief: s.name, error: String(b.error).split("\n")[0].slice(0, 200) });
    else out.boards.push(b);
  }
  return out;
}
