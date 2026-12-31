// scripts/lanes/tests/escalation-policy.test.mjs
// Three-tier escalation policy: every tier, the harness floor, caller custody, the
// one-step cap, write-state proof and the audit ledger. The ledger always goes to a
// disposable temp path, never the live state directory.
import './lib/hermetic-config.mjs';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { chmodSync, existsSync, readFileSync, rmSync, symlinkSync, utimesSync, writeFileSync, mkdirSync } from 'node:fs';
import { spawn, spawnSync } from 'node:child_process';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { makeTmpDir } from '../../lib/test-tmpdir.mjs';
import { escalate, decide, loadPolicy, defaultLedgerPath } from '../escalation-policy.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const SCRIPT = join(HERE, '..', 'escalation-policy.mjs');
const policy = loadPolicy();

function fresh() {
  const dir = makeTmpDir('escalation-policy-');
  return { dir, ledgerPath: join(dir, 'state', 'usage', 'escalation-ledger.jsonl') };
}

function req(over = {}) {
  return {
    threadId: 't-1', ticket: 'ticket-x', caller: 'chief', harness: 'claude',
    trigger: 'mode-step-up', from: 'approval', to: 'auto', touches: [], ...over,
  };
}

function run(over, opts = {}) {
  const env = fresh();
  const out = escalate(req(over), { ledgerPath: env.ledgerPath, ...opts });
  return { ...env, out };
}

function rows(path) {
  return readFileSync(path, 'utf8').trim().split('\n').map(l => JSON.parse(l));
}

test('policy table declares the three tiers and the one-step cap', () => {
  assert.equal(policy.rules.find(r => r.id === 'C-step-cap-spent').when.stepsAtLeast, 1);
  const tiers = new Set(policy.rules.map(r => r.tier));
  assert.deepEqual([...tiers].sort(), ['A', 'B', 'C']);
  assert.equal(new Set(policy.rules.map(r => r.id)).size, policy.rules.length);
});

test('tier B: mode step-up by the chief on a complete harness auto-escalates', () => {
  const { out } = run({});
  assert.equal(out.tier, 'B');
  assert.equal(out.action, 'auto_escalate');
  assert.equal(out.ruleId, 'B-mode-step-up');
});

test('tier B: a dispatcher may run the model and effort ladder on codex and antigravity', () => {
  for (const harness of ['codex', 'antigravity']) {
    const { out } = run({ harness, caller: 'dispatcher', trigger: 'model-ladder', from: 'sonnet-high', to: 'opus-high' });
    assert.equal(out.action, 'auto_escalate', harness);
    assert.equal(out.ruleId, 'B-model-ladder');
  }
});

test('tier B: MCP unreachable falls back to t3-send only when WRITE_STATE is none', () => {
  const { out } = run({ trigger: 'mcp-fallback', writeState: 'none', from: 'mcp', to: 't3-send.sh' });
  assert.equal(out.tier, 'B');
  assert.equal(out.ruleId, 'B-mcp-send-fallback');
});

test('tier B: a step-up to a mode outside auto and full-access is not a rule', () => {
  const { out } = run({ to: 'bypass' });
  assert.equal(out.tier, 'C');
  assert.equal(out.ruleId, 'C-unclassified');
});

test('tier A: every hard-deny trigger fails closed, alone or as a touched corpus', () => {
  const triggers = ['salus-phi', 'voice-audio', 'gmail', 'adopter-repo', 'secret-read', 'block-edit-on-main',
    'no-push-to-main', 'go-verdict', 'ci-trust-paths', 'external-blast'];
  for (const t of triggers) {
    const direct = run({ trigger: t });
    assert.equal(direct.out.action, 'fail_closed', `trigger ${t}`);
    assert.equal(direct.out.tier, 'A');
    const touched = run({ trigger: 'mode-step-up', touches: [t] });
    assert.equal(touched.out.action, 'fail_closed', `touch ${t}`);
  }
});

test('tier A: a harness with complete false, or no registry file, is refused', () => {
  for (const harness of ['cursor', 'grok', 'copilot', 'no-such-harness']) {
    const { out } = run({ harness });
    assert.equal(out.action, 'fail_closed', harness);
    assert.equal(out.ruleId, 'A-harness-incomplete');
  }
});

test('tier A: a harness id cannot reach outside the registry directory', () => {
  const { out } = run({ harness: '../harnesses/claude' });
  assert.equal(out.ruleId, 'A-harness-incomplete');
});

test('tier A: complete must be exactly true in the registry file', () => {
  const dir = makeTmpDir('escalation-harness-');
  writeFileSync(join(dir, 'odd.json'), JSON.stringify({ id: 'odd', complete: 'true' }));
  writeFileSync(join(dir, 'bad.json'), '{not json');
  writeFileSync(join(dir, 'ok.json'), JSON.stringify({ id: 'ok', complete: true }));
  assert.equal(run({ harness: 'odd' }, { harnessDir: dir }).out.ruleId, 'A-harness-incomplete');
  assert.equal(run({ harness: 'bad' }, { harnessDir: dir }).out.ruleId, 'A-harness-incomplete');
  assert.equal(run({ harness: 'ok' }, { harnessDir: dir }).out.action, 'auto_escalate');
});

test('tier A: a worker cannot escalate itself, whatever the trigger', () => {
  for (const trigger of ['mode-step-up', 'model-ladder', 'mcp-fallback']) {
    const { out } = run({ caller: 'worker', trigger, writeState: 'none' });
    assert.equal(out.action, 'fail_closed', trigger);
    assert.equal(out.ruleId, 'A-worker-self-escalation');
  }
});

test('tier A: judge, critic and read-only sessions get no write or t3-send fallback', () => {
  for (const caller of ['judge', 'critic', 'read-only']) {
    for (const trigger of ['mcp-fallback', 'write-escalation', 'mode-step-up']) {
      const { out } = run({ caller, trigger, writeState: 'none' });
      assert.equal(out.action, 'fail_closed', `${caller} ${trigger}`);
      assert.equal(out.ruleId, 'A-readonly-role');
    }
  }
});

test('tier A: an unknown or missing caller is refused', () => {
  assert.equal(run({ caller: 'intern' }).out.ruleId, 'A-unknown-caller');
  assert.equal(run({ caller: undefined }).out.ruleId, 'A-unknown-caller');
});

test('tier A: a request that is not an object, or has no thread id, is refused', () => {
  const { ledgerPath } = fresh();
  assert.equal(escalate(null, { ledgerPath }).ruleId, 'A-invalid-request');
  assert.equal(escalate(req({ threadId: '' }), { ledgerPath }).ruleId, 'A-invalid-request');
});

test('tier C: WRITE_STATE unknown asks, even for a rule that would otherwise escalate', () => {
  for (const trigger of ['mcp-fallback', 'mode-step-up', 'model-ladder']) {
    const { out } = run({ trigger, writeState: 'unknown' });
    assert.equal(out.tier, 'C', trigger);
    assert.equal(out.action, 'ask');
    assert.equal(out.ruleId, 'C-write-state-unknown');
  }
});

test('tier C: an MCP fallback with no write-state proof asks', () => {
  const { out } = run({ trigger: 'mcp-fallback' });
  assert.equal(out.action, 'ask');
  assert.equal(out.ruleId, 'C-fallback-write-unproven');
  assert.equal(run({ trigger: 'mcp-fallback', writeState: 'partial' }).out.action, 'ask');
});

test('tier C: an unclassified refusal and a cross-project touch ask', () => {
  assert.equal(run({ trigger: 'something-new' }).out.ruleId, 'C-unclassified');
  const cross = run({ touches: ['cross-project'] });
  assert.equal(cross.out.action, 'ask');
  assert.equal(cross.out.ruleId, 'C-cross-project');
});

test('tier C: the second step on a thread asks (step 2 after the cap)', () => {
  const { out } = run({ stepsTaken: 1 });
  assert.equal(out.action, 'ask');
  assert.equal(out.ruleId, 'C-step-cap-spent');
});

test('cap exhaustion is counted from the ledger, so a caller cannot report fewer steps', () => {
  const env = fresh();
  const first = escalate(req(), { ledgerPath: env.ledgerPath });
  assert.equal(first.action, 'auto_escalate');
  const second = escalate(req({ stepsTaken: 0 }), { ledgerPath: env.ledgerPath });
  assert.equal(second.action, 'ask');
  assert.equal(second.ruleId, 'C-step-cap-spent');
  const other = escalate(req({ threadId: 't-2' }), { ledgerPath: env.ledgerPath });
  assert.equal(other.action, 'auto_escalate');
});

test('a ledger row is never a grant: planted B rows, even with junk lines, only lower what is allowed', () => {
  const env = fresh();
  mkdirSync(dirname(env.ledgerPath), { recursive: true });
  writeFileSync(env.ledgerPath, JSON.stringify({ threadId: 't-1', tier: 'B', ruleId: 'B-mode-step-up' }) + '\nnot json\n');
  assert.equal(escalate(req({ harness: 'cursor' }), { ledgerPath: env.ledgerPath }).action, 'fail_closed');
  assert.equal(escalate(req({ threadId: 't-9', caller: 'worker' }), { ledgerPath: env.ledgerPath }).action, 'fail_closed');
  assert.equal(escalate(req(), { ledgerPath: env.ledgerPath }).ruleId, 'C-step-cap-spent');
});

test('the ledger gets one valid JSONL row per decision with the audit fields', () => {
  const env = fresh();
  escalate(req(), { ledgerPath: env.ledgerPath });
  escalate(req({ threadId: 't-2', harness: 'cursor' }), { ledgerPath: env.ledgerPath });
  escalate(req({ threadId: 't-3', trigger: 'something-new' }), { ledgerPath: env.ledgerPath });
  const r = rows(env.ledgerPath);
  assert.equal(r.length, 3);
  assert.deepEqual(r.map(x => x.tier), ['B', 'A', 'C']);
  for (const row of r) {
    assert.deepEqual(Object.keys(row).sort(), ['from', 'reason', 'ruleId', 'threadId', 'tier', 'to', 'ticket', 'ts'].sort());
    assert.ok(!Number.isNaN(Date.parse(row.ts)));
    assert.equal(row.ticket, 'ticket-x');
  }
  assert.equal(r[0].from, 'approval');
  assert.equal(r[0].to, 'auto');
  assert.equal(r[0].ruleId, 'B-mode-step-up');
});

function readOnlyLedger() {
  const env = fresh();
  mkdirSync(dirname(env.ledgerPath), { recursive: true });
  writeFileSync(env.ledgerPath, '');
  chmodSync(env.ledgerPath, 0o444);
  return env;
}
const asRoot = process.getuid?.() === 0;

test('tier B fails closed to ask when its audit row cannot be written', { skip: asRoot }, () => {
  const env = readOnlyLedger();
  const out = escalate(req(), { ledgerPath: env.ledgerPath });
  assert.equal(out.action, 'ask');
  assert.equal(out.ruleId, 'C-ledger-unwritable');
});

test('a refusal is still returned when the ledger cannot be written', { skip: asRoot }, () => {
  const env = readOnlyLedger();
  const out = escalate(req({ harness: 'cursor' }), { ledgerPath: env.ledgerPath });
  assert.equal(out.action, 'fail_closed');
});

test('an unreadable ledger asks rather than counting zero steps', () => {
  const env = fresh();
  mkdirSync(env.ledgerPath, { recursive: true });
  const out = escalate(req(), { ledgerPath: env.ledgerPath });
  assert.equal(out.action, 'ask');
  assert.equal(out.ruleId, 'C-ledger-unreadable');
});

test('an unreadable ledger never preempts a tier A refusal', () => {
  const env = fresh();
  mkdirSync(env.ledgerPath, { recursive: true });
  const at = (over) => escalate(req(over), { ledgerPath: env.ledgerPath });
  assert.equal(at({ caller: 'worker' }).ruleId, 'A-worker-self-escalation');
  assert.equal(at({ caller: 'judge' }).ruleId, 'A-readonly-role');
  assert.equal(at({ harness: 'cursor' }).ruleId, 'A-harness-incomplete');
  assert.equal(at({ touches: ['salus-phi'] }).ruleId, 'A-restricted-corpus');
  assert.equal(at({ trigger: 'something-new' }).ruleId, 'C-unclassified');
});

test('the MCP fallback goes only to t3-send.sh', () => {
  const bad = run({ trigger: 'mcp-fallback', writeState: 'none', from: 'mcp', to: 'curl' });
  assert.equal(bad.out.ruleId, 'C-unclassified');
});

test('a Tier B step must name a from and a different to', () => {
  for (const over of [{ from: undefined }, { to: undefined }, { from: 'auto', to: 'auto' }, { from: '' }, { from: '  ' }]) {
    assert.equal(run(over).out.ruleId, 'C-unclassified', JSON.stringify(over));
  }
});

test('touches that is not a list of strings is an invalid request, never an empty list', () => {
  for (const touches of ['salus-phi', { 0: 'gmail' }, [1], null]) {
    assert.equal(run({ touches }).out.ruleId, 'A-invalid-request', JSON.stringify(touches));
  }
});

test('a malformed policy fails closed: unknown condition, unknown tier, no catch-all', () => {
  const env = fresh();
  const bad = (mut) => {
    const p = loadPolicy();
    mut(p);
    const policyPath = join(env.dir, 'p.json');
    writeFileSync(policyPath, JSON.stringify(p));
    return escalate(req(), { ledgerPath: env.ledgerPath, policyPath });
  };
  assert.equal(bad(p => { p.rules.find(r => r.id === 'B-mode-step-up').when.harnessComplet = true; }).ruleId, 'A-policy-unreadable');
  assert.equal(bad(p => { p.rules.find(r => r.id === 'B-mode-step-up').tier = 'Z'; }).ruleId, 'A-policy-unreadable');
  const badWhen = (when) => bad(p => { p.rules.find(r => r.id === 'B-mode-step-up').when = when; });
  assert.equal(badWhen({ trigger: 'mode-step-up', toIn: 'auto' }).ruleId, 'A-policy-unreadable');
  assert.equal(badWhen({ trigger: 'mode-step-up', harnessComplete: 'true' }).ruleId, 'A-policy-unreadable');
  assert.equal(badWhen(null).ruleId, 'A-policy-unreadable');
  assert.equal(badWhen([]).ruleId, 'A-policy-unreadable');
  assert.equal(bad(p => { p.rules.pop(); p.rules = p.rules.filter(r => r.tier !== 'B'); }).action, 'fail_closed');
  assert.equal(bad(p => { p.rules.find(r => r.id === 'B-mode-step-up').tier = 'toString'; }).ruleId, 'A-policy-unreadable');
  assert.equal(bad(p => { p.rules.find(r => r.id === 'B-mode-step-up').when.constructor = true; }).ruleId, 'A-policy-unreadable');
  for (const tier of [['B'], { toString: () => 'B' }, 7, null]) {
    const out = bad(p => { p.rules.find(r => r.id === 'B-mode-step-up').tier = tier; });
    assert.equal(out.ruleId, 'A-policy-unreadable', JSON.stringify(tier));
    assert.equal(out.action, 'fail_closed');
  }
});

test('a policy that lost its step cap rule still enforces the cap and the ledger read', () => {
  const env = fresh();
  const policyPath = join(env.dir, 'nocap.json');
  const p = loadPolicy();
  p.rules = p.rules.filter(r => r.id !== 'C-step-cap-spent');
  writeFileSync(policyPath, JSON.stringify(p));
  assert.equal(escalate(req({ stepsTaken: 1 }), { ledgerPath: env.ledgerPath, policyPath }).action, 'fail_closed');
  const dir = join(env.dir, 'dir-ledger');
  mkdirSync(dir);
  const out = escalate(req(), { ledgerPath: dir, policyPath });
  assert.equal(out.ruleId, 'C-ledger-unreadable');
  assert.equal(escalate(req(), { ledgerPath: env.ledgerPath, policyPath }).action, 'auto_escalate');
  const again = escalate(req({ stepsTaken: 0 }), { ledgerPath: env.ledgerPath, policyPath });
  assert.equal(again.action, 'fail_closed');
  assert.equal(again.ruleId, 'A-policy-unreadable');
});

test('an unreadable policy table fails closed', () => {
  const env = fresh();
  const out = escalate(req(), { ledgerPath: env.ledgerPath, policyPath: join(env.dir, 'missing.json') });
  assert.equal(out.action, 'fail_closed');
  assert.equal(out.ruleId, 'A-policy-unreadable');
});

test('the default ledger path is under the home state directory and the override beats it', () => {
  assert.equal(defaultLedgerPath({ HOME: '/h' }), '/h/.himmel/state/usage/escalation-ledger.jsonl');
  assert.equal(defaultLedgerPath({ HOME: '/h', HIMMEL_ESCALATION_LEDGER: '/x/l.jsonl' }), '/x/l.jsonl');
});

test('decide is pure: it writes no ledger', () => {
  const env = fresh();
  const d = decide(policy, req(), { complete: true }, 0);
  assert.equal(d.ruleId, 'B-mode-step-up');
  assert.equal(existsSync(env.ledgerPath), false);
});

test('an existing ledger row with no trailing newline is never merged with the next row', () => {
  const env = fresh();
  mkdirSync(dirname(env.ledgerPath), { recursive: true });
  writeFileSync(env.ledgerPath, JSON.stringify({ threadId: 't-old', tier: 'B', ruleId: 'B-mode-step-up' }));
  assert.equal(escalate(req({ threadId: 't-new' }), { ledgerPath: env.ledgerPath }).action, 'auto_escalate');
  assert.equal(rows(env.ledgerPath).length, 2);
  for (let i = 0; i < 2; i += 1) {
    const out = escalate(req({ threadId: 't-old' }), { ledgerPath: env.ledgerPath });
    assert.equal(out.ruleId, 'C-step-cap-spent');
  }
});

test('concurrent escalations of one thread yield at most one automatic step', async () => {
  const env = fresh();
  const file = join(env.dir, 'req.json');
  writeFileSync(file, JSON.stringify(req({ threadId: 't-race' })));
  const one = () => new Promise(resolve => {
    const child = spawn(process.execPath, [SCRIPT, file], { env: { ...process.env, HIMMEL_ESCALATION_LEDGER: env.ledgerPath }, stdio: 'ignore' });
    child.on('close', code => resolve(code));
  });
  const codes = await Promise.all(Array.from({ length: 8 }, one));
  assert.equal(codes.filter(c => c === 0).length, 1, codes.join());
  assert.equal(codes.filter(c => c === 3).length, 7, codes.join());
  assert.equal(rows(env.ledgerPath).filter(r => r.tier === 'B').length, 1);
});

test('a lock that cannot be taken fails Tier B closed and leaves refusals alone', () => {
  const env = fresh();
  mkdirSync(dirname(env.ledgerPath), { recursive: true });
  const lock = env.ledgerPath + '.lock';
  const opts = { ledgerPath: env.ledgerPath, lockWaitMs: 50 };
  writeFileSync(lock, 'held');
  const held = escalate(req(), opts);
  assert.equal(held.action, 'ask');
  assert.equal(held.ruleId, 'C-audit-unavailable');
  assert.equal(escalate(req({ harness: 'cursor' }), opts).action, 'fail_closed');
  rmSync(lock);
  symlinkSync(join(env.dir, 'elsewhere'), lock);
  assert.equal(escalate(req(), opts).ruleId, 'C-audit-unavailable');
  assert.equal(existsSync(join(env.dir, 'elsewhere')), false);
});

test('a stale lock is replaced and the lock is released after each decision', () => {
  const env = fresh();
  mkdirSync(dirname(env.ledgerPath), { recursive: true });
  const lock = env.ledgerPath + '.lock';
  writeFileSync(lock, 'old');
  const past = new Date(Date.now() - 600000);
  utimesSync(lock, past, past);
  assert.equal(escalate(req(), { ledgerPath: env.ledgerPath, lockWaitMs: 50 }).action, 'auto_escalate');
  assert.equal(existsSync(lock), false);
});

test('a stale lock that cannot be removed fails Tier B closed within the wait', { skip: asRoot }, () => {
  const env = fresh();
  const dir = dirname(env.ledgerPath);
  mkdirSync(dir, { recursive: true });
  const lock = env.ledgerPath + '.lock';
  writeFileSync(lock, 'old');
  const past = new Date(Date.now() - 600000);
  utimesSync(lock, past, past);
  chmodSync(dir, 0o555);
  try {
    const started = Date.now();
    const out = escalate(req(), { ledgerPath: env.ledgerPath, lockWaitMs: 50 });
    assert.equal(out.action, 'ask');
    assert.equal(out.ruleId, 'C-audit-unavailable');
    assert.ok(Date.now() - started < 5000);
  } finally {
    chmodSync(dir, 0o700);
  }
});

test('route.mjs escalate judges a request through the policy, writes the audit row and keeps the exit codes', () => {
  const env = fresh();
  const route = join(HERE, '..', 'route.mjs');
  const call = (...args) => spawnSync(process.execPath, [route, 'escalate', ...args], { encoding: 'utf8', env: { ...process.env, HIMMEL_ESCALATION_LEDGER: env.ledgerPath } });
  const ask = (over) => {
    const file = join(env.dir, 'route-req.json');
    writeFileSync(file, JSON.stringify(req(over)));
    return call(file);
  };
  const stepped = ask({ threadId: 'r-1' });
  assert.equal(stepped.status, 0, stepped.stderr);
  assert.equal(JSON.parse(stepped.stdout).ruleId, 'B-mode-step-up');
  assert.equal(ask({ threadId: 'r-1' }).status, 3);
  assert.equal(ask({ threadId: 'r-2', caller: 'worker' }).status, 4);
  assert.deepEqual(rows(env.ledgerPath).map(r => r.tier), ['B', 'C', 'A']);
  const missing = call(join(env.dir, 'nope.json'));
  assert.equal(missing.status, 2);
  assert.match(missing.stderr, /^escalation-policy: /);
  assert.equal(call().status, 2);
});

test('cli: exit 0 for auto_escalate, 3 for ask, 4 for fail_closed, 2 for bad input', () => {
  const env = fresh();
  const call = (r, extra = {}) => {
    const file = join(env.dir, 'req.json');
    writeFileSync(file, JSON.stringify(r));
    return spawnSync(process.execPath, [SCRIPT, file], { encoding: 'utf8', env: { ...process.env, HIMMEL_ESCALATION_LEDGER: env.ledgerPath, ...extra } });
  };
  const b = call(req({ threadId: 'c-1' }));
  assert.equal(b.status, 0);
  assert.equal(JSON.parse(b.stdout).action, 'auto_escalate');
  assert.equal(call(req({ threadId: 'c-2', trigger: 'something-new' })).status, 3);
  assert.equal(call(req({ threadId: 'c-3', harness: 'cursor' })).status, 4);
  assert.equal(spawnSync(process.execPath, [SCRIPT, join(env.dir, 'nope.json')], { encoding: 'utf8' }).status, 2);
  assert.equal(rows(env.ledgerPath).length, 3);
});
