// Promise: only a valid reason can lift a recommendation, and no reason lifts bank or egress.
import './lib/hermetic-config.mjs';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdirSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { makeTmpDir } from '../../lib/test-tmpdir.mjs';
import { readLedger, REPO_ROOT } from '../route.mjs';

const root = makeTmpDir('route-reason-');
const ledger = join(root, 'ledger');
const router = fileURLToPath(new URL('../route.mjs', import.meta.url));
const why = 'the review spans two different provider implementations';
const reason = '--reason=' + why;
const caller = ['--caller-model', 'sonnet', '--caller-effort', 'medium'];
const env = { ...process.env, HOME: root, HIMMEL_ROUTE_LEDGER: ledger, HIMMEL_PROVIDER_HEALTH: join(root, 'health'),
  CLAUDE_USAGE_CACHE: join(root, 'claude'), CODEX_USAGE_CACHE: join(root, 'codex'), LUNA_VAULT: join(root, 'vault') };
const run = (args, input = '') => spawnSync(process.execPath, [router, ...args], { encoding: 'utf8', env, input, timeout: 10000 });
let id = 0;
function verify(args, expected, input) {
  const before = readLedger(ledger).length;
  const r = run(['verify', '--tool-use-id', 'case-' + ++id, ...args], input);
  const keep = args.includes('--keep-line');
  const hard = ['bank-spent', 'egress'].includes(expected);
  const status = hard && keep ? 3 : hard || expected === 'no-reason' ? 1 : 0;
  assert.equal(r.status, status, r.stdout + r.stderr);
  const lines = r.stdout.trim().split('\n');
  if (keep) assert.ok(lines.shift().startsWith(hard ? 'keep: refuse ' + expected + ' ' : 'keep: pass'));
  if (keep) assert.equal(lines.length, 1);
  const a = JSON.parse(lines.join('\n'));
  assert.equal(a.ok, status === 0);
  const rows = readLedger(ledger).slice(before);
  assert.equal(rows.length, 1);
  const [row] = rows;
  assert.equal(row.event, status ? 'refusal' : expected);
  if (status) {
    assert.equal(row.refusal, expected);
    assert.ok(!('reason' in row));
    if (hard) assert.equal(a.route.refusal, expected);
    else {
      assert.equal(a.no_reason, true);
      assert.ok(row.differs.length);
    }
  }
  if (expected === 'deviation') {
    assert.equal(row.v, 2);
    assert.equal(a.deviation.reason, row.reason);
    assert.match(r.stderr, /route-deviation:/);
  }
  return { a, row };
}
const helper = (kind, model, effort, ...args) => ['--helper', '--route-line', 'ROUTE: ' + kind, '--model', model, '--effort', effort, ...caller, ...args];
const astra = 'gpt-6.3-astra';
const up = helper('research', 'claude-fable-5-2', 'high');
const cross = helper('research', astra, 'high');
const examples = [
  ['1–2 research', up, 'up'],
  ['3 cross-family', cross, 'up'],
  ['4 audit', helper('audit', 'claude-haiku-5-5', 'high'), 'down'],
  ['5 new model', helper('research', 'gemini-9-zircon', 'high', '--instance', 'antigravity'), 'unknown'],
  ['6 effort', helper('implement', astra, 'xhigh'), 'same-rank'],
];
for (const [label, args, dir] of examples) {
  test(label + ' requires a reason and logs one decision', () => {
    verify(args, 'no-reason');
    const { a, row } = verify([...args, reason], 'deviation');
    assert.equal(row.direction, dir);
    assert.equal(row.caller.band, 'standard');
    assert.equal(row.reason, why);
    assert.equal(row.reason_source, 'REASON');
    if (dir === 'unknown') assert.deepEqual(a.warnings, ['unregistered-model']);
    if (dir === 'same-rank') assert.equal(row.band_step, 0);
    if (dir === 'down') assert.equal(row.band_step, -2);
  });
}

test('7 H9, J1 and self-declared matching calls need no reason', () => {
  verify(helper('hard-call', 'fable', 'high'), 'ask');
  verify(helper('hard-call', 'opus', 'high'), 'no-reason');
  verify(helper('hard-call', 'opus', 'high', reason), 'deviation');
  const legacy = 'tier-line:design: the spec splits two rulings';
  assert.equal(verify(helper('hard-call ' + legacy, 'fable', 'high'), 'ask').row.reason, legacy);
  verify(helper('judge', 'opus', 'high'), 'ask');
  for (const [kind, model] of [['design', 'opus'], ['hard-call', 'fable']]) {
    const { a, row } = verify(helper(kind, model, 'high', '--agent-type', 'Explore'), 'ask');
    assert.ok(a.warnings.includes('self-declared'));
    assert.equal(row.kind_source, 'self-declared');
  }
});

test('a reason lifts converted labels, with the old label preserved in the deny hint', () => {
  for (const [args, label, warning] of [
    [helper('nonexistent', 'sonnet', 'medium'), 'unknown-kind', 'unknown-kind'],
    [['--helper', '--model', 'sonnet'], 'no-route', 'no-route'],
    [['--helper', '--route-line', 'ROUTE: research', '--model', 'sonnet', '--need-effort'], 'no-effort'],
    [helper('judge', 'gemini-4-hydrogen', 'high'), 'kind-mismatch'],
    [helper('research', 'sonnet', 'medium', '--instance', 'new-instance'), 'no-lane', 'unregistered-instance'],
    [helper('research', 'sonnet', 'medium', '--provider', 'new-provider'), 'unknown-provider', 'unknown-provider'],
    [helper('research', 'sonnet', 'medium', '--exclude-family', 'anthropic'), 'kind-mismatch', 'unknown-provider'],
  ]) {
    const { a } = verify(args, 'no-reason');
    assert.ok(a.route.next.endsWith('(' + label + '); add REASON: <why>'), a.route.next);
    const { row } = verify([...args, reason], 'deviation');
    if (warning) assert.ok(row.warnings.includes(warning));
    if (label === 'unknown-kind') assert.equal(row.kind, 'unknown');
  }
});

test('8 and 10b KEEP wins before reading a reason, with and without a keep line', () => {
  for (const flags of [[], ['--keep-line']]) {
    verify([...cross, ...flags, '--class', 'adopter-repo', reason], 'egress');
    verify([...up, ...flags, '--lane', 'codex-t3', '--class', 'adopter-repo', reason], 'egress');
    verify([...cross, ...flags, '--class', 'salus', reason], 'deviation');
    verify([...up, ...flags], 'no-reason');
    writeFileSync(env.CODEX_USAGE_CACHE, JSON.stringify({ capturedAt: new Date().toISOString(),
      limits: [{ usedPercent: 99, windowDurationMins: 10080, resetsAt: new Date(Date.now() + 3600000).toISOString() }] }));
    try { verify([...cross, ...flags, '--class', 'himmel-code', reason], 'bank-spent'); }
    finally { writeFileSync(env.CODEX_USAGE_CACHE, '{}'); }
  }
});

test('9–10 reason grammar, fences, first valid line, stdin and truncation', () => {
  for (const text of ['<why>', 'x x x x x x', 'reason reason reason', 'Not Applicable!', '~~~\nREASON: ' + why + '\n~~~']) {
    verify([...up, '--reason-stdin'], 'no-reason', text.startsWith('~') ? text : 'REASON: ' + text);
  }
  const stdin = verify([...up, '--reason-stdin'], 'deviation', 'REASON: <why>\nREASON: ' + why);
  assert.deepEqual(stdin.a.deviation, verify([...up, reason], 'deviation').a.deviation);
  assert.equal(verify([...up, reason + 'z'.repeat(250)], 'deviation').row.reason.length, 200);
  assert.equal(verify([...up, '--reason-stdin', '--reason-source=ESCALATION'], 'deviation', why).row.reason_source, 'ESCALATION');
});

test('10a unknown provider follows the matrix and the real fence walkup', () => {
  const args = helper('research', 'foo-1', 'high', reason);
  const salus = join(root, 'salus'), bad = join(root, 'bad');
  mkdirSync(salus);
  writeFileSync(join(salus, '.salus'), '');
  mkdirSync(bad);
  writeFileSync(join(bad, '.graphify-corpus'), 'bad-marker');
  const code = verify([...args, '--cwd', REPO_ROOT, '--keep-line'], 'deviation');
  assert.deepEqual(code.a.warnings, ['unregistered-model', 'unknown-family']);
  verify([...args, '--cwd', salus, '--keep-line'], 'egress');
  verify([...args, '--cwd', bad], 'egress');
  for (const tail of [[], ['--cwd', tmpdir()]]) {
    verify([...args, ...tail], 'deviation');
    verify([...args, '--keep-line', ...tail], 'egress');
  }
});

test('10d–e bare judge escalation, explicit inherit and named instance', () => {
  const judge = ['--helper', '--agent-type', 'judge', '--escalation', '--model', 'fable'];
  assert.equal(verify(judge, 'deviation').row.reason_source, 'ESCALATION');
  verify(['--helper', '--escalation', '--model', 'fable'], 'no-reason');
  const args = ['--helper', '--route-line', 'ROUTE: implement', '--class', 'adopter-repo', reason];
  verify(['--keep-line', ...args], 'egress');
  verify(['--keep-line', '--inherit-claude', ...args], 'ask');
  verify(args, 'ask');
  verify(['--keep-line', '--inherit-claude', '--instance', 'codex', ...args], 'egress');
});

test('11 deviations groups, filters and prices only the recorded decisions', () => {
  for (const [, args] of examples) verify([...args, reason, '--ticket', 'PROJ-9'], 'deviation');
  const filtered = run(['deviations', '--ticket', 'PROJ-9', '--by', 'caller', '--up-only', '--json']);
  assert.equal(JSON.parse(filtered.stdout)[0].count, 2);
  const r = run(['deviations', '--since', '1h', '--by', 'given', '--json']);
  assert.equal(r.status, 0, r.stderr);
  const groups = JSON.parse(r.stdout);
  for (const model of ['claude-fable-5-2', astra, 'claude-haiku-5-5', 'gemini-9-zircon']) {
    assert.ok(groups.some((g) => g.group === model && g.reasons.includes(why)), model);
  }
  assert.match(run(['deviations', '--since', '1h']).stdout, /unpriced/);
});

test('12 brief flags, quoted reasons and legacy spellings', () => {
  const brief = join(root, 'brief.md');
  const args = ['--brief', brief, '--kind', 'research', '--model', 'fable', '--effort', 'high'];
  writeFileSync(brief, '~~~\n> **Reason:** ignored fenced example\n> **Route-step:** +1 evidence: ignored fenced example\n~~~\n');
  verify(args, 'no-reason');
  writeFileSync(brief, '~~~md\u2028example\n> **Reason:** ignored unicode example\n~~~\n');
  verify(args, 'no-reason');
  writeFileSync(brief, '> ~~~md\n> **Reason:** ignored quoted example\n\nREASON: ' + why);
  assert.equal(verify(args, 'deviation').row.reason, why);
  writeFileSync(brief, '~~~md\n> ~~~\n> **Reason:** ignored mixed example\n~~~\n');
  verify(args, 'no-reason');
  writeFileSync(brief, '> ~~~md\n> **Reason:** ignored quoted example\n> ~~~\n');
  verify(args, 'no-reason');
  assert.equal(verify([...args, reason], 'deviation').row.reason_source, 'REASON');
  for (const [line, text] of [['> **Reason:** ', why], ['> **Tier:** top — design: ', 'design: ' + why],
    ['> **Effort exception:** high — ', 'effort high: ' + why]]) {
    writeFileSync(brief, line + why);
    assert.equal(verify(args, 'deviation').row.reason, text);
  }
});

test('stating another kind does not lift plan-first for a rejected build estimate', () => {
  const brief = join(root, 'build.md'), record = join(root, 'estimate.json');
  writeFileSync(brief, '> **Route:** v1 research standard medium native sonnet\n> **Effort-record:** ' + record);
  for (const invalid of [false, 0, '']) {
    writeFileSync(record, JSON.stringify(invalid));
    const r = run(['verify', '--brief', brief, '--kind', 'build', '--model', 'sonnet', '--effort', 'medium', reason]);
    assert.equal(r.status, 1, r.stdout + r.stderr);
    assert.equal(JSON.parse(r.stdout).route.refusal, 'plan-first');
  }
});
