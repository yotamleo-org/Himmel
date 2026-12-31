// Promise: a Claude launch profile with no Antigravity or Codex decision, an unclassed role field or tool deny, a hand-edited generated entry or a stale matrix page fails profile-matrix --check, a hand cell never hides a restriction its harness cannot enforce, and a wiring, pin or parent bundle change demotes proof without turning CI red.
import { test, after } from 'node:test';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const REPO = path.resolve(HERE, '../../..');
const GEN = path.join(REPO, 'scripts/lanes/profile-matrix.mjs');
const FIXTURE = path.join(HERE, 'fixtures/profile-matrix');

const AGY = 'scripts/t3/antigravity-profiles.json';
const CDX = 'scripts/codex/codex-profiles.json';
const ROLES = 'scripts/lanes/plugin-profiles.json';
const MATRIX = 'scripts/lanes/profile-matrix.json';
const PROOF = 'scripts/lanes/profile-launch-proof.json';
const PAGE = 'docs/profiles-matrix.md';
const T3FILE = 'scripts/verify/t3code-on-vm.sh';

const BETA_STAGED_WITH_WORKSPACE = 7;
const ALPHA_STAGED_WITH_WORKSPACE = 5;
const LIMIT = 56;

const tmps = [];
after(() => { for (const d of tmps) fs.rmSync(d, { recursive: true, force: true }); });

const sortKeys = (v) => Array.isArray(v) ? v.map(sortKeys)
  : v && typeof v === 'object' ? Object.fromEntries(Object.keys(v).sort().map((k) => [k, sortKeys(v[k])])) : v;
const canon = (v) => JSON.stringify(sortKeys(v));
const sha = (s) => crypto.createHash('sha256').update(s).digest('hex');

function fx() {
  const d = fs.mkdtempSync(path.join(os.tmpdir(), 'pm-fixture-'));
  tmps.push(d);
  fs.cpSync(FIXTURE, d, { recursive: true });
  return d;
}
const jget = (root, rel) => JSON.parse(fs.readFileSync(path.join(root, rel), 'utf8'));
const jput = (root, rel, v) => { fs.mkdirSync(path.dirname(path.join(root, rel)), { recursive: true }); fs.writeFileSync(path.join(root, rel), JSON.stringify(v, null, 2) + '\n'); };
const jedit = (root, rel, fn) => { const v = jget(root, rel); fn(v); jput(root, rel, v); };
const text = (root, rel) => fs.readFileSync(path.join(root, rel), 'utf8');
const exists = (root, rel) => fs.existsSync(path.join(root, rel));
const run = (root, ...args) => {
  const r = spawnSync('node', [GEN, ...args, '--root', root], { encoding: 'utf8' });
  return { status: r.status, stdout: r.stdout ?? '', stderr: r.stderr ?? '' };
};
const ok = (r, what) => assert.equal(r.status, 0, `${what} exited ${r.status}\n${r.stderr}`);
const json = (root) => { const r = run(root, '--json'); ok(r, '--json'); return JSON.parse(r.stdout); };
const cellOf = (j, p, h) => { const c = j.cells.find((x) => x.profile === p && x.harness === h); assert.ok(c, `no cell ${p}/${h}`); return c; };
const emit = (root, { agy = true, codex = true } = {}) => jedit(root, MATRIX, (m) => { m.harnesses.antigravity.emit = agy; m.harnesses.codex.emit = codex; });
const addWs = (root, n, prefix = 'wx') => {
  for (let i = 0; i < n; i++) {
    const d = path.join(root, '.agents/skills', `${prefix}-${i}`);
    fs.mkdirSync(d, { recursive: true });
    fs.writeFileSync(path.join(d, 'SKILL.md'), `---\nname: ${prefix}-${i}\n---\n`);
  }
};
const passRow = (cell, harness, t3) => ({
  entryHash: cell.entryHash, wiringHash: harness.wiringHash, verdict: 'PASS', rows: { R1: 'PASS' },
  instance: cell.instance, thread: 'thr-1', t3, harness: harness.version, vm: 'vm-1', date: '2026-12-17T00:00:00Z',
});
const writeProof = (root, key, row) => jput(root, PROOF, { cells: { [key]: row } });

test('undecided profile fails', () => {
  const root = fx();
  jedit(root, ROLES, (p) => { p.profiles.delta = { purpose: 'new role', enable: [] }; });
  const r = run(root, '--check');
  assert.equal(r.status, 1);
  assert.match(r.stderr, /delta\/antigravity/);
  assert.match(r.stderr, /delta\/codex/);

  const gone = fx();
  jedit(gone, ROLES, (p) => { delete p.profiles.beta; });
  const g = run(gone, '--check');
  assert.equal(g.status, 1, 'a decision for a removed role fails');
  assert.match(g.stderr, /beta/);

  const orphan = fx();
  emit(orphan, { agy: true, codex: false });
  ok(run(orphan, '--write'), '--write');
  assert.ok(jget(orphan, AGY).profiles.beta?.generated === true, 'beta entry generated');
  jput(orphan, PROOF, { cells: { 'beta/antigravity': { entryHash: 'x', wiringHash: 'y', verdict: 'PASS', t3: 'a', harness: 'b' } } });
  jedit(orphan, ROLES, (p) => { delete p.profiles.beta; });
  jedit(orphan, MATRIX, (m) => { delete m.decisions.beta; });
  ok(run(orphan, '--write'), '--write after removal');
  assert.equal(jget(orphan, AGY).profiles.beta, undefined, 'the generated entry is dropped');
  const s = run(orphan, '--status');
  ok(s, '--status');
  assert.match(s.stdout, /beta\/antigravity[^\n]*orphan/i);
  assert.equal(jget(orphan, PROOF).cells['beta/antigravity'].verdict, 'PASS', 'the generator never edits the proof file');
});

test('cell without reason fails', () => {
  const a = fx();
  jedit(a, MATRIX, (m) => { m.decisions.alpha.antigravity = { state: 'not-applicable', reason: '' }; });
  const ra = run(a, '--check');
  assert.equal(ra.status, 1);
  assert.match(ra.stderr, /alpha\/antigravity/);

  const b = fx();
  jedit(b, MATRIX, (m) => { m.decisions.alpha.codex = { state: 'missing', reason: 'follow-up pending', ticket: 'soon' }; });
  const rb = run(b, '--check');
  assert.equal(rb.status, 1, 'a missing cell with a malformed ticket fails');
  assert.match(rb.stderr, /alpha\/codex/);
  assert.match(rb.stderr, /ticket/);

  const c = fx();
  jedit(c, MATRIX, (m) => { m.decisions.alpha.codex = { state: 'missing', reason: 'follow-up pending' }; });
  ok(run(c, '--write'), '--write without a ticket');
  ok(run(c, '--check'), '--check without a ticket');
});

test('hand-edited generated entry fails', () => {
  const root = fx();
  emit(root);
  ok(run(root, '--write'), '--write');
  ok(run(root, '--check'), '--check after --write');
  const agyBefore = jget(root, AGY);
  assert.deepEqual(Object.keys(agyBefore.profiles).filter((n) => agyBefore.profiles[n].generated === true).sort(), ['alpha', 'beta']);
  const workerBefore = canon(agyBefore.profiles.worker);
  jedit(root, AGY, (a) => { a.profiles.beta.purpose = 'edited by hand'; });
  const bad = run(root, '--check');
  assert.equal(bad.status, 1);
  assert.match(bad.stderr, /beta/);
  ok(run(root, '--write'), '--write repairs');
  ok(run(root, '--check'), '--check after repair');
  assert.equal(canon(jget(root, AGY).profiles.worker), workerBefore, 'the hand worker entry is unchanged');
  const hand = fx();
  emit(hand);
  jedit(hand, AGY, (a) => { a.profiles.worker.generated = true; });
  const h = run(hand, '--check');
  assert.equal(h.status, 1, 'a hand entry that claims generated fails');
});

test('deterministic write', () => {
  const root = fx();
  emit(root);
  ok(run(root, '--write'), 'first --write');
  const outs = [PAGE, AGY, CDX];
  const first = outs.map((f) => sha(text(root, f)));
  ok(run(root, '--write'), 'second --write');
  assert.deepEqual(outs.map((f) => sha(text(root, f))), first);
  assert.doesNotMatch(text(root, PAGE), /\b20\d\d-\d\d-\d\d/, 'the page carries no date');
});

test('unenforceable restriction is not-applicable', () => {
  const root = fx();
  const j = json(root);
  const g = cellOf(j, 'gamma', 'antigravity');
  assert.equal(g.decision, 'not-applicable');
  assert.match(g.reason, /disallowedTools/);
  assert.equal(g.instance, null);

  emit(root, { agy: false, codex: true });
  ok(run(root, '--write'), '--write');
  assert.equal(jget(root, CDX).profiles.gamma.sandbox, 'read-only');
  assert.equal(jget(root, CDX).profiles.beta.sandbox, undefined);

  jedit(root, MATRIX, (m) => { delete m.harnesses.codex.restrictionMap.disallowedTools; });
  const c = cellOf(json(root), 'gamma', 'codex');
  assert.equal(c.decision, 'not-applicable');
  assert.match(c.reason, /disallowedTools/);
});

test('a read-only entry says it is unproven and has no shell network', () => {
  const root = fx();
  emit(root);
  ok(run(root, '--write'), '--write');
  const profiles = jget(root, CDX).profiles;
  assert.match(profiles.gamma.purpose, / \(read-only unproven; no shell network\)$/);
  assert.doesNotMatch(profiles.beta.purpose, /read-only unproven/);
  const row = (n) => text(root, PAGE).split('\n').find((l) => l.startsWith(`| \`${n}\` |`));
  assert.match(row('gamma'), /read-only: unproven until sweep row R4 passes; no network from the shell/);
  assert.doesNotMatch(row('beta'), /read-only: unproven/);
});

test('plugin without portability row fails', () => {
  const a = fx();
  ok(run(a, '--write'), '--write');
  jedit(a, ROLES, (p) => { p.profiles.alpha.enable.push('pz@fx'); });
  const ra = run(a, '--check');
  assert.equal(ra.status, 1);
  assert.match(ra.stderr, /pz@fx/);

  const b = fx();
  jedit(b, ROLES, (p) => { p.floor.push('fz@fx'); });
  const rb = run(b, '--check');
  assert.equal(rb.status, 1);
  assert.match(rb.stderr, /fz@fx/);

  const c = fx();
  jedit(c, MATRIX, (m) => { m.pluginPortability['pa@fx'].claudeOnly = ['agents']; });
  assert.ok(cellOf(json(c), 'alpha', 'antigravity').unsupported.includes('claude-only:pa@fx:agents'));
});

test('hand cell unsupported computed', () => {
  const root = fx();
  ok(run(root, '--write'), '--write');
  ok(run(root, '--check'), '--check');
  for (const h of ['antigravity', 'codex']) {
    const c = cellOf(json(root), 'delta-bundle', h);
    assert.deepEqual(c.unsupported, ['plugin:p2@fx', 'skill:p1-c'], `${h} unsupported`);
    assert.deepEqual(c.expected.skills, ['p1-a', 'p1-b'], `${h} expected skills`);
  }
  jedit(root, AGY, (a) => { a.profiles.bundle.excludeSkills = ['p1-b', 'p1-c']; });
  assert.equal(run(root, '--check').status, 1, 'the page is stale until --write');
  ok(run(root, '--write'), '--write');
  ok(run(root, '--check'), '--check after --write');
  const c = cellOf(json(root), 'delta-bundle', 'antigravity');
  assert.deepEqual(c.unsupported, ['plugin:p2@fx', 'skill:p1-b', 'skill:p1-c']);
  assert.deepEqual(c.expected.skills, ['p1-a']);

  const bad = fx();
  jedit(bad, MATRIX, (m) => { m.decisions.alpha.antigravity.unsupported = ['skill:x']; });
  const r = run(bad, '--check');
  assert.equal(r.status, 1, 'a decision carrying unsupported fails');
  assert.match(r.stderr, /unsupported/);
});

test('json schema', () => {
  const root = fx();
  const j = json(root);
  assert.deepEqual(Object.keys(j).sort(), ['cells', 'harnesses', 'orphans', 'schema', 't3']);
  assert.equal(j.schema, 1);
  assert.equal(j.t3, '9.9.9-fixture');
  assert.deepEqual(Object.keys(j.harnesses).sort(), ['antigravity', 'codex']);
  for (const h of Object.values(j.harnesses)) {
    assert.deepEqual(Object.keys(h).sort(), ['emit', 'sweepModel', 'version', 'wiringHash']);
    assert.match(h.wiringHash, /^[0-9a-f]{64}$/);
  }
  assert.equal(j.harnesses.antigravity.sweepModel, 'agy-model');
  assert.deepEqual(j.orphans, []);
  assert.equal(j.cells.length, 12, 'six roles by two harnesses');
  const keys = ['archetype', 'decision', 'entryHash', 'expected', 'harness', 'instance', 'profile', 'proof', 'reason', 'ticket', 'unsupported', 'why'];
  for (const c of j.cells) {
    assert.deepEqual(Object.keys(c).sort(), keys);
    assert.ok(['generate', 'hand', 'not-applicable', 'missing'].includes(c.decision));
    assert.ok(['present', 'unproven', 'none'].includes(c.proof));
    assert.ok([null, 'entry', 'wiring', 't3', 'harness', 'never'].includes(c.why));
    assert.ok([null, 'bare', 'chief', 'read-only', 'mcp-browser', 'role-worker', 'addon-ui'].includes(c.archetype));
    assert.deepEqual(Object.keys(c.expected).sort(), ['mcp', 'skills']);
    assert.ok(Array.isArray(c.unsupported));
    if (c.entryHash !== null) assert.match(c.entryHash, /^[0-9a-f]{64}$/);
  }
  const gen = cellOf(j, 'beta', 'antigravity');
  assert.equal(gen.decision, 'generate');
  assert.equal(gen.proof, 'none', 'a generate cell under emit false has no proof');
  assert.match(gen.reason, /slice 2/);
  assert.match(cellOf(j, 'beta', 'codex').reason, /slice 3/);
  const hand = cellOf(j, 'delta-bundle', 'antigravity');
  assert.equal(hand.decision, 'hand');
  assert.equal(hand.proof, 'unproven');
  assert.equal(hand.why, 'never');
  assert.equal(hand.instance, 'antigravity_bundle');
  assert.equal(cellOf(j, 'delta-bundle', 'codex').instance, 'codex_bundle');
  assert.equal(cellOf(j, 'signer', 'codex').proof, 'none');

  emit(root);
  ok(run(root, '--write'), '--write');
  const e = json(root);
  assert.equal(cellOf(e, 'beta', 'antigravity').proof, 'unproven');
  assert.equal(cellOf(e, 'beta', 'antigravity').instance, 'antigravity_beta');
  assert.equal(cellOf(e, 'gamma', 'codex').archetype, 'read-only');
  assert.equal(cellOf(e, 'alpha', 'antigravity').archetype, 'addon-ui');
  assert.equal(cellOf(e, 'beta', 'antigravity').archetype, 'role-worker');
});

test('denied role never generated', () => {
  const root = fx();
  const j = json(root);
  for (const p of ['signer', 'operator']) for (const h of ['antigravity', 'codex']) {
    const c = cellOf(j, p, h);
    assert.equal(c.decision, 'not-applicable');
    assert.equal(c.reason, 'deniedRoles');
    assert.equal(c.instance, null);
  }
  jedit(root, MATRIX, (m) => { m.decisions.signer = { antigravity: { state: 'generate', resolve: 'role' }, codex: { state: 'generate', resolve: 'role' } }; });
  const r = run(root, '--check');
  assert.equal(r.status, 1);
  assert.match(r.stderr, /signer/);

  const nul = fx();
  jedit(nul, ROLES, (p) => { p.profiles.ghost = null; });
  assert.equal(run(nul, '--check').status, 2, 'a null role entry outside deniedRoles is a malformed source');
});

test('no grant in generated entries', () => {
  const root = fx();
  emit(root);
  ok(run(root, '--write'), '--write');
  const forbidden = ['environment', 'ARMAUTOMERGE', 'HIMMEL_CONSOLE', 'dangerously', '--yolo', 'danger-full-access', 'approval_policy=never']; // gitleaks:allow
  for (const [reg, names] of [[AGY, ['alpha', 'beta']], [CDX, ['alpha', 'beta', 'gamma']]]) {
    const profiles = jget(root, reg).profiles;
    for (const n of names) {
      assert.equal(profiles[n].generated, true, `${reg} ${n} generated`);
      const body = JSON.stringify(profiles[n]);
      for (const f of forbidden) assert.ok(!body.includes(f), `${reg} ${n} must not hold ${f}`);
    }
  }
});

test('grant scan ignores the role purpose prose', () => {
  const root = fx();
  emit(root);
  jedit(root, ROLES, (p) => { p.profiles.alpha.purpose = 'Review environment changes'; });
  const r = run(root, '--write');
  assert.equal(r.status, 0, r.stderr);
});

test('hash change demotes to unproven', () => {
  const root = fx();
  ok(run(root, '--write'), '--write');
  const j0 = json(root);
  const cell = cellOf(j0, 'delta-bundle', 'antigravity');
  writeProof(root, 'delta-bundle/antigravity', passRow(cell, j0.harnesses.antigravity, j0.t3));
  const j1 = json(root);
  const c1 = cellOf(j1, 'delta-bundle', 'antigravity');
  assert.equal(c1.proof, 'present');
  assert.equal(c1.why, null);
  const s = run(root, '--status');
  ok(s, '--status');
  assert.match(s.stdout, /delta-bundle[^\n]*antigravity[^\n]*present/);

  jedit(root, AGY, (a) => { a.profiles.bundle.purpose = 'only the purpose changed'; });
  assert.equal(cellOf(json(root), 'delta-bundle', 'antigravity').proof, 'present', 'a purpose edit keeps the proof');

  jedit(root, AGY, (a) => { a.profiles.bundle.excludeSkills = ['p1-c', 'p1-b']; });
  const c2 = cellOf(json(root), 'delta-bundle', 'antigravity');
  assert.equal(c2.proof, 'unproven');
  assert.equal(c2.why, 'entry');
  assert.match(run(root, '--status').stdout, /delta-bundle[^\n]*antigravity[^\n]*unproven[^\n]*entry/);
});

test('wiring drift demotes without page drift', () => {
  const root = fx();
  ok(run(root, '--write'), '--write');
  ok(run(root, '--check'), '--check');
  const j0 = json(root);
  jput(root, PROOF, {
    cells: {
      'delta-bundle/antigravity': passRow(cellOf(j0, 'delta-bundle', 'antigravity'), j0.harnesses.antigravity, j0.t3),
      'delta-bundle/codex': passRow(cellOf(j0, 'delta-bundle', 'codex'), j0.harnesses.codex, j0.t3),
    },
  });
  const both = json(root);
  assert.equal(cellOf(both, 'delta-bundle', 'antigravity').proof, 'present');
  assert.equal(cellOf(both, 'delta-bundle', 'codex').proof, 'present');

  fs.appendFileSync(path.join(root, 'wiring/agy-adapter.sh'), 'echo changed\n');
  const w = json(root);
  assert.equal(cellOf(w, 'delta-bundle', 'antigravity').why, 'wiring');
  assert.equal(cellOf(w, 'delta-bundle', 'codex').proof, 'present');
  ok(run(root, '--check'), '--check stays green on a wiring change');
  fs.writeFileSync(path.join(root, 'wiring/agy-adapter.sh'), fs.readFileSync(path.join(FIXTURE, 'wiring/agy-adapter.sh')));

  fs.writeFileSync(path.join(root, T3FILE), '#!/usr/bin/env bash\nTC_VERSION="9.9.10-fixture"\n');
  const t = json(root);
  assert.equal(cellOf(t, 'delta-bundle', 'antigravity').why, 't3');
  assert.equal(cellOf(t, 'delta-bundle', 'codex').why, 't3');
  ok(run(root, '--check'), '--check stays green on a T3 pin change');
  fs.writeFileSync(path.join(root, T3FILE), fs.readFileSync(path.join(FIXTURE, T3FILE)));

  jedit(root, MATRIX, (m) => { m.harnesses.codex.version = '2.0.1'; });
  const h = json(root);
  assert.equal(cellOf(h, 'delta-bundle', 'codex').why, 'harness');
  assert.equal(cellOf(h, 'delta-bundle', 'antigravity').proof, 'present');
  ok(run(root, '--check'), '--check stays green on a harness pin change');
  assert.match(run(root, '--status').stdout, /delta-bundle[^\n]*codex[^\n]*unproven[^\n]*harness/);
});

test('one run writes page, entries and catalog', () => {
  const root = fx();
  emit(root);
  assert.ok(!exists(root, 'catalog-calls.log'));
  ok(run(root, '--write'), '--write');
  assert.ok(exists(root, PAGE), 'page written');
  assert.equal(jget(root, AGY).profiles.alpha.generated, true);
  assert.equal(jget(root, CDX).profiles.alpha.generated, true);
  assert.ok(exists(root, 'catalog-calls.log'), 'the catalog generator ran');

  const page = text(root, PAGE);
  const j = json(root);
  for (const name of ['alpha', 'beta']) {
    const expected = cellOf(j, name, 'codex').expected.skills;
    assert.ok(expected.length > 0);
    assert.deepEqual(jget(root, CDX).profiles[name].expectedSkills, expected);
  }
  const rows = new Map(page.split('\n').filter((l) => l.startsWith('| `')).map((l) => {
    const c = l.split(/(?<!\\)\|/).map((s) => s.trim());
    return [c[1].replace(/`/g, ''), { antigravity: c[2], codex: c[3] }];
  }));
  assert.equal(rows.size, 6, 'one page row per Claude profile');
  for (const c of j.cells) assert.ok(rows.get(c.profile)[c.harness].startsWith(`${c.decision}:`), `${c.profile}/${c.harness} state on the page`);
  assert.match(page, /--status/, 'the page points to the live proof view');
});

test('emit false writes no registry and no catalog', () => {
  const root = fx();
  const before = [text(root, AGY), text(root, CDX)];
  ok(run(root, '--write'), '--write');
  assert.deepEqual([text(root, AGY), text(root, CDX)], before);
  assert.ok(!exists(root, 'catalog-calls.log'));
  assert.match(text(root, PAGE), /generation lands in slice 2/);
});

test('unknown role field fails', () => {
  const root = fx();
  ok(run(root, '--write'), '--write');
  jedit(root, ROLES, (p) => { p.profiles.beta._comment_x = 'ignored'; });
  ok(run(root, '--check'), 'a _comment key passes');
  jedit(root, ROLES, (p) => { p.profiles.beta.fooGuard = true; });
  const r = run(root, '--check');
  assert.equal(r.status, 1);
  assert.match(r.stderr, /beta\.fooGuard/);
});

test('unknown tool-deny value fails', () => {
  const root = fx();
  ok(run(root, '--write'), '--write');
  ok(run(root, '--check'), 'signer WebFetch is classed');
  assert.equal(cellOf(json(root), 'signer', 'antigravity').reason, 'deniedRoles');
  jedit(root, ROLES, (p) => { p.profiles.beta.denyTools = ['FooTool']; });
  const a = run(root, '--check');
  assert.equal(a.status, 1);
  assert.match(a.stderr, /beta\.denyTools FooTool/);
  jedit(root, ROLES, (p) => { p.profiles.beta.denyTools = ['Artifact']; p.profiles.gamma.disallowedTools = ['Bash']; });
  const b = run(root, '--check');
  assert.equal(b.status, 1);
  assert.match(b.stderr, /gamma\.disallowedTools Bash/);
});

test('skill listing budget', () => {
  const role = fx();
  emit(role, { agy: true, codex: false });
  addWs(role, LIMIT - BETA_STAGED_WITH_WORKSPACE);
  ok(run(role, '--write'), '--write at the limit');
  ok(run(role, '--check'), '56 passes');
  fs.mkdirSync(path.join(role, '.agents/skills/wx-nodoc'));
  fs.writeFileSync(path.join(role, '.agents/skills/wx-nodoc/README.md'), 'not a skill\n');
  fs.mkdirSync(path.join(role, '.agents/skills/pb-two'));
  fs.writeFileSync(path.join(role, '.agents/skills/pb-two/SKILL.md'), '---\nname: pb-two\n---\n');
  ok(run(role, '--check'), 'a folder with no SKILL.md and a duplicate name do not change the count');
  fs.rmSync(path.join(role, '.agents/skills/pb-two'), { recursive: true });
  addWs(role, 1, 'wy');
  const over = run(role, '--check');
  assert.equal(over.status, 1, '57 fails');
  assert.match(over.stderr, /beta\/antigravity/);
  assert.match(over.stderr, /57/);
  assert.doesNotMatch(over.stderr, /alpha\/antigravity/);

  const addon = fx();
  emit(addon, { agy: true, codex: false });
  jedit(addon, MATRIX, (m) => { m.decisions.beta.antigravity = { state: 'not-applicable', reason: 'isolates the add-on entry' }; });
  addWs(addon, LIMIT - ALPHA_STAGED_WITH_WORKSPACE);
  ok(run(addon, '--write'), '--write at the limit');
  ok(run(addon, '--check'), 'add-on at 56 passes');
  addWs(addon, 1, 'wy');
  const over2 = run(addon, '--check');
  assert.equal(over2.status, 1, 'add-on at 57 fails');
  assert.match(over2.stderr, /alpha\/antigravity/);
  assert.match(over2.stderr, /57/);
  assert.equal(jget(addon, AGY).profiles.alpha.skillAllow, undefined, 'an add-on entry omits skillAllow');
  assert.equal(jget(addon, AGY).profiles.alpha.allowPluginSkills, undefined, 'an add-on entry omits allowPluginSkills');

  const noSkillsJson = fx();
  emit(noSkillsJson, { agy: true, codex: false });
  ok(run(noSkillsJson, '--write'), '--write');
  fs.rmSync(path.join(noSkillsJson, '.agents/skills.json'));
  assert.equal(run(noSkillsJson, '--check').status, 2, 'a missing .agents/skills.json is a malformed source while emit is true');

  const off = fx();
  ok(run(off, '--write'), '--write');
  fs.rmSync(path.join(off, '.agents'), { recursive: true });
  ok(run(off, '--check'), 'with emit false the .agents files are not read');
});

test('sweepModel must be a lane model', () => {
  const a = fx();
  jedit(a, MATRIX, (m) => { m.harnesses.antigravity.sweepModel = 'not-in-the-lane'; });
  const ra = run(a, '--check');
  assert.equal(ra.status, 1);
  assert.match(ra.stderr, /sweepModel/);
  const b = fx();
  jedit(b, MATRIX, (m) => { m.harnesses.codex.wiringFiles = ['wiring/missing.json']; });
  const rb = run(b, '--check');
  assert.equal(rb.status, 1);
  assert.match(rb.stderr, /wiring\/missing\.json/);
});

test('entry hash owned by the generator', () => {
  const root = fx();
  jedit(root, ROLES, (p) => {
    p.profiles['delta-two'] = { purpose: 'second bundle role', enable: ['p1@fx'] };
    p.profiles.bare = { purpose: 'built-in role', enable: [] };
  });
  jedit(root, MATRIX, (m) => {
    m.decisions['delta-two'] = { antigravity: { state: 'hand', via: 'bundle' }, codex: { state: 'hand', via: 'bundle' } };
    m.decisions.bare = { antigravity: { state: 'hand', via: 'antigravity' }, codex: { state: 'hand', via: 'codex' } };
  });
  ok(run(root, '--write'), '--write');
  const j = json(root);
  const a = cellOf(j, 'delta-bundle', 'antigravity');
  const b = cellOf(j, 'delta-two', 'antigravity');
  assert.match(a.entryHash, /^[0-9a-f]{64}$/);
  assert.equal(a.instance, b.instance, 'two cells share one hand instance');
  assert.notEqual(a.entryHash, b.entryHash, 'each bundle cell hashes its own role');
  const bare = cellOf(j, 'bare', 'antigravity');
  assert.equal(bare.instance, 'antigravity');
  assert.equal(bare.archetype, 'bare');
  const roles = jget(root, ROLES).profiles;
  const want = sha(canon({ entry: { builtin: 'antigravity' }, role: roles.bare, decision: { state: 'hand', via: 'antigravity' } }));
  assert.equal(bare.entryHash, want);
  assert.deepEqual(bare.expected, { skills: [], mcp: [] });
  const entry = jget(root, AGY).profiles.bundle;
  delete entry.purpose;
  const wantBundle = sha(canon({ entry, role: roles['delta-bundle'], decision: { state: 'hand', via: 'bundle' } }));
  assert.equal(a.entryHash, wantBundle);
});

test('hand cell enforces role restrictions', () => {
  const root = fx();
  ok(run(root, '--write'), '--write');
  jedit(root, ROLES, (p) => { p.profiles['delta-bundle'].disallowedTools = ['Write']; });
  const stale = run(root, '--check');
  assert.equal(stale.status, 1, 'an unenforceable restriction added to a hand role fails --check');
  assert.match(stale.stderr, /profiles-matrix\.md: is stale/);
  const j = json(root);
  const agy = cellOf(j, 'delta-bundle', 'antigravity');
  assert.equal(agy.decision, 'not-applicable');
  assert.equal(agy.reason, 'restriction disallowedTools has no enforcement on antigravity');
  assert.deepEqual([agy.instance, agy.entryHash, agy.proof], [null, null, 'none']);
  const cdx = cellOf(j, 'delta-bundle', 'codex');
  assert.equal(cdx.decision, 'not-applicable', 'a hand entry with no read-only sandbox does not enforce the write deny');
  assert.match(cdx.reason, /disallowedTools.*codex.*sandbox/);
  ok(run(root, '--write'), '--write');
  ok(run(root, '--check'), '--check after --write');
  assert.match(text(root, PAGE), /`delta-bundle` \| not-applicable: restriction disallowedTools[^|]*\| not-applicable: restriction disallowedTools/);

  jedit(root, CDX, (c) => { c.profiles.bundle.sandbox = 'workspace-write'; });
  assert.equal(cellOf(json(root), 'delta-bundle', 'codex').decision, 'not-applicable', 'only a read-only sandbox enforces it');
  jedit(root, CDX, (c) => { c.profiles.bundle.sandbox = 'read-only'; });
  const boxed = cellOf(json(root), 'delta-bundle', 'codex');
  assert.equal(boxed.decision, 'hand');
  assert.equal(boxed.archetype, 'read-only');

  const web = fx();
  jedit(web, ROLES, (p) => { p.profiles['delta-bundle'].denyTools = ['Artifact', 'WebFetch']; });
  for (const h of ['antigravity', 'codex']) assert.equal(cellOf(json(web), 'delta-bundle', h).reason, `restriction denyTools has no enforcement on ${h}`);

  const builtin = fx();
  jedit(builtin, MATRIX, (m) => { m.decisions.gamma = { antigravity: { state: 'hand', via: 'antigravity' }, codex: { state: 'hand', via: 'codex' } }; });
  for (const h of ['antigravity', 'codex']) assert.equal(cellOf(json(builtin), 'gamma', h).decision, 'not-applicable', `the built-in ${h} carries no write deny`);
});

test('hand cell with only harness-absent denies still launches', () => {
  const root = fx();
  jedit(root, ROLES, (p) => { p.profiles['delta-bundle'].denyTools = ['Artifact', 'ScheduleWakeup', 'NotebookEdit']; });
  ok(run(root, '--write'), '--write');
  ok(run(root, '--check'), '--check');
  for (const h of ['antigravity', 'codex']) {
    const c = cellOf(json(root), 'delta-bundle', h);
    assert.equal(c.decision, 'hand');
    assert.equal(c.instance, `${h}_bundle`);
  }
});

test('parent bundle change demotes the Codex proof', () => {
  const root = fx();
  jedit(root, AGY, (a) => { a.profiles.bundle.fromProfiles = ['delta-bundle', 'alpha']; });
  const j0 = json(root);
  writeProof(root, 'delta-bundle/codex', passRow(cellOf(j0, 'delta-bundle', 'codex'), j0.harnesses.codex, j0.t3));
  const codex = () => cellOf(json(root), 'delta-bundle', 'codex');
  assert.equal(codex().proof, 'present');
  const agyReg = jget(root, AGY);
  const roles = jget(root, ROLES);

  jedit(root, AGY, (a) => { a.profiles.bundle.purpose = 'only the parent purpose changed'; a.profiles.worker.skillAllow = ['bs-one']; });
  assert.equal(codex().proof, 'present', 'a parent purpose edit or another bundle keeps the proof');

  for (const [what, edit] of [
    ['excludePlugins', (b) => { b.excludePlugins = []; }],
    ['excludeSkills', (b) => { b.excludeSkills = ['p1-b', 'p1-c']; }],
    ['pinnedSkills', (b) => { b.pinnedSkills = [{ commit: 'c1', include: [] }]; }],
  ]) {
    jput(root, AGY, agyReg);
    jedit(root, AGY, (a) => edit(a.profiles.bundle));
    assert.equal(codex().why, 'entry', `a parent ${what} edit demotes the Codex proof`);
  }

  jput(root, AGY, agyReg);
  assert.equal(codex().proof, 'present', 'the restored parent matches the proof again');
  jedit(root, ROLES, (p) => { p.profiles.alpha.enable.push('pb@fx'); });
  assert.equal(codex().why, 'entry', 'a plugin added to another role the parent bundles demotes it');
  jput(root, ROLES, roles);
  assert.equal(codex().proof, 'present');
});

test('role list field that is not a list is a named problem', () => {
  for (const field of ['enable', 'drop', 'mcpServers']) {
    for (const value of [5, true, null, 'pa@fx', { a: 1 }, [5]]) {
      const root = fx();
      jedit(root, ROLES, (p) => { p.profiles.beta[field] = value; p.profiles['delta-bundle'][field] = value; });
      const r = run(root, '--check');
      const what = `${field} = ${JSON.stringify(value)}`;
      assert.equal(r.status, 1, `${what} exited ${r.status}\n${r.stderr}`);
      assert.deepEqual(r.stderr.trim().split('\n'), ['beta', 'delta-bundle'].map((n) => `profile-matrix: ${n}.${field}: must be a list of strings`), what);
    }
  }
});

test('live repo check', () => {
  const r = spawnSync('node', [GEN, '--check', '--root', REPO], { encoding: 'utf8' });
  assert.equal(r.status, 0, `profile-matrix --check on the repo exited ${r.status}\n${r.stderr}`);
});

test('only the Antigravity chief loads the message bus and no profile loses another server', () => {
  const agy = jget(REPO, AGY).profiles;
  const { profiles: roles, mcpCatalog } = jget(REPO, ROLES);
  const declared = (e) => [...(e.catalogMcpServers ?? []), ...(e.optionalMcpServers ?? []), ...Object.keys(e.mcpServers ?? {})];
  assert.deepEqual(Object.keys(agy).filter((n) => declared(agy[n]).includes('himmel-bus')), ['chief']);
  for (const [name, entry] of Object.entries(agy).filter(([, e]) => e.generated === true)) {
    const role = roles[entry.fromProfiles[0]].mcpServers ?? [];
    const lost = role.filter((s) => s !== 'himmel-bus' && s in mcpCatalog && !declared(entry).includes(s) && !JSON.stringify(mcpCatalog[s]).replaceAll('${HIMMEL_REPO}', '').includes('${'));
    assert.deepEqual(lost, [], `${name} lost a server`);
  }
});

test('live repo decides all 36 launch profiles', () => {
  const r = spawnSync('node', [GEN, '--json', '--root', REPO], { encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
  const j = JSON.parse(r.stdout);
  const roles = Object.keys(jget(REPO, ROLES).profiles);
  assert.equal(roles.length, 36);
  assert.equal(j.cells.length, 72);
  for (const harness of ['antigravity', 'codex']) {
    assert.equal(j.cells.find(c => c.profile === 'graphify' && c.harness === harness)?.decision, 'not-applicable');
  }
  const launchable = (h) => j.cells.filter((c) => c.harness === h && (c.decision === 'generate' || c.decision === 'hand')).length;
  assert.equal(launchable('antigravity'), 22);
  assert.equal(launchable('codex'), 23);
  assert.equal(j.cells.filter((c) => c.decision === 'generate' && c.proof !== 'none').length, 27, 'both harnesses emit, proven or not');
});

test('live repo marks a cell whose profile has no T3 entry', () => {
  const r = spawnSync('node', [GEN, '--json', '--root', REPO], { encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
  const cells = JSON.parse(r.stdout).cells;
  const cell = (instance) => cells.find((c) => c.instance === instance);
  assert.equal(cell('antigravity_lane-impl').t3Entry, false);
  assert.equal(Object.hasOwn(cell('antigravity_worker'), 't3Entry'), false);
});

test('live repo names the tracking ticket of every missing cell', () => {
  const r = spawnSync('node', [GEN, '--json', '--root', REPO], { encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
  const missing = JSON.parse(r.stdout).cells.filter((c) => c.decision === 'missing');
  assert.deepEqual(missing.filter((c) => !c.ticket && !/tracked by the .+ ticket$/.test(c.reason)).map((c) => `${c.profile}/${c.harness}`), []);
});
