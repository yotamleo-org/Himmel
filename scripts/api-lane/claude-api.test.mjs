// claude-api.sh cases, 1 of 4: managed fleet, subscription fallback, alert routing and
// tool grants. Set-up is in testlib-claude-api.mjs.
import { test as nodeTest } from 'node:test';
import { shard } from './testlib-shard.mjs';
const test = shard(nodeTest);
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, readFileSync, readdirSync, rmSync, utimesSync, writeFileSync } from 'node:fs';
import { userInfo } from 'node:os';
import { join } from 'node:path';
import { stationGrant } from './station-fallback.test.mjs';
import {
  PROC, HERE, LAUNCH, STATE, DUMMY, SESSION_ARGV0, HIMMEL_REPO, fixture, managedFixture, managedEvidence,
  closeWithin, termMidCall, controlOf, slotsOf, receiptsOf, pausedAck, FB_ON, FB_OK, CREDIT_LOW, CALL_FAIL,
  alerts, alertText, fbCalls, fbArgs, rows, native, keyNowhere, BUDGET_CAP, chiefBridge, inboxText, waitFile,
  routeFixture, STDIN_ONLY, PROMPT, promptFiles, seenStdin, seenModes, withStdin, promptNowhere, keyFiles,
  launch, DEAD, alive, readyOrExit, HUNG_MS,
} from './testlib-claude-api.mjs';

const SELECTOR_INPUTS = ['supported-models.json'];

test('with five API runs going, a sixth waits, says so and makes no call until one ends', async () => {
  const f = fixture();
  const dir = join(f.dir, '.himmel/state/turns');
  mkdirSync(dir, { recursive: true });
  const holder = spawn('bash', ['-c', '. "$1/../lib/flock.sh"; for n in 1 2 3 4 5; do eval "exec 2$n>>\\"$2/api-$n\\""; himmel_flock -n "2$n" || exit 1; done; echo up; read -r _', '_', HERE, dir], { stdio: ['pipe', 'pipe', 'inherit'] });
  await new Promise((r) => holder.stdout.once('data', r));
  const child = spawn('bash', [LAUNCH, ...f.good], { env: f.env, cwd: HIMMEL_REPO, stdio: ['ignore', 'ignore', 'pipe'] });
  const done = new Promise((r) => child.on('close', r));
  let said = '';
  child.stderr.on('data', (d) => { said += d; });
  await readyOrExit(child, () => said.includes('waiting'));
  await new Promise((r) => setTimeout(r, 1500));
  assert.equal(f.called(), false, said);
  assert.match(said, /all 5 places for api work on this computer are taken; waiting/);
  holder.stdin.end();
  assert.equal(await closeWithin(child, done), 0, said);
  assert.equal(f.called(), true);
});

test('managed API pause precedes credit, fallback and cap overrides', PROC, () => {
  const f = fixture();
  const managed = managedFixture(f);
  const r = f.run(f.good, { ...managed, FLEET_CAP_OK: '1', FLEET_CONTROL_HELD: 'true', HIMMEL_API_FALLBACK: 'on' });
  assert.equal(r.status, 10, r.stderr);
  assert.match(r.stderr, /fleet-paused/);
  assert.equal(f.called(), false);
  assert.equal(JSON.parse(readFileSync(managed.FLEET_LAUNCH_MANIFEST)).workers.length, 0);
  managedEvidence(f, 'api-paused');
});

test('managed funded API commits exact ownership and releases it on a terminal call', PROC, () => {
  const f = fixture();
  const managed = managedFixture(f, true);
  const r = f.run(f.good, managed);
  assert.equal(r.status, 0, r.stderr);
  assert.equal(JSON.parse(r.stdout).result, 'hi');
  assert.equal(f.called(), true);
  const control = JSON.parse(readFileSync(join(f.dir, 'fleet-control.json')));
  assert.match(readFileSync(f.paths.env, 'utf8'), /launch_markers=0/);
  assert.deepEqual(control.attempts, {});
  assert.equal(readdirSync(f.env.HIMMEL_FLEET_SLOTS).filter(n => !n.startsWith('.')).length, 0);
  const receipts = readFileSync(join(f.dir, '.himmel/launch-refusals.jsonl'), 'utf8').trim().split('\n').map(JSON.parse);
  assert.equal(new Set(receipts.map(r => r.attempt_id)).size, 1);
  assert.equal(receipts.at(-1).outcome, 'complete');
  assert.ok(receipts.at(-1).owner.boot);
  assert.ok(receipts.at(-1).owner.start);
  managedEvidence(f, 'api-complete');
});

test('managed API reservation racing pause in another chief refuses before the call', PROC, async () => {
  const f = fixture();
  const managed = managedFixture(f, true);
  const successor = join(f.dir, 'successor.fleet.json');
  writeFileSync(successor, readFileSync(managed.FLEET_LAUNCH_MANIFEST));
  const hold = join(f.dir, 'hold');
  const ready = join(f.dir, 'reserved');
  const hook = join(f.dir, 'admission-hook');
  writeFileSync(hold, '');
  writeFileSync(hook, `#!/bin/bash\n[ "$1" = admission-complete ] || exit 0\ntouch '${ready}'\nfor i in {1..400}; do [ -e '${hold}' ] || exit 0; sleep .02; done\nexit 1\n`, { mode: 0o700 });
  const child = spawn('bash', [LAUNCH, ...f.good], { env: { ...f.env, ...managed, FLEET_LAUNCH_MANIFEST: successor, FLEET_ADMIT_TEST_HOOK: hook }, stdio: 'ignore' });
  const done = new Promise(r => child.on('close', r));
  try {
    const until = Date.now() + 15000;
    while (!existsSync(ready) && Date.now() < until) await new Promise(r => setTimeout(r, 20));
    assert.ok(existsSync(ready), 'API preflight reached its real reservation barrier');
    const pause = spawnSync('bash', [join(HIMMEL_REPO, 'scripts/handover/chief-kit/fleet-manifest.sh'), 'control', 'set', managed.FLEET_LAUNCH_MANIFEST, '--mode', 'paused', '--expect-gen', '2'], { env: f.env, encoding: 'utf8' });
    assert.equal(pause.status, 0, pause.stderr);
    rmSync(hold);
    assert.equal(await closeWithin(child, done), 10);
    assert.equal(f.called(), false);
    assert.equal(readdirSync(f.env.HIMMEL_FLEET_SLOTS).filter(n => !n.startsWith('.')).length, 0);
    const owners = spawnSync('bash', [join(HIMMEL_REPO, 'scripts/handover/chief-kit/fleet-manifest.sh'), 'runtime', 'owners', '--manifest', managed.FLEET_LAUNCH_MANIFEST], { env: f.env, encoding: 'utf8' });
    assert.equal(owners.status, 0, owners.stderr);
    assert.deepEqual(JSON.parse(owners.stdout), []);
    managedEvidence(f, 'api-reservation-paused', { successor: JSON.parse(readFileSync(successor)) });
  } finally {
    rmSync(hold, { force: true });
    child.kill('SIGTERM');
    await closeWithin(child, done);
  }
});

test('managed API commitment is visible to pause until its terminal call is reaped', PROC, async () => {
  const f = fixture();
  const managed = managedFixture(f, true);
  const hold = join(f.dir, 'call-hold');
  writeFileSync(hold, '');
  const child = spawn('bash', [LAUNCH, ...f.good], { env: { ...f.env, ...managed, STUB_HOLD: hold }, stdio: 'ignore' });
  const done = new Promise(r => child.on('close', r));
  const writer = join(HIMMEL_REPO, 'scripts/handover/chief-kit/fleet-manifest.sh');
  try {
    await readyOrExit(child, f.called);
    assert.ok(f.called(), 'stub call started only after commitment');
    const pause = spawnSync('bash', [writer, 'control', 'set', managed.FLEET_LAUNCH_MANIFEST, '--mode', 'paused', '--expect-gen', '2'], { env: f.env, encoding: 'utf8' });
    assert.equal(pause.status, 0, pause.stderr);
    const ack = spawnSync('bash', [writer, 'control', 'ack', managed.FLEET_LAUNCH_MANIFEST], { env: f.env, encoding: 'utf8' });
    assert.equal(ack.status, 0, ack.stderr);
    assert.equal(JSON.parse(ack.stdout).quiescent, false);
    assert.equal(JSON.parse(ack.stdout).in_flight.length, 1);
    managedEvidence(f, 'api-in-flight-ack', { acknowledgement: JSON.parse(ack.stdout) });
    rmSync(hold);
    assert.equal(await closeWithin(child, done, HUNG_MS), 0);
  } finally {
    rmSync(hold, { force: true });
    child.kill('SIGTERM');
    await closeWithin(child, done);
  }
});

test('an API call from inside a live managed worker joins its attempt and leaves it live', PROC, () => {
  const f = fixture();
  const managed = managedFixture(f, true);
  const writer = join(HIMMEL_REPO, 'scripts/handover/chief-kit/fleet-manifest.sh');
  const runtime = (op) => spawnSync('bash', [writer, 'runtime', op, '--doc', managed.WORKER_SESSION_DOC, '--manifest', managed.FLEET_LAUNCH_MANIFEST,
    '--name', 'TEST-1-N1-api', '--attempt-id', 'worker', '--pid', String(process.pid)], { env: f.env, encoding: 'utf8' });
  assert.equal(runtime('begin').status, 0);
  const stamp = spawnSync('bash', [join(HIMMEL_REPO, 'scripts/lib/usage-preflight.sh')], { env: { ...f.env,
    FLEET_LAUNCH_DOC: managed.WORKER_SESSION_DOC, FLEET_LAUNCH_MANIFEST: managed.FLEET_LAUNCH_MANIFEST, FLEET_LAUNCH_ATTEMPT: 'worker',
    CADENCE_USAGE_LAUNCH: '1', CADENCE_USAGE_WORKER: 'TEST-1-N1-api', CADENCE_USAGE_CALLER_PID: String(process.pid),
    CADENCE_USAGE_LANE: 'native', CADENCE_USAGE_CACHE: join(f.dir, 'missing-cache') }, encoding: 'utf8' });
  assert.match(stamp.stdout, /PROCEED|BANK-STALE|BANK-UNKNOWN/, stamp.stderr);
  const commit = runtime('commit');
  assert.equal(commit.status, 0, commit.stderr);
  const before = JSON.parse(readFileSync(join(f.dir, 'fleet-control.json'))).attempts;
  const r = f.run(f.good, { ...managed, WORKER_SESSION_ATTEMPT_ID: 'worker' });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(f.called(), true);
  assert.deepEqual(JSON.parse(readFileSync(join(f.dir, 'fleet-control.json'))).attempts, before);
  assert.equal(before.worker.phase, 'committed');
});

test('a managed API call stopped by TERM mid-call leaves no attempt, no slot and a quiescent pause', PROC, async () => {
  const f = fixture();
  const managed = managedFixture(f, true);
  const { code, stub } = await termMidCall(f, managed);
  try {
    assert.equal(code, 143);
    assert.equal(alive(stub), false, 'the call outlived its terminated launcher');
    assert.deepEqual(controlOf(f).attempts, {});
    assert.deepEqual(slotsOf(f), []);
    assert.equal(receiptsOf(f).at(-1).outcome, 'complete');
    const ack = pausedAck(f, managed);
    assert.equal(ack.quiescent, true);
    assert.deepEqual([ack.in_flight, ack.unknown], [[], []]);
  } finally { if (alive(stub)) process.kill(stub, 'SIGKILL'); }
});

test('a managed API call that ignores TERM and has a subprocess is ended by the KILL and leaves nothing behind', PROC, async () => {
  const f = fixture();
  const managed = managedFixture(f, true);
  const { code, stub, sub } = await termMidCall(f, managed, { STUB_IGNORE_TERM: '1', STUB_CHILD: '1' });
  try {
    assert.equal(code, 143);
    assert.equal(alive(stub), false, 'the call outlived its terminated launcher');
    assert.equal(alive(sub), false, 'a subprocess of the call outlived its terminated launcher');
    assert.deepEqual(controlOf(f).attempts, {});
    assert.deepEqual(slotsOf(f), []);
    assert.equal(pausedAck(f, managed).quiescent, true);
  } finally { for (const p of [stub, sub]) if (p && alive(p)) process.kill(p, 'SIGKILL'); }
});

test('a managed API call stopped by TERM with a process of its tree that stays in the table leaves the attempt unknown', PROC, async () => {
  const f = fixture();
  const managed = managedFixture(f, true);
  const holder = spawn('python3', ['-c', 'import os, time\npid = os.fork()\nif pid == 0:\n    os._exit(0)\nprint(pid, flush=True)\ntime.sleep(600)'], { stdio: ['ignore', 'pipe', 'ignore'] });
  let stub = 0;
  try {
    const zombie = await new Promise((resolve, reject) => {
      const timer = setTimeout(() => reject(new Error('the zombie holder printed no pid')), HUNG_MS);
      holder.once('error', (e) => { clearTimeout(timer); reject(e); });
      holder.stdout.once('data', d => { clearTimeout(timer); resolve(Number(String(d).trim())); });
    });
    const bin = join(f.dir, 'bin');
    mkdirSync(bin);
    const real = spawnSync('bash', ['-c', 'command -v pgrep'], { env: f.env, encoding: 'utf8' }).stdout.trim();
    assert.ok(real, 'pgrep is on the PATH');
    writeFileSync(join(bin, 'pgrep'), '#!/bin/bash\n[ "$1" = -P ] && [ "$2" != "$ZOMBIE_PID" ] && { echo "$ZOMBIE_PID"; exit 0; }\nexec "$REAL_PGREP" "$@"\n', { mode: 0o700 });
    const run = await termMidCall(f, managed, { PATH: `${bin}:${f.env.PATH}`, ZOMBIE_PID: String(zombie), REAL_PGREP: real });
    stub = run.stub;
    assert.equal(run.code, 143);
    assert.equal(alive(stub), false, 'the call outlived its terminated launcher');
    assert.deepEqual(Object.values(controlOf(f).attempts).map(a => a.phase), ['unknown']);
    assert.equal(slotsOf(f).length, 1);
    assert.equal(receiptsOf(f).at(-1).outcome, 'indeterminate');
    const ack = pausedAck(f, managed);
    assert.equal(ack.quiescent, false);
    assert.equal(ack.unknown.length, 1);
  } finally {
    holder.kill('SIGKILL');
    if (stub && alive(stub)) process.kill(stub, 'SIGKILL');
  }
});

test('funded API account proceeds while the native bank is exhausted; child sees an isolated env', () => {
  const f = fixture();
  const r = f.run(f.good, { CLAUDE_CODE_OAUTH_TOKEN: 'oauth-dummy', ANTHROPIC_BASE_URL: 'https://evil.example' });
  assert.equal(r.status, 0, r.stderr);
  const seen = readFileSync(f.paths.env, 'utf8');
  assert.match(seen, /^key_present=1$/m);
  assert.match(seen, /^base_url=https:\/\/api\.anthropic\.com$/m);
  assert.match(seen, /^oauth=$/m);
  assert.match(seen, /^lane_on=$/m);
  assert.match(seen, /^scrub=1$/m);
  assert.match(seen, /--max-budget-usd 0\.10/);
  assert.match(seen, /--output-format json/);
  const row = f.status();
  assert.equal(row.reserved_usd, '0.000000');
  assert.equal(row.spent_est_usd, '0.012345');
});

test('the launch record carries branch, head and PR; absent keys are empty and null', () => {
  const f = fixture();
  assert.equal(f.run(f.good, { HIMMEL_API_BRANCH: 'feat/x"y', HIMMEL_API_HEAD: 'abc123def', HIMMEL_API_PR: '3300' }).status, 0);
  const rec = JSON.parse(f.record().trim());
  assert.equal(rec.branch, 'feat/x"y');
  assert.equal(rec.head, 'abc123def');
  assert.equal(rec.pr, 3300);
  assert.equal(rec.cost_usd, '0.012345');
  for (const bad of ['03300', 'abc3300', '12x']) {
    const h = fixture();
    assert.equal(h.run(h.good, { HIMMEL_API_PR: bad }).status, 0);
    assert.equal(JSON.parse(h.record().trim()).pr, null, bad);
  }
  const bh = fixture();
  assert.equal(bh.run(bh.good, { HIMMEL_API_HEAD: 'refs/heads/abc' }).status, 0);
  assert.equal(JSON.parse(bh.record().trim()).head, '');
  const g = fixture();
  assert.equal(g.run().status, 0);
  const bare = JSON.parse(g.record().trim());
  assert.equal(bare.branch, '');
  assert.equal(bare.pr, null);
});

test('judge j2229c: the harness hand-off names (LQ_API_*) never reach claude', () => {
  const f = fixture();
  const r = f.run(f.good, { LQ_API_KEY: DUMMY, LQ_API_ACCOUNT: 'B', LQ_API_KEY_ID: 'key-b', LQ_API_LANE: 'on' });
  assert.equal(r.status, 0, r.stderr);
  assert.match(readFileSync(f.paths.env, 'utf8'), /^lq_api=0$/m);
});

test('a refused call (an invalid account) sends one alert and re-runs the prompt once on the subscription, native auth, no key', () => {
  const f = fixture();
  stationGrant(f.dir);
  const r = f.run(f.good, { ...FB_ON, HIMMEL_API_KIND: 'eval', HIMMEL_API_ACCOUNT: 'E', STUB_FB_OUT: FB_OK, CLAUDE_CODE_OAUTH_TOKEN: 'oauth-dummy',
    ANTHROPIC_BASE_URL: 'https://evil.example', ANTHROPIC_ORG_A_KEY: DUMMY, LQ_API_KEY: DUMMY, CLAUDECODE: '1' },
  { argv0: SESSION_ARGV0 });
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stderr, /HIMMEL_API_ACCOUNT must be/);
  assert.equal(r.stdout, FB_OK);
  assert.equal(f.called(), false, 'the API call must not run');
  assert.equal(fbCalls(f), 1);
  const seen = readFileSync(`${f.paths.env}.fb`, 'utf8');
  for (const want of [/^key_present=0$/m, /^base_url=$/m, /^oauth=oauth-dummy$/m, /^org_keys=0$/m, /^lq_api=0$/m])
    assert.match(seen, want);
  const full = readFileSync(`${f.paths.env}.fb.full`, 'utf8');
  assert.ok(!/^(ANTHROPIC_|HIMMEL_API_|LQ_API_|CLAUDECODE=)/m.test(full), 'an API, lane or session var reached the fallback');
  assert.deepEqual(full.match(/^CLAUDE_CODE_[A-Z0-9_]+(?==)/gm).sort(), ['CLAUDE_CODE_OAUTH_TOKEN', 'CLAUDE_CODE_SUBPROCESS_ENV_SCRUB']);
  const args = fbArgs(f);
  assert.deepEqual(args.slice(0, 6), ['-p', 'say hi', '--model', 'claude-haiku-5-5', '--permission-mode', 'plan']);
  assert.ok(args.join(' ').includes('--max-budget-usd 0.10') && args.join(' ').includes('--output-format json'), args.join(' '));
  assert.ok(!args.includes('bypassPermissions'));
  const a = alerts(f);
  assert.equal(a.length, 1);
  assert.match(alertText(f), /refused/);
  assert.match(alertText(f), /HIMMEL_API_ACCOUNT must be/);
  assert.match(alertText(f), /fallback: running on the subscription/);
  const fb = rows(f).at(-1);
  assert.equal(fb.lane, 'sub-fallback');
  assert.equal(fb.outcome, 'sub-fallback');
  assert.equal(fb.api_class, 'refused');
  assert.equal(fb.api_rc, 2);
  assert.equal(fb.rc, 0);
  assert.equal(fb.cost_usd, '');
  assert.equal(fb.sub_cost_usd, '0.500000');
  keyNowhere(f, r);
});

test('a credit-low answer (exit 6) alerts once and falls back; the API row and the fallback row are both recorded', () => {
  const f = fixture();
  const r = f.run(f.good, { ...FB_ON, STUB_OUT: CREDIT_LOW, STUB_RC: '1', STUB_FB_OUT: FB_OK });
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stderr, /credit exhausted/);
  assert.equal(r.stdout, FB_OK);
  assert.equal(f.called(), true);
  assert.equal(fbCalls(f), 1);
  assert.match(readFileSync(`${f.paths.env}.fb`, 'utf8'), /^key_present=0$/m);
  assert.equal(alerts(f).length, 1);
  assert.match(alertText(f), /rejected/);
  assert.match(alertText(f), /account A/);
  const [api, fb] = rows(f);
  assert.equal(api.outcome, 'exhausted');
  assert.equal(fb.lane, 'sub-fallback');
  assert.equal(fb.api_rc, 6);
  assert.equal(fb.api_class, 'rejected');
  keyNowhere(f, r);
});

test('a failed call alerts once and falls back; a failing fallback returns its own code', () => {
  const f = fixture();
  const r = f.run(f.good, { ...FB_ON, STUB_OUT: CALL_FAIL, STUB_RC: '1', STUB_FB_OUT: FB_OK });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(fbCalls(f), 1);
  assert.equal(alerts(f).length, 1);
  assert.match(alertText(f), /call-failed/);
  assert.ok(!alertText(f).includes('boom'), 'the call result text reached the alert');
  assert.equal(rows(f).at(-1).api_class, 'call-failed');
  keyNowhere(f, r);
  const g = fixture();
  const bad = g.run(g.good, { ...FB_ON, STUB_OUT: CALL_FAIL, STUB_RC: '1', STUB_FB_OUT: CALL_FAIL, STUB_FB_RC: '3' });
  assert.equal(bad.status, 3);
  assert.equal(rows(g).at(-1).outcome, 'sub-fallback-failed');
});

test('a budget-capped judge call alerts the chief inbox and does not page the operator', () => {
  const f = fixture();
  stationGrant(f.dir);
  const root = chiefBridge(f, ['test-chief']);
  const r = f.run(f.good, { ...FB_ON, HIMMEL_API_KIND: 'judge', BRIDGE_ROOT: root, HIMMEL_CONSOLE_NAME: 'test-chief', STUB_OUT: BUDGET_CAP, STUB_RC: '1', STUB_FB_OUT: FB_OK });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(alerts(f).length, 0, 'the operator was paged for a chief-actionable failure');
  const line = inboxText(root, 'test-chief');
  assert.match(line, /\[api-lane call-failed\]/);
  assert.match(line, /kind judge, account A, call-failed \(exit 1\): the call exited 1 \(error_max_budget_usd\)/);
  assert.match(line, /fallback: running on the subscription/);
  assert.equal(line.trim().split('\n').length, 1);
  keyNowhere(f, r);
});

test('with no HIMMEL_CONSOLE_NAME the newest armed chief gets the call-failed alert', () => {
  const f = fixture();
  const root = chiefBridge(f, ['old-chief', 'new-chief']);
  const stamp = (n, hb) => writeFileSync(join(root, 'consoles', `${n}.md.wait`), `hb=${hb} pid=1 key=k tick=ok state=waiting\n`);
  const now = Math.floor(Date.now() / 1000);
  stamp('old-chief', now - 100);
  stamp('new-chief', now - 5);
  const r = f.run(f.good, { BRIDGE_ROOT: root, STUB_OUT: CALL_FAIL, STUB_RC: '1' });
  assert.equal(r.status, 1, r.stderr);
  assert.equal(alerts(f).length, 0);
  assert.match(inboxText(root, 'new-chief'), /call-failed/);
  assert.equal(inboxText(root, 'old-chief'), '');
});

test('a named chief whose waiter exited on a non-wake reason, or whose wait file has no state, cannot swallow the alert', () => {
  for (const tail of ['state=exited exit=stream-stop', 'state=exited exit=signal', 'state=exited', 'exit=wake-inbox']) {
    const f = fixture();
    const root = chiefBridge(f, ['gone-chief']);
    waitFile(root, 'gone-chief', tail);
    const r = f.run(f.good, { BRIDGE_ROOT: root, HIMMEL_CONSOLE_NAME: 'gone-chief', STUB_OUT: BUDGET_CAP, STUB_RC: '1' });
    assert.equal(r.status, 1, r.stderr);
    assert.equal(alerts(f).length, 1, tail);
    assert.equal(inboxText(root, 'gone-chief'), '', tail);
  }
});

test('the freshest heartbeat is skipped when its waiter exited: the alert goes to the armed chief, or pages the operator', () => {
  const f = fixture();
  const root = chiefBridge(f, ['a-armed-chief', 'z-exited-chief']);
  writeFileSync(join(root, 'consoles', 'a-armed-chief.md.wait'), `hb=${Math.floor(Date.now() / 1000) - 300} pid=1 key=k tick=ok state=waiting\n`);
  waitFile(root, 'z-exited-chief', 'state=exited exit=stream-stop');
  const r = f.run(f.good, { BRIDGE_ROOT: root, STUB_OUT: BUDGET_CAP, STUB_RC: '1' });
  assert.equal(r.status, 1, r.stderr);
  assert.equal(alerts(f).length, 0);
  assert.match(inboxText(root, 'a-armed-chief'), /call-failed/);
  assert.equal(inboxText(root, 'z-exited-chief'), '');
  const g = fixture();
  const only = chiefBridge(g, ['z-exited-chief']);
  waitFile(only, 'z-exited-chief', 'state=exited exit=signal');
  assert.equal(g.run(g.good, { BRIDGE_ROOT: only, STUB_OUT: BUDGET_CAP, STUB_RC: '1' }).status, 1);
  assert.equal(alerts(g).length, 1);
  assert.equal(inboxText(only, 'z-exited-chief'), '');
});

test('a waiter that exited on a wake reason is still armed and takes the alert', () => {
  const f = fixture();
  const root = chiefBridge(f, ['wake-chief']);
  waitFile(root, 'wake-chief', 'state=exited exit=wake-inbox');
  const r = f.run(f.good, { BRIDGE_ROOT: root, HIMMEL_CONSOLE_NAME: 'wake-chief', STUB_OUT: BUDGET_CAP, STUB_RC: '1' });
  assert.equal(r.status, 1, r.stderr);
  assert.equal(alerts(f).length, 0);
  assert.match(inboxText(root, 'wake-chief'), /call-failed/);
});

test('a named chief whose waiter heartbeat is stale cannot swallow the alert: it pages the operator', () => {
  const f = fixture();
  const root = chiefBridge(f, ['stale-chief'], 7200);
  const r = f.run(f.good, { BRIDGE_ROOT: root, HIMMEL_CONSOLE_NAME: 'stale-chief', STUB_OUT: BUDGET_CAP, STUB_RC: '1' });
  assert.equal(r.status, 1, r.stderr);
  assert.equal(alerts(f).length, 1);
  assert.equal(inboxText(root, 'stale-chief'), '');
});

test('a stale named chief hands the alert to a fresh armed chief instead of paging the operator', () => {
  const f = fixture();
  const root = chiefBridge(f, ['stale-chief'], 7200);
  writeFileSync(join(root, 'consoles', 'zfresh-chief.md'), '');
  writeFileSync(join(root, 'consoles', 'zfresh-chief.md.wait'), `hb=0${Math.floor(Date.now() / 1000) - 5} pid=1 key=k tick=ok state=waiting\n`);
  const r = f.run(f.good, { BRIDGE_ROOT: root, HIMMEL_CONSOLE_NAME: 'stale-chief', STUB_OUT: BUDGET_CAP, STUB_RC: '1' });
  assert.equal(r.status, 1, r.stderr);
  assert.equal(alerts(f).length, 0);
  assert.equal(inboxText(root, 'stale-chief'), '');
  assert.match(inboxText(root, 'zfresh-chief'), /call-failed/);
});

test('a call-failed alert with no chief inbox still pages the operator', () => {
  const f = fixture();
  const root = chiefBridge(f, []);
  const r = f.run(f.good, { BRIDGE_ROOT: root, HIMMEL_CONSOLE_NAME: 'gone-chief', STUB_OUT: BUDGET_CAP, STUB_RC: '1' });
  assert.equal(r.status, 1, r.stderr);
  assert.equal(alerts(f).length, 1);
  assert.match(alertText(f), /call-failed/);
  assert.equal(existsSync(join(root, 'consoles', 'gone-chief.md')), false, 'a missing chief inbox was created');
});

test('a live T3 chief takes a call failure before an armed inbox or the operator', () => {
  for (const [t3Rc, output, paged] of [[0, BUDGET_CAP, 0], [1, BUDGET_CAP, 1], [0, CREDIT_LOW, 1]]) {
    const f = fixture();
    const root = chiefBridge(f, ['test-chief']);
    const bin = join(f.dir, 'bin');
    const bun = join(bin, 'bun');
    const log = join(f.dir, 't3.log');
    mkdirSync(bin, { recursive: true });
    writeFileSync(join(root, 'consoles', 'live-chief.json'), '{}');
    writeFileSync(bun, '#!/bin/bash\n[ "$3" = alert ] || exit 2\n[ -z "$ANTHROPIC_API_KEY" ] || exit 1\ncat > "$T3_LOG"\nexit "$T3_RC"\n', { mode: 0o700 });
    f.run(f.good, { BRIDGE_ROOT: root, HIMMEL_CONSOLE_NAME: 'test-chief', PATH: `${bin}:${f.env.PATH}`,
      T3_SEND_BIN: bun, T3_RC: String(t3Rc), T3_LOG: log, STUB_OUT: output, STUB_RC: '1' });
    if (output === CREDIT_LOW) assert.equal(existsSync(log), false);
    else assert.match(readFileSync(log, 'utf8'), /^\[api-lane call-failed\]/);
    assert.equal(alerts(f).length, paged);
    assert.equal(inboxText(root, 'test-chief'), '');
  }
});

test('an operator-actionable failure (credit gone, key rejected) pages the operator even with a chief inbox', () => {
  for (const out of [CREDIT_LOW, JSON.stringify({ type: 'result', is_error: true, result: 'Invalid API key' })]) {
    const f = fixture();
    const root = chiefBridge(f, ['test-chief']);
    const r = f.run(f.good, { BRIDGE_ROOT: root, HIMMEL_CONSOLE_NAME: 'test-chief', STUB_OUT: out, STUB_RC: '1' });
    assert.equal(r.status, 6, r.stderr);
    assert.equal(alerts(f).length, 1, out);
    assert.match(alertText(f), /rejected/);
    assert.equal(inboxText(root, 'test-chief'), '', 'an operator-actionable alert reached the chief inbox');
  }
});

test('every account out of credit still pages the operator, chief inbox present', () => {
  const f = fixture();
  const root = chiefBridge(f, ['test-chief']);
  const marked = spawnSync(process.execPath, [STATE, 'exhausted'], { env: { ...f.env, HIMMEL_API_ACCOUNT: 'B' }, encoding: 'utf8' });
  assert.equal(marked.status, 0, marked.stderr);
  const r = launch(keyFiles(f), { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'bulk', HIMMEL_API_JOB_ID: 'job-all-dry',
    BRIDGE_ROOT: root, HIMMEL_CONSOLE_NAME: 'test-chief', STUB_DEAD_TAILS: 'AAAA', STUB_DEAD_OUT: DEAD });
  assert.equal(r.status, 6, r.stderr);
  assert.doesNotMatch(r.stderr, /rotating this call/);
  assert.equal(alerts(f).length, 1);
  assert.match(alertText(f), /rejected/);
  assert.equal(inboxText(root, 'test-chief'), '', 'an all-accounts-exhausted alert reached the chief inbox');
});

test('the alert-routing tests give the same answer when the caller TMPDIR is outside the guard scratch', () => {
  const home = userInfo().homedir;
  const r = spawnSync(process.execPath, ['--test', '--test-reporter=spec', '--test-name-pattern=^(a budget-capped judge call alerts|a stale named chief hands)', join(HERE, 'claude-api.test.mjs')], {
    env: { PATH: process.env.PATH, HOME: home, TMPDIR: home }, encoding: 'utf8' });
  assert.equal(r.status, 0, `${r.error ?? ''}${r.stderr ?? ''}${(r.stdout ?? '').slice(-2000)}`);
  assert.match(r.stdout, /ℹ pass 2\b/);
});

test('a call granted Edit, Write or Bash re-runs only after a refusal before any request; a run that started is never replayed', () => {
  for (const tools of ['Read,Edit', 'Write', 'Read,Grep,Bash']) {
    const f = fixture();
    const r = f.run(f.good, { ...FB_ON, HIMMEL_API_TOOLS: tools, STUB_OUT: CALL_FAIL, STUB_RC: '1', STUB_FB_OUT: FB_OK });
    assert.equal(r.status, 1, tools);
    assert.equal(fbCalls(f), 0, `${tools}: a failed run that may have changed files was replayed`);
    assert.equal(alerts(f).length, 1, tools);
    assert.match(alertText(f), /fallback: not run: the call could change files/, tools);
    const g = fixture();
    assert.equal(g.run(g.good, { ...FB_ON, HIMMEL_API_TOOLS: tools, STUB_OUT: CREDIT_LOW, STUB_RC: '1', STUB_FB_OUT: FB_OK }).status, 6, tools);
    assert.equal(fbCalls(g), 0, `${tools}: a rejection on a later turn could follow an edit, so exit 6 is not replayed`);
    assert.match(alertText(g), /fallback: not run: the call could change files/, tools);
    const h = fixture();
    assert.equal(h.run(h.good, { ...FB_ON, HIMMEL_API_TOOLS: tools, HIMMEL_API_ACCOUNT: 'E', STUB_FB_OUT: FB_OK }).status, 0, tools);
    assert.equal(fbCalls(h), 1, `${tools}: a refusal (exit 2) re-runs`);
  }
  const k = fixture();
  assert.equal(k.run(k.good, { ...FB_ON, HIMMEL_API_TOOLS: 'Read,Glob,Grep', STUB_OUT: CALL_FAIL, STUB_RC: '1', STUB_FB_OUT: FB_OK }).status, 0);
  assert.equal(fbCalls(k), 1, 'a read-only grant keeps the fallback on a failed run');
});

test('a TERM to the launcher after its call ended is a caller stop: no alert, no subscription replay, even read-only', () => {
  const f = fixture();
  const r = f.run(f.good, { ...FB_ON, HIMMEL_API_TOOLS: 'Read,Glob,Grep', STUB_TERM: '1', STUB_FB_OUT: FB_OK });
  assert.equal(r.status, 143, r.stderr);
  assert.equal(fbCalls(f), 0, 'a stopped call was replayed on the subscription');
  assert.deepEqual(alerts(f), [], 'a stop raised an alert');
  assert.equal(f.status().reserved_usd, '0.000000', 'the reservation is still held');
});

test('a stop that lands while the alert is sent ends the failure path before the fallback runs', () => {
  const f = fixture();
  const r = f.run(f.good, { ...FB_ON, HIMMEL_API_TOOLS: 'Read,Glob,Grep', STUB_OUT: CALL_FAIL, STUB_RC: '1', STUB_FB_OUT: FB_OK, ALERT_TERM_PARENT: '1' });
  assert.equal(r.status, 1, r.stderr);
  assert.match(r.stderr, /stopped by its caller; the fallback was not run/);
  assert.equal(fbCalls(f), 0, 'the fallback ran after a stop');
  assert.equal(alerts(f).length, 1);
});

test('the call watchdog ending a hung read-only call is a failed call: one alert, one subscription re-run', () => {
  const f = fixture();
  const hold = join(f.dir, 'hold'); writeFileSync(hold, '');
  try {
    const r = f.run(f.good, { ...FB_ON, HIMMEL_API_TOOLS: 'Read,Glob,Grep', STUB_HOLD: hold, HIMMEL_API_CALL_TIMEOUT_S: '1', STUB_FB_OUT: FB_OK });
    assert.equal(r.status, 0, r.stderr);
    assert.equal(r.stdout, FB_OK);
    assert.match(r.stderr, /the call hit the call timeout/);
    assert.equal(fbCalls(f), 1);
    assert.equal(alerts(f).length, 1);
    assert.match(alertText(f), /call timeout/);
    assert.equal(f.status().reserved_usd, '0.000000');
  } finally { rmSync(hold, { force: true }); }
});

test('a subscription preflight refusal runs no fallback, the alert names it and the original code stands', () => {
  const f = fixture();
  stationGrant(f.dir);
  native(f, 100);
  const r = f.run(f.good, { ...FB_ON, HIMMEL_API_KIND: 'eval', HIMMEL_API_ACCOUNT: 'E' });
  assert.equal(r.status, 2);
  assert.equal(fbCalls(f), 0);
  assert.equal(alerts(f).length, 1);
  assert.match(alertText(f), /SKIPPED-BANK/);
  const g = fixture();
  native(g, 100);
  const six = g.run(g.good, { ...FB_ON, STUB_OUT: CREDIT_LOW, STUB_RC: '1' });
  assert.equal(six.status, 6);
  assert.equal(fbCalls(g), 0);
  const h = fixture();
  native(h, 10);
  assert.equal(h.run(h.good, { ...FB_ON, HIMMEL_API_ACCOUNT: 'E', STUB_FB_OUT: FB_OK }).status, 0);
  assert.equal(fbCalls(h), 1, 'PROCEED runs the fallback');
});

test('one alert per kind and class per hour; a new class or an hour later alerts again', () => {
  const f = fixture();
  stationGrant(f.dir);
  for (let i = 0; i < 2; i++) assert.equal(f.run(f.good, { ...FB_ON, HIMMEL_API_KIND: 'eval', HIMMEL_API_ACCOUNT: 'E' }).status, 0);
  assert.equal(alerts(f).length, 1, 'the second refusal within the hour alerted again');
  assert.equal(fbCalls(f), 2, 'the rate limit holds the alert, never the fallback');
  assert.equal(f.run(f.good, { ...FB_ON, HIMMEL_API_KIND: 'eval', STUB_OUT: CREDIT_LOW, STUB_RC: '1' }).status, 0);
  assert.equal(alerts(f).length, 2);
  const old = (Date.now() - 2 * 3600 * 1000) / 1000;
  for (const s of readdirSync(join(f.dir, 'alerts'))) utimesSync(join(f.dir, 'alerts', s), old, old);
  assert.equal(f.run(f.good, { ...FB_ON, HIMMEL_API_KIND: 'eval', HIMMEL_API_ACCOUNT: 'E' }).status, 0);
  assert.equal(alerts(f).length, 3);
});

test('a failed alert send writes no stamp, so the next failure inside the hour alerts again', () => {
  const f = fixture();
  stationGrant(f.dir);
  assert.equal(f.run(f.good, { ...FB_ON, HIMMEL_API_KIND: 'eval', HIMMEL_API_ACCOUNT: 'E', ALERT_RC: '1' }).status, 0);
  assert.equal(f.run(f.good, { ...FB_ON, HIMMEL_API_KIND: 'eval', HIMMEL_API_ACCOUNT: 'E' }).status, 0);
  assert.equal(alerts(f).length, 2, 'a failed send muted the next alert');
});

test('HIMMEL_API_FALLBACK=off still alerts but runs no fallback; a malformed request never falls back', () => {
  const f = fixture();
  const r = f.run(f.good, { HIMMEL_API_LANE: '', HIMMEL_API_KIND: 'eval' });
  assert.equal(r.status, 2);
  assert.equal(fbCalls(f), 0);
  assert.equal(alerts(f).length, 1);
  assert.match(alertText(f), /fallback: off/);
  const g = fixture();
  assert.equal(g.run([...g.good, '--bogus'], { ...FB_ON, HIMMEL_API_KIND: 'eval' }).status, 2);
  assert.equal(fbCalls(g), 0);
  assert.equal(alerts(g).length, 1);
  const noPrint = ['--model', 'claude-haiku-5-5', '--permission-mode', 'plan', '--max-budget-usd', '0.10', 'hi'];
  for (const [args, env] of [[noPrint, {}], [null, { HIMMEL_API_KIND: 'bad kind' }], [null, { HIMMEL_API_CACHE_TTL: '9h' }],
    [null, { HIMMEL_API_JOB_ID: 'bad id' }], [null, { HIMMEL_API_TOOLS: 'Bash(*)' }]]) {
    const m = fixture();
    const run = m.run(args ?? m.good, { ...FB_ON, HIMMEL_API_LANE: '', ...env });
    assert.equal(run.status, 2);
    assert.equal(fbCalls(m), 0, JSON.stringify(env));
    assert.match(run.stderr, /fallback: not run: the request itself was refused/);
  }
});

test('HIMMEL_API_FALLBACK unset or any value but on is off: no fallback, no sub-fallback row; on still runs it', () => {
  for (const [value, want] of [[undefined, /fallback: off \(HIMMEL_API_FALLBACK unset: default off\)/],
    ['', /fallback: off \(HIMMEL_API_FALLBACK unset: default off\)/], ['On', /fallback: off \(HIMMEL_API_FALLBACK=On is not on\)/],
    ['yes', /fallback: off \(HIMMEL_API_FALLBACK=yes is not on\)/]]) {
    const f = fixture();
    native(f, 10);
    const r = f.run(f.good, { HIMMEL_API_FALLBACK: value, HIMMEL_API_KIND: 'eval', HIMMEL_API_ACCOUNT: 'E', STUB_FB_OUT: FB_OK });
    assert.equal(r.status, 2, `${value}: ${r.stderr}`);
    assert.equal(fbCalls(f), 0, `${value}: the subscription ran`);
    assert.ok(!rows(f).some((row) => row.lane === 'sub-fallback'), `${value}: a sub-fallback row was written`);
    assert.equal(alerts(f).length, 1, `${value}: no alert`);
    assert.match(alertText(f), want);
  }
  const g = fixture();
  native(g, 10);
  assert.equal(g.run(g.good, { ...FB_ON, HIMMEL_API_ACCOUNT: 'E', STUB_FB_OUT: FB_OK }).status, 0);
  assert.equal(fbCalls(g), 1, 'on no longer runs the fallback');
});

test('an alert goes to the operator chat in access.json as the api-lane-alert kind, and a chat id in .env is never read', () => {
  const op = routeFixture({ allowFrom: ['1234567'] }, 'TELEGRAM_CHAT_ID=1111111\nTELEGRAM_GROUP_CHAT_ID=-7654321\n');
  assert.equal(op.go().status, 2);
  assert.match(op.sends(), /^args=.*\/telegram\/chief-route\.ts reply --kind api-lane-alert 1234567 kind eval, account \?, refused \(exit 2\): /m);
  assert.doesNotMatch(op.sends(), /7654321|1111111/);
  assert.equal(op.stamps().length, 1, 'a delivered alert stamps the hour');
  assert.equal(op.undelivered().length, 0);
});

test('an alert with no operator chat is never dropped silently: stderr, one undelivered row, no stamp, the next failure alerts again', () => {
  const none = routeFixture();
  const r = none.go();
  assert.equal(r.status, 2);
  assert.match(r.stderr, /claude-api: alert NOT delivered \(no operator chat in access\.json\)/);
  assert.equal(none.sends(), '', 'a sender ran with no chat id');
  assert.deepEqual(none.stamps(), [], 'an undelivered alert stamped the hour');
  const [row] = none.undelivered();
  assert.equal(row.class, 'refused');
  assert.equal(row.rc, 2);
  assert.match(row.reason, /HIMMEL_API_ACCOUNT must be/);
  assert.equal(row.why, 'no operator chat in access.json');
  assert.match(none.go().stderr, /alert NOT delivered/);
  assert.equal(none.undelivered().length, 2, 'the second failure inside the hour was not recorded');
  keyNowhere(none.f, r);
  const fixtureRun = routeFixture({ allowFrom: ['1234567'] });
  assert.match(fixtureRun.go({ HIMMEL_TEST_FIXTURE: '1', BRIDGE_ROOT: undefined }).stderr, /alert NOT delivered \(the sender refused the send/);
  assert.equal(fixtureRun.sends(), '');
  assert.deepEqual(fixtureRun.stamps(), []);
  assert.equal(fixtureRun.undelivered().length, 1);
  const failed = routeFixture({ allowFrom: ['1234567'] });
  assert.match(failed.go({ BUN_RC: '124' }).stderr, /alert NOT delivered \(the sender exited 124\)/);
  assert.deepEqual(failed.stamps(), []);
  assert.equal(failed.undelivered()[0].why, 'the sender exited 124');
});

test('a stdin prompt whose API call failed is replayed byte for byte on the subscription fallback', () => {
  const f = fixture();
  const r = f.run(STDIN_ONLY, { ...withStdin(f), STUB_OUT: CREDIT_LOW, STUB_RC: '1', STUB_FB_OUT: FB_OK }, { input: PROMPT });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.stdout, FB_OK);
  assert.equal(fbCalls(f), 1);
  assert.equal(seenStdin(f), PROMPT, 'the API call did not get the prompt');
  assert.equal(seenStdin(f, '.fb'), PROMPT, 'the fallback did not get the same prompt bytes');
  assert.deepEqual(seenModes(f), ['600']);
  assert.deepEqual(seenModes(f, '.fb'), ['600']);
  assert.deepEqual(promptFiles(f), []);
  assert.match(alertText(f), /fallback: running on the subscription/);
  assert.doesNotMatch(alertText(f), /not run: the prompt came on stdin/);
  promptNowhere(f, r);
  keyNowhere(f, r);
});

async function stopCall(first, done, stub) {
  first.kill('SIGTERM');
  assert.equal(await closeWithin(first, done, 10000), 143, 'the launcher did not exit on TERM');
  const deadline = performance.now() + 1000;
  while (alive(stub) && performance.now() < deadline) await new Promise(r => setTimeout(r, 20));
  assert.equal(alive(stub), false, 'the call outlived its terminated launcher');
}

test('the scratch prompt file is gone after success, a refusal before and after the buffer, and an ordinary failure', () => {
  const ok = fixture();
  const a = ok.run(STDIN_ONLY, withStdin(ok), { input: PROMPT });
  assert.equal(a.status, 0, a.stderr);
  assert.equal(seenStdin(ok), PROMPT);
  assert.deepEqual(seenModes(ok), ['600']);
  assert.deepEqual(promptFiles(ok), [], 'left behind after success');
  assert.equal(fbCalls(ok), 0);

  const early = fixture();
  const b = early.run(STDIN_ONLY, { ...withStdin(early), HIMMEL_API_ACCOUNT: 'E', STUB_FB_OUT: FB_OK }, { input: PROMPT });
  assert.equal(b.status, 0, b.stderr);
  assert.equal(early.called(), false, 'the API call must not run');
  assert.equal(seenStdin(early, '.fb'), PROMPT);
  assert.deepEqual(promptFiles(early), []);

  const late = fixture();
  late.config.enforce_budget = true;
  late.save();
  const big = [...STDIN_ONLY.slice(0, -1), '50'];
  const c = late.run(big, { ...withStdin(late), STUB_FB_OUT: FB_OK }, { input: PROMPT });
  assert.equal(c.status, 0, c.stderr);
  assert.match(c.stderr, /reservation refused/);
  assert.equal(late.called(), false, 'the API call must not run');
  assert.equal(seenStdin(late, '.fb'), PROMPT);
  assert.deepEqual(seenModes(late, '.fb'), ['600']);
  assert.deepEqual(promptFiles(late), []);

  const off = fixture();
  const d = off.run(STDIN_ONLY, { STUB_STDIN: join(off.dir, 'stdin.seen'), STUB_OUT: CALL_FAIL, STUB_RC: '1' }, { input: PROMPT });
  assert.equal(d.status, 1);
  assert.equal(fbCalls(off), 0);
  assert.deepEqual(promptFiles(off), []);
});

test('a stdin prompt on a Bash-granted call that ran is still never replayed; a prompt in argv is untouched', () => {
  const f = fixture();
  const r = f.run(STDIN_ONLY, { ...withStdin(f), HIMMEL_API_TOOLS: 'Bash', STUB_OUT: CALL_FAIL, STUB_RC: '1' }, { input: PROMPT });
  assert.equal(r.status, 1);
  assert.equal(fbCalls(f), 0);
  assert.match(alertText(f), /the call could change files/);
  assert.deepEqual(promptFiles(f), []);
  const g = fixture();
  const h = g.run(g.good, { ...FB_ON, STUB_STDIN: join(g.dir, 'stdin.seen'), STUB_OUT: CALL_FAIL, STUB_RC: '1', STUB_FB_OUT: FB_OK });
  assert.equal(h.status, 0, h.stderr);
  assert.equal(fbCalls(g), 1);
  assert.deepEqual(promptFiles(g), [], 'an argv prompt buffered a scratch file');
  assert.equal(existsSync(join(g.dir, 'stdin.seen.mode')), false);
});

test('an argv prompt with a closed stdin still starts the call', () => {
  const f = fixture();
  const r = spawnSync('sh', ['-c', 'exec bash "$0" "$@" <&-', LAUNCH, ...f.good], { env: f.env, encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(f.called(), true, 'the API call never started');
});

test('a terminal on stdin with no argv prompt is refused with no fallback and no scratch file', (t) => {
  if (spawnSync('python3', ['-I', '-c', 'import pty']).status !== 0) { t.skip('no python3 pty on this host'); return; }
  const f = fixture();
  const runner = join(f.dir, 'pty-run.py');
  writeFileSync(runner, [
    'import pty, subprocess, sys',
    'm, s = pty.openpty()',
    "r = subprocess.run(['bash', sys.argv[1]] + sys.argv[2:], stdin=s, capture_output=True, text=True, timeout=20)",
    'sys.stderr.write(r.stderr)',
    'sys.exit(r.returncode)',
  ].join('\n'));
  const r = spawnSync('python3', ['-I', runner, LAUNCH, ...STDIN_ONLY], { env: { ...f.env, ...withStdin(f) }, encoding: 'utf8' });
  assert.equal(r.status, 2, r.stderr);
  assert.match(r.stderr, /stdin is a terminal/);
  assert.equal(f.called(), false);
  assert.equal(fbCalls(f), 0);
  assert.deepEqual(promptFiles(f), []);
});

test('a stdin prompt over 8 MiB is refused with no call, no fallback and no scratch file; 8 MiB itself is kept', () => {
  const f = fixture();
  const big = f.run(STDIN_ONLY, { ...withStdin(f), STUB_FB_OUT: FB_OK }, { input: Buffer.alloc(8 * 1024 * 1024 + 1, 97), maxBuffer: 1 << 26 });
  assert.equal(big.status, 2, big.stderr);
  assert.match(big.stderr, /over 8 MiB/);
  assert.equal(f.called(), false);
  assert.equal(fbCalls(f), 0);
  assert.deepEqual(promptFiles(f), []);
  const g = fixture();
  const edge = g.run(STDIN_ONLY, withStdin(g), { input: Buffer.alloc(8 * 1024 * 1024, 97), maxBuffer: 1 << 26 });
  assert.equal(edge.status, 0, edge.stderr);
  assert.equal(readFileSync(join(g.dir, 'stdin.seen')).length, 8 * 1024 * 1024);
});

test('a stdin prompt whose scratch file vanishes after the size check still reaches the call', () => {
  const f = fixture();
  const shim = join(f.dir, 'shim');
  mkdirSync(shim);
  writeFileSync(join(shim, 'wc'), '#!/bin/bash\nreal="$(PATH="$REAL_PATH" command -v wc)"\n"$real" "$@"; rc=$?\n[ "$1" != -c ] || rm -f "$TMPDIR"/claude-api-prompt.*\nexit $rc\n', { mode: 0o700 });
  const r = f.run(STDIN_ONLY, { ...withStdin(f), PATH: `${shim}:${f.env.PATH}`, REAL_PATH: f.env.PATH }, { input: PROMPT });
  assert.doesNotMatch(r.stderr, /could not reopen the stdin prompt/);
  assert.equal(r.status, 0, r.stderr);
  assert.equal(seenStdin(f), PROMPT, 'the call did not get the prompt');
  assert.deepEqual(promptFiles(f), []);
});

test('a stdin prompt whose scratch file vanishes after the size check is still replayed by the fallback', () => {
  const shimmed = (f) => {
    const shim = join(f.dir, 'shim');
    mkdirSync(shim);
    writeFileSync(join(shim, 'wc'), '#!/bin/bash\nreal="$(PATH="$REAL_PATH" command -v wc)"\n"$real" "$@"; rc=$?\n[ "$1" != -c ] || rm -f "$TMPDIR"/claude-api-prompt.*\nexit $rc\n', { mode: 0o700 });
    return { ...withStdin(f), PATH: `${shim}:${f.env.PATH}`, REAL_PATH: f.env.PATH, STUB_FB_OUT: FB_OK };
  };
  const late = fixture();
  late.config.enforce_budget = true;
  late.save();
  const c = late.run([...STDIN_ONLY.slice(0, -1), '50'], shimmed(late), { input: PROMPT });
  assert.equal(c.status, 0, c.stderr);
  assert.match(c.stderr, /reservation refused/);
  assert.equal(seenStdin(late, '.fb'), PROMPT, 'a refusal after the buffer lost the prompt');
  const failed = fixture();
  const r = failed.run(STDIN_ONLY, { ...shimmed(failed), STUB_OUT: CREDIT_LOW, STUB_RC: '1' }, { input: PROMPT });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(seenStdin(failed), PROMPT);
  assert.equal(seenStdin(failed, '.fb'), PROMPT, 'a failed call lost the prompt for the fallback');
  promptNowhere(failed, r);
});

test('a launcher stopped while it buffers a stdin prompt removes the scratch file', async () => {
  const f = fixture();
  const child = spawn('bash', [LAUNCH, ...STDIN_ONLY], { env: { ...f.env, ...withStdin(f) }, stdio: ['pipe', 'ignore', 'ignore'] });
  child.stdin.write('half a prompt');
  const done = new Promise((resolve) => child.on('close', resolve));
  const until = Date.now() + 15000;
  while (promptFiles(f).length === 0 && Date.now() < until) await new Promise((r) => setTimeout(r, 50));
  assert.equal(promptFiles(f).length, 1, 'the scratch file never appeared');
  child.kill('SIGTERM');
  const code = await closeWithin(child, done, 10000);
  assert.notEqual(code, 'hung', 'the launcher outlived its TERM');
  assert.deepEqual(promptFiles(f), [], 'left behind after a stop while buffering');
  assert.equal(f.called(), false);
});

test('a timer subshell is only ever signalled uncatchably, so it cannot run the launcher cleanup', () => {
  const f = fixture();
  const shim = join(f.dir, 'kill-shim.sh');
  writeFileSync(shim, [
    'kill() {',
    '  local p',
    '  if [ "$1" != -KILL ]; then',
    '    for p in "$@"; do',
    '      [ -n "$p" ] || continue',
    '      if [ "$p" = "${READ_WD:-}" ] || [ "$p" = "${WATCHDOG_PID:-}" ]; then',
    '        echo "$p" >> "$KILL_SHIM_LOG"; [ -z "${SCRATCH_CWD:-}" ] || rm -rf -- "$SCRATCH_CWD"',
    '      fi',
    '    done',
    '  fi',
    '  builtin kill "$@"',
    '}',
  ].join('\n'));
  const log = join(f.dir, 'kill-shim.log');
  const r = f.run(STDIN_ONLY, { ...withStdin(f), BASH_ENV: shim, KILL_SHIM_LOG: log }, { input: PROMPT });
  assert.doesNotMatch(r.stderr, /claude-api-cwd[^\n]*No such file/);
  assert.equal(r.status, 0, r.stderr);
  assert.equal(seenStdin(f), PROMPT);
  assert.equal(existsSync(log), false, 'a timer subshell got a catchable signal');
  assert.doesNotMatch(r.stderr, /Killed/);
});

test('a launcher stopped during the subscription fallback still writes the fallback launch record', async () => {
  const f = fixture();
  const hold = join(f.dir, 'fb-hold'); writeFileSync(hold, '');
  const child = spawn('bash', [LAUNCH, ...f.good], { env: { ...f.env, ...FB_ON, HIMMEL_API_ACCOUNT: 'E', STUB_FB_HOLD: hold }, stdio: 'ignore' });
  const done = new Promise((resolve) => child.on('close', resolve));
  try {
    const until = Date.now() + 15000;
    while (!existsSync(`${f.paths.log}.fb`) && Date.now() < until) await new Promise((r) => setTimeout(r, 50));
    assert.equal(fbCalls(f), 1, 'the fallback never started');
    child.kill('SIGTERM');
    const code = await closeWithin(child, done, 10000);
    assert.equal(code, 143);
    const last = rows(f).at(-1);
    assert.equal(last.lane, 'sub-fallback');
    assert.equal(last.outcome, 'sub-fallback-failed');
    assert.equal(last.rc, 143);
  } finally { rmSync(hold, { force: true }); if (child.exitCode === null) child.kill('SIGKILL'); }
});

test('a stdin that never closes is cut at the call timeout, refused with no fallback, and leaves no scratch file', async () => {
  const f = fixture();
  const child = spawn('bash', [LAUNCH, ...STDIN_ONLY], { env: { ...f.env, ...withStdin(f), HIMMEL_API_CALL_TIMEOUT_S: '1', STUB_FB_OUT: FB_OK }, stdio: ['pipe', 'pipe', 'pipe'] });
  child.stdin.write('half a prompt');
  let err = '';
  child.stderr.on('data', (d) => { err += d; });
  let guard;
  const code = await Promise.race([new Promise((r) => child.on('close', r)), new Promise((r) => { guard = setTimeout(() => r('hung'), 10000); })]);
  clearTimeout(guard);
  if (code === 'hung') child.kill('SIGKILL');
  assert.equal(code, 2, `the launcher hung on an open stdin: ${err}`);
  assert.match(err, /could not buffer the stdin prompt/);
  assert.equal(f.called(), false);
  assert.equal(fbCalls(f), 0);
  assert.deepEqual(promptFiles(f), []);
});

test('the scratch prompt file is gone after the launcher is terminated mid-call', async () => {
  const f = fixture();
  const hold = join(f.dir, 'hold'); writeFileSync(hold, '');
  const first = spawn('bash', [LAUNCH, ...STDIN_ONLY], { env: { ...f.env, ...withStdin(f), STUB_HOLD: hold }, stdio: ['pipe', 'ignore', 'ignore'] });
  first.stdin.end(PROMPT);
  const done = new Promise((resolve) => first.on('close', resolve));
  let stub = 0;
  try {
    const until = Date.now() + 15000;
    const ready = () => existsSync(f.paths.env) && /^resv_pid=\d+$/m.test(readFileSync(f.paths.env, 'utf8'));
    while (!ready() && Date.now() < until) await new Promise((r) => setTimeout(r, 50));
    stub = Number(/^stub_pid=(\d+)$/m.exec(readFileSync(f.paths.env, 'utf8'))[1]);
    assert.equal(promptFiles(f).length, 1, 'no scratch file while the call runs');
    await stopCall(first, done, stub);
    assert.deepEqual(promptFiles(f), [], 'left behind after a signal stop');
  } finally { rmSync(hold, { force: true }); if (stub && alive(stub)) process.kill(stub, 'SIGKILL'); }
});

test('a caller with no HIMMEL_API_TOOLS gets no tools (tool-free default, no --allowedTools, no MCP)', () => {
  const f = fixture();
  assert.equal(f.run().status, 0);
  const seen = readFileSync(f.paths.env, 'utf8');
  assert.doesNotMatch(seen, /allowedTools/);
  assert.match(seen, /--tools  --max-budget-usd/);
  assert.match(seen, /--strict-mcp-config/);
  assert.match(seen, /--permission-mode plan/);
});

test('an opted-in caller gets exactly the named set; the full set is reachable only by naming it', () => {
  const f = fixture();
  assert.equal(f.run(f.good, { HIMMEL_API_TOOLS: 'Read,Edit,Write,Glob,Grep,Bash' }).status, 0);
  const seen = readFileSync(f.paths.env, 'utf8');
  assert.match(seen, /--allowedTools Read,Edit,Write,Glob,Grep,Bash/);
  assert.match(seen, /--tools Read,Edit,Write,Glob,Grep,Bash/);
  assert.match(seen, /--strict-mcp-config/);
});

test('HIMMEL_API_TOOLS=<empty> runs the call tool-free (no --allowedTools, empty --tools)', () => {
  const f = fixture();
  const r = f.run(f.good, { HIMMEL_API_TOOLS: '' });
  assert.equal(r.status, 0, r.stderr);
  const seen = readFileSync(f.paths.env, 'utf8');
  assert.doesNotMatch(seen, /allowedTools/);
  assert.match(seen, /--tools  --max-budget-usd/);
  assert.match(seen, /--strict-mcp-config/);
});

test('HIMMEL_API_TOOLS narrows to a subset of the default grant', () => {
  const f = fixture();
  const r = f.run(f.good, { HIMMEL_API_TOOLS: 'Read,Grep' });
  assert.equal(r.status, 0, r.stderr);
  const seen = readFileSync(f.paths.env, 'utf8');
  assert.match(seen, /--allowedTools Read,Grep /);
  assert.match(seen, /--tools Read,Grep /);
});

test('HIMMEL_API_TOOLS can never widen the grant: an unknown, wider or blank entry is refused before any launch', () => {
  for (const v of ['Read,WebFetch', 'Bash,Task', 'mcp__x__y', '*', 'Bash(*)', 'Read,*', 'Read,,Grep', ' Read', 'Read,']) {
    const f = fixture();
    const r = f.run(f.good, { HIMMEL_API_TOOLS: v });
    assert.equal(r.status, 2, `${JSON.stringify(v)}: ${r.stderr}`);
    assert.match(r.stderr, /HIMMEL_API_TOOLS/);
    assert.equal(f.called(), false, `${JSON.stringify(v)} must not launch`);
  }
});

test('the api lane has no concurrency cap of its own: the 11th and the 20th held calls are admitted, and a call with no credit is still refused', async () => {
  const f = fixture();
  f.config.accounts.A.cap_usd = '5.00';
  f.snapshot.accounts.A.grant_usd = '5.00';
  f.snapshot.accounts.A.remaining_usd = '5.00';
  f.save();
  const slots = f.env.HIMMEL_FLEET_SLOTS;
  const held = () => (existsSync(slots) ? readdirSync(slots).filter((n) => n.startsWith('claude-api:')) : []);
  const calls = () => (f.called() ? readFileSync(f.paths.log, 'utf8').split('\n').filter(Boolean).length : 0);
  const kids = [];
  const until = Date.now() + 2 * HUNG_MS;
  try {
    for (let i = 1; i <= 20; i += 1) {
      const hold = join(f.dir, `hold-${i}`); writeFileSync(hold, '');
      const k = spawn('bash', [LAUNCH, ...f.good], { env: { ...f.env, HIMMEL_API_JOB_ID: `job-${i}`, STUB_HOLD: hold }, stdio: ['ignore', 'ignore', 'pipe'] });
      let err = ''; k.stderr.on('data', (b) => { err += b; });
      kids.push({ k, hold, err: () => err, done: new Promise((resolve) => k.on('close', resolve)) });
      await readyOrExit(k, () => calls() === i, until - Date.now());
      assert.equal(calls(), i, `call ${i} of 20 was not admitted: ${err}`);
      assert.equal(held().length, i, `only ${held().length} of ${i} calls are held`);
    }
    for (const [n, { k, hold, done, err }] of kids.entries()) {
      rmSync(hold);
      assert.equal(await closeWithin(k, done, until - Date.now()), 0, `call ${n + 1} of 20 did not end after its release: ${err()}`);
      assert.doesNotMatch(err(), /own cap|SKIPPED-FLEET/);
    }
  } finally {
    for (const { hold } of kids) rmSync(hold, { force: true });
    await Promise.all(kids.map(({ k, done }) => closeWithin(k, done, 60000)));
  }
  assert.deepEqual(held(), []);
  const g = fixture();
  g.snapshot.accounts.A.remaining_usd = '0';
  g.config.enforce_budget = true;
  g.save();
  const refused = g.run(g.good, { HIMMEL_API_JOB_ID: 'job-nocredit' }, { timeout: HUNG_MS, killSignal: 'SIGKILL' });
  assert.equal(refused.signal, null, 'the call with no credit did not end');
  assert.notEqual(refused.status, 0);
  assert.match(refused.stderr, /api bank gate said SKIPPED-BANK/);
  assert.equal(g.called(), false);
});

test('a launcher terminated mid-call stops the call and settles its reservation', async () => {
  const f = fixture();
  const hold = join(f.dir, 'hold'); writeFileSync(hold, '');
  const first = spawn('bash', [LAUNCH, ...f.good], { env: { ...f.env, STUB_HOLD: hold }, stdio: 'ignore' });
  const done = new Promise((resolve) => first.on('close', resolve));
  let stub = 0;
  try {
    const until = Date.now() + 15000;
    const ready = () => existsSync(f.paths.env) && /^resv_pid=\d+$/m.test(readFileSync(f.paths.env, 'utf8'));
    while (!ready() && Date.now() < until) await new Promise((r) => setTimeout(r, 50));
    assert.equal(f.status().reserved_usd, '0.100000');
    stub = Number(/^stub_pid=(\d+)$/m.exec(readFileSync(f.paths.env, 'utf8'))[1]);
    await stopCall(first, done, stub);
    assert.equal(f.status().reserved_usd, '0.000000');
  } finally { rmSync(hold, { force: true }); if (stub && alive(stub)) process.kill(stub, 'SIGKILL'); }
});
