import './lib/hermetic-config.mjs';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, readdirSync, writeFileSync } from 'node:fs';
import { spawnSync } from 'node:child_process';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { TABLE_PATH, classOfModel, decide, loadTable, lintInputs, lintTable, rankedModels, resolveModel, withSites } from '../route.mjs';
import { classTable, mergeLocalOverlay } from '../resolve.mjs';
import { makeTmpDir } from '../../lib/test-tmpdir.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const REPO = join(HERE, '..', '..', '..');
const clone = (v) => JSON.parse(JSON.stringify(v));
const REAL = loadTable();
const REG = JSON.parse(readFileSync(join(HERE, '..', 'lanes.json'), 'utf8'));
const FIXTURE = JSON.parse(readFileSync(join(HERE, 'fixtures/route/table.json'), 'utf8'));
const FIXTURE_LANES = JSON.parse(readFileSync(join(HERE, 'fixtures/route/lanes.json'), 'utf8'));
const INPUTS = lintInputs();
const laneOf = (registry, id) => registry.lanes.find((l) => l.id === id);

const snapshotOf = (registry, { down = [], bank = {} } = {}) => {
  const lanes = { parent: { up: true, bank: 'open', egress: 'allow' }, api: { up: true, bank: 'open', egress: 'allow' } };
  for (const l of registry.lanes) {
    lanes[l.id] = { up: !down.includes(l.id), bank: bank[l.id] ?? 'open', egress: 'allow' };
    if (l.class !== 'claude-tier' && l.models) lanes[l.id].models = Object.fromEntries(l.models.map((m) => [m.id, { bank: bank[l.id] ?? 'open' }]));
  }
  return { trust: 'no', class: 'himmel-code', session_trust: 'no', lanes, openings: {} };
};

test('I1 a rule row names a class, never a vendor model', () => {
  assert.deepEqual(lintTable(REAL, INPUTS), []);
  const broken = clone(REAL);
  broken.rows.find((r) => r.id === 'H3').proposed.model = 'claude-sonnet-5-5';
  assert.match(lintTable(broken, INPUTS).join('\n'), /row H3 names model claude-sonnet-5-5/);
  assert.equal(REAL.class_table, undefined, 'the routing table keeps no class table');
});

test('I2 every model an automatic route returns has a class, a chain and evidence', () => {
  const kinds = [...new Set(REAL.rows.flatMap((r) => r.kinds))];
  let routed = 0;
  for (const kind of kinds) {
    for (const ask of [{ kind, phase: 'first' }, { kind, role: 't3', phase: 'first' }, { kind, api: true, phase: 'first' }]) {
      const r = decide(REAL, snapshotOf(REG), ask, REG);
      if (r.refusal) continue;
      routed++;
      assert.equal(r.ranked, true, `${kind}: ${r.model} is not ranked`);
      assert.ok(r.evidence, `${kind}: ${r.model} has no evidence`);
      assert.ok(r.provider, `${kind}: ${r.model} has no provider`);
      const entry = REG.lanes.flatMap((l) => l.models ?? []).find((m) => m.id === r.model);
      const entryClasses = entry.class_efforts ? Object.keys(entry.class_efforts) : [entry.model_class];
      assert.ok(entryClasses.includes(r.class), `${kind}: ${r.model} does not fill ${r.class}`);
      assert.ok(entry.chains.length, `${kind}: ${r.model} is on no chain`);
    }
  }
  assert.ok(routed > 20, `only ${routed} asks routed`);
});

test('a standard build on native Claude resolves to Sonnet on the anthropic provider', () => {
  const r = decide(REAL, snapshotOf(REG), { kind: 'build', files: [], phase: 'first' }, REG);
  assert.equal(r.class, 'standard');
  assert.deepEqual([r.lane, r.model, r.provider, r.ranked], ['sonnet', 'claude-sonnet-5-6', 'anthropic', true]);
});

test('an extract resolves to Haiku on the helper chain, and the relay row sits on the impl chain where Haiku is ranked', () => {
  const r = decide(REAL, snapshotOf(REG), { kind: 'extract', phase: 'first' }, REG);
  assert.equal(r.class, 'leaf');
  assert.deepEqual([r.lane, r.model], ['parent', 'claude-haiku-5-5']);
  assert.equal(REAL.rows.find((row) => row.id === 'W9').chain, 'impl');
  assert.deepEqual(rankedModels(REG, 'native', 'leaf', 'impl').map((r2) => r2.model.id), ['claude-haiku-5-5']);
  assert.deepEqual(rankedModels(REG, 'native', 'leaf', 'think'), []);
});

test('a deep think route that falls to Antigravity gets the model calibrated for its class and effort (decision 1328, deep at medium)', () => {
  const snap = snapshotOf(REG, { bank: { opus: 'spent', sonnet: 'spent' } });
  const r = decide(REAL, snap, { kind: 'spec', role: 't3', phase: 'first' }, REG);
  assert.equal(r.class, 'deep');
  assert.deepEqual([r.lane, r.model, r.provider, r.ranked], ['antigravity-t3', 'gemini-4-carbon', 'google-antigravity', true]);
  assert.equal(r.evidence, 'decision 1328');
  assert.equal(r.effort_sent, r.effort);
});

test('I3 an automatic route skips a lane with no ranked model, and never takes a neighbouring class', () => {
  const none = clone(FIXTURE_LANES);
  for (const m of laneOf(none, 'ext-a').models) m.model_class = 'none';
  const spent = snapshotOf(none, { bank: { opus: 'spent' } });
  const r = decide(FIXTURE, spent, { kind: 'thinker', role: 't3' }, none);
  assert.notEqual(r.lane, 'ext-a');
  assert.equal(r.lane, 'opus');
  const standardOnly = clone(FIXTURE_LANES);
  laneOf(standardOnly, 'ext-a').models = laneOf(standardOnly, 'ext-a').models.filter((m) => m.model_class === 'standard');
  const noClaude = snapshotOf(standardOnly, { down: ['opus', 'sonnet', 'haiku', 'fable'] });
  assert.equal(decide(FIXTURE, noClaude, { kind: 'thinker', role: 't3' }, standardOnly).refusal, 'no-lane', 'a deep ask is never filled by a standard model');
});

test('I3 a named lane with no ranked model is refused and names the ticket that measures it', () => {
  const unrankedCodex = clone(REG);
  for (const m of laneOf(unrankedCodex, 'codex-t3').models) {
    m.model_class = 'none';
    delete m.class_efforts;
    m.measured_by = 'ticket 4940';
  }
  const r = resolveModel(unrankedCodex, { lane: 'codex-t3', modelClass: 'standard', chain: 'think' });
  assert.equal(r.refusal, 'no-model-for-class');
  assert.match(r.next, /ticket 4940/);
  assert.equal(resolveModel(REG, { lane: 'antigravity-t3', modelClass: 'leaf', chain: 'chief' }).refusal, 'no-model-for-class');
});

test('I4 an effort the model does not accept is clamped down, recorded, and never raised below floor', () => {
  const r = resolveModel(REG, { lane: 'antigravity-t3', modelClass: 'deep', chain: 'think', model: 'gemini-4-carbon', effort: 'xhigh' });
  assert.deepEqual([r.model, r.effort_sent, r.clamped, r.ranked], ['gemini-4-carbon', 'high', true, true]);
  const belowFloor = resolveModel(REG, { lane: 'antigravity-t3', modelClass: 'deep', chain: 'think', model: 'gemini-4-carbon', effort: 'low' });
  assert.equal(belowFloor.refusal, 'no-model-for-class');
  const neonBelowDeep = resolveModel(REG, { lane: 'antigravity-t3', modelClass: 'deep', chain: 'think', model: 'gemini-4-neon', effort: 'medium' });
  assert.equal(neonBelowDeep.refusal, 'no-model-for-class');
  const fine = resolveModel(REG, { lane: 'antigravity-t3', modelClass: 'deep', chain: 'think', model: 'gemini-4-neon', effort: 'xhigh' });
  assert.deepEqual([fine.effort_sent, fine.clamped], ['xhigh', false]);
  const haiku = resolveModel(REG, { lane: 'native', modelClass: 'leaf', chain: 'impl', effort: 'high' });
  assert.deepEqual([haiku.model, haiku.effort_sent, haiku.clamped], ['claude-haiku-5-5', 'medium', true]);
  const knob = resolveModel(FIXTURE_LANES, { lane: 'ext-a', modelClass: 'standard', chain: 'think', effort: 'xhigh' });
  assert.deepEqual([knob.effort_sent, knob.clamped], ['hi', true], 'the sent effort is the lane knob value of the clamped effort');
});

test('I5 a judge of a trust path resolves on the anthropic provider whichever lane is up', () => {
  for (const lane of REG.lanes) {
    const down = REG.lanes.filter((l) => l.id !== lane.id).map((l) => l.id);
    const snap = { ...snapshotOf(REG, { down }), trust: 'yes' };
    const r = decide(REAL, snap, { kind: 'judge', phase: 'first' }, REG);
    assert.equal(r.refusal, undefined, `${lane.id}: ${JSON.stringify(r)}`);
    assert.equal(r.provider, 'anthropic', `with ${lane.id} up the judge ran on ${r.provider}`);
  }
});

test('judge selection uses the actual parent model bank and prefers an unknown eligible bank over a spent one', () => {
  const registry = clone(REG);
  const models = laneOf(registry, 'grok-t3').models;
  models.push({ ...models.find((m) => m.id === 'grok-4.7'), id: 'grok-test-alternate' });
  const snapshot = snapshotOf(registry, { bank: { opus: 'spent' } });
  const judge = (pins) => decide(REAL, snapshot, { kind: 'judge', phase: 'first', delta_class: 'trust', ...pins }, registry);
  assert.equal(judge({ provider: 'anthropic' }).refusal, 'bank-spent');
  assert.equal(judge({ named_lane: 'parent' }).refusal, 'bank-spent');
  assert.equal(judge({ provider: 'google-antigravity' }).refusal, 'no-model-for-class');
  assert.equal(judge({ exclude_family: 'openai-codex' }).provider, 'grok-harness');
  const banks = snapshot.lanes['grok-t3'].models;
  banks['grok-4.7'].bank = 'spent';
  banks['grok-test-alternate'].bank = 'unknown';
  const pick = judge({ provider: 'grok-harness' });
  assert.deepEqual([pick.model, pick.bank], ['grok-test-alternate', 'unknown']);
  banks['grok-test-alternate'].bank = 'spent';
  assert.equal(judge({ provider: 'grok-harness' }).refusal, 'bank-spent');
});

test('route effort reflects both a provider ceiling and an inferred class floor', () => {
  for (const wanted of ['xhigh', null]) {
    const table = clone(REAL);
    const chief = table.rows.find((row) => row.id === 'C1');
    chief.proposed.class = 'top';
    chief.proposed.effort = wanted;
    const route = decide(table, snapshotOf(REG), { kind: 'chief', provider: 'google-antigravity' }, REG);
    assert.deepEqual([route.effort, route.effort_sent, route.clamped], ['high', 'high', wanted === 'xhigh']);
  }
});

test('I6 an unranked model resolves only when its lane is named, and is marked unranked', () => {
  const loose = resolveModel(REG, { lane: 'codex-t3', modelClass: 'standard', chain: 'impl', model: 'gpt-6.1-sol' });
  assert.equal(loose.refusal, 'no-model-for-class');
  const named = resolveModel(REG, { lane: 'codex-t3', modelClass: 'standard', chain: 'impl', model: 'gpt-6.1-sol', effort: 'xhigh', named: true });
  assert.deepEqual([named.provider, named.model, named.ranked, named.evidence, named.effort_sent], ['openai-codex', 'gpt-6.1-sol', false, null, 'xhigh']);
});

test('the lint fails a lane list with a ranked model that has no evidence, no chain, or a chain its lane does not serve', () => {
  const lint = (mutate) => { const reg = clone(REG); mutate(reg); return lintTable(REAL, { ...INPUTS, registry: reg }).join('\n'); };
  assert.match(lint((reg) => { delete laneOf(reg, 'sonnet').models[0].evidence; }), /ranked model claude-sonnet-5-6 on lane sonnet has no evidence/);
  assert.match(lint((reg) => { delete laneOf(reg, 'opus').models[0].chains; }), /ranked model claude-opus-5-6 on lane opus is ranked for no chain/);
  assert.match(lint((reg) => { laneOf(reg, 'antigravity-t3').models[0].chains = ['api']; }), /gemini-4-neon on lane antigravity-t3 is ranked for chain api, but the chain in routing-table.json does not run lane antigravity-t3/);
  assert.match(lint((reg) => { laneOf(reg, 'fable').models[0].model_class = 'none'; }), /row H9 asks for class top on the helper chain, and no ranked Claude model fills it/);
  assert.match(lint((reg) => { laneOf(reg, 'haiku').models[0].id = 'claude-haiku-9'; }), /alias haiku is claude-haiku-5-5, which lane haiku does not list/);
});

test('G1 each lane provider equals the egress provider its harness descriptor holds', () => {
  const dir = join(REPO, 'scripts', 'harnesses');
  let checked = 0;
  for (const file of readdirSync(dir).filter((f) => f.endsWith('.json'))) {
    const d = JSON.parse(readFileSync(join(dir, file), 'utf8'));
    if (!d.lane || !d.egress_provider) continue;
    const lanes = d.lane === 'native' ? REG.lanes.filter((l) => l.class === 'claude-tier') : REG.lanes.filter((l) => l.id === d.lane);
    assert.ok(lanes.length, `${file} names lane ${d.lane}, which lanes.json does not hold`);
    for (const l of lanes) assert.equal(l.provider, d.egress_provider, `${file}: lane ${l.id}`);
    checked++;
  }
  assert.ok(checked >= 3, 'the claude, antigravity and codex descriptors are compared');
});

test('a local overlay cannot change the class, class_efforts, bounds, chains or evidence of a model', () => {
  const local = { lanes: [{ id: 'antigravity-t3', models: [
    { id: 'gemini-4-neon', model_class: 'top', class_efforts: { top: ['low'] }, chains: ['api'], evidence: 'mine' },
    { id: 'gemini-helium', denied_kinds: [] },
    { id: 'mine', model_class: 'top', chains: ['impl'], evidence: 'mine' },
  ] }] };
  const merged = laneOf(mergeLocalOverlay(REG, local), 'antigravity-t3').models;
  const neon = merged.find((m) => m.id === 'gemini-4-neon');
  assert.deepEqual([neon.model_class, neon.chains, neon.evidence], ['deep', ['impl', 'think', 'chief', 'helper'], 'decision 1328']);
  assert.deepEqual(neon.class_efforts, { standard: ['medium', 'high'], deep: ['high', 'xhigh'] });
  const helium = merged.find((m) => m.id === 'gemini-helium');
  assert.ok(helium.denied_kinds.includes('build'));
  const mine = merged.find((m) => m.id === 'mine');
  assert.equal(mine.model_class, undefined);
  assert.equal(rankedModels(mergeLocalOverlay(REG, local), 'antigravity-t3', 'top', 'impl').length, 0);
});

test('the lint reports a chains value that is not a list instead of crashing, and a caller model is classed by the model its alias names', () => {
  const reg = clone(REG);
  laneOf(reg, 'sonnet').models[0].chains = {};
  assert.match(lintTable(REAL, { ...INPUTS, registry: reg }).join('\n'), /ranked model claude-sonnet-5-6 on lane sonnet is ranked for no chain/);
  const second = clone(REG);
  laneOf(second, 'sonnet').models.unshift({ id: 'claude-sonnet-first', model_class: 'deep', chains: ['impl'], evidence: 'x' });
  assert.equal(classOfModel(REAL, 'claude-sonnet-5-6', second), 'standard');
});

test('a local overlay that lists a model by id keeps the efforts the lane list gives it', () => {
  const local = { lanes: [{ id: 'sonnet', models: [{ id: 'claude-sonnet-5-6' }] }] };
  const merged = laneOf(mergeLocalOverlay(REG, local), 'sonnet').models[0];
  assert.deepEqual(merged.efforts, laneOf(REG, 'sonnet').models[0].efforts);
});

test('a named lane never takes a model ranked for another class', () => {
  const other = resolveModel(REG, { lane: 'antigravity-t3', modelClass: 'standard', chain: 'think', model: 'gemini-4-carbon', named: true });
  assert.equal(other.refusal, 'no-model-for-class');
  assert.match(other.next, /gemini-4-carbon is not ranked for standard/);
});

test('the lane guide holds the class table the lane list generates', () => {
  const doc = readFileSync(join(REPO, 'docs', 'internals', 'lane-calibration.md'), 'utf8');
  const held = doc.match(/<!-- class-table:start -->\n([\s\S]*?)\n<!-- class-table:end -->/)?.[1];
  assert.ok(held, 'the marker pair is in the lane guide');
  assert.equal(`${held}\n`, classTable(REG, REAL.classes));
  const changed = clone(REG);
  laneOf(changed, 'antigravity-t3').models[1].model_class = 'none';
  assert.notEqual(`${held}\n`, classTable(changed, REAL.classes));
  const cli = spawnSync(process.execPath, [join(HERE, '..', 'resolve.mjs'), '--class-table'], { encoding: 'utf8', env: { ...process.env, LANES_REGISTRY: join(HERE, '..', 'lanes.json') } });
  assert.equal(cli.status, 0, cli.stderr);
  assert.equal(cli.stdout, classTable(REG, REAL.classes));
});

test('multi-lane role-capability bar: standalone lanes, kind bounds, hooks leaf exclusion, and cross-family judge', () => {
  const snap = snapshotOf(REG);
  const codexBuild = decide(REAL, snap, { kind: 'build', named_lane: 'codex-t3' }, REG);
  assert.deepEqual([codexBuild.lane, codexBuild.model, codexBuild.class], ['codex-t3', 'gpt-6.3-astra', 'standard']);

  const codexUi = decide(REAL, snap, { kind: 'ui-implement', named_lane: 'codex-t3' }, REG);
  assert.deepEqual([codexUi.lane, codexUi.model, codexUi.effort], ['codex-t3', 'gpt-6.1-terra', 'medium']);

  const codexChief = decide(REAL, snap, { kind: 'chief', named_lane: 'codex-t3' }, REG);
  assert.deepEqual([codexChief.lane, codexChief.model, codexChief.class, codexChief.effort], ['codex-t3', 'gpt-6.3-astra', 'deep', 'high']);

  const agyChief = decide(REAL, snap, { kind: 'chief', named_lane: 'antigravity-t3' }, REG);
  assert.deepEqual([agyChief.lane, agyChief.model, agyChief.class, agyChief.effort], ['antigravity-t3', 'gemini-4-carbon', 'deep', 'medium']);

  const agyLeaf = decide(REAL, snap, { kind: 'extract', named_lane: 'antigravity-t3' }, REG);
  assert.deepEqual([agyLeaf.lane, agyLeaf.model, agyLeaf.class, agyLeaf.effort], ['antigravity-t3', 'gemini-helium', 'leaf', 'medium']);

  const hooksLeaf = decide(REAL, snap, { kind: 'extract', files: ['.agents/hooks.json'], named_lane: 'codex-t3' }, REG);
  assert.equal(hooksLeaf.refusal, 'kind-mismatch');

  const spentSnap = snapshotOf(REG, { bank: { 'codex-t3': 'spent' } });
  const spentStandalone = decide(REAL, spentSnap, { kind: 'build', named_lane: 'codex-t3' }, REG);
  assert.equal(spentStandalone.refusal, 'bank-spent');

  const crossJudge = decide(REAL, snap, { kind: 'judge', phase: 'first', delta_class: 'trust', head: 'abc1234', exclude_family: 'anthropic' }, REG);
  assert.notEqual(crossJudge.provider, 'anthropic');
  assert.equal(crossJudge.class, 'deep');
  assert.equal(crossJudge.effort, 'high');
});

test('Decision 2102 calibrates both Codex judges by effort and leaves unratified models out', async () => {
  const { effectiveJudgeClass } = await import('../../lib/judge-calibration.mjs');
  for (const [model, classes] of [
    ['gpt-6.3-astra', [null, 'deep', 'top', null]],
    ['gpt-6.2-sol', [null, 'deep', 'deep', null]],
    ['gpt-6.2-astra', [null, null, null, null]],
  ]) {
    assert.deepEqual(['medium', 'high', 'xhigh', 'max'].map(e => effectiveJudgeClass('codex', model, e, REG)), classes);
  }
  assert.equal(effectiveJudgeClass('antigravity', 'gemini-4-carbon', 'high', REG), 'deep');
  const judge = decide(REAL, snapshotOf(REG), { kind: 'judge', phase: 'first', named_lane: 'codex-t3' }, REG);
  assert.deepEqual([judge.model, judge.effort], ['gpt-6.3-astra', 'high']);
});

test('the current model goes first within its line and lane, and the order of the lanes stays', () => {
  const row = (id) => ({ id, model_class: 'standard', chains: ['impl'], efforts: ['medium'], evidence: 'x' });
  const lane = (id, ...models) => ({ id, class: 'claude-tier', provider: 'anthropic', models: models.map(row) });
  const ids = (...lanes) => rankedModels({ lanes }, 'native', 'standard', 'impl').map((r) => r.model.id);
  assert.deepEqual(ids(lane('sonnet', 'claude-sonnet-5-5'), lane('opus', 'claude-opus-5-6')), ['claude-sonnet-5-5', 'claude-opus-5-6']);
  const [older, current] = ['claude-sonnet-5-5', 'claude-sonnet-5-6'];
  assert.deepEqual(ids(lane('sonnet', older, current)), [current, older]);
});

test('a short name inside a routing table does not count', () => {
  const dir = makeTmpDir('own-alias-');
  const path = join(dir, 'table.json');
  writeFileSync(path, JSON.stringify({ ...JSON.parse(readFileSync(TABLE_PATH, 'utf8')), alias: { opus: 'claude-opus-5-5' } }));
  assert.deepEqual(loadTable(path).alias, loadTable().alias);
});

test('a new default without a lane row is refused, with and without live lane states', () => {
  const reg = structuredClone(REG);
  const opus = reg.lanes.find((l) => l.id === 'opus');
  opus.models = opus.models.filter((m) => m.id !== REAL.alias.opus);
  opus.models.push({ ...REG.lanes.find((l) => l.id === 'opus').models.find((m) => m.id === REAL.alias.opus), id: 'claude-opus-1-0' });
  for (const snap of [null, snapshotOf(REG)]) {
    for (const pin of [{}, { named_lane: 'native' }, ...(snap ? [] : [{ caller_model: 'claude-haiku-5-5' }])]) {
      const ask = { kind: 'telegram-run', ...pin };
      assert.match(JSON.stringify(decide(withSites(REAL), snap, ask, reg)), /has no row on that lane/);
      assert.equal(decide(withSites(REAL), snap, ask, REG).model, REAL.alias.opus);
    }
  }
});

test('a missing row on a Claude lane does not stop another lane that serves the same model', () => {
  const reg = clone(REG);
  const sonnet = laneOf(reg, 'sonnet');
  sonnet.models = sonnet.models.filter((m) => m.id !== REAL.alias.sonnet);
  const shared = laneOf(reg, 'antigravity-t3').models.find((m) => sonnet.models.some((n) => n.id === m.id));
  const ask = { kind: 'build', files: [], phase: 'first', named_lane: 'antigravity-t3' };
  laneOf(reg, 'antigravity-t3').models = [shared];
  const r = decide(REAL, snapshotOf(reg), ask, reg);
  assert.deepEqual([r.lane, r.model], ['antigravity-t3', shared.id]);
});
