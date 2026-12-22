import './lib/hermetic-config.mjs';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { spawnSync } from 'node:child_process';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { makeTmpDir } from '../../lib/test-tmpdir.mjs';
import { BASH_BIN } from './lib/resolve-bash.mjs';

const bankHome = makeTmpDir('verify-banks-');
process.env.CLAUDE_USAGE_CACHE = join(bankHome, 'claude');
process.env.CODEX_USAGE_CACHE = join(bankHome, 'codex');
process.env.HIMMEL_PROVIDER_HEALTH = join(bankHome, 'health');

const HERE = dirname(fileURLToPath(import.meta.url));
const REPO = join(HERE, '..', '..', '..');
const ROUTE = join(HERE, '..', 'route.mjs');
const FIXTURE_PATH = join(HERE, 'fixtures/route/table.json');
const KIT = join(REPO, 'scripts', 'handover', 'chief-kit');
const QUIET = { WORKER_SESSION_JIRA_STATUS: '0' };

const dir = makeTmpDir('route-ledger-');
let counter = 0;
const fresh = () => join(dir, `ledger-${counter++}.jsonl`);
const NO_STATION_POLICY = { HOME: bankHome, HIMMEL_POLICY_FOLLOWS_HOME: '1', HIMMEL_LANE_POLICY_PATH: join(bankHome, 'no-lane-policy.json') };
const run = (ledger, args, env = {}) => spawnSync(process.execPath, [ROUTE, '--table', FIXTURE_PATH, ...args], {
  encoding: 'utf8', cwd: REPO, timeout: 30000, env: { ...process.env, ...NO_STATION_POLICY, HIMMEL_ROUTE_LEDGER: ledger, ...env },
});
const rows = (ledger) => (existsSync(ledger) ? readFileSync(ledger, 'utf8').split('\n').filter(Boolean).map((l) => JSON.parse(l)) : []);
const ofEvent = (ledger, event) => rows(ledger).filter((r) => r.event === event);

function legDoc(name) {
  const doc = join(dir, name);
  writeFileSync(doc, '# leg\n\n## Results (newest at the bottom)\n');
  const r = spawnSync(BASH_BIN, [join(KIT, 'append-results.sh'), doc, 'BLOCKED — returned: the work is above its tier'], { encoding: 'utf8', env: { ...process.env, ...QUIET } });
  assert.equal(r.status, 0, r.stderr);
  return doc;
}

const HEAD = 'a'.repeat(40);
const stepLine = (pointer) => `ROUTE: research +1 evidence:${pointer}`;
const helper = (ledger, line, extra = []) => run(ledger, ['verify', '--helper', '--route-line', line, '--model', 'sonnet', '--effort', 'high', '--ticket', 'PROJ-77', '--leg', 'N2', ...extra]);

test('a refused ask with no --record leaves one refusal row naming the code and the table version', () => {
  const ledger = fresh();
  const r = run(ledger, ['ask', '--no-lanes', '--kind', 'nope']);
  assert.equal(r.status, 3);
  const got = rows(ledger);
  assert.equal(got.length, 1);
  assert.equal(got[0].event, 'refusal');
  assert.equal(got[0].refusal, 'unknown-kind');
  assert.equal(got[0].table_version, 'fixture-1');
  assert.equal(got[0].asked.kind, 'nope');
  assert.ok(Number.isFinite(Date.parse(got[0].time)));
});

test('a tier-line ask logs the supplied reason once', () => {
  const ledger = fresh();
  const r = run(ledger, ['ask', '--no-lanes', '--kind', 'build', '--caller-model', 'opus', '--authority', 'tier-line:design: the work spans several steps']);
  assert.equal(r.status, 0, r.stderr);
  const got = rows(ledger);
  assert.equal(got.length, 1);
  assert.equal(got[0].event, 'ask');
  assert.equal(got[0].reason_source, 'tier-line');
  assert.equal(got[0].reason, 'tier-line:design: the work spans several steps');
  assert.equal(got[0].route_id, JSON.parse(r.stdout).route_id);
  assert.equal(got[0].rule, 'F-W2');
});

test('a plain ask leaves a row only with --record', () => {
  const ledger = fresh();
  assert.equal(run(ledger, ['ask', '--no-lanes', '--kind', 'research']).status, 0);
  assert.equal(rows(ledger).length, 0);
  const r = run(ledger, ['ask', '--no-lanes', '--kind', 'research', '--record']);
  const got = rows(ledger);
  assert.equal(got.length, 1);
  assert.deepEqual([got[0].event, got[0].route_id, got[0].rule, got[0].table_version], ['ask', JSON.parse(r.stdout).route_id, 'F-H3', 'fixture-1']);
});

test('an ask row records the class, provider, effort sent and whether the model was ranked', () => {
  const ledger = fresh();
  assert.equal(run(ledger, ['ask', '--no-lanes', '--kind', 'research', '--record']).status, 0);
  const [row] = rows(ledger);
  assert.deepEqual([row.class, row.provider, row.ranked, row.clamped], ['standard', 'anthropic', true, false]);
  assert.ok(row.effort_sent);
});

test('a bypass row comes from record --bypass', () => {
  const ledger = fresh();
  const r = run(ledger, ['record', '--bypass', '--route-line', 'ROUTE: research', '--caller', 'headed-arm-worker']);
  assert.equal(r.status, 0, r.stderr);
  const got = rows(ledger);
  assert.equal(got.length, 1);
  assert.deepEqual([got[0].event, got[0].asked.kind, got[0].caller], ['bypass', 'research', 'headed-arm-worker']);
  assert.equal(run(ledger, ['record']).status, 2);
});

test('two bypass records whose keys share their first 200 characters are two rows', () => {
  const ledger = fresh();
  const base = `toolu_${'x'.repeat(250)}`;
  for (const tail of ['a', 'b']) assert.equal(run(ledger, ['record', '--bypass', '--route-line', 'ROUTE: research', '--tool-use-id', `${base}${tail}`, '--session', 's1']).status, 0);
  const got = ofEvent(ledger, 'bypass');
  assert.equal(got.length, 2);
  assert.notEqual(got[0].key_digest, got[1].key_digest);
});

test('verify --helper on an allowed plain judge line leaves one ask row carrying both ids', () => {
  const ledger = fresh();
  const r = run(ledger, ['verify', '--helper', '--route-line', `ROUTE: judge first none ${HEAD}`, '--model', 'opus', '--effort', 'high', '--session', 'sess-1', '--tool-use-id', 'toolu_judge1']);
  assert.equal(r.status, 0, r.stdout + r.stderr);
  const got = rows(ledger);
  assert.equal(got.length, 1);
  assert.deepEqual([got[0].event, got[0].session, got[0].tool_use_id, got[0].rule], ['ask', 'sess-1', 'toolu_judge1', 'F-J1']);
  assert.equal(got[0].route_id, JSON.parse(r.stdout).route.route_id);
  assert.equal(got[0].asked.head, HEAD);
  assert.deepEqual([got[0].model, got[0].effort], ['claude-opus-5-6', 'high']);
});

test('a build ask row says whether an estimate came with it, and holds no estimate content', () => {
  const ledger = fresh();
  const record = join(dir, 'estimate.json');
  writeFileSync(record, JSON.stringify({ range: ['XS', 'S'], g1: 'no', sigma: 0.45, mean_seq: 1.5, dod: { passed: true, failed: [] } }));
  run(ledger, ['ask', '--no-lanes', '--kind', 'build', '--estimate', record, '--record']);
  run(ledger, ['ask', '--no-lanes', '--kind', 'build', '--record']);
  const got = ofEvent(ledger, 'ask');
  assert.equal(got.length, 2);
  assert.deepEqual(got.map((r) => r.asked.estimate), ['recorded', undefined]);
});

test('a call the verify refuses leaves one refusal row and no ask row', () => {
  const ledger = fresh();
  const wrong = run(ledger, ['verify', '--helper', '--route-line', `ROUTE: judge first none ${HEAD}`, '--model', 'sonnet', '--effort', 'high', '--session', 's', '--tool-use-id', 'toolu_wrong']);
  assert.equal(wrong.status, 1);
  assert.deepEqual(rows(ledger).map((x) => x.event), ['refusal']);
  assert.deepEqual(rows(ledger)[0].differs, ['model']);
  assert.equal(rows(ledger)[0].refusal, 'no-reason');
  const twin = run(ledger, ['verify', '--helper', '--route-line', `ROUTE: judge first none ${HEAD}`, '--model', 'sonnet', '--effort', 'high', '--reason=the verdict covers a small diff']);
  assert.equal(twin.status, 0);
  assert.deepEqual(rows(ledger).map((r) => r.event), ['refusal', 'deviation']);
});

test('the same step verified twice under one tool_use_id is one row and allowed both times; a new id logs a second decision', () => {
  const ledger = fresh();
  const prev = legDoc('PROJ-77-N1-first-2026-11-28.md');
  const first = helper(ledger, stepLine(prev), ['--tool-use-id', 'toolu_a', '--session', 's1']);
  assert.equal(first.status, 0, first.stdout + first.stderr);
  const again = helper(ledger, stepLine(prev), ['--tool-use-id', 'toolu_a', '--session', 's1']);
  assert.equal(again.status, 0, again.stdout + again.stderr);
  assert.deepEqual(rows(ledger).map((r) => [r.event, r.reason]), [['deviation', 'evidence:' + prev]]);
  const reused = helper(ledger, stepLine(prev), ['--tool-use-id', 'toolu_b', '--session', 's1']);
  assert.equal(reused.status, 0);
  assert.equal(ofEvent(ledger, 'deviation').length, 2);
});

test('a pointer longer than the ledger keeps is truncated and accepted under a new id', () => {
  const ledger = fresh();
  const prev = legDoc(`PROJ-77-N1-${'long'.repeat(40)}-2026-11-28.md`);
  assert.ok(prev.length > 200, 'the pointer is longer than the ledger keeps');
  assert.equal(helper(ledger, stepLine(prev), ['--tool-use-id', 'toolu_a', '--session', 's1']).status, 0);
  assert.equal(ofEvent(ledger, 'deviation')[0].reason.length, 200);
  const reused = helper(ledger, stepLine(prev), ['--tool-use-id', 'toolu_b', '--session', 's1']);
  assert.equal(reused.status, 0, reused.stdout + reused.stderr);
  assert.equal(ofEvent(ledger, 'deviation').length, 2);
  const longId = `toolu_${'x'.repeat(250)}`;
  const other = legDoc('PROJ-77-N1-b-2026-11-28.md');
  assert.equal(helper(ledger, stepLine(other), ['--tool-use-id', longId, '--session', 's1']).status, 0);
  const again = helper(ledger, stepLine(other), ['--tool-use-id', longId, '--session', 's1']);
  assert.equal(again.status, 0, again.stdout + again.stderr);
});

test('two evidence paths that share their first 200 characters are two ledger identities', () => {
  const ledger = fresh();
  const stem = `PROJ-77-N1-${'x'.repeat(Math.max(0, 210 - dir.length))}`;
  const a = legDoc(`${stem}-a-2026-11-28.md`);
  const b = legDoc(`${stem}-b-2026-11-28.md`);
  assert.equal(a.slice(0, 200), b.slice(0, 200));
  assert.equal(helper(ledger, stepLine(a), ['--tool-use-id', 'toolu_a', '--session', 's1']).status, 0);
  const other = helper(ledger, stepLine(b), ['--tool-use-id', 'toolu_b', '--session', 's1']);
  assert.equal(other.status, 0, other.stdout + other.stderr);
  const steps = ofEvent(ledger, 'deviation');
  assert.equal(steps.length, 2);
  assert.notEqual(steps[0].key_digest, steps[1].key_digest);
  const keyA = `toolu_${'x'.repeat(250)}a`;
  const keyB = `toolu_${'x'.repeat(250)}b`;
  const c = legDoc('PROJ-77-N1-c-2026-11-28.md');
  assert.equal(helper(ledger, stepLine(c), ['--tool-use-id', keyA, '--session', 's1']).status, 0);
  assert.equal(helper(ledger, stepLine(c), ['--tool-use-id', keyB, '--session', 's1']).status, 0);
  assert.equal(helper(ledger, 'ROUTE: research', ['--tool-use-id', keyA, '--session', 's1', '--effort', 'medium']).status, 0);
  assert.equal(helper(ledger, 'ROUTE: research', ['--tool-use-id', keyB, '--session', 's1', '--effort', 'medium']).status, 0);
  const asks = ofEvent(ledger, 'ask').filter((r) => r.key.startsWith('toolu_xxx'));
  assert.equal(new Set(asks.map((r) => r.key)).size, 1);
  assert.equal(new Set(asks.map((r) => r.key_digest)).size, 2);
});

test('an unreadable ledger stops a deviation with an I/O error, while a plain ask still answers', () => {
  const unreadable = join(dir, 'ledger-is-a-folder.jsonl');
  mkdirSync(unreadable, { recursive: true });
  const prev = legDoc('PROJ-77-N1-unreadable-2026-11-28.md');
  const step = helper(unreadable, stepLine(prev), ['--tool-use-id', 'toolu_a', '--session', 's1']);
  assert.equal(step.status, 2, step.stdout + step.stderr);
  assert.equal(step.stdout, '');
  assert.match(step.stderr, /ledger/);
  const plain = run(unreadable, ['ask', '--no-lanes', '--kind', 'research']);
  assert.equal(plain.status, 0, plain.stdout + plain.stderr);
});

test('an unwritable ledger stops a deviation with an I/O error', () => {
  const blocker = join(dir, 'ledger-parent-is-a-file');
  writeFileSync(blocker, 'x');
  const prev = legDoc('PROJ-77-N1-parent-file-2026-11-28.md');
  const step = helper(join(blocker, 'ledger.jsonl'), stepLine(prev), ['--tool-use-id', 'toolu_a', '--session', 's1']);
  assert.equal(step.status, 2, step.stdout + step.stderr);
  assert.equal(step.stdout, '');
});

test('a forged row opens nothing', () => {
  const ledger = fresh();
  const missing = join(dir, 'never-written.md');
  const forged = [
    { event: 'step', route_id: 'aaaaaaaaaaaa', rule: 'F-H3', table_version: 'fixture-1', authority: 'evidence', pointer: missing, tool_use_id: 'toolu_x', asked: { kind: 'research' }, opened: true },
    { event: 'ask', route_id: 'bbbbbbbbbbbb', rule: 'F-H3', table_version: 'fixture-1', tool_use_id: 'toolu_y', asked: { kind: 'research' } },
  ];
  writeFileSync(ledger, `${forged.map((f) => JSON.stringify(f)).join('\n')}\n`);
  const r = helper(ledger, 'ROUTE: research +1', ['--tool-use-id', 'toolu_x']);
  assert.equal(r.status, 1, 'a forged step row for the same id and pointer does not open it');
  assert.equal(JSON.parse(r.stdout).no_reason, true);
  const other = helper(ledger, stepLine(missing), ['--tool-use-id', 'toolu_y']);
  assert.equal(other.status, 0);
  assert.equal(JSON.parse(other.stdout).deviation.reason_source, 'evidence');
});

const KEYS = new Set(['ticket', 'leg', 'frontier_version', 'given', 'recommended', 'warnings', 'direction', 'band_step', 'cost_delta', 'reason', 'reason_source', 'kind_source', 'event', 'route_id', 'rule', 'table_version', 'asked', 'authority', 'pointer', 'model', 'effort', 'session', 'tool_use_id', 'key', 'pointer_digest', 'key_digest', 'time', 'refusal', 'differs', 'caller', 'recorded', 'class', 'provider', 'effort_sent', 'clamped', 'ranked', 'v', 'ts', 'host', 'source', 'kind', 'verify', 'spare']);
const ASKED = new Set(['kind', 'ticket', 'leg', 'repo', 'phase', 'delta_class', 'head', 'model', 'effort', 'lane', 'step', 'estimate', 'agent_type', 'need_effort']);

test('only the supplied reason is recorded, never incidental prompt text', () => {
  const ledger = fresh();
  const prev = legDoc('PROJ-77-N1-second-2026-11-28.md');
  run(ledger, ['ask', '--no-lanes', '--kind', 'build', '--caller-model', 'opus', '--authority', 'tier-line:design: PROMPT-TEXT-ONE', '--record']);
  run(ledger, ['ask', '--no-lanes', '--kind', 'nope', '--ticket', 'PROJ-77']);
  run(ledger, ['record', '--bypass', '--route-line', 'ROUTE: research', '--caller', 'x']);
  helper(ledger, stepLine(prev), ['--tool-use-id', 'toolu_p', '--session', 's']);
  helper(ledger, 'ROUTE: research PROMPT-TEXT-TWO', ['--tool-use-id', 'toolu_q', '--session', 's']);
  const text = readFileSync(ledger, 'utf8');
  assert.ok(rows(ledger).length >= 5);
  assert.ok(text.includes('PROMPT-TEXT-ONE'));
  assert.ok(!text.includes('PROMPT-TEXT-TWO'));
  for (const row of rows(ledger)) {
    for (const k of Object.keys(row)) assert.ok(KEYS.has(k), `row field ${k} is not a ledger field`);
    for (const k of ['v', 'ts', 'host', 'source', 'kind']) assert.ok(Object.hasOwn(row, k), `row lacks the envelope field ${k}`);
    for (const k of Object.keys(row.asked ?? {})) assert.ok(ASKED.has(k), `asked field ${k} is not a ledger field`);
    if (Object.hasOwn(row, 'verify')) assert.equal(row.verify, true);
    if (Object.hasOwn(row, 'spare')) {
      assert.deepEqual(Object.keys(row.spare).sort(), ['account', 'at']);
      assert.match(row.spare.account, /^([0-9a-f]{16}|\?)$/);
      assert.ok(!Number.isNaN(Date.parse(row.spare.at)) && new Date(row.spare.at).toISOString() === row.spare.at);
    }
  }
});

test('verify --brief appends an ask row keyed by the brief path, and a regenerated identical brief is not doubled', () => {
  const ledger = fresh();
  const bin = join(dir, 'shim');
  mkdirSync(bin, { recursive: true });
  writeFileSync(join(bin, 'bun'), "#!/bin/sh\nprintf 'sonnet funded measured weekly used=1% free=99%%\\n'\n", { mode: 0o755 });
  const path = join(dir, 'brief-ledger.md');
  writeFileSync(path, '# brief\n> **Writes:** scripts/lanes/a.mjs\n');
  const env = { PATH: `${bin}:${process.env.PATH}` };
  const args = ['verify', '--brief', path, '--kind', 'build', '--model', 'sonnet', '--effort', 'high', '--lane', 'sonnet'];
  assert.equal(run(ledger, args, env).status, 0);
  assert.equal(run(ledger, args, env).status, 0);
  const got = rows(ledger);
  assert.equal(got.length, 1);
  assert.deepEqual([got[0].event, got[0].key.startsWith(path)], ['ask', true]);
  const bad = run(ledger, ['verify', '--brief', path, '--kind', 'build', '--model', 'sonnet', '--effort', 'low', '--lane', 'sonnet'], env);
  assert.equal(bad.status, 1);
  assert.equal(ofEvent(ledger, 'refusal').length, 1);
});

test('with HIMMEL_ROUTE_LEDGER unset the ledger is route-ledger.jsonl in the usage store folder', () => {
  const store = join(dir, 'store');
  const r = run('', ['ask', '--no-lanes', '--kind', 'nope'], { HIMMEL_USAGE_STORE: store });
  assert.equal(r.status, 3);
  assert.equal(rows(join(store, 'route-ledger.jsonl')).length, 1);
});

test('a ledger that cannot be written never changes the answer or the exit code', () => {
  const blocker = join(dir, 'a-file');
  writeFileSync(blocker, 'x');
  const r = run(join(blocker, 'sub', 'ledger.jsonl'), ['ask', '--no-lanes', '--kind', 'research', '--record']);
  assert.equal(r.status, 0);
  assert.equal(JSON.parse(r.stdout).rule, 'F-H3');
  assert.match(r.stderr, /ledger/);
});
