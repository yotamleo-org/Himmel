// line-rows.mjs - read-only rows for row.sh and line-pass.sh: `has <pr> <head>` (exit 0 when ready is recorded), or
// `waiting` ("now <epoch> rows <open PRs> ms <n>", then "<event id> <pr> <ready epoch>" oldest first). Exit 9: no usable database.
import { goSteps, now, openReader, resolveRoot } from '../../state/db.mjs';

const epoch = (iso) => Math.floor(Date.parse(iso) / 1000);

function open() {
  const db = openReader(resolveRoot().dbPath);
  if (db.prepare("SELECT value FROM meta WHERE key='enabled'").get()?.value !== '1') throw new Error('the state database is disabled');
  return db;
}

function has(db, pr, head) {
  return goSteps(db, { number: Number(pr) }).some((r) => r.head_sha === head && r.steps.includes('ready')) ? 0 : 1;
}

function waiting(db) {
  const prs = db.prepare("SELECT number, head FROM prs WHERE gh_state = 'open'").all();
  const heads = new Set(prs.map((p) => `${p.number} ${p.head}`));
  const ready = db.prepare(`SELECT id, ts FROM events WHERE subject=? AND kind='pr.go_step' AND json_extract(body,'$.number')=?
    AND json_extract(body,'$.head_sha')=? AND json_extract(body,'$.step')='ready' ORDER BY id LIMIT 1`);
  const out = goSteps(db)
    .filter((r) => heads.has(`${r.pr} ${r.head_sha}`) && r.steps.includes('ready') && !r.steps.includes('go-signed') && !r.steps.includes('merged'))
    .map((r) => ({ pr: r.pr, ...ready.get(r.ticket, r.pr, r.head_sha) }))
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
