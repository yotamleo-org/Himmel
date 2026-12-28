// claude-api.sh cases, 2 of 4: launch record, credit ledger, settlement, key files and
// launch arguments. Set-up is in testlib-claude-api.mjs.
import { test as nodeTest } from 'node:test';
import { shard } from './testlib-shard.mjs';
const test = shard(nodeTest);
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { stationGrant } from './station-fallback.test.mjs';
import {
  HERE, LAUNCH, STRIP, MEASURE, STATE, DUMMY, SESSION_ARGV0, HIMMEL_REPO, fixture, FB_ON, FB_OK, CALL_FAIL,
  alerts, alertText, fbCalls, fbArgs, STDIN_ONLY, PROMPT, KEY_B, keyFiles, launch, ledgerAtCap, DEAD, keysUsed,
  exhaustedAt, EVAL_GRANT, REFUSED_FIRST, REFUSED_LATE, fourAccounts,
} from './testlib-claude-api.mjs';

const SELECTOR_INPUTS = ['supported-models.json'];

test('a lane call from inside a Claude Code session drops the session markers, so it bills as -p/Agent SDK usage', () => {
  const f = fixture();
  const env = { ...f.env, CLAUDECODE: '1', CLAUDE_CODE_ENTRYPOINT: 'cli', CLAUDE_CODE_SESSION_ID: 's-1',
    CLAUDE_CODE_CHILD_SESSION: '1', CLAUDE_CODE_MESSAGING_TOKEN: 'msg-dummy', CLAUDE_CODE_MESSAGING_SOCKET: '/x/s.sock',
    CLAUDE_JOB_DIR: '/x/jobs/launcher', CLAUDE_CODE_EFFORT_LEVEL: 'max',
    CLAUDE_EFFORT: 'max', CLAUDE_PID: '1', AI_AGENT: 'claude-code' };
  const r = spawnSync('bash', [LAUNCH, ...f.good], { env, encoding: 'utf8', argv0: SESSION_ARGV0 });
  assert.equal(r.status, 0, r.stderr);
  const seen = readFileSync(f.paths.env, 'utf8');
  assert.match(seen, /^session_markers=0$/m);
  assert.match(seen, /^scrub=1$/m);
});

test('source metadata is preserved in the secret-free launch record', () => {
  const f = fixture();
  assert.equal(f.run().status, 0);
  const rec = JSON.parse(f.record().trim());
  assert.equal(rec.source, 'operator-console-snapshot');
  assert.deepEqual([rec.account, rec.organization_id, rec.key_id, rec.cycle_id, rec.model, rec.outcome],
    ['A', 'org-a', 'key-a', 'cycle-a', 'claude-haiku-5-5', 'settled']);
  for (const text of [f.record(), readFileSync(f.paths.state, 'utf8')]) assert.ok(!text.includes(DUMMY));
});

test('a reading of zero left is our estimate, not a block: the named account runs and the API credit answer decides', () => {
  const f = fixture();
  f.snapshot.accounts.A.remaining_usd = '0';
  f.save();
  writeFileSync(f.env.CADENCE_USAGE_CACHE, JSON.stringify({ five_hour: { utilization: 1 }, seven_day: { utilization: 1 } }));
  const r = f.run();
  assert.equal(r.status, 0, r.stderr);
  assert.doesNotMatch(r.stderr, /refused/);
  assert.equal(f.called(), true);
  f.config.enforce_budget = true;
  f.save();
  const e = f.run(f.good, { HIMMEL_API_JOB_ID: 'job-enforce' });
  assert.match(e.stderr, /api bank gate said SKIPPED-BANK; an unknown, stale or estimated balance is not a block/);
});

test('no automatic A/B rotation: a named A with zero left runs on A and B stays untouched', () => {
  const f = fixture();
  f.snapshot.accounts.A.remaining_usd = '0';
  f.save();
  assert.equal(f.run().status, 0);
  assert.equal(f.called(), true);
  assert.equal(f.status('B').reserved_usd, '0.000000');
  assert.equal(f.status('B').spent_est_usd, '0.000000');
});

test('absent key and selector/credential mismatch refuse before any spawn', () => {
  const f = fixture();
  const absent = f.run(f.good, { ANTHROPIC_API_KEY: '' });
  assert.equal(absent.status, 2);
  assert.match(absent.stderr, /no ANTHROPIC_API_KEY and no key file for account A/);
  const mismatch = f.run(f.good, { HIMMEL_API_KEY_ID: 'key-b' });
  assert.equal(mismatch.status, 2);
  assert.match(mismatch.stderr, /key id does not match account A/);
  const noId = f.run(f.good, { HIMMEL_API_KEY_ID: '' });
  assert.equal(noId.status, 2);
  assert.equal(f.called(), false);
  assert.equal(f.status().reserved_usd, '0.000000');
});

for (const [name, extra, pattern] of [
  ['bedrock flag', { CLAUDE_CODE_USE_BEDROCK: '1' }, /conflicting provider flag CLAUDE_CODE_USE_BEDROCK/],
  ['vertex flag', { CLAUDE_CODE_USE_VERTEX: '1' }, /conflicting provider flag CLAUDE_CODE_USE_VERTEX/],
  ['auth token', { ANTHROPIC_AUTH_TOKEN: 'tok-dummy' }, /conflicting provider ANTHROPIC_AUTH_TOKEN/],
  ['openrouter lane', { HIMMEL_CLAUDE_LANE: 'openrouter' }, /conflicting lane/],
]) {
  test(`conflicting provider (${name}) refuses`, () => {
    const f = fixture();
    const r = f.run(f.good, extra);
    assert.equal(r.status, 2);
    assert.match(r.stderr, pattern);
    assert.equal(f.called(), false);
  });
}

test('lane is OFF without the opt-in and invalid accounts refuse', () => {
  const f = fixture();
  assert.match(f.run(f.good, { HIMMEL_API_LANE: '' }).stderr, /api lane is OFF/);
  assert.match(f.run(f.good, { HIMMEL_API_ACCOUNT: 'E' }).stderr, /must be A, B, C or D/);
  assert.match(f.run(f.good, { HIMMEL_API_ACCOUNT: '' }).stderr, /must be A, B, C or D/);
  assert.equal(f.called(), false);
});

test('argument policy: print only, no bg/cloud/bypass, explicit mode, model and budget', () => {
  const f = fixture();
  const cases = [
    [['say hi', '--model', 'm', '--permission-mode', 'plan', '--max-budget-usd', '1'], /only -p/],
    [[...f.good, '--bg'], /not allowed/],
    [[...f.good, '--cloud'], /not allowed/],
    [[...f.good, '--dangerously-skip-permissions'], /not allowed/],
    [['-p', 'x', '--model', 'm', '--permission-mode', 'bypassPermissions', '--max-budget-usd', '1'], /bypassPermissions/],
    [['-p', 'x', '--model', 'm', '--max-budget-usd', '1'], /--permission-mode is required/],
    [['-p', 'x', '--permission-mode', 'plan', '--max-budget-usd', '1'], /--model is required/],
    [['-p', 'x', '--model', 'm', '--permission-mode', 'plan'], /--max-budget-usd is required/],
    [[...f.good, '--output-format', 'text'], /must be json/],
  ];
  for (const [args, pattern] of cases) {
    const r = f.run(args);
    assert.equal(r.status, 2, args.join(' '));
    assert.match(r.stderr, pattern);
  }
  assert.equal(f.called(), false);
  assert.equal(f.status().reserved_usd, '0.000000');
});

test('unverified completion keeps the full reservation as unknown', () => {
  const f = fixture();
  const r = f.run(f.good, { STUB_OUT: 'not json' });
  assert.equal(r.status, 0);
  assert.equal(f.status().reserved_usd, '0.100000');
  assert.equal(JSON.parse(f.record().trim()).outcome, 'unknown');
  const error = fixture();
  error.run(error.good, { STUB_OUT: JSON.stringify({ type: 'result', is_error: true, total_cost_usd: 0.01 }) });
  assert.equal(error.status().reserved_usd, '0.100000');
});

test('judge: bypass flags in any spelling and caller-supplied tool/settings/mcp flags are refused', () => {
  const f = fixture();
  const flags = ['--dangerously-skip-permissions=true', '--dangerously-skip-permissions=anything', '--allow-dangerously-skip-permissions=false',
    '--allowedTools', '--allowedTools=Bash', '--allowed-tools', '--allowed-tools=Bash', '--settings', '--settings={}', '--mcp-config', '--mcp-config=x.json',
    '--Dangerously-Skip-Permissions=true', '--dangerously_skip_permissions', '--ALLOWEDTOOLS=Bash', '--allowed_tools', '--MCP_CONFIG',
    '--tools', '--tools=Bash', '--TOOLS=Bash',
    '--plugin-dir', '--plugin-dir=x', '--plugin_dir', '--add-dir', '--add-dir=x', '@args.txt',
    '--plugin-url', '--plugin-url=x', '--environment', '--environment=x', '--remote-control', '--remote_control',
    '--agent', '--agent=x', '--agents', '--agents={}'];
  for (const flag of flags) {
    const r = f.run([...f.good, flag, ...(flag.includes('=') ? [] : ['x'])]);
    assert.equal(r.status, 2, flag);
    assert.match(r.stderr, /not allowed/, flag);
  }
  assert.equal(f.called(), false);
  assert.equal(f.status().reserved_usd, '0.000000');
});

test('only allowlisted caller flags pass; an unknown, attached or clustered flag is refused with no spawn or reservation', () => {
  const f = fixture();
  const flags = ['--some-future-flag', '--some-future-flag=1', '--SOME_FUTURE_FLAG', '-x', '-pc', '-pp', '-c', '-r', '-', '--print=x',
    '--resume', '--continue', '--fork-session', '--system-prompt', '--append-system-prompt', '--disallowedTools', '--strict-mcp-config',
    '--setting-sources', '--betas', '--fallback-model', '--debug-file', '--ide', '--chrome', '--teleport', '--session-id', '--MODEL=x', '--Effort'];
  for (const flag of flags) {
    const r = f.run([...f.good, flag, ...(flag.includes('=') ? [] : ['x'])]);
    assert.equal(r.status, 2, flag);
    assert.match(r.stderr, /not allowed/, flag);
  }
  assert.equal(f.called(), false);
  assert.equal(f.status().reserved_usd, '0.000000');
});

test('--effort, in both spellings, and the positional prompt still pass', () => {
  for (const [spelled, seen] of [[['--effort', 'high'], /--effort high/], [['--effort=low'], /--effort low/]]) {
    const ok = fixture();
    assert.equal(ok.run([...ok.good, ...spelled]).status, 0);
    assert.match(readFileSync(ok.paths.env, 'utf8'), seen);
  }
  const f = fixture();
  for (const bad of [['--effort'], ['--effort', '--settings'], ['--effort=a b']]) {
    const r = f.run([...f.good, ...bad]);
    assert.equal(r.status, 2, bad.join(' '));
  }
});

test('--append-system-prompt-file, in both spellings, takes a readable regular file and reaches claude unchanged', () => {
  const FLAG = '--append-system-prompt-file';
  const probe = fixture();
  const file = join(probe.dir, 'system.txt');
  writeFileSync(file, 'fixed instructions\n');
  const link = join(probe.dir, 'system-link.txt');
  symlinkSync(file, link);
  const spaced = join(probe.dir, 'system prompt.txt');
  writeFileSync(spaced, 'fixed instructions\n');
  for (const [spelled, seen] of [[[FLAG, file], file], [[`${FLAG}=${file}`], file], [[FLAG, link], link], [[FLAG, spaced], spaced], [[`${FLAG}=${spaced}`], spaced]]) {
    const ok = fixture();
    const r = ok.run([...ok.good, ...spelled]);
    assert.equal(r.status, 0, r.stderr);
    assert.ok(readFileSync(ok.paths.env, 'utf8').includes(`${FLAG} ${seen} `), spelled.join(' '));
  }
  const fb = fixture();
  const r = fb.run([...fb.good, FLAG, file], { ...FB_ON, HIMMEL_API_ACCOUNT: 'E', STUB_FB_OUT: FB_OK, CLAUDE_CODE_OAUTH_TOKEN: 'oauth-dummy', CLAUDECODE: '1' }, { argv0: SESSION_ARGV0 });
  assert.equal(r.status, 0, r.stderr);
  assert.ok(fbArgs(fb).join(' ').includes(`${FLAG} ${file}`), 'the subscription fallback carries the same system prompt');
});

test('--append-system-prompt-file refuses anything but a readable regular file, with no spawn or reservation', () => {
  const FLAG = '--append-system-prompt-file';
  const f = fixture();
  const dir = join(f.dir, 'a-dir');
  mkdirSync(dir);
  const fifo = join(f.dir, 'a-fifo');
  assert.equal(spawnSync('mkfifo', [fifo]).status, 0);
  const dirLink = join(f.dir, 'dir-link');
  symlinkSync(dir, dirLink);
  const dangling = join(f.dir, 'dangling-link');
  symlinkSync(join(f.dir, 'gone'), dangling);
  const unreadable = join(f.dir, 'unreadable.txt');
  writeFileSync(unreadable, 'x', { mode: 0o000 });
  writeFileSync(join(f.dir, '--dangerously-skip-permissions'), 'x');
  const bad = [[FLAG, join(f.dir, 'missing.txt')], [`${FLAG}=${join(f.dir, 'missing.txt')}`], [FLAG, dir], [`${FLAG}=${dir}`], [FLAG, fifo],
    [FLAG, '/dev/null'], [FLAG, dirLink], [FLAG, dangling], [FLAG, ''], [`${FLAG}=`], [FLAG],
    [FLAG, '--dangerously-skip-permissions'], [`${FLAG}=--dangerously-skip-permissions`]];
  if (process.getuid() !== 0) bad.push([FLAG, unreadable]);
  for (const spelled of bad) {
    const r = f.run([...f.good, ...spelled], {}, { cwd: f.dir });
    assert.equal(r.status, 2, spelled.join(' '));
    assert.match(r.stderr, /--append-system-prompt-file/, spelled.join(' '));
  }
  const file = join(f.dir, 'system.txt');
  writeFileSync(file, 'fixed instructions\n');
  for (const flag of ['--append-system-prompt', '--system-prompt-file', `${FLAG}-x`, '--APPEND-SYSTEM-PROMPT-FILE']) {
    for (const spelled of [[flag, file], [`${flag}=${file}`]]) {
      const r = f.run([...f.good, ...spelled]);
      assert.equal(r.status, 2, spelled.join(' '));
      assert.match(r.stderr, /not allowed/, spelled.join(' '));
    }
  }
  assert.equal(f.called(), false);
  assert.equal(f.status().reserved_usd, '0.000000');
});

test('--model and --permission-mode refuse dash-led values and the mode is an allowlist, in both spellings', () => {
  const f = fixture();
  const without = (flag) => f.good.filter((_, i, a) => a[i] !== flag && a[i - 1] !== flag);
  const cases = [
    [['--model', '--anything'], /--model/], [['--model=--anything'], /--model/], [['--model', '-x'], /--model/],
    [['--permission-mode', '--dangerously-skip-permissions'], /permission mode/], [['--permission-mode=-x'], /permission mode/],
    [['--permission-mode', 'BypassPermissions'], /permission mode/], [['--permission-mode=BYPASSPERMISSIONS'], /permission mode/],
    [['--permission-mode', 'bypass_permissions'], /permission mode/], [['--permission-mode', 'nonsense'], /permission mode/],
  ];
  for (const [flag, re] of cases) {
    const r = f.run([...without(flag[0].split('=')[0]), ...flag]);
    assert.equal(r.status, 2, flag.join(' '));
    assert.match(r.stderr, re, flag.join(' '));
  }
  assert.equal(f.called(), false);
  assert.equal(f.status().reserved_usd, '0.000000');
  for (const mode of ['default', 'plan', 'acceptEdits', 'dontAsk', 'auto']) {
    const ok = fixture();
    assert.equal(ok.run([...without('--permission-mode'), `--permission-mode=${mode}`]).status, 0, mode);
  }
});

test('the exact argv shape scripts/eval/lane-quality/run.sh sends still passes', () => {
  const f = fixture();
  const r = f.run(['-p', 'do the task', '--model', 'claude-haiku-5-5', '--permission-mode', 'auto', '--output-format', 'json',
    '--max-budget-usd', '0.10', '--effort', 'high']);
  assert.equal(r.status, 0, r.stderr);
  assert.match(readFileSync(f.paths.env, 'utf8'), /--permission-mode auto/);
});

test('an argument terminator is refused so the enforced options stay options', () => {
  const f = fixture();
  const r = f.run(['-p', '--', 'x', '--model', 'm', '--permission-mode', 'plan', '--max-budget-usd', '0.10']);
  assert.equal(r.status, 2);
  assert.match(r.stderr, /argument terminator/);
  assert.equal(f.called(), false);
});

test('a cost above the reservation is recorded as overrun, never as settled', () => {
  const f = fixture();
  const r = f.run(f.good, { STUB_OUT: JSON.stringify({ type: 'result', is_error: false, total_cost_usd: 0.5 }) });
  assert.equal(r.status, 0);
  assert.match(r.stderr, /exceeded the reservation/);
  assert.equal(JSON.parse(f.record().trim()).outcome, 'overrun');
});

test('model and job id with JSON-unsafe characters refuse before any spawn', () => {
  const f = fixture();
  const bad = f.run(['-p', 'x', '--model', 'm"x', '--permission-mode', 'plan', '--max-budget-usd', '0.10']);
  assert.equal(bad.status, 2);
  assert.match(bad.stderr, /--model has characters/);
  const job = f.run(f.good, { HIMMEL_API_JOB_ID: 'j"1' });
  assert.equal(job.status, 2);
  assert.match(job.stderr, /job id has characters/);
  assert.equal(f.called(), false);
  assert.equal(existsSync(join(f.dir, 'launches.jsonl')), false);
});

test('a retired or unlisted model exits 2 naming the current one, with no spawn, no reservation and no subscription fallback', () => {
  const f = fixture();
  const args = (model) => ['-p', 'x', '--model', model, '--permission-mode', 'plan', '--max-budget-usd', '0.10'];
  for (const [model, family, current] of [['claude-opus-4-6', 'opus', 'claude-opus-5-6'], ['claude-sonnet-4-5', 'sonnet', 'claude-sonnet-5-6'],
    ['claude-haiku-3-5', 'haiku', 'claude-haiku-5-5'], ['claude-opus-9-9', 'opus', 'claude-opus-5-6']]) {
    const r = f.run(args(model), { HIMMEL_API_FALLBACK: 'on' });
    assert.equal(r.status, 2, `${model}: ${r.stderr}`);
    assert.match(r.stderr, new RegExp(`refused: refusing --model ${model}: .* The current ${family} model is ${current}`), model);
    assert.doesNotMatch(r.stderr, /running on the subscription/, model);
  }
  const unlisted = f.run(args('not-a-model'), { HIMMEL_API_FALLBACK: 'on' });
  assert.equal(unlisted.status, 2, unlisted.stderr);
  assert.match(unlisted.stderr, /refusing --model not-a-model: .* The current models are: claude-/);
  assert.equal(f.called(), false);
  assert.equal(existsSync(join(f.dir, 'launches.jsonl')), false);
});

test('a current model id and the opus alias pass the model gate and reach the call', () => {
  for (const model of ['claude-opus-5-6', 'claude-haiku-5-5', 'opus']) {
    const f = fixture();
    const r = f.run(['-p', 'x', '--model', model, '--permission-mode', 'plan', '--max-budget-usd', '0.10']);
    assert.equal(r.status, 0, `${model}: ${r.stderr}`);
    assert.equal(f.called(), true, model);
    assert.match(readFileSync(f.paths.env, 'utf8'), new RegExp(`--model ${model}( |$)`));
  }
});

test('with enforce_budget on, a budget above the available credit refuses at reservation', () => {
  const f = fixture();
  f.config.enforce_budget = true;
  f.save();
  const r = f.run(['-p', 'x', '--model', 'm', '--permission-mode', 'plan', '--max-budget-usd', '5.00']);
  assert.equal(r.status, 2);
  assert.match(r.stderr, /reservation refused|bank gate/);
  assert.equal(f.called(), false);
});

test('by default a budget above the available credit and past our own cap still runs: only the provider refuses for credit', () => {
  const f = fixture();
  const r = f.run(['-p', 'x', '--model', 'm', '--permission-mode', 'plan', '--max-budget-usd', '5.00']);
  assert.equal(r.status, 0, r.stderr);
  assert.doesNotMatch(r.stderr, /refused/);
  assert.equal(f.called(), true);
});

test('a non-API child is stripped of the key and every lane selector', () => {
  const f = fixture();
  const { HIMMEL_API_FALLBACK, HIMMEL_API_ALERT_CMD, HIMMEL_API_ALERT_DIR, ...lane } = f.env;
  const r = spawnSync('bash', [STRIP, '--', 'env'], { env: { ...lane, HIMMEL_API_CREDIT_FORMAT: 'bank' }, encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
  assert.ok(!r.stdout.includes('ANTHROPIC_API_KEY'));
  assert.ok(!r.stdout.includes(DUMMY));
  assert.ok(!/^HIMMEL_API_/m.test(r.stdout));
  const lq = spawnSync('bash', [STRIP, '--', 'env'], { env: { ...f.env, LQ_API_KEY: DUMMY, LQ_API_ACCOUNT: 'B', LQ_API_KEY_ID: 'k', LQ_API_LANE: 'on' }, encoding: 'utf8' });
  assert.ok(!/^LQ_API_/m.test(lq.stdout), 'LQ_API_* survived strip-env');
  assert.match(r.stdout, /^PATH=/m);
});

test('two shared name lists match their originals', () => {
  const block = readFileSync(join(HERE, 'claude-api.sh'), 'utf8').split('exec env -u CLAUDE_CODE_OAUTH_TOKEN')[1].split('ANTHROPIC_BASE_URL=')[0];
  const named = `-u CLAUDE_CODE_OAUTH_TOKEN ${block}`.match(/(?<=-u )(ANTHROPIC_\w+|CLAUDE_CODE_OAUTH_TOKEN)/g);
  assert.ok(named.length >= 5, `the original list was not read: ${named}`);
  const names = [...named, 'ANTHROPIC_ORG_A_KEY', 'ANTHROPIC_ORG_D_KEY'];
  const env = { PATH: process.env.PATH, ANTHROPIC_BASE_URL: 'kept', ...Object.fromEntries(names.map((n) => [n, DUMMY])) };
  const r = spawnSync('bash', [STRIP, '--', 'env'], { env, encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
  assert.deepEqual(names.filter((n) => new RegExp(`^${n}=`, 'm').test(r.stdout)), []);
  assert.match(r.stdout, /^ANTHROPIC_BASE_URL=kept$/m);
});

test('measure-credit reads the key from a file, refreshes the snapshot and prints only outcome and cost', () => {
  const f = fixture();
  const keyFile = join(f.dir, 'key.env');
  writeFileSync(keyFile, `ANTHROPIC_API_KEY=${DUMMY}\n`, { mode: 0o600 });
  const env = { ...f.env, CLAUDECODE: '1', CLAUDE_CODE_ENTRYPOINT: 'cli' };
  delete env.ANTHROPIC_API_KEY; delete env.HIMMEL_API_LANE; delete env.HIMMEL_API_KEY_ID; delete env.HIMMEL_API_JOB_ID;
  const r = spawnSync('bash', [MEASURE, 'A', 'key-a', keyFile, '1.75'], { env, encoding: 'utf8', argv0: SESSION_ARGV0 });
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /^total_cost_usd=0\.012345$/m);
  assert.match(r.stdout, /^is_error=false$/m);
  for (const text of [r.stdout, r.stderr, f.record()]) assert.ok(!text.includes(DUMMY));
  const seen = readFileSync(f.paths.env, 'utf8');
  assert.match(seen, /^key_present=1$/m);
  assert.match(seen, /^session_markers=0$/m);
  assert.match(seen, /--model claude-haiku-5-5/);
  assert.match(seen, /--max-budget-usd 0\.05/);
  assert.equal(JSON.parse(readFileSync(f.paths.snapshot, 'utf8')).accounts.A.remaining_usd, '1.750000');
});

test('with no key in the caller env the launcher reads key-<account>.env beside the ledger, child env only', () => {
  const f = fixture();
  const r = launch(keyFiles(f), { HIMMEL_API_ACCOUNT: 'B' });
  assert.equal(r.status, 0, r.stderr);
  assert.match(readFileSync(f.paths.env, 'utf8'), /^key_tail=BBBB$/m);
  assert.equal(JSON.parse(f.record().trim()).key_id, 'key-b');
  for (const text of [r.stdout, r.stderr, f.record()]) assert.ok(!text.includes(KEY_B));
});

test('a key file readable by others, or none at all, refuses before any reservation or spawn', () => {
  const f = fixture();
  const loose = launch(keyFiles(f, 0o644), { HIMMEL_API_ACCOUNT: 'A' });
  assert.equal(loose.status, 2);
  assert.match(loose.stderr, /key file for account A must be mode 600/);
  const env = keyFiles(f);
  rmSync(join(f.dir, 'key-A.env'));
  const none = launch(env, { HIMMEL_API_ACCOUNT: 'A' });
  assert.equal(none.status, 2);
  assert.match(none.stderr, /no ANTHROPIC_API_KEY and no key file for account A/);
  assert.equal(f.called(), false);
  assert.equal(f.status().reserved_usd, '0.000000');
});

test('HIMMEL_API_ACCOUNT=auto spends the earliest-expiring grant first, never past its cap', () => {
  const f = fixture();
  f.snapshot.accounts.A.expires_at += 7200;
  f.save();
  const env = keyFiles(f);
  const first = launch(env, { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'graphify', HIMMEL_API_JOB_ID: 'job-auto-1' });
  assert.equal(first.status, 0, first.stderr);
  assert.match(readFileSync(f.paths.env, 'utf8'), /^key_tail=BBBB$/m);
  f.snapshot.accounts.B.remaining_usd = '0.05';
  f.snapshot.accounts.B.reconciled_spent_usd = '0.012345';
  f.save();
  const second = launch(env, { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'graphify', HIMMEL_API_JOB_ID: 'job-auto-2' });
  assert.equal(second.status, 0, second.stderr);
  assert.match(readFileSync(f.paths.env, 'utf8'), /^key_tail=AAAA$/m);
  assert.deepEqual(f.record().trim().split('\n').map((l) => JSON.parse(l).account), ['B', 'A']);
  f.snapshot.accounts.A.remaining_usd = '0.05';
  f.snapshot.accounts.A.reconciled_spent_usd = '0.012345';
  f.config.enforce_budget = true;
  f.save();
  rmSync(f.paths.log);
  const third = launch(env, { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'graphify', HIMMEL_API_JOB_ID: 'job-auto-3' });
  assert.equal(third.status, 2);
  assert.match(third.stderr, /no account has room/);
  assert.equal(f.called(), false);
});

test('auto routing launches on a snapshot older than 24 h and warns', () => {
  const f = fixture();
  for (const a of ['A', 'B']) { f.snapshot.accounts[a].starts_at = f.now - 400000; f.snapshot.accounts[a].observed_at = f.now - 90000; }
  f.save();
  const r = launch(keyFiles(f), { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'graphify', HIMMEL_API_JOB_ID: 'job-stale-1' });
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stderr, /WARN.*credit reading/);
  assert.equal(f.called(), true);
});

test('auto routing launches with no snapshot file at all, inside the caps', () => {
  const f = fixture();
  rmSync(f.paths.snapshot);
  const r = launch(keyFiles(f), { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'graphify', HIMMEL_API_JOB_ID: 'job-nosnap-1' });
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stderr, /WARN.*credit reading/);
  assert.equal(f.called(), true);
});

test('auto routing goes on past the bank gate when the old reading and the ledger leave no room', () => {
  const f = fixture();
  for (const a of ['A', 'B']) { f.snapshot.accounts[a].starts_at = f.now - 400000; f.snapshot.accounts[a].observed_at = f.now - 90000; }
  f.save();
  ledgerAtCap(f);
  const r = launch(keyFiles(f), { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'graphify', HIMMEL_API_JOB_ID: 'job-over-1' });
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stderr, /spend estimate has no room/);
  assert.equal(f.called(), true);
});

test('with enforce_budget on, a caller-set optional flag does not widen the cap: an explicit account over our own cap still refuses', () => {
  const f = fixture();
  f.config.enforce_budget = true;
  f.save();
  writeFileSync(f.paths.state, JSON.stringify({ version: 1, accounts: { A: { organization_id: 'org-a', cycle_id: 'cycle-a', discrepancy: false,
    jobs: { spent: { status: 'settled', maximum_usd: '0.950000', actual_usd: '0.950000', reserved_at: f.now, timeout_s: 3600 } } } } }));
  const r = f.run(f.good, { HIMMEL_API_SNAPSHOT_OPTIONAL: '1' });
  assert.equal(r.status, 2);
  assert.match(r.stderr, /reservation refused/);
  assert.equal(f.called(), false);
});

test('a lane-off refusal never takes the subscription fallback, whatever the kind', () => {
  for (const kind of ['other', 'eval', 'judge', 'critic']) {
    const f = fixture();
    const r = f.run(f.good, { ...FB_ON, HIMMEL_API_LANE: '', HIMMEL_API_KIND: kind, STUB_FB_OUT: FB_OK });
    assert.equal(r.status, 2, `${kind}: ${r.stderr}`);
    assert.match(r.stderr, /api lane is OFF/);
    assert.match(r.stderr, /fallback: not run: /, kind);
    assert.equal(fbCalls(f), 0, kind);
    assert.equal(f.called(), false, kind);
  }
});

test('a refusal alerts for the eval kind only: a critic kind or a lane off by design sends none', () => {
  const critic = fixture();
  const a = critic.run(critic.good, { HIMMEL_API_LANE: '', HIMMEL_API_KIND: 'critic' });
  assert.equal(a.status, 2, a.stderr);
  assert.match(a.stderr, /api lane is OFF/);
  assert.deepEqual(alerts(critic), [], 'a critic refusal raised an alert');
  const evalKind = fixture();
  const b = evalKind.run(evalKind.good, { HIMMEL_API_LANE: '', HIMMEL_API_KIND: 'eval' });
  assert.equal(b.status, 2, b.stderr);
  assert.equal(alerts(evalKind).length, 1, 'an eval refusal raised no alert');
  assert.match(alertText(evalKind), /kind eval/);
});

test('a critic call never takes the subscription fallback, for a refusal or a failed call', () => {
  const refused = fixture();
  const a = refused.run(refused.good, { ...FB_ON, HIMMEL_API_KIND: 'critic', HIMMEL_API_ACCOUNT: 'E', STUB_FB_OUT: FB_OK });
  assert.equal(a.status, 2, a.stderr);
  assert.match(a.stderr, /fallback: not run: a critic call never runs on the subscription/);
  assert.equal(fbCalls(refused), 0);
  const failed = fixture();
  const b = failed.run(failed.good, { ...FB_ON, HIMMEL_API_KIND: 'critic', STUB_OUT: CALL_FAIL, STUB_RC: '1', STUB_FB_OUT: FB_OK });
  assert.equal(b.status, 1, b.stderr);
  assert.match(b.stderr, /fallback: not run: a critic call never runs on the subscription/);
  assert.equal(fbCalls(failed), 0);
  const dry = fixture();
  const c = dry.run(dry.good, { ...FB_ON, HIMMEL_API_KIND: 'critic', STUB_OUT: DEAD, STUB_RC: '1', STUB_FB_OUT: FB_OK });
  assert.equal(c.status, 6, c.stderr);
  assert.equal(fbCalls(dry), 0);
  const grantedCritic = fixture();
  stationGrant(grantedCritic.dir);
  const e = grantedCritic.run(grantedCritic.good, { ...FB_ON, HIMMEL_API_KIND: 'critic', HIMMEL_API_ACCOUNT: 'E', STUB_FB_OUT: FB_OK });
  assert.equal(e.status, 2, e.stderr);
  assert.match(e.stderr, /fallback: not run: a critic call never runs on the subscription/);
  assert.equal(fbCalls(grantedCritic), 0);
  const other = fixture();
  stationGrant(other.dir);
  const d = other.run(other.good, { ...FB_ON, HIMMEL_API_KIND: 'judge', HIMMEL_API_ACCOUNT: 'E', STUB_FB_OUT: FB_OK });
  assert.equal(d.status, 0, d.stderr);
  assert.equal(fbCalls(other), 1);
});

test('a credit-refused auto call marks the account and the same call runs again on the next account', () => {
  const f = fixture();
  const r = launch(keyFiles(f), { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'graphify', HIMMEL_API_JOB_ID: 'job-dry-1',
    STUB_DEAD_TAILS: 'AAAA', STUB_DEAD_OUT: DEAD });
  assert.equal(r.status, 0, r.stderr);
  assert.deepEqual(keysUsed(f), ['AAAA', 'BBBB']);
  assert.match(r.stderr, /rotating this call to account B \(tried A\)/);
  assert.match(r.stdout, /"result":"hi"/);
  assert.equal(Number.isInteger(exhaustedAt(f, 'A')), true);
  assert.deepEqual(f.record().trim().split('\n').map((l) => [JSON.parse(l).account, JSON.parse(l).outcome]), [['A', 'exhausted'], ['B', 'settled']]);
  assert.equal(f.status('A').reserved_usd, '0.000000');
  assert.equal(f.status('B').reserved_usd, '0.000000');
  rmSync(`${f.paths.log}.keys`);
  const next = launch(keyFiles(f), { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'graphify', HIMMEL_API_JOB_ID: 'job-dry-2' });
  assert.equal(next.status, 0, next.stderr);
  assert.deepEqual(keysUsed(f), ['BBBB']);
});

test('a stdin prompt is replayed to the rotated call', () => {
  const f = fixture();
  const r = spawnSync('bash', [LAUNCH, ...STDIN_ONLY], { env: { ...keyFiles(f), HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'graphify',
    HIMMEL_API_JOB_ID: 'job-dry-in', STUB_STDIN: join(f.dir, 'stdin.seen'), STUB_DEAD_TAILS: 'AAAA', STUB_DEAD_OUT: DEAD },
  input: PROMPT, encoding: 'utf8', cwd: HIMMEL_REPO });
  assert.equal(r.status, 0, r.stderr);
  assert.deepEqual(keysUsed(f), ['AAAA', 'BBBB']);
  assert.equal(readFileSync(join(f.dir, 'stdin.seen'), 'utf8'), PROMPT);
});

test('rotation stops after one pass: every account credit-refused exits 6 with one alert and one fallback decision', () => {
  const f = fixture();
  const r = launch(keyFiles(f), { ...FB_ON, HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'graphify', HIMMEL_API_JOB_ID: 'job-dry-all',
    STUB_DEAD_TAILS: 'AAAA,BBBB', STUB_DEAD_OUT: DEAD });
  assert.equal(r.status, 0, r.stderr);
  assert.deepEqual(keysUsed(f), ['AAAA', 'BBBB']);
  assert.equal(fbCalls(f), 1);
  assert.equal(alerts(f).length, 1);
  assert.equal(Number.isInteger(exhaustedAt(f, 'A')), true);
  assert.equal(Number.isInteger(exhaustedAt(f, 'B')), true);
  const off = fixture();
  const o = launch(keyFiles(off), { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'graphify', HIMMEL_API_JOB_ID: 'job-dry-off',
    STUB_DEAD_TAILS: 'AAAA,BBBB', STUB_DEAD_OUT: DEAD });
  assert.equal(o.status, 6, o.stderr);
  assert.deepEqual(keysUsed(off), ['AAAA', 'BBBB']);
});

test('rotation skips an account already marked exhausted: with the only other account marked, the fallback follows', () => {
  const f = fixture();
  const env = keyFiles(f);
  spawnSync(process.execPath, [STATE, 'exhausted'], { env: { ...f.env, HIMMEL_API_ACCOUNT: 'B' }, encoding: 'utf8' });
  const r = launch(env, { ...FB_ON, HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'graphify', HIMMEL_API_JOB_ID: 'job-dry-skip',
    STUB_DEAD_TAILS: 'AAAA', STUB_DEAD_OUT: DEAD });
  assert.equal(r.status, 0, r.stderr);
  assert.deepEqual(keysUsed(f), ['AAAA']);
  assert.doesNotMatch(r.stderr, /rotating this call/);
  assert.equal(fbCalls(f), 1);
});

test('rotation never fires for a named account or a call granted Edit, Write or Bash', () => {
  const named = fixture();
  const n = launch(keyFiles(named), { HIMMEL_API_ACCOUNT: 'A', HIMMEL_API_JOB_ID: 'job-dry-named', STUB_DEAD_TAILS: 'AAAA', STUB_DEAD_OUT: DEAD });
  assert.equal(n.status, 6, n.stderr);
  assert.deepEqual(keysUsed(named), ['AAAA']);
  for (const tool of ['Edit', 'Write', 'Bash']) {
    const w = fixture();
    const r = launch(keyFiles(w), { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'graphify', HIMMEL_API_JOB_ID: `job-dry-${tool}`,
      HIMMEL_API_TOOLS: `Read,${tool}`, STUB_DEAD_TAILS: 'AAAA', STUB_DEAD_OUT: DEAD });
    assert.equal(r.status, 6, `${tool}: ${r.stderr}`);
    assert.deepEqual(keysUsed(w), ['AAAA'], tool);
    assert.doesNotMatch(r.stderr, /rotating this call/, tool);
  }
});

test('a tool-granted auto call refused for credit at its first request rotates through A and B and runs on C', () => {
  const f = fixture();
  const r = launch(fourAccounts(f), { ...EVAL_GRANT, HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_JOB_ID: 'job-12067-walk',
    STUB_DEAD_TAILS: 'AAAA,BBBB', STUB_DEAD_OUT: REFUSED_FIRST });
  assert.deepEqual(keysUsed(f), ['AAAA', 'BBBB', 'CCCC'], r.stderr);
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stderr, /rotating this call to account B \(tried A\)/);
  assert.match(r.stderr, /rotating this call to account C \(tried A,B\)/);
});

test('a tool-granted auto call refused by every account at its first request exits 6 after A, B, C and D, never on the subscription', () => {
  const f = fixture();
  const r = launch(fourAccounts(f), { ...EVAL_GRANT, ...FB_ON, HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_JOB_ID: 'job-12067-all',
    STUB_DEAD_TAILS: 'AAAA,BBBB,CCCC,DDDD', STUB_DEAD_OUT: REFUSED_FIRST, STUB_FB_OUT: FB_OK });
  assert.deepEqual(keysUsed(f), ['AAAA', 'BBBB', 'CCCC', 'DDDD'], r.stderr);
  assert.equal(r.status, 6, r.stderr);
  assert.equal(fbCalls(f), 0);
});

test('a tool-granted auto call refused for credit after it already ran several turns never rotates', () => {
  const f = fixture();
  const r = launch(fourAccounts(f), { ...EVAL_GRANT, HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_JOB_ID: 'job-12067-late',
    STUB_DEAD_TAILS: 'AAAA', STUB_DEAD_OUT: REFUSED_LATE });
  assert.deepEqual(keysUsed(f), ['AAAA'], r.stderr);
  assert.equal(r.status, 6, r.stderr);
  assert.doesNotMatch(r.stderr, /rotating this call/);
});

test('a caller cannot widen the route through the tried list: a malformed list is ignored, a full one refuses', () => {
  const f = fixture();
  const all = launch(keyFiles(f), { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'graphify', HIMMEL_API_JOB_ID: 'job-tried-all', HIMMEL_API_ROTATE_TRIED: 'A,B' });
  assert.equal(all.status, 2, all.stderr);
  assert.match(all.stderr, /every account was already tried/);
  assert.equal(f.called(), false);
  const bad = launch(keyFiles(f), { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'graphify', HIMMEL_API_JOB_ID: 'job-tried-bad', HIMMEL_API_ROTATE_TRIED: 'A;B' });
  assert.equal(bad.status, 0, bad.stderr);
});

test('a credit-too-low result exits 6, the non-retryable code, and the launch record names it exhausted', () => {
  const f = fixture();
  const dead = JSON.stringify({ type: 'result', is_error: true, result: 'API Error: 400 Your credit balance is too low to access the Anthropic API.' });
  const r = launch(keyFiles(f), { HIMMEL_API_ACCOUNT: 'B', HIMMEL_API_JOB_ID: 'job-dry-3', STUB_OUT: dead, STUB_RC: '1' });
  assert.equal(r.status, 6, r.stderr);
  assert.equal(JSON.parse(f.record().trim().split('\n').pop()).outcome, 'exhausted');
  assert.equal(Number.isInteger(JSON.parse(readFileSync(f.paths.state, 'utf8')).accounts.B.exhausted_at), true);
});

test('an invalid-key result flags the account, exits 6 and the next auto pick skips it', () => {
  const f = fixture();
  const env = keyFiles(f);
  const bad = JSON.stringify({ type: 'result', is_error: true, result: 'Invalid API key · Fix external API key' });
  const first = launch(env, { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'graphify', HIMMEL_API_JOB_ID: 'job-key-1', STUB_OUT: bad, STUB_RC: '1' });
  assert.equal(first.status, 6, first.stderr);
  assert.match(readFileSync(f.paths.env, 'utf8'), /^key_tail=AAAA$/m);
  assert.match(first.stderr, /API key rejected/);
  assert.equal(JSON.parse(f.record().trim().split('\n').pop()).outcome, 'key_invalid');
  assert.equal(Number.isInteger(JSON.parse(readFileSync(f.paths.state, 'utf8')).accounts.A.exhausted_at), true);
  const second = launch(env, { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'graphify', HIMMEL_API_JOB_ID: 'job-key-2' });
  assert.equal(second.status, 0, second.stderr);
  assert.match(readFileSync(f.paths.env, 'utf8'), /^key_tail=BBBB$/m);
});

test('a plain failure that is neither rejection keeps the call exit code', () => {
  const f = fixture();
  const r = launch(keyFiles(f), { HIMMEL_API_ACCOUNT: 'B', HIMMEL_API_JOB_ID: 'job-plain-1', STUB_OUT: JSON.stringify({ type: 'result', is_error: true, result: 'boom' }), STUB_RC: '1' });
  assert.equal(r.status, 1, r.stderr);
  assert.equal(JSON.parse(f.record().trim().split('\n').pop()).outcome, 'failed');
});

test('a failed call whose permission denials quote the phrase, but whose result does not, is not a rejection', () => {
  const f = fixture();
  const quoted = JSON.stringify({ type: 'result', is_error: true, result: 'boom', permission_denials: [{ tool_name: 'Bash', tool_input: { command: 'echo invalid api key; echo credit balance is too low' } }] });
  const r = launch(keyFiles(f), { HIMMEL_API_ACCOUNT: 'B', HIMMEL_API_JOB_ID: 'job-quote-1', STUB_OUT: quoted, STUB_RC: '1' });
  assert.equal(r.status, 1, r.stderr);
  assert.equal(JSON.parse(f.record().trim().split('\n').pop()).outcome, 'failed');
  assert.equal(existsSync(f.paths.state) && JSON.parse(readFileSync(f.paths.state, 'utf8')).accounts?.B?.exhausted_at !== undefined, false);
});

test('a successful call whose result text mentions an invalid API key is not a rejection', () => {
  const f = fixture();
  const ok = JSON.stringify({ type: 'result', is_error: false, result: 'The message was: Invalid API key', total_cost_usd: 0.01 });
  const r = launch(keyFiles(f), { HIMMEL_API_ACCOUNT: 'B', HIMMEL_API_JOB_ID: 'job-quote-2', STUB_OUT: ok, STUB_RC: '0' });
  assert.equal(r.status, 0, r.stderr);
  assert.notEqual(JSON.parse(f.record().trim().split('\n').pop()).outcome, 'key_invalid');
});

test('auto routing refuses a caller-supplied key, which cannot follow the pick', () => {
  const f = fixture();
  const r = f.run(f.good, { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'graphify' });
  assert.equal(r.status, 2);
  assert.match(r.stderr, /auto routing reads the per-account key files/);
  assert.equal(f.called(), false);
});

test('a Console refresh does not count already-billed ledger spend twice', () => {
  const f = fixture();
  assert.equal(f.run().status, 0);
  const keyFile = join(f.dir, 'key.env');
  writeFileSync(keyFile, `ANTHROPIC_API_KEY=${DUMMY}\n`, { mode: 0o600 });
  const env = { ...f.env };
  delete env.ANTHROPIC_API_KEY; delete env.HIMMEL_API_LANE; delete env.HIMMEL_API_KEY_ID; delete env.HIMMEL_API_JOB_ID;
  const r = spawnSync('bash', [MEASURE, 'A', 'key-a', keyFile, '1.987655'], { env, encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(f.status().spent_est_usd, '0.024690');
});

test('the key reaches claude through the environment only, never through any argv', () => {
  const f = fixture();
  const bin = join(f.dir, 'bin');
  const argv = join(f.dir, 'env-argv');
  mkdirSync(bin);
  writeFileSync(join(bin, 'env'), `#!/bin/bash\nprintf '%s\\n' "$*" >> "${argv}"\nexec /usr/bin/env "$@"\n`, { mode: 0o700 });
  const r = launch(keyFiles(f), { HIMMEL_API_ACCOUNT: 'B', PATH: `${bin}:${process.env.PATH}` });
  assert.equal(r.status, 0, r.stderr);
  assert.match(readFileSync(f.paths.env, 'utf8'), /^key_tail=BBBB$/m);
  const seen = readFileSync(argv, 'utf8');
  assert.match(seen, /claude-stub/);
  assert.ok(!seen.includes(KEY_B), 'key appeared in an env argv');
  assert.ok(!readFileSync(f.paths.env, 'utf8').split('\n').find((l) => l.startsWith('args=')).includes(KEY_B));
});

test('a refresh while the Console lags a fresh settlement still counts that settlement', () => {
  const f = fixture();
  f.snapshot.accounts.A.remaining_usd = '1.91'; f.save();
  assert.equal(f.run().status, 0);
  const r = spawnSync(process.execPath, [join(HERE, 'grant-snapshot.mjs'), 'A', '1.91'], { env: f.env, encoding: 'utf8' });
  assert.equal(r.status, 0, r.stdout + r.stderr);
  assert.equal(f.status().spent_est_usd, '0.102345');
});

test('a refresh holds the ledger lock and refuses while another writer has it', () => {
  const f = fixture();
  mkdirSync(`${f.paths.state}.lock`);
  const r = spawnSync(process.execPath, [join(HERE, 'grant-snapshot.mjs'), 'A', '2.00'], { env: f.env, encoding: 'utf8' });
  assert.equal(r.status, 1);
  assert.match(r.stdout, /ledger-locked-or-unwritable/);
  assert.equal(JSON.parse(readFileSync(f.paths.snapshot, 'utf8')).accounts.A.observed_at, f.snapshot.accounts.A.observed_at);
});

test('a refresh takes the ledger lock before it reads the snapshot', () => {
  const f = fixture();
  mkdirSync(`${f.paths.state}.lock`);
  writeFileSync(f.paths.snapshot, '{ not json');
  const r = spawnSync(process.execPath, [join(HERE, 'grant-snapshot.mjs'), 'A', '2.00'], { env: f.env, encoding: 'utf8' });
  assert.match(r.stdout, /ledger-locked-or-unwritable/);
});

test('the child never sees the Admin API org keys', () => {
  const f = fixture();
  const r = f.run(f.good, { ANTHROPIC_ORG_A_KEY: 'admin-a-fixture', ANTHROPIC_ORG_B_KEY: 'admin-b-fixture' });
  assert.equal(r.status, 0, r.stderr);
  assert.match(readFileSync(f.paths.env, 'utf8'), /^org_keys=0$/m);
});
