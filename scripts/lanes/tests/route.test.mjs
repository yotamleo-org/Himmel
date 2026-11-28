// scripts/lanes/tests/route.test.mjs
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { decide, collect } from '../route.mjs';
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
