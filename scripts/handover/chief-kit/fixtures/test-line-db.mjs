// Promise: the READY-row suite, its evidence driver and the cost run build a scratch state database, never the live one.
// Needs HIMMEL_STATE_DB_DIR, HIMMEL_TMP_ROOT and HOME inside the scratch root; refuses the live database.
//   init | pr <n> <head> | step <n> <head> <step> [ticket] | run <run_id> <head> [ticket] [state] | count | bulk <open PRs> [older merged PRs]
import * as D from '../../../state/db.mjs';

const R = D.resolveRoot({ create: true });
if (!R.override) throw new Error('line-db: set HIMMEL_STATE_DB_DIR; the live database is not a fixture');
const db = D.openWriter(R.dbPath, { create: true });
const SYS = { actor: 'fixture', actor_role: 'system', trust: 'system', source: 'test' };
const life = (build) => D.transact(db, build, { lifecycle: true });
const seen = (tx, n, head, gh_state = 'open') => tx.append({ ...SYS, kind: 'pr.seen', subject: `pr:${n}`, body: { repo: 'example/repo', number: n, branch: `feat/demo-${n}`, author: 'demo', is_draft: 0, is_fork: 0, created_at: '2026-01-01T00:00:00Z', head, gh_state } });
const step = (tx, n, head, name, ticket = `DEMO-${n}`) => D.setGoStep(tx, { ticket, number: n, head_sha: head, step: name }, { ...SYS, source_key: `go-${name}-${n}-${head}` });

const [verb, a, b, c, d] = process.argv.slice(2);
if (verb === 'init') {
  D.migrate(db);
  life((tx) => tx.append({ ...SYS, kind: 'state.enable', subject: 'state', body: { generation: 1, scopes: [] } }));
} else if (verb === 'pr') life((tx) => seen(tx, Number(a), b));
else if (verb === 'step') life((tx) => step(tx, Number(a), b, c, d));
else if (verb === 'run') life((tx) => {
  const id = `r-${tx.get('SELECT coalesce(max(id),0)+1 AS n FROM events').n}`;
  const state = d === 'red' ? 'red' : 'green';
  const suite = 'scripts/demo/test-example.sh';
  const data = { run_id: a, commit: b, ticket: c ?? 'DEMO-7', dirty: d === 'dirty', suites: [suite],
    results: { [suite]: state === 'green' ? 'PASS' : 'FAIL' }, ended: D.now() };
  const who = d === 'claim' ? { actor: 'worker', actor_role: 'worker', trust: 'claim' }
    : { actor: 'import-runs', actor_role: 'cron', trust: 'exec' };
  tx.append({ ...who, source: 'row', kind: 'row.open', subject: id,
    body: { id, type: 'run', state: d === 'claim' ? undefined : state, data }, source_key: D.rowKey({ id, prev: 0, state: 'open' }) });
});
else if (verb === 'count') console.log(db.prepare("SELECT count(*) AS n FROM events WHERE kind='pr.go_step'").get().n);
else if (verb === 'bulk') {
  life((tx) => {
    for (let n = Number(a) + 1; n <= Number(a) + Number(b ?? 0); n++) {
      const head = String(n).padStart(40, '0');
      seen(tx, n, head, 'merged');
      for (const name of ['ready', 'judge', 'go-signed', 'merged']) step(tx, n, head, name);
    }
    for (let n = 1; n <= Number(a); n++) {
      const head = String(n).padStart(40, '0');
      seen(tx, n, head);
      step(tx, n, head, 'ready');
    }
  });
} else throw new Error(`line-db: unknown verb ${verb}`);
