// Promise: a pull request that touches code a formal model describes is checked against it: a break is red, what could not be checked is never green, other changes start nothing.
// Layer: the real programs on a small repository with a stand-in for Java. Nearest test: model-replay.test.mjs, which never asks what a pull request shows.
// Seen failing: without qa-pr-models.mjs and its jobs every case is red; with CONFIRMED read as clear the planted fault ends green. Deterministic: a scratch repository, a stand-in for Java, no network and no fixed wait.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { chmodSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import { test } from 'node:test';
import { put, repoWith, scratch, station } from './qa-fixtures.mjs';
import { HERE, REPO } from './qa-lib.mjs';

const REGISTRY = 'scripts/qa/model-registry.json';
const CODE = { 'thing.sh': 'echo good\n', 'test-thing.sh': 'test "$(bash thing.sh)" = good || { echo "FAIL thing is not good"; exit 1; }\n' };
const BAD = { 'thing.sh': 'echo bad\n' };
const SAME = { 'thing.sh': 'echo good # same\n' };

/** A repository whose registry holds one model kept beside the code, matched to the last version of thing.sh. */
function change(t, edit, { model = {}, checks, java, registryOnly = false, entries, bin, control } = {}) {
  const dir = scratch(t);
  const s = station(dir, { control });
  const reg = JSON.parse(readFileSync(s.registry, 'utf8'));
  const [m] = reg.models;
  const here = (p) => `scripts/${p}`;
  const files = Object.fromEntries(m.sha256.map(({ path }) => [here(path), readFileSync(join(s.bucket, path), 'utf8')]));
  Object.assign(m, { spec: here(m.spec), config: here(m.config), sha256: m.sha256.map((x) => ({ ...x, path: here(x.path) })), controls: m.controls.map((c) => ({ spec: here(c.spec), config: here(c.config) })) });
  const after = { ...CODE, ...edit }['thing.sh'];
  const blob = spawnSync('git', ['hash-object', '--stdin'], { input: after, encoding: 'utf8' }).stdout.trim();
  m.synced.blobs = [{ path: 'thing.sh', blob }];
  Object.assign(m, model);
  if (checks) reg.path_checks = checks;
  const registry = { [REGISTRY]: JSON.stringify(reg) };
  const earlier = { [REGISTRY]: JSON.stringify({ ...reg, models: [{ ...m, synced: { ...m.synced, note: 'earlier' } }] }) };
  const repo = join(dir, 'repo');
  const [base, head] = repoWith(repo, [{ ...CODE, ...files, ...(registryOnly ? earlier : registry) }, registryOnly ? registry : { ...edit, ...(entries ? { [REGISTRY]: JSON.stringify({ ...reg, ...(typeof entries === 'function' ? entries(reg) : entries) }) } : {}) }]);
  const env = { ...s.env, ...(java ? { JAVA: java } : {}) };
  if (bin) env.PATH = `${bin}:${env.PATH}`;
  delete env.GITHUB_OUTPUT;
  delete env.GITHUB_STEP_SUMMARY;
  return (mode, ...more) => {
    const r = spawnSync(process.execPath, [join(HERE, 'qa-pr-models.mjs'), mode, '--base', base, '--head', head, '--repo', repo, ...more], { encoding: 'utf8', env });
    assert.equal(r.status, 0, r.stderr);
    return { last: r.stdout.trim().split('\n').pop(), out: r.stdout };
  };
}

test('a change to other files starts nothing and says nothing', (t) => {
  assert.equal(change(t, { 'README.md': 'x' })('pick').out, 'models=false\n');
});

test('a harmless change to a described file is started and ends clear', (t) => {
  const go = change(t, SAME);
  assert.equal(go('pick').last, 'models=true');
  const r = go('run');
  assert.equal(r.last, 'said=clear', r.out);
});

test('a fault in the described code is broken and names the failed assertion', (t) => {
  const r = change(t, BAD)('run');
  assert.equal(r.last, 'said=broken', r.out);
  assert.match(r.out, /^::error .*thing: BROKEN: .*FAIL thing is not good/m);
});

test('no Java and a model that shows a known fault are not checked, each with its reason', (t) => {
  const cases = [
    [{ java: '/nonexistent/java' }, /does not run/],
    [{ model: { controls: [] } }, /no planted control/],
  ];
  for (const [options, why] of cases) {
    const r = change(t, SAME, options)('run');
    assert.equal(r.last, 'said=unchecked', r.out);
    assert.match(r.out, /^::warning .*thing: NOT CHECKED: /m);
    assert.match(r.out, why);
  }
  for (const options of [{ java: '/nonexistent/java' }, { control: 'holds' }]) {
    const fails = change(t, BAD, options)('run');
    assert.equal(fails.last, 'said=unchecked', fails.out);
    assert.match(fails.out, /NOT CHECKED: the model checker gave no full result; .*FAIL thing is not good/);
  }
});

const OLDER = { synced: { commit: '0'.repeat(40), blobs: [{ path: 'thing.sh', blob: 'f'.repeat(40) }] } };

test('a model left behind by the change is old: the run names the files and the command, and a fault in the code still wins', (t) => {
  const old = change(t, SAME, { model: OLDER })('run');
  assert.equal(old.last, 'said=old', old.out);
  assert.match(old.out, /^::error .*thing: OLD: its code has moved: thing\.sh\. .*qa-model-replay\.mjs sync --model thing/m);
  const broken = change(t, BAD, { model: OLDER })('run');
  assert.equal(broken.last, 'said=broken', broken.out);
  for (const options of [{ java: '/nonexistent/java' }, { control: 'holds' }]) {
    const noResult = change(t, BAD, { ...options, model: OLDER })('run');
    assert.equal(noResult.last, 'said=old', noResult.out);
  }
});

test('a model kept elsewhere is named, and does not hide the answer of the ones that ran', (t) => {
  const sum = 'a'.repeat(64);
  const outside = { spec: 'model/M.tla', config: 'model/M.cfg', controls: [], sha256: ['model/M.tla', 'model/M.cfg'].map((path) => ({ path, sha256: sum })) };
  const check = [{ id: 'path', sources: ['deep/'], cmd: ['bash', '-c', 'exit 0'] }];
  const r = change(t, { ...SAME, 'deep/a.mjs': 'x' }, { model: outside, checks: check })('run');
  assert.equal(r.last, 'said=clear', r.out);
  assert.match(r.out, /^::warning .*thing: NOT CHECKED: its model is not in this repository/m);
});

test('a model without a replay, or one kept outside the repository, starts no machine and is named', (t) => {
  const sum = 'a'.repeat(64);
  const outside = { spec: 'model/M.tla', config: 'model/M.cfg', controls: [], sha256: ['model/M.tla', 'model/M.cfg'].map((path) => ({ path, sha256: sum })) };
  for (const [model, why] of [[{ replay: [] }, /NOT CHECKED: it has no replay/], [outside, /NOT CHECKED: its model is not in this repository/]]) {
    const r = change(t, SAME, { model })('pick');
    assert.equal(r.last, 'models=false', r.out);
    assert.match(r.out, why);
  }
});

test('an edited entry of the registry is run although no described file changed', (t) => {
  const go = change(t, {}, { registryOnly: true });
  assert.equal(go('pick').last, 'models=true');
  assert.equal(go('run').last, 'said=clear');
});

test('a check that follows the path: 0 is clear, 1 is broken, 4 is old, 2, 3 or a signal is not checked, and broken wins', (t) => {
  const check = (end) => [{ id: 'path', sources: ['deep/'], cmd: ['bash', '-c', `echo 'FAIL - the real code lets it through'; ${end}`] }];
  for (const [end, said] of [['exit 0', 'clear'], ['exit 1', 'broken'], ['exit 4', 'old'], ['exit 2', 'unchecked'], ['exit 3', 'unchecked'], ['kill -9 $$', 'unchecked']]) {
    const go = change(t, { 'deep/a.mjs': 'x' }, { checks: check(end) });
    assert.equal(go('pick').last, 'models=true');
    const r = go('run');
    assert.equal(r.last, `said=${said}`, r.out);
  }
  const both = change(t, { ...SAME, 'deep/a.mjs': 'x' }, { checks: check('exit 1'), java: '/nonexistent/java' })('run');
  assert.equal(both.last, 'said=broken', both.out);
});

test('a change that takes a model or a check out of the registry does not get away from it', (t) => {
  const check = { id: 'path', sources: ['deep/'], cmd: ['bash', '-c', 'exit 0'] };
  const edit = { ...SAME, 'deep/a.mjs': 'x' };
  const gone = change(t, edit, { checks: [check], entries: { models: [], path_checks: [] } })('pick');
  assert.equal(gone.last, 'models=false', gone.out);
  for (const id of ['thing', 'path']) assert.match(gone.out, new RegExp(`^::warning .*${id}: NOT CHECKED: this change takes its entry out`, 'm'));
  const narrowed = change(t, edit, { checks: [check], entries: { path_checks: [{ ...check, sources: ['else/'] }] } })('run');
  assert.match(narrowed.out, /^- path: holds/m);
  const elsewhere = { commit: '0'.repeat(40), blobs: [{ path: 'else.sh', blob: 'f'.repeat(40) }] };
  const cut = change(t, { ...SAME, 'deep/a.mjs': 'x' }, { checks: [check], entries: (reg) => ({ models: [{ ...reg.models[0], synced: elsewhere }] }) })('run');
  assert.match(cut.out, /^::warning .*thing: NOT CHECKED: this change takes a file it touches off its list/m);
  const away = change(t, edit, { checks: [check], entries: (reg) => ({ models: [{ ...reg.models[0], spec: 'else/M.tla', sha256: [...reg.models[0].sha256, { path: 'else/M.tla', sha256: 'a'.repeat(64) }] }] }) })('run');
  assert.equal(away.last, 'said=unchecked', away.out);
  assert.match(away.out, /^::warning .*thing: NOT CHECKED: this change moves its model out of the repository/m);
});

function javaThat(t, lines) {
  const java = put(scratch(t), 'java', `#!/bin/sh\n[ "$1" = -version ] && exit 0\n${lines}\n`);
  chmodSync(java, 0o755);
  return java;
}

test('each start of the model checker gets a temporary folder of its own', (t) => {
  const java = javaThat(t, `own=
for a in "$@"; do case "$a" in -Djava.io.tmpdir=*) own="\${a#*=}" ;; esac; done
[ -n "$own" ] && mkdir "$own/unpacked" || exit 150
case "$(head -1 run.cfg)" in holds) echo "No error has been found." ;; *) echo "Invariant OneOwner is violated."; exit 12 ;; esac`);
  const r = change(t, SAME, { java })('run');
  assert.equal(r.last, 'said=clear', r.out);
});

test('without a sandbox nothing of the change is started and the model is named as not checked', (t) => {
  const bin = scratch(t);
  chmodSync(put(bin, 'bwrap', '#!/bin/sh\nexit 1\n'), 0o755);
  const r = change(t, BAD, { bin })('run', '--require-box');
  assert.equal(r.last, 'said=unchecked', r.out);
  assert.match(r.out, /^::warning .*thing: NOT CHECKED: .*no box/m);
});

test('a check that follows the path cannot write the answer of the job or hide a warning', (t) => {
  const check = { id: 'path\n::stop-commands::y', sources: ['deep/'], cmd: ['bash', '-c', '[ -z "$GITHUB_OUTPUT" ] && echo "::stop-commands::x ##[stop-commands]x"'] };
  const r = change(t, { 'deep/a.mjs': 'x' }, { checks: [check] })('run');
  assert.equal(r.last, 'said=clear', r.out);
  assert.match(r.out, /^\| ::stop-commands::x ## \[stop-commands\]x$/m);
  assert.match(r.out, /^- path ::stop-commands::y: holds/m);
});

test('the state database check ends with 3, not with a break, when the model checker gives no result', (t) => {
  const java = javaThat(t, 'echo stopped; exit 150');
  const env = { ...process.env, JAVA: java, TLA2TOOLS: java, HIMMEL_TMP_ROOT: scratch(t) };
  const r = spawnSync(process.execPath, [join(REPO, 'scripts/state/model/check.mjs')], { encoding: 'utf8', env });
  assert.equal(r.status, 3, r.stdout + r.stderr);
  assert.match(r.stdout, /^NO ANSWER - WorkList: /m);
});

test('the pull request run asks for the models, and only clear makes the job "formal models" green', () => {
  const text = readFileSync(join(REPO, '.github/workflows/pr.yml'), 'utf8');
  const job = (name) => text.match(new RegExp(`^  ${name}:\\n(?:(?:    .*)?\\n)+`, 'm'))[0];
  assert.match(job('pick'), /id: models\n +run: node scripts\/qa\/qa-pr-models\.mjs pick --base HEAD\^1 --head HEAD\n/);
  assert.match(job('model-run'), /\n    if: \$\{\{ needs\.pick\.outputs\.models == 'true' && github\.event_name != 'merge_group' \}\}\n/);
  assert.match(job('model-run'), /id: run\n +run: node scripts\/qa\/qa-pr-models\.mjs run --base HEAD\^1 --head HEAD --require-box\n/);
  assert.match(job('model-run'), /said: \$\{\{ steps\.run\.outputs\.said \}\}/);
  assert.match(job('models'), /\n    if: \$\{\{ needs\.model-run\.outputs\.said == 'clear' \|\| needs\.model-run\.outputs\.said == 'broken' \|\| needs\.model-run\.outputs\.said == 'old' \}\}\n/);
  const gate = job('models').match(/\n {10}(\[ .*)\n/)[1];
  for (const [said, status] of [['clear', 0], ['broken', 1], ['old', 1]]) assert.equal(spawnSync('bash', ['-ec', gate], { env: { ...process.env, SAID: said } }).status, status);
});
