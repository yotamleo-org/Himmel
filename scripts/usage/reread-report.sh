#!/usr/bin/env bash
# scripts/usage/reread-report.sh -- per-session, per-hour table of cache re-read tokens from the Claude Code transcripts.
# Read-only: it opens transcripts, never writes one and keeps no state. Usage: [--projects <dir>] [--day YYYY-MM-DD] [--json] [--top <n>]; local-time hours (TZ honoured); a call that stands in several files counts once, for the file that made it first (totals.copies_left_out); helpers under subagents/ have rows of their own, role helper; by_role hours are session-hours, each helper on its own; a malformed turn/title line is skipped and counted in totals.skipped_malformed, and a call with an unreadable usage block or no usable timestamp only if no good line of it is found in any file (totals.skipped_by_reason). Exit: 0 printed, 2 a bad argument.
# Platform guard: bash 3.2-safe wrapper + node.
set -uo pipefail

die() { echo "reread-report: $*" >&2; exit 2; }

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECTS="${HOME}/.claude/projects"
DAY=""
JSON=0
TOP=20

while [ $# -gt 0 ]; do
  case "$1" in
    --projects) [ -n "${2:-}" ] || die "--projects needs a directory"; PROJECTS="$2"; shift 2 ;;
    --day)      [ -n "${2:-}" ] || die "--day needs a date"; DAY="$2"; shift 2 ;;
    --top)      [ -n "${2:-}" ] || die "--top needs a number"; TOP="$2"; shift 2 ;;
    --json)     JSON=1; shift ;;
    *) die "unknown argument: $1" ;;
  esac
done
if [ -n "$DAY" ] && ! [[ "$DAY" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then die "--day must be YYYY-MM-DD: $DAY"; fi
[[ "$TOP" =~ ^[0-9]+$ ]] || die "--top must be a whole number: $TOP"
[ -d "$PROJECTS" ] && [ -r "$PROJECTS" ] || die "not a readable directory: $PROJECTS"

# shellcheck source=../lib/resolve-node.sh
. "$HERE/../lib/resolve-node.sh" || exit 1
NODE="$(resolve_node)" || die "node is required and was not found"

renice -n 19 -p $$ >/dev/null 2>&1 || true
if command -v ionice >/dev/null 2>&1; then ionice -c3 -p $$ >/dev/null 2>&1 || true; fi

# shellcheck disable=SC2016
PROGRAM='
import { createReadStream, readdirSync, statSync, mkdtempSync, writeFileSync, rmSync } from "node:fs";
import { createInterface } from "node:readline";
import { join, basename } from "node:path";
import { tmpdir } from "node:os";
import { execFileSync } from "node:child_process";
import { pathToFileURL } from "node:url";

const [root, here, day, jsonOut, top] = process.argv.slice(1);
const { foldUsageCall, UsageError } = await import(pathToFileURL(join(here, "..", "lanes", "model-price.mjs")).href);
const { callRank, isCopied, madeFirst } = await import(pathToFileURL(join(here, "copied-calls.mjs")).href);

const pad = (n) => String(n).padStart(2, "0");
const hourOf = (ts) => {
  if (typeof ts !== "string") return null;
  const d = new Date(ts);
  if (Number.isNaN(d.getTime())) return null;
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())} ${pad(d.getHours())}`;
};
const dayStart = day ? new Date(+day.slice(0, 4), +day.slice(5, 7) - 1, +day.slice(8, 10)) : null;
if (dayStart && (dayStart.getFullYear() !== +day.slice(0, 4) || dayStart.getMonth() !== +day.slice(5, 7) - 1 || dayStart.getDate() !== +day.slice(8, 10))) {
  process.stderr.write(`reread-report: --day is not a calendar date: ${day}\n`);
  process.exit(2);
}
const dayStartMs = dayStart ? dayStart.getTime() : 0;

const files = [];
let unreadable = 0;
let roleErrors = 0;
const dirs = (p) => {
  try { return readdirSync(p, { withFileTypes: true }); } catch (e) { if (e.code !== "ENOENT") unreadable += 1; return []; }
};
for (const slug of dirs(root)) {
  if (!slug.isDirectory()) continue;
  for (const e of dirs(join(root, slug.name))) {
    if (e.isFile() && e.name.endsWith(".jsonl")) files.push({ path: join(root, slug.name, e.name), session: e.name.slice(0, -6), sub: false, t3: slug.name.includes("--t3-worktrees-") });
    else if (e.isDirectory()) {
      for (const s of dirs(join(root, slug.name, e.name, "subagents"))) {
        if (s.isFile() && s.name.endsWith(".jsonl")) files.push({ path: join(root, slug.name, e.name, "subagents", s.name), session: e.name, sub: true });
      }
    }
  }
}

const cells = new Map();
const sessions = new Map();
let skipped = 0;
const sess = (id) => { if (!sessions.has(id)) sessions.set(id, { tc: null, ac: null, tcTitle: null, acTitle: null, name: null }); return sessions.get(id); };
const reasons = {};
const miss = (code) => { skipped += 1; reasons[code] = (reasons[code] ?? 0) + 1; };
const lost = new Map();
const found = new Set();
const refuse = (key, code) => {
  if (key.startsWith("o:")) miss(code);
  else if (!lost.has(key) || code < lost.get(key)) lost.set(key, code);
};
const calls = new Map();

const recent = new Set();
for (const f of files) {
  try { const st = statSync(f.path); f.born = st.birthtimeMs; f.old = Boolean(day) && st.mtimeMs < dayStartMs; } catch { unreadable += 1; f.old = true; f.gone = true; }
  if (!f.old) recent.add(f.session);
}

for (const f of files) {
  if (f.gone) continue;
  const titleOnly = f.old && !f.sub && recent.has(f.session);
  if (f.old && !titleOnly) continue;
  const seen = new Map();
  const previous = { get: (k) => seen.get(k) ?? null };
  const s = sess(f.session);
  if (f.t3) s.t3 = true;
  let off = 0;
  let first = Infinity;
  const rl = createInterface({ input: createReadStream(f.path), crlfDelay: Infinity });
  try {
  for await (const line of rl) {
    const at = off; off += Buffer.byteLength(line) + 1;
    const isTurn = !titleOnly && line.includes("\"type\":\"assistant\"");
    const isTitle = !f.sub && (line.includes("\"type\":\"custom-title\"") || line.includes("\"type\":\"ai-title\""));
    if (!isTurn && !isTitle) continue;
    let r;
    try { r = JSON.parse(line); } catch { miss("bad-json"); continue; }
    if (r === null || typeof r !== "object") { miss("not-an-object"); continue; }
    if (isTitle && r.type === "custom-title") { s.tc = line; if (typeof r.customTitle === "string") s.name = s.tcTitle = r.customTitle; continue; }
    if (isTitle && r.type === "ai-title") { s.ac = line; if (typeof r.aiTitle === "string") { s.acTitle = r.aiTitle; if (s.name === null) s.name = r.aiTitle; } continue; }
    if (r.type !== "assistant" || !r.message || typeof r.message !== "object" || !r.message.usage) continue;
    let folded;
    try { folded = foldUsageCall(previous, r, at); } catch (e) { if (e instanceof UsageError) { refuse(e.key, e.code); continue; } throw e; }
    if (folded.excluded) { seen.delete(folded.key); found.add(folded.key); continue; }
    const hour = hourOf(r.timestamp);
    if (hour === null) { refuse(folded.key, "no-timestamp"); continue; }
    first = Math.min(first, Date.parse(r.timestamp));
    const copy = isCopied(r) || (typeof r.sessionId === "string" && r.sessionId !== f.session);
    const u = folded.next.usage;
    seen.set(folded.key, { ...folded.next, hour, copy, ctx: u.input + u.cacheRead + u.cacheWrite5m + u.cacheWrite1h, cr: u.cacheRead, out: u.output });
  }
  } catch (e) {
    if (typeof e.code !== "string" || !/^E[A-Z]+$/.test(e.code)) throw e;
    unreadable += 1;
    continue;
  }
  for (const [key, t] of seen) {
    let id = `${f.path}|${key}`;
    if (!key.startsWith("o:")) id = key;
    const owner = { session: f.session, sub: f.sub, path: f.path, rank: callRank({ copy: t.copy, sub: f.sub, first, born: f.born, path: f.path }) };
    const had = calls.get(id);
    if (!had) { calls.set(id, { owner, use: t, files: 1 }); continue; }
    had.files += 1;
    if (madeFirst(owner.rank, had.owner.rank)) had.owner = owner;
    if (t.out > had.use.out || (t.out === had.use.out && t.hour > had.use.hour)) had.use = t;
  }
}

let copies = 0;
for (const [id, { owner, use, files: n }] of calls) {
  found.add(id);
  if (day && !use.hour.startsWith(day)) continue;
  copies += n - 1;
  const k = `${owner.session}|${use.hour}|${owner.sub}`;
  const c = cells.get(k) ?? { session: owner.session, sub: owner.sub, hour: use.hour, turns: 0, cache_read: 0, ctx: 0, active: new Set() };
  c.turns += 1; c.cache_read += use.cr; c.ctx += use.ctx; c.active.add(owner.sub ? owner.path : owner.session);
  cells.set(k, c);
}
for (const [key, code] of lost) if (!found.has(key)) miss(code);

const scratch = mkdtempSync(join(process.env.TMPDIR || tmpdir(), "reread-role."));
const roleOf = new Map();
try {
  for (const [id, s] of sessions) {
    const lines = [s.tc, s.ac].filter((l) => l !== null);
    if (lines.length === 0) { roleOf.set(id, s.t3 ? "worker" : "unknown"); continue; }
    const chunk = join(scratch, "chunk"); const meta = join(scratch, "meta.json");
    const text = lines.join("\n") + "\n";
    writeFileSync(chunk, text); writeFileSync(meta, JSON.stringify({ session: id }));
    try {
      const st = JSON.parse(execFileSync(process.execPath, [join(here, "phase-call-state.mjs"), "--chunk", chunk, "--start-offset", "0", "--end-offset", String(Buffer.byteLength(text)), "--meta", meta], { encoding: "utf8" }));
      roleOf.set(id, st.tc_class ?? st.ac_class ?? "unknown");
    } catch { roleErrors += 1; roleOf.set(id, "unknown"); }
  }
} finally { rmSync(scratch, { recursive: true, force: true }); }

const t3Role = (title) => {
  const cut = title.indexOf(":");
  const head = cut < 0 ? title : title.slice(0, cut);
  if (/^Linux Ship [A-Z]+-[0-9]+/i.test(head)) return "worker";
  if (!/^(E|Epoch |T)[0-9]+\b/i.test(head) && !(cut >= 0 && /^(sub-?chief|chief|(trust )?judge|critic|worker|builder)\b/i.test(head))) return "other";
  if (/\bsub-?chief\b/i.test(head)) return "sub-chief";
  if (/\b(judge|critic)\b/i.test(head)) return "judge";
  if (/\b(worker|builder)\b/i.test(head) || /^T[0-9]+-[A-Z]\b/.test(head)) return "worker";
  return /\bchief\b/i.test(head) ? "chief" : "other";
};
for (const [id, role] of roleOf) {
  const s = sessions.get(id);
  const title = s.tcTitle ?? s.acTitle;
  if (role !== "other" || title === null) continue;
  const named = t3Role(title);
  roleOf.set(id, named === "other" && s.t3 ? "worker" : named);
}

const sorted = [...cells.values()].map((c) => ({
  session: c.session, name: sessions.get(c.session)?.name ?? null, hour: c.hour, role: c.sub ? "helper" : roleOf.get(c.session) ?? "unknown",
  turns: c.turns, cache_read: c.cache_read, avg_context: Math.round(c.ctx / c.turns), ctx: c.ctx, active: c.active.size,
})).sort((a, b) => b.cache_read - a.cache_read || a.session.localeCompare(b.session) || a.hour.localeCompare(b.hour) || a.role.localeCompare(b.role));
const rows = sorted.map(({ ctx, active, ...r }) => r);

const total = rows.reduce((n, r) => n + r.cache_read, 0);
const turns = rows.reduce((n, r) => n + r.turns, 0);
const share = (n) => (total === 0 ? 0 : Math.round((n * 1000) / total) / 10);
const group = (keyOf) => {
  const m = new Map();
  for (const r of sorted) { const k = keyOf(r); const g = m.get(k) ?? { cache_read: 0, turns: 0, ctx: 0, hours: 0 }; g.cache_read += r.cache_read; g.turns += r.turns; g.ctx += r.ctx; g.hours += r.active; m.set(k, g); }
  return m;
};
const byRole = [...group((r) => r.role)].map(([role, g]) => ({ role, turns: g.turns, cache_read: g.cache_read, share: share(g.cache_read), hours: g.hours, cache_read_per_hour: Math.round(g.cache_read / g.hours), avg_context: Math.round(g.ctx / g.turns) })).sort((a, b) => b.cache_read - a.cache_read);
const bySession = [...group((r) => r.session)].map(([session, g]) => ({ session, name: sessions.get(session)?.name ?? null, role: roleOf.get(session) ?? "unknown", turns: g.turns, cache_read: g.cache_read, share: share(g.cache_read) })).sort((a, b) => b.cache_read - a.cache_read);
const report = {
  day: day || null, rows, by_role: byRole, top_sources: bySession.slice(0, 3),
  totals: { sessions: bySession.length, turns, cache_read: total, skipped_malformed: skipped, skipped_by_reason: reasons, copies_left_out: copies, unreadable, role_errors: roleErrors },
};
if (unreadable > 0 || roleErrors > 0) process.stderr.write(`reread-report: ${unreadable} unreadable path(s), ${roleErrors} role lookup(s) failed: the report is incomplete\n`);

if (jsonOut === "1") { process.stdout.write(JSON.stringify(report) + "\n"); }
else {
  const lines = [];
  const why = Object.keys(reasons).sort().map((k) => `${k} ${reasons[k]}`).join(", ");
  lines.push(`re-read report ${day || "all days"}: ${bySession.length} sessions, ${turns} turns, ${total} cache-read tokens, ${copies} copies left out, ${skipped} skipped${why ? ` (${why})` : ""}`);
  lines.push("session   hour           role       turns   cache_read  avg_ctx  name");
  for (const r of rows.slice(0, +top)) lines.push(`${r.session.slice(0, 8)}  ${r.hour}  ${r.role.padEnd(9)} ${String(r.turns).padStart(6)} ${String(r.cache_read).padStart(12)} ${String(r.avg_context).padStart(8)}  ${r.name ?? ""}`);
  if (rows.length > +top) lines.push(`(${rows.length - +top} more rows: --top ${rows.length} or --json)`);
  lines.push("by role:");
  for (const g of byRole) lines.push(`  ${g.role.padEnd(9)} ${String(g.turns).padStart(7)} turns ${String(g.cache_read).padStart(13)} cache-read ${String(g.share).padStart(5)}% ${String(g.hours).padStart(5)} session-hours ${String(g.cache_read_per_hour).padStart(11)} cache-read/hour ${String(g.avg_context).padStart(8)} context/call`);
  lines.push("top sources (share of the day cache-read tokens):");
  bySession.slice(0, 3).forEach((g, i) => lines.push(`  ${i + 1}. ${g.session.slice(0, 8)} ${g.role} ${g.name ?? ""} ${g.turns} turns ${g.cache_read} ${g.share}%`));
  process.stdout.write(lines.join("\n") + "\n");
}
'

exec "$NODE" --input-type=module -e "$PROGRAM" -- "$PROJECTS" "$HERE" "$DAY" "$JSON" "$TOP"
