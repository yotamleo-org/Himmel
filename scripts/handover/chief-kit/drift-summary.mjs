#!/usr/bin/env node
// scripts/handover/chief-kit/drift-summary.mjs - sorts the saved focus-drift.txt into real drift,
// known checker bug and transient, and reports whether the saved run is stale or unknown and which
// mode the tracker is in. Read only: it never runs the drift pass and writes nothing.
//
// Usage: drift-summary.mjs --json [--drift <focus-drift.txt>] [--known <tsv>] [--mirror-dir <dir>]
//                          [--now <epoch>] [--stale-after <seconds>]
//   --drift       default $HIMMEL_FOCUS_DRIFT; a missing file reports file.exists=false
//   --known       the known-checker-bugs TSV (env DRIFT_SUMMARY_KNOWN, else the one beside this script):
//                 checker<TAB>class<TAB>key<TAB>edited-at, `#` lines skipped; class may be `unset`
//   --mirror-dir  the Jira mirror holding <checker>.md (default $HOME/.himmel/state/jira-mirror/<project>)
//   --stale-after seconds a saved run stays fresh (default 10800)
//
// A row is one `CLASS KEY detail | writer=… | fix=…` line of status-drift.sh; the last line is
// `sdrift=<n>:<sig>` or `sdrift=unknown`. A row is KNOWN when the TSV pairs its key with its class
// (or with `unset`, a pair that came in from Jira) AND the checker ticket's mirror status is not Done
// (E23). It is TRANSIENT when it is an unpaired WORKER-COMMENT row (the comment lags a marker and
// the next sweep heals it). It is WAITING when it is an AWAITING row ending in ` | wait=<who>` (a
// release-manager ruling wait; a started ticket with no live owner is never waiting, whatever date it
// carries, so its UNOWNED row is REAL): `waiting` holds it and `real` never does. It is EXEMPT when
// its class is HELD-STALE (a worker's lock that is stale and not proven dead): `exempt` holds it
// and `real` never does. An UNOWNED row
// carrying the mark, an AWAITING row without it or with a malformed who is REAL. Every other row is
// REAL and counts at once (K2): nothing waits for a second run. A checker ticket whose status
// cannot be read keeps its rows REAL. `unowned` is the sorted unique keys of the REAL UNOWNED rows
// (the STALE list focus-refresh.sh hands the tracker and the tick), with the keys of the REAL
// CLOSE-OR-DISPATCH rows (that row replaces the key's UNOWNED row, so the key stays on the list);
// `closeOrDispatch` is the sorted unique keys of those rows alone; `delivered` is the sorted unique keys of the REAL
// DELIVERED rows, and `deliveredPartial` is true when the pass printed a `HEALTH - delivered:` row (the class was
// skipped or did not check every candidate, so the list is not the whole set); `unknown` and `stale` say how
// complete it is.
//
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
const argv = process.argv.slice(2);
for (let i = 0; i < argv.length; i += 1) {
  const a = argv[i];
  if (a === '--json') { opt.json = true; continue; }
  if (!['--drift', '--known', '--mirror-dir', '--now', '--stale-after'].includes(a) || i + 1 >= argv.length) usage();
  opt[a.slice(2)] = argv[(i += 1)];
}
if (!opt.json) usage();

const driftFile = opt.drift || process.env.HIMMEL_FOCUS_DRIFT || '';
const knownFile = opt.known || process.env.DRIFT_SUMMARY_KNOWN || path.join(HERE, 'known-checker-bugs.tsv');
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

// a side input that cannot be read reads as absent: the mode falls to its default, a pairing or a
// checker status goes unknown, and the rows stay real
function softText(file) {
  try { return readText(file); } catch { return null; }
}

// himmel.conf.local, then himmel.conf: the first layer that sets the key non-empty wins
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

// the checker ticket's status category from the mirror; 'unknown' when it cannot be read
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
