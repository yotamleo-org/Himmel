// line-rows.mjs - read-only rows for row.sh and line-pass.sh: `has <pr> <head>` (exit 0 when ready is recorded), or
// `waiting` ("now <epoch> rows <open PRs> ms <n>", then "<event id> <pr> <ready epoch>" oldest first). Exit 9: no usable database.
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

function waiting(db) {
  const prs = db.prepare("SELECT number, head FROM prs WHERE gh_state = 'open'").all();
  const step = stepByRecorderKey(db);
  const out = prs
    .map((p) => ({ pr: p.number, head: p.head, ...step('ready', p.number, p.head) }))
    .filter((m) => m.id && !step('go-signed', m.pr, m.head) && !step('merged', m.pr, m.head))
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
