// line-rows.mjs - read-only rows for row.sh and line-pass.sh: `has <pr> <head>` (exit 0 when ready is recorded), or
// `waiting` ("now <epoch> rows <open PRs> ms <n>", then "<event id> <pr> <ready epoch>" oldest first; no merged PR, none on merge-hold). Exit 9: no usable database.
import fs from 'node:fs';
import path from 'node:path';
import { now, openReader, resolveRoot } from '../../state/db.mjs';

const epoch = (iso) => Math.floor(Date.parse(iso) / 1000);

function open() {
  const db = openReader(resolveRoot().dbPath);
  if (db.prepare("SELECT value FROM meta WHERE key='enabled'").get()?.value !== '1') throw new Error('the state database is disabled');
  return db;
}

function stepByRecorderKey(db) {
  const q = db.prepare("SELECT id, ts FROM events WHERE source_key = ? AND kind = 'pr.go_step'");
  return (step, pr, head) => q.get(`go-${step}-${pr}-${head}`);
}

function has(db, pr, head) {
  return stepByRecorderKey(db)('ready', pr, head) ? 0 : 1;
}

function holds(repo) {
  try {
    const { chiefs } = JSON.parse(fs.readFileSync(path.join(process.env.HOME, '.himmel/state/cp/chief-target.json'), 'utf8'));
    const { doc } = Object.values(chiefs).find((c) => c.state === 'active' && c.primary === true && c.doc && c.nwo?.toLowerCase() === repo.toLowerCase());
    const live = `\n${fs.readFileSync(doc, 'utf8')}`.split('\n## Live state\n')[1].split('\n## ')[0];
    const lines = [...live.matchAll(/^[ \t]*(?:[-*+][ \t]+)?merge-hold:(.*)$/gm)].map((m) => m[1]);
    return new Set(lines.join(' ').split(/[\s,;`]+/).map((t) => t.replace(/^#/, '')));
  } catch {
    return new Set();
  }
}

function waiting(db) {
  const prs = db.prepare("SELECT repo, number, head, ticket FROM prs WHERE gh_state = 'open'").all();
  const step = stepByRecorderKey(db);
  const held = new Map([...new Set(prs.map((p) => p.repo))].map((repo) => [repo, holds(repo)]));
  const merged = db.prepare("SELECT 1 FROM events WHERE source_key GLOB ? AND kind = 'pr.go_step'");
  const out = prs
    .filter((p) => !['all', String(p.number), p.ticket].some((k) => held.get(p.repo).has(k)) && !merged.get(`go-merged-${p.number}-*`))
    .map((p) => ({ pr: p.number, head: p.head, ...step('ready', p.number, p.head) }))
    .filter((m) => m.id && !step('go-signed', m.pr, m.head))
    .sort((a, b) => a.id - b.id)
    .map((m) => `${m.id} ${m.pr} ${epoch(m.ts)}`);
  console.log([`now ${epoch(now())} rows ${prs.length} ms ${Math.round(process.uptime() * 1000)}`, ...out].join('\n'));
  return 0;
}

try {
  const [verb, pr, head] = process.argv.slice(2);
  if (verb === 'has') process.exitCode = has(open(), pr, head);
  else if (verb === 'waiting') process.exitCode = waiting(open());
  else { console.error('line-rows: has <pr> <head> | waiting'); process.exitCode = 2; }
} catch (e) {
  console.error(`line-rows: ${e.message}`);
  process.exitCode = 9;
}
