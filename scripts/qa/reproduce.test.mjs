import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { chmodSync, existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import { test } from 'node:test';
import { bundle, put, repoWith, scratch } from './qa-fixtures.mjs';
import { HERE, sha256 } from './qa-lib.mjs';
import { SCRATCH, sandbox } from './qa-replay-side.mjs';
import { validateBundle } from './qa-verdict.mjs';

function reproduce(t, command, { symptom = 'BROKEN', extra = [], env = {}, dirty = null, files = { 'thing.sh': 'echo fine\n' }, cls = ['--class', 'seam'] } = {}) {
  const dir = scratch(t);
  const repo = join(dir, 'repo');
  const [commit] = repoWith(repo, [files]);
  if (dirty !== null) put(repo, 'thing.sh', dirty);
  const out = join(dir, 'out');
  const r = spawnSync(process.execPath, [join(HERE, 'qa-reproduce.mjs'), '--ticket', 'ABC-12', '--rev', 'HEAD', '--expected', 'thing says fine', '--symptom', symptom, ...cls, '--out', out, ...extra, '--json', '--', ...command],
    { cwd: repo, encoding: 'utf8', env: { ...process.env, HIMMEL_SUITE_SEMAPHORE_DIR: join(dir, 'slots'), ...env } });
  const path = join(out, 'bundle.json');
  return { status: r.status, stderr: r.stderr, out, commit, dir, bundle: existsSync(path) ? JSON.parse(readFileSync(path, 'utf8')) : null };
}

const valid = (r) => assert.deepEqual(validateBundle(r.bundle, r.out), []);

test('a symptom in both runs is PREEXISTING on the unpatched commit', (t) => {
  const r = reproduce(t, ['bash', 'thing.sh'], { files: { 'thing.sh': 'echo BROKEN\nexit 1\n' } });
  assert.equal(r.status, 0, r.stderr);
  assert.deepEqual([r.bundle.verdict, r.bundle.base, r.bundle.head, r.bundle.root, r.bundle.class, r.bundle.repro.actual], ['PREEXISTING', r.commit, r.commit, 'abc-12', 'seam', 'BROKEN']);
  assert.match(r.bundle.reason, /root cause is not diagnosed/);
  valid(r);
});

test('a symptom shown by a command that exits 0 still counts', (t) => {
  assert.equal(reproduce(t, ['bash', 'thing.sh'], { files: { 'thing.sh': 'echo BROKEN\n' } }).status, 0);
});

test('two clean runs without the symptom are NOT-REPRODUCED', (t) => {
  const r = reproduce(t, ['bash', 'thing.sh']);
  assert.equal(r.status, 1, r.stderr);
  assert.equal(r.bundle.verdict, 'NOT-REPRODUCED');
  assert.match(r.bundle.reason, /exit codes 0 and 0.*write no fix/);
  assert.deepEqual([r.bundle.root, r.bundle.class, r.bundle.infra, r.bundle.repro.runs.length], [undefined, undefined, undefined, 2]);
  valid(r);
});

test('a command that fails without the symptom never says to write no fix', (t) => {
  for (const [script, codes] of [['echo other; exit 1\n', /exit codes 1 and 1/], ['case "$PWD" in */run-2/*) exit 3 ;; esac\n', /exit codes 0 and 3/]]) {
    const r = reproduce(t, ['bash', 'thing.sh'], { files: { 'thing.sh': script } });
    assert.deepEqual([r.status, r.bundle.verdict], [2, 'INCONCLUSIVE'], r.stderr);
    assert.match(r.bundle.reason, codes);
    assert.match(r.bundle.reason, /failed without the symptom.*read its logs/);
    assert.doesNotMatch(r.bundle.reason, /write no fix/);
    valid(r);
  }
});

test('the command has its own temp folder and home, empty in each run, and the real home stays closed', (t) => {
  if (sandbox({ writable: [], readable: [] }) === null) { t.skip('bwrap does not run here'); return; }
  const real = scratch(t);
  put(real, 'left-by-the-caller', 'SECRET\n');
  const script = [
    `cat '${real}/left-by-the-caller'`,
    `[ "$TMPDIR $HOME" = '${SCRATCH} ${real}' ] || { echo "other folders: $TMPDIR $HOME"; exit 1; }`,
    `d=$(mktemp -d '${SCRATCH}/qa-x.XXXXXX') || exit 1`,
    `[ ! -e "$HOME/mark" ] && [ ! -e '${SCRATCH}/mark' ] || { echo "the first run left a mark"; exit 1; }`,
    `: >"$HOME/mark" && : >'${SCRATCH}/mark' && echo BROKEN`, ''].join('\n');
  const r = reproduce(t, ['bash', 'thing.sh'], { files: { 'thing.sh': script }, env: { HOME: real } });
  const log = readFileSync(join(r.out, 'run-1.log'), 'utf8');
  assert.deepEqual([r.status, r.bundle.verdict], [0, 'PREEXISTING'], log);
  assert.doesNotMatch(log, /SECRET/);
  for (const d of [SCRATCH, real]) assert.ok(!existsSync(join(d, 'mark')), d);
});

test('a blank-line symptom needs a blank line, and a symptom may span lines', (t) => {
  const status = (script, symptom) => reproduce(t, ['bash', 'thing.sh'], { files: { 'thing.sh': script }, symptom }).status;
  assert.equal(status('echo fine\n', '^$'), 1);
  assert.equal(status('true\n', '^$'), 1);
  assert.equal(status("printf 'fine\\r\\n'\n", '^$'), 1);
  assert.equal(status('echo\n', '^$'), 0);
  assert.equal(status('echo BROKEN\n', 'BROKEN\\n'), 0);
  assert.equal(status('echo one; echo; echo two\n', '^$'), 0);
  assert.equal(status('echo "Error: no total"; echo "  at sum"\n', 'no total\\n +at sum$'), 0);
  assert.equal(status('echo "Error: no total"; echo "  at sum"\n', '^ +at sum$'), 0);
});

test('the actual text is the line the symptom starts on, not the one before it', (t) => {
  for (const symptom of ['\\nBROKEN', 'BROKEN', 'ROKEN \\d']) {
    const r = reproduce(t, ['bash', 'thing.sh'], { files: { 'thing.sh': 'echo fine; echo "BROKEN 7"\n' }, symptom });
    assert.equal(r.bundle.repro.actual, 'BROKEN 7', symptom);
  }
  const blank = reproduce(t, ['bash', 'thing.sh'], { files: { 'thing.sh': 'echo; echo fine\n' }, symptom: '^$' });
  assert.match(blank.bundle.repro.actual, /blank line/);
});

test('a time limit that passes before the command starts is capacity', (t) => {
  const bin = scratch(t);
  chmodSync(put(bin, 'bwrap', '#!/usr/bin/env bash\n[ "${!#}" = true ] && exit 0\nexec tail -f /dev/null\n'), 0o755);
  const r = reproduce(t, ['bash', 'thing.sh'], { env: { PATH: `${bin}:${process.env.PATH}` }, extra: ['--timeout', '1'] });
  assert.deepEqual([r.status, r.bundle.verdict, r.bundle.infra], [2, 'INCONCLUSIVE', 'capacity'], r.stderr);
});

test('a sandbox that fails after its probe is INCONCLUSIVE, not a finished run', (t) => {
  const bin = scratch(t);
  const fake = put(bin, 'bwrap', '#!/usr/bin/env bash\n[ "${!#}" = true ] && exit 0\necho "bwrap: setup failed"; exit 1\n');
  chmodSync(fake, 0o755);
  const r = reproduce(t, ['bash', 'thing.sh'], { env: { PATH: `${bin}:${process.env.PATH}` } });
  assert.equal(r.status, 2, r.stderr);
  assert.deepEqual([r.bundle.verdict, r.bundle.infra], ['INCONCLUSIVE', 'replay-error']);
  assert.match(r.bundle.reason, /sandbox did not start/);
});

test('the caller\'s uncommitted edit never reaches the run', (t) => {
  assert.equal(reproduce(t, ['bash', 'thing.sh'], { dirty: 'echo BROKEN\n' }).status, 1);
});

test('a symptom in one run of two is flaky', (t) => {
  const script = 'case "$PWD" in */run-1/*) echo BROKEN ;; esac\n';
  const r = reproduce(t, ['bash', 'thing.sh'], { files: { 'thing.sh': script } });
  assert.equal(r.status, 2, r.stderr);
  assert.match(r.bundle.reason, /flaky/);
  valid(r);
});

test('a command that cannot start, is killed or runs out of time is never NOT-REPRODUCED', (t) => {
  for (const [command, infra, extra] of [
    [['no-such-program-qa'], 'replay-error', []],
    [['./thing.sh'], 'replay-error', []],
    [['bash', '-c', 'kill -KILL $$'], 'replay-error', []],
    [['tail', '-f', 'thing.sh'], 'replay-timeout', ['--timeout', '1']],
    [['bash', 'thing.sh'], 'replay-error', ['--cwd', 'absent']],
  ]) {
    const r = reproduce(t, command, { extra });
    assert.equal(r.status, 2, `${command.join(' ')}: ${r.stderr}`);
    assert.deepEqual([r.bundle.verdict, r.bundle.infra], ['INCONCLUSIVE', infra], command.join(' '));
    valid(r);
  }
});

test('no free suite slot is capacity', (t) => {
  const dir = scratch(t);
  const env = { HIMMEL_SUITE_SEMAPHORE_DIR: put(dir, 'not-a-directory', '') };
  const r = reproduce(t, ['bash', 'thing.sh'], { env });
  assert.equal(r.status, 2, r.stderr);
  assert.equal(r.bundle.infra, 'capacity');
});

test('bad arguments and a used --out exit 2 and write no bundle', (t) => {
  for (const options of [{ symptom: '(' }, { cls: [] }, { cls: ['--class', 'unknown'] }, { extra: ['--cwd', '..'] }]) {
    const r = reproduce(t, ['bash', 'thing.sh'], options);
    assert.equal(r.status, 2);
    assert.equal(r.bundle, null);
    assert.match(r.stderr, /^qa-reproduce\.mjs: --/);
  }
  const used = scratch(t);
  const r = reproduce(t, ['bash', 'thing.sh']);
  const again = spawnSync(process.execPath, [join(HERE, 'qa-reproduce.mjs'), '--ticket', 'ABC-12', '--rev', 'HEAD', '--expected', 'e', '--symptom', 's', '--class', 'seam', '--out', used, '--', 'true'], { cwd: join(r.dir, 'repo'), encoding: 'utf8' });
  assert.equal(again.status, 2);
  assert.match(again.stderr, /new directory/);
});

const run = (over = {}, log = 'run-1.log') => ({ outcome: 'absent', exit: 0, clean: true, log, ...over });
const absent = (over = {}) => bundle({
  verdict: 'NOT-REPRODUCED', class: undefined, root: null, base_run: undefined,
  repro: { cmd: 'bash thing.sh', expected: 'fine', symptom: 'BROKEN', runs: [run(), run({}, 'run-2.log')] },
  artifacts: ['run-1.log', 'run-2.log'].map((path) => ({ path, sha256: sha256('log') })), ...over,
});
const repro = (over) => absent({ repro: { ...absent().repro, ...over } });

test('NOT-REPRODUCED is accepted only as two finished, clean, hashed runs that name no cause', () => {
  assert.deepEqual(validateBundle(absent()), []);
  const second = (over) => repro({ runs: [run(), run(over, 'run-2.log')] });
  const cases = {
    'no command': repro({ cmd: '' }), 'no expected': repro({ expected: '' }), 'no symptom': repro({ symptom: '' }),
    'one run': repro({ runs: [run()] }), 'a breach': second({ outcome: 'breach' }), 'not clean': second({ clean: false }),
    'cannot start': second({ exit: 127 }), killed: second({ exit: 137 }), 'no exit': second({ exit: null }), 'unhashed log': second({ log: 'other.log' }),
    'one log twice': repro({ runs: [run(), run()] }), 'a root': absent({ root: 'wrong-count' }), 'a class': absent({ class: 'seam' }),
    infra: absent({ infra: 'capacity' }), 'short sha': absent({ head: 'abc' }), 'no artifacts': absent({ artifacts: [] }),
    prose: absent({ repro: undefined, artifacts: undefined }), 'a base_run': absent({ base_run: 'pass' }),
  };
  for (const [name, b] of Object.entries(cases)) assert.notDeepEqual(validateBundle(b), [], name);
});

test('the ledger records NOT-REPRODUCED and the scorecard gives it no credit', (t) => {
  const r = reproduce(t, ['bash', 'thing.sh']);
  const ledger = join(r.dir, 'ledger.jsonl');
  const node = (file, ...args) => spawnSync(process.execPath, [join(HERE, file), ...args], { encoding: 'utf8' });
  const said = node('qa-verdict.mjs', join(r.out, 'bundle.json'));
  assert.equal(said.stdout, 'valid NOT-REPRODUCED product_credit=0\n');
  const recorded = node('qa-ledger.mjs', 'run', '--ledger', ledger, '--bundle', join(r.out, 'bundle.json'), '--by', 'checker-1');
  assert.equal(recorded.status, 0, recorded.stderr);
  const s = JSON.parse(node('qa-scorecard.mjs', '--ledger', ledger, '--json').stdout);
  assert.deepEqual([s.live.runs, s.live.alert_roots, s.live.confirmed, s.live.unique], [1, 0, [], []]);
});
