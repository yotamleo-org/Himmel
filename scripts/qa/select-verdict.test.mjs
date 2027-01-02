import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { join } from 'node:path';
import { test } from 'node:test';
import { bundle, put, repoWith, scratch } from './qa-fixtures.mjs';
import { HERE } from './qa-lib.mjs';
import { select } from './qa-select.mjs';
import { INFRA, productCredit, validateBundle } from './qa-verdict.mjs';

const refused = (over, dir = null) => validateBundle(bundle(over), dir).join('; ');

test('the selector is deterministic and does not depend on path order', () => {
  const paths = ['scripts/handover/queue-lock.sh', 'scripts/config-ui/status-db.ts', 'docs/internals/model-check.md'];
  const a = JSON.stringify(select(paths));
  assert.equal(JSON.stringify(select([...paths].reverse())), a);
  assert.equal(JSON.stringify(select([...paths, paths[0]])), a);
});

test('each level is chosen for its own surface, with the rule and the matched path', () => {
  assert.equal(select(['docs/internals/model-check.md']).level, 'Q0');
  assert.equal(select([]).reason, 'the diff is empty');
  const page = select(['scripts/config-ui/status-db.ts']);
  assert.deepEqual([page.level, page.rules[0].rule, page.rules[0].matched], ['Q1', 'config-ui', ['scripts/config-ui/status-db.ts']]);
  assert.equal(select(['scripts/config-ui/public/status.css']).level, 'Q0');
  const lock = select(['scripts/handover/queue-lock.sh']);
  assert.equal(lock.level, 'Q2');
  assert.ok(lock.rules.some((r) => r.rule === 'path-check:queue-lock'));
  assert.ok(select(['scripts/handover/chief-kit/ticket-hold.sh']).rules.some((r) => r.rule === 'model:ticket-ownership'));
  assert.equal(select(['scripts/hooks/readiness-session.sh', 'scripts/config-ui/status-db.ts']).level, 'Q3');
});

test('a path that leaves the repository is refused', () => {
  for (const p of ['../x', '/etc/passwd', 'a/../b', 'a\nb']) assert.throws(() => select([p]), /plain repo-relative/);
});

test('--base and --head read renames from both names', (t) => {
  const dir = join(scratch(t), 'repo');
  const text = 'line\n'.repeat(40);
  const [base] = repoWith(dir, [{ 'scripts/handover/queue-lock.sh': text }]);
  execFileSync('git', ['-C', dir, 'mv', 'scripts/handover/queue-lock.sh', 'scripts/handover/other.sh']);
  execFileSync('git', ['-C', dir, '-c', 'user.name=t', '-c', 'user.email=t', '-c', 'commit.gpgsign=false', '-c', 'core.hooksPath=/dev/null', 'commit', '-qm', 'm']);
  const r = spawnSync(process.execPath, [join(HERE, 'qa-select.mjs'), '--repo', dir, '--base', base, '--head', 'HEAD', '--json'], { encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(JSON.parse(r.stdout).level, 'Q2');
  assert.equal(spawnSync(process.execPath, [join(HERE, 'qa-select.mjs'), '--repo', dir, '--base', 'nope', '--head', 'HEAD']).status, 2);
});

test('a complete CONFIRMED bundle is accepted and its artifacts are checked by hash', (t) => {
  const dir = scratch(t);
  put(dir, 'page.txt', 'page');
  assert.deepEqual(validateBundle(bundle(), dir), []);
  put(dir, 'page.txt', 'changed');
  assert.match(refused({}, dir), /does not match its sha256/);
  assert.match(refused({ artifacts: [{ path: '../page.txt', sha256: 'c'.repeat(64) }] }, dir), /stay beside the bundle/);
});

test('prose is refused: CONFIRMED needs a command, two breaches, both observables, a control and hashes', () => {
  const b = bundle();
  assert.match(refused({ repro: undefined, artifacts: [], control: undefined, reason: 'I read the code and it is clearly wrong' }), /prose is not evidence.*reproducible command.*passing control/);
  assert.match(refused({ repro: { ...b.repro, cmd: ' ' } }), /reproducible command or schedule/);
  assert.deepEqual(validateBundle(bundle({ repro: { ...b.repro, cmd: undefined, schedule: 'A acquires, B breaks, A releases' } })), []);
  assert.match(refused({ repro: { ...b.repro, actual: b.repro.expected } }), /are the same/);
  assert.match(refused({ repro: { ...b.repro, runs: [{ outcome: 'breach' }] } }), /twice/);
  assert.match(refused({ control: { ...b.control, passed: false } }), /passing control/);
  assert.match(refused({ control: { ...b.control, cmd: b.repro.cmd } }), /same side/);
  assert.match(refused({ base_run: 'breach' }), /PREEXISTING/);
  assert.match(refused({ oracle: undefined }), /oracle/);
});

test('only the six verdicts exist and only CONFIRMED earns product credit', () => {
  assert.match(refused({ verdict: 'LIKELY' }), /verdict is one of/);
  assert.match(refused({ verdict: 'constructor' }), /verdict is one of/);
  assert.match(refused({ surprise: 1 }), /unknown field surprise/);
  assert.deepEqual(['CONFIRMED', 'PREEXISTING', 'CLEAR-BOUNDED', 'MODEL-ONLY', 'INCONCLUSIVE', 'OUT'].map(productCredit), [1, 0, 0, 0, 0, 0]);
});

test('an infrastructure fault can only be INCONCLUSIVE, or a model witness that was not replayed', () => {
  for (const infra of INFRA) {
    for (const verdict of ['CONFIRMED', 'PREEXISTING', 'CLEAR-BOUNDED', 'OUT']) assert.match(refused({ verdict, infra }), /is INCONCLUSIVE, never/);
    assert.equal(refused({ verdict: 'INCONCLUSIVE', infra }), '');
  }
  const model = { id: 'thing', witness: 'OneOwner breaks' };
  assert.equal(refused({ verdict: 'MODEL-ONLY', infra: 'capacity', model: { ...model, replay: 'not-replayed' } }), '');
  assert.match(refused({ verdict: 'MODEL-ONLY', infra: 'capacity', model: { ...model, replay: 'refuted' } }), /not-replayed/);
});
