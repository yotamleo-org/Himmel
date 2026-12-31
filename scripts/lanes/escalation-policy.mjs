// scripts/lanes/escalation-policy.mjs
// Evaluates one escalation request against scripts/lanes/escalation-policy.json
// (first matching rule wins) and appends the decision to the audit ledger.
import { appendFileSync, closeSync, fstatSync, lstatSync, mkdirSync, openSync, readFileSync, readSync, unlinkSync } from 'node:fs';
import { homedir } from 'node:os';
import { basename, dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const POLICY_PATH = join(HERE, 'escalation-policy.json');
const HARNESS_DIR = join(HERE, '..', 'harnesses');

export function loadPolicy(path = POLICY_PATH) {
  return JSON.parse(readFileSync(path, 'utf8'));
}

export function defaultLedgerPath(env = process.env) {
  return env.HIMMEL_ESCALATION_LEDGER || join(env.HOME || homedir(), '.himmel', 'state', 'usage', 'escalation-ledger.jsonl');
}

function harnessComplete(id, dir) {
  if (typeof id !== 'string' || !/^[a-z0-9][a-z0-9_-]*$/.test(id)) return false;
  try {
    return JSON.parse(readFileSync(join(dir, `${id}.json`), 'utf8')).complete === true;
  } catch {
    return false;
  }
}

function callerClass(policy, caller) {
  for (const [cls, names] of Object.entries(policy.callers)) if (names.includes(caller)) return cls;
  return 'unknown';
}

const ACTIONS = { A: 'fail_closed', B: 'auto_escalate', C: 'ask' };
const CONDITIONS = {
  callerClass: 'string', harnessComplete: 'boolean', anyTag: 'array', trigger: 'string', triggerIn: 'array',
  toIn: 'array', writeState: 'array', writeStateNot: 'array', stepsAtLeast: 'number', stepNamed: 'boolean',
};
const typeOk = (v, type) => (type === 'array' ? Array.isArray(v) && v.every(x => typeof x === 'string') : typeof v === type);

function matches(when, ctx) {
  if (when === null || typeof when !== 'object' || Array.isArray(when)) throw new Error('rule has no when object');
  for (const [key, value] of Object.entries(when)) if (!Object.hasOwn(CONDITIONS, key) || !typeOk(value, CONDITIONS[key])) throw new Error(`bad condition ${key}`);
  const has = (k) => when[k] !== undefined;
  if (has('stepNamed') && ctx.stepNamed !== when.stepNamed) return false;
  if (has('callerClass') && ctx.callerClass !== when.callerClass) return false;
  if (has('harnessComplete') && ctx.harnessComplete !== when.harnessComplete) return false;
  if (has('anyTag') && !when.anyTag.some(t => ctx.tags.includes(t))) return false;
  if (has('trigger') && ctx.trigger !== when.trigger) return false;
  if (has('triggerIn') && !when.triggerIn.includes(ctx.trigger)) return false;
  if (has('toIn') && !when.toIn.includes(ctx.to)) return false;
  if (has('writeState') && !when.writeState.includes(ctx.writeState)) return false;
  if (has('writeStateNot') && when.writeStateNot.includes(ctx.writeState)) return false;
  if (has('stepsAtLeast') && ctx.steps() < when.stepsAtLeast) return false;
  return true;
}

export function decide(policy, request, harness, stepCount) {
  const steps = typeof stepCount === 'function' ? stepCount : () => stepCount;
  const touches = request.touches ?? [];
  const named = (v) => typeof v === 'string' && v.trim() !== '';
  const ctx = {
    stepNamed: named(request.from) && named(request.to) && request.from !== request.to,
    callerClass: callerClass(policy, request.caller),
    harnessComplete: harness.complete === true,
    tags: [request.trigger, ...touches],
    trigger: request.trigger,
    to: request.to,
    writeState: request.writeState,
    steps,
  };
  const rule = policy.rules.find(r => matches(r.when, ctx));
  if (!rule || typeof rule.tier !== 'string' || !Object.hasOwn(ACTIONS, rule.tier)) throw new Error('policy has no valid action');
  if (rule.tier === 'B' && steps() >= 1) throw new Error('policy has no step cap rule');
  return { tier: rule.tier, action: ACTIONS[rule.tier], ruleId: rule.id, reason: rule.reason };
}

function stepsUsed(request, ledgerPath) {
  let n = Number.isInteger(request.stepsTaken) && request.stepsTaken > 0 ? request.stepsTaken : 0;
  let text = '';
  try {
    text = readFileSync(ledgerPath, 'utf8');
  } catch (e) {
    if (e.code === 'ENOENT') return n;
    throw Object.assign(new Error('ledger unreadable'), { ledger: true });
  }
  let rows = 0;
  for (const line of text.split('\n')) {
    try {
      const row = JSON.parse(line);
      if (row.tier === 'B' && row.threadId === request.threadId) rows += 1;
    } catch {
    }
  }
  return Math.max(n, rows);
}

const LOCK_STALE_MS = 30000;
const sleep = (ms) => Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);

function acquireLock(lockPath, waitMs) {
  mkdirSync(dirname(lockPath), { recursive: true });
  const deadline = Date.now() + waitMs;
  for (;;) {
    try {
      closeSync(openSync(lockPath, 'wx'));
      return () => {
        try { unlinkSync(lockPath); } catch {
        }
      };
    } catch (e) {
      if (e.code !== 'EEXIST') return null;
    }
    if (Date.now() >= deadline) return null;
    let st;
    try { st = lstatSync(lockPath); } catch { continue; }
    if (!st.isFile()) return null;
    if (Date.now() - st.mtimeMs > LOCK_STALE_MS) {
      try {
        unlinkSync(lockPath);
      } catch (e) {
        if (e.code !== 'ENOENT') return null;
      }
      continue;
    }
    sleep(10);
  }
}

function endsWithNewline(ledgerPath) {
  let fd;
  try {
    fd = openSync(ledgerPath, 'r');
  } catch (e) {
    if (e.code === 'ENOENT') return true;
    throw e;
  }
  try {
    const size = fstatSync(fd).size;
    if (size === 0) return true;
    const b = Buffer.alloc(1);
    readSync(fd, b, 0, 1, size - 1);
    return b[0] === 10;
  } finally {
    closeSync(fd);
  }
}

function record(ledgerPath, request, d) {
  const row = {
    ts: new Date().toISOString(),
    threadId: request?.threadId ?? null,
    ticket: request?.ticket ?? null,
    tier: d.tier,
    from: request?.from ?? null,
    to: request?.to ?? null,
    ruleId: d.ruleId,
    reason: d.reason,
  };
  mkdirSync(dirname(ledgerPath), { recursive: true });
  appendFileSync(ledgerPath, (endsWithNewline(ledgerPath) ? '' : '\n') + JSON.stringify(row) + '\n');
}

export function escalate(request, opts = {}) {
  const ledgerPath = opts.ledgerPath ?? defaultLedgerPath();
  const closed = (ruleId, reason) => ({ tier: 'A', action: 'fail_closed', ruleId, reason });
  let release = null;
  try { release = acquireLock(ledgerPath + '.lock', opts.lockWaitMs ?? 2000); } catch {
  }
  try {
    return decideAndRecord(request, opts, ledgerPath, closed, release !== null);
  } finally {
    if (release) release();
  }
}

function decideAndRecord(request, opts, ledgerPath, closed, locked) {
  let d;
  const wellFormed = request !== null && typeof request === 'object' && typeof request.threadId === 'string' && request.threadId !== ''
    && (request.touches === undefined || (Array.isArray(request.touches) && request.touches.every(t => typeof t === 'string')));
  if (!wellFormed) {
    d = closed('A-invalid-request', 'the request is not an object with a threadId and string touches');
  } else {
    try {
      const policy = loadPolicy(opts.policyPath);
      const harness = { complete: harnessComplete(request.harness, opts.harnessDir ?? HARNESS_DIR) };
      d = decide(policy, request, harness, () => stepsUsed(request, ledgerPath));
    } catch (e) {
      d = e.ledger
        ? { tier: 'C', action: 'ask', ruleId: 'C-ledger-unreadable', reason: 'the ledger could not be read, so the step count is unknown' }
        : closed('A-policy-unreadable', 'the policy table could not be read or is malformed');
    }
  }
  if (d.tier === 'B' && !locked) {
    return { tier: 'C', action: 'ask', ruleId: 'C-audit-unavailable', reason: 'the ledger lock could not be taken, so no automatic step' };
  }
  try {
    record(ledgerPath, request, d);
  } catch {
    if (d.tier === 'B') {
      return { tier: 'C', action: 'ask', ruleId: 'C-ledger-unwritable', reason: 'the audit row could not be written, so no automatic step' };
    }
  }
  return d;
}

if (process.argv[1] && basename(process.argv[1]) === 'escalation-policy.mjs') {
  if (process.argv[2] === '-h' || process.argv[2] === '--help') {
    process.stdout.write(`escalation-policy.mjs - judge one escalation request against escalation-policy.json.

Usage: node escalation-policy.mjs <request.json>
Request: { threadId, ticket, caller, harness, trigger, from, to, touches[], writeState, stepsTaken }
The first matching rule wins. Prints the decision as JSON and records it in the audit ledger
(HIMMEL_ESCALATION_LEDGER, default escalation-ledger.jsonl in the usage state folder).
When the ledger cannot be locked or written, the decision may stand in no row.
The ledger only counts steps against the cap; no row in it is a grant.
Exit codes: 0 auto_escalate, 2 unreadable request, 3 ask, 4 fail_closed.
`);
    process.exit(0);
  }
  let request;
  try {
    request = JSON.parse(readFileSync(process.argv[2], 'utf8'));
  } catch (e) {
    process.stderr.write(`escalation-policy: ${e.message}\n`);
    process.exit(2);
  }
  const d = escalate(request);
  process.stdout.write(JSON.stringify(d, null, 2) + '\n');
  process.exit({ auto_escalate: 0, ask: 3, fail_closed: 4 }[d.action]);
}
