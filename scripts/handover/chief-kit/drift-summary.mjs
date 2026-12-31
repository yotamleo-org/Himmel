#!/usr/bin/env node
// scripts/handover/chief-kit/drift-summary.mjs - sorts the saved focus-drift.txt into real drift,
// known checker bug and transient, and reports whether the saved run is stale or unknown and which
// mode the tracker is in.
// Platform guard: Node only (shell-only harness).
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const TEAM_KEY = 'HIMMEL_TRACKER_TEAM_MODE';
const TRANSIENT_CLASSES = new Set(['WORKER-COMMENT']);
const WAIT_ROW = /^AWAITING .* \| wait=(chief|operator|[a-z][a-z0-9-]{0,31})$/;

function usage() {
  process.stderr.write('usage: drift-summary.mjs --json [--drift <file>] [--known <tsv>] [--mirror-dir <dir>] [--now <epoch>] [--stale-after <seconds>]\n');
  process.exit(2);
}

const opt = { json: false };
if (['-h', '--help'].includes(process.argv[2])) {
  process.stdout.write(`drift-summary.mjs - sort the saved drift report into real drift, known checker bugs and transient rows.

usage: drift-summary.mjs --json [--drift FILE] [--known TSV] [--mirror-dir DIR] [--now EPOCH]
                         [--stale-after SECONDS]

It only reads the saved report; it starts no new pass. A row is
  known      a known checker bug whose ticket is not Done
  transient  an unpaired WORKER-COMMENT row, the next pass clears it
  waiting    an AWAITING row that names whom it waits for
  exempt     a HELD-STALE row
  real       every other row, and it counts at once
stale and unknown say how far the report can be trusted.

  --known        checker, class, key and edit time, tab-separated; the class may be unset
  --mirror-dir   the Jira mirror (default: the project's)
  --stale-after  how old the saved report may be (default 10800)

env:  HIMMEL_FOCUS_DRIFT   the default of --drift
      DRIFT_SUMMARY_KNOWN  the default of --known (else ~/.himmel/state/known-checker-bugs.tsv)
exit: 0; 2 usage
`);
  process.exit(0);
}
const argv = process.argv.slice(2);
for (let i = 0; i < argv.length; i += 1) {
  const a = argv[i];
  if (a === '--json') { opt.json = true; continue; }
  if (!['--drift', '--known', '--mirror-dir', '--now', '--stale-after'].includes(a) || i + 1 >= argv.length) usage();
  opt[a.slice(2)] = argv[(i += 1)];
}
if (!opt.json) usage();

const driftFile = opt.drift || process.env.HIMMEL_FOCUS_DRIFT || '';
const knownFile = opt.known || process.env.DRIFT_SUMMARY_KNOWN || path.join(os.homedir(), '.himmel/state/known-checker-bugs.tsv');
const projectMirrorDir = () => {
  try {
    return execFileSync('bash', ['-c', '. "$1/jira-project.sh" && jira_mirror_dir', 'drift-summary', path.join(HERE, '../../lib')],
      { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim();
  } catch { return ''; }
};
const mirrorDir = opt['mirror-dir'] || projectMirrorDir();
const now = /^\d+$/.test(opt.now || '') ? Number(opt.now) : Math.floor(Date.now() / 1000);
const staleAfter = /^\d+$/.test(opt['stale-after'] || '') ? Number(opt['stale-after']) : 10800;

function readText(file) {
  try { return fs.readFileSync(file, 'utf8'); } catch (e) { if (e.code === 'ENOENT') return null; throw e; }
}

function softText(file) {
  try { return readText(file); } catch { return null; }
}

function readMode() {
  const dir = process.env.HIMMEL_CONFIG_DIR || path.join(os.homedir(), '.himmel');
  for (const file of [path.join(dir, 'himmel.conf.local'), path.join(dir, 'himmel.conf')]) {
    const raw = softText(file);
    if (raw === null) continue;
    for (const line of raw.split('\n')) {
      const m = line.trim().match(new RegExp(`^${TEAM_KEY}\\s*=\\s*(.*)$`));
      const v = m ? m[1].replace(/\s+#.*$/, '').replace(/^["']|["']$/g, '').trim().toLowerCase() : '';
      if (v) return { mode: ['on', '1', 'true'].includes(v) ? 'team' : 'single-user', modeSource: file };
    }
  }
  return { mode: 'single-user', modeSource: 'default' };
}

function readKnown() {
  const raw = softText(knownFile) || '';
  const rows = [];
  for (const line of raw.split('\n')) {
    if (!line.trim() || line.startsWith('#')) continue;
    const [checker, cls, key, editedAt] = line.split('\t');
    if (checker && cls && key) rows.push({ checker, class: cls, key, editedAt: editedAt || '' });
  }
  return rows;
}

const statusCache = new Map();
function checkerStatus(key) {
  if (!statusCache.has(key)) {
    const raw = softText(path.join(mirrorDir, `${key}.md`));
    const m = raw && raw.match(/^statusCategory:\s*"?([^"\n]*?)"?\s*$/m);
    statusCache.set(key, m && m[1] ? m[1] : 'unknown');
  }
  return statusCache.get(key);
}

const out = {
  file: { path: driftFile, exists: false, writtenAt: null, writtenHm: null },
  sdrift: null, unknown: false, stale: false,
  ...readMode(),
  real: [], known: [], transient: [], waiting: [], exempt: [],
  checkers: [], unowned: [], closeOrDispatch: [], delivered: [], deliveredPartial: false,
};

const raw = driftFile ? readText(driftFile) : null;
if (raw !== null) {
  const st = fs.statSync(driftFile);
  const written = Math.floor(st.mtimeMs / 1000);
  const d = new Date(written * 1000);
  const p2 = (n) => String(n).padStart(2, '0');
  out.file = { path: driftFile, exists: true, writtenAt: written, writtenHm: `${p2(d.getHours())}:${p2(d.getMinutes())}` };
  out.stale = now - written > staleAfter;

  const lines = raw.split('\n').filter((l) => l.trim());
  const last = lines.length ? lines[lines.length - 1] : '';
  const m = last.match(/^sdrift=(.+)$/);
  out.sdrift = m ? m[1] : null;
  out.unknown = !m || !/^\d+:\S+$/.test(m[1]);

  const known = readKnown();
  for (const line of m ? lines.slice(0, -1) : lines) {
    const r = line.match(/^([A-Z][A-Z-]*) (\S+)(?: |$)/);
    if (!r) continue;
    const row = { class: r[1], key: r[2], line };
    if (line.startsWith('HEALTH - delivered:')) out.deliveredPartial = true;
    if (r[1] === 'AWAITING' && WAIT_ROW.test(line)) {
      out.waiting.push(row);
      continue;
    }
    if (r[1] === 'HELD-STALE') {
      out.exempt.push(row);
      continue;
    }
    const pairs = known.filter((k) => k.key === row.key && (k.class === row.class || k.class === 'unset'));
    const open = pairs.find((k) => !['Done', 'unknown'].includes(checkerStatus(k.checker)));
    if (open) {
      out.known.push({ ...row, checker: open.checker, checkerStatus: checkerStatus(open.checker) });
    } else if (!pairs.length && TRANSIENT_CLASSES.has(row.class)) {
      out.transient.push(row);
    } else {
      out.real.push(row);
    }
  }
  out.checkers = [...new Set(out.known.map((k) => k.checker))];
  out.unowned = [...new Set(out.real.filter((r) => r.class === 'UNOWNED' || r.class === 'CLOSE-OR-DISPATCH').map((r) => r.key))].sort();
  out.closeOrDispatch = [...new Set(out.real.filter((r) => r.class === 'CLOSE-OR-DISPATCH').map((r) => r.key))].sort();
  out.delivered = [...new Set(out.real.filter((r) => r.class === 'DELIVERED').map((r) => r.key))].sort();
}
out.counts = { real: out.real.length, known: out.known.length, transient: out.transient.length, waiting: out.waiting.length, exempt: out.exempt.length };

process.stdout.write(`${JSON.stringify(out)}\n`);
