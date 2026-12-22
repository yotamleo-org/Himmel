import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { test } from 'node:test';
import { put, repoWith, scratch, station } from './qa-fixtures.mjs';
import { HERE, blobOf } from './qa-lib.mjs';
import { decide, overall } from './qa-model-replay.mjs';
import { validateBundle } from './qa-verdict.mjs';
import { auditBucket, loadRegistry, modelsFor, sourcesOf } from './qa-registry.mjs';
import { classifyReplay } from './qa-replay-side.mjs';
import { classifyTlc } from './qa-tlc.mjs';

const GOOD = { 'thing.sh': 'echo good\n', 'test-thing.sh': 'test "$(bash thing.sh)" = good || { echo "FAIL thing is not good"; exit 1; }\n' };
const BAD = { 'thing.sh': 'echo bad\n' };
const NOTE = { 'thing.sh': 'echo good # same\n' };

function replay(t, commits, options = {}, { env = {}, args = null } = {}) {
  const dir = scratch(t);
  const repo = join(dir, 'repo');
  const shas = repoWith(repo, commits);
  const head = shas.at(-1), base = shas.at(-2) ?? head;
  const s = station(dir, { blob: options.synced === false ? 'f'.repeat(40) : blobOf(repo, head, 'thing.sh'), ...options });
  const out = join(dir, 'out');
  const r = spawnSync(process.execPath, [join(HERE, 'qa-model-replay.mjs'), ...(args ?? ['--base', base, '--head', head]), '--repo', repo, '--registry', s.registry, '--bucket', s.bucket, '--out', out, '--json'], { encoding: 'utf8', env: { ...s.env, ...env } });
  const result = r.stdout === '' ? null : JSON.parse(r.stdout);
  const file = result?.models[0]?.bundle;
  const bundle = file ? JSON.parse(readFileSync(file, 'utf8')) : null;
  if (bundle) assert.deepEqual(validateBundle(bundle, join(out, 'thing')), []);
  return { status: r.status, stderr: r.stderr, result, bundle, dir };
}

test('a change that touches no modelled source is OUT with exit 0', (t) => {
  const r = replay(t, [GOOD, { 'README.md': 'x' }]);
  assert.deepEqual([r.status, r.result.verdict], [0, 'OUT']);
});

test('model holds, control breaks, replay passes: CLEAR-BOUNDED, exit 0', (t) => {
  const r = replay(t, [GOOD, NOTE]);
  assert.deepEqual([r.status, r.result.verdict, r.bundle.model.controls], [0, 'CLEAR-BOUNDED', ['witness']], r.stderr);
});

test('a head-only failure seen twice on real code is CONFIRMED with exit 1, and the base run is its control', (t) => {
  const r = replay(t, [GOOD, BAD]);
  assert.deepEqual([r.status, r.result.verdict], [1, 'CONFIRMED'], r.stderr);
  assert.deepEqual([r.bundle.repro.runs.map((x) => x.outcome), r.bundle.control.side, r.bundle.base_run], [['breach', 'breach'], 'base', 'pass']);
  assert.match(r.bundle.repro.actual, /FAIL thing is not good/);
});

test('a failure on both sides is PREEXISTING with exit 2', (t) => {
  const r = replay(t, [{ ...GOOD, ...BAD }, { 'thing.sh': 'echo worse\n' }]);
  assert.deepEqual([r.status, r.result.verdict], [2, 'PREEXISTING'], r.stderr);
});

test('a witness that real code does not reproduce is MODEL-ONLY, and so is one that could not be replayed', (t) => {
  const refuted = replay(t, [GOOD, NOTE], { main: 'breaks', expect: 'witness' });
  assert.deepEqual([refuted.status, refuted.result.verdict, refuted.bundle.model.replay], [2, 'MODEL-ONLY', 'refuted'], refuted.stderr);
  const none = replay(t, [GOOD, NOTE], { main: 'breaks', expect: 'witness', replay: [{ cmd: ['no-such-command'] }] });
  assert.deepEqual([none.status, none.result.verdict, none.bundle.model.replay], [2, 'MODEL-ONLY', 'not-replayed'], none.stderr);
});

test('every TLC infrastructure fault is INCONCLUSIVE with exit 2 and is never a product failure', (t) => {
  const cases = [
    ['java-absent', {}, { env: { JAVA: '/nonexistent/java' } }], ['jar-absent', {}, { env: { TLA2TOOLS: '/nonexistent.jar' } }],
    ['tlc-timeout', { main: 'hangs', timeoutS: 1 }], ['tlc-error', { main: 'dies' }], ['tlc-incomplete', { main: 'short' }],
  ];
  for (const [infra, options, how] of cases) {
    const r = replay(t, [GOOD, BAD], options, how);
    assert.deepEqual([r.status, r.result?.verdict, r.bundle?.infra], [2, 'INCONCLUSIVE', infra], r.stderr);
  }
});

test('a holding model proves nothing without a breaking control or after its source moved on', (t) => {
  assert.match(replay(t, [GOOD, NOTE], { control: 'holds' }).bundle.reason, /control 1 no longer breaks/);
  assert.match(replay(t, [GOOD, NOTE], { control: null }).bundle.reason, /no planted control/);
  assert.match(replay(t, [GOOD, NOTE], { synced: false }).bundle.reason, /older code: thing\.sh/);
});

test('--files checks the committed head and refuses an uncommitted file', (t) => {
  assert.equal(replay(t, [GOOD, NOTE], {}, { args: ['--files', 'thing.sh'] }).result.verdict, 'CLEAR-BOUNDED');
  const dir = scratch(t);
  repoWith(dir, [GOOD]);
  put(dir, 'thing.sh', 'echo edited\n');
  const r = spawnSync(process.execPath, [join(HERE, 'qa-model-replay.mjs'), '--files', 'thing.sh', '--repo', dir], { encoding: 'utf8' });
  assert.equal(r.status, 2);
  assert.match(r.stderr, /commit the listed files first/);
});

test('sync records the new source only after the model, its controls and the replay pass', (t) => {
  const note = ['--model', 'thing', '--note', 'read thing.sh again, same steps'];
  const sync = (commit, options) => {
    const dir = scratch(t);
    const repo = join(dir, 'repo');
    repoWith(repo, [{ ...GOOD, ...commit }]);
    const s = station(dir, { blob: 'f'.repeat(40), ...options });
    const r = spawnSync(process.execPath, [join(HERE, 'qa-model-replay.mjs'), 'sync', ...note, '--repo', repo, '--registry', s.registry, '--bucket', s.bucket], { encoding: 'utf8', env: s.env });
    return [r.status, loadRegistry(s.registry).models[0].synced.blobs['thing.sh'] === blobOf(repo, 'HEAD', 'thing.sh')];
  };
  assert.deepEqual(sync({}, {}), [0, true]);
  assert.deepEqual(sync(BAD, {}), [2, false]);
  assert.deepEqual(sync({}, { control: 'holds' }), [2, false]);
});

test('classification keeps assertion failures apart from broken runs', () => {
  const breach = /^\s*FAIL\b/;
  assert.equal(classifyReplay({ exit: 1, output: 'FAIL one' }, breach).outcome, 'breach');
  assert.equal(classifyReplay({ exit: 1, output: 'command not found' }, breach).infra, 'replay-error');
  assert.equal(classifyReplay({ exit: 75, output: 'FAIL' }, breach).infra, 'capacity');
  assert.equal(classifyReplay({ exit: null, timedOut: true, output: 'FAIL' }, breach).infra, 'replay-timeout');
  assert.equal(classifyTlc({ exit: 12, output: 'nothing named' }).status, 'infra');
  assert.equal(decide({ model: { violates: [] }, tlc: { status: 'holds', rules: [], controls: [] }, drift: [], steps: [{ outcome: 'flaky', cmd: 'x', lines: [] }] }).verdict, 'INCONCLUSIVE');
  assert.equal(overall(['CLEAR-BOUNDED', 'MODEL-ONLY', 'CONFIRMED']), 'CONFIRMED');
});

test('the shipped registry covers the named sources, and each source and replay suite exists', () => {
  const reg = loadRegistry();
  for (const p of ['scripts/handover/queue-lock.sh', 'scripts/handover/chief-kit/succession-tracker.sh', 'scripts/ci-orchestrator/src/lease.ts', 'scripts/ci-orchestrator/src/ledger.ts', 'scripts/ci-orchestrator/src/scheduler.ts', 'scripts/ci-orchestrator/src/server.ts', 'scripts/ci-orchestrator/src/client.ts', 'scripts/jira/src/release/allowance.ts', 'scripts/lib/api-credit-state.mjs']) {
    assert.ok(modelsFor(reg, [p]).length > 0, `no model covers ${p}`);
  }
  const repo = join(HERE, '..', '..');
  for (const m of reg.models) {
    for (const p of sourcesOf(m)) assert.ok(blobOf(repo, 'HEAD', p), `${m.id}: ${p} is gone`);
    for (const r of m.replay) for (const a of r.cmd.filter((x) => /test.*\.(sh|mjs|ts)$/.test(x))) assert.ok(blobOf(repo, 'HEAD', join(r.cwd ?? '', a)), `${m.id}: ${a} is gone`);
  }
});

test('the audit names a model file that no entry registers', (t) => {
  const dir = scratch(t);
  const s = station(dir);
  assert.deepEqual(auditBucket(loadRegistry(s.registry), s.bucket).unregistered, []);
  put(s.bucket, 'specs/new/Extra.tla', '---- MODULE Extra ----\n====\n');
  assert.deepEqual(auditBucket(loadRegistry(s.registry), s.bucket).unregistered.map((f) => f.split('/').at(-1)), ['Extra.tla']);
});
