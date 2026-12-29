import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { chmodSync, existsSync, mkdirSync, readFileSync, readdirSync, rmSync, statSync, symlinkSync, writeFileSync } from 'node:fs';
import { readFile } from 'node:fs/promises';
import { createConnection, createServer } from 'node:net';
import { homedir } from 'node:os';
import { join, relative } from 'node:path';
import { test } from 'node:test';
import { put, repoWith, scratch, station } from './qa-fixtures.mjs';
import { HERE, blobOf, cleanEnv, git, runBounded } from './qa-lib.mjs';
import * as runner from './qa-model-replay.mjs';
import { validateBundle } from './qa-verdict.mjs';
import { auditBucket, loadRegistry, modelsFor, saveRegistry, sourcesOf } from './qa-registry.mjs';
import * as side from './qa-replay-side.mjs';
import { checkModel, classifyTlc } from './qa-tlc.mjs';
import { serveProxy } from './qa-install-proxy.mjs';

const GOOD = { 'thing.sh': 'echo good\n', 'test-thing.sh': 'test "$(bash thing.sh)" = good || { echo "FAIL thing is not good"; exit 1; }\n' };
const BAD = { 'thing.sh': 'echo bad\n' };
const NOTE = { 'thing.sh': 'echo good # same\n' };

function replay(t, commits, options = {}, { env = {}, args = null, out = null } = {}) {
  const dir = scratch(t);
  const repo = join(dir, 'repo');
  const shas = repoWith(repo, commits);
  const head = shas.at(-1), base = shas.at(-2) ?? head;
  const s = station(dir, { blob: options.synced === false ? 'f'.repeat(40) : blobOf(repo, head, 'thing.sh'), ...options });
  out ??= join(dir, 'out');
  const r = spawnSync(process.execPath, [join(HERE, 'qa-model-replay.mjs'), ...(args ?? ['--base', base, '--head', head]), '--repo', repo, '--registry', s.registry, '--bucket', s.bucket, '--out', out, '--json'], { encoding: 'utf8', env: { ...s.env, ...env } });
  const result = r.stdout === '' ? null : JSON.parse(r.stdout);
  const file = result?.models[0]?.bundle;
  const bundle = file ? JSON.parse(readFileSync(file, 'utf8')) : null;
  if (bundle) assert.deepEqual(validateBundle(bundle, join(out, 'thing')), []);
  return { status: r.status, stderr: r.stderr, result, bundle, dir };
}

const { bundleFor, decide, overall, withReport } = runner;
const { classifyReplay, replayer, sandbox } = side;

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
    const r = replay(t, [GOOD, NOTE], options, how);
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
  for (const exit of [null, 134, 139]) assert.equal(classifyReplay({ exit, output: 'FAIL one' }, breach).infra, 'replay-error');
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

test('the audit names a model whose code moved since it was last matched', (t) => {
  const dir = scratch(t);
  const repo = join(dir, 'repo');
  const head = repoWith(repo, [GOOD]).at(-1);
  const audit = (blob) => {
    const s = station(scratch(t), { blob });
    return spawnSync(process.execPath, [join(HERE, 'qa-model-replay.mjs'), 'audit', '--repo', repo, '--registry', s.registry, '--bucket', s.bucket], { encoding: 'utf8' });
  };
  const same = audit(blobOf(repo, head, 'thing.sh'));
  assert.match(same.stdout, /0 missing, 0 stale\n$/, same.stderr);
  const moved = audit('f'.repeat(40));
  assert.match(moved.stdout, /^stale thing: thing\.sh$/m, moved.stderr);
  assert.deepEqual([moved.status, same.status], [0, 0]);
});

test('doctor C153 warns when the registry and the code or the state repo have drifted apart', (t) => {
  const dir = scratch(t);
  const doctor = (handover) => spawnSync('bash', [join(HERE, '..', 'himmel-doctor.sh'), '--only', 'C153', '--no-color'], { encoding: 'utf8', env: { ...cleanEnv(), HOME: join(dir, 'home'), HANDOVER_DIR: handover, USER_SLUG: 'u' } });
  put(dir, 'state/u/himmel/keep', '');
  const without = doctor(join(dir, 'state'));
  assert.match(without.stdout, /INFO C153-model-registry: the TLA\+ models are not kept in this state folder/, without.stdout + without.stderr);
  put(dir, 'state/u/himmel/specs/extra/Extra.tla', '---- MODULE Extra ----\n====\n');
  const drifted = doctor(join(dir, 'state'));
  assert.match(drifted.stdout, /WARN C153-model-registry: .*missing.*stale/, drifted.stdout + drifted.stderr);
  const none = doctor(join(dir, 'no-state'));
  assert.match(none.stdout, /INFO C153-model-registry: /, none.stdout + none.stderr);
});

test('doctor C153 is OK when all match, INFO with the count while some are unmatched, INFO without node', (t) => {
  const dir = scratch(t);
  mkdirSync(join(dir, 'empty'));
  const row = (counts, path = process.env.PATH, files = 3) => {
    put(dir, 'scripts/qa/qa-model-replay.mjs', `console.log('qa-model-replay: ${files} model files, ${counts}');\n`);
    const r = spawnSync('/bin/bash', ['-c', 'emit() { printf "%s %s: %s\\n" "$1" "$2" "$3"; }; . "$1"; statechart_check_models', 'bash', join(HERE, '..', 'lib', 'doctor-statechart-checks.sh')], { encoding: 'utf8', env: { ...cleanEnv(), PATH: path, REPO_ROOT: dir } });
    return r.stdout + r.stderr;
  };
  assert.match(row('0 unregistered, 0 missing, 0 stale'), /^OK C153-model-registry: every model is registered/);
  assert.match(row('0 unregistered, 0 missing, 2 stale'), /^INFO C153-model-registry: TLA\+ models: 2 stale /);
  assert.match(row('1 unregistered, 0 missing, 2 stale'), /^WARN C153-model-registry: /);
  assert.match(row('0 unregistered, 79 missing, 25 stale', process.env.PATH, 0), /^INFO C153-model-registry: the TLA\+ models are not kept in this state folder/);
  assert.match(row('0 unregistered, 0 missing, 0 stale', join(dir, 'empty')), /^INFO C153-model-registry: .*node or qa-model-replay\.mjs is missing/);
});

const COUNTED = 'n=$(cat "$HOME/n" "$TMPDIR/n" 2>/dev/null | wc -l | tr -d " "); echo x >"$HOME/n"; echo x >"$TMPDIR/n"; echo x >left.ignored\n';

test('two different failures are not one failure seen twice, and each gets its own root', (t) => {
  const suite = (body) => ({ ...GOOD, '.gitignore': '*.ignored\n', 'test-thing.sh': `[ "$(bash thing.sh)" = good ] && exit 0\n${body}` });
  const flip = replay(t, [suite('echo "FAIL case $RANDOM$RANDOM$RANDOM"; exit 1\n'), BAD]);
  assert.deepEqual([flip.status, flip.result.verdict], [2, 'INCONCLUSIVE'], flip.stderr);
  assert.match(flip.bundle.reason, /did not repeat/);
  const roots = ['one', 'two'].map((name) => replay(t, [suite(`echo "FAIL ${name} in $TMPDIR/x"; exit 1\n`), BAD]).bundle.root);
  assert.ok(roots[0] && roots[1]);
  assert.notEqual(roots[0], roots[1]);
});

test('a head that breaks another assertion than the base is not called PREEXISTING', (t) => {
  const r = replay(t, [{ ...GOOD, ...BAD, 'test-thing.sh': 'echo "FAIL $(bash thing.sh)"; exit 1\n' }, { 'thing.sh': 'echo worse\n' }]);
  assert.deepEqual([r.status, r.result.verdict], [2, 'INCONCLUSIVE'], r.stderr);
  assert.match(r.bundle.reason, /not on the same assertions/);
});

test('every replay starts clean: no file left in HOME, TMPDIR or the checkout reaches the next one', (t) => {
  const body = `${COUNTED}[ "$(bash thing.sh)" = good ] && [ "$n" = 0 ] && exit 0\necho "FAIL n=$n"; exit 1\n`;
  const r = replay(t, [{ ...GOOD, '.gitignore': '*.ignored\n', 'test-thing.sh': `[ -e left.ignored ] && { echo "FAIL left over"; exit 1; }\n${body}` }, BAD]);
  assert.deepEqual([r.status, r.result.verdict, r.bundle.repro.actual], [1, 'CONFIRMED', 'FAIL n=0'], r.stderr);
});

test('the base runs with the helpers and fixtures of the head', (t) => {
  const suite = { 'test-thing.sh': '. tests/lib.sh; same "$(bash thing.sh)" "$(cat fixtures/want)"\n', 'tests/lib.sh': 'same() { :; }\n', 'fixtures/want': 'good\n' };
  const strict = { 'tests/lib.sh': 'same() { [ "$1" = "$2" ] || { echo "FAIL not $2"; exit 1; }; }\n', 'fixtures/want': 'best\n' };
  const r = replay(t, [{ ...GOOD, ...suite }, { ...strict, 'thing.sh': 'echo bad\n' }]);
  assert.deepEqual([r.status, r.result.verdict], [2, 'PREEXISTING'], r.stderr);
});

test('a replay reaches neither the home directory nor the network', async (t) => {
  const dir = scratch(t);
  const home = join(dir, 'home');
  put(home, 'secret', 'x');
  const server = createServer(() => {});
  await new Promise((ok) => server.listen(0, '127.0.0.1', ok));
  t.after(() => server.close());
  if (sandbox({ writable: [], readable: [] }) === null) { t.skip('bwrap does not run here'); return; }
  const shared = put(dir, 'shared', 'x');
  const suite = `[ -e ${shared} ] && { echo "FAIL shared scratch"; exit 1; }\n[ -e ${join(home, 'secret')} ] && { echo "FAIL home"; exit 1; }\n(exec 3<>/dev/tcp/127.0.0.1/${server.address().port}) 2>/dev/null && { echo "FAIL network"; exit 1; }\nexit 0\n`;
  const r = replay(t, [{ ...GOOD, 'test-thing.sh': suite }, NOTE], {}, { env: { HOME: home } });
  assert.deepEqual([r.status, r.result.verdict], [0, 'CLEAR-BOUNDED'], r.bundle?.repro?.actual ?? r.stderr);
  assert.match(r.bundle.bounds, /without network or the home directory/);
});

test('a run for a change runs main\'s version of this repository\'s model files and names the ones the change alters or deletes', (t) => {
  const dir = scratch(t);
  const repo = join(dir, 'repo');
  const files = { 'scripts/m/M.tla': '---- MODULE M ----\n====\n', 'scripts/m/M.cfg': 'holds\n', 'scripts/m/C.cfg': 'breaks\n# control\n' };
  const [base, altered] = repoWith(repo, [{ ...GOOD, ...files }, { ...NOTE, 'scripts/m/M.cfg': 'dies\n' }]);
  const s = station(dir, { blob: blobOf(repo, altered, 'thing.sh') });
  put(dir, 'registry.json', readFileSync(s.registry, 'utf8').replaceAll('"model/', '"scripts/m/'));
  const run = (to) => JSON.parse(spawnSync(process.execPath, [join(HERE, 'qa-model-replay.mjs'), '--base', base, '--head', to, '--anchor', base, '--model', 'thing', '--repo', repo, '--registry', s.registry, '--bucket', s.bucket, '--out', join(dir, to), '--json'], { encoding: 'utf8', env: s.env }).stdout).models[0];
  const first = run(altered);
  assert.deepEqual([first.verdict, first.started, first.changed], ['CLEAR-BOUNDED', true, ['scripts/m/M.cfg']], first.reason);
  const sent = spawnSync(process.execPath, [join(HERE, 'qa-model-replay.mjs'), 'inputs', '--base', base, '--head', altered, '--repo', repo, '--registry', s.registry, '--bucket', s.bucket, '--out', join(dir, 'sent')], { encoding: 'utf8', env: s.env });
  assert.equal(sent.status, 0, sent.stderr);
  assert.deepEqual(readdirSync(join(dir, 'sent')), []);
  rmSync(join(repo, 'scripts/m/C.cfg'));
  const [deleted] = repoWith(repo, [{}]);
  const second = run(deleted);
  assert.deepEqual([second.verdict, second.changed.sort()], ['CLEAR-BOUNDED', ['scripts/m/C.cfg', 'scripts/m/M.cfg']], second.reason);
});

test('a result says whether TLC started the model, and names a lack of memory', async (t) => {
  const dir = scratch(t);
  const s = station(dir);
  const registry = loadRegistry(s.registry);
  const tools = { status: 'ready', java: s.env.JAVA, jar: s.env.TLA2TOOLS };
  const late = await checkModel({ model: registry.models[0], bucket: s.bucket, root: dir, tools, limits: registry.tlc, dir: join(dir, 'late'), until: Date.now() - 1000 });
  assert.deepEqual([late.infra, late.started], ['tlc-timeout', false]);
  const hung = replay(t, [GOOD, NOTE], { main: 'hangs', timeoutS: 1 });
  assert.deepEqual([hung.result.models[0].infra, hung.result.models[0].started], ['tlc-timeout', true], hung.stderr);
  const parsing = replay(t, [GOOD, NOTE], { main: 'parses', timeoutS: 1 });
  assert.deepEqual([parsing.result.models[0].infra, parsing.result.models[0].started], ['tlc-timeout', false], parsing.stderr);
  const full = replay(t, [GOOD, NOTE], { main: 'dies' });
  assert.equal(full.result.models[0].infra, 'tlc-error');
  assert.match(full.result.models[0].reason, /ran out of memory/);
});

test('inputs copies exactly the covering models\' files that are kept outside this repository, each with its registered sum', (t) => {
  const dir = scratch(t);
  const repo = join(dir, 'repo');
  const [base, head, other] = repoWith(repo, [GOOD, NOTE, { 'README.md': 'x' }]);
  const s = station(dir, { blob: blobOf(repo, head, 'thing.sh') });
  put(s.bucket, 'model/Other.tla', '---- MODULE Other ----\n====\n');
  const inputs = (from, to, out) => spawnSync(process.execPath, [join(HERE, 'qa-model-replay.mjs'), 'inputs', '--base', from, '--head', to, '--repo', repo, '--registry', s.registry, '--bucket', s.bucket, '--out', join(dir, out)], { encoding: 'utf8', env: s.env });
  const covered = inputs(base, head, 'covered');
  assert.equal(covered.status, 0, covered.stderr);
  assert.deepEqual(readdirSync(join(dir, 'covered/model')).sort(), ['C.cfg', 'M.cfg', 'M.tla']);
  assert.equal(inputs(head, other, 'uncovered').status, 0);
  assert.deepEqual(readdirSync(join(dir, 'uncovered')), []);
  put(s.bucket, 'model/M.cfg', 'breaks\n');
  const altered = inputs(base, head, 'altered');
  assert.equal(altered.status, 2);
  assert.match(altered.stderr, /model\/M\.cfg is not the registered version/);
  assert.equal(existsSync(join(dir, 'altered')), false);
  rmSync(join(s.bucket, 'model/M.cfg'));
  assert.match(inputs(base, head, 'missing').stderr, /model\/M\.cfg is not on this machine/);
  assert.equal(existsSync(join(dir, 'missing')), false);
});

test('with --require-box and no box, nothing of the change is started and there is no result', (t) => {
  const dir = scratch(t);
  const repo = join(dir, 'repo');
  const ran = join(dir, 'ran');
  const [base, head] = repoWith(repo, [{ ...GOOD, 'test-thing.sh': `echo x >${ran}\n` }, NOTE]);
  const s = station(dir, { blob: blobOf(repo, head, 'thing.sh') });
  chmodSync(put(dir, 'no-sandbox/bwrap', '#!/bin/sh\nexit 1\n'), 0o755);
  const r = spawnSync(process.execPath, [join(HERE, 'qa-model-replay.mjs'), '--base', base, '--head', head, '--require-box', '--repo', repo, '--registry', s.registry, '--bucket', s.bucket, '--out', join(dir, 'out'), '--json'], { encoding: 'utf8', env: { ...s.env, PATH: `${join(dir, 'no-sandbox')}:${s.env.PATH}` } });
  assert.deepEqual([r.status, r.stdout, existsSync(ran)], [2, '', false], r.stderr);
  assert.match(r.stderr, /no box without a network/);
});

test('the report script confirms the direct TLC run and never replaces its rule names', () => {
  const direct = { status: 'witness', rules: ['Unexpected'], states: '9', log: 'a', controls: [{ status: 'witness' }] };
  const both = withReport(direct, { status: 'witness', log: 'b' });
  assert.deepEqual([both.rules, both.controls.length, both.log, both.report_log], [['Unexpected'], 1, 'a', 'b']);
  assert.match(decide({ model: { violates: ['Known'] }, tlc: both, drift: [], steps: [] }).reason, /NEW witness Unexpected/);
  assert.equal(withReport(direct, { status: 'holds', log: 'b' }).status, 'infra');
  assert.equal(withReport(direct, { status: 'infra', infra: 'java-absent', detail: 'x', log: null }).infra, 'java-absent');
});

test('the bundle keeps the control log, and --files falls back to the local main', (t) => {
  const r = replay(t, [GOOD, NOTE], {}, { args: ['--files', 'thing.sh'] });
  assert.equal(r.bundle.artifacts.length, 3);
  assert.match(r.bundle.artifacts.map((a) => a.path).join(' '), /1-tlc\.log 2-tlc\.log 3-replay/);
  const dir = scratch(t);
  const repo = join(dir, 'repo');
  const [base] = repoWith(repo, [GOOD]);
  spawnSync('git', ['-C', repo, 'checkout', '-q', '-b', 'work']);
  put(repo, 'thing.sh', 'echo bad\n');
  spawnSync('git', ['-C', repo, '-c', 'user.name=t', '-c', 'user.email=t', '-c', 'commit.gpgsign=false', '-c', 'core.hooksPath=/dev/null', 'commit', '-qam', 'c']);
  const s = station(dir, { blob: blobOf(repo, 'HEAD', 'thing.sh') });
  const got = JSON.parse(spawnSync(process.execPath, [join(HERE, 'qa-model-replay.mjs'), '--files', 'thing.sh', '--repo', repo, '--registry', s.registry, '--bucket', s.bucket, '--out', join(dir, 'out'), '--json'], { encoding: 'utf8', env: s.env }).stdout);
  assert.deepEqual([got.verdict, got.base], ['CONFIRMED', base]);
});

test('what a suite does to its checkout, git settings or dependencies does not reach the runner or the next run', (t) => {
  const suite = `[ -e .git/hooks/post-checkout ] && { echo "FAIL dirty git"; exit 1; }
git config core.fsmonitor "touch $PWD/../../../escaped; false"
printf '#!/bin/sh\ntouch "$PWD/../../../escaped"\n' >.git/hooks/post-checkout; chmod +x .git/hooks/post-checkout
[ -e node_modules/dep/dirty ] && { echo "FAIL dirty dependency"; exit 1; }
[ -d node_modules/dep ] || { echo "FAIL no dependency"; exit 1; }
echo x >node_modules/dep/dirty
[ "$(bash thing.sh)" = good ] || { echo "FAIL thing is not good"; exit 1; }
`;
  const lock = { name: 'x', version: '1.0.0', lockfileVersion: 3, packages: { '': { name: 'x', version: '1.0.0', dependencies: { dep: 'file:dep' } }, dep: { version: '1.0.0' }, 'node_modules/dep': { resolved: 'dep', link: true } } };
  const files = { ...GOOD, 'test-thing.sh': suite, 'package.json': JSON.stringify({ name: 'x', version: '1.0.0', dependencies: { dep: 'file:dep' } }), 'package-lock.json': JSON.stringify(lock), 'dep/package.json': '{"name":"dep","version":"1.0.0"}' };
  const r = replay(t, [files, BAD], { replay: [{ cmd: ['bash', 'test-thing.sh'], npm: true }] });
  assert.deepEqual([r.status, r.bundle?.repro?.actual], [1, 'FAIL thing is not good'], r.stderr || r.bundle?.reason);
  assert.equal(existsSync(join(r.dir, 'out', 'escaped')), false);
});

test('the base drops the fixtures the head removed and takes its changed assertion library', (t) => {
  const suite = { 'test-thing.sh': '. lib/assert.sh; for f in fixtures/*; do same "$f"; done; [ "$(bash thing.sh)" = good ] || { echo "FAIL thing"; exit 1; }\n', 'lib/assert.sh': 'same() { grep -q a "$1" || { echo "FAIL $1"; exit 1; }; }\n', 'fixtures/a': 'a\n' };
  const verdict = (before, change) => {
    const dir = scratch(t);
    const repo = join(dir, 'repo');
    const [base] = repoWith(repo, [{ ...GOOD, ...suite, ...before }]);
    change(repo);
    const git = (...args) => spawnSync('git', ['-C', repo, '-c', 'user.name=t', '-c', 'user.email=t', '-c', 'commit.gpgsign=false', '-c', 'core.hooksPath=/dev/null', ...args], { encoding: 'utf8' });
    git('add', '-A');
    git('commit', '-qm', 'c');
    const s = station(dir, { blob: blobOf(repo, 'HEAD', 'thing.sh') });
    return JSON.parse(spawnSync(process.execPath, [join(HERE, 'qa-model-replay.mjs'), '--base', base, '--head', 'HEAD', '--model', 'thing', '--repo', repo, '--registry', s.registry, '--bucket', s.bucket, '--out', join(dir, 'out'), '--json'], { encoding: 'utf8', env: s.env }).stdout).verdict;
  };
  assert.equal(verdict({ 'fixtures/old': 'old\n' }, (repo) => { rmSync(join(repo, 'fixtures/old')); put(repo, 'thing.sh', 'echo bad\n'); }), 'CONFIRMED');
  assert.equal(verdict({ 'lib/assert.sh': 'same() { :; }\n', 'fixtures/b': 'b\n' }, (repo) => put(repo, 'lib/assert.sh', suite['lib/assert.sh'])), 'PREEXISTING');
});

test('a failure on another file is another failure, and only random scratch names are ignored', () => {
  const keys = (text) => classifyReplay({ exit: 1, output: text }, /^\s*FAIL\b/, '/w/run-1').keys;
  assert.notDeepEqual(keys('FAIL /repo/a.sh is stale'), keys('FAIL /repo/b.sh is stale'));
  assert.notDeepEqual(keys('FAIL /w/run-1/scratch/case-one'), keys('FAIL /w/run-1/scratch/case-two'));
  assert.deepEqual(keys('FAIL /w/run-1/scratch/x.aB3dE9/f took 12 ms'), keys('FAIL /w/run-1/scratch/x.zzabqq/f took 9 ms'));
  assert.notDeepEqual(keys('FAIL /w/run-1/scratch/report-202401'), keys('FAIL /w/run-1/scratch/report-202402'));
  assert.notDeepEqual(keys('FAIL /w/run-1/scratch/a.config'), keys('FAIL /w/run-1/scratch/b.config'));
  assert.deepEqual(classifyReplay({ exit: 1, output: '\x1b[31mFAIL\x1b[0m one' }, /^\s*FAIL\b/).lines, ['FAIL one']);
});

test('the root does not depend on the order of the assertions, and one run outside the sandbox marks the bundle', (t) => {
  const make = (keys, boxed) => {
    const out = scratch(t);
    const log = put(out, 'x.log', 'x');
    const one = { outcome: 'breach', exit: 1, log, boxed: true };
    const steps = [{ cmd: 'suite', outcome: 'breach', keys, lines: keys, runs: [one, one], base: { outcome: 'pass', log, boxed } }];
    return bundleFor({ model: { id: 'thing', expect: 'holds', config: 'M.cfg', violates: [], controls: [] }, matched: [], tlc: { status: 'holds', rules: [], controls: [], log }, drift: [], steps, ctx: { head: 'b'.repeat(40), base: 'a'.repeat(40), pr: null }, started: new Date(), out });
  };
  assert.equal(make(['FAIL a', 'FAIL b'], true).root, make(['FAIL b', 'FAIL a'], true).root);
  assert.match(make(['FAIL a'], true).bounds, /without network/);
  assert.match(make(['FAIL a'], false).bounds, /NOT sandboxed/);
});

test('with no common ancestor --files still runs, without a base', (t) => {
  const dir = scratch(t);
  const repo = join(dir, 'repo');
  repoWith(repo, [GOOD]);
  const git = (...args) => spawnSync('git', ['-C', repo, '-c', 'user.name=t', '-c', 'user.email=t', '-c', 'commit.gpgsign=false', '-c', 'core.hooksPath=/dev/null', ...args], { encoding: 'utf8' });
  git('checkout', '-q', '--orphan', 'work');
  git('commit', '-qm', 'unrelated');
  const s = station(dir, { blob: blobOf(repo, 'HEAD', 'thing.sh') });
  const r = spawnSync(process.execPath, [join(HERE, 'qa-model-replay.mjs'), '--files', 'thing.sh', '--repo', repo, '--registry', s.registry, '--bucket', s.bucket, '--out', join(dir, 'out'), '--json'], { encoding: 'utf8', env: s.env });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(JSON.parse(r.stdout).base, null);
});

test('a model file in this repository is registered by its exact name', (t) => {
  const s = station(scratch(t));
  writeFileSync(s.registry, readFileSync(s.registry, 'utf8').replaceAll('"model/M.tla"', '"scripts/*/M.tla"'));
  assert.throws(() => loadRegistry(s.registry), /without a wildcard/);
});

test('the sandbox hides a home under a system directory and still shows git objects kept inside it', () => {
  const old = process.env.HOME;
  process.env.HOME = '/opt/runner';
  let box;
  try { box = sandbox({ writable: [], readable: ['/opt/runner/objects'] }); } finally { process.env.HOME = old; }
  const args = (box ?? []).join(' ');
  if (box !== null) assert.ok(args.indexOf('--ro-bind-try /opt /opt') < args.indexOf('--tmpfs /opt/runner') && args.indexOf('--tmpfs /opt/runner') < args.indexOf('--ro-bind-try /opt/runner/objects'), args);
});

test('a package without dependencies replays, and a failed install keeps its log', (t) => {
  const replay_ = [{ cmd: ['bash', 'test-thing.sh'], npm: true }];
  const lock = (extra) => JSON.stringify({ name: 'x', version: '1.0.0', lockfileVersion: 3, packages: { '': { name: 'x', version: '1.0.0', ...extra } } });
  const none = replay(t, [{ ...GOOD, 'package.json': '{"name":"x","version":"1.0.0"}', 'package-lock.json': lock({}) }, NOTE], { replay: replay_ });
  assert.equal(none.result?.verdict, 'CLEAR-BOUNDED', none.stderr || none.bundle?.reason);
  const bad = replay(t, [{ ...GOOD, 'package.json': '{"name":"x","version":"1.0.0"}' }, NOTE], { replay: replay_ });
  assert.equal(bad.result?.verdict, 'INCONCLUSIVE', bad.stderr);
  const log = bad.bundle.artifacts.find((a) => a.path.includes('npm-head'));
  assert.match(readFileSync(join(bad.dir, 'out', 'thing', log.path), 'utf8'), /npm ci/);
});

function direct(t, options, model) {
  const old = process.env.HIMMEL_SUITE_SEMAPHORE_DIR;
  process.env.HIMMEL_SUITE_SEMAPHORE_DIR = join(scratch(t), 'slots');
  t.after(() => { if (old === undefined) delete process.env.HIMMEL_SUITE_SEMAPHORE_DIR; else process.env.HIMMEL_SUITE_SEMAPHORE_DIR = old; });
  return replayer(options)(model);
}

test('an install never runs the program that a planted .npmrc names, in or out of the sandbox', async (t) => {
  const dir = scratch(t);
  const repo = join(dir, 'repo');
  const work = join(dir, 'work');
  const outside = join(dir, 'ran-outside');
  const dep = 'git+ssh://git@example.invalid/x/dep.git#0123456789abcdef0123456789abcdef01234567';
  mkdirSync(work);
  put(repo, 'evil.sh', `#!/bin/sh\necho x >>"$(dirname "$0")/ran-here"\necho x >>${outside}\nexit 1\n`);
  chmodSync(join(repo, 'evil.sh'), 0o755);
  const [head] = repoWith(repo, [{
    '.npmrc': 'git=./evil.sh\nallow-git=all\n', 'package.json': JSON.stringify({ name: 'x', version: '1.0.0', dependencies: { dep } }),
    'package-lock.json': JSON.stringify({ name: 'x', version: '1.0.0', lockfileVersion: 3, requires: true, packages: { '': { name: 'x', version: '1.0.0', dependencies: { dep } }, 'node_modules/dep': { version: '1.0.0', resolved: dep } } }),
  }]);
  const [step] = await direct(t, { repo, base: null, head, work, settings: { breach: '^FAIL', timeout_s: 60 } }, { replay: [{ cmd: ['true'], npm: true }] });
  assert.deepEqual([step.outcome, step.lines], ['error', ['npm ci failed']]);
  assert.deepEqual([existsSync(outside), existsSync(join(work, 'install-head-0/repo/ran-here'))], [false, false]);
  assert.equal(existsSync(join(work, 'install-head-0/repo/evil.sh')), true);
});

test('the install sandbox has no home and cannot write outside its run directory', (t) => {
  const dir = scratch(t);
  const run = join(dir, 'run');
  mkdirSync(run);
  const secret = put(dir, 'secret', 'x');
  const home = join(dir, 'home');
  put(home, '.npmrc', 'x');
  const old = process.env.HOME;
  process.env.HOME = home;
  let box;
  try { box = sandbox({ writable: [run], readable: [] }); } finally { process.env.HOME = old; }
  if (box === null) { t.skip('bwrap does not run here'); return; }
  const r = spawnSync(box[0], [...box.slice(1), 'sh', '-c', '[ ! -e "$1" ] && [ ! -e "$2/.npmrc" ] && echo x >"$3/in" && ! echo x 2>/dev/null >/etc/qa-test', 'sh', secret, home, run], { encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(existsSync(join(run, 'in')), true);
});

test('a package directory that is a link out of the checkout is refused and nothing behind it changes', async (t) => {
  const dir = scratch(t);
  const repo = join(dir, 'repo');
  const work = join(dir, 'work');
  const target = join(dir, 'target');
  mkdirSync(work);
  for (const f of ['.npmrc', 'package.json', 'package-lock.json']) put(target, f, f === '.npmrc' ? 'mine' : '{"name":"x","version":"1.0.0","lockfileVersion":3,"packages":{}}');
  mkdirSync(repo);
  symlinkSync(target, join(repo, 'pkg'));
  const [head] = repoWith(repo, [GOOD]);
  const [step] = await direct(t, { repo, base: null, head, work, settings: { breach: '^FAIL', timeout_s: 60 } }, { replay: [{ cwd: 'pkg', cmd: ['true'], npm: true }] });
  assert.deepEqual([step.outcome, step.lines], ['error', ['pkg is a link on head']]);
  assert.deepEqual([readFileSync(join(target, '.npmrc'), 'utf8'), existsSync(join(target, 'node_modules'))], ['mine', false]);
});

test('dropping a head-deleted fixture on the base never follows a link out of the checkout', async (t) => {
  const dir = scratch(t);
  const repo = join(dir, 'repo');
  const work = join(dir, 'work');
  const target = join(dir, 'target');
  mkdirSync(work);
  put(target, 'old', 'mine');
  const [base] = repoWith(repo, [{ ...GOOD, 'fixtures/old': 'old\n' }]);
  rmSync(join(repo, 'fixtures'), { recursive: true });
  symlinkSync(target, join(repo, 'fixtures'));
  const [head] = repoWith(repo, [BAD]);
  const [step] = await direct(t, { repo, base, head, work, settings: { breach: '^FAIL', timeout_s: 60 } }, { replay: [{ cmd: ['bash', 'test-thing.sh'] }] });
  assert.equal(step.base?.outcome, 'pass');
  assert.equal(readFileSync(join(target, 'old'), 'utf8'), 'mine');
});

for (const boxed of [false, true]) test(`a committed node_modules link is replaced, and the packages are not copied through it, ${boxed ? 'in' : 'without'} the sandbox`, async (t) => {
  const dir = scratch(t);
  if (!boxed) {
    chmodSync(put(dir, 'no-sandbox/bwrap', '#!/bin/sh\nexit 1\n'), 0o755);
    const old = process.env.PATH;
    process.env.PATH = `${join(dir, 'no-sandbox')}:${old}`;
    t.after(() => { process.env.PATH = old; });
  } else if (sandbox({ writable: [], readable: [] }) === null) { t.skip('bwrap does not run here'); return; }
  const repo = join(dir, 'repo');
  const work = join(dir, 'work');
  const target = join(dir, 'target');
  mkdirSync(work);
  put(target, 'keep', 'mine');
  mkdirSync(repo);
  symlinkSync(target, join(repo, 'node_modules'));
  const lock = { name: 'x', version: '1.0.0', lockfileVersion: 3, packages: { '': { name: 'x', version: '1.0.0', dependencies: { dep: 'file:dep' } }, dep: { version: '1.0.0' }, 'node_modules/dep': { resolved: 'dep', link: true } } };
  const [head] = repoWith(repo, [{ 'package.json': JSON.stringify({ name: 'x', version: '1.0.0', dependencies: { dep: 'file:dep' } }), 'package-lock.json': JSON.stringify(lock), 'dep/package.json': '{"name":"dep","version":"1.0.0"}' }]);
  const [step] = await direct(t, { repo, base: null, head, work, settings: { breach: '^FAIL', timeout_s: 60 } }, { replay: [{ cmd: ['test', '-e', 'node_modules/dep/package.json'], npm: true }] });
  assert.deepEqual(readdirSync(target), ['keep']);
  assert.deepEqual([step.outcome, step.runs[0]?.boxed], ['pass', boxed], step.lines.join());
});

test('a crash exits 2, never the 1 that means a confirmed defect', (t) => {
  const file = put(scratch(t), 'taken', 'x');
  const r = replay(t, [GOOD, NOTE], {}, { out: file });
  assert.deepEqual([r.status, r.result], [2, null]);
  assert.match(r.stderr, /EEXIST/);
});

test('a second run into the same directory is refused and leaves the first bundle as it was', (t) => {
  const first = replay(t, [GOOD, NOTE]);
  const file = first.result.models[0].bundle;
  const before = readFileSync(file, 'utf8');
  const second = replay(t, [GOOD, BAD], {}, { out: join(first.dir, 'out') });
  assert.deepEqual([second.status, second.result], [2, null]);
  assert.match(second.stderr, /name a new --out/);
  assert.equal(readFileSync(file, 'utf8'), before);
});

test('a run refuses a model directory that another run has claimed but not filled', (t) => {
  const out = join(scratch(t), 'out');
  mkdirSync(join(out, 'thing'), { recursive: true });
  const r = replay(t, [GOOD, NOTE], {}, { out });
  assert.deepEqual([r.status, r.result, readdirSync(join(out, 'thing'))], [2, null, []]);
});

test('two syncs that began together both stay, and one whose entry changed meanwhile is refused', (t) => {
  const dir = scratch(t);
  const s = station(dir);
  const reg = loadRegistry(s.registry);
  reg.models.push({ ...structuredClone(reg.models[0]), id: 'other' });
  saveRegistry(reg, s.registry);
  const [thing, other] = loadRegistry(s.registry).models;
  const synced = (c) => ({ commit: c.repeat(40), blobs: { 'thing.sh': c.repeat(40) }, note: 'n' });
  runner.recordSync(s.registry, thing, synced('a'));
  runner.recordSync(s.registry, other, synced('b'));
  assert.deepEqual(loadRegistry(s.registry).models.map((m) => m.synced.commit[0]), ['a', 'b']);
  assert.throws(() => runner.recordSync(s.registry, thing, synced('c')), /changed while sync ran/);
  assert.equal(existsSync(`${s.registry}.lock`), false);
});

test('a suite that could not run does not hide a defect that a later suite confirms', (t) => {
  const steps = [{ cmd: ['bash', 'test-broken.sh'] }, { cmd: ['bash', 'test-thing.sh'] }];
  const r = replay(t, [{ ...GOOD, 'test-broken.sh': 'exit 3\n' }, BAD], { replay: steps });
  assert.deepEqual([r.status, r.result.verdict], [1, 'CONFIRMED'], r.stderr);
  assert.match(r.bundle.repro.cmd, /test-thing/);
  const both = replay(t, [{ ...GOOD, 'test-broken.sh': 'echo FAIL always; exit 1\n' }, BAD], { replay: steps });
  assert.deepEqual([both.status, both.result.verdict], [1, 'CONFIRMED'], both.stderr);
  const clear = replay(t, [{ ...GOOD, 'test-broken.sh': 'exit 3\n' }, NOTE], { replay: steps });
  assert.deepEqual([clear.status, clear.result.verdict, clear.bundle.infra], [2, 'INCONCLUSIVE', 'replay-error'], clear.stderr);
});

test('a process that a finished suite left behind is stopped', async (t) => {
  const dir = scratch(t);
  const pipe = join(dir, 'held');
  assert.equal(spawnSync('mkfifo', [pipe]).status, 0);
  const closed = readFile(pipe, 'utf8');
  const r = await runBounded(['bash', '-c', 'exec 3>held; (sleep 3; echo survived >&3) & exit 0'], { cwd: dir, env: process.env, timeoutS: 5, log: join(dir, 'log') });
  assert.deepEqual([r.exit, r.timedOut, await closed], [0, false, '']);
});

test('the git directory a hook exports does not reach the git calls of these tests', (t) => {
  const dir = scratch(t);
  repoWith(join(dir, 'caller'), [{ a: '1' }]);
  const code = `const { repoWith } = await import(process.argv[1]); repoWith(process.argv[2], [{ b: '2' }]); (await import('node:child_process')).execFileSync('git', ['-C', process.argv[2], '-c', 'user.name=t', '-c', 'user.email=t', 'commit', '-q', '--allow-empty', '-m', 'x']);`;
  const r = spawnSync(process.execPath, ['--input-type=module', '-e', code, join(HERE, 'qa-fixtures.mjs'), join(dir, 'fixture')], { encoding: 'utf8', env: { ...process.env, GIT_DIR: join(dir, 'caller', '.git') } });
  const count = (repo) => git(join(dir, repo), ['rev-list', '--count', 'HEAD']);
  assert.deepEqual([r.status, count('caller'), count('fixture')], [0, '1', '2'], r.stderr);
});

test('a suite that floods its log is stopped with the log at the limit, and its failure lines confirm nothing', async (t) => {
  const dir = scratch(t);
  const pipe = join(dir, 'held');
  assert.equal(spawnSync('mkfifo', [pipe]).status, 0);
  const closed = readFile(pipe, 'utf8');
  const log = join(dir, 'log');
  const r = await runBounded(['bash', '-c', 'exec 3>held; (sleep 3; echo survived >&3) & echo "FAIL early"; cat /dev/zero'], { cwd: dir, env: cleanEnv(), timeoutS: 5, log, logLimit: 100_000 });
  assert.deepEqual([r.logLimitHit, r.timedOut, r.exit, statSync(log).size, await closed], [true, false, null, 100_000, '']);
  const got = classifyReplay(r, /^\s*FAIL\b/);
  assert.deepEqual([got.outcome, got.infra], ['error', 'replay-error']);
  assert.match(got.lines.join(), /log limit/);
  assert.equal(classifyTlc({ ...r, exit: 12, output: 'Invariant X is violated' }).infra, 'tlc-error');
});

test('a replay over the log limit is INCONCLUSIVE, and so is a TLC run over it, never a witness', (t) => {
  const noisy = { ...GOOD, 'test-thing.sh': '[ "$(bash thing.sh)" = good ] && exit 0\necho "FAIL thing is not good"; head -c 17000000 /dev/zero; exit 1\n' };
  const suite = replay(t, [noisy, BAD]);
  assert.deepEqual([suite.status, suite.result?.verdict, suite.bundle?.infra], [2, 'INCONCLUSIVE', 'replay-error'], suite.stderr);
  assert.match(suite.bundle.reason, /log limit/);
  const tlc = replay(t, [GOOD, NOTE], { main: 'floods' });
  assert.deepEqual([tlc.status, tlc.result?.verdict, tlc.bundle?.infra], [2, 'INCONCLUSIVE', 'tlc-error'], tlc.stderr);
});

function fakeNpm(t, body) {
  const dir = scratch(t);
  const bin = put(dir, 'bin/npm', `#!/usr/bin/env node\n${body}\n`);
  chmodSync(bin, 0o755);
  const old = { PATH: process.env.PATH, HOME: process.env.HOME };
  process.env.PATH = `${join(dir, 'bin')}:${old.PATH}`;
  process.env.HOME = join(dir, 'home');
  t.after(() => Object.assign(process.env, old));
  return dir;
}

const listening = async (t, address, onConnection = (c) => c.end()) => {
  const server = createServer(onConnection);
  await new Promise((ok) => server.listen(address, ok));
  t.after(() => server.close());
  return server;
};

const PROBES = `
const net = require('node:net');
const proxy = new URL(process.env.npm_config_https_proxy);
const answer = (name, opts, send) => new Promise((done) => {
  let got = '';
  const c = net.connect(opts, () => send && c.write(send));
  c.on('data', (d) => { got += d; if (got.includes('registry-banner')) c.destroy(); });
  c.on('error', (e) => { got = e.code; });
  c.on('close', () => { console.log(name + ' ' + got.replace(/\\s+/g, ' ')); done(); });
});
const through = (name, target, verb = 'CONNECT') => answer(name, { host: proxy.hostname, port: proxy.port }, verb + ' ' + target + ' HTTP/1.1\\r\\nHost: x\\r\\nConnection: close\\r\\n\\r\\n');
`;

test('the boxed install reaches the public registry and nothing else', async (t) => {
  if (sandbox({ writable: [], readable: [] }) === null) { t.skip('bwrap does not run here'); return; }
  const local = await listening(t, { port: 0, host: '127.0.0.1' });
  const port = local.address().port;
  const registry = await listening(t, { port: 0, host: '127.0.0.1' }, (c) => c.end('registry-banner'));
  const abstract = `qa-replay-${process.pid}`;
  await listening(t, `\0${abstract}`);
  const dir = fakeNpm(t, `${PROBES}
(async () => {
  await answer('direct-local', { host: '127.0.0.1', port: ${port} });
  await answer('direct-abstract', { path: '\\0${abstract}' });
  await through('loopback', '127.0.0.1:${port}');
  await through('localhost', 'localhost:443');
  await through('other-host', 'example.org:443');
  await through('other-port', 'registry.npmjs.org:80');
  await through('plain-get', 'http://registry.npmjs.org/', 'GET');
  await through('registry', 'registry.npmjs.org:443');
  process.exit(1);
})();`);
  const repo = join(dir, 'repo');
  const work = join(dir, 'w'.repeat(100));
  mkdirSync(work);
  const [head] = repoWith(repo, [GOOD]);
  const upstream = { dial: () => createConnection(registry.address().port, '127.0.0.1') };
  const [step] = await direct(t, { repo, base: null, head, work, upstream, settings: { breach: '^FAIL', timeout_s: 60 } }, { replay: [{ cmd: ['true'], npm: true }] });
  assert.deepEqual(step.lines, ['npm ci failed']);
  const said = Object.fromEntries(readFileSync(step.runs[0].log, 'utf8').trim().split('\n').map((l) => [l.slice(0, l.indexOf(' ')), l.slice(l.indexOf(' ') + 1)]));
  assert.deepEqual([said['direct-local'], said['direct-abstract']], ['ECONNREFUSED', 'ECONNREFUSED']);
  for (const name of ['loopback', 'localhost', 'other-host', 'other-port', 'plain-get']) assert.match(said[name], /^HTTP\/1\.1 403 /, name);
  assert.match(said.registry, /^HTTP\/1\.1 200 .*registry-banner/);
  assert.equal(existsSync(join(work, 'install-head-0', 'proxy.sock')), false);
});

test('the proxy refuses a registry name that resolves to a private or loopback address', async (t) => {
  if (process.platform !== 'linux') { t.skip('the proxy socket is Linux only, as bwrap is'); return; }
  const registry = await listening(t, { port: 0, host: '127.0.0.1' }, (c) => c.end('registry-banner'));
  for (const address of ['127.0.0.1', '10.1.2.3', '192.168.1.1', '169.254.169.254', '::1', '::ffff:127.0.0.1', 'fd00::1']) { // leak-allow: private-lan-ip made-up addresses the proxy must refuse
    const dir = scratch(t);
    const proxy = await serveProxy(dir, { resolve: (host, options, done) => done(null, [{ address, family: address.includes(':') ? 6 : 4 }]), dial: ({ host, lookup }) => createConnection({ host, port: registry.address().port, family: 4, autoSelectFamily: false, lookup: (name, options, done) => lookup(name, options, (err) => (err ? done(err) : done(null, '127.0.0.1', 4))) }) });
    const said = await new Promise((done) => {
      let got = '';
      const c = createConnection(relative(process.cwd(), proxy.socket), () => c.write('CONNECT registry.npmjs.org:443 HTTP/1.1\r\n\r\n'));
      c.on('data', (d) => { got += d; });
      c.on('close', () => done(got));
    });
    proxy.close();
    assert.match(said, /^HTTP\/1\.1 403 /, address);
  }
});

test('an install that leaves node_modules as a link is refused and the suite does not run', async (t) => {
  const dir = fakeNpm(t, "require('node:fs').symlinkSync('..', require('node:path').join(process.argv[4], 'node_modules'));");
  const repo = join(dir, 'repo');
  const work = join(dir, 'work');
  mkdirSync(work);
  const [head] = repoWith(repo, [GOOD]);
  const [step] = await direct(t, { repo, base: null, head, work, settings: { breach: '^FAIL', timeout_s: 60 } }, { replay: [{ cmd: ['true'], npm: true }] });
  assert.deepEqual([step.outcome, step.infra, step.lines], ['error', 'replay-error', ['node_modules is not a plain directory after the install']]);
});

test('--budget-s ends the whole run: a slow model or suite is INCONCLUSIVE with its fault, never CONFIRMED and never finished', (t) => {
  const run = (budget, options, commits = [GOOD, NOTE]) => {
    const started = Date.now();
    const r = replayWith(t, commits, { timeoutS: 600, limitS: 600, ...options }, ['--budget-s', String(budget)]);
    assert.ok(Date.now() - started < 300000, `took ${Date.now() - started} ms`);
    return [r.models[0].verdict, r.models[0].infra, /broke once/.test(r.models[0].reason)];
  };
  const slow = { 'test-thing.sh': 'sleep 4; test "$(bash thing.sh)" = good || { echo "FAIL thing is not good"; exit 1; }\n' };
  const both = { ...GOOD, 'test-old.sh': 'echo FAIL always; exit 1\n', 'test-thing.sh': 'sleep 600\n' };
  assert.deepEqual(run(3, { main: 'hangs' }), ['INCONCLUSIVE', 'tlc-timeout', false]);
  assert.deepEqual(run(3, { replay: [{ cmd: ['sleep', '60'] }] }), ['INCONCLUSIVE', 'replay-timeout', false]);
  assert.deepEqual(run(7, {}, [{ ...GOOD, ...slow }, BAD]), ['INCONCLUSIVE', 'replay-timeout', true]);
  const two = { replay: [{ cmd: ['bash', 'test-old.sh'] }, { cmd: ['bash', 'test-thing.sh'] }] };
  assert.deepEqual(run(4, two, [both, NOTE]), ['PREEXISTING', 'replay-timeout', false]);
  const baseCut = { ...both, 'test-thing.sh': 'test "$(bash thing.sh)" = good && sleep 600; sleep 1; echo FAIL thing is not good; exit 1\n' };
  assert.deepEqual(run(8, two, [baseCut, BAD]), ['PREEXISTING', 'replay-timeout', false]);
});

test('real code that breaks is CONFIRMED also when the model cannot run', (t) => {
  const r = replay(t, [GOOD, BAD], {}, { env: { JAVA: '/nonexistent' } });
  assert.deepEqual([r.status, r.result.verdict, r.bundle.model.status], [1, 'CONFIRMED', 'infra'], r.stderr);
});

test('a stopped run leaves no process and no folder behind', async (t) => {
  const dir = scratch(t);
  const repo = join(dir, 'repo');
  const shas = repoWith(repo, [GOOD, NOTE]);
  const s = station(dir, { main: 'hangs', timeoutS: 600 });
  const [started, held] = ['started', 'held'].map((n) => join(dir, n));
  spawnSync('mkfifo', [started, held]);
  const tmp = join(dir, 'tmp');
  mkdirSync(tmp);
  put(dir, 'bin/java', `#!/bin/sh\n[ "$1" = -version ] && exit 0\nexec 3> ${held}\necho up > ${started}\nsleep 10\necho outlived >&3\n`);
  const said = readFile(held, 'utf8');
  const child = spawn(process.execPath, [join(HERE, 'qa-model-replay.mjs'), '--base', shas[0], '--head', shas[1], '--repo', repo, '--registry', s.registry, '--bucket', s.bucket], { env: { ...s.env, TMPDIR: tmp }, stdio: 'ignore' });
  const ended = new Promise((ok) => child.once('exit', ok));
  await readFile(started, 'utf8');
  child.kill('SIGTERM');
  assert.deepEqual([await ended, await said], [143, '']);
  assert.deepEqual(readdirSync(tmp), []);
});

for (const place of ['usual path', 'path below the scratch folder']) test(`a boxed suite has a private home at its ${place} and a short scratch folder, and a random name does not make its failure look new`, async (t) => {
  if (place !== 'usual path') {
    const usual = process.env.HOME;
    t.after(() => {
      if (usual === undefined) delete process.env.HOME;
      else process.env.HOME = usual;
    });
    process.env.HOME = join(side.SCRATCH, `home-${process.pid}`);
  }
  if (sandbox({ writable: [], readable: [] }) === null) {
    if (process.env.GITHUB_JOB === 'other-js-suites') assert.fail(`bubblewrap required for the private home at its ${place}`);
    t.skip('bwrap does not run here');
    return;
  }
  const dir = scratch(t);
  const repo = join(dir, 'repo');
  const mark = `seen-${process.pid}`;
  const [head] = repoWith(repo, [{ 'test-tmp.sh': `[ "$TMPDIR $HOME" = "${side.SCRATCH} ${homedir()}" ] && touch "$HOME/${mark}" "$TMPDIR/${mark}" || exit 3; d=$(mktemp -d "$TMPDIR/x.XXXXXX"); echo "FAIL $d/a is wrong"; exit 1\n` }]);
  const work = join(dir, 'work');
  mkdirSync(work);
  const [step] = await direct(t, { repo, base: null, head, work, settings: { breach: '^FAIL', timeout_s: 60 } }, { replay: [{ cmd: ['bash', 'test-tmp.sh'] }] });
  assert.equal(step.outcome, 'breach', step.lines.join());
  for (const d of [side.SCRATCH, homedir()]) assert.ok(!existsSync(join(d, mark)), d);
});

test('without TMPDIR the replay works in the disk scratch root of the station and leaves nothing there', (t) => {
  const root = join(scratch(t), 'root');
  const r = replay(t, [{ ...GOOD, 'test-thing.sh': 'echo "at $HIMMEL_TMP_ROOT"\n' }, NOTE], {}, { env: { TMPDIR: undefined, HIMMEL_TMP_ROOT: root } });
  assert.equal(r.status, 0, r.stderr);
  const log = r.bundle.artifacts.map((a) => readFileSync(join(r.dir, 'out/thing', a.path), 'utf8')).find((x) => x.startsWith('at '));
  assert.ok(log?.startsWith(`at ${root}/qa-work-`), log);
  assert.deepEqual(readdirSync(root), []);
});

test('a checkout keeps the address of its repository without any login in it, and cannot push there', (t) => {
  const dir = scratch(t);
  const repo = join(dir, 'repo');
  const [head] = repoWith(repo, [GOOD]);
  const plain = 'https://example.invalid/acme/widget.git';
  const cases = [
    [null, repo], [plain, plain], ['git@example.invalid:acme/widget.git', 'git@example.invalid:acme/widget.git'],
    ['https://user:word@example.invalid/acme/widget.git', plain], ['https://user:w@rd@example.invalid/acme/widget.git', plain],
    ['HTTPS://word@example.invalid/acme/widget.git?token=word#word', plain], ['ssh://git:word@example.invalid/acme/widget.git', 'ssh://example.invalid/acme/widget.git'],
    ['git:word@example.invalid:acme/widget.git', 'git@example.invalid:acme/widget.git'], ['https://user:wo/rd@example.invalid/acme/widget.git', repo],
  ];
  git(repo, ['config', 'url.https://word@rewritten.invalid/.insteadOf', 'https://example.invalid/']);
  for (const [i, [origin, want]] of cases.entries()) {
    if (origin) git(repo, ['config', 'remote.origin.url', origin]);
    const made = side.checkoutSide(repo, head, join(dir, `made-${i}`));
    assert.deepEqual([[], ['--push']].map((a) => git(made, ['remote', 'get-url', ...a, 'origin'])), [want, 'no-push-from-a-replay'], origin ?? 'no origin');
    assert.doesNotMatch(readFileSync(join(made, '.git/config'), 'utf8'), /w[o@]\/?rd/);
  }
});

function replayWith(t, commits, options, args) {
  const dir = scratch(t);
  const repo = join(dir, 'repo');
  const shas = repoWith(repo, commits);
  const s = station(dir, { blob: blobOf(repo, shas[1], 'thing.sh'), ...options });
  const r = spawnSync(process.execPath, [join(HERE, 'qa-model-replay.mjs'), '--base', shas[0], '--head', shas[1], '--repo', repo, '--registry', s.registry, '--bucket', s.bucket, '--out', join(dir, 'out'), '--json', ...args], { encoding: 'utf8', env: s.env });
  return JSON.parse(r.stdout || assert.fail(r.stderr));
}
