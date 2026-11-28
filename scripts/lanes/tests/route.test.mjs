// scripts/lanes/tests/route.test.mjs
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, mkdirSync, readdirSync, readFileSync, unlinkSync, writeFileSync } from 'node:fs';
import { execFileSync, spawnSync } from 'node:child_process';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { makeTmpDir } from '../../lib/test-tmpdir.mjs';
import { decide, collect, loadTable, parseFrontmatter as frontmatter } from '../route.mjs';
import { classifyTicket, loadTrust } from '../cloud-route.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const REPO = join(HERE, '..', '..', '..');
const FIXTURE = JSON.parse(readFileSync(join(HERE, 'fixtures/route/table.json'), 'utf8'));
const REGISTRY = JSON.parse(readFileSync(join(HERE, '..', 'lanes.json'), 'utf8'));
const CLAUDE_ONLY = { env: {}, pathHas: () => false, installed: {} };
const WITH_AGY = { env: {}, pathHas: (c) => c === 'agy', installed: {} };
const sleepMs = (ms) => Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);

const lane = (o = {}) => ({ up: true, bank: 'open', egress: 'allow', ...o });
const snap = (o = {}) => ({
  trust: 'no', class: 'himmel-code', session_trust: 'no', openings: {},
  lanes: { haiku: lane(), sonnet: lane(), opus: lane(), fable: lane(), parent: lane(), api: lane() },
  ...o,
});
const est = (range, o = {}) => ({ range, g1: 'no', sigma: 0.45, mean_seq: 1.5, dod: { passed: true, failed: [] }, ...o });

test('unknown-kind refuses and names the kinds on the table', () => {
  const r = decide(FIXTURE, snap(), { kind: 'nope' });
  assert.equal(r.refusal, 'unknown-kind');
  assert.match(r.next, /build/);
  assert.equal(r.table_version, 'fixture-1');
});

test('kind-mismatch refuses a stated kind that differs from the computed one', () => {
  const r = decide(FIXTURE, snap(), { kind: 'build', stated_kind: 'design' });
  assert.equal(r.refusal, 'kind-mismatch');
});

test('plan-first refuses a build whose estimate is refused by its own pass mark', () => {
  const r = decide(FIXTURE, snap(), { kind: 'build', estimate: est(['XS', 'XL'], { dod: { passed: false, failed: ['range_width'] } }) });
  assert.equal(r.refusal, 'plan-first');
  assert.equal(r.rule, 'F-P1');
});

test('plan-first also refuses an unusable record and a sigma past the ceiling', () => {
  for (const bad of [{ sigma: -1 }, { mean_seq: NaN }, { dod: {} }, { dod: { passed: true, failed: 'x' } }, { sigma: 1.3 }]) {
    assert.equal(decide(FIXTURE, snap(), { kind: 'build', estimate: est(['XS', 'S'], bad) }).refusal, 'plan-first');
  }
});

test('no-authority refuses a step whose authority does not open', () => {
  const r = decide(FIXTURE, snap(), { kind: 'research', step: { rung: '+1', authority: 'evidence', pointer: '/nope' } });
  assert.equal(r.refusal, 'no-authority');
});

test('no-lane comes back only when every lane of the chain is down', () => {
  const down = snap({ lanes: { haiku: lane({ up: false }), sonnet: lane({ up: false }), opus: lane({ up: false }), fable: lane({ up: false }), parent: lane() } });
  assert.equal(decide(FIXTURE, down, { kind: 'build', files: [] }).refusal, 'no-lane');
});

test('row order is P1, W4, W3, W1, W2 and requirements add up', () => {
  const small = est(['XS', 'S']);
  const large = est(['M', 'L']);
  assert.equal(decide(FIXTURE, snap(), { kind: 'build', estimate: small }).rule, 'F-W1');
  assert.equal(decide(FIXTURE, snap(), { kind: 'build', estimate: est(['S', 'M']) }).rule, 'F-W2');
  assert.equal(decide(FIXTURE, snap(), { kind: 'build' }).rule, 'F-W2');
  assert.equal(decide(FIXTURE, snap(), { kind: 'build', estimate: large }).rule, 'F-W3');
  assert.equal(decide(FIXTURE, snap(), { kind: 'build', estimate: est(['XS', 'S'], { g1: 'yes' }) }).rule, 'F-W3');
  const w4 = decide(FIXTURE, snap({ trust: 'yes' }), { kind: 'build', estimate: small });
  assert.equal(w4.rule, 'F-W4');
  const both = decide(FIXTURE, snap({ trust: 'yes' }), { kind: 'build', estimate: large });
  assert.equal(both.rule, 'F-W4');
  assert.deepEqual(both.also, ['F-W3']);
  assert.equal(both.review, 'independent', 'a large build on a trust path keeps the large build review');
  assert.equal(both.effort, 'high');
  assert.equal(decide(FIXTURE, snap({ trust: 'yes' }), { kind: 'build', estimate: est(['XS', 'XL'], { dod: { passed: false, failed: ['range_width'] } }) }).refusal, 'plan-first');
});

test('a pending field returns the caller choice under today gates', () => {
  const onSonnet = decide(FIXTURE, snap(), { kind: 'pendkind', caller_model: 'claude-sonnet-5-5', caller_effort: 'high' });
  assert.deepEqual([onSonnet.alias, onSonnet.effort], ['sonnet', 'high']);
  const noCaller = decide(FIXTURE, snap(), { kind: 'pendkind' });
  assert.deepEqual([noCaller.alias, noCaller.effort], ['sonnet', 'medium'], 'no caller returns today');
  assert.deepEqual(noCaller.pending, { class: 'FIX-2', effort: 'FIX-2' });
});

test('Opus on a pending-class build row needs tier-line; with none it is refused', () => {
  const ask = { kind: 'build', caller_model: 'opus', estimate: est(['S', 'M']) };
  assert.equal(decide(FIXTURE, snap(), ask).refusal, 'no-authority');
  const ok = decide(FIXTURE, snap(), { ...ask, step: { authority: 'tier-line', pointer: 'design: a multi-step design' } });
  assert.equal(ok.alias, 'opus');
  assert.equal(ok.effort, 'high');
  const blank = decide(FIXTURE, snap(), { ...ask, step: { authority: 'tier-line', pointer: 'design:   ' } });
  assert.equal(blank.refusal, 'no-authority');
  const word = decide(FIXTURE, snap(), { ...ask, step: { authority: 'tier-line', pointer: 'because: i said so' } });
  assert.equal(word.refusal, 'no-authority');
});

test('a step from a pending-class row starts from the caller model at the route effort', () => {
  const opened = snap({ openings: { 'evidence:/p': { open: true } } });
  const r = decide(FIXTURE, opened, { kind: 'tlkind', caller_model: 'sonnet', step: { rung: '+1', authority: 'evidence', pointer: '/p' } });
  assert.deepEqual([r.alias, r.effort], ['sonnet', 'high'], 'sonnet medium steps to sonnet high');
  assert.equal(r.step.from, 'standard:medium');
  assert.equal(r.step.to, 'standard:high');
});

test('a spent lane moves to the back of its chain, and a lone spent lane is still returned', () => {
  const spentA = snap({ lanes: { ...snap().lanes, 'ext-a': lane({ models: { a1: { bank: 'spent' } } }), 'ext-b': lane({ models: { b1: { bank: 'open' } } }) } });
  assert.equal(decide(FIXTURE, spentA, { kind: 'twochain' }).lane, 'ext-b');
  const bothSpent = snap({ lanes: { ...snap().lanes, 'ext-a': lane({ models: { a1: { bank: 'spent' } } }), 'ext-b': lane({ up: false, models: { b1: { bank: 'open' } } }) } });
  const r = decide(FIXTURE, bothSpent, { kind: 'twochain' });
  assert.equal(r.lane, 'ext-a');
  assert.equal(r.bank, 'spent');
  assert.match(r.bank_note, /spent/);
});

test('hard-call needs an authority and a judge picks J2 only for a re-judge with a finding delta', () => {
  assert.equal(decide(FIXTURE, snap(), { kind: 'hard-call' }).refusal, 'no-authority');
  assert.equal(decide(FIXTURE, snap(), { kind: 'hard-call', step: { authority: 'tier-line', pointer: 'design: the one hard call' } }).alias, 'fable');
  assert.equal(decide(FIXTURE, snap(), { kind: 'judge', phase: 're-judge', delta_class: 'finding' }).rule, 'F-J2');
  for (const delta of ['trust', undefined, 'unknown', '']) {
    const r = decide(FIXTURE, snap(), { kind: 'judge', phase: 're-judge', delta_class: delta });
    assert.equal(r.rule, 'F-J1');
    assert.equal(r.alias, 'opus');
  }
  assert.equal(decide(FIXTURE, snap(), { kind: 'judge', phase: 'first', delta_class: 'finding' }).rule, 'F-J1');
});

test('the think chain falls to the outside lane only when the native bank is spent and the other bank is open', () => {
  const ext = (bank) => ({ 'ext-a': lane({ models: { a2: { bank } } }) });
  const nativeSpent = (extBank) => snap({ lanes: { ...snap().lanes, opus: lane({ bank: 'spent' }), ...ext(extBank) } });
  assert.equal(decide(FIXTURE, nativeSpent('open'), { kind: 'thinker', role: 't3' }).lane, 'ext-a');
  assert.equal(decide(FIXTURE, nativeSpent('unknown'), { kind: 'thinker', role: 't3' }).lane, 'opus', 'an unknown bank is never chosen automatically');
  assert.equal(decide(FIXTURE, snap({ lanes: { ...snap().lanes, ...ext('open') } }), { kind: 'thinker', role: 't3' }).lane, 'opus', 'an open native bank never moves the thread');
  assert.equal(decide(FIXTURE, nativeSpent('open'), { kind: 'thinker' }).lane, 'opus', 'a worker session stays native');
});

test('a leaf route is refused for a trust, vault or PHI session, and a Sonnet kind is the control', () => {
  for (const bad of [{ session_trust: 'yes' }, { trust: 'yes' }, { class: 'salus' }, { class: 'luna-personal' }, { class: 'luna-clippings' }]) {
    const r = decide(FIXTURE, snap(bad), { kind: 'extract' });
    assert.equal(r.refusal, 'kind-mismatch', JSON.stringify(bad));
    assert.match(r.next, /Sonnet|research/);
    assert.equal(decide(FIXTURE, snap(bad), { kind: 'research' }).rule, 'F-H3');
  }
  assert.equal(decide(FIXTURE, snap({ class: '' }), { kind: 'extract' }).alias, 'haiku', 'a repo of no known class does not rule Haiku out');
});

test('lane-less mode names no lane and still names the class model', () => {
  const r = decide(FIXTURE, { trust: 'no', class: '', session_trust: 'no', lanes: null, openings: {} }, { kind: 'research' });
  assert.equal(r.lane, null);
  assert.equal(r.alias, 'sonnet');
  assert.equal(r.model, 'claude-sonnet-5-5');
});

test('the api transport names the api lane, then refuses; it never reaches a native lane', () => {
  assert.equal(decide(FIXTURE, snap(), { kind: 'judge', phase: 'first', api: true }).lane, 'api');
  const down = snap({ lanes: { ...snap().lanes, api: lane({ up: false }) } });
  assert.equal(decide(FIXTURE, down, { kind: 'judge', phase: 'first', api: true }).refusal, 'no-lane');
  assert.equal(decide(FIXTURE, snap(), { kind: 'research', api: true }).refusal, 'kind-mismatch');
});

test('every answer names its rule id and table version; the id is stable per fact set', () => {
  const a = decide(FIXTURE, snap(), { kind: 'audit' });
  const b = decide(FIXTURE, snap(), { kind: 'audit' });
  assert.equal(a.rule, 'F-H5');
  assert.equal(a.table_version, 'fixture-1');
  assert.equal(a.route_id, b.route_id);
  assert.notEqual(a.route_id, decide(FIXTURE, snap(), { kind: 'research' }).route_id);
  assert.notEqual(decide(FIXTURE, snap(), { kind: 'judge', phase: 'first', head: 'aaa' }).route_id, decide(FIXTURE, snap(), { kind: 'judge', phase: 'first', head: 'bbb' }).route_id);
});

const STATUS = 'opus spent measured weekly used=99% free=1%\nsonnet funded measured weekly used=10% free=90%\n';
const deps = (o = {}) => ({ registry: REGISTRY, ctx: CLAUDE_ONLY, bankExec: () => STATUS, ...o });

test('collect keeps a spent lane with a bank note', () => {
  const s = collect({ kind: 'thinker' }, { deps: deps() });
  assert.equal(s.lanes.opus.up, true);
  assert.equal(s.lanes.opus.bank, 'spent');
  assert.equal(s.lanes.sonnet.bank, 'open');
  assert.equal(s.lanes.haiku.bank, 'unknown');
  const r = decide(FIXTURE, s, { kind: 'thinker' });
  assert.equal(r.lane, 'opus');
  assert.match(r.bank_note, /spent/);
});

test('collect: no-lane comes back only when every lane is down', () => {
  const none = collect({ kind: 'thinker' }, { deps: deps({ registry: { lanes: [] } }) });
  assert.equal(decide(FIXTURE, none, { kind: 'thinker' }).refusal, 'no-lane');
  const some = collect({ kind: 'thinker' }, { deps: deps() });
  assert.equal(decide(FIXTURE, some, { kind: 'thinker' }).refusal, undefined);
});

test('a dormant lane is never up for an automatic choice', () => {
  const s = collect({ kind: 'thinker' }, { deps: deps({ ctx: { env: { OPENROUTER_API_KEY: 'x' }, pathHas: () => false, installed: {} } }) });
  assert.equal(s.lanes['openrouter-claude'].up, false);
});

test('the router trust answer equals classifyTicket for the same planned files', () => {
  const trust = loadTrust();
  const tracked = execFileSync('git', ['-C', REPO, 'ls-files'], { encoding: 'utf8' }).split('\n').filter(Boolean).filter((f) => !f.startsWith('scripts/hooks/'));
  const hit = tracked.filter((f) => trust.some((re) => re.test(f))).slice(0, 8);
  const miss = tracked.filter((f) => !trust.some((re) => re.test(f)) && f.startsWith('scripts/lanes/')).slice(0, 8);
  assert.ok(hit.length > 0 && miss.length > 0);
  for (const files of [...hit.map((f) => [f]), ...miss.map((f) => [f]), [hit[0], miss[0]]]) {
    const cls = classifyTicket({ key: 'X-1', title: 't', description: '', status: 'To Do', files }, { trust });
    const expected = /^touches trust path/.test(cls.reason) ? 'yes' : 'no';
    assert.equal(collect({ kind: 'build', files }, { lanes: false, deps: deps() }).trust, expected, files.join(','));
  }
});

test('a repo of no known class keeps native Claude and leaves the Antigravity lane out', () => {
  const withProvider = { lanes: REGISTRY.lanes.map((l) => (l.id === 'antigravity-t3' ? { ...l, provider: 'google-antigravity' } : l)) };
  const known = collect({ kind: 'thinker', class: 'himmel-code' }, { deps: deps({ registry: withProvider, ctx: WITH_AGY }) });
  assert.equal(known.lanes['antigravity-t3'].egress, 'allow');
  const unknown = collect({ kind: 'thinker', class: '' }, { deps: deps({ registry: withProvider, ctx: WITH_AGY }) });
  assert.equal(unknown.lanes['antigravity-t3'].egress, 'deny');
  assert.equal(unknown.lanes.sonnet.egress, 'allow');
  assert.equal(unknown.lanes.sonnet.up, true);
  const noProvider = collect({ kind: 'thinker', class: 'himmel-code' }, { deps: deps({ ctx: WITH_AGY }) });
  assert.equal(noProvider.lanes['antigravity-t3'].egress, 'deny', 'a lane with no known provider counts as deny');
});

test('every Antigravity model bank reads unknown until a probe reads it', () => {
  const s = collect({ kind: 'thinker' }, { deps: deps({ ctx: WITH_AGY }) });
  for (const m of Object.values(s.lanes['antigravity-t3'].models)) assert.equal(m.bank, 'unknown');
});

test('the lane-less mode never calls the bank probe', () => {
  let calls = 0;
  const started = Date.now();
  const s = collect({ kind: 'build', files: [] }, { lanes: false, deps: deps({ bankExec: () => { calls += 1; sleepMs(12000); return STATUS; } }) });
  assert.ok(Date.now() - started < 3000);
  assert.equal(calls, 0);
  assert.equal(s.lanes, null);
  assert.equal(s.trust, 'no');
});

const ROUTE = join(HERE, '..', 'route.mjs');
const FIXTURE_PATH = join(HERE, 'fixtures/route/table.json');
const KIT = join(REPO, 'scripts', 'handover', 'chief-kit');
const QUIET = { WORKER_SESSION_JIRA_STATUS: '0' };
const cli = (args, env = {}) => spawnSync(process.execPath, [ROUTE, '--table', FIXTURE_PATH, ...args], { encoding: 'utf8', cwd: REPO, env: { ...process.env, ...env }, timeout: 30000 });
const out = (r) => JSON.parse(r.stdout);

function shimBin(dir, body) {
  const bin = join(dir, 'shim');
  mkdirSync(bin, { recursive: true });
  writeFileSync(join(bin, 'bun'), `#!/bin/sh\n${body}\n`, { mode: 0o755 });
  return bin;
}

function legDoc(dir, name, withReturn) {
  const doc = join(dir, name);
  writeFileSync(doc, '# leg\n\n## Results (newest at the bottom)\n');
  if (withReturn) {
    const r = spawnSync('bash', [join(KIT, 'append-results.sh'), doc, 'BLOCKED — returned: the work is above its tier'], { encoding: 'utf8', env: { ...process.env, ...QUIET } });
    assert.equal(r.status, 0, r.stderr);
  }
  return doc;
}

function verdictFile(dir, qid, answer, pr) {
  const scratch = join('/tmp', `claude-${process.getuid()}`);
  mkdirSync(scratch, { recursive: true });
  const evidence = join(scratch, `route-evidence-${process.pid}-${qid}.txt`);
  writeFileSync(evidence, 'class: other\nclass-reason: a fixture finding\nfinding: one\n');
  const root = join(dir, 'handovers');
  mkdirSync(root, { recursive: true });
  const env = { ...process.env, HANDOVER_DIR: root };
  delete env.HIMMEL_CONSOLE_LEG;
  const r = spawnSync('bash', [join(KIT, 'write-verdict.sh'), qid, answer, 'a'.repeat(40), '--pr', String(pr), '--evidence-file', evidence, '--model', 'opus', '--effort', 'high'], { encoding: 'utf8', cwd: REPO, env });
  unlinkSync(evidence);
  assert.equal(r.status, 0, r.stderr);
  const written = (r.stdout + r.stderr).match(/(\/\S+\.md)/)?.[1];
  assert.ok(written && existsSync(written), `no verdict path in: ${r.stdout}${r.stderr}`);
  return written;
}

test('each evidence kind opens for this ticket and leg and is refused for another', () => {
  const dir = makeTmpDir('route-evidence-');
  const ask = (pointer, o = {}) => ({ kind: 'research', ticket: 'PROJ-77', leg: 'N2', pr: 41, step: { rung: '+1', authority: 'evidence', pointer }, ...o });
  const opens = (pointer, o) => collect(ask(pointer, o), { lanes: false }).openings[`evidence:${pointer}`].open;

  const prev = legDoc(dir, 'PROJ-77-N1-first-2026-11-28.md', true);
  assert.equal(opens(prev), true, 'the previous leg document with a return note opens');
  assert.equal(opens(prev, { ticket: 'PROJ-78' }), false, 'another ticket does not');
  assert.equal(opens(prev, { leg: 'N1' }), false, 'this leg itself is not the previous one');
  assert.equal(opens(legDoc(dir, 'PROJ-77-N0-bare-2026-11-28.md', false)), false, 'no return note');

  const refusing = verdictFile(dir, 'q-41', 'NO-GO', 41);
  assert.equal(opens(refusing), true, 'a verdict refusing this ticket PR opens');
  assert.equal(opens(refusing, { pr: 42 }), false, 'the same verdict for another PR does not');
  assert.equal(opens(verdictFile(dir, 'q-43', 'NO-GO', 43)), false, 'a real verdict written for another PR does not');

  const check = join(dir, 'check.log');
  writeFileSync(check, 'ticket: PROJ-77\nleg: N2\nERR suite: 3 failed\n');
  assert.equal(opens(check), true, 'a failed check output of this leg opens');
  assert.equal(opens(check, { leg: 'N3' }), false, 'a check output of another leg does not');
  writeFileSync(check, 'ticket: PROJ-77\nleg: N2\nOK suite\n');
  assert.equal(opens(check), false, 'a check that passed opens nothing');
  assert.equal(opens('relative/path.md'), false);
  assert.equal(opens(join(dir, 'missing.md')), false);
});

test('collect carries an opening into the snapshot and decide takes the step on it', () => {
  const dir = makeTmpDir('route-step-');
  const prev = legDoc(dir, 'PROJ-77-N1-first-2026-11-28.md', true);
  const ask = { kind: 'tlkind', caller_model: 'sonnet', ticket: 'PROJ-77', leg: 'N2', step: { rung: '+1', authority: 'evidence', pointer: prev } };
  const r = decide(FIXTURE, collect(ask, { lanes: false }), ask);
  assert.deepEqual([r.alias, r.effort], ['sonnet', 'high']);
  const other = { ...ask, ticket: 'PROJ-99' };
  assert.equal(decide(FIXTURE, collect(other, { lanes: false }), other).refusal, 'no-authority');
});

test('a cited ruling is recorded and opens no tier step; an operator grant has no route yet', () => {
  const bucket = makeTmpDir('route-rulings-');
  mkdirSync(join(bucket, 'specs', 'decisions'), { recursive: true });
  writeFileSync(join(bucket, 'specs', 'decisions', 'verbatim-decision-1618-x.txt'), 'the ruling\n');
  const rec = spawnSync('bash', [join(KIT, 'rulings-in-force.sh'), 'record', '--bucket', bucket, '--id', '1618', '--status', 'in-force', '--date', '2026-11-28', '--line', 'answered the rules', '--path', 'specs/decisions/verbatim-decision-1618-x.txt'], { encoding: 'utf8' });
  assert.equal(rec.status, 0, rec.stderr);
  const ask = (id) => ({ kind: 'tlkind', caller_model: 'sonnet', ruling_bucket: bucket, step: { rung: '+1', authority: 'chief-ruling', pointer: id } });
  const known = ask('1618');
  const r = decide(FIXTURE, collect(known, { lanes: false }), known);
  assert.equal(r.refusal, 'no-authority');
  assert.deepEqual(r.recorded, { authority: 'chief-ruling', pointer: '1618', found: true });
  const unknown = ask('9999');
  assert.equal(decide(FIXTURE, collect(unknown, { lanes: false }), unknown).recorded.found, false);
  const op = decide(FIXTURE, snap(), { kind: 'tlkind', step: { rung: '+1', authority: 'operator', pointer: 'go-1' } });
  assert.equal(op.refusal, 'no-authority');
  assert.match(op.next, /no grant route yet \(task 4\.7\)/);
});

test('tier-line on a standing row is refused', () => {
  const r = decide(FIXTURE, snap(), { kind: 'research', step: { rung: '+1', authority: 'tier-line', pointer: 'design: a design' } });
  assert.equal(r.refusal, 'no-authority');
});

test('ask prints one JSON answer, exits 0, and exits 3 on a refusal', () => {
  const ok = cli(['ask', '--no-lanes', '--kind', 'research']);
  assert.equal(ok.status, 0, ok.stderr);
  assert.deepEqual([out(ok).rule, out(ok).lane], ['F-H3', null]);
  const refused = cli(['ask', '--no-lanes', '--kind', 'nope']);
  assert.equal(refused.status, 3);
  assert.equal(out(refused).refusal, 'unknown-kind');
  assert.equal(cli(['ask', '--no-lanes']).status, 2);
});

test('ask reads the estimate record, the written files and the step flags', () => {
  const dir = makeTmpDir('route-ask-');
  const record = join(dir, 'record.json');
  writeFileSync(record, JSON.stringify(est(['XS', 'S'])));
  const small = cli(['ask', '--no-lanes', '--kind', 'build', '--estimate', record, '--files', 'scripts/lanes/a.mjs,scripts/lanes/b.mjs']);
  assert.equal(out(small).rule, 'F-W1');
  const trust = cli(['ask', '--no-lanes', '--kind', 'build', '--estimate', record, '--files', 'scripts/hooks/guard-subagent-model.sh']);
  assert.equal(out(trust).rule, 'F-W4');
  const tier = cli(['ask', '--no-lanes', '--kind', 'build', '--caller-model', 'opus', '--authority', 'tier-line:design: a multi-step design']);
  assert.equal(out(tier).alias, 'opus');
  const bad = join(dir, 'bad.json');
  writeFileSync(bad, '{not json');
  assert.equal(cli(['ask', '--no-lanes', '--kind', 'build', '--estimate', bad]).status, 2);
});

test('route.mjs ask --no-lanes never calls the bank probe', () => {
  const dir = makeTmpDir('route-probe-');
  const marker = join(dir, 'called');
  const bin = shimBin(dir, `touch ${marker}\nsleep 12`);
  const started = Date.now();
  const r = cli(['ask', '--no-lanes', '--kind', 'research'], { PATH: `${bin}:${process.env.PATH}` });
  assert.equal(r.status, 0, r.stderr);
  assert.ok(Date.now() - started < 3000);
  assert.equal(existsSync(marker), false);
});

const FULL_STATUS = 'sonnet funded measured weekly used=1% free=99%\n';
const brief = (dir, lines) => {
  const p = join(dir, `brief-${lines.length}-${Math.random().toString(36).slice(2)}.md`);
  writeFileSync(p, ['# brief', ...lines, ''].join('\n'));
  return p;
};
const verify = (dir, p, flags) => cli(['verify', '--brief', p, ...flags], { PATH: `${shimBin(dir, `printf '${FULL_STATUS}'`)}:${process.env.PATH}` });

test('verify --brief refuses a mismatch on each of model, effort, lane and kind, naming the field', () => {
  const dir = makeTmpDir('route-verify-');
  const plain = brief(dir, ['> **Writes:** scripts/lanes/a.mjs']);
  const good = verify(dir, plain, ['--kind', 'build', '--model', 'sonnet', '--effort', 'high', '--lane', 'sonnet']);
  assert.equal(good.status, 0, good.stdout + good.stderr);
  assert.equal(out(good).ok, true);

  const field = (r) => out(r).differences.map((d) => d.field);
  const effort = verify(dir, plain, ['--kind', 'build', '--model', 'sonnet', '--effort', 'low', '--lane', 'sonnet']);
  assert.equal(effort.status, 1);
  assert.deepEqual(field(effort), ['effort']);
  const laneDiff = verify(dir, plain, ['--kind', 'build', '--model', 'sonnet', '--effort', 'high', '--lane', 'opus']);
  assert.deepEqual(field(laneDiff), ['lane']);
  const audit = brief(dir, ['> **Writes:** docs/x.md']);
  const modelDiff = verify(dir, audit, ['--kind', 'audit', '--model', 'sonnet', '--effort', 'high', '--lane', 'parent']);
  assert.deepEqual(field(modelDiff), ['model']);
  const named = brief(dir, ['Route: F-H3 research sonnet claude-sonnet-5-5 medium abc123', '> **Writes:** scripts/lanes/a.mjs']);
  const kindDiff = verify(dir, named, ['--kind', 'build', '--model', 'sonnet', '--effort', 'high', '--lane', 'sonnet']);
  assert.equal(kindDiff.status, 1);
  assert.deepEqual(field(kindDiff), ['kind']);
  assert.equal(out(kindDiff).route.rule, 'F-W2', 'the kind given routes, never the brief Route line');
});

test('verify --brief reads the written files, the estimate record, the Tier line and the step pointer', () => {
  const dir = makeTmpDir('route-brief-');
  const record = join(dir, 'record.json');
  writeFileSync(record, JSON.stringify(est(['XS', 'S'])));
  const small = brief(dir, [`> **Effort-record:** ${record}`, '> **Writes:** scripts/lanes/a.mjs']);
  assert.equal(verify(dir, small, ['--kind', 'build', '--model', 'sonnet', '--effort', 'medium', '--lane', 'sonnet']).status, 0);
  const trusted = brief(dir, [`> **Effort-record:** ${record}`, '> **Writes:** scripts/hooks/guard-subagent-model.sh']);
  const t = verify(dir, trusted, ['--kind', 'build', '--model', 'sonnet', '--effort', 'high', '--lane', 'sonnet']);
  assert.equal(out(t).route.rule, 'F-W4');
  const opus = brief(dir, ['> **Tier:** opus — design: a multi-step design', '> **Writes:** scripts/lanes/a.mjs']);
  assert.equal(verify(dir, opus, ['--kind', 'build', '--model', 'opus', '--effort', 'high', '--lane', 'opus']).status, 0);
  const noTier = brief(dir, ['> **Writes:** scripts/lanes/a.mjs']);
  const refused = verify(dir, noTier, ['--kind', 'build', '--model', 'opus', '--effort', 'high', '--lane', 'opus']);
  assert.equal(refused.status, 1);
  assert.equal(out(refused).differences[0].field, 'refusal');
  const prev = legDoc(dir, 'PROJ-77-N1-first-2026-11-28.md', true);
  const stepped = brief(dir, [`Route-step: +1 evidence:${prev}`, '> **Writes:** scripts/lanes/a.mjs']);
  const s = verify(dir, stepped, ['--kind', 'tlkind', '--ticket', 'PROJ-77', '--leg', 'N2', '--model', 'sonnet', '--effort', 'high', '--lane', 'sonnet']);
  assert.equal(s.status, 0, s.stdout + s.stderr);
});

test('ask with a judge facts and verify --helper on the matching ROUTE line return the same route_id', () => {
  const asked = cli(['ask', '--no-lanes', '--kind', 'judge', '--phase', 're-judge', '--delta-class', 'finding', '--head', 'abc123']);
  const checked = cli(['verify', '--helper', '--route-line', 'ROUTE: judge re-judge finding abc123', '--model', 'sonnet', '--effort', 'high']);
  assert.equal(checked.status, 0, checked.stdout + checked.stderr);
  assert.equal(out(asked).route_id, out(checked).route.route_id);
  assert.equal(out(checked).route.rule, 'F-J2');
});

test('verify --helper exits non-zero with the exact difference, and applies the session facts', () => {
  const ok = cli(['verify', '--helper', '--route-line', 'ROUTE: research', '--model', 'claude-sonnet-5-5', '--effort', 'medium', '--session', 's1', '--tool-use-id', 't1']);
  assert.equal(ok.status, 0, ok.stdout + ok.stderr);
  const wrong = cli(['verify', '--helper', '--route-line', 'ROUTE: audit', '--model', 'sonnet', '--effort', 'high']);
  assert.equal(wrong.status, 1);
  assert.deepEqual(out(wrong).differences.map((d) => d.field), ['model']);
  const leaf = cli(['verify', '--helper', '--route-line', 'ROUTE: extract', '--model', 'haiku', '--effort', 'medium', '--session-trust', 'yes']);
  assert.equal(leaf.status, 1);
  assert.equal(out(leaf).differences[0].field, 'refusal');
  const hard = cli(['verify', '--helper', '--route-line', 'ROUTE: hard-call tier-line:design: the one hard call', '--model', 'fable', '--effort', 'high']);
  assert.equal(hard.status, 0, hard.stdout + hard.stderr);
  const stepped = cli(['verify', '--helper', '--route-line', 'ROUTE: research +1 tier-line:design: x', '--model', 'sonnet', '--effort', 'high']);
  assert.equal(stepped.status, 1);
  const noLine = cli(['verify', '--helper', '--route-line', 'no route here', '--model', 'sonnet', '--effort', 'high']);
  assert.equal(noLine.status, 2);
});

test('record --bypass writes nothing and exits 0; explain prints a kind row', () => {
  const rec = cli(['record', '--bypass', '--kind', 'research', '--caller', 'x']);
  assert.equal(rec.status, 0);
  assert.equal(rec.stdout, '');
  const ex = cli(['explain', 'research']);
  assert.equal(ex.status, 0, ex.stderr);
  assert.equal(out(ex).rows[0].id, 'F-H3');
  assert.equal(cli(['explain', 'nope']).status, 1);
});

const REAL = loadTable();
const rsnap = (o = {}) => ({ trust: 'no', class: 'himmel-code', session_trust: 'no', lanes: null, openings: {}, ...o });
const route = (ask, o) => decide(REAL, rsnap(o), ask);

const STANDING = [
  ['critic-spec routes to Opus at high', { kind: 'critic-spec' }, ['H7', 'opus', 'high']],
  ['a judge with delta class finding routes to Sonnet at high', { kind: 'judge', phase: 're-judge', delta_class: 'finding' }, ['J2', 'sonnet', 'high']],
  ['the first judge verdict routes to Opus at high', { kind: 'judge', phase: 'first' }, ['J1', 'opus', 'high']],
  ['a re-judge of trust class routes to Opus at high', { kind: 'judge', phase: 're-judge', delta_class: 'trust' }, ['J1', 'opus', 'high']],
  ['research routes to Sonnet at medium', { kind: 'research' }, ['H3', 'sonnet', 'medium']],
  ['draft routes to Sonnet at medium', { kind: 'draft' }, ['H4', 'sonnet', 'medium']],
  ['audit routes to Opus at high', { kind: 'audit' }, ['H5', 'opus', 'high']],
  ['critic-plan routes to Sonnet at high', { kind: 'critic-plan' }, ['H8', 'sonnet', 'high']],
  ['edit-list routes to Haiku at medium', { kind: 'edit-list' }, ['H2', 'haiku', 'medium']],
  ['a spec routes to Opus at high', { kind: 'spec' }, ['W5', 'opus', 'high']],
  ['a design routes to Opus at high', { kind: 'design' }, ['W5', 'opus', 'high']],
  ['release-manager routes to Opus at high', { kind: 'release-manager' }, ['W8', 'opus', 'high']],
  ['consult routes to Sonnet at medium', { kind: 'consult' }, ['W10', 'sonnet', 'medium']],
  ['a whole chief session routes to Opus at medium', { kind: 'chief' }, ['C1', 'opus', 'medium']],
];
for (const [name, ask, [rule, alias, effort]] of STANDING) {
  test(`standing row: ${name}`, () => {
    const r = route(ask);
    assert.deepEqual([r.rule, r.alias, r.effort, r.pending], [rule, alias, effort, {}]);
  });
}

const LIVE = [
  ['H6: docs helper on Sonnet at high with one Opus review pass', { kind: 'docs' }, ['H6', 'sonnet', 'high', 'opus-pass']],
  ['W11: a docs leg on Sonnet at high with one Opus review pass', { kind: 'docs-leg' }, ['W11', 'sonnet', 'high', 'opus-pass']],
  ['W6: plan-writing on Sonnet at medium', { kind: 'plan-writing' }, ['W6', 'sonnet', 'medium', false]],
  ['W6: a ship-only resume on Sonnet at medium', { kind: 'ship-only-resume' }, ['W6', 'sonnet', 'medium', false]],
  ['W6: a proof run on Sonnet at medium', { kind: 'proof-run' }, ['W6', 'sonnet', 'medium', false]],
  ['W1: a small bounded build on Sonnet at medium', { kind: 'build', estimate: est(['XS', 'S']) }, ['W1', 'sonnet', 'medium', false]],
  ['W2: a mid-size build on Sonnet at high', { kind: 'build', estimate: est(['S', 'M']) }, ['W2', 'sonnet', 'high', false]],
  ['W2: a build with no estimate record on Sonnet at high', { kind: 'build' }, ['W2', 'sonnet', 'high', false]],
  ['W3: a large build on Sonnet at high plus independent review', { kind: 'build', estimate: est(['M', 'L']) }, ['W3', 'sonnet', 'high', 'independent']],
  ['W3: a guard build on Sonnet at high plus independent review', { kind: 'build', estimate: est(['XS', 'S'], { g1: 'yes' }) }, ['W3', 'sonnet', 'high', 'independent']],
];
for (const [name, ask, [rule, alias, effort, review]] of LIVE) {
  test(`live row ${name}`, () => {
    const r = route(ask);
    assert.deepEqual([r.rule, r.alias, r.effort, r.review], [rule, alias, effort, review]);
  });
}

test('W4: a build on a trust path takes Sonnet at high and keeps the review of a large one', () => {
  const r = route({ kind: 'build', estimate: est(['M', 'L']) }, { trust: 'yes' });
  assert.deepEqual([r.rule, r.also, r.alias, r.effort, r.review], ['W4', ['W3'], 'sonnet', 'high', 'independent']);
});

test('W4: the first trust refusal opens Opus at medium', () => {
  const openings = { 'evidence:/p': { open: true } };
  const r = route({ kind: 'build', step: { rung: '+1', authority: 'evidence', pointer: '/p' } }, { trust: 'yes', openings });
  assert.deepEqual([r.rule, r.alias, r.effort], ['W4', 'opus', 'medium']);
});

test('P1: a build whose estimate is refused by its own pass mark is plan first', () => {
  const refused = est(['XS', 'XL'], { dod: { passed: false, failed: ['range_width'] }, sigma: 1.2 });
  const r = route({ kind: 'build', estimate: refused });
  assert.deepEqual([r.refusal, r.rule], ['plan-first', 'P1']);
});

const PENDING = [
  ['H1 extract returns Haiku at medium until the leaf type lands', { kind: 'extract' }, ['H1', 'haiku', 'medium'], { class: 'ticket 7746', agent_type: 'ticket 7746' }],
  ['W1 waits on the eval for its class', { kind: 'build', estimate: est(['XS', 'S']) }, ['W1', 'sonnet', 'medium'], { class: 'ticket 11710 (Ask 1)' }],
  ['W2 waits on the eval for its class', { kind: 'build' }, ['W2', 'sonnet', 'high'], { class: 'ticket 11710 (Ask 1)' }],
  ['W3 waits on the eval for its class and on Ask 1 for its review', { kind: 'build', estimate: est(['M', 'L']) }, ['W3', 'sonnet', 'high'], { class: 'ticket 11710 (Ask 1)', review: 'Ask 1' }],
  ['W7 closure round returns Opus at high until the closure design rules', { kind: 'closure-round' }, ['W7', 'opus', 'high'], { class: 'ticket 11643', effort: 'ticket 11643' }],
  ['W9 relay returns Sonnet until the relay profile lands', { kind: 'relay' }, ['W9', 'sonnet', null], { class: 'ticket 11705', effort: 'ticket 11705' }],
  ['C2 chief coordination stays on Opus until the chief split', { kind: 'chief-coordination' }, ['C2', 'opus', 'medium'], { class: 'ticket 11258' }],
  ['C3 chief judgement stays on Opus until the chief split', { kind: 'chief-judgement' }, ['C3', 'opus', 'medium'], { class: 'ticket 11258' }],
  ['C3 chief operator stays on Opus until the chief split', { kind: 'chief-operator' }, ['C3', 'opus', 'medium'], { class: 'ticket 11258' }],
];
for (const [name, ask, [rule, alias, effort], pending] of PENDING) {
  test(`pending row: ${name}`, () => {
    const r = route(ask);
    assert.deepEqual([r.rule, r.alias, r.effort, r.pending], [rule, alias, effort, pending]);
  });
}

test('H9: the hard call is Fable at high on a Tier line, its authority waiting on the eval', () => {
  assert.equal(route({ kind: 'hard-call' }).refusal, 'no-authority');
  const r = route({ kind: 'hard-call', step: { authority: 'tier-line', pointer: 'design: the one hard call' } });
  assert.deepEqual([r.rule, r.alias, r.effort, r.pending], ['H9', 'fable', 'high', { authority: 'ticket 11710' }]);
  assert.equal(r.top_rung, 'top:xhigh');
});

test('every agent-type map entry names a kind that has a row, and routes with no mismatch', () => {
  for (const [type, kind] of Object.entries(REAL.agent_types)) {
    if (kind === null) { assert.ok(route({ kind: 'research', agent_type: type }).rule, type); continue; }
    assert.ok(REAL.rows.some((row) => row.kinds.includes(kind)), `${type} -> ${kind}`);
    const r = route({ kind, agent_type: type });
    assert.ok(r.rule, `${type}: ${JSON.stringify(r)}`);
  }
  assert.equal(route({ kind: 'audit', agent_type: 'edit-runner' }).refusal, 'kind-mismatch');
});

test('the agent-type map names every agent file the fleet has', () => {
  const names = [];
  for (const f of readdirSync(join(REPO, '.claude', 'agents')).filter((n) => n.endsWith('.md'))) names.push(frontmatter(join(REPO, '.claude', 'agents', f)).name);
  for (const plugin of readdirSync(join(REPO, 'marketplace', 'plugins'))) {
    const dir = join(REPO, 'marketplace', 'plugins', plugin, 'agents');
    if (!existsSync(dir)) continue;
    for (const f of readdirSync(dir).filter((n) => n.endsWith('.md'))) names.push(`${plugin}:${frontmatter(join(dir, f)).name}`);
  }
  assert.ok(names.length >= 9);
  for (const n of names) assert.ok(n in REAL.agent_types, `${n} is not in the agent-type map`);
});
