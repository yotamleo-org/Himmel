// roadmap.ts — the read-side behind GET /api/roadmap.
import { closeSync, fstatSync, openSync, readdirSync, readFileSync, readSync, statSync } from "node:fs";
import { basename, join } from "node:path";
import type { Section } from "./health-sources";
import type { GhIssue } from "./tracker-sources";
import type { LocalItem } from "./local-tracker";
import type { Issue } from "./status-model";

export const SYNC_LABEL = "worker-blocked";
const TRAIN_RE = /^v1\.\d+\.\d+[a-z]?$/;
const TAIL_BYTES = 64 * 1024;
const TREND_ROWS = 30;
const NO_SECTOR = "(no sector)";
const NO_THEME = "(no theme)";
const THEME_PREFIX = "theme-";
const slugOf = (s: string) => s.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-+|-+$/g, "");
const STUCK = new Set(["BLOCKED", "FINDING", "HALTED", "PARKED-BANK", "PARKED-USAGE"]);
const CLEARING = new Set(["LIVE", "RESUMED", "RESOLVED", "READY", "WRAPPED"]);
const NOTED = new Set(["READY", "WRAPPED"]);
const BUCKETS: Record<string, string> = { "to do": "todo", backlog: "todo", "in progress": "prog", "in review": "rev", ci: "ci", "in ci": "ci",
  done: "done", resolved: "done", closed: "wont", "in public": "done", "wont do": "wont", "won't do": "wont", "wont fix": "wont", "won't fix": "wont" };
const SHIPPED = new Set(["", "done", "fixed"]);

export type Bucket = "todo" | "prog" | "rev" | "ci" | "done" | "wont";
export type Worker = { label: string; marker: string; reason: string };
export type Ticket = {
  k: number; id?: string; project?: string; t: string; s: string; b: Bucket; v: number; theme: number; pt: number; pv: string | null; drift: 0 | 1 | 2;
  after?: { id: string; b: Bucket | "unknown" }[];
  noVersion?: true;
  labels: string[]; worker: Worker | null; noted?: string;
  backend: Source; epic?: string;
};
type Source = "jira" | "github" | "local";
export type Version = { n: string; project?: string; run?: "running" | "next"; rel: boolean; date: string; counts: Record<Bucket, number>; open: number[] };
export type Proposal = { k: number; id?: string; title: string; proposal: string; needsApproval: true };
export type DupProposal = { keys: number[]; ids?: string[]; title: string; proposal: string; needsApproval: true };
export type SyncOp = { k: number; id?: string; marker: string; argv: string[]; why: string };
export type Roadmap = {
  state: "ok" | "absent"; reason?: string; source: Source | "none";
  mirror: { dir: string; count: number; newest: string };
  projects: string[];
  projectThemes?: Record<string, number[]>;
  releaseUnknown: boolean; versions: Version[]; tickets: Ticket[]; themes: string[]; areas?: string[];
  planThemes: string[];
  plan: { state: "ok" | "absent"; reason?: string; dir?: string };
  cur: number; next: number;
  noVersionCount: number;
  drift: { now: { drift: number; unplanned: number; unthemed: number }; trend: [string, number, number, number][] };
  librarian: { staleInProgress: Proposal[]; drift: Proposal[]; unthemed: Proposal[]; releasedOpen: Proposal[]; duplicates: DupProposal[] };
};
type Opts = { mirrorDir: string; versionsFile?: string; projects?: { key: string; dir: string }[]; planDir?: string; driftLog?: string; workers: Section; github?: GhIssue[]; local?: LocalItem[]; none?: boolean;
  noVersion?: boolean; areas?: string[] };
export type M = { k: number; p: string; sn: string; cat: string; res: string; fv: string[]; labels: string[]; sector: string; upd: string; title: string; body: string; id?: string; epic?: string; blockedBy?: string[];
  type?: string; priority?: string; parent?: string | null; created?: string; proof?: Issue["proof"] };
export type Parsed = M & Required<Pick<M, "blockedBy" | "type" | "priority" | "parent" | "created">>;
export type Ver = { n: string; rel: boolean; date: string };

const text = (f: string) => { try { return readFileSync(f, "utf8"); } catch { return ""; } };
const json = <T>(s: string | undefined, d: T): T => { try { return s === undefined ? d : JSON.parse(s); } catch { return d; } };
const unq = (s: string | undefined) => (s ?? "").trim().replace(/^"|"$/g, "");
const clip = (s: string, n: number) => { s = s.split(/\s+/).filter(Boolean).join(" "); return s.length <= n ? s : s.slice(0, n - 1) + "…"; };
const rows = (f: string) => text(f).split(/\r?\n/).filter(Boolean).map((l) => l.split("\t"));
const KEY_ID = /^([A-Z][A-Z0-9]*)-(\d+)$/;
const keyNum = (k: string | undefined) => { const m = KEY_ID.exec((k ?? "").trim()); return m ? { p: m[1], n: Number(m[2]) } : null; };
const planKey = (m: M) => (m.p ? `${m.p}-${m.k}` : `HIMMEL-${m.k}`);

function verKey(v: string): [number, number, string] {
  let m = /^v1\.0\.(\d+)([a-z]?)$/.exec(v);
  if (m) return [0, Number(m[1]), m[2]];
  m = /^v1\.1\.(\d+)$/.exec(v);
  if (m) return [0, 2, String.fromCharCode(98 + Number(m[1]))];
  m = /^v1\.([2-9]|\d{2,})\.(\d+)([a-z]?)$/.exec(v);
  return m ? [0, 1000 + Number(m[1]), String(m[2]).padStart(12, "0") + m[3]] : [1, 0, ""];
}
export const byVersion = (a: string, b: string) => verCmp(a, b) || a.localeCompare(b, undefined, { numeric: true });
const verCmp = (a: string, b: string) => { const x = verKey(a), y = verKey(b); return x[0] - y[0] || x[1] - y[1] || (x[2] < y[2] ? -1 : x[2] > y[2] ? 1 : 0); };

/** What the Jira tool recorded in the file's head; a file written before that has only the description's own `proof_target:` and `needs_model_call:` lines. Nothing when there is neither. */
function proofOf(head: string, body: string): Issue["proof"] {
  if (/^proofTarget:/m.test(head)) {
    const set = /^proofTarget: "(sandbox|container|microvm|full_vm)"$/m.exec(head)?.[1];
    const call = /^needsModelCall: (true|false)$/m.exec(head)?.[1];
    return set ? { target: detached(set), model: call ? call === "true" : null } : undefined;
  }
  const description = body.split("\n## Comments\n")[0];
  const target = /^proof_target:[ \t]*(sandbox|container|microvm|full_vm)[ \t]*$/m.exec(description)?.[1];
  const model = /^needs_model_call:[ \t]*(yes|no)[ \t]*$/m.exec(description)?.[1];
  return target || model ? { target: detached(target ?? "sandbox"), model: model ? model === "yes" : null } : undefined;
}
const word = (s: string | undefined) => { const v = json<unknown>(s, ""); return typeof v === "string" ? v : ""; };
const detached = (s: string) => Buffer.from(s).toString();
export function parseIssue(text: string, project: string): Parsed | null {
  const parts = text.split("---");
  if (parts.length < 3) return null;
  parts[1] = detached(parts[1]);
  const fm: Record<string, string> = {};
  for (const l of parts[1].split("\n")) { const i = l.indexOf(":"); if (i > 0 && !l.startsWith(" ")) fm[l.slice(0, i).trim()] = l.slice(i + 1).trim(); }
  const key = keyNum(unq(fm.key));
  if (key === null || key.p !== project) return null;
  const body = parts.slice(2).join("---");
  const category = json<unknown>(fm.statusCategory, fm.statusCategory ?? "");
  const blockedBy = json<unknown>(/^\s+blocked_by:\s*(\[.*\])\s*$/m.exec(parts[1])?.[1], []);
  return { k: key.n, p: project, blockedBy: Array.isArray(blockedBy) ? blockedBy.map(String) : [], sn: word(fm.status), cat: typeof category === "string" ? category.trim() : "", res: word(fm.resolution), fv: json<string[]>(fm.fixVersions, []).map(String), labels: json<string[]>(fm.labels, []).map(String),
    sector: word(fm.sector).trim(), upd: unq(fm.updated), title: detached(/^# [A-Z][A-Z0-9]*-\d+:\s*(.*)$/m.exec(body)?.[1] ?? ""), body,
    type: word(fm.type), priority: word(fm.priority), parent: word(fm.parent) || null, created: unq(fm.created) };
}

export const mirrorFile = (name: string, project: string) => name.endsWith(".md") && keyNum(name.slice(0, -3))?.p === project;
function readMirror(dir: string, project: string): M[] {
  let names: string[];
  try { names = readdirSync(dir).filter((f) => mirrorFile(f, project)); } catch { return []; }
  const out: M[] = [];
  for (const f of names) {
    let e: MirrorEntry;
    try { e = mirrorEntry(join(dir, f), project); } catch { continue; }
    if (e.parsed) out.push(e.parsed);
  }
  return out;
}

type MirrorEntry = { stamp: string; head: string; parsed: Parsed | null };
const mirrorCache = new Map<string, MirrorEntry>();
export function mirrorEntry(file: string, project: string): MirrorEntry {
  const s = statSync(file, { bigint: true });
  const stamp = `${s.size}:${s.mtimeNs}:${s.ctimeNs}:${s.ino}`, id = `${project}\u0000${file}`;
  const hit = mirrorCache.get(id);
  if (hit?.stamp === stamp) return hit;
  const raw = readFileSync(file, "utf8");
  const parsed = parseIssue(raw, project);
  const proof = parsed && proofOf(raw.split("\n---")[0], parsed.body);
  if (parsed && proof) parsed.proof = proof;
  if (parsed) parsed.body = detached((parsed.body.match(/\[worker-sync\] [^\n]*/g) ?? []).join("\n"));
  const made = { stamp, head: detached(raw.split("\n---")[0]), parsed };
  mirrorCache.set(id, made);
  return made;
}
export const mirrorHead = (file: string, project: string) => mirrorEntry(file, project).head;

const NO_MILESTONE = "(no milestone)";
const GH_STATUS: Record<string, string> = { "in-progress": "In Progress", "in-review": "In Review", ci: "IN CI", "in-ci": "IN CI" };
export function ghStatus(i: GhIssue): string {
  const live = (i.labels ?? []).map((l) => { const s = slugOf(l.name).replace(/^status-/, ""); return Object.hasOwn(GH_STATUS, s) ? GH_STATUS[s] : undefined; }).find(Boolean);
  return i.state.toUpperCase() === "OPEN" ? live ?? "To Do" : i.stateReason?.toUpperCase() === "NOT_PLANNED" ? "Closed" : "Done";
}
function fromIssues(issues: GhIssue[]): M[] {
  return issues.map((i) => {
    const labels = (i.labels ?? []).map((l) => l.name), sn = ghStatus(i);
    return { k: i.number, p: "", sn, cat: "", res: "", fv: [i.milestone?.title ?? NO_MILESTONE], labels, sector: "", upd: i.updatedAt ?? "", title: i.title, body: "" };
  });
}
function ghVersions(issues: GhIssue[]): { n: string; rel: boolean; date: string }[] {
  const ms = new Map<string, number>();
  for (const i of issues) if (i.milestone) ms.set(i.milestone.title, i.milestone.number);
  const names = [...ms].sort((a, b) => a[1] - b[1]).map(([n]) => n);
  if (issues.some((i) => !i.milestone)) names.push(NO_MILESTONE);
  return names.map((n) => ({ n, rel: false, date: "" }));
}

const NO_VERSION = "(no version)";
function fromLocal(items: LocalItem[]): M[] {
  return items.flatMap((i) => {
    const m = /^[A-Z][A-Z0-9]*-(\d+)$/.exec(i.id);
    return m ? [{ k: Number(m[1]), p: "", id: i.id, epic: i.epic, sn: i.status, cat: "", res: "", fv: [i.fix_version || NO_VERSION], labels: [], sector: i.sector.trim(), upd: "", title: i.title, body: "" }] : [];
  });
}
function localVersions(items: LocalItem[]): { n: string; rel: boolean; date: string }[] {
  const names = [...new Set(items.map((i) => i.fix_version).filter(Boolean))].sort(byVersion);
  if (items.some((i) => !i.fix_version)) names.push(NO_VERSION);
  return names.map((n) => ({ n, rel: false, date: "" }));
}

export const bucketOf = (m: Pick<M, "sn" | "cat" | "res"> & { finished?: true }): Bucket => {
  if (m.finished) return "done";
  const name = m.sn.trim().toLowerCase().replace(/’/g, "'"), category = m.cat.trim().toLowerCase().replace(/’/g, "'");
  const states = [BUCKETS[name], BUCKETS[category]];
  const b = states.includes("wont") ? "wont" : states.includes("done") ? "done" : BUCKETS[name] ?? (category === "in progress" ? "prog" : "todo");
  return (b === "done" && !SHIPPED.has(m.res.trim().toLowerCase()) ? "wont" : b) as Bucket;
};
export const isOpen = (b: Bucket) => b !== "done" && b !== "wont";

function readVersions(file: string, mir: Pick<M, "fv">[]): { list: Ver[]; unknown: boolean } {
  const ok = (f: string[]) => f.length >= 2 && TRAIN_RE.test(f[0]) && f[0] !== "v1.0.0";
  const lines = rows(file).filter(ok);
  if (!lines.length) {
    const names = [...new Set(mir.flatMap((m) => m.fv).filter((v) => TRAIN_RE.test(v) && v !== "v1.0.0"))].sort(verCmp);
    return { list: names.map((n) => ({ n, rel: false, date: "" })), unknown: true };
  }
  return { list: lines.map((f) => ({ n: f[0], rel: f[1] === "true", date: f[2] ?? "" })), unknown: false };
}

const firstRunning = (list: { rel: boolean }[], open: Set<number>) => list.findIndex((v, i) => !v.rel && open.has(i));
export function versionOf(m: Pick<M, "fv">, list: Ver[]): string | null {
  const at = (n: string) => list.findIndex((v) => v.n === n);
  const hit = m.fv.filter((n) => at(n) >= 0), un = hit.filter((n) => !list[at(n)].rel);
  if (!hit.length) return null;
  return un.length ? un.reduce((a, b) => (at(b) < at(a) ? b : a)) : hit.reduce((a, b) => (at(b) > at(a) ? b : a));
}
type Head = Omit<M, "body">;
export function runningVersion(dir: string, project: string, mir: Iterable<Head> = readMirror(dir, project)): { current: string | null; list: Ver[] } {
  const all = [...mir], listed = rows(dir + ".versions.tsv").filter((f) => f[0]), names = new Set(listed.map((f) => f[0]));
  const used = [...new Set(all.flatMap((m) => m.fv))].filter((n) => n && !names.has(n)).sort(byVersion);
  const list = [...listed.map((f) => ({ n: f[0], rel: f[1] === "true", date: f[2] ?? "" })), ...used.map((n) => ({ n, rel: false, date: "" }))];
  return { current: runningOf(all, list), list };
}
/** The first version that is not released and still has an open ticket. */
export function runningOf(all: Head[], list: Ver[]): string | null {
  const open = new Set(all.filter((m) => isOpen(bucketOf(m))).map((m) => { const n = versionOf(m, list); return list.findIndex((v) => v.n === n); }));
  return list[firstRunning(list, open)]?.n ?? null;
}

function table(f: string): Record<string, string>[] {
  const [head, ...body] = rows(f);
  return head ? body.map((r) => Object.fromEntries(head.map((h, i) => [h, r[i] ?? ""]))) : [];
}

function readTheme(planDir: string): Map<string, string> {
  const out = new Map<string, string>();
  const stage1 = join(planDir, "stage1");
  let files: string[] = [];
  try { files = readdirSync(stage1).filter((f) => /^C\d\d\.tsv$/.test(f)).sort(); } catch { }
  for (const f of files) for (const r of table(join(stage1, f))) { const k = (r.key ?? "").trim(); if (keyNum(k) && r.theme) out.set(k, r.theme); }
  for (const r of table(join(stage1, "themes-overlay.tsv"))) { const k = (r.key ?? "").trim(); if (keyNum(k) && r.theme && !out.has(k)) out.set(k, r.theme); }
  return out;
}

function tail(f: string): string {
  try {
    const fd = openSync(f, "r");
    try {
      const size = fstatSync(fd).size, start = Math.max(0, size - TAIL_BYTES), buf = Buffer.alloc(size - start);
      readSync(fd, buf, 0, buf.length, start);
      return buf.toString("utf8");
    } finally { closeSync(fd); }
  } catch { return ""; }
}

function legReason(doc: string, marker: string): string {
  const re = new RegExp(`^-\\s+(?:\\d{1,2}:\\d{2}\\s+)?(?:\\*\\*)?${marker.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}(?:\\*\\*)?[\\s:—–-]*(.*)$`);
  const lines = tail(doc).split(/\r?\n/);
  for (let i = lines.length - 1; i >= 0; i--) { const m = re.exec(lines[i]); if (m) return m[1].replace(/\*\*$/, "").trim(); }
  return "";
}

function readTrend(f: string): [string, number, number, number][] {
  return rows(f).slice(1).filter((r) => r.length === 4 && r.slice(1).every((x) => /^\d+$/.test(x)))
    .map((r) => [r[0], Number(r[1]), Number(r[2]), Number(r[3])] as [string, number, number, number]).slice(-TREND_ROWS);
}

export function userAreas(home: string): string[] | undefined {
  try {
    const v = JSON.parse(readFileSync(join(home, ".himmel", "config.json"), "utf8"))?.jira?.sectorAreas;
    return Array.isArray(v) && v.length && v.every((a) => typeof a === "string") ? v : undefined;
  } catch { return undefined; }
}

const normTitle = (s: string) => s.toLowerCase().replace(/[^a-z0-9]+/g, " ").trim();

export function readRoadmap(o: Opts): Roadmap {
  const gh = o.github, local = o.local;
  const source: Source = gh ? "github" : local ? "local" : "jira";
  type VL = { n: string; raw: string; p: string; rel: boolean; date: string };
  const jiraGroups = o.none || gh || local ? [] : (o.projects ?? [{ key: "HIMMEL", dir: o.mirrorDir }]).map((pr) => {
    const rows = readMirror(pr.dir, pr.key);
    const v = readVersions(o.projects ? pr.dir + ".versions.tsv" : o.versionsFile ?? pr.dir + ".versions.tsv", rows);
    return { p: pr.key, mir: rows, ...v };
  }).filter((g) => g.mir.length);
  const multi = jiraGroups.length > 1;
  const mir: M[] = o.none ? [] : gh ? fromIssues(gh) : local ? fromLocal(local) : jiraGroups.flatMap((g) => g.mir);
  const areasPart = o.areas ? { areas: o.areas } : {};
  const empty: Roadmap = { ...areasPart, state: "absent", source: o.none ? "none" : source, mirror: { dir: o.mirrorDir, count: 0, newest: "" }, projects: [], releaseUnknown: false, versions: [], tickets: [], themes: [NO_SECTOR], planThemes: [NO_THEME], noVersionCount: 0,
    plan: { state: "absent" }, cur: -1, next: -1, drift: { now: { drift: 0, unplanned: 0, unthemed: 0 }, trend: [] },
    librarian: { staleInProgress: [], drift: [], unthemed: [], releasedOpen: [], duplicates: [] } };
  if (o.none) return { ...empty, reason: "no tracker is configured (TRACKER=none)" };
  if (!mir.length) {
    return { ...empty, reason: gh ? "no issues in this GitHub repository" : local ? "no items in the local tracker store"
      : `no Jira mirror at ${o.mirrorDir}; build one with: node scripts/jira/dist/index.js mirror` };
  }

  const plain = (l: { n: string; rel: boolean; date: string }[], p: string): VL[] => l.map((v) => ({ n: v.n, raw: v.n, p, rel: v.rel, date: v.date }));
  const list: VL[] = gh ? plain(ghVersions(gh), "") : local ? plain(localVersions(local), "")
    : jiraGroups.flatMap((g) => plain(g.list, g.p).map((v) => (multi ? { ...v, n: `${v.raw} (${g.p})` } : v)));
  const unknown = !gh && !local && jiraGroups.some((g) => g.unknown);
  const vi = new Map(list.map((v, i) => [`${v.p}\u0000${v.raw}`, i]));
  const vix = (m: M, name: string) => vi.get(`${m.p}\u0000${name}`);

  let place: Map<string, string> | null = null, planReason = "no plan dir";
  if (o.planDir) {
    const p = table(join(o.planDir, "stage3", "placement.tsv"));
    if (p.length) place = new Map(p.flatMap((r) => { const k = (r.key ?? "").trim(); return keyNum(k) === null ? [] : [[k, r.version] as [string, string]]; }));
    else planReason = `no stage3/placement.tsv in ${o.planDir}`;
  }
  const themeOf = o.planDir ? readTheme(o.planDir) : new Map<string, string>();
  const planNames = new Map([...themeOf.values()].map((n) => [slugOf(n), n] as [string, string]));
  const planOf = new Map(themeOf);
  for (const m of mir) {
    const lab = m.labels.find((l) => l.startsWith(THEME_PREFIX) && l.length > THEME_PREFIX.length), pk = planKey(m);
    if (lab) planOf.set(pk, planNames.get(lab.slice(THEME_PREFIX.length)) ?? lab.slice(THEME_PREFIX.length));
    if (m.sector) themeOf.set(pk, m.sector);
    else if (lab) themeOf.set(pk, planOf.get(pk)!);
  }
  const themes = [...new Set([NO_SECTOR, ...(o.areas ?? []), ...themeOf.values()])].sort();
  const planThemes = [...new Set([NO_THEME, ...planOf.values()])].sort();

  const workers = new Map<string, Worker>();
  if (source === "jira" && o.workers.state === "ok" && Array.isArray(o.workers.workers)) {
    for (const l of o.workers.workers as { doc: string; status: string }[]) {
      const m = /^([A-Z][A-Z0-9]*-\d+)-(N\d+[a-z]?)-.*\.md$/.exec(basename(String(l.doc)));
      if (m) workers.set(m[1], { label: m[2], marker: String(l.status), reason: legReason(String(l.doc), String(l.status)) });
    }
  }

  const all: Ticket[] = [];
  const byKey = new Map(mir.map((x) => [planKey(x), x]));
  const listOf = new Map<string, Ver[]>();
  for (const v of list) listOf.set(v.p, [...(listOf.get(v.p) ?? []), { n: v.raw, rel: v.rel, date: v.date }]);
  for (const m of mir) {
    const nv = !m.fv.length, v = nv ? "" : versionOf(m, listOf.get(m.p) ?? []);
    if (v === null) continue;
    const pk = planKey(m), b = bucketOf(m), pv = place?.get(pk) ?? null;
    const drift = nv || !place ? 0 : pv !== null ? (pv !== v ? 1 : 0) : isOpen(b) ? 2 : 0;
    const t: Ticket = { k: m.k, ...(gh ? { id: `#${m.k}` } : m.id ? { id: m.id } : m.p ? { id: pk, project: m.p } : {}), t: clip(m.title, 90), s: m.sn || m.cat, b, v: nv ? -1 : vix(m, v)!, theme: themes.indexOf(themeOf.get(pk) ?? NO_SECTOR),
      pt: planThemes.indexOf(planOf.get(pk) ?? NO_THEME), pv, drift: drift as 0 | 1 | 2,
      labels: m.labels, worker: isOpen(b) ? workers.get(pk) ?? null : null, backend: source,
      ...(isOpen(b) && m.blockedBy?.length ? { after: m.blockedBy.map((id) => ({ id, b: byKey.has(id) ? bucketOf(byKey.get(id)!) : ("unknown" as const) })) } : {}), ...(nv ? { noVersion: true as const } : {}), ...(m.epic ? { epic: m.epic } : {}) };
    Object.defineProperty(t, "noted", { value: m.body, enumerable: false });
    all.push(t);
  }
  all.sort((a, b) => (a.project ?? "").localeCompare(b.project ?? "") || a.k - b.k);
  const noVersionCount = all.filter((t) => t.noVersion).length;
  const projects = jiraGroups.map((g) => g.p);
  const projectThemes = multi ? { projectThemes: Object.fromEntries(jiraGroups.map((g) => [g.p, [...new Set(g.mir.map((m) => themes.indexOf(themeOf.get(planKey(m)) ?? NO_SECTOR)))]])) } : {};
  if (o.noVersion) {
    return { ...empty, state: "ok", source, mirror: { dir: o.mirrorDir, count: mir.length, newest: mir.reduce((a, m) => (m.upd > a ? m.upd : a), "") },
      projects, ...projectThemes, releaseUnknown: unknown, tickets: all.filter((t) => t.noVersion), themes, planThemes, noVersionCount,
      plan: place ? { state: "ok", dir: o.planDir } : { state: "absent", reason: planReason } };
  }
  const tickets = all.filter((t) => !t.noVersion);

  const versions: Version[] = list.map((v, i) => {
    const counts = { todo: 0, prog: 0, rev: 0, ci: 0, done: 0, wont: 0 };
    const mine = tickets.filter((t) => t.v === i);
    for (const t of mine) counts[t.b]++;
    return { n: v.n, ...(v.p ? { project: v.p } : {}), rel: v.rel, date: v.date, counts, open: v.rel ? mine.filter((t) => isOpen(t.b)).map((t) => t.k) : [] };
  });
  const cur = firstRunning(versions, new Set(tickets.filter((t) => isOpen(t.b)).map((t) => t.v)));
  const next = versions.findIndex((v, i) => i > cur && !v.rel && tickets.some((t) => t.v === i));
  const own = new Map<string, { cur: number; next: number }>();
  for (const p of new Set(list.map((v) => v.p))) {
    const at = versions.map((_, i) => i).filter((i) => list[i].p === p);
    const c = at.find((i) => !versions[i].rel && tickets.some((t) => t.v === i && isOpen(t.b))) ?? -1;
    own.set(p, { cur: c, next: at.find((i) => i > c && !versions[i].rel && tickets.some((t) => t.v === i)) ?? -1 });
  }
  if (multi) versions.forEach((v, i) => { const r = own.get(list[i].p); if (r?.cur === i) v.run = "running"; else if (r?.next === i) v.run = "next"; });

  const open = tickets.filter((t) => isOpen(t.b));
  const unthemed = open.filter((t) => themes[t.theme] === NO_SECTOR);
  const now = { drift: tickets.filter((t) => t.drift === 1).length, unplanned: open.filter((t) => t.drift === 2).length, unthemed: unthemed.length };

  const prop = (t: Ticket, proposal: string): Proposal => ({ k: t.k, ...(t.id ? { id: t.id } : {}), title: t.t, proposal, needsApproval: true });
  const runOf = (t: Ticket) => versions[own.get(t.project ?? "")?.cur ?? -1]?.n;
  const byTitle = new Map<string, Ticket[]>();
  for (const t of open) { const n = normTitle(t.t); if (n) byTitle.set(`${t.project ?? ""}\u0000${n}`, [...(byTitle.get(`${t.project ?? ""}\u0000${n}`) ?? []), t]); }
  const librarian = {
    staleInProgress: tickets.filter((t) => ["prog", "rev", "ci"].includes(t.b) && (!t.worker || t.worker.marker === "WRAPPED" || t.worker.marker === "HALTED"))
      .map((t) => prop(t, t.worker ? `${t.s} but its worker is ${t.worker.marker}: confirm the state, then move it back to To Do or close it` : `${t.s} with no worker: confirm someone is on it, else move it back to To Do`)),
    drift: tickets.filter((t) => t.drift === 1).map((t) => prop(t, `Jira says ${versions[t.v].n}, the plan says ${t.pv}: move fixVersion to ${t.pv} or re-plan`)),
    unthemed: unthemed.map((t) => prop(t, source === "github"
      ? "assign a theme in the plan (stage1 overlay)"
      : source === "local" ? "assign a Sector with the card's Sector select on the Board"
        : `assign a Sector: jira edit ${t.id ?? `HIMMEL-${t.k}`} --sector "<sector>"`)),
    releasedOpen: open.filter((t) => t.v >= 0 && versions[t.v].rel).map((t) => prop(t, `${versions[t.v].n} is released but this is still open: move to ${runOf(t) ?? "the running version"}`)),
    duplicates: [...byTitle.values()].filter((g) => g.length > 1).map((g) => ({ keys: g.map((t) => t.k).sort((a, b) => a - b), ...(g[0].id ? { ids: g.slice().sort((a, b) => a.k - b.k).map((t) => t.id!) } : {}), title: g[0].t,
      proposal: "same title: close all but one, linking the rest to it", needsApproval: true as const })).sort((a, b) => a.keys[0] - b.keys[0]),
  };

  return {
    state: "ok", source, mirror: { dir: o.mirrorDir, count: mir.length, newest: mir.reduce((a, m) => (m.upd > a ? m.upd : a), "") },
    projects, ...areasPart, ...projectThemes, releaseUnknown: unknown, versions, tickets, themes, planThemes, noVersionCount,
    plan: place ? { state: "ok", dir: o.planDir } : { state: "absent", reason: planReason },
    cur, next, drift: { now, trend: o.driftLog ? readTrend(o.driftLog) : [] }, librarian,
  };
}

export function legSync(tickets: Ticket[]): SyncOp[] {
  const ops: SyncOp[] = [];
  for (const t of tickets) {
    if (!t.worker) continue;
    const { label, marker, reason } = t.worker, key = t.id ?? `HIMMEL-${t.k}`;
    const text = `${label} ${marker}${reason ? `: ${reason}` : ""}`;
    const line = `[worker-sync] ${text}`;
    const noted = (t.noted ?? "").includes(line);
    const has = t.labels.includes(SYNC_LABEL);
    if (STUCK.has(marker)) {
      if (!has) ops.push({ k: t.k, id: key, marker, argv: ["edit", key, "--add-labels", SYNC_LABEL], why: `worker ${label} is ${marker}: flag the ticket` });
      if (!noted) ops.push({ k: t.k, id: key, marker, argv: ["comment", key, line], why: `record why worker ${label} is ${marker}` });
    } else if (CLEARING.has(marker)) {
      if (has) ops.push({ k: t.k, id: key, marker, argv: ["edit", key, "--remove-labels", SYNC_LABEL], why: `worker ${label} is ${marker}: clear the flag` });
      if (NOTED.has(marker) && !noted) ops.push({ k: t.k, id: key, marker, argv: ["comment", key, line], why: `note once that worker ${label} is ${marker}` });
    }
  }
  return ops;
}
