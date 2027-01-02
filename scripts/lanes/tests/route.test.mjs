// scripts/lanes/tests/route.test.mjs
import './lib/hermetic-config.mjs';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { chmodSync, cpSync, existsSync, mkdirSync, readdirSync, readFileSync, symlinkSync, utimesSync, writeFileSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { execFileSync, spawn, spawnSync } from 'node:child_process';
import { dirname, join, relative } from 'node:path';
import { fileURLToPath } from 'node:url';
import { makeTmpDir } from '../../lib/test-tmpdir.mjs';
import { BASH_BIN } from './lib/resolve-bash.mjs';
import { decide as decideWith, collect, readProviderHealth, activeCooldowns, resilienceGaps, laneOfInstance, loadTable, withSites, lintInputs, lintTable, TABLE_PATH, stripFrontmatter, parseRouteLine, aliasOfModel as aliasOf, parseFrontmatter as frontmatter, resolveModel } from '../route.mjs';
import { loadTrust } from '../../lib/trust-paths.mjs';
import { effectiveJudgeClass } from '../../lib/judge-calibration.mjs';

const bankHome = makeTmpDir('verify-banks-');
process.env.CLAUDE_USAGE_CACHE = join(bankHome, 'claude');
process.env.CODEX_USAGE_CACHE = join(bankHome, 'codex');
process.env.HIMMEL_PROVIDER_HEALTH = join(bankHome, 'health');

const HERE = dirname(fileURLToPath(import.meta.url));
const REPO = join(HERE, '..', '..', '..');
const FIXTURE = JSON.parse(readFileSync(join(HERE, 'fixtures/route/table.json'), 'utf8'));
const REGISTRY = JSON.parse(readFileSync(join(HERE, '..', 'lanes.json'), 'utf8'));
const FIXTURE_LANES = JSON.parse(readFileSync(join(HERE, 'fixtures/route/lanes.json'), 'utf8'));
const decide = (t, s, a, registry) => decideWith(t, s, a, registry ?? (String(t.version).startsWith('fixture') ? FIXTURE_LANES : REGISTRY));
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

test('a step preview does not open the evidence pointer', () => {
  const r = decide(FIXTURE, snap(), { kind: 'research', step: { rung: '+1', authority: 'evidence', pointer: '/nope' } });
  assert.equal(r.step.to, 'standard:high');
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
  const onSonnet = decide(FIXTURE, snap(), { kind: 'pendkind', caller_model: 'claude-sonnet-5-6', caller_effort: 'high' });
  assert.deepEqual([onSonnet.alias, onSonnet.effort], ['sonnet', 'high']);
  const noCaller = decide(FIXTURE, snap(), { kind: 'pendkind' });
  assert.deepEqual([noCaller.alias, noCaller.effort], ['sonnet', 'medium'], 'no caller returns today');
  assert.deepEqual(noCaller.pending, { class: 'FIX-2', effort: 'FIX-2' });
});

test('pending builds recommend the table class regardless of legacy Tier words', () => {
  const ask = { kind: 'build', caller_model: 'opus', estimate: est(['S', 'M']) };
  for (const pointer of [null, 'design: a multi-step design', 'design:   ', 'because: i said so']) {
    const r = decide(FIXTURE, snap(), { ...ask, step: pointer && { authority: 'tier-line', pointer } });
    assert.deepEqual([r.alias, r.effort], ['sonnet', 'high']);
  }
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

test('hard-call recommends Fable and a judge picks J2 only for a re-judge with a finding delta', () => {
  assert.equal(decide(FIXTURE, snap(), { kind: 'hard-call' }).refusal, undefined);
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
  assert.equal(decide(FIXTURE, nativeSpent('open'), { kind: 'thinker' }).lane, 'opus', 'a worker stays native');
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
  assert.equal(r.model, 'claude-sonnet-5-6');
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
const deps = (o = {}) => ({ registry: REGISTRY, ctx: CLAUDE_ONLY, bankExec: () => STATUS, providerHealth: {}, ...o });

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

for (const value of [undefined, '', '0', 'false', 'true', 'yes', ' 1 ', '1']) {
  test(`dormant lanes require an exact opt-in (value: ${JSON.stringify(value)})`, () => {
    const env = { OPENROUTER_API_KEY: 'x' };
    const dormant = REGISTRY.lanes.filter(l => l.dormant);
    assert.ok(dormant.some(l => l.id === 'openrouter-claude'));
    if (value !== undefined) for (const l of dormant) env[l.dormant.optInEnv] = value;
    const ctx = { env, pathHas: () => true, installed: { hermes: true } };
    const s = collect({ kind: 'thinker' }, { deps: deps({ ctx }) });
    for (const l of dormant) assert.equal(s.lanes[l.id].up, value === '1', l.id);
    assert.equal(s.lanes.opus.up, true);
  });
}

test('the router trust answer follows the trust path list for the planned files', () => {
  const trust = loadTrust();
  const tracked = execFileSync('git', ['-C', REPO, 'ls-files'], { encoding: 'utf8' }).split('\n').filter(Boolean).filter((f) => !f.startsWith('scripts/hooks/'));
  const hit = tracked.filter((f) => trust.some((re) => re.test(f))).slice(0, 8);
  const miss = tracked.filter((f) => !trust.some((re) => re.test(f)) && f.startsWith('scripts/lanes/')).slice(0, 8);
  assert.ok(hit.length > 0 && miss.length > 0);
  for (const files of [...hit.map((f) => [f]), ...miss.map((f) => [f]), [hit[0], miss[0]]]) {
    const expected = files.includes(hit[0]) || hit.includes(files[0]) ? 'yes' : 'no';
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
  const bare = { lanes: REGISTRY.lanes.map((l) => (l.id === 'antigravity-t3' ? { ...l, provider: undefined } : l)) };
  const noProvider = collect({ kind: 'thinker', class: 'himmel-code' }, { deps: deps({ registry: bare, ctx: WITH_AGY }) });
  assert.equal(noProvider.lanes['antigravity-t3'].egress, 'deny', 'a lane with no known provider counts as deny');
});

const ALL_SPENT = 'opus spent measured weekly used=99% free=1%\nsonnet spent measured weekly used=99% free=1%\n';
const ALL_OPEN = 'opus funded measured weekly used=10% free=90%\nsonnet funded measured weekly used=10% free=90%\n';
const gemini = (claude, verdict, calls = []) => (cmd, args) => {
  if (cmd === 'bun') return claude;
  calls.push(args.join(' '));
  return `bucket=weekly remaining_fraction=0.5 reset_time=2026-12-09T00:00:00Z state=ok\n${verdict}\n`;
};

test('Claude bank spent and a Gemini bank open moves a design thread to the Antigravity lane', () => {
  const calls = [];
  const s = collect({ kind: 'design', class: 'himmel-code' }, { deps: deps({ ctx: WITH_AGY, bankExec: gemini(ALL_SPENT, 'GEMINI-ADMIT', calls) }) });
  assert.ok(calls.some((c) => c.endsWith('scripts/lib/gemini-quota-probe.sh')), 'the bank reading comes from the Gemini quota probe');
  assert.equal(s.lanes['antigravity-t3'].models['gemini-4-neon'].bank, 'open');
  const r = decide(loadTable(), s, { kind: 'design', role: 't3' });
  assert.equal(r.lane, 'antigravity-t3');
  assert.equal(r.model, 'gemini-4-carbon', 'W5 deep at medium: carbon is the calibrated (deep, medium) model, neon ranks deep only at high or xhigh (decision 1328)');
  assert.equal(r.class, 'deep', 'the fallback keeps the class');
});

test('Claude bank spent and the Gemini bank unknown or empty keeps a design thread on Claude', () => {
  for (const verdict of ['GEMINI-UNKNOWN reason=agy-missing', 'GEMINI-EMPTY until=2026-12-09T00:00:00Z', '']) {
    const s = collect({ kind: 'design', class: 'himmel-code' }, { deps: deps({ ctx: WITH_AGY, bankExec: gemini(ALL_SPENT, verdict) }) });
    assert.equal(decide(loadTable(), s, { kind: 'design', role: 't3' }).lane, 'opus', verdict || 'no verdict');
  }
});

test('with the Claude bank open the Gemini probe is never run', () => {
  const calls = [];
  const s = collect({ kind: 'design', class: 'himmel-code' }, { deps: deps({ ctx: WITH_AGY, bankExec: gemini(ALL_OPEN, 'GEMINI-ADMIT', calls) }) });
  assert.deepEqual(calls, []);
  assert.equal(s.lanes['antigravity-t3'].models['gemini-4-neon'].bank, 'unknown');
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
const LEDGER = join(makeTmpDir('route-cli-ledger-'), 'route-ledger.jsonl');
function routeCli(args, env = {}, table = []) {
  const run = (extra, ledger) => spawnSync(process.execPath, [ROUTE, ...table, ...args, ...extra], {
    encoding: 'utf8', cwd: REPO, timeout: 30000,
    env: { ...process.env, HOME: bankHome, ...env, HIMMEL_ROUTE_LEDGER: ledger,
      HIMMEL_POLICY_FOLLOWS_HOME: '1', HIMMEL_LANE_POLICY_PATH: join(bankHome, 'lane-policy.json') },
  });
  const result = run([], env.HIMMEL_ROUTE_LEDGER ?? LEDGER);
  if (args[0] === 'verify' && result.status === 1 && out(result).no_reason) {
    const twin = run(['--reason=this review crosses two provider boundaries'], LEDGER + '.twins');
    assert.equal(twin.status, 0, twin.stderr + twin.stdout);
    assert.ok(out(twin).deviation, twin.stdout);
  }
  return result;
}
const cli = (args, env) => routeCli(args, env, ['--table', FIXTURE_PATH]);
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
    const r = spawnSync(BASH_BIN, [join(KIT, 'append-results.sh'), doc, 'BLOCKED — returned: the work is above its tier'], { encoding: 'utf8', env: { ...process.env, ...QUIET } });
    assert.equal(r.status, 0, r.stderr);
  }
  return doc;
}

function verdictFile(dir, qid, answer, pr) {
  const path = join(dir, `verdict-${qid}.md`);
  const lines = [`# VERDICT ${qid} - judge`, '', 'writer-session: fixture', 'written-at: 2026-11-28T00:00:00Z', '', '## Verdict', '', `**${answer}** for head \`${'a'.repeat(40)}\`.`, '', `pr: ${pr}`, 'model: opus', 'effort: high', '', 'class: other', 'finding: one', ''];
  writeFileSync(path, lines.join('\n'));
  return path;
}

test('a leg, verdict, check, relative or absent file is reason text regardless of ticket and leg', () => {
  const dir = makeTmpDir('route-evidence-');
  const prev = legDoc(dir, 'PROJ-77-N1-first-2026-11-28.md', true);
  const check = join(dir, 'check.log');
  writeFileSync(check, 'OK suite');
  for (const pointer of [prev, verdictFile(dir, 'q-41', 'NO-GO', 41), check, 'relative/path.md', join(dir, 'missing.md')]) {
    const r = cli(['verify', '--helper', '--route-line', 'ROUTE: research +1 evidence:' + pointer, '--ticket', 'PROJ-78', '--leg', 'N1', '--pr', '42', '--model', 'sonnet', '--effort', 'high']);
    assert.equal(out(r).deviation.reason, 'evidence:' + pointer);
  }
});

test('step previews are independent of ticket and leg', () => {
  const dir = makeTmpDir('route-step-');
  const prev = legDoc(dir, 'PROJ-77-N1-first-2026-11-28.md', true);
  const ask = { kind: 'tlkind', caller_model: 'sonnet', ticket: 'PROJ-77', leg: 'N2', step: { rung: '+1', authority: 'evidence', pointer: prev } };
  const r = decide(FIXTURE, collect(ask, { lanes: false }), ask);
  assert.deepEqual([r.alias, r.effort], ['sonnet', 'high']);
  const other = { ...ask, ticket: 'PROJ-99' };
  assert.equal(decide(FIXTURE, collect(other, { lanes: false }), other).refusal, undefined);
});

test('chief-ruling and operator are text, including an unknown ruling or a missing grant', () => {
  for (const pointer of ['chief-ruling:1618', 'chief-ruling:9999', 'operator:worker', 'tier-line:design: a design']) {
    const args = ['verify', '--helper', '--route-line', 'ROUTE: research +1 ' + pointer, '--model', 'sonnet', '--effort', 'high'];
    assert.equal(out(cli(args)).deviation.reason, pointer);
  }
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
  assert.equal(out(tier).alias, 'sonnet');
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
const verify = (dir, p, flags) => cli(['verify', '--brief', p, ...flags], { PATH: `${shimBin(dir, `printf '${FULL_STATUS}'`)}:${process.env.PATH}`, HIMMEL_PROVIDER_HEALTH: join(dir, 'no-provider-health.json') });

function grantFixture() {
  const dir = makeTmpDir('route-operator-');
  const grants = join(dir, 'route-grants.log');
  const ledger = join(dir, 'route-ledger.jsonl');
  const env = {
    ...process.env, HOME: dir, HIMMEL_TEST_FIXTURE: '1',
    HIMMEL_ROUTE_GRANTS: grants, HIMMEL_ROUTE_LEDGER: ledger,
    PATH: `${shimBin(dir, `printf '${FULL_STATUS}'`)}:${process.env.PATH}`,
  };
  const run = (args, overrides) => spawnSync(process.execPath, [ROUTE, ...args], { encoding: 'utf8', cwd: REPO, env: { ...env, ...overrides }, timeout: 30000 });
  const ask = (path, authority = 'operator:worker', overrides) => run([
    'ask', '--no-lanes', '--kind', 'design', '--ticket', 'PROJ-77', '--leg', 'N2',
    '--step', '+1', '--authority', authority, '--brief', path,
  ], overrides);
  return { dir, grants, ledger, run, ask };
}

const GRANT_ENVELOPE = ' v=1 ts=2026-12-01T22:40:29Z host=fixture.local source=bypass-service kind=step-grant';
const WORKER_GRANT = 'STEP-GRANT worker ticket=PROJ-77 leg=N2 rule=W5 rung=deep:high go=ABC234';

for (const [label, line] of [
  ['without an envelope', WORKER_GRANT],
  ['with a duplicate field', WORKER_GRANT + GRANT_ENVELOPE.replace('v=1', 'v=1 v=1')],
  ['with trailing text', WORKER_GRANT + GRANT_ENVELOPE + ' extra'],
]) {
  test(`operator grant ${label} has no effect on a preview`, () => {
    const { dir, grants, ask } = grantFixture();
    writeFileSync(grants, `${line}\n`);
    const preview = ask(join(dir, 'brief.md'));
    assert.equal(preview.status, 0, preview.stdout);
    assert.equal(out(preview).refusal, undefined);
  });
}

test('operator grants are not consulted with or without a fixture flag', () => {
  const { dir, grants, ask } = grantFixture();
  writeFileSync(grants, `${WORKER_GRANT}${GRANT_ENVELOPE}\n`);
  const preview = ask(join(dir, 'brief.md'), 'operator:worker', { HIMMEL_TEST_FIXTURE: '' });
  assert.equal(preview.status, 0, preview.stdout);
  assert.equal(out(preview).refusal, undefined);
  assert.equal(preview.stderr, '');
});

test('a grant file read error has no effect on a step preview', () => {
  const { dir, grants, ask } = grantFixture();
  mkdirSync(grants);
  const preview = ask(join(dir, 'brief.md'));
  assert.equal(preview.status, 0, preview.stdout);
  assert.equal(out(preview).rule, 'W5');
});

test('a brief can key the route before its parent directory exists', () => {
  const { dir, grants, ask, run } = grantFixture();
  const alias = join(dir, 'alias');
  symlinkSync(dir, alias);
  const parent = join(dir, 'new');
  const path = join(parent, 'brief.md');
  assert.equal(run(['ask', '--no-lanes', '--kind', 'design', '--brief', path]).status, 0);
  writeFileSync(grants, `${WORKER_GRANT}${GRANT_ENVELOPE}\n`);
  assert.equal(ask(join(alias, 'new', 'brief.md')).status, 0);
  mkdirSync(parent);
  writeFileSync(path, 'Route-step: +1 operator:worker\n');
  const checked = run(['verify', '--brief', path, '--kind', 'design', '--ticket', 'PROJ-77', '--leg', 'N2']);
  assert.equal(checked.status, 0, checked.stdout);
});

test('operator grant steps W5 one rung and binds both spellings of a brief to one key', () => {
  const { dir, grants, ledger, run, ask } = grantFixture();
  const path = join(dir, 'brief.md');
  const alias = join(dir, 'alias');
  writeFileSync(grants, `${WORKER_GRANT}${GRANT_ENVELOPE}\n`);
  const asked = ask(relative(REPO, path));
  assert.equal(asked.status, 0, asked.stdout);
  assert.deepEqual(out(asked).step, { from: 'deep:medium', to: 'deep:high', authority: 'operator', pointer: 'worker' });
  writeFileSync(path, 'Route-step: +1 operator:worker\n');
  symlinkSync(dir, alias);
  const checked = run(['verify', '--brief', join(alias, 'brief.md'), '--kind', 'design', '--ticket', 'PROJ-77', '--leg', 'N2']);
  assert.equal(checked.status, 0, checked.stdout);
  const rows = readFileSync(ledger, 'utf8').trim().split('\n').map((line) => JSON.parse(line));
  const keys = rows.filter((row) => row.event === 'deviation' || row.event === 'ask').map((row) => row.key);
  assert.ok(keys.length > 0);
  assert.equal(new Set(keys).size, 1);
  assert.equal(ask(path).status, 0);
  assert.equal(ask(join(dir, 'other.md')).status, 0);
});

test('a step preview ignores mismatched fields, absent grants, bucket logs and chief rulings', () => {
  const { dir, grants, ask } = grantFixture();
  const path = join(dir, 'brief.md');
  const line = `${WORKER_GRANT}${GRANT_ENVELOPE}\n`;
  writeFileSync(join(dir, 'daemon.log'), line);
  assert.equal(out(ask(path)).refusal, undefined);
  for (const [field, from, to] of [
    ['ticket', 'PROJ-77', 'PROJ-78'], ['leg', 'N2', 'N3'], ['rule', 'W5', 'W6'],
    ['rung', 'deep:high', 'top:medium'],
  ]) {
    writeFileSync(grants, line.replace(from, to));
    const refused = out(ask(path));
    assert.equal(refused.refusal, undefined);
    assert.equal(refused.step.to, 'deep:high', field);
  }
  writeFileSync(grants, line);
  assert.equal(out(ask(path, 'chief-ruling:worker')).refusal, undefined);
});

test('operator text is a reason in both sessions', () => {
  const { grants, run } = grantFixture();
  writeFileSync(grants, `STEP-GRANT helper ticket=PROJ-77 session=s1 rule=H3 rung=standard:high go=ABC234${GRANT_ENVELOPE}\n`);
  const verifySession = (session) => run(['verify', '--helper', '--route-line', 'ROUTE: research +1 operator:helper',
    '--session', session, '--tool-use-id', 't1', '--model', 'sonnet', '--effort', 'high']);
  const ok = verifySession('s1');
  assert.equal(ok.status, 0, ok.stdout);
  assert.equal(out(verifySession('s2')).deviation.reason, 'operator:helper');
});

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
  assert.ok(out(kindDiff).warnings.includes('self-declared'));
  assert.equal(out(kindDiff).route.rule, 'F-H3', 'the stated kind routes');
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
  assert.equal(out(refused).differences[0].field, 'model');
  const prev = legDoc(dir, 'PROJ-77-N1-first-2026-11-28.md', true);
  const stepped = brief(dir, [`Route-step: +1 evidence:${prev}`, '> **Writes:** scripts/lanes/a.mjs']);
  const s = verify(dir, stepped, ['--kind', 'tlkind', '--ticket', 'PROJ-77', '--leg', 'N2', '--model', 'sonnet', '--effort', 'high', '--lane', 'sonnet']);
  assert.equal(s.status, 0, s.stdout + s.stderr);
});

test('a Writes line separated by commas still matches a trust path', () => {
  const dir = makeTmpDir('route-comma-');
  const record = join(dir, 'record.json');
  writeFileSync(record, JSON.stringify(est(['XS', 'S'])));
  const run = (writes, effort) => verify(dir, brief(dir, [`> **Effort-record:** ${record}`, `> **Writes:** ${writes}`]),
    ['--kind', 'build', '--model', 'sonnet', '--effort', effort, '--lane', 'sonnet']);
  for (const writes of ['scripts/lib/bash-ast.sh, docs/x.md', 'docs/x.md,scripts/lib/bash-ast.sh', '`scripts/lib/bash-ast.sh`;',
    'scripts/lib/bash-ast.sh;docs/x.md', 'docs/x.md and scripts/lib/bash-ast.sh.', 'docs/x.md, .claude/agents/judge-ro.md.']) {
    assert.equal(out(run(writes, 'high')).route.rule, 'F-W4', writes);
  }
  const plain = run('scripts/lanes/a.mjs, docs/x.md,', 'medium');
  assert.equal(plain.status, 0, plain.stdout + plain.stderr);
});

test('ask with a judge facts and verify --helper on the matching ROUTE line return the same route_id', () => {
  const asked = cli(['ask', '--no-lanes', '--kind', 'judge', '--phase', 're-judge', '--delta-class', 'finding', '--head', 'abc123']);
  const checked = cli(['verify', '--helper', '--route-line', 'ROUTE: judge re-judge finding abc123', '--model', 'sonnet', '--effort', 'high']);
  assert.equal(checked.status, 0, checked.stdout + checked.stderr);
  assert.equal(out(asked).route_id, out(checked).route.route_id);
  assert.equal(out(checked).route.rule, 'F-J2');
});

test('verify --helper exits non-zero with the exact difference, and applies the session facts', () => {
  const ok = cli(['verify', '--helper', '--route-line', 'ROUTE: research', '--model', 'claude-sonnet-5-6', '--effort', 'medium', '--session', 's1', '--tool-use-id', 't1']);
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
  assert.equal(out(stepped).deviation.reason_source, 'tier-line');
  const noLine = cli(['verify', '--helper', '--route-line', 'no route here', '--model', 'sonnet', '--effort', 'high']);
  assert.equal(noLine.status, 1, 'a call with no route line and no type is a no-route refusal');
  assert.equal(out(noLine).route.refusal, 'no-reason');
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

const REAL = withSites(loadTable());
const rsnap = (o = {}) => ({ trust: 'no', class: 'himmel-code', session_trust: 'no', lanes: null, openings: {}, ...o });
const route = (ask, o) => decide(REAL, rsnap(o), ask);

const STANDING = [
  ['a judge with delta class finding routes to Sonnet at high', { kind: 'judge', phase: 're-judge', delta_class: 'finding' }, ['J2', 'sonnet', 'high']],
  ['the first judge verdict with no class routes to Opus at medium', { kind: 'judge', phase: 'first' }, ['J1', 'opus', 'medium']],
  ['a re-judge of trust class routes to Opus at high', { kind: 'judge', phase: 're-judge', delta_class: 'trust' }, ['J0', 'opus', 'high']],
  ['research routes to Sonnet at medium', { kind: 'research' }, ['H3', 'sonnet', 'medium']],
  ['draft routes to Sonnet at medium', { kind: 'draft' }, ['H4', 'sonnet', 'medium']],
  ['audit routes to Opus at medium', { kind: 'audit' }, ['H5', 'opus', 'medium']],
  ['critic-plan routes to Sonnet at high', { kind: 'critic-plan' }, ['H8', 'sonnet', 'high']],
  ['edit-list routes to Haiku at medium', { kind: 'edit-list' }, ['H2', 'haiku', 'medium']],
  ['comment-review routes to Haiku at medium', { kind: 'comment-review' }, ['H10', 'haiku', 'medium']],
  ['ticket-audit routes to Haiku at medium', { kind: 'ticket-audit' }, ['H11', 'haiku', 'medium']],
  ['a spec routes to Opus at medium', { kind: 'spec' }, ['W5', 'opus', 'medium']],
  ['a design routes to Opus at medium', { kind: 'design' }, ['W5', 'opus', 'medium']],
  ['release-manager routes to Opus at medium', { kind: 'release-manager' }, ['W8', 'opus', 'medium']],
  ['consult routes to Sonnet at medium', { kind: 'consult' }, ['W10', 'sonnet', 'medium']],
  ['a whole chief session routes to Opus at medium', { kind: 'chief' }, ['C1', 'opus', 'medium']],
  ['the dependabot sweep routes to Sonnet at medium', { kind: 'dependabot-judge' }, ['O1', 'sonnet', 'medium']],
  ['the steering cull routes to Sonnet with no effort', { kind: 'steering-cull' }, ['O2', 'sonnet', null]],
  ['the weekly distill routes to Sonnet with no effort', { kind: 'compound-distill' }, ['O3', 'sonnet', null]],
  ['the pipeline harvest routes to Sonnet with no effort', { kind: 'pipeline-harvest' }, ['O4', 'sonnet', null]],
  ['the pipeline synthesis routes to Sonnet with no effort', { kind: 'pipeline-synthesize' }, ['O4a', 'sonnet', null]],
  ['the pipeline health check routes to Haiku with no effort', { kind: 'pipeline-health' }, ['O4b', 'haiku', null]],
  ['the clip relevance run routes to Sonnet with no effort', { kind: 'clip-relevance' }, ['O5', 'sonnet', null]],
  ['the context probe routes to Haiku with no effort', { kind: 'context-probe' }, ['O9', 'haiku', null]],
];
for (const [name, ask, [rule, alias, effort]] of STANDING) {
  test(`standing row: ${name}`, () => {
    const r = route(ask);
    assert.deepEqual([r.rule, r.alias, r.effort, r.pending], [rule, alias, effort, {}]);
  });
}

test('a site row answers only its own job: verify refuses the kind for a helper and for a thread, and the rows the hooks read do not hold it', () => {
  const kinds = ['dependabot-judge', 'steering-cull', 'compound-distill', 'pipeline-harvest', 'pipeline-synthesize', 'pipeline-health', 'clip-relevance', 'telegram-run', 'context-probe'];
  const launchRows = JSON.parse(readFileSync(TABLE_PATH, 'utf8')).rows.flatMap((r) => r.kinds);
  for (const kind of kinds) {
    assert.ok(!launchRows.includes(kind), kind);
    const { alias, effort } = JSON.parse(realCli(['ask', '--kind', kind, '--no-lanes']).stdout);
    const given = ['--route-line', `ROUTE: ${kind}`, '--model', alias, ...(effort ? ['--effort', effort] : [])];
    for (const role of [[], ['--role', 't3']]) {
      const r = realCli(['verify', '--helper', ...role, ...given]);
      assert.equal(r.status, 1, `${kind} ${role} ${r.stdout}`);
    }
    assert.equal(realCli(['explain', kind]).status, 1, kind);
  }
});

test('a one-shot site keeps its Claude model when every bank is open and when the Claude banks are spent', () => {
  const lanesAt = (spent) => {
    const lanes = { parent: lane(), api: lane({ bank: spent ? 'spent' : 'open' }) };
    for (const l of REGISTRY.lanes) {
      const bank = spent && l.class === 'claude-tier' ? 'spent' : 'open';
      lanes[l.id] = lane({ bank, ...(l.models && { models: Object.fromEntries(l.models.map((m) => [m.id, { bank }])) }) });
    }
    return lanes;
  };
  const sites = REAL.rows.filter((r) => r.family === 'site');
  assert.deepEqual(sites.map((r) => r.id), ['O1', 'O2', 'O3', 'O4', 'O4a', 'O4b', 'O5', 'O8', 'O9']);
  for (const row of sites) {
    assert.equal(row.kinds.length, 1, row.id);
    for (const kind of row.kinds) {
      const want = [route({ kind }).alias, row.today.effort];
      for (const spent of [false, true]) {
        const r = route({ kind }, { lanes: lanesAt(spent) });
        assert.deepEqual([r.alias, r.effort], want, `${kind} spent=${spent}`);
      }
    }
  }
});

const LIVE = [
  ['H6: docs helper on Sonnet at medium with one Opus review pass', { kind: 'docs' }, ['H6', 'sonnet', 'medium', 'opus-pass']],
  ['W11: a docs leg on Sonnet at medium with one Opus review pass', { kind: 'docs-leg' }, ['W11', 'sonnet', 'medium', 'opus-pass']],
  ['W6: plan-writing on Sonnet at medium', { kind: 'plan-writing' }, ['W6', 'sonnet', 'medium', false]],
  ['W6: a ship-only resume on Sonnet at medium', { kind: 'ship-only-resume' }, ['W6', 'sonnet', 'medium', false]],
  ['W6: a proof run on Sonnet at medium', { kind: 'proof-run' }, ['W6', 'sonnet', 'medium', false]],
  ['W1: a small bounded build on Sonnet at medium', { kind: 'build', estimate: est(['XS', 'S']) }, ['W1', 'sonnet', 'medium', false]],
  ['W2: a mid-size build on Sonnet at medium', { kind: 'build', estimate: est(['S', 'M']) }, ['W2', 'sonnet', 'medium', false]],
  ['W2: a build with no estimate record on Sonnet at medium', { kind: 'build' }, ['W2', 'sonnet', 'medium', false]],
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
  ['H7 critic-spec returns Opus at high with its class waiting on the critic eval', { kind: 'critic-spec' }, ['H7', 'opus', 'high'], { class: 'ticket 11866' }],
  ['W1 waits on the eval for its class', { kind: 'build', estimate: est(['XS', 'S']) }, ['W1', 'sonnet', 'medium'], { class: 'ticket 11710 (Ask 1)' }],
  ['W2 waits on the eval for its class', { kind: 'build' }, ['W2', 'sonnet', 'medium'], { class: 'ticket 11710 (Ask 1)' }],
  ['W3 waits on the eval for its class and on Ask 1 for its review', { kind: 'build', estimate: est(['M', 'L']) }, ['W3', 'sonnet', 'high'], { class: 'ticket 11710 (Ask 1)', review: 'Ask 1' }],
  ['W7 closure round returns Opus at medium until the closure design rules', { kind: 'closure-round' }, ['W7', 'opus', 'medium'], { class: 'ticket 11643', effort: 'ticket 11643' }],
  ['C2 chief coordination stays on Opus until the chief split', { kind: 'chief-coordination' }, ['C2', 'opus', 'medium'], { class: 'ticket 11258', top_rung: 'ticket 11258' }],
  ['C3 chief judgement stays on Opus until the chief split', { kind: 'chief-judgement' }, ['C3', 'opus', 'medium'], { class: 'ticket 11258' }],
  ['C3 chief operator stays on Opus until the chief split', { kind: 'chief-operator' }, ['C3', 'opus', 'medium'], { class: 'ticket 11258' }],
  ['O8 a bridge session takes Opus at medium when the caller names no model', { kind: 'telegram-run' }, ['O8', 'opus', 'medium'], { class: "ticket 11708 (pass-through: the bridge's caller chooses the model)" }],
  ['O8 a bridge session keeps a Sonnet the caller names', { kind: 'telegram-run', caller_model: 'sonnet' }, ['O8', 'sonnet', 'medium'], { class: "ticket 11708 (pass-through: the bridge's caller chooses the model)" }],
];
for (const [name, ask, [rule, alias, effort], pending] of PENDING) {
  test(`pending row: ${name}`, () => {
    const r = route(ask);
    assert.deepEqual([r.rule, r.alias, r.effort, r.pending], [rule, alias, effort, pending]);
  });
}

test('H1 and W9 are live: extract is Haiku at medium on the leaf helper type, the relay is Haiku at low, and neither waits on anything', () => {
  const h1 = route({ kind: 'extract' });
  assert.deepEqual([h1.rule, h1.alias, h1.effort, h1.agent_type, h1.pending], ['H1', 'haiku', 'medium', 'haiku-worker', {}]);
  const w9 = route({ kind: 'relay' });
  assert.deepEqual([w9.rule, w9.alias, w9.effort, w9.pending], ['W9', 'haiku', 'low', {}]);
});

test('H9 recommends Fable at high regardless of legacy reasons', () => {
  assert.equal(route({ kind: 'hard-call' }).refusal, undefined);
  const r = route({ kind: 'hard-call', step: { authority: 'tier-line', pointer: 'design: the one hard call' } });
  assert.deepEqual([r.rule, r.alias, r.effort, r.pending], ['H9', 'fable', 'high', {}]);
  assert.equal(r.top_rung, 'top:xhigh');
});

test('every agent-type map entry names a kind that has a row, and routes with no mismatch', () => {
  for (const [type, kind] of Object.entries(REAL.agent_types)) {
    if (kind === null) { assert.ok(route({ kind: 'research', agent_type: type }).rule, type); continue; }
    assert.ok(REAL.rows.some((row) => row.kinds.includes(kind)), `${type} -> ${kind}`);
    const r = route({ kind, agent_type: type });
    assert.equal(r.refusal, undefined, `${type}: ${JSON.stringify(r)}`);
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

const clone = (t) => JSON.parse(JSON.stringify(t));
const routable = (t) => t.rows.filter((r) => !r.refusal);
const rank = (list, v) => list.indexOf(v);
const OPEN_EVIDENCE = { 'evidence:/p': { open: true } };

function factsOf(row) {
  const by = {
    W4: { trust: 'yes' },
    W3: { ask: { estimate: est(['M', 'L']) } },
    W1: { ask: { estimate: est(['XS', 'S']) } },
    J1: { ask: { phase: 'first' } },
    J3: { ask: { phase: 'first', delta_class: 'non-trust' } },
    J0: { ask: { phase: 'first', delta_class: 'trust' } },
    J2: { ask: { phase: 're-judge', delta_class: 'finding' } },
    H9: { ask: { step: { authority: 'tier-line', pointer: 'design: the one hard call' } } },
  }[row.id] ?? {};
  return { ask: { kind: row.kinds[0], ...(by.ask ?? {}) }, trust: by.trust ?? 'no' };
}

function laneIds(t) {
  const ids = ['parent', 'api', ...REGISTRY.lanes.filter((l) => l.class === 'claude-tier').map((l) => l.id)];
  for (const c of Object.values(t.chains)) for (const e of c.lanes) if (!['native', 'parent', 'api'].includes(e) && !ids.includes(e)) ids.push(e);
  return ids;
}

function fullSnapshot(t, trust, spent = []) {
  const bank = (id) => (spent === 'all' || spent.includes(id) ? 'spent' : 'open');
  const lanes = {};
  for (const id of laneIds(t)) {
    lanes[id] = { up: true, bank: bank(id), egress: 'allow' };
    const held = REGISTRY.lanes.find((l) => l.id === id);
    if (held?.class !== 'claude-tier' && held?.models) lanes[id].models = Object.fromEntries(held.models.map((m) => [m.id, { bank: bank(id) }]));
  }
  return { trust, class: 'himmel-code', session_trust: 'no', lanes, openings: {} };
}

const INVARIANTS = {
  I2(t) {
    assert.deepEqual(lintTable(t, lintInputs()), [], 'a copy of a model, effort or tier rule differs from the table');
  },
  I3(t) {
    for (const row of routable(t)) {
      const { ask, trust } = factsOf(row);
      for (const a of [ask, ...(row.thread_chain ? [{ ...ask, role: 't3' }] : [])]) {
        const base = decide(t, fullSnapshot(t, trust), a);
        assert.equal(base.refusal, undefined, `${row.id}: ${JSON.stringify(base)}`);
        for (const spent of [...laneIds(t).map((id) => [id]), 'all']) {
          const r = decide(t, fullSnapshot(t, trust, spent), a);
          assert.equal(r.refusal, undefined, `${row.id} with ${spent} spent refused: ${JSON.stringify(r)}`);
          assert.deepEqual([r.class, r.effort], [base.class, base.effort], `${row.id} with ${spent} spent changed its class or effort`);
        }
      }
    }
  },
  I4(t) {
    const pairs = t.ladder.map((rung) => rung.split(':'));
    for (let i = 0; i + 1 < pairs.length; i += 1) {
      const [c0, e0] = pairs[i];
      const [c1, e1] = pairs[i + 1];
      if (c0 === c1) assert.ok(rank(t.efforts, e1) > rank(t.efforts, e0), `${c0}:${e0} to ${c1}:${e1} must raise effort before tier`);
      else assert.ok(rank(t.classes, c1) === rank(t.classes, c0) + 1 && rank(t.efforts, e1) <= rank(t.efforts, e0), `${c0}:${e0} to ${c1}:${e1} must start the new tier at the lower effort`);
    }
    for (const row of routable(t)) {
      const { ask, trust } = factsOf(row);
      const snap0 = { trust, class: 'himmel-code', session_trust: 'no', lanes: null, openings: OPEN_EVIDENCE };
      const base = decide(t, snap0, ask);
      if (base.effort === null) continue;
      const at = t.ladder.indexOf(`${base.class}:${base.effort}`);
      assert.ok(at >= 0, `${row.id} base ${base.class}:${base.effort} is not on the ladder`);
      const top = t.ladder.indexOf(base.top_rung);
      assert.ok(top >= at, `${row.id} top rung ${base.top_rung} is below its base`);
      const stepped = decide(t, snap0, { ...ask, step: { rung: '+1' } });
      if (at + 1 <= top) assert.equal(`${stepped.class}:${stepped.effort}`, t.ladder[at + 1], `${row.id} must step exactly one rung`);
      else assert.equal(stepped.step?.to, t.ladder[at + 1], row.id);
    }
  },
  I5(t) {
    const leaf = (r) => !r.refusal && (r.today.class === 'leaf' || r.proposed.class === 'leaf');
    const live = clone(t);
    for (const r of live.rows) r.pending = {};
    for (const row of t.rows.filter(leaf)) {
      for (const [name, snapshot] of [['trust session', { session_trust: 'yes' }], ['trust path', { trust: 'yes' }], ['vault', { class: 'luna-personal' }], ['clippings', { class: 'luna-clippings' }], ['PHI', { class: 'salus' }]]) {
        for (const table of [t, live]) {
          const base = { trust: 'no', class: 'himmel-code', session_trust: 'no', lanes: null, openings: {}, ...snapshot };
          const r = decide(table, base, { kind: row.kinds[0] });
          assert.notEqual(r.class, 'leaf', `${row.id} returned a leaf route in a ${name}`);
          assert.equal(decide(table, base, { kind: 'research' }).rule, 'H3', `control: research in a ${name}`);
        }
      }
    }
    for (const row of t.rows.filter((r) => r.kinds.includes('judge'))) {
      const { ask } = factsOf(row);
      assert.notEqual(decide(t, { trust: 'no', class: 'salus', session_trust: 'no', lanes: null, openings: {} }, ask).class, 'leaf', `${row.id} is a judge row`);
      assert.notEqual(row.proposed.class, 'leaf');
    }
  },
  I6(t) {
    for (const delta of ['trust', 'unknown', '', undefined, 'none', 'garbage']) {
      for (const phase of ['first', 're-judge']) {
        const r = decide(t, { trust: 'no', class: 'himmel-code', session_trust: 'no', lanes: null, openings: {} }, { kind: 'judge', phase, delta_class: delta });
        assert.ok(rank(t.classes, r.class) >= rank(t.classes, 'deep'), `a ${phase} judge with delta ${JSON.stringify(delta)} is ${r.class}`);
      }
    }
  },
  I7(t) {
    const snapshot = (o = {}) => ({ trust: 'no', class: 'himmel-code', session_trust: 'no', lanes: null, openings: {}, ...o });
    const answers = routable(t).map((row) => decide(t, snapshot({ trust: factsOf(row).trust }), factsOf(row).ask));
    const refusals = [
      decide(t, snapshot(), { kind: 'nope' }),
      decide(t, snapshot(), { kind: 'build', stated_kind: 'design' }),
      decide(t, snapshot(), { kind: 'build', estimate: est(['XS', 'XL'], { dod: { passed: false, failed: ['range_width'] } }) }),
      decide(t, snapshot(), { kind: 'research', provider: 'unlisted' }),
      decide(t, snapshot({ lanes: { parent: { up: false } } }), { kind: 'research' }),
    ];
    assert.deepEqual(refusals.map((r) => r.refusal), ['unknown-kind', 'kind-mismatch', 'plan-first', 'unknown-provider', 'no-lane']);
    for (const r of [...answers, ...refusals]) {
      assert.ok(typeof r.rule === 'string' && r.rule !== '', `no rule id in ${JSON.stringify(r)}`);
      assert.ok(typeof r.table_version === 'string' && r.table_version !== '', `no table version in ${JSON.stringify(r)}`);
    }
  },
  I9(t) {
    const hasAsk = /(Ask \d|ticket \d+)/;
    for (const row of routable(t)) {
      for (const field of Object.keys(row.proposed)) {
        if (row.proposed[field] !== row.today[field]) assert.ok(row.ruling[field] || row.pending[field], `${row.id}.${field} differs from today and cites neither a ruling nor what it waits on`);
      }
      for (const [field, waits] of Object.entries(row.pending)) {
        assert.match(waits, hasAsk, `${row.id}.${field} waits on no ask or ticket`);
      }
      if (!row.pending.class && !row.pending.effort && !row.pending.agent_type && !row.pending.review) continue;
      const { ask, trust } = factsOf(row);
      const snap0 = { trust, class: 'himmel-code', session_trust: 'no', lanes: null, openings: {} };
      const base = decide(t, snap0, ask);
      if (row.pending.class) {
        const onSonnet = decide(t, snap0, { ...ask, caller_model: 'sonnet' });
        if (row.family === 'chief') assert.equal(onSonnet.class, row.proposed.class, `${row.id} allows its coordination or judgement class`);
        else assert.equal(onSonnet.alias, 'sonnet', `${row.id} must pass a caller on Sonnet`);
        const onOpus = decide(t, snap0, { ...ask, caller_model: 'opus', step: { authority: 'tier-line', pointer: 'design: a multi-step design' } });
        const noTier = decide(t, snap0, { ...ask, caller_model: 'opus' });
        assert.equal(noTier.alias, base.alias, row.id);
        assert.equal(onOpus.alias, noTier.alias, row.id);
      }
      if (row.pending.effort) {
        const r = decide(t, snap0, { ...ask, caller_effort: 'high' });
        assert.equal(r.effort, t.ladder.includes(`${base.class}:high`) ? 'high' : base.effort, `${row.id} must pass the caller effort`);
      }
      for (const field of ['agent_type', 'review']) {
        if (row.pending[field]) assert.deepEqual(base[field], row.today[field], `${row.id}.${field} must return today's value`);
      }
    }
  },
  I10(t) {
    assert.equal(t.chains.api.ends, 'refusal');
    assert.deepEqual(t.chains.api.lanes, ['api'], 'the api chain names no subscription lane');
    const apiKinds = routable(t).filter((r) => r.api_ok);
    assert.ok(apiKinds.length > 0);
    for (const row of apiKinds) {
      const { ask, trust } = factsOf(row);
      const up = fullSnapshot(t, trust);
      assert.equal(decide(t, up, { ...ask, api: true }).lane, 'api', row.id);
      const down = fullSnapshot(t, trust);
      down.lanes.api.up = false;
      assert.equal(decide(t, down, { ...ask, api: true }).refusal, 'no-lane', `${row.id} must stop at a refusal, never reach a subscription lane`);
    }
  },
};

const BREAKERS = {
  I2(t) { t.alias.opus = 'opus-9'; },
  I3(t) { t.chains.impl.fallback = { ...t.chains.impl.fallback, native: 'native-spent' }; },
  I4(t) { t.ladder = t.ladder.filter((rung) => rung !== 'standard:medium'); },
  I5(t) { t.rows.find((r) => r.id === 'J1').proposed.class = 'leaf'; t.rows.find((r) => r.id === 'J1').today.class = 'leaf'; },
  I6(t) { for (const id of ['J1']) { const r = t.rows.find((x) => x.id === id); r.proposed.class = 'standard'; r.today.class = 'standard'; } },
  I7(t) { delete t.version; },
  I9(t) { t.rows.find((r) => r.id === 'W7').pending.class = 'soon'; },
  I10(t) { t.chains.api.lanes.push('native'); },
};

for (const name of Object.keys(INVARIANTS)) {
  test(`${name} holds on the real table and fails on a copy with one row broken`, () => {
    assert.doesNotThrow(() => INVARIANTS[name](REAL));
    const broken = clone(REAL);
    BREAKERS[name](broken);
    assert.throws(() => INVARIANTS[name](broken));
  });
}

const INPUTS = lintInputs();
const rowOf = (t, id) => t.rows.find((r) => r.id === id);
const lintOf = (mutate, inputs = INPUTS) => {
  const t = clone(REAL);
  mutate(t);
  return lintTable(t, inputs);
};
const fixtureAgent = () => ({ file: 'fixture.md', name: 'fixture', description: 'A leaf helper fixture.', model: 'haiku', effort: 'medium', disallowedTools: ['Agent'] });

test('table lint: every agent pin equals its row base value, and the real table lints clean', () => {
  assert.deepEqual(lintTable(REAL, INPUTS), []);
  const pins = INPUTS.agents.filter((a) => a.model && a.effort);
  assert.ok(pins.length >= 8);
  for (const a of pins) {
    const kind = REAL.agent_types[a.name];
    const r = route({ kind, phase: 'first' });
    const pinned = [r.pending.class ? null : aliasOf(REAL, a.model), r.pending.effort ? null : a.effort];
    assert.deepEqual(pinned, [r.pending.class ? null : r.alias, r.pending.effort ? null : r.effort], `${a.name} pin differs from row ${r.rule}`);
  }
});

test('table lint: an agent pin that differs from its row is reported, naming the file', () => {
  const agents = INPUTS.agents.map((a) => (a.name === 'brief-drafter' ? { ...a, effort: 'high' } : a));
  const gaps = lintTable(REAL, { ...INPUTS, agents });
  assert.equal(gaps.length, 1);
  assert.match(gaps[0], /brief-drafter.*effort.*high.*medium/);
  const model = INPUTS.agents.map((a) => (a.name === 'judge' ? { ...a, model: 'sonnet' } : a));
  assert.match(lintTable(REAL, { ...INPUTS, agents: model })[0], /judge.*model/);
});

const realCli = (args) => routeCli(args);
const HAIKU_ROWS =[['H10', 'himmel-ops:comment-review', 'comment-review'], ['H11', 'ticket-auditor', 'ticket-audit']];
for (const [id, type, kind] of HAIKU_ROWS) {
  test(`${id}: ${type} is a Haiku helper; verify --helper allows Haiku and refuses the same call on Sonnet`, () => {
    assert.equal(REAL.agent_types[type], kind);
    assert.equal(realCli(['verify', '--helper', '--agent-type', type, '--model', 'haiku', '--effort', 'medium']).status, 0);
    const sonnet = realCli(['verify', '--helper', '--agent-type', type, '--model', 'sonnet', '--effort', 'medium']);
    assert.equal(sonnet.status, 1);
    assert.deepEqual(out(sonnet).differences.map((d) => [d.field, d.route, d.given]), [['model', 'haiku', 'sonnet']]);
    const trusted = realCli(['verify', '--helper', '--agent-type', type, '--model', 'haiku', '--effort', 'medium', '--session-trust', 'yes']);
    assert.equal(trusted.status, 1);
    assert.equal(out(trusted).differences[0].field, 'refusal');
    assert.match(out(trusted).route.next, /ask kind research/);
    assert.equal(realCli(['verify', '--helper', '--route-line', 'ROUTE: research', '--model', 'sonnet', '--effort', 'medium', '--session-trust', 'yes']).status, 0, 'the Sonnet fallback is the research route');
  });
}

const PARAGRAPHS = INPUTS.paragraphs;
const withoutParagraph = (name, paragraph) => INPUTS.agents.map((a) => (a.name === name ? { ...a, body: a.body.replace(paragraph, '') } : a));

test('table lint (I7): the real files carry the paragraphs, and removing one is reported naming the file', () => {
  assert.deepEqual(lintTable(REAL, INPUTS), []);
  assert.ok(PARAGRAPHS.keep.length > 20 && PARAGRAPHS.check.length > 20);
  for (const name of ['himmel-ops:comment-review', 'ticket-auditor', 'edit-runner']) {
    const gaps = lintTable(REAL, { ...INPUTS, agents: withoutParagraph(name, PARAGRAPHS.keep) });
    assert.equal(gaps.length, 1, name);
    assert.match(gaps[0], new RegExp(`${name}.*keep-working paragraph`));
  }
  const edit = lintTable(REAL, { ...INPUTS, agents: withoutParagraph('edit-runner', PARAGRAPHS.check) });
  assert.equal(edit.length, 1);
  assert.match(edit[0], /edit-runner.*real-check paragraph/);
  assert.deepEqual(lintTable(REAL, { ...INPUTS, agents: withoutParagraph('ticket-auditor', PARAGRAPHS.check) }), [], 'a read-only helper needs only the keep-working paragraph');
  const metaOnly = withoutParagraph('ticket-auditor', PARAGRAPHS.keep).map((a) => (a.name === 'ticket-auditor' ? { ...a, description: PARAGRAPHS.keep } : a));
  assert.match(lintTable(REAL, { ...INPUTS, agents: metaOnly })[0], /ticket-auditor.*keep-working paragraph/);
  for (const a of INPUTS.agents) {
    const lines = readFileSync(a.path, 'utf8').split('\n');
    assert.equal(a.body, lines.slice(lines.indexOf('---', 1) + 1).join('\n'), `${a.name}: the body is exactly what follows the frontmatter`);
  }
  assert.equal(stripFrontmatter('---\n---\nbody\n---\nmore\n'), 'body\n---\nmore\n', 'an empty block does not swallow the body up to a later rule');
  const inherits = (fixture, body) => lintOf((t) => { rowOf(t, 'H2').proposed.agent_type = 'fixture'; rowOf(t, 'H2').today.agent_type = 'fixture'; t.agent_types.fixture = 'edit-list'; }, { ...INPUTS, agents: [...INPUTS.agents, { ...fixtureAgent(), ...fixture, body }] });
  assert.match(inherits({}, PARAGRAPHS.keep)[0], /fixture.*real-check paragraph/, 'an omitted tools key inherits the editing tools');
  assert.deepEqual(inherits({ disallowedTools: ['Agent', 'Edit', 'Write', 'NotebookEdit', 'MultiEdit'] }, PARAGRAPHS.keep), [], 'a helper whose editing tools are all removed needs no real-check paragraph');
  assert.deepEqual(inherits({ tools: ['Read', 'Edit'], disallowedTools: ['Agent', 'Edit'] }, PARAGRAPHS.keep), [], 'a listed tool that is also disallowed is not an editing tool');
  assert.match(inherits({ tools: ['Read', 'Edit'], disallowedTools: ['Agent'] }, PARAGRAPHS.keep)[0], /fixture.*real-check paragraph/);
  assert.equal(stripFrontmatter('---\nname: x\n---\nbody\n'), 'body\n');
  assert.equal(stripFrontmatter('---\n---\nbody\n'), 'body\n', 'an empty frontmatter block is stripped');
  assert.equal(stripFrontmatter('---\nname: x\n---\n---\nrule above\n'), '---\nrule above\n', 'a body that opens with a horizontal rule keeps it');
  assert.equal(stripFrontmatter('---\nname: x\n---notes: kept\n---\nbody\n'), 'body\n', 'a key glued to the dashes does not close the frontmatter');
});

test('table lint: a kind named by the agent-type map with no row is reported', () => {
  assert.match(lintOf((t) => { t.agent_types.Explore = 'no-such-kind'; })[0], /no-such-kind.*no row/);
});

test('table lint: a lane or model that lanes.json does not hold is reported', () => {
  assert.match(lintOf((t) => { t.alias.opus = 'opus-9'; })[0], /opus-9/);
  assert.match(lintOf((t) => { t.chains.impl.lanes.push('no-such-lane'); })[0], /no-such-lane/);
  assert.match(lintOf((t) => { t.chains.impl.named_only = ['no-such-lane']; })[0], /no-such-lane/);
});

test('table lint: a rung that is not on the ladder is reported', () => {
  assert.match(lintOf((t) => { rowOf(t, 'H3').proposed.top_rung = 'standard:xhigh'; })[0], /H3.*standard:xhigh/);
  assert.match(lintOf((t) => { rowOf(t, 'H3').proposed.effort = 'xhigh'; })[0], /H3.*standard:xhigh/);
});

test('table lint: a pending field naming no ask or ticket is reported', () => {
  assert.match(lintOf((t) => { rowOf(t, 'W7').pending.class = 'soon'; })[0], /W7.*class.*waits on no ask or ticket/);
});

test('table lint: a changed field naming no ruling is reported', () => {
  assert.match(lintOf((t) => { rowOf(t, 'H3').proposed.effort = 'high'; })[0], /H3.*effort.*no ruling/);
  assert.match(lintOf((t) => { rowOf(t, 'H6').ruling.class = 'because I said so'; })[0], /H6.*class.*decision number/);
});

test('table lint: a row naming an agent type with no agent file is reported', () => {
  assert.match(lintOf((t) => { rowOf(t, 'H2').proposed.agent_type = 'missing-file'; rowOf(t, 'H2').today.agent_type = 'missing-file'; })[0], /H2.*missing-file.*no agent file/);
});

test('table lint: reason rules have exactly two typed keys', () => {
  assert.match(lintOf((t) => { t.reason_rules.min_reason_chars = 3.5; })[0], /reason_rules.*min_reason_chars/);
  assert.match(lintOf((t) => { t.reason_rules.extra = true; })[0], /reason_rules.*extra/);
  assert.match(lintOf((t) => { t.reason_rules.placeholder_reasons = [1]; })[0], /placeholder_reasons/);
});

test('table --lint exits 0 on the real table and non-zero naming each gap on a broken one', () => {
  const real = spawnSync(process.execPath, [ROUTE, 'table', '--lint'], { encoding: 'utf8', cwd: REPO });
  assert.equal(real.status, 0, real.stdout + real.stderr);
  assert.match(real.stdout, /table lint: ok/);
  const dir = makeTmpDir('route-lint-');
  const broken = clone(REAL);
  rowOf(broken, 'W7').pending.class = 'soon';
  rowOf(broken, 'H3').proposed.effort = 'high';
  const path = join(dir, 'table.json');
  writeFileSync(path, JSON.stringify(broken));
  const bad = spawnSync(process.execPath, [ROUTE, '--table', path, 'table', '--lint'], { encoding: 'utf8', cwd: REPO });
  assert.equal(bad.status, 1);
  assert.match(bad.stderr, /W7/);
  assert.match(bad.stderr, /H3/);
});

test('verify --brief with a Route-step starts from the table default, not the launch model, so a W4 evidence step to Opus verifies', () => {
  const dir = makeTmpDir('route-r1-step-');
  const prev = legDoc(dir, 'PROJ-77-N1-first-2026-11-28.md', true);
  const stepped = brief(dir, ['> **Writes:** scripts/hooks/guard-subagent-model.sh', `Route-step: +1 evidence:${prev}`]);
  const r = verify(dir, stepped, ['--kind', 'build', '--ticket', 'PROJ-77', '--leg', 'N2', '--model', 'opus', '--effort', 'medium', '--lane', 'opus']);
  assert.equal(r.status, 0, r.stdout + r.stderr);
  assert.deepEqual([out(r).route.rule, out(r).route.alias, out(r).route.effort], ['F-W4', 'sonnet', 'high']);
  assert.equal(out(r).deviation.reason, 'evidence:' + prev);
});

test('evidence and Tier lines leave the H9 pick unchanged', () => {
  const evidence = { openings: OPEN_EVIDENCE };
  const ask = { kind: 'hard-call', step: { authority: 'evidence', pointer: '/p' } };
  assert.equal(decide(FIXTURE, snap(evidence), ask).refusal, undefined);
  assert.equal(decide(FIXTURE, snap(), { kind: 'hard-call', step: { authority: 'tier-line', pointer: 'design: the one hard call' } }).alias, 'fable');
  const ruled = clone(FIXTURE);
  rowOf(ruled, 'F-HARD').pending = {};
  assert.equal(decide(ruled, snap(evidence), ask).alias, 'fable');
  assert.equal(decide(ruled, snap(), { kind: 'hard-call', step: { authority: 'tier-line', pointer: 'design: the one hard call' } }).refusal, undefined);
});

test('leg-document names do not constrain an evidence reason', () => {
  for (const name of ['PROJ-770-N1', 'PROJ-77-N10', 'PROJ-77-N1']) {
    const r = cli(['verify', '--helper', '--route-line', 'ROUTE: research +1 evidence:' + name + '-leg-document.md', '--ticket', 'PROJ-77', '--leg', 'N1']);
    assert.equal(out(r).deviation.reason_source, 'evidence');
  }
});

test('verify --helper accepts evidence text with or without ticket context', () => {
  const dir = makeTmpDir('route-r1-helper-');
  const prev = legDoc(dir, 'PROJ-77-N1-first-2026-11-28.md', true);
  const base = ['verify', '--helper', '--route-line', `ROUTE: research +1 evidence:${prev}`, '--model', 'sonnet', '--effort', 'high'];
  const ok = cli([...base, '--ticket', 'PROJ-77', '--leg', 'N2']);
  assert.equal(ok.status, 0, ok.stdout + ok.stderr);
  assert.equal(out(cli(base)).deviation.reason_source, 'evidence');
});

test('a named lane needs the model the caller names', () => {
  const lanes = { ...snap().lanes, 'codex-exec': lane() };
  assert.equal(decide(FIXTURE, snap({ lanes }), { kind: 'build', named_lane: 'codex-exec' }).refusal, 'no-lane');
  const r = decide(FIXTURE, snap({ lanes }), { kind: 'build', named_lane: 'codex-exec', caller_model: 'x1' });
  assert.deepEqual([r.lane, r.model, r.ranked], ['codex-exec', 'x1', false]);
});

test('a launch model verifies only as the table model or a prefix of its id; a lookalike or another version is a difference', () => {
  const helper = (model) => cli(['verify', '--helper', '--route-line', 'ROUTE: research', '--model', model, '--effort', 'medium']);
  for (const same of ['sonnet', 'claude-sonnet-5-6', 'claude-sonnet-5', 'claude-sonnet-5-6[1m]', 'Sonnet']) assert.equal(helper(same).status, 0, same);
  for (const other of ['sonnet-garbage', 'xsonnetx', 'claude-sonnet-4-5', 'claude-sonnet-5-5', 'claude-opus-5-5']) assert.equal(helper(other).status, 1, other);
  assert.equal(cli(['verify', '--helper', '--route-line', 'ROUTE: research', '--model', 'claude-sonnet-5-5', '--effort', 'medium', '--instance', 'claudeAgent']).status, 1);
  assert.equal(aliasOf(REAL, 'claude-sonnet-5'), 'sonnet');
  assert.equal(aliasOf(REAL, 'sonnet-garbage'), null);
});

test('an estimate range that is not a [low, high] pair of sizes, or runs backwards, is an unusable record', () => {
  for (const range of ['XS', ['XS'], ['S', 'XS'], ['XS', 'XXL'], [1, 2], {}]) {
    assert.equal(decide(REAL, rsnap(), { kind: 'build', estimate: est(range) }).refusal, 'plan-first', JSON.stringify(range));
  }
  assert.equal(decide(REAL, rsnap(), { kind: 'build', estimate: est(['S', 'S']) }).rule, 'W1');
  const { range, ...noRange } = est(['XS', 'S']);
  assert.equal(decide(REAL, rsnap(), { kind: 'build', estimate: noRange }).rule, 'W2');
});

test('table lint checks each pin that is present, so dropping one pin does not hide drift in the other', () => {
  const only = (drop, change) => INPUTS.agents.map((a) => (a.name === 'brief-drafter' ? { ...a, [drop]: undefined, ...change } : a));
  assert.match(lintTable(REAL, { ...INPUTS, agents: only('effort', { model: 'opus' }) })[0], /brief-drafter.*model/);
  assert.match(lintTable(REAL, { ...INPUTS, agents: only('model', { effort: 'high' }) })[0], /brief-drafter.*effort/);
  assert.deepEqual(lintTable(REAL, { ...INPUTS, agents: only('effort', {}) }), []);
});

test('a verdict for another repository and a leg with no ticket both count as text', () => {
  const dir = makeTmpDir('route-r2-repo-');
  const verdict = verdictFile(dir, 'q-51', 'NO-GO', 41);
  const doc = legDoc(dir, 'PROJ-77-N1-first-2026-11-28.md', true);
  for (const pointer of [verdict, doc]) {
    for (const repo of ['other/repo', 'yotamleo-org/Himmel', '']) {
      const r = cli(['verify', '--helper', '--route-line', 'ROUTE: research +1 evidence:' + pointer, '--repo', repo]);
      assert.equal(out(r).deviation.reason, 'evidence:' + pointer);
    }
  }
});

test('legacy authority fields never affect the hard-call recommendation', () => {
  const typo = clone(FIXTURE);
  const row = rowOf(typo, 'F-HARD');
  row.pending = {};
  row.proposed.authority = 'evidance-or-operator';
  assert.equal(decide(typo, snap({ openings: OPEN_EVIDENCE }), { kind: 'hard-call', step: { authority: 'evidence', pointer: '/p' } }).refusal, undefined);
  assert.equal(decide(typo, snap(), { kind: 'hard-call', step: { authority: 'tier-line', pointer: 'design: x' } }).refusal, undefined);
});


test('a headerless verdict has no repository requirement', () => {
  const dir = makeTmpDir('route-r3-repo-');
  const real = verdictFile(dir, 'q-61', 'NO-GO', 41);
  const ask = { kind: 'research', step: { rung: '+1', authority: 'evidence', pointer: real } };
  assert.equal(collect(ask, { lanes: false }).openings, undefined);
});

test('verify --helper accepts the same reason with or without a repository', () => {
  const dir = makeTmpDir('route-r3-helper-');
  const real = verdictFile(dir, 'q-62', 'NO-GO', 41);
  const other = join(dir, 'other-repo-verdict.md');
  writeFileSync(other, readFileSync(real, 'utf8').replace(/^pr: 41$/m, 'pr: 41\nrepo: other/repo'));
  const base = ['verify', '--helper', '--route-line', `ROUTE: research +1 evidence:${other}`, '--model', 'sonnet', '--effort', 'high', '--pr', '41'];
  assert.equal(cli([...base, '--repo', 'other/repo']).status, 0);
  assert.equal(out(cli(base)).deviation.reason_source, 'evidence');
});

test('a name that is an inherited property is never read as a table entry', () => {
  for (const name of ['constructor', 'toString', '__proto__']) {
    assert.equal(decide(FIXTURE, snap(), { kind: 'research', step: { rung: '+1', authority: name, pointer: 'x' } }).refusal, undefined, name);
    assert.equal(decide(FIXTURE, snap(), { kind: 'research', agent_type: name }).rule, 'F-H3', name);
  }
  const odd = clone(FIXTURE);
  const row = rowOf(odd, 'F-HARD');
  row.pending = {};
  row.proposed.authority = 'constructor';
  assert.equal(decide(odd, snap(), { kind: 'hard-call', step: { authority: 'tier-line', pointer: 'design: x' } }).refusal, undefined);
});

test('verify --helper reads the agent-type map by own property only', () => {
  const r = cli(['verify', '--helper', '--route-line', 'no route here', '--agent-type', 'constructor', '--model', 'sonnet', '--effort', 'medium']);
  assert.equal(r.status, 0, r.stdout + r.stderr);
  assert.deepEqual(out(r), { ok: true, route: null, unmapped: 'constructor' });
});

test('an estimate that is false, zero or empty is an unusable record, never no estimate', () => {
  for (const estimate of [false, 0, '']) {
    assert.equal(decide(REAL, rsnap(), { kind: 'build', estimate }).refusal, 'plan-first', JSON.stringify(estimate));
  }
  assert.equal(decide(REAL, rsnap(), { kind: 'build' }).rule, 'W2');
  assert.equal(decide(REAL, rsnap(), { kind: 'build', estimate: null }).rule, 'W2');
});

test('even a malformed repository header is not read by verify', () => {
  const dir = makeTmpDir('route-r5-header-');
  const path = verdictFile(dir, 'q-71', 'NO-GO', 41);
  for (const header of ['repo: other/repo   ', 'repo:', 'repo: two words', 'repo: yotamleo-org/Himmel  ']) {
    writeFileSync(path, header);
    const r = cli(['verify', '--helper', '--route-line', 'ROUTE: research +1 evidence:' + path]);
    assert.equal(out(r).deviation.reason, 'evidence:' + path);
  }
});

test('table lint compares an agent pin only with a field that is not pending', () => {
  const closure = INPUTS.agents.filter((a) => a.name.startsWith('closure-'));
  assert.equal(closure.length >= 2, true, 'the closure agent files are in the tree');
  assert.deepEqual(lintTable(REAL, INPUTS), []);
  const ruled = clone(REAL);
  rowOf(ruled, 'W7').pending = {};
  const gaps = lintTable(ruled, INPUTS);
  assert.ok(gaps.some((g) => /closure-critic.*model/.test(g)), gaps.join('\n'));
  assert.ok(gaps.some((g) => /closure-critic.*effort|closure-writer.*effort/.test(g)), gaps.join('\n'));
});

test('an external lane with an unknown first model and a spent second model returns the spent one, never no-lane', () => {
  const two = clone(FIXTURE);
  const twoLanes = clone(FIXTURE_LANES);
  twoLanes.lanes.find((l) => l.id === 'ext-b').models.push({ id: 'b2', model_class: 'standard', chains: ['two'], efforts: ['low'], evidence: 'fixture' });
  const lanes = { ...snap().lanes, 'ext-a': lane({ up: false }), 'ext-b': lane({ models: { b1: { bank: 'unknown' }, b2: { bank: 'spent' } } }) };
  const r = decide(two, snap({ lanes }), { kind: 'twochain' }, twoLanes);
  assert.deepEqual([r.lane, r.model, r.bank], ['ext-b', 'b2', 'spent']);
  const open = { ...lanes, 'ext-b': lane({ models: { b1: { bank: 'unknown' }, b2: { bank: 'open' } } }) };
  assert.equal(decide(two, snap({ lanes: open }), { kind: 'twochain' }, twoLanes).model, 'b2');
  const unknownOnly = { ...lanes, 'ext-b': lane({ models: { b1: { bank: 'unknown' }, b2: { bank: 'unknown' } } }) };
  assert.equal(decide(two, snap({ lanes: unknownOnly }), { kind: 'twochain' }, twoLanes).refusal, 'no-lane');
});

test('a hard-call ROUTE line takes a +1 step before its authority-only form', () => {
  assert.deepEqual(parseRouteLine('ROUTE: hard-call +1 tier-line:design: a follow-up decision'), { kind: 'hard-call', step: { rung: '+1', authority: 'tier-line', pointer: 'design: a follow-up decision' } });
  assert.deepEqual(parseRouteLine('ROUTE: hard-call tier-line:design: the one hard call'), { kind: 'hard-call', step: { authority: 'tier-line', pointer: 'design: the one hard call' } });
  const r = cli(['verify', '--helper', '--route-line', 'ROUTE: hard-call +1 tier-line:design: a follow-up decision', '--model', 'fable', '--effort', 'xhigh']);
  assert.equal(r.status, 0, r.stdout + r.stderr);
});

test('a brief whose effort record is false, zero or empty is refused as an unusable record, not read as no record', () => {
  const dir = makeTmpDir('route-cr-falsy-');
  for (const text of ['false', '0', '""']) {
    const record = join(dir, `record-${text.length}.json`);
    writeFileSync(record, text);
    const p = brief(dir, [`> **Effort-record:** ${record}`, '> **Writes:** scripts/lanes/a.mjs']);
    const r = verify(dir, p, ['--kind', 'build', '--model', 'sonnet', '--effort', 'high', '--lane', 'sonnet']);
    assert.equal(r.status, 1, `${text}: ${r.stdout}${r.stderr}`);
    assert.equal(out(r).differences[0].field, 'refusal', text);
  }
});

const NO_VAULT = { LUNA_VAULT_PATH: '', LUNA_VAULT: '' };
const rcli = (args, env) => routeCli(args, { CLAUDE_PROJECT_DIR: REPO, ...env });
const helperCli = (args, env) => rcli(['verify', '--helper', ...args], env);
const ledgerOf = (dir) => join(dir, 'route-ledger.jsonl');
const rowsOf = (dir) => (existsSync(ledgerOf(dir)) ? readFileSync(ledgerOf(dir), 'utf8').split('\n').filter(Boolean).map((l) => JSON.parse(l)) : []);

function repoCopy(fenceBody) {
  const dir = makeTmpDir('route-copy-');
  cpSync(join(REPO, 'scripts', 'models', 'supported-models.json'), join(dir, 'scripts', 'models', 'supported-models.json'));
  cpSync(join(REPO, 'scripts', 'lanes'), join(dir, 'scripts', 'lanes'), { recursive: true, filter: (s) => !/\/(bench|srt-poc|tests)$/.test(s) });
  mkdirSync(join(dir, 'scripts', 'guardrails'), { recursive: true });
  mkdirSync(join(dir, 'scripts', 'lib'), { recursive: true });
  for (const f of ['supported-models.cjs', 'judge-calibration.mjs', 'policy-home.cjs', 'policy.sh', 'chokepoint-seam-guard.sh', 'trust-paths.mjs']) cpSync(join(REPO, 'scripts', 'lib', f), join(dir, 'scripts', 'lib', f));
  for (const f of ['egress-matrix-eval.mjs', 'egress-matrix.json', 'agent-model-policy.json']) cpSync(join(REPO, 'scripts', 'guardrails', f), join(dir, 'scripts', 'guardrails', f));
  cpSync(join(REPO, 'scripts', 'hooks'), join(dir, 'scripts', 'hooks'), { recursive: true, filter: (s) => !/test-|\.sh$|\.json$/.test(s.split('/').at(-1)) });
  if (fenceBody !== undefined) {
    writeFileSync(join(dir, 'scripts', 'guardrails', 'graphify-fence.sh'), fenceBody, { mode: 0o755 });
    chmodSync(join(dir, 'scripts', 'guardrails', 'graphify-fence.sh'), 0o755);
  }
  return dir;
}

test('critic-spec routes by the caller model while its class waits on ticket 11866', () => {
  const at = (caller_model) => route({ kind: 'critic-spec', caller_model });
  assert.deepEqual([at(undefined).alias, at(undefined).effort, at(undefined).pending], ['opus', 'high', { class: 'ticket 11866' }]);
  assert.deepEqual([at('sonnet').alias, at('sonnet').effort], ['sonnet', 'high']);
  assert.deepEqual([at('opus').alias, at('opus').effort], ['opus', 'high']);
  assert.equal(at('haiku').refusal, undefined);
});

test('J3: a first judge with no trust path routes Opus at medium; trust routes J0, no class routes J1; a finding re-judge stays J2', () => {
  const j3 = route({ kind: 'judge', phase: 'first', delta_class: 'non-trust' });
  assert.deepEqual([j3.rule, j3.alias, j3.effort, j3.top_rung], ['J3', 'opus', 'medium', 'top:xhigh']);
  const trust = route({ kind: 'judge', phase: 'first', delta_class: 'trust' });
  assert.deepEqual([trust.rule, trust.alias, trust.effort], ['J0', 'opus', 'high']);
  for (const delta_class of [undefined, 'garbage']) {
    const r = route({ kind: 'judge', phase: 'first', delta_class });
    assert.deepEqual([r.rule, r.alias, r.effort], ['J1', 'opus', 'medium'], String(delta_class));
  }
  assert.equal(route({ kind: 'judge', phase: 're-judge', delta_class: 'finding' }).rule, 'J2');
  const rejudge = route({ kind: 'judge', phase: 're-judge', delta_class: 'non-trust' });
  assert.deepEqual([rejudge.rule, rejudge.effort], ['J1', 'medium']);
});

test('R3: a trust first judge or re-judge routes J0 Opus at high; no class or garbage routes J1 at medium; non-trust stays J3', () => {
  for (const phase of ['first', 're-judge']) {
    const r = route({ kind: 'judge', phase, delta_class: 'trust' });
    assert.deepEqual([r.rule, r.alias, r.effort, r.top_rung], ['J0', 'opus', 'high', 'top:xhigh'], phase);
  }
  for (const delta_class of [undefined, 'garbage']) {
    const r = route({ kind: 'judge', phase: 'first', delta_class });
    assert.deepEqual([r.rule, r.alias, r.effort], ['J1', 'opus', 'medium'], String(delta_class));
  }
  assert.deepEqual([route({ kind: 'judge', phase: 'first', delta_class: 'non-trust' }).rule, route({ kind: 'judge', phase: 'first', delta_class: 'non-trust' }).effort], ['J3', 'medium']);
  assert.deepEqual([route({ kind: 'judge', phase: 're-judge', delta_class: 'finding' }).rule], ['J2']);
});

test('R3: J0 sits between J2 and J3 and takes api_ok, its effort ruling 1606 and the judge_trust fact only', () => {
  const ids = REAL.rows.filter((r) => r.kinds.includes('judge')).map((r) => r.id);
  assert.deepEqual(ids, ['J2', 'J0', 'J3', 'J1']);
  const j0 = REAL.rows.find((r) => r.id === 'J0');
  assert.deepEqual(j0?.when, { judge_trust: true });
  assert.equal(j0?.api_ok, true);
  assert.equal(j0?.ruling?.effort, '1606');
  const viaTrustSnapshot = route({ kind: 'judge', phase: 'first' }, { trust: 'yes', session_trust: 'yes' });
  assert.equal(viaTrustSnapshot.rule, 'J1', 'the snapshot trust never routes J0; only the route line class does');
});

test('R3b (I5): over the real table the effective deep effort is high, xhigh or max only on J0 (ruling 1606) and H7 (class pending on ticket 11866)', () => {
  const eff = (row, f) => (row.pending?.[f] ? row.today?.[f] : row.proposed?.[f]);
  const hit = REAL.rows.filter((r) => eff(r, 'class') === 'deep' && ['high', 'xhigh', 'max'].includes(eff(r, 'effort')));
  assert.deepEqual(hit.map((r) => r.id).sort(), ['H7', 'J0']);
  assert.equal(REAL.rows.find((r) => r.id === 'J0').ruling.effort, '1606');
  assert.equal(REAL.rows.find((r) => r.id === 'H7').pending.class, 'ticket 11866');
});

test('R3b: every row whose effective effort fell to medium cites 1777 item 2', () => {
  for (const id of ['H5', 'H6', 'W2', 'W5', 'W7', 'W8', 'W11', 'J1']) {
    assert.equal(REAL.rows.find((r) => r.id === id).ruling.effort, '1777 item 2', id);
  }
});

test('R3f: one evidence step from H6 reaches Sonnet at high and from H5 reaches Opus at high; an operator step from H6 reaches Sonnet at high only', () => {
  const openings = { 'evidence:/leg': { open: true } };
  const step = { rung: '+1', authority: 'evidence', pointer: '/leg' };
  const docs = route({ kind: 'docs', step }, { openings });
  assert.deepEqual([docs.rule, docs.alias, docs.effort], ['H6', 'sonnet', 'high']);
  const audit = route({ kind: 'audit', step }, { openings });
  assert.deepEqual([audit.rule, audit.alias, audit.effort], ['H5', 'opus', 'high']);
  const grant = { 'operator:helper': { open: true, session: 's1', rule: 'H6', rung: 'standard:high' } };
  const op = route({ kind: 'docs', session: 's1', step: { rung: '+1', authority: 'operator', pointer: 'helper' } }, { openings: grant });
  assert.deepEqual([op.rule, op.alias, op.effort], ['H6', 'sonnet', 'high']);
});

test('implement routes H12 to Sonnet at medium, review routes H13 to Sonnet at high', () => {
  const imp = route({ kind: 'implement' });
  const rev = route({ kind: 'review' });
  assert.deepEqual([imp.rule, imp.alias, imp.effort, imp.top_rung], ['H12', 'sonnet', 'medium', 'deep:high']);
  assert.deepEqual([rev.rule, rev.alias, rev.effort, rev.top_rung], ['H13', 'sonnet', 'high', 'deep:high']);
  assert.match(REAL.rows.find((r) => r.id === 'H13').why, /standing rule 15/);
});

test('one step gives H12 Sonnet at high and H13 Opus at medium; H7 gives Opus at medium only from a Sonnet caller; a second +1 in one line is not read', () => {
  const step = { rung: '+1', authority: 'evidence', pointer: '/p' };
  const openings = OPEN_EVIDENCE;
  const imp = route({ kind: 'implement', step }, { openings });
  const rev = route({ kind: 'review', step }, { openings });
  assert.deepEqual([imp.alias, imp.effort], ['sonnet', 'high']);
  assert.deepEqual([rev.alias, rev.effort], ['opus', 'medium']);
  const fromSonnet = route({ kind: 'critic-spec', caller_model: 'sonnet', step }, { openings });
  assert.deepEqual([fromSonnet.alias, fromSonnet.effort], ['opus', 'medium']);
  const parsed = parseRouteLine('ROUTE: implement +1 evidence:/p +1 evidence:/q');
  assert.equal(route({ kind: 'implement', step: parsed.step }, { openings }).refusal, undefined, 'the second step is only reason text');
});

test('critic-spec can preview the next rung with or without an Opus caller', () => {
  const step = { rung: '+1', authority: 'evidence', pointer: '/p' };
  for (const caller_model of ['opus', undefined]) {
    assert.equal(route({ kind: 'critic-spec', caller_model, step }, { openings: OPEN_EVIDENCE }).refusal, undefined, String(caller_model));
  }
});

test('I1: verify --helper refuses no-route for no type and for general-purpose, and answers unmapped with exit 0 and no row for an unknown type', () => {
  const dir = makeTmpDir('route-i1-');
  const env = { HIMMEL_ROUTE_LEDGER: ledgerOf(dir) };
  for (const args of [[], ['--agent-type', 'general-purpose'], ['--agent-type', 'claude']]) {
    const r = helperCli([...args, '--model', 'opus'], env);
    assert.equal(r.status, 1, `${args}: ${r.stdout}${r.stderr}`);
    assert.equal(out(r).route.refusal, 'no-reason');
    for (const kind of ['research', 'audit', 'critic-plan', 'implement', 'review']) assert.match(out(r).route.next, new RegExp(kind), `${args} next step lists ${kind}`);
  }
  assert.equal(rowsOf(dir).length, 3, 'each refusal leaves one row');
  const unmapped = helperCli(['--agent-type', 'some-plugin:thing', '--model', 'opus'], env);
  assert.equal(unmapped.status, 0, unmapped.stdout + unmapped.stderr);
  assert.deepEqual(out(unmapped), { ok: true, route: null, unmapped: 'some-plugin:thing' });
  assert.equal(rowsOf(dir).length, 3, 'an unmapped type leaves no row');
  const lined = helperCli(['--agent-type', 'general-purpose', '--route-line', 'ROUTE: research', '--model', 'sonnet', '--effort', 'medium'], env);
  assert.equal(lined.status, 0, lined.stdout + lined.stderr);
});

test('a typed ticket-auditor with ROUTE: audit is self-declared', () => {
  const r = helperCli(['--agent-type', 'ticket-auditor', '--route-line', 'ROUTE: audit', '--model', 'opus', '--effort', 'medium']);
  assert.equal(r.status, 0);
  assert.ok(out(r).warnings.includes('self-declared'));
});

test('a leaf type opening ROUTE: research runs the research route on Sonnet; other kinds and types are self-declared', () => {
  for (const type of ['ticket-auditor', 'himmel-ops:comment-review', 'edit-runner', 'haiku-worker', 'web-fetch']) {
    const r = helperCli(['--agent-type', type, '--route-line', 'ROUTE: research', '--model', 'sonnet', '--effort', 'medium', '--session-trust', 'yes']);
    assert.equal(r.status, 0, `${type}: ${r.stdout}${r.stderr}`);
    assert.equal(out(r).route.rule, 'H3', type);
  }
  assert.equal(helperCli(['--agent-type', 'ticket-auditor', '--route-line', 'ROUTE: draft', '--model', 'sonnet', '--effort', 'medium']).status, 0);
  const notLeaf = helperCli(['--agent-type', 'brief-drafter', '--route-line', 'ROUTE: research', '--model', 'sonnet', '--effort', 'medium']);
  assert.ok(out(notLeaf).warnings.includes('self-declared'));
});

test('the auditor type can also declare another kind', () => {
  const research = helperCli(['--agent-type', 'auditor', '--route-line', 'ROUTE: research', '--model', 'sonnet', '--effort', 'medium', '--session-trust', 'yes']);
  assert.equal(research.status, 0, research.stdout + research.stderr);
  assert.equal(out(research).route.rule, 'H3');
  assert.equal(out(research).route.agent_type, 'auditor');
  const audit = helperCli(['--agent-type', 'auditor', '--route-line', 'ROUTE: audit', '--model', 'opus', '--effort', 'medium', '--session-trust', 'yes']);
  assert.equal(audit.status, 0, audit.stdout + audit.stderr);
  assert.equal(out(audit).route.rule, 'H5');
  assert.equal(out(audit).route.agent_type, 'auditor');
  const draft = helperCli(['--agent-type', 'auditor', '--route-line', 'ROUTE: draft', '--model', 'sonnet', '--effort', 'medium']);
  assert.equal(draft.status, 0);
  assert.ok(out(draft).warnings.includes('self-declared'));
  const bare = helperCli(['--agent-type', 'auditor', '--model', 'opus', '--effort', 'medium', '--session-trust', 'yes']);
  assert.equal(out(bare).route.rule, 'H5', 'a bare auditor call routes as audit');
});

test('with --need-effort a closure-writer call with no effort takes its file pin, with or without a model', () => {
  for (const model of [['--model', 'sonnet'], []]) {
    const r = helperCli(['--agent-type', 'closure-writer', ...model, '--need-effort'], { CLAUDE_PROJECT_DIR: REPO });
    assert.equal(r.status, 0, r.stdout + r.stderr);
    assert.equal(out(r).route.effort, 'medium');
  }
});

test('I5: an H2 route is returned with --cwd in a himmel worktree and refused below an .obsidian folder, with class unreadable, and with a class given', () => {
  const edit = ['--route-line', 'ROUTE: edit-list', '--model', 'haiku', '--effort', 'medium'];
  const ok = helperCli([...edit, '--cwd', REPO], NO_VAULT);
  assert.equal(ok.status, 0, ok.stdout + ok.stderr);
  assert.equal(out(ok).route.rule, 'H2');
  const vault = join(makeTmpDir('route-i5-'), 'vault');
  mkdirSync(join(vault, '.obsidian'), { recursive: true });
  mkdirSync(join(vault, 'notes'), { recursive: true });
  const below = helperCli([...edit, '--cwd', join(vault, 'notes')], NO_VAULT);
  assert.equal(below.status, 1, below.stdout + below.stderr);
  assert.match(out(below).route.next, /ask kind research/);
  assert.equal(helperCli([...edit, '--class', 'unreadable']).status, 1);
  assert.equal(helperCli([...edit, '--class', 'luna-personal', '--cwd', REPO], NO_VAULT).status, 1, 'a given class is not replaced by the walk-up');
});

test('verify --helper runs the fence only for a leaf answer; a missing fence and a fence that exits 2 give class unreadable', () => {
  const dir = repoCopy('#!/bin/sh\necho "$@" >> "$FENCE_LOG"\necho himmel-code\n');
  const log = join(dir, 'fence.log');
  const run = (copy, args) => spawnSync(process.execPath, [join(copy, 'scripts', 'lanes', 'route.mjs'), 'verify', '--helper', ...args], { encoding: 'utf8', cwd: copy, env: { ...process.env, HIMMEL_ROUTE_LEDGER: ledgerOf(copy), FENCE_LOG: log }, timeout: 30000 });
  const extract = run(dir, ['--route-line', 'ROUTE: edit-list', '--model', 'haiku', '--effort', 'medium', '--cwd', dir]);
  assert.equal(extract.status, 0, extract.stdout + extract.stderr);
  assert.equal(readFileSync(log, 'utf8').trim().split('\n').length, 1, 'one fence call for the extract call');
  assert.match(readFileSync(log, 'utf8'), /--classify-walkup/);
  const research = run(dir, ['--route-line', 'ROUTE: research', '--model', 'sonnet', '--effort', 'medium', '--cwd', dir]);
  assert.equal(research.status, 0, research.stdout + research.stderr);
  assert.equal(readFileSync(log, 'utf8').trim().split('\n').length, 1, 'no fence call for the research call');
  const failing = repoCopy('#!/bin/sh\nexit 2\n');
  const exit2 = run(failing, ['--route-line', 'ROUTE: edit-list', '--model', 'haiku', '--effort', 'medium', '--cwd', failing]);
  assert.equal(exit2.status, 1, exit2.stdout + exit2.stderr);
  assert.match(out(exit2).route.next, /ask kind research/);
  const research2 = run(failing, ['--route-line', 'ROUTE: research', '--model', 'sonnet', '--effort', 'medium', '--cwd', failing]);
  assert.equal(research2.status, 0, 'the Sonnet replacement passes');
  const missing = repoCopy();
  assert.equal(run(missing, ['--route-line', 'ROUTE: edit-list', '--model', 'haiku', '--effort', 'medium', '--cwd', missing]).status, 1);
});

test('facts prints trust yes for a file on the real trust-path list and no for a doc, with the class of the repo', () => {
  const trusted = rcli(['facts', '--files', 'scripts/hooks/guard-agent-model.sh', '--repo', REPO], NO_VAULT);
  assert.equal(trusted.status, 0, trusted.stdout + trusted.stderr);
  assert.deepEqual(JSON.parse(trusted.stdout), { trust: 'yes', class: 'himmel-code' });
  const doc = rcli(['facts', '--files', 'docs/glossary.md', '--repo', REPO], NO_VAULT);
  assert.deepEqual(JSON.parse(doc.stdout), { trust: 'no', class: 'himmel-code' });
});

test('with --need-effort a typed pin counts as named, and an untyped call with no effort is refused no-effort naming the route effort', () => {
  const need = (args, env) => helperCli([...args, '--need-effort'], env);
  assert.equal(need(['--agent-type', 'judge', '--model', 'opus']).status, 0, 'judge.md pins medium');
  assert.equal(need(['--agent-type', 'himmel-ops:comment-review', '--model', 'haiku']).status, 0, 'the plugin file pins medium');
  const bare = need(['--route-line', 'ROUTE: draft', '--model', 'sonnet']);
  assert.equal(bare.status, 1);
  assert.equal(out(bare).route.refusal, 'no-reason');
  assert.match(out(bare).route.next, /medium/);
  assert.equal(need(['--route-line', 'ROUTE: draft', '--model', 'sonnet', '--effort', 'medium']).status, 0);
});

test('with --need-effort and a ROUTE line, the types ../x and a:b:c are looked up nowhere; with no line they are unmapped', () => {
  for (const type of ['../x', 'a:b:c']) {
    const lined = helperCli(['--agent-type', type, '--route-line', 'ROUTE: draft', '--model', 'sonnet', '--need-effort']);
    assert.equal(lined.status, 1, type);
    assert.equal(out(lined).route.refusal, 'no-reason', type);
    const bare = helperCli(['--agent-type', type, '--model', 'sonnet', '--need-effort']);
    assert.equal(bare.status, 0, type);
    assert.equal(out(bare).unmapped, type);
  }
});

test('with --need-effort a mapped built-in type with no agent file (Explore) and no effort is refused no-effort, and passes with --effort medium', () => {
  const r = helperCli(['--agent-type', 'Explore', '--model', 'sonnet', '--need-effort']);
  assert.equal(r.status, 1);
  assert.equal(out(r).route.refusal, 'no-reason');
  assert.match(out(r).route.next, /medium/);
  assert.equal(helperCli(['--agent-type', 'Explore', '--model', 'sonnet', '--effort', 'medium', '--need-effort']).status, 0);
});

test('with --need-effort a pin is found in a subfolder of .claude/agents, for a name that differs from its file name, and under HOME', () => {
  const root = makeTmpDir('route-pins-');
  const project = join(root, 'project');
  const home = join(root, 'home');
  mkdirSync(join(project, '.claude', 'agents', 'nested'), { recursive: true });
  mkdirSync(join(home, '.claude', 'agents'), { recursive: true });
  writeFileSync(join(project, '.claude', 'agents', 'nested', 'deep-agent.md'), '---\nname: deep-agent\neffort: medium\n---\nbody\n');
  writeFileSync(join(project, '.claude', 'agents', 'file-name.md'), '---\nname: renamed-agent\neffort: medium\n---\nbody\n');
  writeFileSync(join(home, '.claude', 'agents', 'homey.md'), '---\neffort: high\n---\nbody\n');
  const env = { CLAUDE_PROJECT_DIR: project, HOME: home };
  const call = (type) => helperCli(['--agent-type', type, '--route-line', 'ROUTE: draft', '--model', 'sonnet', '--need-effort'], env);
  assert.equal(call('deep-agent').status, 0, 'a subfolder agent');
  assert.equal(call('renamed-agent').status, 0, 'name differs from the file name');
  const home1 = call('homey');
  assert.equal(home1.status, 1, 'the HOME agent pins high, which differs from the draft route');
  assert.deepEqual(out(home1).differences.map((d) => [d.field, d.route, d.given]), [['effort', 'medium', 'high']]);
  assert.equal(call('file-name').status, 1, 'the file name is not the type when the file has a name');
});

test('without --need-effort a given effort that differs is refused, and no effort is not refused', () => {
  const dir = makeTmpDir('route-needoff-');
  const env = { HIMMEL_ROUTE_LEDGER: ledgerOf(dir) };
  const wrong = helperCli(['--route-line', 'ROUTE: research', '--model', 'sonnet', '--effort', 'high'], env);
  assert.equal(wrong.status, 1);
  assert.deepEqual(out(wrong).differences.map((d) => d.field), ['effort']);
  assert.equal(helperCli(['--route-line', 'ROUTE: research', '--model', 'sonnet'], env).status, 0);
});

test('an ask row of verify --helper carries need_effort, true with the flag and false without', () => {
  const dir = makeTmpDir('route-needrow-');
  const env = { HIMMEL_ROUTE_LEDGER: ledgerOf(dir) };
  helperCli(['--route-line', 'ROUTE: research', '--model', 'sonnet', '--effort', 'medium', '--tool-use-id', 'tu-1'], env);
  helperCli(['--route-line', 'ROUTE: research', '--model', 'sonnet', '--effort', 'medium', '--need-effort', '--tool-use-id', 'tu-2'], env);
  const asks = rowsOf(dir).filter((r) => r.event === 'ask');
  assert.deepEqual(asks.map((r) => r.asked.need_effort), [false, true]);
});

test('--delta-judge on a judge-ro call routes J2; a bare --escalation is no reason; both flags on general-purpose are ignored; console-judge is unmapped', () => {
  const dir = makeTmpDir('route-judge-');
  const env = { HIMMEL_ROUTE_LEDGER: ledgerOf(dir) };
  const delta = helperCli(['--agent-type', 'judge-ro', '--delta-judge', 'abc1234', '--model', 'sonnet', '--effort', 'high'], env);
  assert.equal(delta.status, 0, delta.stdout + delta.stderr);
  assert.equal(out(delta).route.rule, 'J2');
  const before = rowsOf(dir).length;
  const escalation = helperCli(['--agent-type', 'judge', '--escalation', '--model', 'fable', '--effort', 'high'], env);
  assert.equal(escalation.status, 1);
  assert.equal(out(escalation).no_reason, true);
  assert.equal(rowsOf(dir).at(-1).refusal, 'no-reason');
  assert.equal(rowsOf(dir).length, before + 1);
  const ignored = helperCli(['--agent-type', 'general-purpose', '--delta-judge', 'abc1234', '--escalation', '--model', 'sonnet', '--effort', 'high'], env);
  assert.equal(ignored.status, 1);
  assert.equal(out(ignored).route.refusal, 'no-reason');
  const unmapped = helperCli(['--agent-type', 'console-judge', '--model', 'opus'], env);
  assert.equal(unmapped.status, 0);
  assert.equal(out(unmapped).unmapped, 'console-judge');
});

test('record --bypass --route-line writes one bypass row with the kind parsed from the line, and with an empty line one with no kind', () => {
  const dir = makeTmpDir('route-bypass-');
  const env = { HIMMEL_ROUTE_LEDGER: ledgerOf(dir) };
  assert.equal(rcli(['record', '--bypass', '--route-line', 'ROUTE: audit', '--session', 's1', '--tool-use-id', 'tu-1'], env).status, 0);
  assert.equal(rcli(['record', '--bypass', '--route-line', '', '--session', 's1', '--tool-use-id', 'tu-2'], env).status, 0);
  const rows = rowsOf(dir);
  assert.deepEqual(rows.map((r) => [r.event, r.asked.kind, r.tool_use_id]), [['bypass', 'audit', 'tu-1'], ['bypass', undefined, 'tu-2']]);
});

test('with --ticket and --leg, a +1 evidence step on a check output of this ticket and leg opens, and one of another leg also counts as text', () => {
  const dir = makeTmpDir('route-checkout-');
  const check = join(dir, 'check.txt');
  writeFileSync(check, 'ticket: PROJ-77\nleg: N2\nFAIL: a check\n');
  const call = (leg) => helperCli(['--route-line', `ROUTE: research +1 evidence:${check}`, '--model', 'sonnet', '--effort', 'high', '--ticket', 'PROJ-77', '--leg', leg], { HIMMEL_ROUTE_LEDGER: ledgerOf(makeTmpDir('route-checkout-l-')) });
  assert.equal(call('N2').status, 0);
  assert.equal(out(call('N3')).deviation.reason_source, 'evidence');
});

test('multi-lane verify --helper enforces class_efforts floors, Terra/Helium kind bounds, chief decision 1802, and Gemini/Codex bank separation', () => {
  const dir = makeTmpDir('route-multilane-');
  const env = { HIMMEL_ROUTE_LEDGER: ledgerOf(dir) };
  const v = (line, model, effort, extra = []) => helperCli(['--route-line', line, '--model', model, '--effort', effort, ...extra], env);

  const accepted = v('ROUTE: build', 'gpt-6.2-sol', 'high', ['--instance', 'codex']);
  assert.equal(accepted.status, 0);
  const target = JSON.parse(accepted.stdout).route;
  assert.equal(target.provider, 'openai-codex');
  assert.equal(target.lane, 'codex-t3');
  assert.equal(target.alias, target.model);
  assert.equal(target.effort_sent, 'high');
  assert.match(target.evidence, /gpt-62-sol-and-astra/);

  assert.equal(v('ROUTE: build', 'gpt-6.2-sol', 'medium', ['--instance', 'codex']).status, 0, 'W2 is medium and sol serves standard at medium');
  assert.equal(v('ROUTE: build', 'gpt-6.2-sol', 'low', ['--instance', 'codex']).status, 1, 'sol has no standard low');
  assert.equal(v('ROUTE: build', 'gpt-6.2-astra', 'high', ['--instance', 'codex']).status, 1);
  assert.equal(v('ROUTE: build', 'gpt-6.1-terra', 'high', ['--instance', 'codex']).status, 1);
  assert.equal(v('ROUTE: ui-implement', 'gpt-6.1-terra', 'medium', ['--instance', 'codex']).status, 0);
  assert.equal(v('ROUTE: browser-check', 'gpt-6.1-terra', 'medium', ['--instance', 'codex']).status, 0);

  assert.equal(v('ROUTE: design', 'gemini-4-carbon', 'high', ['--instance', 'antigravity', '--role', 't3']).status, 0);
  assert.equal(v('ROUTE: design', 'gemini-4-carbon', 'medium', ['--instance', 'antigravity', '--role', 't3']).status, 0, 'carbon is the calibrated deep medium model (decision 1328)');
  assert.equal(v('ROUTE: design', 'gemini-4-neon', 'high', ['--instance', 'antigravity_design', '--role', 't3']).status, 0);
  assert.equal(v('ROUTE: design', 'gemini-4-neon', 'medium', ['--instance', 'antigravity_creative', '--role', 't3']).status, 1);
  assert.equal(v('ROUTE: implement', 'gemini-helium', 'medium', ['--instance', 'antigravity']).status, 0);
  assert.equal(v('ROUTE: build', 'gemini-helium', 'high', ['--instance', 'antigravity']).status, 1);
  assert.equal(v('ROUTE: extract', 'gemini-helium', 'medium', ['--instance', 'antigravity']).status, 0);
  assert.equal(v('ROUTE: extract', 'gemini-helium', 'medium', ['--instance', 'antigravity', '--files', 'scripts/hooks/guard-t3-route.sh']).status, 1);
  assert.equal(v('ROUTE: design', 'claude-opus-5-6', 'high', ['--instance', 'antigravity', '--role', 't3']).status, 1);
  assert.equal(v('ROUTE: implement', 'gemini-4-hydrogen', 'medium', ['--instance', 'antigravity']).status, 1);
  assert.equal(v('ROUTE: build', 'gemini-4-hydrogen', 'high', ['--instance', 'antigravity']).status, 1);
  assert.equal(v('ROUTE: design', 'claude-opus-5-5', 'high', ['--instance', 'antigravity', '--role', 't3']).status, 0, 'Opus is ranked deep on the third-party pool (decision 2123)');
  assert.equal(v('ROUTE: design', 'claude-sonnet-5-5', 'high', ['--instance', 'antigravity', '--role', 't3']).status, 1, 'Sonnet is ranked standard, not deep');
  assert.equal(v('ROUTE: judge', 'claude-opus-5-5', 'high', ['--instance', 'antigravity', '--role', 't3']).status, 1, 'a third-party Claude model never judges');

  assert.equal(v('ROUTE: chief', 'claude-fable-5-2', 'high').status, 0);
  for (const e of ['max', 'persistent']) {
    assert.equal(v('ROUTE: chief', 'claude-fable-5-2', e).status, 1, `native Fable chief refuses ${e}`);
    assert.equal(v('ROUTE: chief', 'claude-opus-5-6', e).status, 1, `native Opus chief refuses ${e}`);
    assert.equal(v('ROUTE: spec', 'gpt-6.3-astra', e, ['--instance', 'codex']).status, 0, `Astra spec accepts ${e}`);
  }
  assert.equal(v('ROUTE: chief', 'gpt-6.2-sol', 'high', ['--instance', 'codex']).status, 0);
  assert.equal(v('ROUTE: chief', 'gpt-6.2-sol', 'medium', ['--instance', 'codex']).status, 1);
  assert.equal(v('ROUTE: chief', 'gemini-4-carbon', 'medium', ['--instance', 'antigravity_chief']).status, 0);
  assert.equal(v('ROUTE: chief', 'gemini-4-carbon', 'low', ['--instance', 'antigravity_chief']).status, 1);
  assert.equal(v('ROUTE: chief', 'gemini-4-carbon', 'medium', ['--instance', 'antigravity']).status, 1);

  const calls = [];
  const s = collect({ kind: 'design', named_lane: 'antigravity-t3', class: 'himmel-code' }, { deps: deps({ ctx: WITH_AGY, bankExec: gemini(ALL_OPEN, 'GEMINI-ADMIT', calls) }) });
  assert.ok(calls.length > 0, 'explicit antigravity-t3 ask runs the Gemini quota probe even when Claude is open');
  assert.equal(s.lanes['antigravity-t3'].models['gemini-4-neon'].bank, 'open');
  assert.equal(s.lanes['antigravity-t3'].models['claude-opus-5-5'].bank, 'open', 'the Claude pool is probed on its own group');
  const split = (cmd, args, opts = {}) => (cmd === 'bun' ? ALL_OPEN : (opts.env?.GEMINI_QUOTA_GROUP === 'Claude and GPT models' ? 'THIRD-PARTY-EMPTY until=2026-12-09T00:00:00Z\n' : 'GEMINI-ADMIT\n'));
  const t = collect({ kind: 'design', named_lane: 'antigravity-t3', class: 'himmel-code' }, { deps: deps({ ctx: WITH_AGY, bankExec: split }) });
  assert.equal(t.lanes['antigravity-t3'].models['gemini-4-neon'].bank, 'open');
  assert.equal(t.lanes['antigravity-t3'].models['claude-opus-5-5'].bank, 'spent', 'an empty Claude pool refuses Claude models while the Gemini pool stays open');
  const nativeSpent = (cmd, args, opts = {}) => (cmd === 'bun' ? ALL_OPEN.replace('opus funded', 'opus spent') : (opts.env?.GEMINI_QUOTA_GROUP === 'Claude and GPT models' ? 'THIRD-PARTY-ADMIT\n' : 'GEMINI-ADMIT\n'));
  const shared = structuredClone(REGISTRY);
  const native = shared.lanes.find((l) => l.id === 'opus').models;
  native.push({ ...native.find((m) => m.id === 'claude-opus-5-6'), id: 'claude-opus-5-5' });
  const u = collect({ kind: 'design', named_lane: 'antigravity-t3', class: 'himmel-code' }, { deps: deps({ registry: shared, ctx: WITH_AGY, bankExec: nativeSpent }) });
  assert.equal(u.lanes['antigravity-t3'].models['claude-opus-5-5'].bank, 'open', 'the third-party pool serves Opus while native Opus is spent');
  assert.equal(u.lanes.opus.models['claude-opus-5-5'].bank, 'spent', 'the third-party pool verdict never relabels the native Opus lane open (same model id, separate banks)');
});

test('a build or a critic starts on Antigravity or Codex without a reason, and a weaker model or a lower effort still needs one', () => {
  const env = { HIMMEL_ROUTE_LEDGER: ledgerOf(makeTmpDir('route-other-provider-')) };
  const v = (kind, instance, model, effort, extra = []) => out(helperCli(['--route-line', `ROUTE: ${kind}`, '--model', model, '--effort', effort, '--instance', instance, '--role', 't3', ...extra], env));
  for (const [kind, instance, model, provider] of [
    ['build', 'antigravity_worker', 'gemini-4-neon', 'google-antigravity'],
    ['build', 'codex_worker', 'gpt-6.2-sol', 'openai-codex'],
    ['critic-spec', 'antigravity_worker', 'gemini-4-carbon', 'google-antigravity'],
    ['critic-plan', 'codex_worker', 'gpt-6.2-sol', 'openai-codex'],
  ]) {
    const r = v(kind, instance, model, 'high');
    assert.deepEqual([r.ok, r.route.provider, r.route.model], [true, provider, model], kind);
    assert.equal(r.no_reason, undefined, kind);
  }
  for (const [model, effort] of [['gemini-helium', 'high'], ['gemini-4-neon', 'low']]) {
    const r = v('build', 'antigravity_worker', model, effort);
    assert.deepEqual([r.ok, r.no_reason], [false, true], `${model} at ${effort}`);
    assert.equal(v('build', 'antigravity_worker', model, effort, ['--reason=the files are generated and only need a rename']).ok, true, `${model} at ${effort} with a reason`);
  }
});

test('ROUTE: chief on Antigravity verifies only on antigravity_chief, and that instance takes only chief', () => {
  const env = { HIMMEL_ROUTE_LEDGER: ledgerOf(makeTmpDir('route-agy-chief-')) };
  const v = (kind, instance, model = 'gemini-4-neon', effort = 'high') => out(helperCli(['--route-line', `ROUTE: ${kind}`, '--model', model, '--effort', effort, '--instance', instance, '--role', 't3'], env));
  const chief = v('chief', 'antigravity_chief');
  assert.equal(chief.ok, true);
  assert.equal(chief.route.lane, 'antigravity-t3-chief');
  assert.equal(chief.route.provider, 'google-antigravity');
  assert.equal(chief.route.model, 'gemini-4-neon');
  const design = v('design', 'antigravity_design');
  assert.equal(design.route.provider, chief.route.provider);
  for (const instance of ['antigravity_design', 'antigravity_worker', 'antigravity_creative', 'antigravity']) {
    const r = v('chief', instance);
    assert.deepEqual([r.ok, r.route.refusal], [false, 'chief-instance'], instance);
  }
  for (const kind of ['implement', 'build', 'chief-coordination']) {
    const r = v(kind, 'antigravity_chief');
    assert.deepEqual([r.ok, r.route.refusal], [false, 'chief-only-instance'], kind);
  }
  const bare = out(helperCli(['--route-line', 'ROUTE: chief', '--model', 'gemini-4-neon', '--effort', 'high', '--lane', 'antigravity-t3-design', '--role', 't3'], env));
  assert.deepEqual([bare.ok, bare.route.refusal], [false, 'chief-instance']);
  const named = out(rcli(['ask', '--kind', 'build', '--lane', 'antigravity-t3-chief'], env));
  assert.deepEqual([named.refusal, named.next], ['no-lane', 'lane antigravity-t3-chief takes ROUTE: chief only, not build']);
  assert.equal(laneOfInstance('antigravity_chief'), 'antigravity-t3-chief');
  assert.equal(laneOfInstance('antigravity-t3-chief'), 'antigravity-t3-chief');
  assert.notEqual(laneOfInstance('antigravity_chief_x'), 'antigravity-t3-chief');
  assert.notEqual(laneOfInstance('ANTIGRAVITY_CHIEF_x'), 'antigravity-t3-chief');
  assert.equal(laneOfInstance('antigravity_design'), 'antigravity-t3-design');
  assert.equal(laneOfInstance('antigravity_worker'), 'antigravity-t3');
});

test('judge family constraints hold without lane discovery and conflicting pins are refused', () => {
  const args = ['ask', '--no-lanes', '--kind', 'judge', '--phase', 'first', '--delta-class', 'trust', '--head', 'abc1234'];
  const judge = (...extra) => JSON.parse(rcli([...args, ...extra]).stdout);
  assert.equal(judge().provider, 'anthropic');
  const excluded = judge('--exclude-family', 'anthropic');
  assert.ok(excluded.model);
  assert.equal(excluded.provider, 'openai-codex');
  assert.equal(judge('--provider', 'anthropic', '--exclude-family', 'anthropic').refusal, 'kind-mismatch');
  assert.equal(judge('--provider', 'openai-codex', '--exclude-family', 'anthropic').provider, 'openai-codex');
  assert.equal(judge('--provider', 'google-antigravity', '--exclude-family', 'anthropic').refusal, 'no-model-for-class');
  const nativeOnly = { ...REGISTRY, lanes: REGISTRY.lanes.filter(lane => lane.class === 'claude-tier') };
  const noAlternative = decideWith(loadTable(), { lanes: null }, { kind: 'judge', phase: 'first', delta_class: 'trust', head: 'abc1234', exclude_family: 'anthropic' }, nativeOnly);
  assert.equal(noAlternative.refusal, 'no-model-for-class');

});

test('exclude-family reads the model vendor, not the lane provider: a Claude model on antigravity-t3 is never cross-family (Carbon 1, decision 2123)', () => {
  const forged = structuredClone(REGISTRY);
  forged.judge_fallback = { order: [{ provider: 'gemini', model: 'claude-opus-5-5' }, { provider: 'gemini', model: 'gemini-4-neon' }] };
  for (const lane of forged.lanes.filter((l) => l.id === 'antigravity-t3')) {
    for (const m of lane.models) {
      if (m.id === 'claude-opus-5-5') { delete m.denied_kinds; m.chains = ['api', 'impl', 'think', 'helper']; }
      if (m.id === 'gemini-4-neon') m.chains = ['api', ...m.chains];
    }
  }
  const live = snap({ lanes: { ...snap().lanes, 'antigravity-t3': lane({ models: {
    'gemini-4-neon': { bank: 'spent' }, 'claude-opus-5-5': { bank: 'open' }, 'claude-sonnet-5-5': { bank: 'open' } } }) } });
  const ask = { kind: 'judge', api: true, phase: 'first', delta_class: 'trust', head: 'abc1234', exclude_family: 'anthropic' };
  const r = decideWith(loadTable(), live, ask, forged);
  assert.notEqual(r.model, 'claude-opus-5-5', 'the Claude model is outranked by the family it is excluded from, whatever its lane provider says');
  assert.equal(r.refusal, undefined);
  assert.equal(r.model, 'gemini-4-neon');
  const noGoogle = structuredClone(forged);
  noGoogle.judge_fallback.order.pop();
  const refused = decideWith(loadTable(), live, ask, noGoogle);
  assert.equal(refused.refusal, 'no-lane');
  assert.match(refused.next, /no open lane outside family anthropic on the api chain/);
  const unflagged = decideWith(loadTable(), live, { ...ask, exclude_family: undefined }, noGoogle);
  assert.equal(unflagged.model, 'claude-opus-5-5', 'without the exclusion the same registry serves the Claude model');
});

test('chief verification uses the active floor, admits top escalation and returns a usable correction', () => {
  const env = { HIMMEL_ROUTE_LEDGER: ledgerOf(makeTmpDir('route-chief-')) };
  const verify = (kind, model, effort, instance) => out(helperCli(['--route-line', `ROUTE: ${kind}`, '--model', model, '--effort', effort, '--instance', instance], env));
  for (const kind of ['chief', 'chief-coordination', 'chief-judgement', 'chief-operator']) {
    for (const [model, instance] of [['claude-fable-5-2', 'claudeAgent'], ['gpt-6.2-astra', 'codex_relay']]) {
      const { ok, route } = verify(kind, model, 'high', instance);
      assert.deepEqual([ok, route.class, route.model, route.effort], [true, 'top', model, 'high'], kind);
    }
    const coordination = kind === 'chief-coordination';
    assert.equal(verify(kind, 'sonnet', 'medium', 'claudeAgent').ok, coordination);
    for (const [model, instance] of [['gpt-6.2-sol', 'codex_relay'], ['gemini-4-neon', 'antigravity_worker']]) {
      if (kind === 'chief' && instance === 'antigravity_worker') {
        assert.equal(verify(kind, model, 'high', instance).route.refusal, 'chief-instance', kind);
        continue;
      }
      const medium = verify(kind, model, 'medium', instance);
      assert.equal(medium.ok, coordination, kind);
      if (coordination) assert.equal(medium.route.class, 'standard');
      else assert.equal(verify(kind, medium.route.model, medium.route.effort, instance).ok, true, kind);
      assert.equal(verify(kind, model, 'high', instance).ok, true, kind);
    }
  }
});

test('explicit instance profiles verify against their driver catalog', () => {
  const env = { HIMMEL_ROUTE_LEDGER: ledgerOf(makeTmpDir('route-profile-')) };
  const verify = (instance, model, effort = 'medium') => out(helperCli(['--route-line', 'ROUTE: design', '--model', model, '--effort', effort, '--instance', instance], env));
  for (const instance of ['CODEX_relay', 'antigravity_worker', 'grok', 'xai', 'cursor', 'unmapped']) {
    assert.equal(verify(instance, 'claude-opus-5-6').ok, false, instance);
  }
  assert.equal(verify('antigravity_worker', 'claude-opus-5-5').ok, true, 'the third-party pool serves Opus on the antigravity lane (decision 2123)');
  assert.equal(verify('grok', 'gemini-4-carbon').ok, false);
  assert.equal(verify('claudeAgent', 'gemini-4-carbon').ok, false);
  for (const instance of ['AGY', 'google-antigravity']) {
    const carbon = verify(instance, 'gemini-4-carbon');
    assert.deepEqual([carbon.ok, carbon.route.lane], [true, 'antigravity-t3'], instance);
  }
  assert.equal(verify('openai-codex', 'gpt-6.2-sol', 'high').route.lane, 'codex-t3');
  assert.equal(verify('anthropic', 'claude-opus-5-6').ok, true);
  assert.equal(verify('claude_worker', 'claude-opus-5-6').ok, true);
  assert.equal(verify('anthropic', 'gemini-4-carbon').ok, false);
});

test('named-lane selection and cross-lane verification preserve provider pins and family exclusions', () => {
  const table = loadTable();
  const liveSnap = snap({
    lanes: {
      ...snap().lanes,
      'codex-t3': lane({ models: { 'gpt-6.2-sol': { bank: 'open' } } }),
      'antigravity-t3': lane({ models: { 'gemini-4-neon': { bank: 'open' } } }),
    },
  });
  assert.equal(decideWith(table, liveSnap, { kind: 'build', named_lane: 'codex-t3', provider: 'anthropic' }, REGISTRY).refusal, 'no-lane');
  assert.equal(decideWith(table, { lanes: null }, { kind: 'build', named_lane: 'codex-t3', provider: 'anthropic' }, REGISTRY).refusal, 'no-lane');
  assert.equal(decideWith(table, liveSnap, { kind: 'build', named_lane: 'codex-t3', provider: 'openai-codex' }, REGISTRY).provider, 'openai-codex');
  assert.equal(decideWith(table, liveSnap, { kind: 'build', named_lane: 'native', provider: 'anthropic' }, REGISTRY).provider, 'anthropic');
  const sonnetDownSnap = snap({ lanes: { ...liveSnap.lanes, sonnet: lane({ up: false }), opus: lane({ up: true }) } });
  assert.equal(decideWith(table, sonnetDownSnap, { kind: 'build', named_lane: 'native' }, REGISTRY).refusal, 'no-lane');
  assert.equal(decideWith(table, sonnetDownSnap, { kind: 'build', named_lane: 'native', caller_model: 'claude-sonnet-5-6' }, REGISTRY).refusal, 'no-lane');
  assert.equal(decideWith(table, sonnetDownSnap, { kind: 'design', named_lane: 'native' }, REGISTRY).lane, 'opus');

  const dir = makeTmpDir('route-pin-verify-');
  const env = { HIMMEL_ROUTE_LEDGER: ledgerOf(dir) };
  const brief = join(dir, 'brief.md');
  writeFileSync(brief, '> **Writes:** src/a.js\n> **Route:** v1 build standard high native sonnet\n');

  const pinnedHelper = out(helperCli(['--route-line', 'ROUTE: build', '--provider', 'anthropic', '--instance', 'codex', '--model', 'gpt-6.2-sol', '--effort', 'high'], env));
  assert.equal(pinnedHelper.ok, false);
  assert.equal(pinnedHelper.route.refusal, 'no-reason');

  const pinnedBrief = out(rcli(['verify', '--brief', brief, '--kind', 'build', '--provider', 'anthropic', '--instance', 'codex', '--model', 'gpt-6.2-sol', '--effort', 'high'], env));
  assert.equal(pinnedBrief.ok, false);
  assert.equal(pinnedBrief.route.refusal, 'no-reason');

  const matchingCrossHelper = out(helperCli(['--route-line', 'ROUTE: build', '--provider', 'openai-codex', '--instance', 'codex', '--model', 'gpt-6.2-sol', '--effort', 'high'], env));
  assert.equal(matchingCrossHelper.ok, true);
  assert.equal(matchingCrossHelper.route.provider, 'openai-codex');

  const excludedJudgeBad = out(helperCli(['--route-line', 'ROUTE: judge first trust abc1234', '--exclude-family', 'openai-codex', '--instance', 'codex', '--model', 'gpt-6.2-sol', '--effort', 'high'], env));
  assert.equal(excludedJudgeBad.ok, false);
  assert.equal(excludedJudgeBad.route.refusal, 'no-reason');

  const excludedJudgeCodex = out(helperCli(['--route-line', 'ROUTE: judge first trust abc1234', '--exclude-family', 'anthropic', '--instance', 'codex', '--model', 'gpt-6.2-sol', '--effort', 'high'], env));
  assert.equal(excludedJudgeCodex.ok, true);

  const excludedJudgeAgy = out(helperCli(['--route-line', 'ROUTE: judge first trust abc1234', '--exclude-family', 'anthropic', '--instance', 'antigravity', '--model', 'gemini-4-neon', '--effort', 'high'], env));
  assert.equal(excludedJudgeAgy.ok, false);
  for (const instance of ['antigravity', 'antigravity_worker', 'antigravity_design']) {
    const verdict = out(helperCli(['--route-line', 'ROUTE: judge first trust abc1234', '--instance', instance, '--model', 'gemini-4-carbon', '--effort', 'high'], env));
    assert.equal(verdict.ok, false, instance);
  }
  const ask = { kind: 'judge', phase: 'first', delta_class: 'trust', head: 'abc1234' };
  assert.ok(decide(loadTable(), familySnap(), { ...ask, named_lane: 'antigravity-t3', caller_model: 'gemini-4-carbon' }).refusal);
  assert.notEqual(decide(loadTable(), familySnap(['anthropic']), ask).provider, 'google-antigravity');
});

const FAMILY_LANES = {
  anthropic: ['haiku', 'sonnet', 'opus', 'fable'],
  'openai-codex': ['codex-t3'],
  'google-antigravity': ['antigravity-t3'],
  'grok-harness': ['grok-t3', 'cursor-t3'],
};
const familySnap = (spentFamilies = []) => {
  const spentLanes = new Set(spentFamilies.flatMap((f) => FAMILY_LANES[f]));
  const lanes = { parent: lane(), api: lane(), 'copilot-cli': lane({ up: false }) };
  for (const id of Object.values(FAMILY_LANES).flat()) {
    const bank = spentLanes.has(id) ? 'spent' : 'open';
    const held = REGISTRY.lanes.find((l) => l.id === id);
    lanes[id] = lane({ bank, ...(held.class === 'claude-tier' ? {} : { models: Object.fromEntries(held.models.map((m) => [m.id, { bank }])) }) });
  }
  return snap({ lanes });
};
const FAILOVER_KINDS = ['chief', 'build', 'research', 'extract', 'design', 'chief-coordination'];

test('Claude exhausted routes chief to antigravity-t3 gemini-4-carbon and impl and leaf to the next healthy family', () => {
  const table = loadTable();
  const s = familySnap(['anthropic']);
  const chief = decide(table, s, { kind: 'chief' });
  assert.deepEqual([chief.lane, chief.model, chief.provider], ['antigravity-t3', 'gemini-4-carbon', 'google-antigravity']);
  for (const kind of ['build', 'extract', 'research']) {
    const r = decide(table, s, { kind });
    assert.equal(r.refusal, undefined, `${kind}: ${JSON.stringify(r)}`);
    assert.equal(r.lane, 'antigravity-t3', kind);
    assert.notEqual(r.provider, 'anthropic', kind);
  }
  assert.equal(decide(table, s, { kind: 'extract' }).class, 'leaf');
});

test('the chief chain runs native, then antigravity-t3, codex-t3, grok-t3, as each family is spent', () => {
  const table = loadTable();
  const lead = (spent) => decide(table, familySnap(spent), { kind: 'chief' });
  assert.equal(lead([]).model, 'claude-opus-5-6');
  assert.equal(lead(['anthropic']).model, 'gemini-4-carbon');
  const codex = lead(['anthropic', 'google-antigravity']);
  assert.deepEqual([codex.lane, codex.model], ['codex-t3', 'gpt-6.2-sol']);
  const grok = lead(['anthropic', 'google-antigravity', 'openai-codex']);
  assert.deepEqual([grok.lane, grok.model], ['grok-t3', 'grok-4.7']);
});

test('every single-provider exhaustion still routes every kind to a live family', () => {
  const table = loadTable();
  for (const spent of Object.keys(FAMILY_LANES)) {
    for (const kind of FAILOVER_KINDS) {
      const r = decide(table, familySnap([spent]), { kind });
      assert.equal(r.refusal, undefined, `${spent} exhausted, ${kind}: ${JSON.stringify(r)}`);
      assert.equal(r.bank, 'open', `${spent} exhausted, ${kind} must land on an open bank`);
      assert.notEqual(r.provider, spent, `${spent} exhausted, ${kind} stayed on it`);
    }
  }
});

const COOLING = { anthropic: { cooldown_until: '2026-12-08T12:30:00Z', reason: 'rate-limit' } };
const at = (iso) => Date.parse(iso);

test('an active provider-health cooldown skips the provider and an expired one admits it', () => {
  const table = loadTable();
  const run = (now) => {
    const s = collect({ kind: 'chief', class: 'himmel-code' }, { deps: deps({ providerHealth: COOLING, now, bankExec: () => ALL_OPEN }) });
    const base = familySnap();
    const claude = Object.fromEntries(FAMILY_LANES.anthropic.map((id) => [id, s.lanes[id]]));
    return { s, r: decide(table, { ...base, lanes: { ...base.lanes, ...claude } }, { kind: 'chief' }) };
  };
  const cooling = run(at('2026-12-08T12:00:00Z'));
  assert.equal(cooling.s.lanes.opus.up, false);
  assert.equal(cooling.s.lanes.opus.cooldown, true);
  assert.equal(cooling.r.lane, 'antigravity-t3');
  const expired = run(at('2026-12-08T12:30:01Z'));
  assert.equal(expired.s.lanes.opus.cooldown, undefined);
  assert.equal(expired.r.lane, 'opus');
});

test('a cooldown that names an account ends at the switch to another one', () => {
  const file = join(makeTmpDir('cooldown-account-'), '.claude.json');
  const before = process.env.CLAUDE_ACCOUNT_CONFIG;
  process.env.CLAUDE_ACCOUNT_CONFIG = file;
  const cools = (row) => activeCooldowns({ [row.provider ?? 'anthropic']: { ...COOLING.anthropic, ...row } }, at('2026-12-08T12:00:00Z')).size === 1;
  try {
    assert.equal(cools({ account: '0123456789abcdef' }), true, 'no sign-in to compare with');
    writeFileSync(file, JSON.stringify({ oauthAccount: { accountUuid: 'uuid-cooldown' } }));
    const mine = createHash('sha256').update('uuid-cooldown').digest('hex').slice(0, 16);
    assert.equal(cools({ account: mine }), true, 'the same account');
    assert.equal(cools({ account: '0123456789abcdef' }), false, 'another account');
    assert.equal(cools({}), true, 'no account named');
    assert.equal(cools({ provider: 'openai-codex', account: '0123456789abcdef' }), true, 'another provider');
  } finally {
    if (before === undefined) delete process.env.CLAUDE_ACCOUNT_CONFIG;
    else process.env.CLAUDE_ACCOUNT_CONFIG = before;
  }
});

test('a missing, unreadable or malformed provider-health.json reads as healthy', () => {
  const dir = makeTmpDir('provider-health-');
  assert.deepEqual(readProviderHealth(join(dir, 'absent.json')), {});
  writeFileSync(join(dir, 'bad.json'), '{not json');
  assert.deepEqual(readProviderHealth(join(dir, 'bad.json')), {});
  writeFileSync(join(dir, 'odd.json'), JSON.stringify({ providers: { anthropic: { cooldown_until: 'soon' } } }));
  assert.equal(activeCooldowns(readProviderHealth(join(dir, 'odd.json')), at('2026-12-08T12:00:00Z')).size, 0);
  writeFileSync(join(dir, 'ok.json'), JSON.stringify({ providers: COOLING }));
  assert.deepEqual([...activeCooldowns(readProviderHealth(join(dir, 'ok.json')), at('2026-12-08T12:00:00Z')).keys()], ['anthropic']);
  const s = collect({ kind: 'chief', class: 'himmel-code' }, { deps: deps({ providerHealth: readProviderHealth(join(dir, 'absent.json')), bankExec: () => ALL_OPEN }) });
  assert.equal(s.lanes.opus.up, true);
});

test('table --check-resilience passes on the full table and fails when a slot keeps one vendor family', () => {
  const ok = rcli(['table', '--check-resilience']);
  assert.equal(ok.status, 0, ok.stderr);
  assert.match(ok.stdout, /table resilience: ok/);
  assert.deepEqual(resilienceGaps(loadTable(), REGISTRY), []);

  const dir = makeTmpDir('resilience-');
  let n = 0;
  const broken = (mutate) => {
    const t = loadTable();
    mutate(t);
    const path = join(dir, `table-${n += 1}.json`);
    writeFileSync(path, JSON.stringify(t));
    return { path, table: t };
  };
  const chiefOne = broken((t) => { t.chains.chief.lanes = ['native']; });
  const chiefRun = rcli(['table', '--check-resilience', '--table', chiefOne.path]);
  assert.equal(chiefRun.status, 1);
  assert.match(chiefRun.stderr, /chief chain class deep/);
  const leafOne = broken((t) => { t.chains.impl.lanes = ['native', 'antigravity-t3']; });
  const leafRun = rcli(['table', '--check-resilience', '--table', leafOne.path]);
  assert.equal(leafRun.status, 1);
  assert.match(leafRun.stderr, /capability class leaf/);
  assert.ok(resilienceGaps(leafOne.table, REGISTRY).some((g) => /removing anthropic leaves 1 vendor families/.test(g)));
  const helperOne = broken((t) => { for (const k of Object.keys(t.chains.helper.fallback)) t.chains.helper.fallback[k] = 'explicit-only'; });
  const helperGaps = resilienceGaps(helperOne.table, REGISTRY);
  assert.ok(helperGaps.some((g) => /CR slot cr-judge-standard \(helper\/standard\)/.test(g)), helperGaps.join('\n'));
  assert.ok(helperGaps.some((g) => /CR slot cr-critic-deep \(helper\/deep\)/.test(g)), helperGaps.join('\n'));
  assert.equal(rcli(['table', '--check-resilience', '--table', helperOne.path]).status, 1);
});

test('an Anthropic cooldown also downs the synthetic parent and api entries and probes the Gemini bank', () => {
  const now = at('2026-12-08T12:00:00Z');
  const probes = [];
  const exec = (...a) => { probes.push(a); return ALL_OPEN; };
  const cool = collect({ kind: 'chief', class: 'himmel-code' }, { deps: deps({ providerHealth: COOLING, now, bankExec: exec, apiUp: true }) });
  for (const id of ['parent', 'api']) {
    assert.equal(cool.lanes[id].up, false, id);
    assert.equal(cool.lanes[id].cooldown, true, id);
  }
  const cooledProbes = probes.length;
  assert.ok(cooledProbes > 1, 'a cooling Anthropic provider requests the Gemini bank probe too');
  probes.length = 0;
  const healthy = collect({ kind: 'chief', class: 'himmel-code' }, { deps: deps({ providerHealth: {}, now, bankExec: exec, apiUp: true }) });
  assert.equal(probes.length, 1, 'a healthy native service keeps the single bank probe');
  assert.equal(healthy.lanes.parent.up, true);
  assert.equal(healthy.lanes.api.up, true);
  const expired = collect({ kind: 'chief', class: 'himmel-code' }, { deps: deps({ providerHealth: COOLING, now: at('2026-12-08T12:30:01Z'), bankExec: () => ALL_OPEN, apiUp: true }) });
  assert.equal(expired.lanes.parent.up, true);
});

test('cursor-t3 never ranks standard-class work: its grok-4.7-build-fast is leaf only', () => {
  const table = loadTable();
  const s = familySnap();
  s.session_trust = 'yes';
  for (const kind of ['build', 'research']) {
    const r = decide(table, s, { kind, named_lane: 'cursor-t3' });
    assert.ok(r.refusal || r.lane !== 'cursor-t3', `${kind} routed to ${r.lane}`);
  }
  const m = REGISTRY.lanes.find((l) => l.id === 'cursor-t3').models[0];
  assert.deepEqual(Object.keys(m.class_efforts), ['leaf']);
});

test('a Google cooldown marks down every antigravity lane, including design, creative and chief', () => {
  const GOOGLE = { 'google-antigravity': { cooldown_until: '2026-12-08T12:30:00Z', reason: 'rate-limit' } };
  const s = collect({ kind: 'chief', class: 'himmel-code' }, { deps: deps({ providerHealth: GOOGLE, now: at('2026-12-08T12:00:00Z'), bankExec: () => ALL_OPEN }) });
  for (const id of ['antigravity-t3', 'antigravity-t3-design', 'antigravity-t3-creative', 'antigravity-t3-chief']) {
    assert.equal(s.lanes[id].up, false, id);
    assert.equal(s.lanes[id].cooldown, true, id);
  }
});

test('a live named harness-smoke request reaches copilot-cli through collect (the lane declares its egress provider)', () => {
  const copilot = REGISTRY.lanes.find((l) => l.id === 'copilot-cli');
  assert.equal(copilot.provider, 'copilot-cli');
  const ctx = { ...CLAUDE_ONLY, env: { COPILOT_CLI_LANE_OK: '1' }, installed: { 'copilot-cli': true }, pathHas: (c) => c === 'copilot' };
  const s = collect({ kind: 'harness-smoke', class: 'himmel-code', named_lane: 'copilot-cli' }, { deps: deps({ ctx, providerHealth: {}, bankExec: () => ALL_OPEN }) });
  assert.equal(s.lanes['copilot-cli'].egress, 'allow');
});

test('copilot-cli is refused for impl, chief and think routes and admitted only for harness-smoke', () => {
  const table = loadTable();
  const s = familySnap();
  s.lanes['copilot-cli'] = lane({ up: true });
  for (const kind of ['build', 'chief', 'design', 'research', 'extract']) {
    const r = decide(table, s, { kind, named_lane: 'copilot-cli' });
    assert.ok(['no-lane', 'no-model-for-class'].includes(r.refusal), `${kind}: ${JSON.stringify(r)}`);
    assert.notEqual(decide(table, s, { kind }).lane, 'copilot-cli', kind);
  }
  const smoke = decide(table, s, { kind: 'harness-smoke', named_lane: 'copilot-cli' });
  assert.equal(smoke.refusal, undefined, JSON.stringify(smoke));
  assert.deepEqual([smoke.lane, smoke.model], ['copilot-cli', 'auto']);
  assert.notEqual(decide(table, s, { kind: 'harness-smoke' }).lane, 'copilot-cli', 'never picked unnamed');
});

const ACCT = 'aaaaaaaaaaaaaaaa';
const READING = (value, account = ACCT) => `bank-preflight: fable_spare=${value} left=40.0 reset_in=72h window=fable account=${account} window_binding=fable\n`;
const cleared = () => { const t = clone(REAL); for (const r of t.rows) if (r.when_spare) delete r.pending.when_spare; return t; };
const OPEN_STATUS = ['haiku', 'sonnet', 'opus', 'fable'].map((l) => `${l} funded measured weekly used=1% free=99%\\n`).join('');
const SPENT_STATUS = OPEN_STATUS.replace('fable funded', 'fable spent');

function spareFixture({ reading = 'yes', status = OPEN_STATUS, env = {} } = {}) {
  const dir = makeTmpDir('route-spare-');
  const tablePath = join(dir, 'table.json');
  const readingPath = join(dir, 'reading.txt');
  const ledger = join(dir, 'route-ledger.jsonl');
  writeFileSync(tablePath, JSON.stringify(cleared()));
  writeFileSync(readingPath, READING(reading));
  const bin = shimBin(dir, status === null ? 'exit 1' : `printf '${status.replaceAll('%', '%%')}'`);
  const full = {
    ...process.env, HIMMEL_ROUTE_TABLE: tablePath, ROUTE_SPARE_READING_FILE: readingPath, HIMMEL_ROUTE_LEDGER: ledger,
    HIMMEL_PROVIDER_HEALTH: join(dir, 'no-provider-health.json'), HIMMEL_CLAUDE_LANE: '', PATH: `${bin}:${process.env.PATH}`, ...env,
  };
  const run = (args, more = {}) => spawnSync(process.execPath, [ROUTE, ...args], { encoding: 'utf8', cwd: REPO, env: { ...full, ...more }, timeout: 40000 });
  const start = (args) => new Promise((resolve) => {
    let text = '';
    const child = spawn(process.execPath, [ROUTE, ...args], { cwd: REPO, env: full });
    child.stdout.on('data', (d) => { text += d; });
    child.on('close', () => resolve(JSON.parse(text)));
  });
  const rows = () => (existsSync(ledger) ? readFileSync(ledger, 'utf8').split('\n').filter(Boolean).map((l) => JSON.parse(l)) : []);
  const brief = (name, ...lines) => { const p = join(dir, name); writeFileSync(p, ['# brief', ...lines, ''].join('\n')); return p; };
  const note = (name = 'PROJ-5-N1-leg.md') => legDoc(dir, name, true);
  return { dir, ledger, run, start, rows, brief, note, set: (v, a) => writeFileSync(readingPath, READING(v, a)) };
}

const spareSnap = (t, { trust = 'no', spent = [], ...over } = {}, value = 'yes') => ({ ...fullSnapshot(t, trust, spent), spare: { value, account: ACCT, used: 0 }, lane: 'native', ...over });
const DESIGN = { kind: 'design', ticket: 'PROJ-5', leg: 'N2' };
const FIRST_TRUST = { kind: 'judge', phase: 'first', delta_class: 'trust' };
const LEG_DOC = { 'evidence:/p': { open: true, evidence: 'leg-doc' } };
const HARD = { kind: 'hard-call', step: { authority: 'evidence', pointer: '/p' } };
const design = ['ask', '--kind', 'design', '--ticket', 'PROJ-5', '--leg', 'N2'];
const hardAsk = (doc) => ['ask', '--kind', 'hard-call', '--ticket', 'PROJ-5', '--leg', 'N2', '--authority', `evidence:${doc}`];
const hardVerify = (doc, ...more) => ['verify', '--helper', '--route-line', `ROUTE: hard-call evidence:${doc}`, '--model', 'fable', '--effort', 'high', '--ticket', 'PROJ-5', '--leg', 'N2', ...more];
const picked = (r) => { const a = out(r); return [a.class, a.alias]; };
const workerVerify = (p, model, effort = model === 'fable' ? 'high' : 'medium') => ['verify', '--brief', p, '--kind', 'design', '--model', model, '--effort', effort];

test('collect turns a failed spare read into unknown', () => {
  const failed = [
    { env: { ROUTE_SPARE_READING_FILE: join(makeTmpDir('route-spare-none-'), 'absent') } },
    { env: { ROUTE_SPARE_READING_FILE: join(HERE, 'fixtures/route/table.json') } },
    { env: {}, spawn: () => ({ status: 1, stdout: READING('yes') }) },
  ];
  for (const o of failed) assert.equal(collect({ kind: 'design' }, { lanes: false, table: cleared(), deps: deps(o) }).spare.value, 'unknown');
});

test('HIMMEL_ROUTE_TABLE naming a missing or malformed file refuses, as --table does', () => {
  const f = spareFixture();
  const bad = join(f.dir, 'bad.json');
  writeFileSync(bad, '{ not json');
  for (const path of [join(f.dir, 'absent.json'), bad]) {
    const r = f.run(design, { HIMMEL_ROUTE_TABLE: path });
    assert.equal(r.status, 2, r.stdout);
    assert.equal(r.stdout, '');
  }
});

test('--spare no with the reading yes returns the default', () => {
  const f = spareFixture();
  assert.deepEqual(picked(f.run(design)), ['top', 'fable'], 'control: the reading yes moves it');
  assert.deepEqual(picked(f.run([...design, '--spare', 'no'])), ['deep', 'opus']);
});

test('--spare no never raises an answer', () => {
  const f = spareFixture({ reading: 'no' });
  assert.deepEqual(picked(f.run([...design, '--spare', 'no'])), ['deep', 'opus']);
  assert.equal(f.run([...design, '--spare', 'yes']).status, 2, 'no flag can raise the reading');
});

test('a Route-spare: no brief on the default route passes verify with a fresh yes reading', () => {
  const f = spareFixture();
  const r = f.run(workerVerify(f.brief('b.md', 'Route-spare: no'), 'opus'));
  assert.equal(r.status, 0, r.stdout + r.stderr);
  assert.equal(f.run(workerVerify(f.brief('plain.md'), 'opus')).status, 1, 'control: without the line the route is the spare one');
});

test('a Route-spare: no brief whose model is the spare route is a mismatch', () => {
  const f = spareFixture();
  const r = f.run(workerVerify(f.brief('b.md', '> **Route-spare:** no'), 'fable', 'medium'));
  assert.equal(r.status, 1, r.stdout);
  assert.deepEqual(out(r).differences.map((d) => d.field), ['model']);
});

test('H9 is independent of spare readings and probe stubs', () => {
  const allowed = spareFixture();
  const ok = allowed.run(hardVerify(allowed.note()));
  assert.equal(ok.status, 0, ok.stdout + ok.stderr);
  for (const o of [{ reading: 'no' }, { env: { HIMMEL_CLAUDE_LANE: 'openrouter' } }, { status: SPENT_STATUS }]) {
    const f = spareFixture(o);
    const r = f.run(hardVerify(f.note()));
    assert.equal(r.status, 0, `${JSON.stringify(o)}: ${r.stdout}`);
    assert.equal(out(r).route.refusal, undefined);
  }
});

test('on the helper path an unread bank gives the default', () => {
  const f = spareFixture({ status: null });
  const r = f.run(hardVerify(f.note()));
  assert.equal(r.status, 0, r.stdout);
  assert.equal(out(r).reason_source, 'evidence');
});

test('a design leg on the impl chain routes to class top at high with the reading yes', () => {
  const t = cleared();
  const r = decide(t, spareSnap(t), DESIGN);
  assert.deepEqual([r.rule, r.class, r.effort, r.alias, r.spare?.account], ['W5', 'top', 'high', 'fable', ACCT]);
});

test('the same ask routes to its default with the reading no, and with it unknown', () => {
  const t = cleared();
  for (const value of ['no', 'unknown']) {
    const r = decide(t, spareSnap(t, {}, value), DESIGN);
    assert.deepEqual([r.class, r.alias, r.spare], ['deep', 'opus', undefined], value);
  }
});

test('a plan-writing leg, a closure round and a design thread on the think chain stay on their default with the reading yes', () => {
  const t = cleared();
  for (const ask of [{ kind: 'plan-writing' }, { kind: 'closure-round' }, { ...DESIGN, role: 't3' }]) {
    assert.deepEqual(decide(t, spareSnap(t), ask), decide(t, spareSnap(t, {}, 'no'), ask), JSON.stringify(ask));
  }
});

test('with the reading yes, every real row except W5, H9 and J0 returns the same answer as with it no', () => {
  const t = cleared();
  for (const row of routable(t).filter((r) => !['W5', 'H9', 'J0'].includes(r.id))) {
    const { ask, trust } = factsOf(row);
    assert.deepEqual(decide(t, spareSnap(t, { trust }), ask), decide(t, spareSnap(t, { trust }, 'no'), ask), row.id);
  }
});

test('an api-chain ask with the reading yes stays on its default', () => {
  const f = spareFixture();
  const a = out(f.run(['ask', '--kind', 'judge', '--phase', 'first', '--files', 'scripts/hooks/x.sh', '--api']));
  assert.deepEqual([a.rule, a.class, a.lane, a.spare], ['J1', 'deep', 'api', undefined], JSON.stringify(a));
});

test('with HIMMEL_CLAUDE_LANE set to openrouter or deepseek, the reading yes stays on its default', () => {
  const f = spareFixture();
  for (const HIMMEL_CLAUDE_LANE of ['openrouter', 'deepseek']) {
    assert.deepEqual(picked(f.run(design, { HIMMEL_CLAUDE_LANE })), ['deep', 'opus'], HIMMEL_CLAUDE_LANE);
  }
});

test('with the native bank state spent, the reading yes changes nothing', () => {
  const t = cleared();
  assert.deepEqual(decide(t, spareSnap(t, { spent: ['fable'] }), DESIGN), decide(t, spareSnap(t, { spent: ['fable'] }, 'no'), DESIGN));
});

test('with every pending mark set, the reading yes changes nothing', () => {
  const asks = (row) => [[factsOf(row).ask, { trust: factsOf(row).trust }], [FIRST_TRUST, { trust: 'yes' }], [HARD, { openings: LEG_DOC }]];
  for (const row of routable(REAL)) {
    for (const [ask, over] of asks(row)) {
      assert.deepEqual(decide(REAL, spareSnap(REAL, over), ask), decide(REAL, spareSnap(REAL, over, 'no'), ask), row.id);
    }
  }
});

test('a first judge of a trust-path PR routes to class top with the reading yes', () => {
  const t = cleared();
  const r = decide(t, spareSnap(t, { trust: 'yes' }), FIRST_TRUST);
  assert.deepEqual([r.rule, r.class, r.effort, r.alias], ['J0', 'top', 'high', 'fable']);
});

test('a non-trust first judge and a later-push judge (J2) stay on their default', () => {
  const t = cleared();
  const cases = [
    [{ kind: 'judge', phase: 'first', delta_class: 'non-trust' }, 'no'], [FIRST_TRUST, 'no'],
    [{ kind: 'judge', phase: 're-judge', delta_class: 'finding' }, 'yes'], [{ kind: 'judge', phase: 're-judge', delta_class: 'trust' }, 'yes'],
  ];
  for (const [ask, trust] of cases) {
    assert.deepEqual(decide(t, spareSnap(t, { trust }), ask), decide(t, spareSnap(t, { trust }, 'no'), ask), JSON.stringify(ask));
  }
});

test('a first judge of a trust-path PR with the reading no, and with it unknown, stays on its default', () => {
  const t = cleared();
  for (const value of ['no', 'unknown']) assert.equal(decide(t, spareSnap(t, { trust: 'yes' }, value), FIRST_TRUST).alias, 'opus', value);
});

test('J0 with its mark set does not move', () => {
  assert.equal(REAL.rows.find((r) => r.id === 'J0').pending.when_spare, 'ticket 10505, decision 1121');
  assert.equal(decide(REAL, spareSnap(REAL, { trust: 'yes' }), FIRST_TRUST).alias, 'opus');
});

const hardSnap = (t, value, evidence = 'leg-doc') => spareSnap(t, { openings: { 'evidence:/p': { open: true, evidence } } }, value);

test('a hard call with a leg-doc pointer opens H9 with the reading yes', () => {
  const t = cleared();
  const r = decide(t, hardSnap(t, 'yes'), HARD);
  assert.deepEqual([r.rule, r.alias, r.effort, r.spare?.account], ['H9', 'fable', 'high', undefined]);
});

test('H9 also matches a check or verdict pointer', () => {
  const t = cleared();
  for (const evidence of ['check', 'verdict']) assert.equal(decide(t, hardSnap(t, 'yes', evidence), HARD).refusal, undefined, evidence);
});

test('H9 is still recommended with no or unknown spare', () => {
  const t = cleared();
  for (const value of ['no', 'unknown']) assert.equal(decide(t, hardSnap(t, value), HARD).refusal, undefined, value);
});

test('H9 writes a reason without charging spare and accepts a repeated pointer', () => {
  const f = spareFixture();
  const doc = f.note();
  assert.equal(f.run(hardAsk(doc)).status, 0);
  const asks = f.rows().filter((r) => r.event === 'ask');
  assert.deepEqual([asks.length, asks[0].reason_source, asks[0].spare], [1, 'evidence', undefined]);
  assert.equal(f.run(hardAsk(doc)).status, 0);
});

test('H9\'s pick has no pending authority and accepts a typed Tier line', () => {
  const h9 = REAL.rows.find((r) => r.id === 'H9');
  assert.deepEqual(h9.pending, {});
  const r = decide(REAL, spareSnap(REAL), { kind: 'hard-call', step: { authority: 'tier-line', pointer: 'design: the one hard call' } });
  assert.deepEqual([r.alias, r.spare], ['fable', undefined]);
});

const spareLint = (id, value) => lintOf((t) => { Object.assign(t.rows.find((r) => r.id === id).when_spare, value); });

test('a `when_spare` value is at most class top and effort high', () => {
  assert.deepEqual(lintTable(REAL, INPUTS), []);
  assert.match(spareLint('W5', { effort: 'xhigh' }).join('\n'), /W5 when_spare/);
  assert.match(spareLint('W5', { class: 'beyond' }).join('\n'), /W5 when_spare/);
});

test('a `when_spare` value below its row\'s default fails lint', () => {
  assert.match(spareLint('W5', { class: 'standard' }).join('\n'), /W5 when_spare .*below/);
});

test('I9 fails on a `pending.when_spare` mark with no ask or ticket', () => {
  const broken = clone(REAL);
  broken.rows.find((r) => r.id === 'W5').pending.when_spare = 'later';
  assert.throws(() => INVARIANTS.I9(broken));
  assert.match(lintTable(broken, INPUTS).join('\n'), /W5 when_spare waits on no ask or ticket/);
});

const briefAsk = (p) => [...design, '--brief', p];
const lockOf = (f) => `${f.ledger}.spare.lock`;
const aged = (path, seconds) => { const t = Date.now() / 1000 - seconds; utimesSync(path, t, t); };

test('a spare answer writes a ledger row with a spare field even without `--record`', () => {
  const f = spareFixture();
  const r = f.run(design);
  const [row] = f.rows();
  assert.deepEqual([row.event, row.spare?.account, row.route_id], ['ask', ACCT, out(r).route_id]);
});

test('the same brief asked on no and then on yes leaves a counted spare row', () => {
  const f = spareFixture({ reading: 'no' });
  const p = f.brief('b.md');
  const first = out(f.run([...briefAsk(p), '--record']));
  f.set('yes');
  const second = out(f.run([...briefAsk(p), '--record']));
  assert.notEqual(first.route_id, second.route_id);
  assert.equal(f.rows().filter((r) => r.spare).length, 1);
});

test('a lock left by a crashed ask (dead holder pid, lock aged past 30 seconds) is reclaimed, and two askers reclaiming at once do not both hold it', async () => {
  const f = spareFixture();
  const dead = spawnSync('sh', ['-c', 'echo $$']).stdout.toString().trim();
  mkdirSync(lockOf(f)); writeFileSync(`${lockOf(f)}.pid`, `${dead}\n`); aged(lockOf(f), 60);
  assert.deepEqual(picked(f.run(design)), ['top', 'fable']);
  assert.equal(existsSync(lockOf(f)), false);
  const lock = join(f.dir, 'race.lock');
  const trace = join(f.dir, 'race.trace');
  mkdirSync(lock); aged(lock, 60);
  const lib = join(HERE, '..', '..', 'lib', 'dir-lock.mjs');
  const body = `import { appendFileSync } from 'node:fs'; import { withDirLock } from ${JSON.stringify(lib)};
    withDirLock(${JSON.stringify(lock)}, { waitMs: 20000, crashAfterS: 30 }, () => {
      appendFileSync(${JSON.stringify(trace)}, 'in\\n'); Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 300); appendFileSync(${JSON.stringify(trace)}, 'out\\n'); });`;
  const codes = await Promise.all([1, 2, 3].map(() => new Promise((resolve) => spawn(process.execPath, ['--input-type=module', '-e', body], { stdio: 'inherit' }).on('close', resolve))));
  assert.deepEqual(codes, [0, 0, 0]);
  assert.deepEqual(readFileSync(trace, 'utf8').trim().split('\n'), ['in', 'out', 'in', 'out', 'in', 'out']);
});

test('a held lock past the 5-second wait gives the default, not an error', () => {
  const f = spareFixture();
  mkdirSync(lockOf(f)); writeFileSync(`${lockOf(f)}.pid`, `${process.pid}\n`); aged(lockOf(f), 60);
  const started = Date.now();
  const r = f.run(design);
  assert.equal(r.status, 0, r.stderr);
  assert.deepEqual(picked(r), ['deep', 'opus']);
  assert.ok(Date.now() - started >= 5000, 'it waited the 5 seconds');
  assert.equal(existsSync(lockOf(f)), true, 'a live holder keeps its lock');
});

test('an ask that cannot take the lock in 5 seconds gets the default', () => {
  const f = spareFixture();
  mkdirSync(lockOf(f));
  assert.deepEqual(picked(f.run(design)), ['deep', 'opus']);
  assert.equal(f.rows().filter((r) => r.spare).length, 0);
});

test('an ask then a dispatch verify of the same F3 pointer is allowed', () => {
  const f = spareFixture();
  const doc = f.note();
  assert.equal(f.run(hardAsk(doc)).status, 0);
  const r = f.run(hardVerify(doc, '--tool-use-id', 'toolu_1'));
  assert.equal(r.status, 0, r.stdout + r.stderr);
});

test('a second verify under a different tool-use id logs the same reason', () => {
  const f = spareFixture();
  const doc = f.note();
  assert.equal(f.run(hardAsk(doc)).status, 0);
  assert.equal(f.run(hardVerify(doc, '--tool-use-id', 'toolu_1')).status, 0);
  const r = f.run(hardVerify(doc, '--tool-use-id', 'toolu_2'));
  assert.equal(r.status, 0, r.stdout);
  assert.equal(out(r).reason_source, 'evidence');
});

test('a forged step row has no bearing on the current reason', () => {
  const f = spareFixture();
  const doc = f.note();
  writeFileSync(f.ledger, `${JSON.stringify({ event: 'step', route_id: 'forged000000', authority: 'evidence', pointer_digest: createHash('sha256').update(doc).digest('hex'), key: '' })}\n`);
  const r = f.run(hardVerify(doc, '--tool-use-id', 'toolu_1'));
  assert.equal(r.status, 0, r.stdout);
  assert.equal(out(r).reason_source, 'evidence');
});

test('with the cap at 2, a third spare ask for the same login in 6 hours gets the default, while a re-ask with the same key and the verify of an admitted brief do not count against themselves', () => {
  assert.equal(REAL.spare_cap_6h, 2);
  const f = spareFixture();
  const [a, b, c] = ['a.md', 'b.md', 'c.md'].map((n) => f.brief(n));
  assert.deepEqual(picked(f.run(briefAsk(a))), ['top', 'fable']);
  assert.deepEqual(picked(f.run(briefAsk(b))), ['top', 'fable']);
  const third = out(f.run(briefAsk(c)));
  assert.deepEqual([third.class, third.alias], ['deep', 'opus']);
  assert.match(third.reason, /spare cap reached/);
  assert.deepEqual(picked(f.run(briefAsk(a))), ['top', 'fable'], 're-ask with the same key');
  const admitted = f.run(workerVerify(b, 'fable'));
  assert.equal(admitted.status, 0, admitted.stdout + admitted.stderr);
  f.set('yes', 'bbbbbbbbbbbbbbbb');
  assert.deepEqual(picked(f.run(briefAsk(c))), ['top', 'fable'], 'another login has its own count');
});

test('verify --no-record reads the ledger for the cap and writes nothing', () => {
  const f = spareFixture();
  const args = [...workerVerify(f.brief('b.md'), 'fable'), '--no-record'];
  const first = f.run(args);
  assert.equal(first.status, 0, first.stderr);
  assert.deepEqual(f.rows(), []);
  for (const leg of ['N3', 'N4']) f.run(['ask', '--kind', 'design', '--ticket', 'PROJ-5', '--leg', leg]);
  const before = readFileSync(f.ledger, 'utf8');
  assert.equal(f.run(args).status, 1, 'the cap still applies');
  assert.equal(readFileSync(f.ledger, 'utf8'), before);
});

test('a verify of a spare route with another key over the cap differs', () => {
  const f = spareFixture();
  for (const n of ['a.md', 'b.md']) f.run(briefAsk(f.brief(n)));
  const r = f.run(workerVerify(f.brief('c.md'), 'fable', 'medium'));
  assert.equal(r.status, 1, r.stdout);
  assert.deepEqual(out(r).differences.map((d) => d.field), ['model']);
});

test('two asks at once under the lock admit no more than the cap', async () => {
  const f = spareFixture();
  f.run(briefAsk(f.brief('a.md')));
  const answers = await Promise.all(['b.md', 'c.md', 'd.md'].map((n) => f.start(briefAsk(f.brief(n)))));
  assert.deepEqual(answers.map((a) => a.alias).sort(), ['fable', 'opus', 'opus']);
});

test('a row older than 6 hours does not count', () => {
  const f = spareFixture();
  const old = new Date(Date.now() - 7 * 3600 * 1000).toISOString();
  writeFileSync(f.ledger, ['x', 'y'].map((k) => `${JSON.stringify({ event: 'ask', key: k, key_digest: k, route_id: k, spare: { account: ACCT, at: old } })}\n`).join(''));
  assert.deepEqual(picked(f.run(design)), ['top', 'fable']);
});

test('claude_instances maps every specialized kind to worker profiles, never the bare claudeAgent', () => {
  const map = loadTable().claude_instances;
  for (const kind of ['build', 'implement', 'ship-only-resume', 'proof-run', 'spec', 'design', 'plan-writing', 'docs', 'docs-leg', 'draft', 'judge', 'audit', 'critic-plan', 'critic-spec', 'review', 'closure-round', 'release-manager', 'ui-implement']) {
    assert.ok(map[kind]?.length, `no worker profile for ${kind}`);
    assert.ok(!map[kind].includes('claudeAgent'), `bare claudeAgent listed for ${kind}`);
  }
});

test('table lint refuses a claude_instances row that names no kind or lists the bare claudeAgent', () => {
  const real = loadTable();
  const lint = (claude_instances) => lintTable({ ...real, claude_instances }, lintInputs());
  assert.match(lint({ build: ['claudeAgent'] }).join('\n'), /claude_instances\.build/);
  assert.match(lint({ build: [] }).join('\n'), /claude_instances\.build/);
  assert.match(lint({ nope: ['claudeAgent_auditor'] }).join('\n'), /nope, which has no row/);
});

test('the vault enrichment script has a pending row that keeps its Haiku model and names the lane guide line it conflicts with', () => {
  const row = REAL.rows.find((r) => r.kinds.includes('vault-enrich'));
  assert.ok(row, 'no row for kind vault-enrich');
  assert.equal(row.today.class, 'leaf');
  assert.match(row.pending.class, /ticket 11708/);
  assert.match(row.why, /enrich-chat-notes\.py/);
  assert.match(row.why, /lane-calibration\.md/);
  const guide = readFileSync(join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..', 'docs', 'internals', 'lane-calibration.md'), 'utf8');
  assert.ok(guide.includes('| Trust paths, hooks, judge, vault, PHI | NEVER |'), 'the guide line the row cites is gone');
  const answer = decide(REAL, { trust: 'no', class: 'himmel-code', session_trust: 'no', lanes: null, openings: {} }, { kind: 'vault-enrich' });
  assert.equal(answer.alias, 'haiku');
  assert.equal(answer.model, REAL.alias.haiku);
  assert.ok(answer.pending.class, 'the answer does not show the pending class');
});

test('the enrichment script default Claude model is the one the pending row keeps', () => {
  const src = readFileSync(join(dirname(fileURLToPath(import.meta.url)), '..', '..', 'luna', 'enrich-chat-notes.py'), 'utf8');
  assert.match(src, /DEFAULT_PROVIDER = "claude"/);
  assert.match(src, /"model": "haiku"/, 'the script default is no longer the routed Haiku');
});

for (const [lane, modelClass, older, latest] of [
  ['sonnet', 'standard', 'claude-sonnet-5-5', 'claude-sonnet-5-6'],
  ['opus', 'deep', 'claude-opus-5-5', 'claude-opus-5-6'],
]) {
  test(`the Claude lane serves no ${older}, on any chain or as a judge, and serves ${latest}`, () => {
    for (const [chain, kind] of [['impl', 'build'], ['think', 'spec'], ['chief', 'chief'], ['helper', 'helper'], ['api', 'api'], ['one-shot', 'one-shot']]) {
      const ask = { lane, modelClass, chain, kind, effort: 'medium', named: true };
      assert.ok(resolveModel(REGISTRY, { ...ask, model: older }).refusal, `${older} on ${chain}`);
      assert.ok(!resolveModel(REGISTRY, { ...ask, model: latest }).refusal, `${latest} on ${chain}`);
    }
    for (const provider of ['anthropic', 'claude']) {
      assert.equal(effectiveJudgeClass(provider, older, 'high', REGISTRY), null);
      assert.equal(effectiveJudgeClass(provider, latest, 'high', REGISTRY), modelClass);
    }
  });
}
