// stop-queue.test.mjs — spec for the bounded detached Stop worker.
//
// The queue exists to replace an UNBOUNDED fan-out (every ending session
// spawning its own tree of side-effect work) with one worker draining a durable
// directory. Each case below pins one of the properties that makes that safe:
// the enqueue costs nothing, a repeated session does not pile up, expiry is
// LOGGED rather than silent, a second worker cannot start, and work outlives the
// session that queued it.
//
// Run: node --test scripts/hooks/stop-queue.test.mjs
// (pre-commit runs it via scripts/hooks/check-hook-lib-suites.sh)

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync, spawn } from 'node:child_process';
import fs, { mkdirSync, writeFileSync, readFileSync, readdirSync, existsSync, renameSync, rmSync, statSync, utimesSync } from 'node:fs';
import { syncBuiltinESMExports } from 'node:module';
import { join, dirname, sep } from 'node:path';
import { fileURLToPath } from 'node:url';
import { makeTmpDir } from '../lib/test-tmpdir.mjs';

import {
  DEFAULT_TTL_MS, DEFAULT_JOB_TIMEOUT_MS, MAX_ATTEMPTS, MAX_PAYLOAD_BYTES,
  queueDir, sanitizeKey, entryKey, enqueue, drain, work, isExpired,
  lockIsStale, workerIsLive, acquireLock, releaseLock, STALE_LOCK_MS, status, parseEnqueueArgs, snapshotEnv, scrubSecrets, jobEnv, redactSecrets,
  snapshotOwns,
} from './stop-queue.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const SELF = join(HERE, 'stop-queue.mjs');

const scratch = () => makeTmpDir('stop-queue-test-');
process.env.HIMMEL_STOP_QUEUE_DIR = scratch();

const appendJob = (marker, text) => [
  process.execPath, '-e',
  `require("fs").appendFileSync(${JSON.stringify(marker)}, ${JSON.stringify(text + '\n')})`,
];

const logRows = (dir) => {
  const p = join(dir, 'queue.jsonl');
  if (!existsSync(p)) return [];
  return readFileSync(p, 'utf8').split('\n').filter(Boolean).map((l) => JSON.parse(l));
};

const pending = (dir) => {
  const p = join(dir, 'entries');
  return existsSync(p) ? readdirSync(p).filter((f) => f.endsWith('.json')) : [];
};

const alive = (pid) => {
  try { process.kill(pid, 0); } catch (e) { return e.code === 'EPERM'; }
  const st = (spawnSync('ps', ['-o', 'stat=', '-p', String(pid)], { encoding: 'utf8' }).stdout ?? '').trim();
  if (st !== '') return !st.startsWith('Z');
  try { process.kill(pid, 0); } catch (e) { return e.code === 'EPERM'; }
  return true;
};

const reaped = async (pid, budgetMs = 5000) => {
  const deadline = Date.now() + budgetMs;
  while (alive(pid) && Date.now() < deadline) {
    await new Promise((resolve) => setTimeout(resolve, 50));
  }
  return !alive(pid);
};

test('the liveness probe sees this process alive and an unreaped zombie dead', async () => {
  assert.equal(alive(process.pid), true, 'the liveness probe must see this test process alive');
  const holder = spawn('sh', ['-c', 'sleep 0.3 & echo $!; exec sleep 30'], { stdio: ['ignore', 'pipe', 'ignore'] });
  try {
    const zombie = await new Promise((resolve) => {
      holder.stdout.once('data', (d) => resolve(Number(String(d).trim())));
    });
    assert.ok(zombie > 0, `unusable zombie pid: ${zombie}`);
    const until = Date.now() + 3000;
    while (Date.now() < until && !/^Z/.test(spawnSync('ps', ['-o', 'stat=', '-p', String(zombie)], { encoding: 'utf8' }).stdout.trim())) {
      await new Promise((resolve) => setTimeout(resolve, 50));
    }
    process.kill(zombie, 0);
    assert.equal(alive(zombie), false, 'a zombie is not alive');
  } finally {
    holder.kill('SIGKILL');
  }
});

test('queueDir prefers the explicit override, else $HOME/.himmel/stop-queue', () => {
  assert.equal(queueDir({ HIMMEL_STOP_QUEUE_DIR: '/q' }), '/q');
  assert.equal(queueDir({ HOME: '/h' }).replace(/\\/g, '/'), '/h/.himmel/stop-queue');
});

test('sanitizeKey refuses separators, traversal and emptiness', () => {
  assert.match(sanitizeKey('../../etc/passwd'), /^_\.\._etc_passwd-[0-9a-f]{8}$/);
  assert.match(sanitizeKey('a/b\\c'), /^a_b_c-[0-9a-f]{8}$/);
  assert.equal(sanitizeKey(''), 'unkeyed');
  assert.equal(sanitizeKey('sample-key.abc_123'), 'sample-key.abc_123');
});

test('entryKey namespaces by session_id, and degrades without one', () => {
  assert.equal(entryKey('sample-key', JSON.stringify({ session_id: 's1' })), 'sample-key.s1');
  assert.match(entryKey('sample-key', 'not json'), /^sample-key\.\d+-[a-z0-9]+$/);
  assert.match(entryKey('sample-key', ''), /^sample-key\.\d+-[a-z0-9]+$/);
});

test('enqueue publishes one entry and records the command and payload', () => {
  const dir = scratch();
  try {
    enqueue(dir, { name: 'k', argv: ['echo', 'hi'], payload: '{"session_id":"s1"}' });
    const files = pending(dir);
    assert.deepEqual(files, ['k.s1.json']);
    const entry = JSON.parse(readFileSync(join(dir, 'entries', files[0]), 'utf8'));
    assert.deepEqual(entry.argv, ['echo', 'hi']);
    assert.equal(entry.payload, '{"session_id":"s1"}');
    assert.ok(entry.gen, 'entry carries no generation id');
    assert.equal(logRows(dir).at(-1).ev, 'enqueued');
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('a second enqueue on the same key REPLACES rather than piles up, and says so', () => {
  const dir = scratch();
  try {
    enqueue(dir, { name: 'k', argv: ['a'], payload: '{"session_id":"s1"}' });
    enqueue(dir, { name: 'k', argv: ['b'], payload: '{"session_id":"s1"}' });
    assert.equal(pending(dir).length, 1);
    const entry = JSON.parse(readFileSync(join(dir, 'entries', 'k.s1.json'), 'utf8'));
    assert.deepEqual(entry.argv, ['b']);
    assert.equal(logRows(dir).at(-1).ev, 'dedup');
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('a fleet of N sessions enqueues N distinct entries', () => {
  const dir = scratch();
  try {
    for (let i = 0; i < 8; i += 1) {
      enqueue(dir, { name: 'k', argv: ['x'], payload: JSON.stringify({ session_id: `s${i}` }) });
    }
    assert.equal(pending(dir).length, 8);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('the enqueue CLI returns in well under a second and does no work inline', () => {
  const dir = scratch();
  try {
    const marker = join(dir, 'ran.txt');
    const started = Date.now();
    const result = spawnSync(process.execPath, [
      SELF, 'enqueue', '--key', 'cli', '--', ...appendJob(marker, 'x'),
    ], {
      input: '{"session_id":"cli1"}',
      env: { ...process.env, HIMMEL_STOP_QUEUE_DIR: dir },
      encoding: 'utf8',
    });
    const elapsed = Date.now() - started;
    assert.equal(result.status, 0, result.stderr);
    assert.ok(elapsed < 1000, `enqueue took ${elapsed}ms (budget 1000ms)`);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('the enqueue CLI logs an attempt breadcrumb before the entry is published', () => {
  const dir = scratch();
  try {
    const marker = join(dir, 'ran.txt');
    const result = spawnSync(process.execPath, [
      SELF, 'enqueue', '--key', 'cli-attempt', '--', ...appendJob(marker, 'x'),
    ], {
      input: '{"session_id":"cli2"}',
      env: { ...process.env, HIMMEL_STOP_QUEUE_DIR: dir },
      encoding: 'utf8',
    });
    assert.equal(result.status, 0, result.stderr);
    const rows = logRows(dir).filter((r) => r.key === 'cli-attempt' || r.key.startsWith('cli-attempt.'));
    const attemptIdx = rows.findIndex((r) => r.ev === 'attempt');
    const enqueuedIdx = rows.findIndex((r) => r.ev === 'enqueued');
    assert.notEqual(attemptIdx, -1, 'no attempt row logged');
    assert.notEqual(enqueuedIdx, -1, 'no enqueued row logged');
    assert.ok(attemptIdx < enqueuedIdx, 'attempt must be logged before enqueued');
    assert.ok(rows[attemptIdx].id, 'attempt row carries no id');
    assert.equal(rows[enqueuedIdx].id, rows[attemptIdx].id, 'enqueued row id must match its attempt row');
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('an enqueue whose inline fallback cannot even start reports failure', () => {
  const dir = scratch();
  try {
    const blocked = join(dir, 'not-a-dir');
    writeFileSync(blocked, 'x');
    const result = spawnSync(process.execPath, [
      SELF, 'enqueue', '--key', 'k', '--', join(dir, 'no-such-binary-at-all'),
    ], {
      input: '',
      env: { ...process.env, HIMMEL_STOP_QUEUE_DIR: blocked },
      encoding: 'utf8',
    });
    assert.equal(result.status, 1, `expected 1, got ${result.status}: ${result.stderr}`);
    assert.match(result.stderr, /enqueue failed/);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('an enqueue whose inline fallback RAN reports success, so nobody re-runs it', () => {
  const dir = scratch();
  try {
    const blocked = join(dir, 'not-a-dir');
    writeFileSync(blocked, 'x');
    const result = spawnSync(process.execPath, [
      SELF, 'enqueue', '--key', 'k', '--', process.execPath, '-e', 'process.exit(7)',
    ], {
      input: '',
      env: { ...process.env, HIMMEL_STOP_QUEUE_DIR: blocked },
      encoding: 'utf8',
    });
    assert.equal(result.status, 0, `a job that ran must not invite a second run: ${result.stderr}`);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('the enqueue CLI refuses a call with no key or no command', () => {
  const run = (args) => spawnSync(process.execPath, [SELF, ...args], { encoding: 'utf8', input: '' });
  assert.equal(run(['enqueue', '--', 'echo']).status, 1);
  assert.equal(run(['enqueue', '--key', 'k']).status, 1);
  assert.equal(run(['bogus']).status, 1);
});

test('parseEnqueueArgs reads the key, the ttl and the command after --', () => {
  const parsed = parseEnqueueArgs(['--key', 'k', '--ttl', '30', '--', 'node', '-e', '1']);
  assert.equal(parsed.name, 'k');
  assert.equal(parsed.ttlMs, 30_000);
  assert.deepEqual(parsed.command, ['node', '-e', '1']);
  assert.equal(parseEnqueueArgs(['--key', 'k', '--', 'x']).ttlMs, DEFAULT_TTL_MS);
  assert.throws(() => parseEnqueueArgs(['--key', 'k', '--ttl', '0', '--', 'x']), /positive/);
  assert.throws(() => parseEnqueueArgs(['--nope', '--', 'x']), /unknown argument/);
});

test('the worker drains every queued entry, one at a time, then leaves the queue empty', async () => {
  const dir = scratch();
  try {
    const marker = join(dir, 'ran.txt');
    for (let i = 0; i < 5; i += 1) {
      enqueue(dir, { name: 'j', argv: appendJob(marker, `job${i}`), payload: JSON.stringify({ session_id: `s${i}` }) });
    }
    const result = await work(dir);
    assert.equal(result.started, true);
    assert.equal(result.ran, 5);
    assert.equal(readFileSync(marker, 'utf8').split('\n').filter(Boolean).length, 5);
    assert.equal(pending(dir).length, 0);
    assert.equal(logRows(dir).filter((r) => r.ev === 'ran').length, 5);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('the worker runs every job with HIMMEL_DETACH_INLINE=1 so nothing escapes the bound', async () => {
  const dir = scratch();
  try {
    const marker = join(dir, 'env.txt');
    enqueue(dir, {
      name: 'j',
      argv: [process.execPath, '-e', `require("fs").writeFileSync(${JSON.stringify(marker)}, String(process.env.HIMMEL_DETACH_INLINE))`],
      payload: '{}',
    });
    await work(dir);
    assert.equal(readFileSync(marker, 'utf8'), '1');
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('an entry left behind by a dropped session is run by the next worker', async () => {
  const dir = scratch();
  try {
    const marker = join(dir, 'ran.txt');
    mkdirSync(join(dir, 'entries'), { recursive: true });
    writeFileSync(join(dir, 'entries', 'orphan.json'), JSON.stringify({
      v: 1, key: 'orphan', created: Date.now(), ttl_ms: DEFAULT_TTL_MS,
      attempts: 0, argv: appendJob(marker, 'orphan'), cwd: dir, payload: '',
    }));
    assert.equal((await work(dir)).ran, 1);
    assert.match(readFileSync(marker, 'utf8'), /orphan/);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('the job receives the saved stdin payload the hook was given', async () => {
  const dir = scratch();
  try {
    const marker = join(dir, 'payload.txt');
    enqueue(dir, {
      name: 'j',
      argv: [process.execPath, '-e', `require("fs").writeFileSync(${JSON.stringify(marker)}, require("fs").readFileSync(0, "utf8"))`],
      payload: '{"session_id":"s1","hook_event_name":"Stop"}',
    });
    await work(dir);
    assert.equal(JSON.parse(readFileSync(marker, 'utf8')).hook_event_name, 'Stop');
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('isExpired measures against the entry ttl, falling back to the default', () => {
  assert.equal(isExpired({ created: Date.now(), ttl_ms: 1000 }), false);
  assert.equal(isExpired({ created: Date.now() - 5000, ttl_ms: 1000 }), true);
  assert.equal(isExpired({ created: Date.now() - 1000, ttl_ms: 0 }), false);
  assert.equal(isExpired({ created: Date.now() - DEFAULT_TTL_MS - 1000 }), true);
});

test('an expired entry is LOGGED, not silently discarded', async () => {
  const dir = scratch();
  try {
    const marker = join(dir, 'ran.txt');
    mkdirSync(join(dir, 'entries'), { recursive: true });
    writeFileSync(join(dir, 'entries', 'old.json'), JSON.stringify({
      v: 1, key: 'old', created: Date.now() - 60_000, ttl_ms: 1000,
      attempts: 0, argv: appendJob(marker, 'should-not-run'), cwd: dir, payload: '',
    }));
    const result = await work(dir);
    assert.equal(result.ran, 0);
    assert.equal(result.expired, 1);
    assert.equal(existsSync(marker), false, 'an expired job must not run');
    const row = logRows(dir).find((r) => r.ev === 'expired');
    assert.ok(row, 'expiry wrote no log row');
    assert.equal(row.key, 'old');
    assert.ok(row.age_ms >= 60_000);
    assert.equal(pending(dir).length, 0);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('a job that keeps failing is abandoned after its attempt budget, loudly', async () => {
  const dir = scratch();
  try {
    mkdirSync(join(dir, 'entries'), { recursive: true });
    mkdirSync(join(dir, 'attempts'), { recursive: true });
    writeFileSync(join(dir, 'entries', 'bad.json'), JSON.stringify({
      v: 1, key: 'bad', gen: 'bad-gen', created: Date.now(), ttl_ms: DEFAULT_TTL_MS,
      argv: [process.execPath, '-e', 'process.exit(1)'], cwd: dir, payload: '',
    }));
    writeFileSync(join(dir, 'attempts', 'bad-gen.n'), String(MAX_ATTEMPTS));
    await work(dir);
    assert.equal(logRows(dir).filter((r) => r.ev === 'abandoned').length, 1);
    assert.equal(pending(dir).length, 0);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('a malformed entry is removed and reported instead of poisoning every drain', async () => {
  const dir = scratch();
  try {
    mkdirSync(join(dir, 'entries'), { recursive: true });
    writeFileSync(join(dir, 'entries', 'junk.json'), '{ not json');
    await work(dir);
    assert.equal(logRows(dir).filter((r) => r.ev === 'corrupt').length, 1);
    assert.equal(pending(dir).length, 0);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('a second worker refuses to start while a live one holds the lock', async () => {
  const dir = scratch();
  try {
    const marker = join(dir, 'ran.txt');
    enqueue(dir, { name: 'j', argv: appendJob(marker, 'x'), payload: '' });
    mkdirSync(join(dir, 'worker.lock'), { recursive: true });
    writeFileSync(join(dir, 'worker.lock', 'pid'), String(process.pid));
    assert.equal(workerIsLive(dir), true);
    const result = await work(dir);
    assert.equal(result.started, false, 'two workers ran at once — the bound is gone');
    assert.equal(result.ran, 0);
    assert.equal(existsSync(marker), false);
    assert.equal(pending(dir).length, 1);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('a lock whose holder is gone is stale, and the next worker takes it', async () => {
  const dir = scratch();
  try {
    const marker = join(dir, 'ran.txt');
    enqueue(dir, { name: 'j', argv: appendJob(marker, 'x'), payload: '' });
    mkdirSync(join(dir, 'worker.lock'), { recursive: true });
    writeFileSync(join(dir, 'worker.lock', 'pid'), '0');
    assert.equal(lockIsStale(dir), true);
    const result = await work(dir);
    assert.equal(result.started, true);
    assert.equal(result.ran, 1);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

for (const [label, body] of [['empty', ''], ['non-numeric', 'x']]) test(`a lock with a live owner and an ${label} pid file is not stale`, () => {
  const dir = scratch();
  try {
    const lock = join(dir, 'worker.lock');
    assert.equal(acquireLock(dir), true, 'precondition: this process must hold the lock');
    writeFileSync(join(lock, 'pid'), body);
    const old = new Date(Date.now() - 5 * 60 * 1000);
    utimesSync(lock, old, old);
    assert.equal(lockIsStale(dir), false, 'a live owner was judged dead on an unreadable pid');
    assert.equal(workerIsLive(dir), true);
    assert.equal(acquireLock(dir), false, 'a second worker took the lock of a live owner');
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

for (const marked of [true, false]) test(`an old lock with an empty pid file is taken over (owner marker ${marked ? 'present' : 'missing'})`, () => {
  const dir = scratch();
  try {
    const lock = join(dir, 'worker.lock');
    mkdirSync(lock, { recursive: true });
    if (marked) writeFileSync(join(lock, `own.${process.pid}.9f1c2b40`), '');
    writeFileSync(join(lock, 'pid'), '');
    const old = new Date(Date.now() - 5 * 60 * 1000);
    utimesSync(join(lock, 'pid'), old, old);
    utimesSync(lock, old, old);
    assert.equal(lockIsStale(dir), true, 'an old lock with an empty pid file never goes stale');
    assert.equal(acquireLock(dir), true, 'an old lock with an empty pid file wedged the queue');
    assert.equal(readFileSync(join(lock, 'pid'), 'utf8'), String(process.pid));
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('taking the lock and a heartbeat never write the pid file in place, and leave no temporary file', async () => {
  const dir = scratch();
  const pidFile = join(dir, 'worker.lock', 'pid');
  const written = [];
  const real = fs.writeFileSync;
  try {
    enqueue(dir, { name: 'j', argv: [process.execPath, '-e', '0'], payload: '' });
    fs.writeFileSync = (file, ...rest) => { written.push(String(file)); return real(file, ...rest); };
    syncBuiltinESMExports();
    assert.equal(acquireLock(dir), true);
    assert.ok(written.length > 0, 'precondition: the writes must be observed');
    rmSync(pidFile);
    assert.equal((await drain(dir)).ran, 1);
    assert.equal(readFileSync(pidFile, 'utf8'), String(process.pid), 'the heartbeat did not write the pid file');
    assert.equal(written.includes(pidFile), false, 'the pid file was written in place');
    const names = readdirSync(join(dir, 'worker.lock')).filter((n) => !n.startsWith('own.'));
    assert.deepEqual(names, ['pid'], 'a temporary file was left in the lock');
  } finally {
    fs.writeFileSync = real;
    syncBuiltinESMExports();
    rmSync(dir, { recursive: true, force: true });
  }
});

test('a worker releases its lock when the drain finishes', async () => {
  const dir = scratch();
  try {
    enqueue(dir, { name: 'j', argv: [process.execPath, '-e', '0'], payload: '' });
    await work(dir);
    assert.equal(existsSync(join(dir, 'worker.lock')), false);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('status reports what is pending and what the log recorded, and mutates nothing', () => {
  const dir = scratch();
  try {
    enqueue(dir, { name: 'j', argv: ['echo'], payload: '{"session_id":"s1"}' });
    const before = pending(dir);
    const out = status(dir);
    assert.match(out, /pending: 1/);
    assert.match(out, /j\.s1/);
    assert.match(out, /worker: idle/);
    assert.match(out, /enqueued=1/);
    assert.deepEqual(pending(dir), before);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('the end-side hooks route their detached work through the queue', () => {
  const settings = JSON.parse(readFileSync(join(HERE, '..', '..', '.claude', 'settings.json'), 'utf8'));
  const commandsFor = (event) => (settings.hooks[event] || [])
    .flatMap((b) => (b.hooks || []).map((h) => String(h.command)));
  const SYNC_DECISION_HOOKS = ['stop-chief-idle-guard.sh', 'stop-chief-telegram-reply.sh'];
  const SELF_ENQUEUE_HOOKS = ['stop-chief-ask-mirror.sh'];
  const SYNC_RECORD_HOOKS = ['record-subagent-state.sh'];
  for (const event of ['Stop', 'SessionEnd']) {
    const cmds = commandsFor(event);
    assert.ok(cmds.length, `${event} has no hooks`);
    for (const c of cmds) {
      if (SYNC_DECISION_HOOKS.some((name) => c.includes(`/${name}"`))) continue;
      if (SYNC_RECORD_HOOKS.some((name) => c.includes(`/${name}"`))) {
        assert.doesNotMatch(c, /stop-queue\.mjs/,
          `${event}: the subagent record's sweep must land before the next turn's open lines, so it never runs through the queue: ${c}`);
        continue;
      }
      if (SELF_ENQUEUE_HOOKS.some((name) => c.includes(`/${name}"`))) continue;
      assert.match(c, /stop-queue\.mjs" enqueue --key /, `${event} hook is not enqueue-and-exit: ${c}`);
    }
  }
  for (const name of SELF_ENQUEUE_HOOKS.map((n) => n.replace(/\.sh$/, ''))) {
    const body = readFileSync(join(HERE, `${name}.sh`), 'utf8');
    assert.match(body, /stop-queue\.mjs" enqueue --key /, `${name}.sh does not enqueue through the queue`);
  }
  for (const name of ['refresh-where-are-we-on-end', 'jira-nudge-on-end', 'telegram-session-end']) {
    const body = readFileSync(join(HERE, `${name}.sh`), 'utf8');
    assert.match(body, /^\s*detach_queued /m, `${name}.sh still fans out with a bare detach_run`);
  }
});

test('the env snapshot takes the gate variables and refuses the secret-shaped ones', () => {
  const env = {
    HIMMEL_WHERE_ARE_WE: '1',
    CLAUDE_PROJECT_DIR: '/repo',
    HIMMEL_SAMPLE_GATE: '1',
    JIRA_NUDGE_RELAY_CMD: 'true',
    HIMMEL_TELEGRAM_BOT_TOKEN: 'shibboleth',
    CLAUDE_CODE_OAUTH_TOKEN: 'shibboleth',
    HIMMEL_GROUP_CHAT_ID: 'shibboleth',
    PATH: '/usr/bin',
    ANTHROPIC_API_KEY: 'shibboleth',
  };
  assert.deepEqual(snapshotEnv(env), {
    HIMMEL_WHERE_ARE_WE: '1',
    CLAUDE_PROJECT_DIR: '/repo',
    HIMMEL_SAMPLE_GATE: '1',
    JIRA_NUDGE_RELAY_CMD: 'true',
    PATH: '/usr/bin',
  });
  assert.equal(snapshotEnv({ VOICE_SPEAK: '1' }).VOICE_SPEAK, undefined);
});

test('an entry carries the snapshot and never a secret', () => {
  const dir = scratch();
  try {
    process.env.HIMMEL_STOP_QUEUE_FAKE_TOKEN = 'shibboleth';
    process.env.HIMMEL_STOP_QUEUE_FAKE_GATE = 'on';
    enqueue(dir, { name: 'j', argv: ['echo'], payload: '' });
    const body = readFileSync(join(dir, 'entries', pending(dir)[0]), 'utf8');
    assert.equal(JSON.parse(body).env.HIMMEL_STOP_QUEUE_FAKE_GATE, 'on');
    assert.equal(body.includes('shibboleth'), false);
  } finally {
    delete process.env.HIMMEL_STOP_QUEUE_FAKE_TOKEN;
    delete process.env.HIMMEL_STOP_QUEUE_FAKE_GATE;
    rmSync(dir, { recursive: true, force: true });
  }
});

test('a job runs under the enqueuing session gates, not the worker own', async () => {
  const dir = scratch();
  try {
    const marker = join(dir, 'gate.txt');
    process.env.HIMMEL_STOP_QUEUE_FAKE_GATE = 'from-enqueuer';
    enqueue(dir, {
      name: 'j',
      argv: [process.execPath, '-e', `require("fs").writeFileSync(${JSON.stringify(marker)}, String(process.env.HIMMEL_STOP_QUEUE_FAKE_GATE))`],
      payload: '',
    });
    process.env.HIMMEL_STOP_QUEUE_FAKE_GATE = 'from-worker';
    await work(dir);
    assert.equal(readFileSync(marker, 'utf8'), 'from-enqueuer');
  } finally {
    delete process.env.HIMMEL_STOP_QUEUE_FAKE_GATE;
    rmSync(dir, { recursive: true, force: true });
  }
});

test('an oversize payload fails the enqueue instead of vanishing', () => {
  const dir = scratch();
  try {
    assert.throws(
      () => enqueue(dir, { name: 'j', argv: ['echo'], payload: 'x'.repeat(MAX_PAYLOAD_BYTES + 1) }),
      /exceeds/,
    );
    assert.equal(pending(dir).length, 0);
    assert.equal(logRows(dir).filter((r) => r.ev === 'oversize').length, 1);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('scrubSecrets keeps the working environment but drops credentials', () => {
  const scrubbed = scrubSecrets({
    PATH: '/usr/bin', HOME: '/h', TMPDIR: '/t',
    TELEGRAM_BOT_TOKEN: 'shibboleth', ANTHROPIC_API_KEY: 'shibboleth',
    GH_TOKEN: 'shibboleth', SOME_PASSWORD: 'shibboleth',
  });
  assert.deepEqual(scrubbed, { PATH: '/usr/bin', HOME: '/h', TMPDIR: '/t' });
});

test("a job cannot read a credential from the worker's own environment", async () => {
  const dir = scratch();
  try {
    const marker = join(dir, 'leak.txt');
    enqueue(dir, {
      name: 'j',
      argv: [process.execPath, '-e', `require("fs").writeFileSync(${JSON.stringify(marker)}, String(process.env.STOP_QUEUE_FAKE_TOKEN))`],
      payload: '',
    });
    process.env.STOP_QUEUE_FAKE_TOKEN = 'shibboleth';
    await work(dir);
    assert.equal(readFileSync(marker, 'utf8'), 'undefined');
  } finally {
    delete process.env.STOP_QUEUE_FAKE_TOKEN;
    rmSync(dir, { recursive: true, force: true });
  }
});

test('an entry arriving as the drain ends is still picked up before the worker exits', async () => {
  const dir = scratch();
  try {
    const marker = join(dir, 'ran.txt');
    const late = join(dir, 'entries', 'late.json');
    mkdirSync(join(dir, 'entries'), { recursive: true });
    writeFileSync(join(dir, 'entries', 'first.json'), JSON.stringify({
      v: 1, key: 'first', created: Date.now(), ttl_ms: DEFAULT_TTL_MS, attempts: 0,
      argv: [process.execPath, '-e', `require("fs").writeFileSync(${JSON.stringify(late)}, JSON.stringify(${JSON.stringify({
        v: 1, key: 'late', created: Date.now(), ttl_ms: DEFAULT_TTL_MS, attempts: 0,
        argv: appendJob(marker, 'late'), cwd: dir, payload: '',
      })}))`],
      cwd: dir, payload: '',
    }));
    const result = await work(dir);
    assert.equal(result.ran, 2, 'the late entry was stranded instead of drained');
    assert.match(readFileSync(marker, 'utf8'), /late/);
    assert.equal(pending(dir).length, 0);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('a job that runs and fails is not retried — the attempt budget covers crashes only', async () => {
  const dir = scratch();
  try {
    enqueue(dir, { name: 'j', argv: [process.execPath, '-e', 'process.exit(3)'], payload: '' });
    const result = await work(dir);
    assert.equal(result.ran, 1);
    assert.equal(pending(dir).length, 0, 'a failed job was requeued');
    const row = logRows(dir).find((r) => r.ev === 'ran');
    assert.equal(row.rc, 3);
    assert.equal(row.attempt, 1);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('running an entry never rewrites it — the attempt count lives outside', async () => {
  const dir = scratch();
  try {
    const seen = join(dir, 'seen.txt');
    enqueue(dir, {
      name: 'j',
      payload: '{"session_id":"s1"}',
      argv: [process.execPath, '-e',
        'const fs=require("fs");const d=' + JSON.stringify(join(dir, 'running')) + ';'
        + `const f=d+"/"+fs.readdirSync(d)[0];fs.writeFileSync(${JSON.stringify(seen)}, fs.readFileSync(f,"utf8"))`],
    });
    const before = readFileSync(join(dir, 'entries', 'j.s1.json'), 'utf8');
    await work(dir);
    assert.equal(readFileSync(seen, 'utf8'), before, 'the entry file was modified in place');
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('each entry carries a unique generation id, independent of the clock', () => {
  const dir = scratch();
  try {
    enqueue(dir, { name: 'j', argv: ['a'], payload: '{"session_id":"s1"}' });
    const first = JSON.parse(readFileSync(join(dir, 'entries', 'j.s1.json'), 'utf8'));
    enqueue(dir, { name: 'j', argv: ['b'], payload: '{"session_id":"s1"}' });
    const second = JSON.parse(readFileSync(join(dir, 'entries', 'j.s1.json'), 'utf8'));
    assert.ok(first.gen && second.gen);
    assert.notEqual(first.gen, second.gen, 'a replacement reused the identity of the entry it replaced');
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('the worker never returns while still holding the lock', async () => {
  const dir = scratch();
  try {
    const spawnMore = (n) => [process.execPath, '-e',
      `const fs=require("fs");const p=${JSON.stringify(join(dir, 'entries'))};` +
      `fs.writeFileSync(p+"/gen${n}.json", JSON.stringify({v:1,key:"gen${n}",gen:"g${n}",created:Date.now(),ttl_ms:900000,argv:["${process.execPath.replace(/\\/g, '\\\\')}","-e","0"],cwd:${JSON.stringify(dir)},payload:""}))`];
    mkdirSync(join(dir, 'entries'), { recursive: true });
    for (let i = 0; i < 6; i += 1) {
      writeFileSync(join(dir, 'entries', `seed${i}.json`), JSON.stringify({
        v: 1, key: `seed${i}`, gen: `s${i}`, created: Date.now() + i, ttl_ms: DEFAULT_TTL_MS,
        argv: spawnMore(i), cwd: dir, payload: '',
      }));
    }
    await work(dir);
    assert.equal(existsSync(join(dir, 'worker.lock')), false, 'the worker exited holding the lock');
    assert.equal(workerIsLive(dir), false);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('status reports a malformed entry without deleting it', () => {
  const dir = scratch();
  try {
    mkdirSync(join(dir, 'entries'), { recursive: true });
    writeFileSync(join(dir, 'entries', 'junk.json'), '{ not json');
    const before = logRows(dir).length;
    const out = status(dir);
    assert.match(out, /CORRUPT/);
    assert.equal(existsSync(join(dir, 'entries', 'junk.json')), true, 'status deleted the evidence');
    assert.equal(logRows(dir).length, before, 'status wrote to the log');
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('the secret denylist covers the common non-TOKEN credential names', () => {
  const scrubbed = scrubSecrets({
    PATH: '/usr/bin',
    DATABASE_URL: 'shibboleth',
    SENTRY_DSN: 'shibboleth',
    MY_PRIVATE_THING: 'shibboleth',
    SOME_CERT: 'shibboleth',
    A_BEARER: 'shibboleth',
  });
  assert.deepEqual(scrubbed, { PATH: '/usr/bin' });
});

test('the wiring carries no shell fallback — stdin is already spent by then', () => {
  const settings = JSON.parse(readFileSync(join(HERE, '..', '..', '.claude', 'settings.json'), 'utf8'));
  for (const event of ['Stop', 'SessionEnd']) {
    for (const b of settings.hooks[event] || []) {
      for (const h of b.hooks || []) {
        assert.ok(!String(h.command).replace(/^\[ .*?; (?=if \[ -f )/, '').includes('||'),
          `${event} hook re-runs its command from the shell, against a drained stdin: ${h.command}`);
      }
    }
  }
});

test('a failed enqueue still delivers the payload it consumed', async () => {
  const dir = scratch();
  try {
    const blocked = join(dir, 'not-a-dir');
    writeFileSync(blocked, 'x');
    const marker = join(dir, 'inline.txt');
    const result = spawnSync(process.execPath, [
      SELF, 'enqueue', '--key', 'k', '--',
      process.execPath, '-e', `require("fs").writeFileSync(${JSON.stringify(marker)}, require("fs").readFileSync(0, "utf8"))`,
    ], {
      input: '{"session_id":"s1","hook_event_name":"Stop"}',
      env: { ...process.env, HIMMEL_STOP_QUEUE_DIR: blocked },
      encoding: 'utf8',
    });
    assert.equal(result.status, 0, result.stderr);
    for (let i = 0; i < 50 && !existsSync(marker); i += 1) {
      await new Promise((r) => setTimeout(r, 100));
    }
    assert.equal(JSON.parse(readFileSync(marker, 'utf8')).hook_event_name, 'Stop',
      'the detached fallback ran without the payload');
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('an entry that expires takes its cleanup files with it', async () => {
  const dir = scratch();
  try {
    const orphan = join(dir, 'payload.tmp');
    writeFileSync(orphan, '{}');
    mkdirSync(join(dir, 'entries'), { recursive: true });
    writeFileSync(join(dir, 'entries', 'old.json'), JSON.stringify({
      v: 1, key: 'old', gen: 'g1', created: Date.now() - 60_000, ttl_ms: 1000,
      argv: [process.execPath, '-e', '0'], cwd: dir, payload: '', cleanup: [orphan],
    }));
    await work(dir);
    assert.equal(existsSync(orphan), false, 'the payload temp file leaked');
    assert.equal(logRows(dir).filter((r) => r.ev === 'expired').length, 1);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('detach_queued passes its payload file to the queue as a cleanup path', () => {
  for (const name of ['jira-nudge-on-end', 'telegram-session-end']) {
    const body = readFileSync(join(HERE, `${name}.sh`), 'utf8');
    assert.match(body, new RegExp(`detach_queued ${name} --cleanup "\\$_tmp"`),
      `${name}.sh does not hand its temp payload to the queue`);
  }
});

test('the denylist is case-insensitive and never eats PATH', () => {
  assert.deepEqual(scrubSecrets({
    PATH: '/usr/bin',
    HIMMEL_GITHUB_PAT: 'shibboleth',
    my_api_token: 'shibboleth',
    Database_Url: 'shibboleth',
  }), { PATH: '/usr/bin' });
});

test('a running job vacates its key path, so a replacement is never mistaken for it', async () => {
  const dir = scratch();
  try {
    const file = join(dir, 'entries', 'j.s1.json');
    const marker = join(dir, 'ran.txt');
    const replacementSrc = join(dir, 'replacement.json');
    mkdirSync(join(dir, 'entries'), { recursive: true });
    writeFileSync(replacementSrc, JSON.stringify({
      v: 1, key: 'j.s1', gen: 'replacement', created: Date.now(), ttl_ms: DEFAULT_TTL_MS,
      argv: appendJob(marker, 'second'), cwd: dir, payload: '',
    }));
    enqueue(dir, {
      name: 'j',
      payload: '{"session_id":"s1"}',
      argv: [process.execPath, '-e',
        `const fs=require("fs");fs.appendFileSync(${JSON.stringify(marker)},"first\\n");`
        + `fs.copyFileSync(${JSON.stringify(replacementSrc)}, ${JSON.stringify(file)});`],
    });
    await work(dir);
    const lines = readFileSync(marker, 'utf8').split('\n').filter(Boolean);
    assert.deepEqual(lines, ['first', 'second'], 'the replacement was lost instead of run');
    assert.equal(pending(dir).length, 0);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('claiming empties the key directory before the job runs', async () => {
  const dir = scratch();
  try {
    const seen = join(dir, 'seen.txt');
    enqueue(dir, {
      name: 'j',
      payload: '',
      argv: [process.execPath, '-e',
        `require("fs").writeFileSync(${JSON.stringify(seen)}, String(require("fs").readdirSync(${JSON.stringify(join(dir, 'entries'))}).length))`],
    });
    await work(dir);
    assert.equal(readFileSync(seen, 'utf8'), '0', 'the entry was still at its key path while running');
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('a timed-out job is retained for the crash budget, not discarded', async () => {
  const dir = scratch();
  try {
    enqueue(dir, { name: 'slow', argv: [process.execPath, '-e', 'setTimeout(()=>{},60000)'], payload: '' });
    const result = await work(dir, { jobTimeoutMs: 400 });
    assert.equal(result.ran, 1);
    const rows = logRows(dir);
    assert.ok(rows.some((r) => r.ev === 'timeout'), 'no timeout row');
    assert.ok(rows.some((r) => r.ev === 'retained'), 'the timed-out job was discarded');
    assert.equal(readdirSync(join(dir, 'running')).filter((f) => f.endsWith('.json')).length, 1);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('a timed-out job takes its whole process TREE with it', async () => {
  const dir = scratch();
  const started = [];
  try {
    const pidFile = join(dir, 'grandchild.pid');
    const grandchildOpts = JSON.stringify(process.platform === 'win32'
      ? { stdio: 'ignore', detached: true, windowsHide: true }
      : { stdio: 'ignore' });
    enqueue(dir, {
      name: 'tree',
      payload: '',
      argv: [process.execPath, '-e',
        `const c = require("child_process").spawn(process.execPath, ["-e", "setTimeout(()=>{}, 60000)"], ${grandchildOpts}); c.unref();`
        + `require("fs").appendFileSync(${JSON.stringify(pidFile)}, c.pid + "\\n");`
        + 'setTimeout(() => {}, 60000);'],
    });
    const result = await drain(dir, { jobTimeoutMs: 2000 });
    assert.equal(result.ran, 1);
    assert.ok(existsSync(pidFile), 'the job never reported its grandchild');
    const pid = Number(readFileSync(pidFile, 'utf8').split('\n')[0]);
    assert.ok(pid > 0, `unusable grandchild pid: ${pid}`);
    started.push(pid);
    assert.ok(await reaped(pid), `the grandchild (pid ${pid}) outlived the job deadline`);
  } finally {
    for (const pid of started) {
      try { process.kill(pid, 'SIGKILL'); } catch { }
    }
    rmSync(dir, { recursive: true, force: true });
  }
});

test('a job that FINISHED but left a pipe-holding survivor is recorded as ran, not timed out', async () => {
  const dir = scratch();
  const started = [];
  try {
    const pidFile = join(dir, 'holder.pid');
    const holderOpts = JSON.stringify(process.platform === 'win32'
      ? { stdio: ['ignore', 'ignore', 'inherit'], detached: true, windowsHide: true }
      : { stdio: ['ignore', 'ignore', 'inherit'] });
    enqueue(dir, {
      name: 'holder',
      payload: '',
      argv: [process.execPath, '-e',
        `const c = require("child_process").spawn(process.execPath, ["-e", "setTimeout(()=>{}, 60000)"], ${holderOpts}); c.unref();`
        + `require("fs").appendFileSync(${JSON.stringify(pidFile)}, c.pid + "\\n");`],
    });
    const result = await drain(dir, { jobTimeoutMs: 1500 });
    assert.equal(result.ran, 1);
    started.push(Number(readFileSync(pidFile, 'utf8').split('\n')[0]));
    const rows = logRows(dir);
    assert.ok(rows.some((r) => r.ev === 'ran' && r.rc === 0), 'a completed job was not recorded as ran');
    assert.ok(!rows.some((r) => r.ev === 'timeout'), 'a completed job was recorded as a deadline miss');
    assert.ok(!rows.some((r) => r.ev === 'retained'), 'a completed job was retained for retry');
    assert.equal(pending(dir).length, 0);
    assert.equal(readdirSync(join(dir, 'running')).filter((f) => f.endsWith('.json')).length, 0);
  } finally {
    for (const pid of started) {
      try { process.kill(pid, 'SIGKILL'); } catch { }
    }
    rmSync(dir, { recursive: true, force: true });
  }
});

test('a job terminated by an external signal is retained, not deleted as done', {
  skip: process.platform === 'win32' ? 'no signals on Windows — a terminated child reports a code, never a signal' : false,
}, async () => {
  const dir = scratch();
  try {
    enqueue(dir, { name: 'doomed', payload: '', argv: [process.execPath, '-e', 'process.kill(process.pid, "SIGKILL")'] });
    const result = await drain(dir, { jobTimeoutMs: 30_000 });
    assert.equal(result.ran, 1);
    const rows = logRows(dir);
    assert.ok(rows.some((r) => r.ev === 'retained' && String(r.reason).startsWith('signalled-')),
      'an externally terminated job was not retained for the crash budget');
    assert.equal(readdirSync(join(dir, 'running')).filter((f) => f.endsWith('.json')).length, 1);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('work adopts a job left claimed by a worker that never finished it', async () => {
  const dir = scratch();
  try {
    const marker = join(dir, 'ran.txt');
    mkdirSync(join(dir, 'running'), { recursive: true });
    writeFileSync(join(dir, 'running', 'orphan.json'), JSON.stringify({
      v: 1, key: 'orphan', gen: 'g-orphan', created: Date.now(), ttl_ms: DEFAULT_TTL_MS,
      argv: appendJob(marker, 'adopted'), cwd: dir, payload: '',
    }));
    assert.equal((await work(dir)).ran, 1);
    assert.match(readFileSync(marker, 'utf8'), /adopted/);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('the snapshot carries the interpreter and state variables', () => {
  const snap = snapshotEnv({ PATH: '/session/bin', HOME: '/session/home', TMPDIR: '/session/tmp', UNRELATED: 'x' });
  assert.equal(snap.PATH, '/session/bin');
  assert.equal(snap.HOME, '/session/home');
  assert.equal(snap.TMPDIR, '/session/tmp');
  assert.equal(snap.UNRELATED, undefined);
});

test('a job resolves its command against the enqueuing session PATH', async () => {
  const dir = scratch();
  try {
    const marker = join(dir, 'path.txt');
    const original = process.env.PATH;
    process.env.PATH = `${original}${process.platform === 'win32' ? ';' : ':'}/enqueuer-marker`;
    enqueue(dir, {
      name: 'j',
      argv: [process.execPath, '-e', `require("fs").writeFileSync(${JSON.stringify(marker)}, process.env.PATH)`],
      payload: '',
    });
    process.env.PATH = original;
    await work(dir);
    assert.match(readFileSync(marker, 'utf8'), /enqueuer-marker/);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('sanitizeKey keeps distinct raw inputs distinct', () => {
  assert.notEqual(sanitizeKey('a/b'), sanitizeKey('a\\b'));
  assert.notEqual(sanitizeKey('x'.repeat(150) + 'A'), sanitizeKey('x'.repeat(150) + 'B'));
  assert.equal(sanitizeKey('sample-key.abc_123'), 'sample-key.abc_123');
});

test('a retained job still gets a successor worker', async () => {
  const dir = scratch();
  try {
    mkdirSync(join(dir, 'running'), { recursive: true });
    writeFileSync(join(dir, 'running', 'stuck.json'), JSON.stringify({
      v: 1, key: 'stuck', gen: 'g-stuck', created: Date.now(), ttl_ms: DEFAULT_TTL_MS,
      argv: [process.execPath, '-e', '0'], cwd: dir, payload: '',
    }));
    assert.equal((await work(dir)).ran, 1);
    assert.equal(readdirSync(join(dir, 'running')).filter((f) => f.endsWith('.json')).length, 0);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('the enqueue-failure fallback detaches instead of blocking the hook', () => {
  const dir = scratch();
  try {
    const blocked = join(dir, 'not-a-dir');
    writeFileSync(blocked, 'x');
    const marker = join(dir, 'detached.txt');
    const started = Date.now();
    const result = spawnSync(process.execPath, [
      SELF, 'enqueue', '--key', 'k', '--',
      process.execPath, '-e',
      `setTimeout(() => require("fs").writeFileSync(${JSON.stringify(marker)}, "late"), 1200)`,
    ], {
      input: '',
      env: { ...process.env, HIMMEL_STOP_QUEUE_DIR: blocked },
      encoding: 'utf8',
    });
    const elapsed = Date.now() - started;
    assert.equal(result.status, 0, result.stderr);
    assert.ok(elapsed < 1000, `the fallback blocked the hook for ${elapsed}ms`);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('status counts unfinished work, not just queued work', () => {
  const dir = scratch();
  try {
    mkdirSync(join(dir, 'running'), { recursive: true });
    writeFileSync(join(dir, 'running', 'stuck.json'), JSON.stringify({
      v: 1, key: 'stuck-job', gen: 'g1', created: Date.now(), ttl_ms: DEFAULT_TTL_MS,
      argv: ['echo'], cwd: dir, payload: '',
    }));
    const out = status(dir);
    assert.match(out, /\+1 unfinished/);
    assert.match(out, /stuck-job.*UNFINISHED/);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('a job that never started is retained, not deleted as done', async () => {
  const dir = scratch();
  try {
    enqueue(dir, { name: 'j', argv: [join(dir, 'no-such-binary-at-all')], payload: '' });
    const result = await work(dir);
    assert.equal(pending(dir).length, 0);
    assert.equal(readdirSync(join(dir, 'running')).filter((f) => f.endsWith('.json')).length, 1);
    const row = logRows(dir).find((r) => r.ev === 'retained');
    assert.ok(row, 'no retained row for a job that never started');
    assert.equal(row.reason, 'spawn-failed');
    assert.equal(result.ran, 1);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('status does not delete a malformed claimed entry either', () => {
  const dir = scratch();
  try {
    mkdirSync(join(dir, 'running'), { recursive: true });
    writeFileSync(join(dir, 'running', 'junk.json'), '{ not json');
    const before = logRows(dir).length;
    const out = status(dir);
    assert.match(out, /CORRUPT/);
    assert.equal(existsSync(join(dir, 'running', 'junk.json')), true, 'status deleted the evidence');
    assert.equal(logRows(dir).length, before, 'status wrote to the log');
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('the default TTL comfortably exceeds a full backlog of timing-out jobs', () => {
  const worstCaseDrainMs = 10 * DEFAULT_JOB_TIMEOUT_MS;
  assert.ok(
    DEFAULT_TTL_MS > worstCaseDrainMs,
    `TTL ${DEFAULT_TTL_MS}ms does not outlast a ${worstCaseDrainMs}ms drain — queued work would expire unattempted`,
  );
});

test('a non-secret name the denylist happens to match is excepted by name', () => {
  const scrubbed = scrubSecrets({
    PATH: '/usr/bin',
    JIRA_PROJECT_KEY: 'HIMMEL',
    ANTHROPIC_API_KEY: 'shibboleth',
    GH_TOKEN: 'shibboleth',
  });
  assert.equal(scrubbed.JIRA_PROJECT_KEY, 'HIMMEL');
  assert.equal(scrubbed.PATH, '/usr/bin');
  assert.equal(scrubbed.ANTHROPIC_API_KEY, undefined);
  assert.equal(scrubbed.GH_TOKEN, undefined);
});

test('the documented TTL matches the code', () => {
  const doc = readFileSync(join(HERE, '..', '..', 'docs', 'internals', 'enforcement.md'), 'utf8');
  const hours = DEFAULT_TTL_MS / (60 * 60 * 1000);
  assert.match(doc, new RegExp(`default ${hours} h`),
    `enforcement.md does not document the real TTL (${DEFAULT_TTL_MS}ms)`);
});

test('session configuration is snapshotted, not inherited from the worker', () => {
  const snap = snapshotEnv({ JIRA_PROJECT_KEY: 'HIMMEL', ANTHROPIC_API_KEY: 'shibboleth', PATH: '/bin' });
  assert.equal(snap.JIRA_PROJECT_KEY, 'HIMMEL');
  assert.equal(snap.ANTHROPIC_API_KEY, undefined);
});

test('the entry carries the enqueuing session project key', () => {
  const dir = scratch();
  try {
    process.env.JIRA_PROJECT_KEY = 'FROMSESSION';
    enqueue(dir, { name: 'j', argv: ['echo'], payload: '' });
    const entry = JSON.parse(readFileSync(join(dir, 'entries', pending(dir)[0]), 'utf8'));
    assert.equal(entry.env.JIRA_PROJECT_KEY, 'FROMSESSION');
  } finally {
    delete process.env.JIRA_PROJECT_KEY;
    rmSync(dir, { recursive: true, force: true });
  }
});

test('a superseded cleanup file is carried forward, not pulled from under a running job', async () => {
  const dir = scratch();
  try {
    const old = join(dir, 'old-payload.tmp');
    writeFileSync(old, '{}');
    enqueue(dir, { name: 'j', argv: ['a'], payload: '{"session_id":"s1"}', cleanup: [old] });
    enqueue(dir, {
      name: 'j',
      payload: '{"session_id":"s1"}',
      argv: [process.execPath, '-e', '0'],
    });
    assert.equal(existsSync(old), true, 'a possibly-running job lost its payload file');
    const entry = JSON.parse(readFileSync(join(dir, 'entries', 'j.s1.json'), 'utf8'));
    assert.deepEqual(entry.cleanup, [old], 'the superseded file was not adopted');
    await work(dir);
    assert.equal(existsSync(old), false, 'the superseded payload file leaked');
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('two no-session enqueues from one process never collapse', () => {
  const dir = scratch();
  try {
    enqueue(dir, { name: 'j', argv: ['a'], payload: '' });
    enqueue(dir, { name: 'j', argv: ['b'], payload: '' });
    assert.equal(pending(dir).length, 2, 'two unrelated jobs deduped into one');
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('two workers racing the same stale lock cannot both drain', async () => {
  const dir = scratch();
  try {
    const marker = join(dir, 'ran.txt');
    enqueue(dir, {
      name: 'j',
      payload: '',
      argv: [process.execPath, '-e',
        `const fs=require("fs");fs.appendFileSync(${JSON.stringify(marker)},"once\\n");`
        + 'const t=Date.now();while(Date.now()-t<700);'],
    });
    mkdirSync(join(dir, 'worker.lock'), { recursive: true });
    writeFileSync(join(dir, 'worker.lock', 'pid'), '0');
    assert.equal(lockIsStale(dir), true);

    const runWorker = () => new Promise((resolve) => {
      const child = spawn(process.execPath, [SELF, 'work'], {
        env: { ...process.env, HIMMEL_STOP_QUEUE_DIR: dir },
        stdio: 'ignore',
      });
      child.on('exit', resolve);
      child.on('error', () => resolve(null));
    });
    await Promise.all([runWorker(), runWorker(), runWorker()]);

    const ran = readFileSync(marker, 'utf8').split('\n').filter(Boolean).length;
    assert.equal(ran, 1, `the job ran ${ran} times — two workers held the lock at once`);
    assert.equal(existsSync(join(dir, 'worker.lock')), false);
    assert.deepEqual(readdirSync(dir).filter((f) => f.startsWith('worker.lock')), []);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('a worker that judged the lock stale cannot remove the lock another worker took meanwhile', () => {
  const dir = scratch();
  try {
    mkdirSync(join(dir, 'worker.lock'), { recursive: true });
    writeFileSync(join(dir, 'worker.lock', 'pid'), '0');
    let holders = 0;
    const b = acquireLock(dir, {
      afterStaleCheck: () => { if (acquireLock(dir)) holders += 1; },
    });
    if (b) holders += 1;
    assert.equal(holders, 1, `ran ${holders}, expected 1 — two workers hold the same lock`);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('a worker arriving mid-takeover backs off instead of taking the lock over', () => {
  const dir = scratch();
  try {
    mkdirSync(join(dir, 'worker.lock'), { recursive: true });
    writeFileSync(join(dir, 'worker.lock', 'pid'), '0');
    let holders = 0;
    let reached = false;
    const b = acquireLock(dir, {
      insideGate: () => { reached = true; if (acquireLock(dir)) holders += 1; },
    });
    if (b) holders += 1;
    assert.equal(reached, true, 'the takeover never went through the reclaim gate');
    assert.equal(holders, 1, `ran ${holders}, expected 1 — two workers hold the same lock`);
    assert.equal(b, true, 'the worker that held the gate should have taken the lock');
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('a reclaim gate left by a dead worker does not wedge the lock', () => {
  const dir = scratch();
  try {
    mkdirSync(join(dir, 'worker.lock'), { recursive: true });
    writeFileSync(join(dir, 'worker.lock', 'pid'), '0');
    const gate = join(dir, 'worker.lock.reclaim');
    mkdirSync(gate);
    assert.equal(acquireLock(dir), false, 'a fresh gate was ignored');
    const old = new Date(Date.now() - 5 * 60 * 1000);
    utimesSync(gate, old, old);
    assert.equal(acquireLock(dir), true, 'a dead worker gate wedged the lock');
    assert.equal(existsSync(gate), false, 'the gate was left behind');
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('a worker cannot clear the reclaim gate a live worker is holding', () => {
  const dir = scratch();
  try {
    mkdirSync(join(dir, 'worker.lock'), { recursive: true });
    writeFileSync(join(dir, 'worker.lock', 'pid'), '0');
    assert.equal(lockIsStale(dir), true, 'precondition: the seeded lock must read stale');
    const gate = join(dir, 'worker.lock.reclaim');
    let inside = 0;
    let aged = false;
    let heldGate = null;
    let gateKept = null;
    const a = acquireLock(dir, {
      insideGate: () => {
        inside += 1;
        assert.equal(existsSync(gate), true, 'precondition: the takeover must hold a gate');
        heldGate = statSync(gate).ino;
        const old = new Date(Date.now() - 5 * 60 * 1000);
        utimesSync(gate, old, old);
        aged = Date.now() - statSync(gate).mtimeMs > 30 * 1000;
        acquireLock(dir, { insideGate: () => { inside += 1; } });
        gateKept = existsSync(gate) && statSync(gate).ino === heldGate;
      },
    });
    assert.equal(aged, true, 'precondition: the gate must read older than RECLAIM_STALE_MS');
    assert.equal(inside, 1, `${inside} workers were inside the reclaim gate at once`);
    assert.equal(gateKept, true, 'the live gate was replaced by the arriving worker');
    assert.equal(a, true, 'the gate holder should have completed its takeover');
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('a worker cannot remove a lock that was replaced after it judged it stale', () => {
  const dir = scratch();
  try {
    mkdirSync(join(dir, 'worker.lock'), { recursive: true });
    writeFileSync(join(dir, 'worker.lock', 'pid'), '0');
    assert.equal(lockIsStale(dir), true, 'precondition: the seeded lock must read stale');
    let holders = 0;
    let seam = false;
    const a = acquireLock(dir, {
      beforeReclaimRename: () => {
        seam = true;
        rmSync(join(dir, 'worker.lock'), { recursive: true, force: true });
        if (acquireLock(dir)) holders += 1;
      },
    });
    if (a) holders += 1;
    assert.equal(seam, true, 'the takeover never reached the removal');
    assert.equal(holders, 1, `${holders} workers hold the lock`);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('creating a lock or a gate never replaces an existing empty directory', () => {
  const dir = scratch();
  try {
    const lock = join(dir, 'worker.lock');
    mkdirSync(lock, { recursive: true });
    const lockIno = statSync(lock).ino;
    assert.equal(acquireLock(dir), false, 'an empty lock directory was taken over on sight');
    assert.equal(statSync(lock).ino, lockIno, 'the empty lock directory was replaced');

    writeFileSync(join(lock, 'pid'), '0');
    const gate = join(dir, 'worker.lock.reclaim');
    mkdirSync(gate);
    const gateIno = statSync(gate).ino;
    assert.equal(acquireLock(dir), false, 'a fresh empty gate was ignored');
    assert.equal(statSync(gate).ino, gateIno, 'the empty gate was silently adopted');
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('a worker cannot remove a lock that was replaced before it read the owner', () => {
  const dir = scratch();
  try {
    mkdirSync(join(dir, 'worker.lock'), { recursive: true });
    writeFileSync(join(dir, 'worker.lock', 'pid'), '0');
    assert.equal(lockIsStale(dir), true, 'precondition: the seeded lock must read stale');
    let holders = 0;
    let seam = false;
    const a = acquireLock(dir, {
      beforeOwnerRead: () => {
        seam = true;
        rmSync(join(dir, 'worker.lock'), { recursive: true, force: true });
        if (acquireLock(dir)) holders += 1;
      },
    });
    if (a) holders += 1;
    assert.equal(seam, true, 'the takeover never reached the owner read');
    assert.equal(holders, 1, `${holders} workers hold the lock`);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('a reclaim gate orphaned by a death mid-takeover does not wedge recovery forever', () => {
  const dir = scratch();
  try {
    mkdirSync(join(dir, 'worker.lock'), { recursive: true });
    writeFileSync(join(dir, 'worker.lock', 'pid'), '0');
    assert.equal(lockIsStale(dir), true, 'precondition: the seeded lock must read stale');
    const gate = join(dir, 'worker.lock.reclaim');
    mkdirSync(gate);
    writeFileSync(join(gate, 'dead.9f1c2b40'), '0');
    const old = new Date(Date.now() - 5 * 60 * 1000);
    utimesSync(gate, old, old);
    assert.equal(readdirSync(gate).length, 1, 'precondition: the orphaned gate is NOT empty');
    assert.equal(readdirSync(gate).filter((n) => n.startsWith('own.')).length, 0,
      'precondition: the orphaned gate carries no owner marker');
    assert.equal(Date.now() - statSync(gate).mtimeMs > 30 * 1000, true,
      'precondition: the gate must read older than RECLAIM_STALE_MS');
    assert.equal(acquireLock(dir), true,
      'the stale lock could not be reclaimed — the orphaned gate wedged recovery');
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('adopting an orphaned gate never renames away a live worker’s ownership marker', () => {
  const dir = scratch();
  try {
    mkdirSync(join(dir, 'worker.lock'), { recursive: true });
    writeFileSync(join(dir, 'worker.lock', 'pid'), '0');
    assert.equal(lockIsStale(dir), true, 'precondition: the seeded lock must read stale');
    const gate = join(dir, 'worker.lock.reclaim');
    mkdirSync(gate);
    writeFileSync(join(gate, 'dead.9f1c2b40'), '0');
    const old = new Date(Date.now() - 5 * 60 * 1000);
    utimesSync(gate, old, old);
    assert.equal(readdirSync(gate).filter((n) => n.startsWith('own.')).length, 0,
      'precondition: the gate must start with no owner marker');
    assert.equal(Date.now() - statSync(gate).mtimeMs > 30 * 1000, true,
      'precondition: the gate must read older than RECLAIM_STALE_MS');
    let seam = false;
    acquireLock(dir, {
      beforeResidueRead: () => {
        seam = true;
        renameSync(join(gate, 'dead.9f1c2b40'), join(gate, 'own.5b0e7c12'));
        writeFileSync(join(gate, 'own.5b0e7c12'), String(process.pid));
      },
    });
    assert.equal(seam, true, 'the recovery never reached the residue read');
    assert.equal(existsSync(join(gate, 'own.5b0e7c12')), true,
      'the recovery renamed away the live worker’s ownership marker');
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('a paused gate release cannot delete a gate another worker has adopted', () => {
  const dir = scratch();
  try {
    mkdirSync(join(dir, 'worker.lock'), { recursive: true });
    writeFileSync(join(dir, 'worker.lock', 'pid'), '0');
    assert.equal(lockIsStale(dir), true, 'precondition: the seeded lock must read stale');
    const gate = join(dir, 'worker.lock.reclaim');
    let seam = false;
    acquireLock(dir, {
      beforeGateRemove: () => {
        seam = true;
        const residue = readdirSync(gate).filter((n) => n.startsWith('dead.'));
        assert.equal(residue.length, 1, 'precondition: the released gate holds its moved marker');
        assert.equal(readdirSync(gate).filter((n) => n.startsWith('own.')).length, 0,
          'precondition: the released gate is ownerless in this gap');
        renameSync(join(gate, residue[0]), join(gate, 'own.5b0e7c12'));
        writeFileSync(join(gate, 'own.5b0e7c12'), String(process.pid));
      },
    });
    assert.equal(seam, true, 'the release never reached the removal');
    assert.equal(existsSync(join(gate, 'own.5b0e7c12')), true,
      'the resumed release deleted the gate the adopting worker holds');
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('a paused lock release cannot delete a lock another worker has taken', () => {
  const dir = scratch();
  try {
    const lock = join(dir, 'worker.lock');
    assert.equal(acquireLock(dir), true, 'precondition: this process must hold the lock');
    const old = new Date(Date.now() - STALE_LOCK_MS - 60_000);
    utimesSync(join(lock, 'pid'), old, old);
    assert.equal(lockIsStale(dir), true,
      'precondition: an aged heartbeat must read stale even though the holder is alive');
    assert.equal(readFileSync(join(lock, 'pid'), 'utf8').trim(), String(process.pid),
      'precondition: the stale-reading lock is still held by this live process');
    let seam = false;
    releaseLock(dir, {
      beforeLockRemove: () => {
        seam = true;
        rmSync(lock, { recursive: true, force: true });
        assert.equal(acquireLock(dir), true, 'precondition: the replacement must take the lock');
      },
    });
    assert.equal(seam, true, 'the release never reached the removal');
    assert.equal(existsSync(lock), true, 'the resumed release deleted the replacement lock');
    assert.equal(readdirSync(lock).filter((n) => n.startsWith('own.')).length, 1,
      'the replacement lock lost its ownership marker to the resumed release');
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('a gate adopted in the age-check gap is not evicted on the previous owner’s pid', () => {
  const dir = scratch();
  try {
    mkdirSync(join(dir, 'worker.lock'), { recursive: true });
    writeFileSync(join(dir, 'worker.lock', 'pid'), '0');
    assert.equal(lockIsStale(dir), true, 'precondition: the seeded lock must read stale');
    const gate = join(dir, 'worker.lock.reclaim');
    mkdirSync(gate);
    writeFileSync(join(gate, 'own.0.9f1c2b40'), '0');
    const old = new Date(Date.now() - 5 * 60 * 1000);
    utimesSync(gate, old, old);
    assert.equal(Date.now() - statSync(gate).mtimeMs > 30 * 1000, true,
      'precondition: the gate must read older than RECLAIM_STALE_MS');
    const taken = `own.${process.pid}.5b0e7c12`;
    let seam = false;
    acquireLock(dir, {
      afterGateAgeCheck: () => {
        seam = true;
        renameSync(join(gate, 'own.0.9f1c2b40'), join(gate, taken));
      },
    });
    assert.equal(seam, true, 'the takeover never reached the age check');
    assert.equal(existsSync(join(gate, taken)), true,
      'the eviction took a gate whose live owner adopted it in the age-check gap');
    assert.equal(readdirSync(gate).filter((n) => n.startsWith('own.')).length, 1,
      'two ownership markers exist — both workers believe they hold the gate');
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('a gate the enqueuing session did not set is not inherited from the worker', () => {
  const env = jobEnv({ CLAUDE_PROJECT_DIR: '/b', PATH: '/b/bin' }, {
    PATH: '/a/bin',
    SYSTEMROOT: 'C:\\Windows',
    HIMMEL_JIRA_NUDGE: '1',
    JIRA_PROJECT_KEY: 'OTHER',
    CLAUDE_PROJECT_DIR: '/a',
  });
  assert.equal(env.HIMMEL_JIRA_NUDGE, undefined, 'a foreign gate leaked into the job');
  assert.equal(env.JIRA_PROJECT_KEY, undefined, 'foreign session config leaked into the job');
  assert.equal(env.CLAUDE_PROJECT_DIR, '/b', "the entry's own value must win");
  assert.equal(env.PATH, '/b/bin', 'an owned name must come from the entry, not the worker');
  assert.equal(env.SYSTEMROOT, undefined, "a system name crossed from the worker's session");
  assert.equal(env.HIMMEL_DETACH_INLINE, '1');
});

test('a snapshot-less entry falls back to inheriting rather than starving', () => {
  const env = jobEnv({}, {
    PATH: '/a/bin', HOME: '/a', LANG: 'en_US.UTF-8', SYSTEMROOT: 'C:\\Windows',
    HIMMEL_JIRA_NUDGE: '1', HIMMEL_MQTT_PASS: 'shibboleth',
  });
  assert.equal(env.PATH, '/a/bin');
  assert.equal(env.HOME, '/a');
  assert.equal(env.LANG, 'en_US.UTF-8');
  assert.equal(env.SYSTEMROOT, undefined);
  assert.equal(env.HIMMEL_MQTT_PASS, undefined, 'a prefix wildcard let a credential cross');
  assert.equal(env.HIMMEL_JIRA_NUDGE, undefined, "another session's gate crossed into a legacy job");
});

test('a job sees only its own session gates end to end', async () => {
  const dir = scratch();
  try {
    const marker = join(dir, 'gate.txt');
    delete process.env.HIMMEL_STOP_QUEUE_FAKE_GATE;
    enqueue(dir, {
      name: 'j',
      argv: [process.execPath, '-e', `require("fs").writeFileSync(${JSON.stringify(marker)}, String(process.env.HIMMEL_STOP_QUEUE_FAKE_GATE))`],
      payload: '',
    });
    process.env.HIMMEL_STOP_QUEUE_FAKE_GATE = 'on';
    await work(dir);
    assert.equal(readFileSync(marker, 'utf8'), 'undefined');
  } finally {
    delete process.env.HIMMEL_STOP_QUEUE_FAKE_GATE;
    rmSync(dir, { recursive: true, force: true });
  }
});

test('a job whose working directory has gone is dropped, not run somewhere else', async () => {
  const dir = scratch();
  try {
    const marker = join(dir, 'ran.txt');
    mkdirSync(join(dir, 'entries'), { recursive: true });
    writeFileSync(join(dir, 'entries', 'gone.json'), JSON.stringify({
      v: 1, key: 'gone', gen: 'g1', created: Date.now(), ttl_ms: DEFAULT_TTL_MS,
      argv: appendJob(marker, 'wrong-repo'),
      cwd: join(dir, 'a-worktree-that-was-pruned'),
      payload: '', env: { PATH: process.env.PATH },
    }));
    await work(dir);
    assert.equal(existsSync(marker), false, 'the job ran against the wrong checkout');
    const row = logRows(dir).find((r) => r.ev === 'dropped');
    assert.ok(row, 'the drop was not logged');
    assert.equal(row.reason, 'cwd-gone');
    assert.equal(pending(dir).length, 0);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('captured stderr is redacted before it reaches the durable log', () => {
  assert.match(redactSecrets('TELEGRAM_BOT_TOKEN=123:abcDEF'), /TELEGRAM_BOT_TOKEN=<redacted>/);
  assert.match(redactSecrets('api_key: sk-abcdefghij'), /api_key: <redacted>/);
  assert.match(redactSecrets('curl https://api.telegram.org/bot99:XYZ/sendMessage'),
    /api\.telegram\.org\/bot<redacted>/);
  assert.match(redactSecrets('ghp_abcdefghijklmnopqrst'), /<redacted>/);
  const app = 'gh' + 's_' + 'a_b.c-'.repeat(20) + 'eeee';
  assert.equal(redactSecrets(`sent ${app} end`), 'sent <redacted> end');
  assert.equal(redactSecrets('the ghs_ prefix of an app'), 'the ghs_ prefix of an app');
  assert.match(redactSecrets(`opaque ${'a'.repeat(48)} blob`), /opaque <redacted> blob/);
  assert.equal(redactSecrets('git: not a repository (or any parent)'),
    'git: not a repository (or any parent)');
});

const madeUpSecrets = () => {
  const words = ['bear', 'curl', 'site'].map((name) => `${name}${'9'.repeat(3)}`);
  return {
    words,
    bearer: ['sent Bearer', words[0], 'end'].join(' '),
    curl: ['curl -u', ['alice', words[1]].join(':'), 'end'].join(' '),
    site: ['get https://', ['alice', words[2]].join(':'), '@host.example/x end'].join(''),
  };
};

test('the queue hides a short bearer token', () => {
  assert.equal(redactSecrets(madeUpSecrets().bearer), 'sent Bearer <redacted> end');
});

test('the queue hides a curl login', () => {
  assert.equal(redactSecrets(madeUpSecrets().curl), 'curl -u <redacted> end');
});

test('the queue hides a curl login glued, quoted, escaped or cut off', () => {
  const login = ['alice', 'demo999'].join(':');
  for (const [written, kept] of [
    [`-u${login}`, '-u<redacted>'], [`--user=${login}`, '--user=<redacted>'], [`--user ${login}`, '--user <redacted>'],
    [`-u "${login} tail999"`, '-u <redacted>'], [`-u '${login} tail999'`, '-u <redacted>'], [`-u alice:"demo999 tail999"`, '-u <redacted>'],
    [`-u ${login}\\ tail999`, '-u <redacted>'], [`-u "${login}\\\ntail999"`, '-u <redacted>'],
  ]) assert.equal(redactSecrets(`curl ${written} end`), `curl ${kept} end`);
  assert.equal(redactSecrets(`curl -u "${login} tail999`), 'curl -u <redacted>');
  assert.equal(redactSecrets(`curl -u "${login}\\`), 'curl -u <redacted>');
  assert.equal(redactSecrets('date -u+%H:%M'), 'date -u+%H:%M');
  const long = '"-u'.repeat(20000), start = process.cpuUsage().user;
  redactSecrets(long);
  assert.ok(process.cpuUsage(undefined).user - start < 2e6, 'a long line without a login took over two seconds');
});

test('the queue hides a login inside a web address', () => {
  assert.equal(redactSecrets(madeUpSecrets().site), 'get https://<redacted>@host.example/x end');
});

test('a failing job that prints logins leaves none of them in the queue log', async () => {
  const dir = scratch();
  try {
    const made = madeUpSecrets();
    const text = [made.bearer, made.curl, made.site].join('\n');
    enqueue(dir, {
      name: 'logins',
      argv: [process.execPath, '-e', `console.error(${JSON.stringify(text)}); process.exit(1)`],
      payload: '',
    });
    await work(dir);
    const row = logRows(dir).find((r) => r.ev === 'ran' && r.stderr);
    assert.ok(row, 'no stderr captured');
    assert.equal(row.rc, 1);
    assert.match(row.stderr, /host\.example/);
    const log = readFileSync(join(dir, 'queue.jsonl'), 'utf8');
    for (const word of made.words) assert.equal(log.includes(word), false, `${word} was written to the log`);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('a job stderr row in the log carries no credential', async () => {
  const dir = scratch();
  try {
    enqueue(dir, {
      name: 'noisy',
      argv: [process.execPath, '-e', 'console.error("GH_TOKEN=ghp_abcdefghijklmnopqrst"); process.exit(1)'],
      payload: '',
    });
    await work(dir);
    const row = logRows(dir).find((r) => r.ev === 'ran' && r.stderr);
    assert.ok(row, 'no stderr captured');
    assert.equal(row.stderr.includes('ghp_abcdefghijklmnopqrst'), false, 'a token was written to the log');
    assert.match(row.stderr, /<redacted>/);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('the log redactor covers the same names the env denylist does', () => {
  for (const name of ['DATABASE_URL', 'SENTRY_DSN', 'GH_TOKEN', 'MY_PRIVATE_THING']) {
    assert.equal(scrubSecrets({ [name]: 'x' })[name], undefined, `${name} not stripped from env`);
    assert.match(redactSecrets(`${name}=shibboleth`), /<redacted>/, `${name} not redacted in the log`);
  }
});

test('a job whose attempt counter cannot be written is dropped, not looped on', async () => {
  const dir = scratch();
  try {
    enqueue(dir, { name: 'slow', argv: [process.execPath, '-e', 'setTimeout(()=>{},60000)'], payload: '' });
    rmSync(join(dir, 'attempts'), { recursive: true, force: true });
    writeFileSync(join(dir, 'attempts'), 'x');
    await work(dir, { jobTimeoutMs: 400 });
    const row = logRows(dir).find((r) => r.ev === 'dropped' && r.reason === 'attempt-counter-unwritable');
    assert.ok(row, 'an uncountable retained job was looped on instead of dropped');
    assert.equal(readdirSync(join(dir, 'running')).filter((f) => f.endsWith('.json')).length, 0);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('an entry with a malformed argv is reported and removed, not left to poison', async () => {
  const dir = scratch();
  try {
    mkdirSync(join(dir, 'entries'), { recursive: true });
    writeFileSync(join(dir, 'entries', 'bad.json'), JSON.stringify({
      v: 1, key: 'bad', gen: 'g1', created: Date.now(), ttl_ms: DEFAULT_TTL_MS,
      argv: ['echo', { not: 'a string' }], cwd: dir, payload: '',
    }));
    await work(dir);
    assert.equal(logRows(dir).filter((r) => r.ev === 'corrupt').length, 1);
    assert.equal(pending(dir).length, 0);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('an entry with a malformed cwd is reported and removed, not left to poison', async () => {
  const dir = scratch();
  try {
    mkdirSync(join(dir, 'entries'), { recursive: true });
    writeFileSync(join(dir, 'entries', 'bad.json'), JSON.stringify({
      v: 1, key: 'bad', gen: 'g1', created: Date.now(), ttl_ms: DEFAULT_TTL_MS,
      argv: ['echo'], cwd: 42, payload: '',
    }));
    await work(dir);
    assert.equal(logRows(dir).filter((r) => r.ev === 'corrupt').length, 1);
    assert.equal(pending(dir).length, 0);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('a bounded drain stops after its job budget, not after the batch', async () => {
  const dir = scratch();
  try {
    const marker = join(dir, 'ran.txt');
    for (let i = 0; i < 5; i += 1) {
      enqueue(dir, { name: 'j', argv: appendJob(marker, `job${i}`), payload: JSON.stringify({ session_id: `s${i}` }) });
    }
    const result = await drain(dir, { maxJobs: 1 });
    assert.equal(result.ran, 1, 'the bounded drain ran the whole batch');
    assert.equal(readFileSync(marker, 'utf8').split('\n').filter(Boolean).length, 1);
    assert.equal(pending(dir).length, 4, 'the rest must stay queued for a real worker');
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('drain is a no-op on an empty queue', async () => {
  const dir = scratch();
  try {
    assert.deepEqual(await drain(dir), { ran: 0, expired: 0 });
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('a credential under a name the denylist cannot match still never reaches a job', async () => {
  const dir = scratch();
  const NAME = 'GGS_MQTT_PASS';
  try {
    assert.equal(scrubSecrets({ [NAME]: 'shibboleth' })[NAME], 'shibboleth',
      'the denylist matches this name after all — pick one it genuinely cannot');
    const marker = join(dir, 'unguessable.txt');
    enqueue(dir, {
      name: 'j',
      argv: [process.execPath, '-e', `require("fs").writeFileSync(${JSON.stringify(marker)}, String(process.env.${NAME}))`],
      payload: '',
    });
    process.env[NAME] = 'shibboleth';
    await work(dir);
    assert.equal(readFileSync(marker, 'utf8'), 'undefined');
  } finally {
    delete process.env[NAME];
    rmSync(dir, { recursive: true, force: true });
  }
});

test('the allowlist base carries the system names and drops everything unnamed', () => {
  const env = jobEnv({}, {
    PATH: '/bin', HOME: '/h',
    SYSTEMROOT: 'C:\\Windows', ComSpec: 'C:\\Windows\\system32\\cmd.exe',
    PATHEXT: '.COM;.EXE', 'ProgramFiles(x86)': 'C:\\PF86', windir: 'C:\\Windows',
    MSYSTEM: 'MINGW64', LANG: 'en_US.UTF-8', LC_ALL: 'en_US.UTF-8', TZ: 'UTC',
    NVM_DIR: '/n', XDG_CONFIG_HOME: '/x',
    GGS_MQTT_PASS: 'shibboleth', LUNA_VAULT_PATH: '/v', JAVA_HOME: '/j',
    XDG_MQTT_PASS: 'shibboleth', NVM_MQTT_PASS: 'shibboleth',
    SSH_AUTH_SOCK: '/tmp/agent',
  });
  for (const name of ['LANG', 'LC_ALL', 'TZ', 'NVM_DIR', 'XDG_CONFIG_HOME']) {
    assert.ok(name in env, `${name} must reach the job — the interpreter half of the base`);
  }
  for (const name of ['GGS_MQTT_PASS', 'LUNA_VAULT_PATH', 'JAVA_HOME', 'SSH_AUTH_SOCK',
    'XDG_MQTT_PASS', 'NVM_MQTT_PASS', 'SYSTEMROOT', 'ComSpec', 'PATHEXT',
    'ProgramFiles(x86)', 'windir', 'MSYSTEM']) {
    assert.equal(env[name], undefined, `${name} crossed from the worker's session`);
  }
});

test('a snapshotted entry inherits nothing at all from the worker', () => {
  const env = jobEnv({ PATH: '/b/bin', HOME: '/b' }, {
    PATH: '/a/bin', HOME: '/a', SYSTEMROOT: 'C:\\Windows', PATHEXT: '.EXE',
    TZ: 'UTC', LANG: 'en_US.UTF-8', XDG_CONFIG_HOME: '/a/.config', NVM_DIR: '/a/nvm',
    GGS_MQTT_PASS: 'shibboleth',
  });
  assert.deepEqual(env, { PATH: '/b/bin', HOME: '/b', HIMMEL_DETACH_INLINE: '1' });
});

test('the allowlist admits no name it does not spell out', () => {
  for (const name of ['XDG_MQTT_PASS', 'LC_MQTT_PASS', 'MSYS_MQTT_PASS', 'NVM_MQTT_PASS',
    'FNM_MQTT_PASS', 'VOLTA_MQTT_PASS', 'ASDF_MQTT_PASS']) {
    assert.equal(snapshotOwns(name), false, `${name} is admitted by a wildcard, not by name`);
  }
  for (const name of ['XDG_CONFIG_HOME', 'LC_ALL', 'NVM_DIR', 'VOLTA_HOME']) {
    assert.equal(snapshotOwns(name), true, `${name} must still be inheritable by name`);
  }
  for (const name of ['path', 'Home', 'tmpdir']) {
    assert.equal(snapshotOwns(name), true, `${name} is not recognised as an essential name`);
  }
});

test("the extra-names hatch carries the enqueuing session's own value", () => {
  const session = {
    PATH: '/b', HIMMEL_STOP_QUEUE_ENV_EXTRA: 'ODD_PLATFORM_ROOT, ODD_PLATFORM_TOKEN',
    ODD_PLATFORM_ROOT: '/mine', ODD_PLATFORM_TOKEN: 'shibboleth',
  };
  const snap = snapshotEnv(session);
  assert.equal(snap.ODD_PLATFORM_ROOT, '/mine', 'the hatch did not widen the snapshot');
  assert.equal(snap.ODD_PLATFORM_TOKEN, undefined, 'the hatch wrote a credential into an entry on disk');
  const worker = { PATH: '/a', ODD_PLATFORM_ROOT: '/theirs', HIMMEL_STOP_QUEUE_ENV_EXTRA: 'ODD_PLATFORM_ROOT' };
  assert.equal(jobEnv(snap, worker).ODD_PLATFORM_ROOT, '/mine',
    "the worker's value reached another session's job");
  assert.equal(jobEnv({ PATH: '/b' }, worker).ODD_PLATFORM_ROOT, undefined,
    "the worker's hatch widened another session's job");
  assert.equal(
    snapshotEnv({ HIMMEL_STOP_QUEUE_ENV_EXTRA: 'odd_platform_root', ODD_PLATFORM_ROOT: '/mine' }).ODD_PLATFORM_ROOT,
    '/mine',
  );
});

test('every interpreter the queued end-side hooks name still runs under the allowlist base', () => {
  const env = jobEnv(snapshotEnv(process.env));
  for (const bin of ['node', 'bash', 'bun']) {
    const r = spawnSync(bin, ['--version'], { env, encoding: 'utf8', shell: false });
    if (r.error && bin === 'bun') continue;
    assert.equal(r.status, 0, `${bin} does not run under the allowlist base: ${r.error || r.stderr}`);
  }
});

for (const exitCode of [0, 7]) test(`a real end-side hook still runs to completion under the allowlist base (exit ${exitCode})`, async () => {
  const dir = scratch();
  const REPO = join(HERE, '..', '..');
  const saved = { ...process.env };
  try {
    const sentinel = join(dir, 'collected');
    const state = join(dir, 'state');
    mkdirSync(state, { recursive: true });
    process.env.HIMMEL_REPO = REPO;
    process.env.WHERE_ARE_WE_STATE_DIR = state;
    process.env.HIMMEL_WHERE_ARE_WE = '1';
    process.env.HIMMEL_WHERE_ARE_WE_COLLECT_CMD = `touch '${sentinel.split(sep).join('/')}'${exitCode === 0 ? ` '${join(state, '.refreshed-at').split(sep).join('/')}'` : ''}; exit ${exitCode}`;
    enqueue(dir, {
      name: 'where-are-we-on-end',
      argv: ['bash', join(HERE, 'refresh-where-are-we-on-end.sh'), '__himmel_detached'],
      payload: '',
    });
    await work(dir);
    const row = logRows(dir).find((r) => r.ev === 'ran');
    assert.ok(row, 'the job never ran');
    assert.equal(row.rc, exitCode, `the hook hid its collector result: ${row.stderr || ''}`);
    assert.ok(existsSync(sentinel), 'the hook did no work under the allowlist base');
    assert.equal(existsSync(join(state, '.refreshed-at')), exitCode === 0);
    await work(dir);
    assert.equal(logRows(dir).filter((r) => r.ev === 'ran').length, 1, 'completed nonzero collector must not be retried');
  } finally {
    for (const k of ['HIMMEL_REPO', 'WHERE_ARE_WE_STATE_DIR', 'HIMMEL_WHERE_ARE_WE', 'HIMMEL_WHERE_ARE_WE_COLLECT_CMD']) {
      if (saved[k] === undefined) delete process.env[k]; else process.env[k] = saved[k];
    }
    rmSync(dir, { recursive: true, force: true });
  }
});

test('the escape hatch is documented where the secrets model is', () => {
  const doc = readFileSync(join(HERE, '..', '..', 'docs', 'internals', 'enforcement.md'), 'utf8');
  assert.match(doc, /HIMMEL_STOP_QUEUE_ENV_EXTRA/,
    'enforcement.md does not name the allowlist escape hatch');
});
