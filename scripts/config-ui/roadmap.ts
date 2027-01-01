// The tickets of a Jira copy: each file read once, its state, its version, and the version that runs.
import { readdirSync, readFileSync, statSync } from "node:fs";
import { join } from "node:path";
import type { GhIssue } from "./tracker-sources";
import type { Issue } from "./status-model";

const slugOf = (s: string) => s.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-+|-+$/g, "");
const BUCKETS: Record<string, string> = { "to do": "todo", backlog: "todo", "in progress": "prog", "in review": "rev", ci: "ci", "in ci": "ci",
  done: "done", resolved: "done", closed: "wont", "in public": "done", "wont do": "wont", "won't do": "wont", "wont fix": "wont", "won't fix": "wont" };
const SHIPPED = new Set(["", "done", "fixed"]);

export type Bucket = "todo" | "prog" | "rev" | "ci" | "done" | "wont";
export type M = { k: number; p: string; sn: string; cat: string; res: string; fv: string[]; labels: string[]; sector: string; upd: string; title: string; body: string; id?: string; epic?: string; blockedBy?: string[];
  type?: string; priority?: string; parent?: string | null; created?: string; proof?: Issue["proof"] };
export type Parsed = M & Required<Pick<M, "blockedBy" | "type" | "priority" | "parent" | "created">>;
export type Ver = { n: string; rel: boolean; date: string };

const text = (f: string) => { try { return readFileSync(f, "utf8"); } catch { return ""; } };
const json = <T>(s: string | undefined, d: T): T => { try { return s === undefined ? d : JSON.parse(s); } catch { return d; } };
const unq = (s: string | undefined) => (s ?? "").trim().replace(/^"|"$/g, "");
const rows = (f: string) => text(f).split(/\r?\n/).filter(Boolean).map((l) => l.split("\t"));
const KEY_ID = /^([A-Z][A-Z0-9]*)-(\d+)$/;
const keyNum = (k: string | undefined) => { const m = KEY_ID.exec((k ?? "").trim()); return m ? { p: m[1], n: Number(m[2]) } : null; };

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
export function readMirror(dir: string, project: string): M[] {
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
  if (parsed) parsed.body = "";
  const made = { stamp, head: detached(raw.split("\n---")[0]), parsed };
  mirrorCache.set(id, made);
  return made;
}
export const mirrorHead = (file: string, project: string) => mirrorEntry(file, project).head;

const GH_STATUS: Record<string, string> = { "in-progress": "In Progress", "in-review": "In Review", ci: "IN CI", "in-ci": "IN CI" };
export function ghStatus(i: GhIssue): string {
  const live = (i.labels ?? []).map((l) => { const s = slugOf(l.name).replace(/^status-/, ""); return Object.hasOwn(GH_STATUS, s) ? GH_STATUS[s] : undefined; }).find(Boolean);
  return i.state.toUpperCase() === "OPEN" ? live ?? "To Do" : i.stateReason?.toUpperCase() === "NOT_PLANNED" ? "Closed" : "Done";
}

export const bucketOf = (m: Pick<M, "sn" | "cat" | "res"> & { finished?: true }): Bucket => {
  if (m.finished) return "done";
  const name = m.sn.trim().toLowerCase().replace(/’/g, "'"), category = m.cat.trim().toLowerCase().replace(/’/g, "'");
  const states = [BUCKETS[name], BUCKETS[category]];
  const b = states.includes("wont") ? "wont" : states.includes("done") ? "done" : BUCKETS[name] ?? (category === "in progress" ? "prog" : "todo");
  return (b === "done" && !SHIPPED.has(m.res.trim().toLowerCase()) ? "wont" : b) as Bucket;
};
export const isOpen = (b: Bucket) => b !== "done" && b !== "wont";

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
