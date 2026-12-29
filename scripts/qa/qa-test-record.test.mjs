import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

const REPO = join(dirname(fileURLToPath(import.meta.url)), '..', '..');
const TOOL = join(REPO, 'scripts/qa/qa-test-record.mjs');
const TAIL = '(slugs: scripts/qa/features.txt)';

for (const name of Object.keys(process.env)) if (name.startsWith('GIT_') || name.startsWith('PRE_COMMIT_')) delete process.env[name];

const BASE = {
  'scripts/qa/features.txt': 'ci\tCI\nguards\tguards\n',
  'scripts/qa/feature-map.tsv': 'scripts/ci/\tci\n',
  'scripts/qa/feature-legacy.tsv': '',
  'scripts/ci/non-test-files.txt': '',
  'scripts/ci/ci-trust-paths.txt': '^scripts/hooks/\n',
  'scripts/ci/test-a.sh': 'echo a\n',
};

function git(dir, ...args) {
  return execFileSync('git', ['-C', dir, '-c', 'user.name=t', '-c', 'user.email=t', '-c', 'commit.gpgsign=false', '-c', 'core.hooksPath=/dev/null', ...args], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] });
}

function write(dir, files) {
  for (const [path, text] of Object.entries(files)) {
    if (text === null) {
      rmSync(join(dir, path));
      continue;
    }
    mkdirSync(dirname(join(dir, path)), { recursive: true });
    writeFileSync(join(dir, path), text);
  }
}

function commit(dir, files) {
  write(dir, files);
  git(dir, 'add', '-A');
  git(dir, 'commit', '-q', '--allow-empty', '-m', 'c');
  return git(dir, 'rev-parse', 'HEAD').trim();
}

function repo(t, files = {}) {
  const dir = mkdtempSync(join(tmpdir(), 'test-record-test-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  git(dir, 'init', '-q', '-b', 'main');
  const all = { ...BASE, ...files };
  for (const [path, text] of Object.entries(all)) if (text === null) delete all[path];
  commit(dir, all);
  return dir;
}

function run(dir, ...args) {
  const r = spawnSync(process.execPath, [TOOL, ...args], { cwd: dir, encoding: 'utf8' });
  return { rc: r.status, out: r.stdout.split('\n').filter(Boolean), err: r.stderr };
}

function changed(t, base, change) {
  const dir = repo(t, base);
  const a = git(dir, 'rev-parse', 'HEAD').trim();
  const b = commit(dir, change);
  return { dir, ...run(dir, 'check', '--diff', `${a}..${b}`) };
}

const rows = out => new Map(out.slice(1).map(l => [l.split('\t')[0], l.split('\t').slice(1)]));
const refused = (path, folder) => `TEST-RECORD ${path}: no feature: add the line "# feature: <slug>" to the file${folder ? `, or the row "${folder}/<TAB><slug>" to scripts/qa/feature-map.tsv if the whole folder is one feature` : ''} ${TAIL}`;

test('lint names each fault and lists a stale row without failing', t => {
  const faults = [
    ['feature-map.tsv', 'x/\tnope\n', 'unknown-slug'],
    ['feature-map.tsv', 'scripts/\tci\n', 'catch-all'],
    ['feature-map.tsv', 'scripts/ci\tci\n', 'not-a-folder'],
    ['feature-map.tsv', 'scripts/ci/\n', 'malformed'],
    ['feature-map.tsv', 'scripts/ci/\tci\nscripts/ci/\tci\n', 'duplicate'],
    ['feature-map.tsv', 'scripts/ci/\tci\na/\tci\n', 'order'],
  ];
  const dir = repo(t, { 'a/x': '' });
  for (const [file, text, rule] of faults) {
    write(dir, { [`scripts/qa/${file}`]: text });
    const r = run(dir, 'lint');
    assert.equal(r.rc, 1, rule);
    assert.ok(r.out.some(l => l.startsWith(`TEST-RECORD scripts/qa/${file}: ${rule}: `)), `${rule}: ${r.out}`);
  }
  write(dir, { 'scripts/qa/feature-map.tsv': 'scripts/ci/\tci\n', 'scripts/ci/non-test-files.txt': 'scripts/ci/x\n' });
  assert.deepEqual(run(dir, 'lint').out, ['TEST-RECORD scripts/ci/non-test-files.txt: no-reason: scripts/ci/x']);
  write(dir, { 'scripts/ci/non-test-files.txt': '', 'scripts/qa/feature-map.tsv': 'gone/\tci\n' });
  assert.deepEqual(run(dir, 'lint'), { rc: 0, out: ['STALE scripts/qa/feature-map.tsv: gone/\tci'], err: '' });
});

test('a feature line beats the folder, the longest folder wins, a bad line leaves no feature', t => {
  const dir = repo(t, {
    'scripts/qa/feature-map.tsv': 'scripts/ci/\tci\nscripts/ci/deep/\tguards\n',
    'scripts/ci/deep/test-b.sh': 'x\n',
    'scripts/ci/test-own.sh': '# feature: guards\n',
    'scripts/ci/test-unknown.sh': '# feature: nope\n',
    'scripts/ci/test-two.sh': '# feature: ci\n# feature: ci\n',
    'scripts/ci/test-late.sh': `${'\n'.repeat(30)}# feature: guards\n`,
    'scripts/ci/test-words.sh': '# feature: guards and more\n',
    'scripts/ci/test-quoted.sh': 'echo "# feature: guards"\n',
    'scripts/ci/a b/test-ü.sh': 'x\n',
  });
  const got = rows(run(dir, 'build').out);
  const feature = path => got.get(path)?.[1];
  assert.equal(feature('scripts/ci/deep/test-b.sh'), 'guards');
  assert.equal(feature('scripts/ci/test-own.sh'), 'guards');
  assert.equal(feature('scripts/ci/test-unknown.sh'), '-');
  assert.equal(feature('scripts/ci/test-two.sh'), '-');
  assert.equal(feature('scripts/ci/test-late.sh'), 'ci');
  assert.equal(feature('scripts/ci/test-words.sh'), 'ci');
  assert.equal(feature('scripts/ci/test-quoted.sh'), 'ci');
  assert.equal(feature('scripts/ci/a b/test-ü.sh'), 'ci');
});

test('candidates: names, folders, the helper list and the proof path rule', t => {
  const dir = repo(t, {
    'tests/setup-x.test.ts': '',
    'scripts/a/test-lib.sh': '',
    'scripts/a/test-old.cjs': '',
    'scripts/a/test.js': '',
    'scripts/a/widget-test.mjs': '',
    'scripts/a/x.test.cjs': '',
    'scripts/a/fixtures/test-no.sh': '',
    'scripts/a/test-help.sh': '',
    'scripts/ci/non-test-files.txt': 'scripts/a/test-help.sh\thelper\n',
    'scripts/evidence/drivers/himmel/123.sh': '# mutate: scripts/ci/x.sh::y\n',
    'scripts/evidence/drivers/himmel/123.claims.sh': '',
  });
  const got = rows(run(dir, 'build').out);
  assert.deepEqual([...got.keys()], ['scripts/a/test-lib.sh', 'scripts/a/test-old.cjs', 'scripts/a/test.js', 'scripts/a/widget-test.mjs', 'scripts/a/x.test.cjs', 'scripts/ci/test-a.sh', 'scripts/evidence/drivers/himmel/123.sh', 'tests/setup-x.test.ts']);
  assert.equal(got.get('scripts/evidence/drivers/himmel/123.sh')[0], 'proof');
  assert.ok(run(dir, 'report').out.includes('HELPER\tscripts/a/test-help.sh\thelper'));
  const rule = readFileSync(join(REPO, 'scripts/testing/check-live-caller.sh'), 'utf8').match(/local driver_path='([^']+)'/)[1];
  assert.equal(rule.replaceAll('/', '\\/'), readFileSync(TOOL, 'utf8').match(/export const PROOF = \/(.+)\/;/)[1]);
});

test('tier and seconds come from their own files; build repeats and writes nothing', t => {
  const dir = repo(t, { 'scripts/ci/suite-tiers.tsv': 'scripts/ci/test-a.sh\tpr\tguard\n', 'scripts/ci/suite-durations.tsv': '# c\nscripts/ci/test-a.sh\t8\n' });
  const first = run(dir, 'build').out;
  assert.deepEqual(rows(first).get('scripts/ci/test-a.sh'), ['shell', 'ci', 'pr', '8']);
  assert.deepEqual(run(dir, 'build').out, first);
  for (const verb of ['lint', 'report']) run(dir, verb);
  run(dir, 'check', '--diff', 'HEAD..HEAD');
  assert.equal(git(dir, 'status', '--porcelain'), '');
  write(dir, { 'scripts/ci/suite-tiers.tsv': '', 'scripts/ci/suite-durations.tsv': '' });
  assert.deepEqual(rows(run(dir, 'build').out).get('scripts/ci/test-a.sh'), ['shell', 'ci', '-', '-']);
});

test('check refuses a new test with no feature and a stripped folder row', t => {
  const added = changed(t, {}, { 'scripts/newfolder/test-x.sh': 'x\n' });
  assert.equal(added.rc, 1);
  assert.deepEqual(added.out, [refused('scripts/newfolder/test-x.sh', 'scripts/newfolder')]);
  const top = changed(t, {}, { 'scripts/test-x.sh': 'x\n' });
  assert.deepEqual(top.out, [refused('scripts/test-x.sh', null)]);
  const stripped = changed(t, {}, { 'scripts/qa/feature-map.tsv': '' });
  assert.deepEqual(stripped.out, [refused('scripts/ci/test-a.sh', 'scripts/ci')]);
});

test('what the refusal names makes check pass', t => {
  for (const change of [
    { 'scripts/newfolder/test-x.sh': '# feature: ci\n' },
    { 'scripts/newfolder/test-x.sh': 'x\n', 'scripts/qa/feature-map.tsv': 'scripts/ci/\tci\nscripts/newfolder/\tci\n' },
    { 'scripts/test-x.sh': '# feature: ci\n' },
  ]) assert.deepEqual(changed(t, {}, change).out, ['TEST-RECORD OK']);
});

test('check reads commits, not the working tree', t => {
  const bad = changed(t, {}, { 'scripts/n/test-x.sh': 'x\n' });
  write(bad.dir, { 'scripts/n/test-x.sh': '# feature: ci\n' });
  assert.equal(run(bad.dir, 'check', '--diff', 'HEAD~1..HEAD').rc, 1);
  git(bad.dir, 'add', '-A');
  assert.equal(run(bad.dir, 'check', '--diff', 'HEAD~1..HEAD').rc, 1);
});

test('an old breach is not charged to the change', t => {
  const old = { 'scripts/n/test-old.sh': 'x\n' };
  assert.deepEqual(changed(t, old, { 'scripts/ci/test-b.sh': 'x\n' }).out, ['TEST-RECORD OK']);
  assert.deepEqual(changed(t, old, { 'scripts/n/test-old.sh': null, 'scripts/m/test-old.sh': 'x\n' }).out, ['TEST-RECORD OK']);
  const fault = { 'scripts/qa/feature-map.tsv': 'scripts/ci/\tci\nscripts/x\n' };
  assert.deepEqual(changed(t, fault, { 'scripts/qa/feature-map.tsv': 'a/\tci\nscripts/ci/\tci\nscripts/x\n', 'a/x': '' }).out, ['TEST-RECORD OK']);
  assert.deepEqual(changed(t, fault, { 'scripts/qa/feature-map.tsv': 'scripts/ci/\tci\n' }).out, ['TEST-RECORD OK']);
  assert.deepEqual(changed(t, fault, { 'scripts/qa/feature-map.tsv': 'scripts/ci/\tci\nscripts/x\nscripts/y\n' }).out, ['TEST-RECORD scripts/qa/feature-map.tsv: malformed: scripts/y']);
});

test('a base without the four files refuses nothing it already held', t => {
  const none = Object.fromEntries(['scripts/qa/features.txt', 'scripts/qa/feature-map.tsv', 'scripts/qa/feature-legacy.tsv', 'scripts/ci/non-test-files.txt'].map(f => [f, null]));
  const r = changed(t, { ...none, 'scripts/n/test-old.sh': 'x\n' }, {
    'scripts/qa/features.txt': 'ci\tCI\n',
    'scripts/qa/feature-map.tsv': 'scripts/ci/\tci\n',
    'scripts/qa/feature-legacy.tsv': 'scripts/n/test-old.sh\tci\n',
    'scripts/ci/non-test-files.txt': '',
  });
  assert.deepEqual(r.out, ['TEST-RECORD OK']);
});

test('the legacy file only loses rows', t => {
  const base = { 'scripts/test-a.sh': 'x\n', 'scripts/test-b.sh': 'x\n', 'scripts/qa/feature-legacy.tsv': 'scripts/test-a.sh\tci\nscripts/test-b.sh\tci\n' };
  assert.deepEqual(changed(t, base, { 'scripts/test-b.sh': null, 'scripts/qa/feature-legacy.tsv': 'scripts/test-a.sh\tci\n' }).out, ['TEST-RECORD OK']);
  const add = changed(t, base, { 'scripts/test-c.sh': 'x\n', 'scripts/qa/feature-legacy.tsv': 'scripts/test-a.sh\tci\nscripts/test-b.sh\tci\nscripts/test-c.sh\tci\n' });
  assert.deepEqual(add.out, ['TEST-RECORD scripts/qa/feature-legacy.tsv: row-added: scripts/test-c.sh\tci']);
});

test('a removed feature file is refused', t => {
  const r = changed(t, {}, { 'scripts/ci/non-test-files.txt': null });
  assert.deepEqual(r.out, ['TEST-RECORD scripts/ci/non-test-files.txt: missing: the file was removed']);
});

test('the change that creates the legacy file lists old files only', t => {
  const none = { 'scripts/qa/feature-legacy.tsv': null };
  const r = changed(t, none, { 'scripts/test-new.sh': 'x\n', 'scripts/qa/feature-legacy.tsv': 'scripts/test-new.sh\tci\n' });
  assert.deepEqual(r.out, ['TEST-RECORD scripts/qa/feature-legacy.tsv: row-added: scripts/test-new.sh\tci']);
});

test('the refusal of a JavaScript test offers its own comment leader', t => {
  const r = changed(t, {}, { 'scripts/test-x.mjs': '' });
  assert.ok(r.out[0].includes('add the line "// feature: <slug>"'), r.out[0]);
});

test('the push check judges the pushed commit; a second separator is wrong usage', t => {
  const dir = repo(t);
  git(dir, 'update-ref', 'refs/remotes/origin/main', 'HEAD');
  git(dir, 'checkout', '-q', '-b', 'other');
  const pushed = commit(dir, { 'scripts/m/test-x.sh': 'x\n' });
  git(dir, 'checkout', '-q', 'main');
  process.env.PRE_COMMIT_TO_REF = pushed;
  t.after(() => delete process.env.PRE_COMMIT_TO_REF);
  assert.equal(run(dir, 'check', '--branch').rc, 1);
  assert.equal(run(dir, 'check', '--diff', 'HEAD..HEAD..HEAD').rc, 2);
});

test('a proof script takes its line, else the folder of the file it breaks', t => {
  const d = 'scripts/evidence/drivers/himmel';
  const made = {
    [`${d}/1.sh`]: '# mutate: scripts/ci/a.sh::text\n',
    [`${d}/2.sh`]: '# mutate: scripts/ci/a.sh:12\n',
    [`${d}/3.sh`]: '# feature: guards\n# mutate: scripts/ci/a.sh::text\n',
    [`${d}/4.sh`]: '# mutate: /abs/a.sh\n',
    [`${d}/5.sh`]: 'true\n',
    [`${d}/6.sh`]: '# mutate: scripts/newfolder/a.sh::x\n',
  };
  const r = changed(t, {}, made);
  const line = (n, row) => `TEST-RECORD ${d}/${n}.sh: no feature: add the line "# feature: <slug>" to the script${row ? `, or the row "${row}/<TAB><slug>" to scripts/qa/feature-map.tsv` : ''} ${TAIL}`;
  assert.deepEqual(r.out, [line(4), line(5), line(6, 'scripts/newfolder')]);
  assert.equal(rows(run(r.dir, 'build').out).get(`${d}/3.sh`)[1], 'guards');
});

test('check --branch charges the branch only for what it added', t => {
  const dir = repo(t);
  git(dir, 'checkout', '-q', '-b', 'work');
  commit(dir, { 'scripts/ci/test-b.sh': 'x\n' });
  git(dir, 'checkout', '-q', 'main');
  commit(dir, { 'scripts/n/test-main.sh': 'x\n' });
  git(dir, 'update-ref', 'refs/remotes/origin/main', 'HEAD');
  git(dir, 'checkout', '-q', 'work');
  assert.deepEqual(run(dir, 'check', '--branch'), { rc: 0, out: ['TEST-RECORD OK'], err: '' });
  commit(dir, { 'scripts/m/test-x.sh': 'x\n' });
  assert.deepEqual(run(dir, 'check', '--branch').out, [refused('scripts/m/test-x.sh', 'scripts/m')]);
});

test('check --branch with no origin/main judges every file of the pushed commit', t => {
  const dir = repo(t);
  assert.deepEqual(run(dir, 'check', '--branch'), { rc: 0, out: ['TEST-RECORD OK'], err: '' });
  commit(dir, { 'scripts/m/test-x.sh': 'x\n' });
  assert.deepEqual(run(dir, 'check', '--branch').out, [refused('scripts/m/test-x.sh', 'scripts/m')]);
  assert.equal(run(dir, 'check', '--branch', '--main', 'refs/heads/gone').rc, 2);
});

test('a coloured git grep setting does not hide a feature line', t => {
  const dir = repo(t);
  git(dir, 'config', 'color.grep', 'always');
  git(dir, 'update-ref', 'refs/remotes/origin/main', 'HEAD');
  commit(dir, { 'scripts/m/test-x.sh': '# feature: ci\n' });
  assert.deepEqual(run(dir, 'check', '--branch'), { rc: 0, out: ['TEST-RECORD OK'], err: '' });
});

test('check --branch judges a whole branch that shares no commit with main', t => {
  const dir = repo(t);
  git(dir, 'update-ref', 'refs/remotes/origin/main', 'HEAD');
  git(dir, 'checkout', '-q', '--orphan', 'data');
  git(dir, 'rm', '-rqf', '.');
  commit(dir, { 'graph.json': '{}\n' });
  assert.deepEqual(run(dir, 'check', '--branch'), { rc: 0, out: ['TEST-RECORD OK'], err: '' });
});

test('wrong usage is 2', t => {
  const dir = repo(t);
  for (const args of [[], ['nope'], ['lint', 'x'], ['check'], ['check', '--diff', 'HEAD'], ['check', '--branch', 'x']]) assert.equal(run(dir, ...args).rc, 2, args.join(' '));
});

test('the push entry and the CI step call the check', () => {
  const hooks = readFileSync(join(REPO, '.pre-commit-config.yaml'), 'utf8');
  const entry = hooks.slice(hooks.indexOf('- id: test-record-check')).split('- id: ')[1];
  for (const line of ['entry: node scripts/qa/qa-test-record.mjs check --branch', 'pass_filenames: false', 'always_run: true', 'stages: [pre-push]']) assert.ok(entry.includes(line), line);
  const ci = readFileSync(join(REPO, '.github/workflows/ci.yml'), 'utf8');
  const step = ci.slice(ci.indexOf('- id: unchecked-mktemp-range__test-record')).split('- id: ')[1];
  assert.ok(step.includes('git rev-parse -q --verify HEAD^2'));
  assert.ok(step.includes('check --diff HEAD^1..HEAD'));
});
