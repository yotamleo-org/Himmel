// Promise: a model, effort or reason rule that a file outside the routing table still holds, and that no longer equals the router's answer, turns a case here red.
import './lib/hermetic-config.mjs';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { chmodSync, existsSync, readFileSync, writeFileSync } from 'node:fs';
import { spawnSync } from 'node:child_process';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { makeTmpDir } from '../../lib/test-tmpdir.mjs';
import { BASH_BIN } from './lib/resolve-bash.mjs';
import { reasonProblem } from '../route.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const REPO = join(HERE, '..', '..', '..');
const ROUTE = join(HERE, '..', 'route.mjs');
const KIT = join(REPO, 'scripts', 'handover', 'chief-kit');
const TABLE = JSON.parse(readFileSync(join(HERE, '..', 'routing-table.json'), 'utf8'));
const LANES = JSON.parse(readFileSync(join(HERE, '..', 'lanes.json'), 'utf8')).lanes;
const CLI_EFFORTS = TABLE.efforts.filter((e) => e !== 'persistent');

const home = makeTmpDir('route-copies-');
const ENV = {
  ...process.env, HOME: home, HIMMEL_POLICY_FOLLOWS_HOME: '1', HIMMEL_LANE_POLICY_PATH: join(home, 'no-lane-policy.json'),
  HIMMEL_ROUTE_LEDGER: join(home, 'route-ledger.jsonl'), HIMMEL_PROVIDER_HEALTH: join(home, 'health'),
  CLAUDE_USAGE_CACHE: join(home, 'claude'), CODEX_USAGE_CACHE: join(home, 'codex'),
};
const run = (cmd, args, env = {}) => {
  const r = spawnSync(cmd, args, { encoding: 'utf8', cwd: REPO, timeout: 60000, env: { ...ENV, ...env } });
  assert.equal(r.status, 0, `${args.join(' ')}: ${r.stderr}`);
  return r.stdout;
};
const node = (args, env) => run(process.execPath, args, env);
const ask = (...flags) => JSON.parse(node([ROUTE, 'ask', '--no-lanes', '--kind', ...flags]));

const JUDGE_BRIEF = `
import contextlib, importlib.util, io, json, sys
spec = importlib.util.spec_from_file_location('judge_brief', sys.argv[1])
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
def takes(reason):
    try:
        with contextlib.redirect_stderr(io.StringIO()):
            m.agent_alias({'model': m.DELTA_MODEL, 'model_reason': reason})
        return True
    except SystemExit:
        return False
print(json.dumps({'first': m.model_of({}), 'delta': m.model_of({'delta_class': 'finding'}), 'aliases': m.AGENT_ALIASES,
                  'efforts': list(m.EFFORTS), 'takes': [takes(r) for r in json.loads(sys.argv[2])]}))
`;
const shortest = TABLE.reason_rules.min_reason_chars;
const REASONS = ['alpha beta '.padEnd(shortest, 'x').slice(0, shortest), 'alpha beta gamma delta', 'alpha <why> beta gamma', 'alpha alpha alpha alpha',
  'ab cd ef'.slice(0, shortest - 1), ...TABLE.reason_rules.placeholder_reasons];
const judgeBrief = JSON.parse(run('python3', ['-I', '-c', JUDGE_BRIEF, join(KIT, 'gen-judge-brief.py'), JSON.stringify(REASONS)]));

test('judge model: the judge brief names the model the router gives a first judge and a finding re-judge', () => {
  assert.equal(judgeBrief.first, ask('judge', '--phase', 'first').model);
  assert.equal(judgeBrief.delta, ask('judge', '--phase', 're-judge', '--delta-class', 'finding').model);
});

test('judge model and effort: judge-ladder.sh prints the router answer for every phase and delta class', () => {
  const head = 'a'.repeat(40);
  for (const [phase, delta] of [['first', 'trust'], ['first', 'non-trust'], ['re-judge', 'finding'], ['re-judge', 'trust'], ['re-judge', 'none']]) {
    const want = ask('judge', '--phase', phase, '--delta-class', delta);
    assert.equal(run(BASH_BIN, [join(KIT, 'judge-ladder.sh'), 'route', phase, delta, head]), `ROUTE: judge ${phase} ${delta} ${head}\n${want.rule} ${want.alias} ${want.effort}\n`);
  }
});

test('alias to full id: the judge brief and the graph batch client hold the ids of the table', () => {
  assert.deepEqual(judgeBrief.aliases, Object.fromEntries(Object.entries(TABLE.alias).flatMap(([alias, id]) => [[id, alias], [alias, alias]])));
  const { fable: _unpriced, ...priced } = TABLE.alias;
  assert.deepEqual(JSON.parse(node([join(REPO, 'scripts', 'graphify', 'semantic-batch.mjs'), 'models'])), priced);
});

test('effort names: the judge brief takes the efforts of the table that are CLI levels', () => {
  assert.deepEqual(judgeBrief.efforts, CLI_EFFORTS);
});

test('which models need a reason: the judge brief takes and refuses the reasons the router takes and refuses', () => {
  const want = REASONS.map((r) => reasonProblem(TABLE.reason_rules, r) === null);
  assert.deepEqual(judgeBrief.takes, want);
  assert.deepEqual([want.includes(true), want.includes(false)], [true, true]);
});

test('helper kinds: the table lint holds the agent files to their rows, and the chief doc carries the generated table', () => {
  assert.match(node([ROUTE, 'table', '--lint']), /table lint: ok/);
  const doc = readFileSync(join(REPO, 'docs', 'handover', 'running-a-chief.md'), 'utf8');
  const held = doc.match(/<!-- helper-table:start -->\n([\s\S]*?)<!-- helper-table:end -->/)?.[1];
  assert.equal(held, node([ROUTE, 'table', '--helper-doc']), 'write the table again with: node scripts/lanes/route.mjs table --helper-doc');
});

test('estimate to effort: effort-route.mjs gives the rule and effort the router gives a build with that record', () => {
  for (const range of [['XS', 'S'], ['S', 'M'], ['M', 'L']]) {
    const record = join(home, `estimate-${range.join('-')}.json`);
    writeFileSync(record, JSON.stringify({ range, g1: 'no', sigma: 0.45, mean_seq: 1.5, dod: { passed: true, failed: [] } }));
    const got = JSON.parse(node([join(HERE, '..', 'effort-route.mjs'), record]));
    const want = ask('build', '--estimate', record);
    assert.deepEqual([got.rule, got.effort], [want.rule, want.effort], range.join(' to '));
  }
});

test('relay model: relay-launch.sh prints the model the router gives the relay', () => {
  const bin = join(home, 't3');
  const brief = join(home, 'relay-brief.md');
  writeFileSync(bin, '#!/bin/sh\necho "[]"\n');
  chmodSync(bin, 0o755);
  writeFileSync(brief, 'brief\n');
  const block = run(BASH_BIN, [join(REPO, 'scripts', 't3', 'relay-launch.sh'), '--brief', brief], { T3_SEND_BIN: bin, T3_RELAY_MODEL: '' });
  assert.equal(block.match(/^model: (.*)$/m)?.[1], ask('relay').model);
});

test('tier effort: the bridge row passes the effort lanes.json describes for its tier', () => {
  const row = ask('telegram-run');
  assert.equal(row.effort_sent, LANES.find((l) => l.id === row.alias).effort);
});

test('config writers: the default cadence models equal the rows of the pipeline workers', () => {
  const script = 'process.stdout.write(JSON.stringify(require(process.argv[1]).defaultConfig().luna.cadence.models))';
  const got = JSON.parse(node(['-e', script, join(REPO, 'scripts', 'himmelctl', 'lib', 'luna-config.js')]));
  assert.deepEqual(got, { harvest: ask('pipeline-harvest').model, synthesize: ask('pipeline-synthesize').model, health: ask('pipeline-health').model });
});

const HELD_IN_ANOTHER_SUITE = {
  'default model of a native worker': ['scripts/handover/test-headed-arm.sh', 'scripts/handover/test-headed-arm-signer.sh', 'scripts/handover/test-arm-resume-tier.sh', 'scripts/handover/chief-kit/test-drift-brief.sh', 'scripts/telegram/run.test.ts'],
  'default model of a chief': ['scripts/handover/chief/test-chief.sh', 'scripts/handover/test-arm-resume-tier.sh'],
  'which models need a reason, chief-duty-sweep.sh': ['scripts/handover/chief-kit/test-chief-duty-sweep.sh'],
  'effort names and alias to full id, run.ts': ['scripts/telegram/run.test.ts'],
  'work type to tier map': ['scripts/lanes/tests/fanout-plan.test.mjs'],
  'the retired claudex lane': ['scripts/lanes/tests/no-claudex-lane.test.mjs'],
  'the reviewer overlay adopt.sh writes': ['scripts/test-adopt.sh'],
};
test('the facts held by another suite name suites that exist', () => {
  for (const [fact, suites] of Object.entries(HELD_IN_ANOTHER_SUITE)) {
    for (const suite of suites) assert.ok(existsSync(join(REPO, suite)), `${fact}: ${suite}`);
  }
});
