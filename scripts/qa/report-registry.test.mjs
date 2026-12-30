import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { chmodSync, cpSync, existsSync, mkdirSync, readFileSync, readdirSync, statSync, writeFileSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { delimiter, join } from 'node:path';
import { test } from 'node:test';
import { bundle, put, repoWith, scratch, station } from './qa-fixtures.mjs';
import { HERE, REPO, blobOf, sha256 } from './qa-lib.mjs';
import { loadRegistry, sourcesOf } from './qa-registry.mjs';

const SCRIPT = join(REPO, 'scripts/handover/chief-kit/model-check-report.sh');
const LEGACY = ['queue-lock', 'succession-tracker'];
const GOOD = { 'thing.sh': 'echo good\n', 'test-thing.sh': 'test "$(bash thing.sh)" = good || { echo "FAIL thing is not good"; exit 1; }\n' };

const exec = (path, text) => { writeFileSync(path, `#!/bin/bash\n${text}`); chmodSync(path, 0o755); };

function treeDigest(dir) {
  const h = createHash('sha256');
  for (const name of readdirSync(dir).sort()) h.update(`${name}\0`).update(createHash('sha256').update(readFileSync(join(dir, name))).digest());
  return h.digest('hex');
}

function harness(t, commits, options = {}, { files = null, registry = null, after = null } = {}) {
  const dir = scratch(t);
  const repo = join(dir, 'repo');
  const first = repoWith(repo, commits);
  const s = station(dir, { blob: blobOf(repo, first.at(-1), 'thing.sh') ?? 'f'.repeat(40), ...options });
  const text = registry ?? readFileSync(s.registry, 'utf8');
  const [registered, later] = repoWith(repo, [{ 'scripts/qa/model-registry.json': text }, ...(after ? [after] : [])]);
  const head = later ?? registered;
  const base = after ? registered : first.at(-2) ?? first.at(-1);
  const bin = join(dir, 'bin');
  const state = join(dir, 'handover');
  cpSync(s.bucket, join(state, 'fixture/himmel'), { recursive: true });
  exec(join(bin, 'sha256sum'), "printf '%s  fixture\\n' 936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88\n");
  exec(join(bin, 'gh'), 'case " $* " in *" --jq "*) echo "$EXPECTED_HEAD" ;; *) echo "$PR_METADATA" ;; esac\n');
  exec(join(bin, 'offbox'), 'case "$1" in\ntests-here) case "$TESTS_HERE" in unreadable) echo "a made-up reason" >&2; exit 2 ;; *) printf %s "$TESTS_HERE" ;; esac ;;\nplace) [ "$PLACE" != unknown ] || exit 2; echo "$PLACE" ;;\n*) exit 2 ;;\nesac\n');
  exec(join(bin, 'node'), `printf '%s\\n' "$*" >> "$NODE_CALLS"\nexec '${process.execPath}' "$@"\n`);
  mkdirSync(join(dir, 'compiler'));
  exec(join(dir, 'compiler/statechart'), `[ -z "$COMPILER_FAILS" ] || exit 2
"$JAVA" -version || exit 2
while [ "$#" -gt 0 ]; do [ "$1" != --out ] || out="$2"; shift; done
mkdir -p "$out" && printf '# Model\\n\\n## Rules that hold\\nSafe\\n' > "$out/report.md"
`);
  const script = put(dir, 'report.sh', readFileSync(SCRIPT, 'utf8')
    .replace(/^HERE=.*$/m, () => `HERE='${join(REPO, 'scripts/handover/chief-kit')}'`)
    .replace(/^REPO=.*$/m, () => `REPO='${repo}'`)
    .replaceAll('"$HERE/../../cr/pr-check-offbox.sh"',() => `'${join(bin, 'offbox')}'`)
    .replace('bdaaae64c31c8a71f50d76f2168379d728ea6744007b70453e6f8865791b13d6', treeDigest(join(dir, 'compiler'))));
  put(dir, 'view.mjs', 'export const title = "fixture";\n');
  put(dir, 'Model.tla', '---- MODULE Model ----\n====\n');
  put(dir, 'Model.cfg', 'SPECIFICATION Spec\n');
  put(dir, 'empty/.env', '');
  const env = {
    ...s.env, PATH: `${bin}${delimiter}${process.env.PATH}`, STATECHART: join(dir, 'compiler/statechart'), HANDOVER_DIR: state, USER_SLUG: 'fixture',
    GH_READ_ENV_ROOT: join(dir, 'empty'), HIMMEL_SECRETS_KEYRING: 'off', EXPECTED_HEAD: head, NODE_CALLS: join(dir, 'node-calls'),
    PR_METADATA: JSON.stringify({ headRefOid: head, baseRefOid: base, files: (files ?? ['thing.sh']).map((path) => ({ path })) }),
  };
  for (const k of ['GH_TOKEN', 'GITHUB_TOKEN', 'CREDENTIALS_DIRECTORY', 'HIMMEL_QA_LEDGER']) delete env[k];
  const run = (target, extra = {}) => {
    const r = spawnSync('bash', [script, '7', target, join(dir, 'Model.tla'), join(dir, 'view.mjs')], { cwd: dir, env: { ...env, ...extra }, encoding: 'utf8' });
    const bucket = join(state, 'fixture/himmel/model-check');
    const made = existsSync(bucket) ? readdirSync(bucket).find((n) => n.startsWith(`pr-7-${head}-${target}.`)) : undefined;
    const out = made ? join(bucket, made) : null;
    const nodeCalls = existsSync(env.NODE_CALLS) ? readFileSync(env.NODE_CALLS, 'utf8') : '';
    return { ...r, out, nodeCalls, report: out && existsSync(join(out, 'report.md')) ? readFileSync(join(out, 'report.md'), 'utf8') : '' };
  };
  return { head, run, state };
}

test('every registry model id at the head is a target and a pull request outside its sources is refused', (t) => {
  const real = readFileSync(join(HERE, 'model-registry.json'), 'utf8');
  const models = loadRegistry().models;
  const sources = models.flatMap(sourcesOf);
  const inside = harness(t, [GOOD, Object.fromEntries(sources.map((path) => [path, '# changed\n']))], {}, { registry: real, files: sources });
  const outside = harness(t, [GOOD], {}, { registry: real, files: ['README.md'] });
  for (const { id } of models) {
    assert.equal(inside.run(id, { JAVA: '/nonexistent' }).status, 3, id);
    const refused = outside.run(id);
    assert.equal(refused.status, 2, id);
    assert.match(refused.stderr, /PR does not touch /, id);
  }
  const unknown = inside.run('no-such-model');
  assert.equal(unknown.status, 2);
  assert.match(unknown.stderr, new RegExp(`unknown target no-such-model.*${models.map((m) => m.id).join(' ')}`));
});

test('a model id report carries the replay verdict, bundle and head, and the replay never gets --pr', (t) => {
  const h = harness(t, [GOOD, { 'thing.sh': 'echo good # same\n' }]);
  const r = h.run('thing');
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.report, /## Real-code replay\n\nModel: thing\nVerdict: CLEAR-BOUNDED\nReason: /);
  assert.ok(r.report.includes(`Bundle: ${join(r.out, 'replay/bundle.json')}\nHead: ${h.head}\n`));
  assert.ok(existsSync(join(r.out, 'replay/bundle.json')));
  assert.equal(readFileSync(join(r.out, 'inputs/sources/thing.sh'), 'utf8'), 'echo good # same\n');
  assert.match(r.nodeCalls, /qa-model-replay\.mjs .*--model thing /);
  assert.doesNotMatch(r.nodeCalls, / --pr /);
});

test('a registry or source change past the 100 files that gh lists is still seen, and an unchanged registry is not flagged', (t) => {
  const flag = 'This PR changes scripts/qa/model-registry.json; the replay used the head copy, so check that change.';
  const others = Array.from({ length: 100 }, (_, i) => `docs/${i}.md`);
  const commits = [GOOD, { 'thing.sh': 'echo good # same\n' }];
  for (const files of [['thing.sh', ...others.slice(1)], others]) {
    const r = harness(t, commits, {}, { files }).run('thing');
    assert.equal(r.status, 0, r.stderr);
    assert.ok(r.report.includes(flag), r.report);
  }
  const quiet = harness(t, [GOOD], {}, { after: { 'thing.sh': 'echo good # later\n' } }).run('thing');
  assert.match(quiet.report, /## Real-code replay/);
  assert.ok(!quiet.report.includes(flag), quiet.report);
});

test('a confirmed replay fails the report', (t) => {
  const r = harness(t, [GOOD, { 'thing.sh': 'echo bad\n' }]).run('thing');
  assert.equal(r.status, 1, r.stderr);
  assert.match(r.report, /^The real-code replay confirms a product failure\.\n/);
  assert.match(r.report, /Verdict: CONFIRMED\n[^]*A confirmed product failure on the real code\./);
  assert.match(r.stdout, / exit=1\n/);
});

test('a model id starts nothing where the tests of this computer go to a test machine', (t) => {
  const h = harness(t, [GOOD, { 'thing.sh': 'echo bad\n' }]);
  for (const [PLACE, status, said] of [['google', 3, /not run; .*PREPUBLISH_OFFBOX is google.*Item 19/], ['boat-google', 3, /not run; .*PREPUBLISH_OFFBOX is boat-google.*Item 19/], ['boat-only', 3, /not run; .*PREPUBLISH_OFFBOX is boat-only.*Item 19/], ['unknown', 2, /cannot read where/]]) {
    const r = h.run('thing', { PLACE });
    assert.equal(r.status, status, r.stderr);
    assert.match(r.stderr, said);
    assert.equal(r.out, null);
    assert.equal(r.nodeCalls, '');
  }
  const asBefore = h.run('thing', { PLACE: 'boat' });
  assert.equal(asBefore.status, 1, asBefore.stderr);
  assert.match(asBefore.report, /Verdict: CONFIRMED\n/);
});

test('a model id starts nothing where no test may start on this computer, or where nobody can tell', (t) => {
  const h = harness(t, [GOOD, { 'thing.sh': 'echo bad\n' }]);
  for (const [TESTS_HERE, status, said] of [['off', 3, /no test may start on this computer \(PREPUBLISH_TESTS_HERE is off\).*GitHub runs the suites/], ['unreadable', 2, /a made-up reason\n.*cannot tell whether a test may start.*GitHub runs the suites/]]) {
    const r = h.run('thing', { TESTS_HERE });
    assert.equal(r.status, status, r.stderr);
    assert.match(r.stderr, said);
    assert.equal(r.out, null);
    assert.equal(r.nodeCalls, '');
  }
});

test('control: without that setting a model id is replayed as before', (t) => {
  const r = harness(t, [GOOD, { 'thing.sh': 'echo bad\n' }]).run('thing', { TESTS_HERE: '' });
  assert.equal(r.status, 1, r.stderr);
  assert.match(r.report, /Verdict: CONFIRMED\n/);
});

test('a confirmed replay survives a failed compiler, but not a head that moved', (t) => {
  const h = harness(t, [GOOD, { 'thing.sh': 'echo bad\n' }]);
  const stale = h.run('thing', { COMPILER_FAILS: '1', EXPECTED_HEAD: 'a'.repeat(40) });
  assert.equal(stale.status, 2, stale.stderr);
  assert.match(stale.stderr, /PR head changed; discard this stale report/);
  assert.equal(h.run('thing', { COMPILER_FAILS: '1' }).status, 1);
});

test('a model witness and an infrastructure fault are neither a product failure nor a pass', (t) => {
  for (const [options, verdict] of [[{ main: 'breaks', expect: 'witness' }, 'MODEL-ONLY'], [{ main: 'dies' }, 'INCONCLUSIVE']]) {
    const r = harness(t, [GOOD, { 'thing.sh': 'echo good # same\n' }], options).run('thing');
    assert.equal(r.status, 2, r.stderr);
    assert.ok(r.report.includes(`Verdict: ${verdict}\n`), r.report);
    assert.match(r.report, /This is not a product failure\. This is not a pass\./);
  }
});

test('the two old targets never call the replay, so the replay and the report cannot loop', (t) => {
  const registry = loadRegistry();
  for (const m of registry.models.filter((x) => x.report_target)) assert.ok(LEGACY.includes(m.report_target), m.id);
  assert.deepEqual(registry.models.filter((m) => LEGACY.includes(m.id)), []);
  const source = 'scripts/handover/queue-lock.sh';
  const json = JSON.stringify({ models: [{ id: 'thing', report_target: 'queue-lock' }, { id: 'x\n\n## Forged\n', report_target: 'queue-lock' }] });
  const h = harness(t, [{ ...GOOD, [source]: '# fixture\n' }], {}, { registry: json, files: [source] });
  const r = h.run('queue-lock');
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.nodeCalls, '');
  assert.match(r.report, /Not run for the target queue-lock\. This is not a pass\. Run the report with a model id: thing, x\?/);
  assert.doesNotMatch(r.report, /^## Forged/m);
});

test('the ledger has a private default path, one override variable and a --ledger that wins', (t) => {
  const row = JSON.parse(readFileSync(join(REPO, 'scripts/observability/ledgers.json'), 'utf8')).ledgers.find((x) => x.id === 'qa-ledger');
  assert.equal(row.override_env, 'HIMMEL_QA_LEDGER');
  const dir = scratch(t);
  const home = join(dir, 'home');
  const env = { ...process.env, HOME: home };
  delete env.HIMMEL_QA_LEDGER;
  const cli = (script, args, extra = {}) => spawnSync(process.execPath, [join(HERE, script), ...args], { env: { ...env, ...extra }, encoding: 'utf8' });
  put(dir, 'page.txt', 'page');
  put(dir, 'bundle.json', JSON.stringify(bundle({ artifacts: [{ path: 'page.txt', sha256: sha256('page') }] })));
  const record = ['run', '--bundle', join(dir, 'bundle.json'), '--by', 'checker-1'];
  const standard = join(home, row.default_path.replace('~/', ''));
  const added = cli('qa-ledger.mjs', record);
  assert.equal(added.status, 0, added.stderr);
  assert.equal(statSync(standard).mode & 0o777, 0o600);
  assert.equal(JSON.parse(cli('qa-scorecard.mjs', ['--json']).stdout).live.runs, 1);
  const other = join(dir, 'other.jsonl');
  assert.equal(cli('qa-ledger.mjs', record, { HIMMEL_QA_LEDGER: other }).status, 0);
  assert.ok(existsSync(other));
  const flag = join(dir, 'flag.jsonl');
  assert.equal(cli('qa-ledger.mjs', [...record, '--ledger', flag], { HIMMEL_QA_LEDGER: other }).status, 0);
  assert.equal(readFileSync(flag, 'utf8').trim().split('\n').length, 1);
  assert.equal(readFileSync(other, 'utf8').trim().split('\n').length, 1);
});
