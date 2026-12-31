// The Board page's two reads beside GET /api/roadmap, and the one run that replaces the saved drift file (refreshDrift, below): the saved status-drift summary (drift-summary.mjs) and the
// chain read (chain-state.mjs). The reads are READ ONLY: each is a chief-kit script that prints JSON and writes nothing, run with an explicit
// argument list and a small environment, and never started unless its input is found: named in the environment
// (HIMMEL_FOCUS_DRIFT, TRACKER_HANDOVERS_DIR, HIMMEL_CHAIN_REGISTRY) or, on a real launch, the newest file of that name under
// <HANDOVER_DIR>/<slug>/himmel/. A test therefore reaches only the paths it sets: with none of these nothing is spawned and
// the page shows both as absent, with the reason, never as a count.
import { execFile, execFileSync } from "node:child_process";
import { readdirSync, readFileSync, realpathSync, renameSync, rmSync, statSync, writeFileSync } from "node:fs";
import { createHash } from "node:crypto";
import { basename, dirname, join, resolve } from "node:path";
import { runChild } from "./lock";
import { mirrorHead, readRoadmap } from "./roadmap";
import { jiraMirrorDir } from "./tracker-sources";

type Env = Record<string, string | undefined>;
export type Absent = { state: "absent"; reason: string };
export type BoardExtras = { drift: Record<string, unknown> | Absent; chains: Record<string, unknown> | Absent; versionChains: Record<string, unknown> | Absent; prs: PrRead | Absent; owed: Owed };
export type PrRead = { state: "ok"; repo?: string; prs: Record<string, { pr: number; head: string; ci: string }[]>; seen: Record<string, string>; unread: string[] };

const KIT = resolve(import.meta.dir, "../handover/chief-kit");
export const TIMEOUT_MS = 10_000;
const absent = (reason: string): Absent => ({ state: "absent", reason });

const KEEP = ["PATH", "HOME", "HIMMEL_CONFIG_DIR", "HIMMEL_TRACKER_TEAM_MODE", "DRIFT_SUMMARY_KNOWN", "JIRA_PROJECT_KEY", "TICKET_STATUS_STATE_DIR"];
const childEnv = (env: Env) => Object.fromEntries(KEEP.map((k) => [k, env[k] ?? (k === "PATH" ? process.env.PATH : undefined)]).filter(([, v]) => v !== undefined)) as NodeJS.ProcessEnv;

export function runReader(script: string, args: string[], env: Env, what: string, timeoutMs = TIMEOUT_MS): Promise<Record<string, unknown> | Absent> {
  return new Promise((done) => {
    execFile("node", [script, ...args], { env: childEnv(env), timeout: timeoutMs, maxBuffer: 16 * 1024 * 1024 }, (err, stdout, stderr) => {
      if (err) return done(absent(`${what} failed: ${String(stderr || (err as Error).message).trim().split("\n").pop()?.slice(0, 200)}`));
      try { done(JSON.parse(stdout) as Record<string, unknown>); } catch { done(absent(`${what} printed no JSON`)); }
    });
  });
}

export function inHandoverRoot(env: Env, name: string): string | undefined {
  if (!env.HANDOVER_DIR) return undefined;
  let best: { p: string; t: number } | undefined;
  try {
    for (const e of readdirSync(env.HANDOVER_DIR, { withFileTypes: true })) {
      if (!e.isDirectory()) continue;
      const p = join(env.HANDOVER_DIR, e.name, "himmel", name);
      try { const t = statSync(p).mtimeMs; if (statSync(p).isFile() && (!best || t > best.t)) best = { p, t }; } catch { }
    }
  } catch { }
  return best?.p;
}

export function driftFile(env: Env): string | undefined {
  return env.HIMMEL_FOCUS_DRIFT || (env.TRACKER_HANDOVERS_DIR ? join(env.TRACKER_HANDOVERS_DIR, "focus-drift.txt") : inHandoverRoot(env, "focus-drift.txt"));
}
export const chainRegistry = (env: Env) => env.HIMMEL_CHAIN_REGISTRY || inHandoverRoot(env, "chains.json");

export function repoSlug(env: Env): string | undefined {
  const named = env.GH_REPO || env.GITHUB_REPOSITORY;
  if (named) return named;
  try {
    const url = execFileSync("git", ["config", "--get", "remote.origin.url"], { cwd: KIT, timeout: 2000, encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }).trim();
    return url.match(/github\.com[:/]([\w.-]+\/[\w.-]+?)(?:\.git)?$/)?.[1];
  } catch { return undefined; }
}
export function readPrs(env: Env): PrRead | Absent {
  const dir = join(env.TICKET_STATUS_STATE_DIR || join(env.HOME || "/tmp", ".himmel/state"), "workers");
  let names: string[];
  try { names = readdirSync(dir); } catch { return absent("no worker records: the directory is not there or not readable"); }
  const prs: PrRead["prs"] = {}, seen: PrRead["seen"] = {}, unread: string[] = [];
  for (const n of names) {
    const m = n.match(/^([A-Z][A-Z0-9]*-\d+)\.json$/);
    if (!m) continue;
    let rec: { last_event_ts?: string; prs?: Record<string, { head?: string; ci?: string; red_latch?: boolean; open?: boolean }> };
    try { rec = JSON.parse(readFileSync(join(dir, n), "utf8")); } catch { unread.push(m[1]); continue; }
    if (!rec || typeof rec !== "object") { unread.push(m[1]); continue; }
    if (typeof rec?.last_event_ts === "string" && Number.isFinite(Date.parse(rec.last_event_ts))) seen[m[1]] = rec.last_event_ts;
    const open = Object.entries(rec?.prs && typeof rec.prs === "object" ? rec.prs : {}).filter(([k, p]) => p && p.open && /^\d+$/.test(k))
      .map(([k, p]) => ({ pr: Number(k), head: String(p.head || ""), ci: p.red_latch ? "red" : p.ci === "pending" ? "running" : p.ci === "red" || p.ci === "green" ? p.ci : "none" }))
      .sort((a, b) => a.pr - b.pr);
    if (open.length) prs[m[1]] = open;
  }
  return { state: "ok", repo: repoSlug(env), prs, seen, unread };
}

function boardVersions(mirror: string, env: Env, read: typeof readRoadmap): { running: string | undefined; names: string[] } | Absent {
  try {
    const r = read({ mirrorDir: mirror, projects: [{ key: env.JIRA_PROJECT_KEY || "HIMMEL", dir: mirror }], workers: { state: "absent" } });
    return { running: r.versions[r.cur]?.n, names: r.versions.map((v) => v.n) };
  } catch (e) { return absent(`the running version could not be read: ${(e as Error).message}`); }
}

type BurnTicket = { done?: boolean; check?: { merge?: { ts?: string } | null } | null };
export function burnDown(read: { now?: string; tickets?: Record<string, BurnTicket> }) {
  const all = Object.values(read.tickets ?? {});
  const dated = all.filter((t) => t.done && t.check?.merge?.ts).map((t) => t.check!.merge!.ts!.slice(0, 10)).sort();
  const undated = all.filter((t) => t.done).length - dated.length, total = all.length - undated;
  const points: { day: string; open: number; merged: number }[] = [];
  const last = Date.parse(`${(read.now ?? new Date().toISOString()).slice(0, 10)}T00:00:00Z`);
  let open = total;
  for (let at = dated.length ? Date.parse(`${dated[0]}T00:00:00Z`) : Infinity; at <= last; at += 86_400_000) {
    const day = new Date(at).toISOString().slice(0, 10), merged = dated.filter((d) => d === day).length;
    open -= merged;
    points.push({ day, open, merged });
  }
  return { total, undated, points };
}

export const DRIFT_BUDGET_S = 200;
export const DRIFT_REFRESH_MS = 220_000;
export type DriftRefresh = { state: "ok"; sdrift: string } | { state: "failed"; reason: string };
export const driftCheck = (env: Env) => env.CONFIG_UI_DRIFT_CHECK || join(KIT, "status-drift.sh");
export async function refreshDrift(env: Env, cwd: string, timeoutMs = DRIFT_REFRESH_MS): Promise<DriftRefresh> {
  const failed = (reason: string): DriftRefresh => ({ state: "failed", reason });
  const file = driftFile(env);
  if (!file) return failed("nowhere to save the run: no saved drift file under the handover root, and HIMMEL_FOCUS_DRIFT is not set");
  let r;
  try { r = await runChild(["bash", driftCheck(env)], { cwd, env: { ...env, TICKET_STATUS_DRIFT_BUDGET: String(DRIFT_BUDGET_S) }, timeoutMs }); } catch (e) { return failed(`the check could not start: ${(e as Error).message}`); }
  if (r.timedOut) return failed(`the check ran past its ${Math.round(timeoutMs / 1000)} s limit`);
  if (r.rc !== 0) return failed(`the check failed with rc ${r.rc}: ${r.stderr.trim().split("\n").pop()?.slice(0, 200) ?? ""}`);
  const lines = r.stdout.split("\n").filter((l) => l.trim()), last = lines[lines.length - 1] ?? "";
  if (last === "sdrift=unknown") {
    const health = lines.filter((l) => l.startsWith("HEALTH ")).pop()?.split(" | ")[0];
    return failed(`the check could not read the open PRs or the Jira search in full${health ? ` (${health.slice(0, 200)})` : ""}`);
  }
  if (!/^sdrift=\d+:\S+$/.test(last)) return failed("the check printed no sdrift line");
  const stage = `${file}.${process.pid}.tmp`;
  try {
    writeFileSync(stage, r.stdout);
    renameSync(stage, file);
  } catch (e) {
    rmSync(stage, { force: true });
    return failed(`the run could not be saved: ${(e as Error).message}`);
  }
  return { state: "ok", sdrift: last.slice("sdrift=".length) };
}

export type OwedActor = "chief" | "operator" | "worker" | "external" | "unknown";
export type OwedItem = { actor: OwedActor; source: "unsigned spec" | "operator-critical finding" | "chief doc" | "handoff" | "owed undelivered" | "unclosed worker" | "pool hold" | "owed ledger"; key: string | null; title: string; ctx: string; act: string; label?: string; since?: number };
export type Owed = { state: "ok"; items: OwedItem[]; unread: string[]; skipped?: string[]; failed: string[] } | Absent;
const OWED_SOURCES = ["unsigned specs", "handoff items", "chief doc lines", "owed ledger"];
type RoundKey = { spec?: unknown; critical_open?: { id: string; class: string; kind: string; round: number; verdict_path: string }[]; error?: string };
type RoundStatus = { cap: number; classes: string[]; keys: Record<string, RoundKey> };
const ROUTE = resolve(import.meta.dir, "../telegram/chief-route.ts"), ROUND_LEDGER = "round ledger", POOL_HOLDS = "pool holds";
function roundStatusAll(bucket: string, env: Env): RoundStatus | undefined {
  try {
    const s = JSON.parse(execFileSync(process.execPath, [ROUTE, "round-status", "--all", "--specs", join(bucket, "specs"), "--json"], { encoding: "utf8", stdio: ["ignore", "pipe", "pipe"], env: childEnv(env), timeout: TIMEOUT_MS, maxBuffer: 16 * 1024 * 1024 }));
    return s && Number.isInteger(s.cap) && Array.isArray(s.classes) && s.classes.length && s.keys && typeof s.keys === "object" ? s : undefined;
  } catch { return undefined; }
}
const OWED_RE = /operator[ -](?:sign-?off|runs?|words|signs?|decides?|on Telegram|only)|Telegram ask|operator-owed/i;
const OPERATOR_CLASS_RE = /\bspend|\bgrants?\b|\bpaid\b|billing|payment|\baccounts?\b|\bterms\b|\btos\b|\broot\b|\bsudo(?:ers)?\b|reinstall|admin install|\boauth\b|api credit|\bphysical(?:ly)?\b|hardware|public[ -]polic|policy call/i;
const OPERATOR_ONLY_RE = /\bgo code\b|phone approval|on your phone|\bclaude\.md\b|relax(?:es|ing)? (?:a|the) guard|revers(?:al|e|es|ing) (?:of )?(?:his|the operator'?s)\b|spec (?:he|the operator) marked/i;
const CHIEF_SUBJECT_RE = /\bchief[- ](?:signs?|signature|kit|dut(?:y|ies))\b|\bjudge\b/i;
const OPERATOR_APPROVAL_RE = /\b(?:approv\w+|grant|authori[sz]e)\b[^|.]{0,40}\b(?:spend|payment|billing|paid|credit)\b|\b(?:spend|payment|billing|paid|credit)\b[^|.]{0,40}\b(?:approv\w+|grant|authori[sz]e)\b|operator[ -]signs?[ -]?off\b[^|.]*\bGO\b|\bGO\b[^|.]*operator[ -]signs?[ -]?off/i;
const CHIEF_ACT_RE = /\brelaunch|\bwaiter\b/i;
export function ownerOf(text: string, declared: OwedActor): OwedActor {
  if (OPERATOR_ONLY_RE.test(text)) return "operator";
  if (CHIEF_SUBJECT_RE.test(text)) return "chief";
  if (OPERATOR_APPROVAL_RE.test(text)) return "operator";
  if (CHIEF_ACT_RE.test(text)) return "chief";
  if (OPERATOR_CLASS_RE.test(text)) return "operator";
  return /\bGO\b/.test(text) ? "chief" : declared;
}
const clip = (s: string, n: number) => (s.length > n ? `${s.slice(0, n - 1)}…` : s);
function mdSection(text: string, heading: string): string[] | undefined {
  const out: string[] = [];
  let on = false, found = false;
  for (const l of text.split("\n")) {
    if (l.startsWith("## ")) { if (on) break; on = l.slice(3).trim() === heading; found ||= on; } else if (on) out.push(l);
  }
  return found ? out : undefined;
}
const readText = (p: string) => readFileSync(p, "utf8");
const utf8 = (p: string) => new TextDecoder("utf-8", { fatal: true }).decode(readFileSync(p));
const specId = (p: string) => {
  let r: string;
  try { r = realpathSync(p); } catch { try { r = join(realpathSync(dirname(p)), basename(p)); } catch { r = resolve(p); } }
  return r.replace(/\.md$/, "");
};
function specItems(bucket: string, version: string, open: Map<string, string>, unknown: Set<string>, skipped: string[], unread: string[], failed: string[], env: Env): OwedItem[] {
  const signed = new Set<string>();
  let ledger = "";
  try { ledger = readText(join(bucket, "release", version, "operator.jsonl")); } catch (e) { if ((e as NodeJS.ErrnoException).code !== "ENOENT") throw e; }
  for (const l of ledger.split("\n")) {
    try { const r = JSON.parse(l); if (r && r.kind === "spec" && typeof r.spec_path === "string") signed.add(specId(r.spec_path)); } catch { }
  }
  const dir = join(bucket, "specs", "designs"), latest = new Map<string, { n: number; f: string }>();
  for (const f of readdirSync(dir)) {
    const m = f.match(/^(.*)\.critic-spec-r(\d+)\.md$/);
    if (m && (!latest.has(m[1]) || Number(m[2]) > latest.get(m[1])!.n)) latest.set(m[1], { n: Number(m[2]), f });
  }
  const status = roundStatusAll(bucket, env), items: OwedItem[] = [];
  if (!status) {
    unread.push(ROUND_LEDGER);
    let none = false;
    try { statSync(join(bucket, "specs", "ledgers", "spec-rounds")); } catch (e) { none = (e as NodeJS.ErrnoException).code === "ENOENT"; }
    if (!none) failed.push(ROUND_LEDGER);
  }
  const skip = (f: string) => { skipped.push(f); if (status) failed.push(f); };
  const critical = status ? new RegExp(`^OPERATOR-CRITICAL:[ \\t]*(${status.classes.map((c) => c.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")).join("|")})\\b`, "m") : undefined;
  for (const [spec, { f }] of [...latest].sort((a, b) => (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0))) {
    const key = spec.match(/[A-Z][A-Z0-9]*-\d+/)?.[0];
    const st = status && key ? status.keys[key] : undefined;
    if (!status || st?.error !== undefined) { skip(f); continue; }
    const n = Number.isInteger(st?.spec) ? Number(st!.spec) : 0;
    let last: string | undefined;
    try { last = utf8(join(dir, f)).split("\n").map((x) => x.trim()).filter(Boolean).pop(); } catch { }
    if (last === undefined) { skip(f); continue; }
    if (!key || !open.has(key) || signed.has(specId(join(dir, spec))) || !(last === "SPEC CLEAN" || n >= status.cap)) continue;
    let actor: OwedActor = "chief";
    for (const path of [join(dir, spec.endsWith(".md") ? spec : `${spec}.md`), join(dir, f)]) {
      try { if (critical?.test(utf8(path))) actor = "operator"; } catch (e) {
        if ((e as NodeJS.ErrnoException).code !== "ENOENT") { skip(basename(path)); if (actor !== "operator") actor = "unknown"; }
      }
    }
    if (unknown.has(key)) actor = "unknown";
    items.push({ actor, source: "unsigned spec", key, title: open.get(key)!, act: actor === "unknown" ? "reconcile the ticket status and the unread spec evidence" : "sign the spec, or rule on its findings",
      ctx: `${spec}: latest critic round ${n} reads ${/^SPEC (?:CLEAN|FINDINGS \d+)$/.test(last) ? last : "no verdict line"}, no spec row in operator.jsonl` });
  }
  for (const [key, st] of Object.entries(status?.keys ?? {}).sort((a, b) => (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0))) {
    if (open.has(key) && st.error !== undefined) failed.push(`${key} ${ROUND_LEDGER}`);
    if (!open.has(key) || !Array.isArray(st.critical_open) || !st.critical_open.length) continue;
    const unreadStatus = unknown.has(key);
    items.push({ actor: unreadStatus ? "unknown" : "operator", source: "operator-critical finding", key, title: open.get(key)!, act: unreadStatus ? "reconcile the ticket status and responsible actor" : "rule on each finding; the chief records the ruling with chief-route.ts round-critical",
      ctx: st.critical_open.map((c) => `${c.id} (${c.class}) in ${c.kind} round ${c.round}, ${basename(String(c.verdict_path))}`).join("; ") });
  }
  return items;
}
function handoffAnswered(bucket: string, handoff: string, line: string): boolean {
  const keys = [...line.matchAll(/HIMMEL-\d+/g)].map((m) => m[0]);
  const asks = [...line.matchAll(/"([^"]{6,})"/g)].map((m) => m[1].toLowerCase().split(/\s+/).join(" "));
  if (!asks.length) return false;
  const dir = join(bucket, "specs", "decisions");
  let files: string[];
  try { files = readdirSync(dir); } catch (e) { if ((e as NodeJS.ErrnoException).code === "ENOENT") return false; throw e; }
  for (const f of files.filter((f) => /^verbatim-decision-.*\.txt$/.test(f))) {
    const path = join(dir, f);
    if (statSync(path).mtimeMs <= statSync(handoff).mtimeMs) continue;
    const text = utf8(path), flat = text.toLowerCase().split(/\s+/).join(" ");
    if (keys.every((k) => new RegExp(`${k}\\b`).test(text)) && asks.every((a) => flat.includes(a))) return true;
  }
  return false;
}
function handoffAsks(sec: string[]): string[] {
  const asks: string[] = [];
  let base = 0, open = false;
  for (const raw of sec) {
    if (!raw.trim()) { open = false; continue; }
    const indent = raw.length - raw.trimStart().length;
    if (open && indent > base) asks[asks.length - 1] += ` ${raw.trim().replace(/^[-*]\s+/, "")}`;
    else { asks.push(raw.trim()); base = indent; open = true; }
  }
  return asks;
}
const NO_ASK_RE = /^[-*\s]*(?:<(?![a-z][a-z0-9+.-]*:)[^>]*>|(?:\*\*|__)?(?:none|nothing|n\/a)(?![\w-]).*|\[[xX]\].*|~~.*)$/i;
function handoffItems(bucket: string, terminal: Set<string>): OwedItem[] | undefined {
  let best: { f: string; t: number } | undefined;
  for (const f of readdirSync(bucket)) {
    if (!f.endsWith("HANDOFF.md")) continue;
    const t = statSync(join(bucket, f)).mtimeMs;
    if (!best || t > best.t) best = { f, t };
  }
  const sec = best ? mdSection(utf8(join(bucket, best.f)), "Open operator items") : undefined;
  return sec && handoffAsks(sec).filter((l) => {
    if (NO_ASK_RE.test(l)) return false;
    const keys = l.match(/\b[A-Z][A-Z0-9]*-\d+\b/g);
    return !(keys && keys.every((k) => terminal.has(k)));
  })
    .map((l): OwedItem => {
      const answered = handoffAnswered(bucket, join(bucket, best!.f), l);
      const actor = answered ? "chief" : ownerOf(l, "operator");
      return { actor, source: "handoff", key: null, title: clip(l.replace(/^[-*]\s+/, ""), 140), ctx: best!.f,
        act: answered ? "the chief records the operator answer" : actor === "chief" ? "the chief acts on what the item names" : "answer the open item" };
    });
}
const POOL_HOLD_ACT = "record the operator's words (O- record) or a live wake (pr:, done: with a live owner), or dispatch it", HOLDS_TTL_MS = 30 * 60 * 1000;
type HoldRow = { key?: unknown; line?: unknown; verb?: unknown; class?: unknown; reason?: unknown; age_gen?: unknown; age_days?: unknown; words?: unknown; wake?: unknown };
function poolHoldItems(doc: string, open: Map<string, string>, env: Env): OwedItem[] | undefined {
  const file = join(env.TICK_STATE_DIR ?? join(env.HOME ?? "", ".himmel", "state"), `pool-holds-${basename(doc, ".md")}.json`);
  let rows: HoldRow[];
  try {
    if (Date.now() - statSync(file).mtimeMs > HOLDS_TTL_MS) return undefined;
    const got = JSON.parse(readText(file));
    if (!Array.isArray(got?.rows)) throw new Error("the pool-holds file holds no rows list");
    rows = got.rows;
  } catch (e) {
    if ((e as NodeJS.ErrnoException).code === "ENOENT") return undefined;
    throw e;
  }
  const lines = new Map<string, string>();
  for (const l of mdSection(readText(doc), "Live state") ?? []) {
    const value = l.startsWith("pool-disposition:") ? l.slice(17).trim() : "";
    const k = value.match(/^[A-Z]+-\d+(?= )/)?.[0];
    if (k && !lines.has(k)) lines.set(k, createHash("sha256").update(value).digest("hex").slice(0, 12));
  }
  const items: OwedItem[] = [], seen = new Set<string>();
  for (const r of rows) {
    const key = typeof r.key === "string" && /^[A-Z][A-Z0-9]*-\d+$/.test(r.key) ? r.key : undefined;
    if (!key || seen.has(key) || !lines.has(key)) continue;
    const verb = String(r.verb), wake = typeof r.wake === "string" ? r.wake : "", days = typeof r.age_days === "number" ? r.age_days : -1;
    let ctx: string, act: string, actor: OwedActor = "chief";
    if (lines.get(key) !== r.line) { ctx = `${verb} (unchecked: the line changed since the holds run)`; act = POOL_HOLD_ACT; }
    else if (r.class === "invalid") { ctx = `${verb}: ${String(r.reason)}`; act = POOL_HOLD_ACT; }
    else if (r.class === "no-authority" || r.class === "unchecked") {
      ctx = `${verb} since ${typeof r.age_gen === "number" && r.age_gen > 0 ? r.age_gen : 1} chief generations, with no operator words and no live holder`;
      if (r.class === "unchecked") ctx += ` (unchecked: ${String(r.reason)})`;
      act = POOL_HOLD_ACT;
    } else if (r.class === "authority") { ctx = `${verb} on the operator's words: "${String(r.words)}"`; act = "none, unless the words do not say this"; }
    else if (r.class === "wake" && days >= 7 && /(?:^|,)(?:pr[:-]|done:)/.test(wake)) { ctx = `${verb} on wake=${wake} for ${days} days`; act = "re-decide: dispatch it, or record the operator's words"; }
    else if (r.class === "wake") continue;
    else { ctx = `${verb} (unchecked: unknown hold class ${String(r.class)})`; act = "reconcile the hold evidence"; }
    if (lines.get(key) !== r.line || r.class === "invalid" || r.class === "unchecked" || !["no-authority", "authority", "wake"].includes(String(r.class))) actor = "unknown";
    else if (r.class === "authority") actor = typeof r.words === "string" && r.words.trim() ? "operator" : "unknown";
    seen.add(key);
    items.push({ actor, source: "pool hold", key, title: open.get(key) ?? key, ctx: clip(ctx, 200), act });
  }
  return items;
}
function chiefDocItems(doc: string, open: Map<string, string>, terminal: Set<string>, unknown: Set<string>, unread: string[], held: Set<string> = new Set()): OwedItem[] | undefined {
  const live = mdSection(readText(doc), "Live state");
  if (!live) return undefined;
  const items: OwedItem[] = [];
  for (const l of live) {
    const segs = l.startsWith("queue:") ? l.slice(6).split(" || ")[0].split(" | ") : l.startsWith("pool-disposition:") ? [l.slice(17)] : [];
    for (const s of segs.map((x) => x.trim()).filter((x) => OWED_RE.test(x))) {
      const key = s.match(/[A-Z][A-Z0-9]*-\d+/)?.[0];
      if (key && terminal.has(key)) continue;
      if (key && held.has(key) && l.startsWith("pool-disposition:")) continue;
      const known = !!key && open.has(key);
      const actor = key && (!known || unknown.has(key)) ? "unknown" : ownerOf(s, "chief");
      if (actor === "unknown" && key && !unknown.has(key)) unread.push(`chief doc ${key} status`);
      items.push({ actor, source: "chief doc", key: key ?? null, title: known ? open.get(key!)! : clip(s, 140), ctx: clip(s, 160),
        act: actor === "unknown" ? "reconcile the ticket status and responsible actor" : `the ${actor} acts on what the line names` });
    }
  }
  return items;
}
function undeliveredItems(doc: string, open: Map<string, string>): OwedItem[] {
  const lines = readText(doc).split("\n");
  const items: OwedItem[] = [], seen = new Set<string>();
  for (const l of lines) {
    const m = l.match(/^- (?:\d{1,2}:\d{2} )?OWED ([A-Za-z0-9_.-]+)(?: (.*))?$/);
    if (!m || seen.has(m[1])) continue;
    seen.add(m[1]);
    if (lines.some((x) => new RegExp(`^- (?:\\d{1,2}:\\d{2}Z? )?DELIVERED ${m[1].replace(/[.]/g, "\\.")} msg=\\d+ chat=-?\\d+(?: .*)?$`).test(x))) continue;
    const key = /^[A-Z][A-Z0-9]*-\d+$/.test(m[1]) && open.has(m[1]) ? m[1] : null;
    items.push({ actor: "chief", source: "owed undelivered", key, title: key ? open.get(key)! : clip(`${m[1]}: ${m[2] ?? ""}`.replace(/: $/, ""), 140),
      ctx: `${key ? `${clip(m[2] ?? m[1], 120)}: ` : ""}OWED ${m[1]} has no DELIVERED receipt in ${basename(doc)}`, act: `the chief sends it with chief-route.ts reply --owed ${m[1]}` });
  }
  return items;
}
const HELD_OVER_A_TICK_S = 30;
const heldOverATick = (recordWrittenAt: number, firstSeen: number) => recordWrittenAt - firstSeen >= HELD_OVER_A_TICK_S;
function unclosedItems(doc: string, env: Env): OwedItem[] {
  const file = join(env.TICK_STATE_DIR ?? join(env.HOME ?? "", ".himmel", "state"), `tick-unclosed-${basename(doc, ".md")}`);
  let rec: string, wrote: number;
  try { rec = readText(file); wrote = statSync(file).mtimeMs / 1000; } catch (e) {
    if ((e as NodeJS.ErrnoException).code === "ENOENT") return [];
    throw e;
  }
  const text = readText(doc);
  const items: OwedItem[] = [];
  for (const l of rec.split("\n")) {
    const [label, first, base] = l.trim().split(/\s+/);
    if (!label || !/^\d+$/.test(first ?? "") || !heldOverATick(wrote, Number(first))) continue;
    const disp = new RegExp(`^- (?:\\d{1,2}:\\d{2} )?(?:\\*\\*)?DISPOSITION ${label.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")} (?:closed(?:[^A-Za-z]|$)|parked [^ \\n]|given-up [^ \\n])`, "gm");
    if ((text.match(disp)?.length ?? 0) > (/^\d+$/.test(base ?? "") ? Number(base) : 0)) continue;
    items.push({ actor: "chief", source: "unclosed worker", key: null, label, since: Number(first), title: `${label} is finished and its window is still open`,
      ctx: `the tick has held it open since it was first seen, and ${basename(doc)} has no DISPOSITION bullet for it`,
      act: `the chief closes it, or records DISPOSITION ${label} closed, parked <wake> or given-up <reason>` });
  }
  return items;
}
export type LedgerRow = { id: string; kind: string; key?: unknown; actor?: unknown; action?: unknown; text?: unknown; source_id?: unknown; due?: unknown; next_action?: unknown; capability?: unknown; answers?: unknown; mark?: string; was: string[] };
type CloseRow = { superseded_by?: unknown; key?: unknown };
export function readLedger(bucket: string): { rows: LedgerRow[]; damaged: number } {
  let text: string;
  try { text = readText(join(bucket, "owed.jsonl")); } catch (e) { if ((e as NodeJS.ErrnoException).code === "ENOENT") return { rows: [], damaged: 0 }; throw e; }
  const adds = new Map<string, LedgerRow>(), closed = new Map<string, CloseRow>();
  let damaged = 0;
  for (const l of text.split("\n")) {
    if (!l.trim()) continue;
    let r: any = null;
    try { r = JSON.parse(l); } catch { }
    if (r?.op === "add" && typeof r.id === "string") adds.set(r.id, { ...r, was: [] });
    else if (r?.op === "close" && typeof r.ref === "string") { if (!closed.has(r.ref)) closed.set(r.ref, r); }
    else if (r?.op !== "correct") damaged++;
  }
  const newest = (id: string): string | null => {
    const passed = new Set<string>();
    for (let at: unknown = id; typeof at === "string" && adds.has(at) && !passed.has(at);) {
      passed.add(at);
      const close = closed.get(at);
      if (!close) return at;
      const rewoken = typeof close.key === "string" && close.key.startsWith("rewake:") ? close.key.slice("rewake:".length) : null;
      at = close.superseded_by ?? rewoken;
    }
    return null;
  };
  for (const id of closed.keys()) {
    const successor = adds.has(id) ? newest(id) : null;
    if (successor) adds.get(successor)!.was.push(id);
  }
  return { rows: [...adds.values()].filter((r) => !closed.has(r.id)), damaged };
}
export const openLedger = (bucket: string): LedgerRow[] => readLedger(bucket).rows;
export function ledgerItems(rows: LedgerRow[]): (OwedItem & { id: string; text: string })[] {
  return rows.filter((r) => r.actor === "operator").map((r) => {
    const key = typeof r.key === "string" && /^[A-Z][A-Z0-9]*-\d+$/.test(r.key) ? r.key : null, text = String(r.text ?? r.id);
    const actor = ownerOf(String(r.text ?? ""), "operator");
    return { id: r.id, text, actor, source: "owed ledger" as const, key, title: clip(text, 140), ctx: `${r.id} (${String(r.kind)}) in owed.jsonl`,
      act: actor === "chief" ? "the chief acts on what the row names" : r.kind === "proof" ? "run the proof" : "do what the row names" };
  });
}
export function newestChiefDoc(env: Env): string | undefined {
  if (env.HIMMEL_CHIEF_DOC) return env.HIMMEL_CHIEF_DOC;
  if (!env.HANDOVER_DIR) return undefined;
  let best: { p: string; t: number } | undefined;
  try {
    for (const e of readdirSync(env.HANDOVER_DIR, { withFileTypes: true })) {
      if (!e.isDirectory()) continue;
      const dir = join(env.HANDOVER_DIR, e.name, "himmel");
      try {
        for (const f of readdirSync(dir)) {
          if (!/-chief\.md$/.test(f)) continue;
          const t = statSync(join(dir, f)).mtimeMs;
          if (!best || t > best.t) best = { p: join(dir, f), t };
        }
      } catch { }
    }
  } catch { }
  return best?.p;
}
export function readOwed(env: Env, read: typeof readRoadmap = readRoadmap): Owed {
  const mirror = jiraMirrorDir(env), proj = env.JIRA_PROJECT_KEY || "HIMMEL";
  const doc = newestChiefDoc(env), bucket = env.HIMMEL_BUCKET_DIR || (doc ? dirname(doc) : undefined);
  const items: OwedItem[] = [], unread: string[] = [], why: string[] = [], skipped: string[] = [];
  const failed: string[] = [];
  const miss = (what: string, reason: string) => { unread.push(what); why.push(`${what}: ${reason}`); };
  const broke = (what: string, e: unknown) => { miss(what, (e as Error).message); if ((e as NodeJS.ErrnoException).code !== "ENOENT") failed.push(what); };
  const unsure = (what: string, reason: string) => { miss(what, reason); failed.push(what); };
  let running: string | undefined;
  const open = new Map<string, string>();
  const allOpen = new Map<string, string>();
  const terminalKeys = new Set<string>(), unknownKeys = new Set<string>();
  try {
    const r = read({ mirrorDir: mirror, projects: [{ key: proj, dir: mirror }], workers: { state: "absent" } });
    running = r.versions[r.cur]?.n.replace(new RegExp(` \\(${proj}\\)$`), "");
    const terminal = /^(done|resolved|closed|in public|won['’]?t do|won['’]?t fix)$/i;
    for (const t of r.tickets) {
      const key = t.id ?? `${proj}-${t.k}`;
      if (["done", "wont"].includes(t.b) || terminal.test(t.s.trim())) { terminalKeys.add(key); continue; }
      if (!["todo", "prog", "rev", "ci"].includes(t.b)) continue;
      let head = "";
      try { head = mirrorHead(join(mirror, `${key}.md`), proj); } catch (e) {
        unknownKeys.add(key); unsure(`${key} status`, (e as Error).message);
      }
      const category = head.match(/^statusCategory: (.*)$/m)?.[1];
      if (category !== undefined) {
        let parsed: unknown;
        try { parsed = JSON.parse(category); } catch { parsed = category; }
        if (typeof parsed !== "string") { unknownKeys.add(key); unsure(`${key} category`, "category is not text"); }
        else if (terminal.test(parsed.trim())) { terminalKeys.add(key); continue; }
        else if (!/^(to do|in progress)$/i.test(parsed.trim())) { unknownKeys.add(key); unsure(`${key} category`, "unrecognized raw category"); }
      }
      allOpen.set(key, t.t);
      if (t.v === r.cur) open.set(key, t.t);
    }
  } catch (e) { broke("open tickets", e); }
  const tryRead = (what: string, f: () => OwedItem[] | undefined, none: string) => {
    try { const got = f(); if (got) items.push(...got); else miss(what, none); } catch (e) { broke(what, e); }
  };
  if (!bucket) { miss("unsigned specs", "no bucket: no chief doc under the handover root, and HIMMEL_BUCKET_DIR is not set"); miss("handoff items", "no bucket"); miss("owed ledger", "no bucket"); }
  else {
    if (!running) miss("unsigned specs", "no running version");
    else tryRead("unsigned specs", () => specItems(bucket, running!, open, unknownKeys, skipped, unread, failed, env), "none");
    tryRead("handoff items", () => handoffItems(bucket, terminalKeys), `no Open operator items section in the newest HANDOFF under ${bucket}`);
    try { items.push(...ledgerItems(openLedger(bucket)).map(({ id: _id, text: _text, ...i }) => i)); } catch (e) { broke("owed ledger", e); }
  }
  if (!doc) miss("chief doc lines", "no chief doc: none found under the handover root, and HIMMEL_CHIEF_DOC is not set");
  else tryRead("chief doc lines", () => {
    let held: OwedItem[] | undefined;
    try { held = poolHoldItems(doc, open, env); } catch (e) { miss(POOL_HOLDS, (e as Error).message); held = []; }
    if (held === undefined) miss(POOL_HOLDS, "no pool-holds file for the chief doc in the tick's state dir");
    const live = chiefDocItems(doc, allOpen, terminalKeys, unknownKeys, unread, new Set((held ?? []).map((i) => i.key!))), more = [...undeliveredItems(doc, open), ...unclosedItems(doc, env)];
    if (live === undefined) miss("chief doc lines", "the chief doc has no Live state section");
    return [...(held ?? []), ...(live ?? []), ...more];
  }, "");
  return OWED_SOURCES.every((u) => unread.includes(u)) ? absent(why.join("; ")) : { state: "ok", items, unread, skipped, failed: [...failed, ...unread.filter((u) => /^chief doc \S+ status$/.test(u))] };
}

export async function readBoardExtras(env: Env, read: typeof readRoadmap = readRoadmap, asked?: string): Promise<BoardExtras> {
  const mirror = jiraMirrorDir(env);
  const file = driftFile(env);
  const registry = chainRegistry(env);
  const drift = file ? runReader(join(KIT, "drift-summary.mjs"), ["--json", "--drift", file, "--mirror-dir", mirror], env, "the drift summary")
    : Promise.resolve(absent("no saved drift run: none found under the handover root, and HIMMEL_FOCUS_DRIFT is not set"));
  if (!registry) {
    const none = absent("no chain registry: none found under the handover root, and HIMMEL_CHAIN_REGISTRY is not set");
    return { drift: await drift, chains: none, versionChains: none, prs: readPrs(env), owed: readOwed(env, read) };
  }
  const chainRead = (extra: string[]) => runReader(join(KIT, "chain-state.mjs"), ["--json", "--registry", registry, "--mirror", mirror, ...extra], env, "the chain read");
  const withBurn = (r: Record<string, unknown> | Absent) => ("tickets" in r ? { ...r, burn: burnDown(r as Parameters<typeof burnDown>[0]) } : r);
  const whole = chainRead([]);
  const vs = boardVersions(mirror, env, read);
  const bare = asked?.endsWith(` (${env.JIRA_PROJECT_KEY || "HIMMEL"})`) ? asked.slice(0, asked.lastIndexOf(" (")) : asked;
  const pick = "state" in vs ? undefined : bare && vs.names.includes(bare) ? bare : vs.running;
  const fell = !("state" in vs) && asked && pick !== bare ? { fellBack: { asked, to: vs.running ?? null } } : {};
  const forTab = "state" in vs ? Promise.resolve(vs) : (pick ? chainRead(["--version", pick]) : whole).then(withBurn).then((r) => ("tickets" in r ? { ...r, ...fell } : r));
  const [d, chains, versionChains, owed] = await Promise.all([drift, whole, forTab, readOwed(env, read)]);
  return { drift: d, chains, versionChains, prs: readPrs(env), owed };
}
