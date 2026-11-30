#!/usr/bin/env bash
# scripts/usage/reread-report.sh -- per-session, per-hour table of cache re-read
# tokens from the Claude Code session transcripts. Read-only: it opens
# transcripts, never writes one and keeps no state.
#
# Usage:
#   reread-report.sh [--projects <dir>] [--day YYYY-MM-DD] [--json] [--top <n>]
#
# One row per (session, local hour): cache-read tokens, turns, the average
# context a turn re-read (input + cache read + cache write, summed per turn and
# divided by the turns) and the session's role. A session's subagent turns are
# folded into its row. Days and hours are local time (TZ is honoured).
#
# A session with no title has role unknown. A turn or title line that does not
# parse, a usage block the shared reader refuses and a turn with no usable
# timestamp are skipped and counted in totals.skipped_malformed.
#
# Exit: 0 printed, 2 a bad argument.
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
    if (e.isFile() && e.name.endsWith(".jsonl")) files.push({ path: join(root, slug.name, e.name), session: e.name.slice(0, -6), sub: false });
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
const sess = (id) => { if (!sessions.has(id)) sessions.set(id, { tc: null, ac: null, name: null }); return sessions.get(id); };

const recent = new Set();
for (const f of files) {
  try { f.old = Boolean(day) && statSync(f.path).mtimeMs < dayStartMs; } catch { unreadable += 1; f.old = true; f.gone = true; }
  if (!f.old) recent.add(f.session);
}

for (const f of files) {
  if (f.gone) continue;
  const titleOnly = f.old && !f.sub && recent.has(f.session);
  if (f.old && !titleOnly) continue;
  const seen = new Map();
  const previous = { get: (k) => seen.get(k) ?? null };
  const s = sess(f.session);
  let off = 0;
  const rl = createInterface({ input: createReadStream(f.path), crlfDelay: Infinity });
  try {
  for await (const line of rl) {
    const at = off; off += Buffer.byteLength(line) + 1;
    const isTurn = !titleOnly && line.includes("\"type\":\"assistant\"");
    const isTitle = !f.sub && (line.includes("\"type\":\"custom-title\"") || line.includes("\"type\":\"ai-title\""));
    if (!isTurn && !isTitle) continue;
    let r;
    try { r = JSON.parse(line); } catch { skipped += 1; continue; }
    if (r === null || typeof r !== "object") { skipped += 1; continue; }
    if (isTitle && r.type === "custom-title") { s.tc = line; if (typeof r.customTitle === "string") s.name = r.customTitle; continue; }
    if (isTitle && r.type === "ai-title") { s.ac = line; if (s.name === null && typeof r.aiTitle === "string") s.name = r.aiTitle; continue; }
    if (r.type !== "assistant" || !r.message || typeof r.message !== "object" || !r.message.usage) continue;
    let folded;
    try { folded = foldUsageCall(previous, r, at); } catch (e) { if (e instanceof UsageError) { skipped += 1; continue; } throw e; }
    if (folded.excluded) { seen.delete(folded.key); continue; }
    const hour = hourOf(r.timestamp);
    if (hour === null) { skipped += 1; continue; }
    const u = folded.next.usage;
    seen.set(folded.key, { ...folded.next, hour, ctx: u.input + u.cacheRead + u.cacheWrite5m + u.cacheWrite1h, cr: u.cacheRead });
  }
  } catch (e) {
    if (typeof e.code !== "string" || !/^E[A-Z]+$/.test(e.code)) throw e;
    unreadable += 1;
    continue;
  }
  for (const t of seen.values()) {
    if (day && !t.hour.startsWith(day)) continue;
    const k = `${f.session}|${t.hour}`;
    const c = cells.get(k) ?? { session: f.session, hour: t.hour, turns: 0, cache_read: 0, ctx: 0 };
    c.turns += 1; c.cache_read += t.cr; c.ctx += t.ctx;
    cells.set(k, c);
  }
}

const scratch = mkdtempSync(join(process.env.TMPDIR || tmpdir(), "reread-role."));
const roleOf = new Map();
try {
  for (const [id, s] of sessions) {
    const lines = [s.tc, s.ac].filter((l) => l !== null);
    if (lines.length === 0) { roleOf.set(id, "unknown"); continue; }
    const chunk = join(scratch, "chunk"); const meta = join(scratch, "meta.json");
    const text = lines.join("\n") + "\n";
    writeFileSync(chunk, text); writeFileSync(meta, JSON.stringify({ session: id }));
    try {
      const st = JSON.parse(execFileSync(process.execPath, [join(here, "phase-call-state.mjs"), "--chunk", chunk, "--start-offset", "0", "--end-offset", String(Buffer.byteLength(text)), "--meta", meta], { encoding: "utf8" }));
      roleOf.set(id, st.tc_class ?? st.ac_class ?? "unknown");
    } catch { roleErrors += 1; roleOf.set(id, "unknown"); }
  }
} finally { rmSync(scratch, { recursive: true, force: true }); }

const rows = [...cells.values()].map((c) => ({
  session: c.session, name: sessions.get(c.session)?.name ?? null, hour: c.hour, role: roleOf.get(c.session) ?? "unknown",
  turns: c.turns, cache_read: c.cache_read, avg_context: Math.round(c.ctx / c.turns),
})).sort((a, b) => b.cache_read - a.cache_read || a.session.localeCompare(b.session) || a.hour.localeCompare(b.hour));

const total = rows.reduce((n, r) => n + r.cache_read, 0);
const turns = rows.reduce((n, r) => n + r.turns, 0);
const share = (n) => (total === 0 ? 0 : Math.round((n * 1000) / total) / 10);
const group = (keyOf) => {
  const m = new Map();
  for (const r of rows) { const k = keyOf(r); const g = m.get(k) ?? { cache_read: 0, turns: 0 }; g.cache_read += r.cache_read; g.turns += r.turns; m.set(k, g); }
  return m;
};
const byRole = [...group((r) => r.role)].map(([role, g]) => ({ role, turns: g.turns, cache_read: g.cache_read, share: share(g.cache_read) })).sort((a, b) => b.cache_read - a.cache_read);
const bySession = [...group((r) => r.session)].map(([session, g]) => ({ session, name: sessions.get(session)?.name ?? null, role: roleOf.get(session) ?? "unknown", turns: g.turns, cache_read: g.cache_read, share: share(g.cache_read) })).sort((a, b) => b.cache_read - a.cache_read);
const report = {
  day: day || null, rows, by_role: byRole, top_sources: bySession.slice(0, 3),
  totals: { sessions: bySession.length, turns, cache_read: total, skipped_malformed: skipped, unreadable, role_errors: roleErrors },
};
if (unreadable > 0 || roleErrors > 0) process.stderr.write(`reread-report: ${unreadable} unreadable path(s), ${roleErrors} role lookup(s) failed: the report is incomplete\n`);

if (jsonOut === "1") { process.stdout.write(JSON.stringify(report) + "\n"); }
else {
  const lines = [];
  lines.push(`re-read report ${day || "all days"}: ${bySession.length} sessions, ${turns} turns, ${total} cache-read tokens, ${skipped} lines skipped`);
  lines.push("session   hour           role     turns   cache_read  avg_ctx  name");
  for (const r of rows.slice(0, +top)) lines.push(`${r.session.slice(0, 8)}  ${r.hour}  ${r.role.padEnd(7)} ${String(r.turns).padStart(6)} ${String(r.cache_read).padStart(12)} ${String(r.avg_context).padStart(8)}  ${r.name ?? ""}`);
  if (rows.length > +top) lines.push(`(${rows.length - +top} more rows: --top ${rows.length} or --json)`);
  lines.push("by role:");
  for (const g of byRole) lines.push(`  ${g.role.padEnd(8)} ${String(g.turns).padStart(7)} turns ${String(g.cache_read).padStart(13)} cache-read ${String(g.share).padStart(5)}%`);
  lines.push("top sources (share of the day cache-read tokens):");
  bySession.slice(0, 3).forEach((g, i) => lines.push(`  ${i + 1}. ${g.session.slice(0, 8)} ${g.role} ${g.name ?? ""} ${g.turns} turns ${g.cache_read} ${g.share}%`));
  process.stdout.write(lines.join("\n") + "\n");
}
'

exec "$NODE" --input-type=module -e "$PROGRAM" -- "$PROJECTS" "$HERE" "$DAY" "$JSON" "$TOP"
