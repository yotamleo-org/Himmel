// claude-api.sh cases, 3 of 4: grants, usage reports, account rotation and auto routing.
// Set-up is in testlib-claude-api.mjs.
import { test as nodeTest } from 'node:test';
import { shard } from './testlib-shard.mjs';
const test = shard(nodeTest);
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { stationGrant } from './station-fallback.test.mjs';
import {
  HERE, LAUNCH, T, DUMMY, SESSION_ARGV0, HIMMEL_REPO, OTHER_REPO, fixture, FB_ON, FB_OK, CALL_FAIL, alerts,
  alertText, fbCalls, rows, native, STDIN_ONLY, PROMPT, KEY_A, keyFiles, launch, DEAD, keysUsed, USAGE_OUT,
  usageRow, alive, KEY_C, withC, withD, noKeyLeak, putRoles, usedKey, policyLines, commonDirOf,
  graphAlerts, keyNowhere, routeFixture, INVALID, TOO_LOW, keyMark, markAt, shadowPreflight, INVALID_KEY,
} from './testlib-claude-api.mjs';

const SELECTOR_INPUTS = ['supported-models.json'];
const REPORT = join(HERE, 'cache-report.mjs');
const autoKind = (f, kind, extra = {}) => launch(keyFiles(f), { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: kind, ...extra });
const chain = (f, value, extra = {}) => launch(keyFiles(f), { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_CHAIN: value,
  HIMMEL_API_KIND: 'bulk', HIMMEL_API_JOB_ID: 'job-chain', ...extra });

test('a grant date that does not exist on the calendar is refused, not rolled over', () => {
  const f = fixture();
  const r = spawnSync(process.execPath, [join(HERE, 'grant-snapshot.mjs'), 'A', '2.00', '2.00', '2026-01-01', '2026-02-30'],
    { env: f.env, encoding: 'utf8' });
  assert.equal(r.status, 1);
  assert.match(r.stdout, /invalid-date/);
});

test('the launcher moves per-machine prompt sections out of the cached system prompt', () => {
  const f = fixture();
  assert.equal(f.run().status, 0);
  assert.match(readFileSync(f.paths.env, 'utf8'), /--exclude-dynamic-system-prompt-sections/);
});

test('the main-conversation cache TTL is 5m by default, 1h on request, and a caller CLAUDE_CODE_PROMPT_CACHE_TTL never wins', () => {
  const f = fixture();
  const first = spawnSync('bash', [LAUNCH, ...f.good], { env: { ...f.env, CLAUDE_CODE_PROMPT_CACHE_TTL: '1h' }, encoding: 'utf8', argv0: SESSION_ARGV0 });
  assert.equal(first.status, 0, first.stderr);
  assert.match(readFileSync(f.paths.env, 'utf8'), /^cache_ttl=5m$/m);
  assert.equal(f.run(f.good, { HIMMEL_API_CACHE_TTL: '1h', HIMMEL_API_JOB_ID: 'job-2' }).status, 0);
  assert.match(readFileSync(f.paths.env, 'utf8'), /^cache_ttl=1h$/m);
});

test('a cache TTL or run kind outside the allowlist refuses before any spawn', () => {
  const f = fixture();
  for (const bad of [{ HIMMEL_API_CACHE_TTL: '2h' }, { HIMMEL_API_KIND: 'a b' }, { HIMMEL_API_KIND: '"x' }]) {
    const r = f.run(f.good, bad);
    assert.equal(r.status, 2, JSON.stringify(bad));
    assert.match(r.stderr, /refused/);
  }
  assert.equal(f.called(), false);
});

test('the launch record carries kind, TTL and the usage split so a hit rate can be read back', () => {
  const f = fixture();
  assert.equal(f.run(f.good, { STUB_OUT: USAGE_OUT, HIMMEL_API_KIND: 'eval', HIMMEL_API_CACHE_TTL: '1h' }).status, 0);
  const row = JSON.parse(f.record().trim().split('\n').pop());
  assert.equal(row.kind, 'eval');
  assert.equal(row.cache_ttl, '1h');
  assert.equal(row.input_tokens, 12);
  assert.equal(row.cache_creation_tokens, 3000);
  assert.equal(row.cache_read_tokens, 9000);
});

test('a result without a usage object records null token counts, never zeros', () => {
  const f = fixture();
  assert.equal(f.run().status, 0);
  const row = JSON.parse(f.record().trim().split('\n').pop());
  assert.equal(row.kind, 'other');
  assert.equal(row.cache_read_tokens, null);
});

test('cache-report prints a per-kind hit rate and picks the TTL from the measured gaps', () => {
  const f = fixture();
  const log = join(f.dir, 'launches.jsonl');
  writeFileSync(log, [
    usageRow('2026-10-14T10:00:00Z', 'eval', '5m', 10, 4000, 0),
    usageRow('2026-10-14T10:02:00Z', 'eval', '5m', 10, 100, 4000),
    usageRow('2026-10-14T10:20:00Z', 'bulk', '5m', 10, 4000, 0),
    usageRow('2026-10-14T10:50:00Z', 'bulk', '5m', 10, 4000, 0),
    usageRow('2026-10-14T11:20:00Z', 'bulk', '5m', 10, 4000, 0),
    usageRow('2026-10-14T10:01:00Z', 'eval', '5m', 10, 4000, 0, 'm', 'other-org'),
    usageRow('2026-10-14T10:03:00Z', '__proto__', '5m', 10, 4000, 0),
    '{"ts":"2026-10-14T09:00:00Z","kind":"eval","cache_read_tokens":null}',
  ].join('\n') + '\n');
  const r = spawnSync(process.execPath, [REPORT, log], { encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
  const out = JSON.parse(r.stdout);
  assert.equal(out['eval | m | o'].runs, 2);
  assert.equal(out['eval | m | o'].hit_rate, 4000 / (4010 + 4110));
  assert.equal(out['eval | m | o'].recommended_ttl, '5m');
  assert.equal(out['bulk | m | o'].recommended_ttl, '1h');
  assert.equal(out['eval | m | other-org'].runs, 1, 'a run in another organization is its own group');
  assert.equal(out['__proto__ | m | o'].runs, 1, 'a kind named like an Object property still groups');
});

test('cache-report gives no group to a native release judge row', () => {
  const f = fixture();
  const log = join(f.dir, 'launches.jsonl');
  const native = JSON.stringify({ ts: '2026-11-20T10:01:00Z', kind: 'judge', model: 'opus', lane: 'native', cache_ttl: 'off', input_tokens: 336000, cache_creation_tokens: 0, cache_read_tokens: 649 });
  const api = [usageRow('2026-11-20T10:00:00Z', 'judge', '5m', 10, 4000, 0, 'opus'), usageRow('2026-11-20T10:02:00Z', 'judge', '5m', 10, 100, 4000, 'opus')];
  writeFileSync(log, api.join('\n') + '\n');
  const alone = spawnSync(process.execPath, [REPORT, log], { encoding: 'utf8' });
  writeFileSync(log, [api[0], native, api[1]].join('\n') + '\n');
  const mixed = spawnSync(process.execPath, [REPORT, log], { encoding: 'utf8' });
  assert.equal(mixed.status, 0, mixed.stderr);
  assert.deepEqual(Object.keys(JSON.parse(mixed.stdout)), ['judge | opus | o']);
  assert.equal(mixed.stdout, alone.stdout);
});

test('a call that exits non-zero settles its reservation instead of leaving it open', () => {
  const f = fixture();
  const r = f.run(f.good, { STUB_RC: '3', STUB_OUT: 'boom' });
  assert.equal(r.status, 3);
  assert.equal(f.status().reserved_usd, '0.000000');
  const rec = JSON.parse(f.record().trim());
  assert.equal(rec.outcome, 'failed');
  assert.equal(rec.cost_usd, '0.000000');
});

test('a call killed by a signal settles its reservation too', () => {
  const f = fixture();
  const r = f.run(f.good, { STUB_DIE: '1' });
  assert.equal(r.status, 137);
  assert.equal(f.status().reserved_usd, '0.000000');
});

test('a call that outruns the call timeout is stopped, even one ignoring TERM, and settles', () => {
  const f = fixture();
  const hold = join(f.dir, 'hold'); writeFileSync(hold, '');
  try {
    const r = f.run(f.good, { STUB_HOLD: hold, STUB_IGNORE_TERM: '1', STUB_CHILD: '1', HIMMEL_API_CALL_TIMEOUT_S: '1' });
    assert.notEqual(r.status, 0);
    assert.equal(f.status().reserved_usd, '0.000000');
    const seen = readFileSync(f.paths.env, 'utf8');
    const stub = Number(/^stub_pid=(\d+)$/m.exec(seen)[1]);
    const child = Number(/^child_pid=(\d+)$/m.exec(seen)[1]);
    try {
      assert.equal(alive(stub), false, 'the call outlived the call timeout');
      assert.equal(alive(child), false, 'a subprocess of the call outlived the call timeout');
    } finally { if (alive(child)) process.kill(child, 'SIGKILL'); }
  } finally { rmSync(hold, { force: true }); }
});

test('HIMMEL_API_ACCOUNT=C with a graphify kind runs one stubbed call and bills the ledger row to C', () => {
  const f = fixture();
  const r = launch(withC(f), { HIMMEL_API_ACCOUNT: 'C', HIMMEL_API_KIND: 'graphify' });
  assert.equal(r.status, 0, r.stderr);
  assert.match(readFileSync(f.paths.env, 'utf8'), /^key_tail=CCCC$/m);
  const row = JSON.parse(f.record().trim());
  assert.equal(row.account, 'C');
  assert.equal(row.key_id, 'key-c');
  for (const text of [r.stdout, r.stderr, f.record()]) assert.ok(!text.includes(KEY_C));
});

test('an explicit account C call runs for any kind, like A and B', () => {
  for (const kind of ['judge', 'critic', 'bulk', 'cull', 'smoke']) {
    const f = fixture();
    const r = launch(withC(f), { HIMMEL_API_ACCOUNT: 'C', HIMMEL_API_KIND: kind });
    assert.equal(r.status, 0, `${kind}: ${r.stderr}`);
    assert.equal(JSON.parse(f.record().trim()).account, 'C');
  }
});

test('auto routes every kind of the himmel repo through the default order', () => {
  for (const kind of ['judge', 'critic', 'bulk', 'cull', 'other']) {
    const f = fixture();
    const r = launch(keyFiles(f), { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: kind });
    assert.equal(r.status, 0, `${kind}: ${r.stderr}`);
    assert.equal(f.called(), true);
  }
  const f = fixture();
  const ok = launch(keyFiles(f), { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'graphify' });
  assert.equal(ok.status, 0, ok.stderr);
});

test('auto with the graphify kind from another repo is refused before any spawn', () => {
  const f = fixture();
  const r = spawnSync('bash', [LAUNCH, '-p', 'say hi', '--model', 'claude-haiku-5-5', '--permission-mode', 'plan', '--max-budget-usd', '0.10'],
    { env: { ...keyFiles(f), HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'graphify' }, encoding: 'utf8', cwd: OTHER_REPO });
  assert.equal(r.status, 2, r.stderr);
  assert.match(r.stderr, /auto routing is for the himmel repo only/);
  assert.equal(f.called(), false);
});

test('the graph shim runs the lane from a scratch directory: the repo it judged rides in HIMMEL_API_AUTO_REPO_DIR', () => {
  const commonDir = (cwd) => spawnSync('git', ['-C', cwd, 'rev-parse', '--path-format=absolute', '--git-common-dir'], { encoding: 'utf8' }).stdout.trim();
  const args = ['-p', 'say hi', '--model', 'claude-haiku-5-5', '--permission-mode', 'plan', '--max-budget-usd', '0.10'];
  const shim = (f, repoDir) => spawnSync('bash', [LAUNCH, ...args], { env: { ...keyFiles(f), HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'graphify',
    ...(repoDir ? { HIMMEL_API_AUTO_REPO_DIR: repoDir } : {}) }, encoding: 'utf8', cwd: mkdtempSync(join(T, 'scratch-')) });
  let f = fixture();
  const noHandoff = shim(f);
  assert.equal(noHandoff.status, 2, noHandoff.stderr);
  assert.equal(f.called(), false);
  f = fixture();
  const own = shim(f, commonDir(HIMMEL_REPO));
  assert.equal(own.status, 0, own.stderr);
  f = fixture();
  const other = shim(f, commonDir(OTHER_REPO));
  assert.equal(other.status, 2, other.stderr);
  assert.match(other.stderr, /auto routing is for the himmel repo only/);
  assert.equal(f.called(), false);
});

test('a decision-525 policy refusal sends no alert, writes no stamp, runs no fallback and leaves one policy record', () => {
  const f = fixture();
  const r = spawnSync('bash', [LAUNCH, '-p', 'say hi', '--model', 'claude-haiku-5-5', '--permission-mode', 'plan', '--max-budget-usd', '0.10'],
    { env: { ...keyFiles(f), ...FB_ON, STUB_FB_OUT: FB_OK, HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'judge', HIMMEL_API_JOB_ID: 'job-p1',
      HIMMEL_API_BRANCH: 'fix/x', HIMMEL_API_HEAD: 'abc1234' }, encoding: 'utf8', cwd: mkdtempSync(join(T, 'scratch-')) });
  assert.equal(r.status, 2, r.stderr);
  assert.match(r.stderr, /refused: auto routing is for the himmel repo only \(kind judge, repo none\)/);
  const alertDir = f.env.HIMMEL_API_ALERT_DIR;
  assert.deepEqual(alerts(f), []);
  assert.deepEqual(readdirSync(alertDir), ['policy-refusals.jsonl']);
  assert.match(r.stderr, /^claude-api: policy refusal: this call was not sent, and no alert or fallback follows\. Name an account \(A, B, C or D\) instead of auto$/m);
  const lines = readFileSync(join(alertDir, 'policy-refusals.jsonl'), 'utf8').trim().split('\n');
  assert.equal(lines.length, 1);
  const rec = JSON.parse(lines[0]);
  assert.deepEqual(Object.keys(rec).sort(), ['branch', 'head', 'job_id', 'kind', 'repo', 'ts']);
  assert.ok(Number.isInteger(rec.ts) && Math.abs(rec.ts - Date.now() / 1000) < 60, `ts ${rec.ts}`);
  assert.deepEqual({ ...rec, ts: 0 }, { ts: 0, kind: 'judge', repo: 'none', job_id: 'job-p1', branch: 'fix/x', head: 'abc1234' });
  assert.deepEqual(rows(f), []);
  assert.equal(fbCalls(f), 0);
  assert.equal(f.called(), false);
});

test('an eval-kind refusal (not the policy one) still alerts, and a graph-pass call failure still alerts', () => {
  const f = fixture();
  const off = f.run(f.good, { HIMMEL_API_LANE: '', HIMMEL_API_KIND: 'eval' });
  assert.equal(off.status, 2, off.stderr);
  assert.ok(existsSync(join(f.env.HIMMEL_API_ALERT_DIR, 'eval.refused')));
  assert.equal(alerts(f).length, 1);
  assert.doesNotMatch(off.stderr, /policy refusal/);
  const g = fixture();
  const fail = launch(keyFiles(g), { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'graphify', STUB_OUT: CALL_FAIL, STUB_RC: '1' });
  assert.notEqual(fail.status, 0, fail.stderr);
  assert.ok(existsSync(join(g.env.HIMMEL_API_ALERT_DIR, 'graphify.call-failed')));
  assert.equal(alerts(g).length, 1);
  assert.doesNotMatch(fail.stderr, /policy refusal/);
});

test('auto ranks account C like A and B', () => {
  const f = fixture();
  const env = withC(f);
  f.snapshot.accounts.C.expires_at = f.now + 60;
  f.save();
  const ok = launch(env, { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'graphify', HIMMEL_API_JOB_ID: 'job-c-auto-1' });
  assert.equal(ok.status, 0, ok.stderr);
  assert.equal(JSON.parse(f.record().trim()).account, 'C');
});

test('account C refuses a wrong key id and a key file that is not mode 600', () => {
  const f = fixture();
  const env = withC(f);
  const wrong = launch(env, { HIMMEL_API_ACCOUNT: 'C', HIMMEL_API_KIND: 'graphify', HIMMEL_API_KEY_ID: 'key-a' });
  assert.equal(wrong.status, 2);
  assert.match(wrong.stderr, /key id does not match account C/);
  const g = fixture();
  const loose = launch(withC(g, 0o644), { HIMMEL_API_ACCOUNT: 'C', HIMMEL_API_KIND: 'graphify' });
  assert.equal(loose.status, 2);
  assert.match(loose.stderr, /key file for account C must be mode 600/);
  assert.equal(g.called(), false);
});

test('HIMMEL_API_ACCOUNT=D runs one stubbed call on key-D.env and bills the ledger row to D', () => {
  const f = fixture();
  const r = launch(withD(f), { HIMMEL_API_ACCOUNT: 'D', HIMMEL_API_KIND: 'judge' });
  assert.equal(r.status, 0, r.stderr);
  assert.match(readFileSync(f.paths.env, 'utf8'), /^key_tail=Dk4w$/m);
  const row = JSON.parse(f.record().trim());
  assert.equal(row.account, 'D');
  assert.equal(row.key_id, 'key-d');
  noKeyLeak([r.stdout, r.stderr, f.record()]);
});

test('auto ranks account D like A, B and C', () => {
  const f = fixture();
  const env = withD(f);
  f.snapshot.accounts.D.expires_at = f.now + 60;
  f.save();
  const ok = launch(env, { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'graphify', HIMMEL_API_JOB_ID: 'job-d-auto-1' });
  assert.equal(ok.status, 0, ok.stderr);
  assert.equal(JSON.parse(f.record().trim()).account, 'D');
});

test('a graph role map naming D walks D on auto', () => {
  const f = fixture();
  const env = withD(f);
  writeFileSync(join(f.dir, 'roles.json'), JSON.stringify({ version: 1, roles: { graphify: ['D'] } }));
  const ok = launch(env, { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'graphify', HIMMEL_API_JOB_ID: 'job-d-walk-1' });
  assert.equal(ok.status, 0, ok.stderr);
  assert.equal(JSON.parse(f.record().trim()).account, 'D');
});

test('a refusal that names the key shows only its last 4 characters', () => {
  const f = fixture();
  const wrong = launch(withD(f), { HIMMEL_API_ACCOUNT: 'D', HIMMEL_API_KIND: 'graphify', HIMMEL_API_KEY_ID: 'key-a' });
  assert.equal(wrong.status, 2);
  assert.match(wrong.stderr, /key id does not match account D \(key \.\.\.Dk4w\)/);
  noKeyLeak([wrong.stdout, wrong.stderr]);
  assert.equal(f.called(), false);
});

test('a rejected key names the account and the key by its last 4 characters only', () => {
  const f = fixture();
  const bad = JSON.stringify({ type: 'result', is_error: true, result: 'Invalid API key · Fix external API key' });
  const r = launch(withD(f), { HIMMEL_API_ACCOUNT: 'D', HIMMEL_API_JOB_ID: 'job-d-key-1', STUB_OUT: bad, STUB_RC: '1' });
  assert.equal(r.status, 6, r.stderr);
  assert.match(r.stderr, /account D API key rejected \(key \.\.\.Dk4w\)/);
  noKeyLeak([r.stdout, r.stderr, f.record()]);
});

test('judge mapped to B picks B; with the map removed the same call uses the default order', () => {
  const f = fixture();
  putRoles(f, { judge: ['B'] });
  const ok = autoKind(f, 'judge');
  assert.equal(ok.status, 0, ok.stderr);
  assert.equal(usedKey(f), 'BBBB');
  assert.equal(JSON.parse(f.record().trim()).account, 'B');
  assert.deepEqual(policyLines(f), []);
  const g = fixture();
  const dflt = autoKind(g, 'judge');
  assert.equal(dflt.status, 0, dflt.stderr);
  assert.deepEqual(policyLines(g), []);
});

test('critic mapped to B picks B; with the map removed the same call uses the default order', () => {
  const f = fixture();
  putRoles(f, { critic: ['B'] });
  const ok = autoKind(f, 'critic');
  assert.equal(ok.status, 0, ok.stderr);
  assert.equal(usedKey(f), 'BBBB');
  assert.equal(JSON.parse(f.record().trim()).account, 'B');
  assert.deepEqual(policyLines(f), []);
  const g = fixture();
  const dflt = autoKind(g, 'critic');
  assert.equal(dflt.status, 0, dflt.stderr);
  assert.deepEqual(policyLines(g), []);
});

test('a critic call under auto from a temp directory with no role entry reaches the account chooser', () => {
  const f = fixture();
  f.snapshot.accounts.A.expires_at += 7200;
  f.save();
  const r = spawnSync('bash', [LAUNCH, '-p', 'say hi', '--model', 'claude-haiku-5-5', '--permission-mode', 'plan', '--max-budget-usd', '0.10'],
    { env: { ...keyFiles(f), HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'critic', HIMMEL_API_FALLBACK: 'off', HIMMEL_API_AUTO_REPO_DIR: commonDirOf(HIMMEL_REPO) },
      encoding: 'utf8', cwd: mkdtempSync(join(T, 'scratch-')) });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(usedKey(f), 'BBBB');
  assert.deepEqual(policyLines(f), []);
});

test('an unknown kind under auto uses the default account order', () => {
  for (const kind of ['eval', 'other', 'bulk']) {
    const f = fixture();
    f.snapshot.accounts.A.expires_at += 7200;
    f.save();
    const r = autoKind(f, kind);
    assert.equal(r.status, 0, `${kind}: ${r.stderr}`);
    assert.equal(usedKey(f), 'BBBB', kind);
    assert.deepEqual(policyLines(f), []);
  }
});

test('a critic call under auto with a broken role map is still refused and never falls back', () => {
  const f = fixture();
  putRoles(f, '{not json');
  const r = autoKind(f, 'critic', { HIMMEL_API_FALLBACK: 'on' });
  assert.equal(r.status, 2, r.stderr);
  assert.match(r.stderr, /role map broken \(invalid-role-map:not-json\)/);
  assert.doesNotMatch(r.stderr, /running on the subscription/);
  assert.equal(f.called(), false);
});

test('a role mapped to B whose fresh reading has no room runs on B by default, and A is never used', () => {
  const f = fixture();
  putRoles(f, { judge: ['B'] });
  f.snapshot.accounts.B.remaining_usd = '0.05';
  f.save();
  const r = autoKind(f, 'judge');
  assert.equal(r.status, 0, r.stderr);
  assert.equal(usedKey(f), 'BBBB');
});

test('with enforce_budget on, a role mapped to B whose fresh reading has no room is refused, and A is never used', () => {
  const f = fixture();
  putRoles(f, { judge: ['B'] });
  f.snapshot.accounts.B.remaining_usd = '0.05';
  f.config.enforce_budget = true;
  f.save();
  const r = autoKind(f, 'judge');
  assert.notEqual(r.status, 0, r.stderr);
  assert.match(r.stderr, /auto routing: no account has room for the budget/);
  assert.equal(f.called(), false);
  assert.deepEqual(policyLines(f), []);
});

test('a partial map narrows graphify by its live entry and ignores the broken judge entry; money commands still answer', () => {
  const f = fixture();
  f.snapshot.accounts.B.expires_at += 7200;
  f.save();
  putRoles(f, { graphify: ['B'], judge: [] });
  const g = autoKind(f, 'graphify');
  assert.equal(g.status, 0, g.stderr);
  assert.equal(usedKey(f), 'BBBB');
  const j = fixture();
  putRoles(j, { graphify: ['B'], judge: [] });
  const r = autoKind(j, 'judge');
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stderr, /judge entry ignored \(empty-role:judge\)/);
  assert.deepEqual(policyLines(j), []);
});

test('judge:[B,E] routes to B and says the entry was kept as [B]', () => {
  const f = fixture();
  putRoles(f, { judge: ['B', 'E'] });
  const r = autoKind(f, 'judge');
  assert.equal(r.status, 0, r.stderr);
  assert.equal(usedKey(f), 'BBBB');
  assert.match(r.stderr, /judge entry kept as \[B\]/);
});

test('an invalid map: eval and graphify both refuse on the broken map', () => {
  const f = fixture();
  f.snapshot.accounts.B.expires_at += 7200;
  f.save();
  putRoles(f, '{not json');
  const e = autoKind(f, 'eval');
  assert.equal(e.status, 2, e.stderr);
  assert.match(e.stderr, /^claude-api: refused: eval role map broken \(invalid-role-map:not-json\); fix or remove roles\.json$/m);
  assert.equal(f.called(), false);
  const g = autoKind(f, 'graphify');
  assert.equal(g.status, 2, g.stderr);
  assert.match(g.stderr, /^claude-api: refused: graph role map broken \(invalid-role-map:not-json\); fix or remove roles\.json$/m);
  assert.equal(f.called(), false);
});

test('a mapped judge from another repo is refused-policy: the map never widens the repo', () => {
  const f = fixture();
  putRoles(f, { judge: ['B'] });
  const r = autoKind(f, 'judge', { HIMMEL_API_AUTO_REPO_DIR: commonDirOf(OTHER_REPO) });
  assert.equal(r.status, 2, r.stderr);
  assert.match(r.stderr, /auto routing is for the himmel repo only/);
  assert.equal(f.called(), false);
  assert.equal(policyLines(f).length, 1);
});

test('a named account never reads the role map', () => {
  const f = fixture();
  putRoles(f, '{not json');
  const r = launch(keyFiles(f), { HIMMEL_API_ACCOUNT: 'A', HIMMEL_API_KIND: 'judge' });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(usedKey(f), 'AAAA');
  assert.doesNotMatch(r.stderr, /role map/);
});

test('a kind that is not a role (constructor, probe, other) uses the default order although the map is valid', () => {
  for (const kind of ['constructor', 'probe', 'other']) {
    const f = fixture();
    putRoles(f, { judge: ['B'], graphify: ['A'] });
    const r = autoKind(f, kind);
    assert.equal(r.status, 0, `${kind}: ${r.stderr}`);
    assert.equal(f.called(), true);
  }
});

test('with no roles.json an auto graphify call still picks over all accounts and eval uses the default order', () => {
  const f = fixture();
  f.snapshot.accounts.A.expires_at += 7200;
  f.save();
  const g = autoKind(f, 'graphify');
  assert.equal(g.status, 0, g.stderr);
  assert.equal(usedKey(f), 'BBBB');
  assert.doesNotMatch(g.stderr, /role map/);
  const e = autoKind(fixture(), 'eval');
  assert.equal(e.status, 0, e.stderr);
});

test('K4: a graphify invalid-key answer on A tags A and sends one graph-key-A alert; an accepted call clears the tag and the sentinel', () => {
  const f = fixture();
  const a = graphAlerts(f);
  const env = { ...keyFiles(f), ...a.env, HIMMEL_API_ACCOUNT: 'A', HIMMEL_API_KIND: 'graphify' };
  const r = launch(env, { HIMMEL_API_JOB_ID: 'job-k4-1', STUB_OUT: INVALID, STUB_RC: '1' });
  assert.equal(r.status, 6, r.stderr);
  assert.equal(Number.isInteger(keyMark(f)), true);
  assert.equal(a.messages().length, 1);
  assert.match(a.messages()[0], /^graph-key-A: account A API key rejected\. Cause: the provider answered invalid api key\. Do: rotate ~\/\.himmel\/state\/api-credit\/key-A\.env, or remove A from the route or the graphify role\./);
  assert.ok(!a.messages().join('\n').includes(KEY_A));
  assert.equal(a.sentinels().length, 1);
  const ok = launch(env, { HIMMEL_API_JOB_ID: 'job-k4-2' });
  assert.equal(ok.status, 0, ok.stderr);
  assert.equal(keyMark(f), undefined);
  assert.deepEqual(a.sentinels(), []);
});

test('K4 sub-row: a judge call accepted on A clears the sentinel a graphify rejection raised, so the next rejection sends again', () => {
  const f = fixture();
  const a = graphAlerts(f);
  const env = { ...keyFiles(f), ...a.env, HIMMEL_API_ACCOUNT: 'A' };
  assert.equal(launch(env, { HIMMEL_API_KIND: 'graphify', HIMMEL_API_JOB_ID: 'job-k4s-1', STUB_OUT: INVALID, STUB_RC: '1' }).status, 6);
  assert.equal(a.sentinels().length, 1);
  const judge = launch(env, { HIMMEL_API_KIND: 'judge', HIMMEL_API_JOB_ID: 'job-k4s-2' });
  assert.equal(judge.status, 0, judge.stderr);
  assert.deepEqual(a.sentinels(), []);
  assert.equal(launch(env, { HIMMEL_API_KIND: 'graphify', HIMMEL_API_JOB_ID: 'job-k4s-3', STUB_OUT: INVALID, STUB_RC: '1' }).status, 6);
  assert.equal(a.messages().length, 2);
});

test('K4b: a credit-too-low answer marks exhausted only: no key tag, no graph-key alert, and a planted sentinel survives the next accepted call', () => {
  const f = fixture();
  const a = graphAlerts(f);
  const env = { ...keyFiles(f), ...a.env, HIMMEL_API_ACCOUNT: 'A', HIMMEL_API_KIND: 'graphify' };
  const r = launch(env, { HIMMEL_API_JOB_ID: 'job-k4b-1', STUB_OUT: TOO_LOW, STUB_RC: '1' });
  assert.equal(r.status, 6, r.stderr);
  assert.equal(Number.isInteger(JSON.parse(readFileSync(f.paths.state, 'utf8')).accounts.A.exhausted_at), true);
  assert.equal(keyMark(f), undefined);
  assert.deepEqual(a.messages(), []);
  a.plant();
  assert.equal(launch(env, { HIMMEL_API_JOB_ID: 'job-k4b-2' }).status, 0);
  assert.deepEqual(a.sentinels(), ['graph-key-A.planted']);
});

test('K4c: a judge invalid-key answer tags A and sends no graph-key alert', () => {
  const f = fixture();
  const a = graphAlerts(f);
  const r = launch({ ...keyFiles(f), ...a.env }, { HIMMEL_API_ACCOUNT: 'A', HIMMEL_API_KIND: 'judge', HIMMEL_API_JOB_ID: 'job-k4c-1', STUB_OUT: INVALID, STUB_RC: '1' });
  assert.equal(r.status, 6, r.stderr);
  assert.equal(Number.isInteger(keyMark(f)), true);
  assert.deepEqual(a.messages(), []);
  assert.deepEqual(a.sentinels(), []);
});

test('K5 and K5b: a broken role map refuses an auto graphify call before any spawn, with no policy record, no fallback and no alert; C91 stays OK', () => {
  for (const [map, cause] of [['{not json', 'invalid-role-map:not-json'], [JSON.stringify({ version: 1, roles: { graphify: ['E'] } }), 'empty-role:graphify']]) {
    const f = fixture();
    const a = graphAlerts(f);
    putRoles(f, map);
    const env = { ...keyFiles(f), ...a.env };
    delete env.HIMMEL_API_FALLBACK;
    const r = launch(env, { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'graphify' });
    assert.equal(r.status, 2, `${cause}: ${r.stderr}`);
    assert.match(r.stderr, new RegExp(`^claude-api: refused: graph role map broken \\(${cause}\\); fix or remove roles\\.json$`, 'm'));
    assert.equal(f.called(), false);
    assert.equal(existsSync(`${f.paths.log}.fb`), false);
    assert.deepEqual(policyLines(f), []);
    assert.equal(existsSync(f.paths.alertLog), false);
    assert.deepEqual(a.messages(), []);
    const doctor = spawnSync('bash', [join(HIMMEL_REPO, 'scripts', 'himmel-doctor.sh'), '--only', 'C91', '--no-color'],
      { env: { PATH: process.env.PATH, HOME: f.dir, CLAUDE_DIR: join(f.dir, 'claude'), HIMMEL_API_ALERT_DIR: f.env.HIMMEL_API_ALERT_DIR }, encoding: 'utf8' });
    assert.match(doctor.stdout, /OK\s+C91-api-policy-refusals/, doctor.stdout);
  }
  const g = fixture();
  putRoles(g, { graphify: ['B', 'E'] });
  const p = autoKind(g, 'graphify');
  assert.equal(p.status, 0, p.stderr);
  assert.equal(usedKey(g), 'BBBB');
});

test('10425: an unknown balance (no snapshot, BANK-UNKNOWN) is not a block: the call runs on the named account', () => {
  const f = fixture();
  rmSync(f.paths.snapshot);
  const r = f.run(f.good, FB_ON);
  assert.equal(r.status, 0, r.stderr);
  assert.doesNotMatch(r.stderr, /refused/);
  assert.equal(f.called(), true);
  assert.match(readFileSync(f.paths.env, 'utf8'), /^key_present=1$/m);
  assert.equal(fbCalls(f), 0);
});

test('10425: a stale balance (BANK-STALE) is not a block: the call runs on the named account', () => {
  const f = fixture();
  Object.assign(f.snapshot.accounts.A, { source: 'automatic-snapshot', observed_at: f.now - 700 });
  f.save();
  const r = f.run(f.good, FB_ON);
  assert.equal(r.status, 0, r.stderr);
  assert.doesNotMatch(r.stderr, /refused/);
  assert.equal(f.called(), true);
  assert.equal(fbCalls(f), 0);
});

test('10425: a locked ledger refuses under its own name, and the alert says ledger-locked, never a bare BANK-UNKNOWN', () => {
  const f = fixture();
  stationGrant(f.dir);
  mkdirSync(`${f.paths.state}.lock`);
  const r = f.run(f.good, { ...FB_ON, HIMMEL_API_KIND: 'eval', HIMMEL_API_LOCK_WAIT_MS: '100' });
  assert.equal(f.called(), false, r.stderr);
  assert.equal(fbCalls(f), 1);
  assert.match(r.stderr, /refused: .*ledger-locked/);
  assert.equal(alerts(f).length, 1);
  assert.match(alertText(f), /ledger-locked/);
  assert.doesNotMatch(alertText(f), /api bank gate said BANK-UNKNOWN/);
});

test('10425: a later successful call clears an older exhaustion mark', () => {
  const f = fixture();
  markAt(f, f.now - 4000);
  const r = f.run();
  assert.equal(r.status, 0, r.stderr);
  assert.equal(f.status().exhausted_at, null);
});

test('10425: our own cap never blocks by default; with enforce_budget on it refuses before any call and names it', () => {
  const f = fixture();
  const spent = () => writeFileSync(f.paths.state, JSON.stringify({ version: 1, accounts: { A: { organization_id: 'org-a', cycle_id: 'cycle-a', discrepancy: false,
    jobs: { spent: { status: 'settled', maximum_usd: '0.950000', actual_usd: '0.950000', reserved_at: f.now, timeout_s: 3600 } } } } }));
  spent();
  const free = f.run();
  assert.equal(free.status, 0, free.stderr);
  assert.equal(f.called(), true);
  rmSync(f.paths.log);
  spent();
  f.config.enforce_budget = true;
  f.save();
  const r = f.run(f.good, { HIMMEL_API_JOB_ID: 'job-enforce' });
  assert.equal(r.status, 2, r.stderr);
  assert.equal(f.called(), false);
  assert.match(r.stderr, /refused: .*(over-cap|insufficient-headroom)/);
});

test('Uj5606a: a preflight that exits nonzero with no output (seam guard exit 96) refuses, and no claude runs', () => {
  const f = fixture();
  const r = shadowPreflight(f, 'exit 96')();
  assert.equal(r.status, 2, r.stderr);
  assert.equal(f.called(), false, 'the API call must not run');
  assert.match(r.stderr, /^claude-api: refused: api bank gate said BANK-UNKNOWN$/m);
});

test('Uj5606a: a preflight that prints no known verdict refuses; a printed BANK-STALE still proceeds', () => {
  const f = fixture();
  const r = shadowPreflight(f, 'echo MAYBE')();
  assert.equal(r.status, 2, r.stderr);
  assert.equal(f.called(), false, 'the API call must not run');
  assert.match(r.stderr, /^claude-api: refused: api bank gate said BANK-UNKNOWN$/m);
  const g = fixture();
  const ok = shadowPreflight(g, 'echo BANK-STALE')();
  assert.equal(ok.status, 0, ok.stderr);
  assert.equal(g.called(), true);
});

test('a chain calls the accounts in the order it names, whatever the account in the environment says', () => {
  for (const [value, first] of [['A,B', 'AAAA'], ['B,A', 'BBBB']]) {
    const f = fixture();
    const r = chain(f, value, { HIMMEL_API_ACCOUNT: 'A' });
    assert.equal(r.status, 0, `${value}: ${r.stderr}`);
    assert.deepEqual(keysUsed(f), [first], value);
  }
});

test('a chain stops at the first account that answers and walks on past a credit-exhausted or rejected one', () => {
  const answered = fixture();
  assert.equal(chain(answered, 'A,B').status, 0);
  assert.deepEqual(keysUsed(answered), ['AAAA']);
  const dry = fixture();
  const r = chain(dry, 'B,A', { STUB_DEAD_TAILS: 'BBBB', STUB_DEAD_OUT: DEAD });
  assert.equal(r.status, 0, r.stderr);
  assert.deepEqual(keysUsed(dry), ['BBBB', 'AAAA']);
  assert.match(r.stdout, /"result":"hi"/);
  const bad = fixture();
  const k = chain(bad, 'A,B', { STUB_DEAD_TAILS: 'AAAA', STUB_DEAD_OUT: INVALID_KEY });
  assert.equal(k.status, 0, k.stderr);
  assert.deepEqual(keysUsed(bad), ['AAAA', 'BBBB']);
  const failed = fixture();
  const x = chain(failed, 'A,B', { STUB_DEAD_TAILS: 'AAAA', STUB_DEAD_OUT: CALL_FAIL, STUB_RC: '1' });
  assert.equal(x.status, 1, x.stderr);
  assert.deepEqual(keysUsed(failed), ['AAAA']);
});

test('a chain ending in sub runs the call on the subscription once its accounts are spent, with HIMMEL_API_FALLBACK unset', () => {
  const f = fixture();
  native(f, 10);
  const r = chain(f, 'A,B,sub', { HIMMEL_API_FALLBACK: undefined, STUB_DEAD_TAILS: 'AAAA,BBBB', STUB_DEAD_OUT: DEAD, STUB_FB_OUT: FB_OK });
  assert.equal(r.status, 0, r.stderr);
  assert.deepEqual(keysUsed(f), ['AAAA', 'BBBB']);
  assert.equal(fbCalls(f), 1);
  assert.match(r.stdout, /from-sub/);
});

test('a chain without sub never takes the subscription, even with HIMMEL_API_FALLBACK=on', () => {
  const f = fixture();
  native(f, 10);
  const r = chain(f, 'A,B', { ...FB_ON, STUB_DEAD_TAILS: 'AAAA,BBBB', STUB_DEAD_OUT: DEAD, STUB_FB_OUT: FB_OK });
  assert.equal(r.status, 6, r.stderr);
  assert.deepEqual(keysUsed(f), ['AAAA', 'BBBB']);
  assert.equal(fbCalls(f), 0);
  assert.match(r.stderr, /fallback: off \(HIMMEL_API_CHAIN allows no subscription step\)/);
});

test('a user with no API account and the chain sub gets the answer from the subscription, with the lane off and no key', () => {
  const f = fixture();
  native(f, 10);
  const r = f.run(f.good, { HIMMEL_API_LANE: undefined, HIMMEL_API_ACCOUNT: undefined, HIMMEL_API_KEY_ID: undefined,
    ANTHROPIC_API_KEY: undefined, HIMMEL_API_CHAIN: 'sub', HIMMEL_API_KIND: 'bulk', HIMMEL_API_FALLBACK: undefined, STUB_FB_OUT: FB_OK });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(fbCalls(f), 1);
  assert.equal(f.called(), false, 'an API call was made');
  assert.match(r.stdout, /from-sub/);
  assert.equal(alerts(f).length, 0, 'the chosen route raised an alert');
});

test('the chain sub replays a stdin prompt on the subscription', () => {
  const f = fixture();
  native(f, 10);
  const r = spawnSync('bash', [LAUNCH, ...STDIN_ONLY], { env: { ...keyFiles(f), HIMMEL_API_CHAIN: 'sub', HIMMEL_API_KIND: 'bulk', HIMMEL_API_FALLBACK: undefined,
    STUB_STDIN: join(f.dir, 'stdin.seen'), STUB_FB_OUT: FB_OK }, input: PROMPT, encoding: 'utf8', cwd: HIMMEL_REPO });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(readFileSync(join(f.dir, 'stdin.seen.fb'), 'utf8'), PROMPT);
});

test('a malformed chain is refused before any call and never takes the subscription', () => {
  for (const value of ['A,sub,B', 'sub,A', 'E', 'a', 'A,A', 'A,,B', ',A', 'A,', 'auto', 'A B', 'sub\nA', 'A\nsub']) {
    const f = fixture();
    native(f, 10);
    const r = chain(f, value, { ...FB_ON, STUB_FB_OUT: FB_OK });
    assert.equal(r.status, 2, `${value}: ${r.stderr}`);
    assert.match(r.stderr, /refused: HIMMEL_API_CHAIN /, value);
    assert.deepEqual(keysUsed(f), [], value);
    assert.equal(fbCalls(f), 0, value);
  }
});

test('a chain with a caller ANTHROPIC_API_KEY fails closed: no account is tried and the subscription never runs', () => {
  const f = fixture();
  native(f, 10);
  const r = chain(f, 'A,sub', { HIMMEL_API_KIND: 'bulk', HIMMEL_API_FALLBACK: undefined, ANTHROPIC_API_KEY: DUMMY, STUB_FB_OUT: FB_OK });
  assert.equal(r.status, 2, r.stderr);
  assert.match(r.stderr, /a caller ANTHROPIC_API_KEY cannot follow/);
  assert.deepEqual(keysUsed(f), []);
  assert.equal(fbCalls(f), 0);
});

test('a sender that is only under $HOME/.bun/bin is found from a timer job\'s short PATH', () => {
  const op = routeFixture({ allowFrom: ['1234567'] });
  const own = join(op.f.dir, '.bun', 'bin');
  mkdirSync(own, { recursive: true });
  const log = join(op.f.dir, 'own.log');
  writeFileSync(join(own, 'bun'), `#!/bin/bash\necho "args=$*" >> '${log}'\nenv > '${log}.env'\n`, { mode: 0o700 });
  const path = process.env.PATH.split(':').filter(Boolean).map((d, i) => {
    if (!existsSync(join(d, 'bun'))) return d;
    const mirror = join(op.f.dir, `nobun${i}`);
    mkdirSync(mirror);
    for (const n of readdirSync(d)) if (n !== 'bun') symlinkSync(join(d, n), join(mirror, n));
    return mirror;
  }).join(':');
  assert.notEqual(spawnSync('/bin/bash', ['-c', 'command -v bun'], { env: { PATH: path } }).status, 0);
  const r = op.go({ PATH: path });
  assert.deepEqual(op.undelivered(), []);
  assert.match(readFileSync(`${log}.env`, 'utf8'), /^PATH=/m);
  keyNowhere(op.f, r);
  assert.match(readFileSync(log, 'utf8'), /chief-route\.ts reply --kind api-lane-alert 1234567 /);
});
