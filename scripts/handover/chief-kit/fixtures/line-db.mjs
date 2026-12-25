// line-db.mjs - a scratch state database for the READY-row suite, its evidence driver and the cost run.
// Needs HIMMEL_STATE_DB_DIR, HIMMEL_TMP_ROOT and HOME inside the scratch root; refuses the live database.
//   init | pr <n> <head> | step <n> <head> <step> | count | bulk <open PRs>
import * as D from '../../../state/db.mjs';

const R = D.resolveRoot({ create: true });
if (!R.override) throw new Error('line-db: set HIMMEL_STATE_DB_DIR; the live database is not a fixture');
const db = D.openWriter(R.dbPath, { create: true });
const SYS = { actor: 'fixture', actor_role: 'system', trust: 'system', source: 'test' };
const life = (build) => D.transact(db, build, { lifecycle: true });
const seen = (tx, n, head) => tx.append({ ...SYS, kind: 'pr.seen', subject: `pr:${n}`, body: { repo: 'example/repo', number: n, branch: `feat/demo-${n}`, author: 'demo', is_draft: 0, is_fork: 0, created_at: '2026-01-01T00:00:00Z', head } });
const step = (tx, n, head, name) => D.setGoStep(tx, { ticket: `DEMO-${n}`, number: n, head_sha: head, step: name }, SYS);

const [verb, a, b, c] = process.argv.slice(2);
if (verb === 'init') {
  D.migrate(db);
  life((tx) => tx.append({ ...SYS, kind: 'state.enable', subject: 'state', body: { generation: 1, scopes: [] } }));
} else if (verb === 'pr') life((tx) => seen(tx, Number(a), b));
else if (verb === 'step') life((tx) => step(tx, Number(a), b, c));
else if (verb === 'count') console.log(db.prepare("SELECT count(*) AS n FROM events WHERE kind='pr.go_step'").get().n);
else if (verb === 'bulk') {
  life((tx) => {
    for (let n = 1; n <= Number(a); n++) {
      const head = String(n).padStart(40, '0');
      seen(tx, n, head);
      step(tx, n, head, 'ready');
    }
  });
} else throw new Error(`line-db: unknown verb ${verb}`);
