// claude-api.sh cases, 2 of 4: launch record, credit ledger, settlement, key files and
// launch arguments. Set-up is in testlib-claude-api.mjs.
import { test as nodeTest } from 'node:test';
import { shard } from './testlib-shard.mjs';
const test = shard(nodeTest);
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, readFileSync, rmSync, symlinkSync, utimesSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { stationGrant } from './station-fallback.test.mjs';
import {
  HERE, LAUNCH, STRIP, MEASURE, STATE, DUMMY, SESSION_ARGV0, HIMMEL_REPO, fixture, FB_ON, FB_OK, CALL_FAIL,
  alerts, alertText, fbCalls, fbArgs, STDIN_ONLY, PROMPT, KEY_B, keyFiles, launch, ledgerAtCap, DEAD, keysUsed,
  exhaustedAt, EVAL_GRANT, REFUSED_FIRST, REFUSED_LATE, fourAccounts, closeWithin, proofFixture, PV,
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
  rmSync(f.paths.log);
  const e = f.run(f.good, { HIMMEL_API_JOB_ID: 'job-enforce' });
  assert.match(e.stderr, /api bank gate said SKIPPED-BANK; the local limit decides before the call reaches the API/);
  assert.match(e.stderr, /reservation refused/);
  assert.equal(f.called(), false);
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
  const r = spawnSync('bash', [MEASURE, 'A', 'key-a', keyFile, '1.75', new Date().toISOString().replace(/\.\d+/, '')], { env, encoding: 'utf8', argv0: SESSION_ARGV0 });
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /^total_cost_usd=0\.012345$/m);
  assert.match(r.stdout, /^is_error=false$/m);
  for (const text of [r.stdout, r.stderr, f.record()]) assert.ok(!text.includes(DUMMY));
  const seen = readFileSync(f.paths.env, 'utf8');
  assert.match(seen, /^key_present=1$/m);
  assert.match(seen, /^session_markers=0$/m);
  const haiku = spawnSync('bash', [join(HERE, '..', 'lib', 'supported-models.sh'), 'resolve', '--model', 'haiku'], { encoding: 'utf8' }).stdout.trim();
  assert.match(haiku, /^claude-haiku-/);
  assert.ok(seen.includes(`--model ${haiku} `), seen);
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
  const first = launch(env, { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'bulk', HIMMEL_API_JOB_ID: 'job-auto-1' });
  assert.equal(first.status, 0, first.stderr);
  assert.match(readFileSync(f.paths.env, 'utf8'), /^key_tail=BBBB$/m);
  f.snapshot.accounts.B.remaining_usd = '0.05';
  f.snapshot.accounts.B.reconciled_spent_usd = '0.012345';
  f.save();
  const second = launch(env, { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'bulk', HIMMEL_API_JOB_ID: 'job-auto-2' });
  assert.equal(second.status, 0, second.stderr);
  assert.match(readFileSync(f.paths.env, 'utf8'), /^key_tail=AAAA$/m);
  assert.deepEqual(f.record().trim().split('\n').map((l) => JSON.parse(l).account), ['B', 'A']);
  f.snapshot.accounts.A.remaining_usd = '0.05';
  f.snapshot.accounts.A.reconciled_spent_usd = '0.012345';
  f.config.enforce_budget = true;
  f.save();
  rmSync(f.paths.log);
  const third = launch(env, { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'bulk', HIMMEL_API_JOB_ID: 'job-auto-3' });
  assert.equal(third.status, 2);
  assert.match(third.stderr, /no account has room/);
  assert.equal(f.called(), false);
});

test('auto routing launches on a snapshot older than 24 h and warns', () => {
  const f = fixture();
  for (const a of ['A', 'B']) { f.snapshot.accounts[a].starts_at = f.now - 400000; f.snapshot.accounts[a].observed_at = f.now - 90000; }
  f.save();
  const r = launch(keyFiles(f), { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'bulk', HIMMEL_API_JOB_ID: 'job-stale-1' });
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stderr, /WARN.*credit reading/);
  assert.equal(f.called(), true);
});

test('the launcher warning names the stop that applies, the same one as the credit line of the preflight', () => {
  const local = /is the hard stop: a call past it is refused before it reaches the API/g;
  const api = /the credit answer from the API is the hard stop/g;
  for (const source of ['operator-console-snapshot', 'automatic-snapshot']) {
    for (const enforce of [true, false]) {
      const f = fixture();
      f.config.enforce_budget = enforce;
      for (const a of ['A', 'B']) Object.assign(f.snapshot.accounts[a], { source, starts_at: f.now - 400000, observed_at: f.now - 90000 });
      f.save();
      const r = launch(keyFiles(f), { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'bulk', HIMMEL_API_JOB_ID: 'job-stop-1' });
      const name = `${source}, enforce_budget ${enforce}: ${r.stderr}`;
      assert.equal(r.status, 0, name);
      assert.match(r.stderr, /WARN: no fresh credit reading/, name);
      assert.deepEqual([r.stderr.match(local)?.length ?? 0, r.stderr.match(api)?.length ?? 0], enforce ? [2, 0] : [0, 2], name);
      assert.doesNotMatch(r.stderr, /credit answer decides/, name);
    }
  }
});

test('auto routing launches with no snapshot file at all, inside the caps', () => {
  const f = fixture();
  rmSync(f.paths.snapshot);
  const r = launch(keyFiles(f), { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'bulk', HIMMEL_API_JOB_ID: 'job-nosnap-1' });
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stderr, /WARN.*credit reading/);
  assert.equal(f.called(), true);
});

test('auto routing goes on past the bank gate when the old reading and the ledger leave no room', () => {
  const f = fixture();
  for (const a of ['A', 'B']) { f.snapshot.accounts[a].starts_at = f.now - 400000; f.snapshot.accounts[a].observed_at = f.now - 90000; }
  f.save();
  ledgerAtCap(f);
  const r = launch(keyFiles(f), { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'bulk', HIMMEL_API_JOB_ID: 'job-over-1' });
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
  const r = launch(keyFiles(f), { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'bulk', HIMMEL_API_JOB_ID: 'job-dry-1',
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
  const next = launch(keyFiles(f), { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'bulk', HIMMEL_API_JOB_ID: 'job-dry-2' });
  assert.equal(next.status, 0, next.stderr);
  assert.deepEqual(keysUsed(f), ['BBBB']);
});

test('a stdin prompt is replayed to the rotated call', () => {
  const f = fixture();
  const r = spawnSync('bash', [LAUNCH, ...STDIN_ONLY], { env: { ...keyFiles(f), HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'bulk',
    HIMMEL_API_JOB_ID: 'job-dry-in', STUB_STDIN: join(f.dir, 'stdin.seen'), STUB_DEAD_TAILS: 'AAAA', STUB_DEAD_OUT: DEAD },
  input: PROMPT, encoding: 'utf8', cwd: HIMMEL_REPO });
  assert.equal(r.status, 0, r.stderr);
  assert.deepEqual(keysUsed(f), ['AAAA', 'BBBB']);
  assert.equal(readFileSync(join(f.dir, 'stdin.seen'), 'utf8'), PROMPT);
});

test('rotation stops after one pass: every account credit-refused exits 6 with one alert and one fallback decision', () => {
  const f = fixture();
  const r = launch(keyFiles(f), { ...FB_ON, HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'bulk', HIMMEL_API_JOB_ID: 'job-dry-all',
    STUB_DEAD_TAILS: 'AAAA,BBBB', STUB_DEAD_OUT: DEAD });
  assert.equal(r.status, 0, r.stderr);
  assert.deepEqual(keysUsed(f), ['AAAA', 'BBBB']);
  assert.equal(fbCalls(f), 1);
  assert.equal(alerts(f).length, 1);
  assert.equal(Number.isInteger(exhaustedAt(f, 'A')), true);
  assert.equal(Number.isInteger(exhaustedAt(f, 'B')), true);
  const off = fixture();
  const o = launch(keyFiles(off), { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'bulk', HIMMEL_API_JOB_ID: 'job-dry-off',
    STUB_DEAD_TAILS: 'AAAA,BBBB', STUB_DEAD_OUT: DEAD });
  assert.equal(o.status, 6, o.stderr);
  assert.deepEqual(keysUsed(off), ['AAAA', 'BBBB']);
});

let dryRun = 0;
const dry = (env, account, kind, extra = {}) => launch(env, { HIMMEL_API_ACCOUNT: account, HIMMEL_API_KIND: kind,
  HIMMEL_API_JOB_ID: `job-credit-${dryRun += 1}`, STUB_DEAD_TAILS: 'AAAA,BBBB,CCCC,DDDD', STUB_DEAD_OUT: DEAD, ...extra });
const said = (f) => alertText(f).split('\n').filter((l) => l.startsWith('msg=')).map((l) => l.slice(4));

test('used-up credit: one of two accounts sends nothing, the last one sends one message for every kind of call', () => {
  const f = fixture();
  const env = keyFiles(f);
  const first = dry(env, 'A', 'bulk');
  assert.equal(first.status, 6, first.stderr);
  assert.match(first.stderr, /account A credit exhausted/);
  assert.match(first.stderr, /accounts with credit left: B/);
  assert.deepEqual(said(f), []);
  assert.equal(dry(env, 'B', 'bulk').status, 6);
  assert.deepEqual(said(f), ['All API accounts are used up (A, B). Work that runs on the API stops: reviews, judges, evals and bulk jobs. The next credit comes on 1 January 2099 (A).']);
  for (const kind of ['bulk', 'critic', 'other']) assert.equal(dry(env, 'A', kind).status, 6, kind);
  assert.equal(said(f).length, 1, 'the message came again');
});

test('used-up credit: after a call that succeeded the next end of credit sends one message again', () => {
  const f = fixture();
  const env = keyFiles(f);
  for (const account of ['A', 'B']) dry(env, account, 'bulk');
  assert.equal(said(f).length, 1);
  assert.equal(dry(env, 'B', 'bulk', { STUB_DEAD_TAILS: 'AAAA' }).status, 0);
  dry(env, 'A', 'bulk');
  assert.equal(said(f).length, 1, 'B has credit again');
  dry(env, 'B', 'bulk');
  assert.equal(said(f).length, 2);
});

test('used-up credit: the names and number come from the config, and a message that failed is sent later', () => {
  const f = fixture();
  const env = fourAccounts(f);
  delete f.config.accounts.B;
  for (const c of Object.values(f.config.accounts)) delete c.reset_at;
  f.save();
  for (const account of ['D', 'A']) dry(env, account, 'bulk');
  assert.deepEqual(said(f), []);
  dry(env, 'C', 'bulk', { ALERT_RC: '1' });
  dry(env, 'C', 'bulk');
  assert.equal(said(f).length, 2);
  assert.match(said(f)[1], /^All API accounts are used up \(A, C, D\)\..*Your settings do not say when the next credit comes\.$/);
  const g = fixture();
  const one = keyFiles(g);
  delete g.config.accounts.B;
  g.save();
  dry(one, 'A', 'bulk', { STUB_DEAD_OUT: JSON.stringify({ type: 'result', is_error: true, result: 'Invalid API key' }) });
  dry(one, 'A', 'bulk');
  assert.match(said(g)[1], /^Your only API account \(A\) is used up\./, 'a replaced key whose credit is used up');
});

test('used-up credit: a message that was cut off while it was sent comes with the next call, and an unreadable record does not hold it back', () => {
  const f = fixture();
  const env = keyFiles(f);
  f.config.enforce_budget = true;
  f.snapshot.accounts.B.discrepancy = true;
  f.save();
  const sending = join(f.env.HIMMEL_API_ALERT_DIR, 'credit-out.sending');
  mkdirSync(f.env.HIMMEL_API_ALERT_DIR, { recursive: true });
  writeFileSync(sending, '');
  assert.equal(dry(env, 'A', 'bulk').status, 6);
  assert.deepEqual(said(f), [], 'two calls sent at the same time');
  const old = (Date.now() - 600_000) / 1000;
  utimesSync(sending, old, old);
  dry(env, 'A', 'bulk');
  assert.equal(said(f).length, 1);
  assert.match(said(f)[0], /^All API accounts are used up \(A\)\. The credit record of B cannot be read/);
  assert.equal(existsSync(sending), false);
});

test('used-up credit: an account whose record is only locked for a moment still counts as having credit', () => {
  const f = fixture();
  const env = { ...keyFiles(f), HIMMEL_API_ACCOUNT: 'A', HIMMEL_API_LOCK_WAIT_MS: '100' };
  mkdirSync(`${f.paths.state}.lock`);
  assert.equal(spawnSync(process.execPath, [STATE, 'credit-left'], { env, encoding: 'utf8' }).stdout, 'left: B\n');
});

test('a refused key sends its own message for each account, and the last used-up account still sends one', () => {
  const f = fixture();
  const env = fourAccounts(f);
  delete f.config.accounts.D;
  f.save();
  const wrong = { STUB_DEAD_OUT: JSON.stringify({ type: 'result', is_error: true, result: 'Invalid API key' }) };
  for (const [account, kind] of [['A', 'bulk'], ['B', 'bulk'], ['A', 'critic']]) assert.equal(dry(env, account, kind, wrong).status, 6);
  assert.equal(said(f).length, 2);
  assert.match(said(f)[0], /account A, rejected .*API key rejected/);
  assert.match(said(f)[1], /account B, rejected .*API key rejected/);
  dry(env, 'C', 'bulk');
  assert.match(said(f)[2], /^All API accounts are used up \(C\)\. The key of A, B is refused\./);
});

test('rotation skips an account already marked exhausted: with the only other account marked, the fallback follows', () => {
  const f = fixture();
  const env = keyFiles(f);
  spawnSync(process.execPath, [STATE, 'exhausted'], { env: { ...f.env, HIMMEL_API_ACCOUNT: 'B' }, encoding: 'utf8' });
  const r = launch(env, { ...FB_ON, HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'bulk', HIMMEL_API_JOB_ID: 'job-dry-skip',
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
    const r = launch(keyFiles(w), { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'bulk', HIMMEL_API_JOB_ID: `job-dry-${tool}`,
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
  const all = launch(keyFiles(f), { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'bulk', HIMMEL_API_JOB_ID: 'job-tried-all', HIMMEL_API_ROTATE_TRIED: 'A,B' });
  assert.equal(all.status, 2, all.stderr);
  assert.match(all.stderr, /every account was already tried/);
  assert.equal(f.called(), false);
  const bad = launch(keyFiles(f), { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'bulk', HIMMEL_API_JOB_ID: 'job-tried-bad', HIMMEL_API_ROTATE_TRIED: 'A;B' });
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
  const first = launch(env, { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'bulk', HIMMEL_API_JOB_ID: 'job-key-1', STUB_OUT: bad, STUB_RC: '1' });
  assert.equal(first.status, 6, first.stderr);
  assert.match(readFileSync(f.paths.env, 'utf8'), /^key_tail=AAAA$/m);
  assert.match(first.stderr, /API key rejected/);
  assert.equal(JSON.parse(f.record().trim().split('\n').pop()).outcome, 'key_invalid');
  assert.equal(Number.isInteger(JSON.parse(readFileSync(f.paths.state, 'utf8')).accounts.A.exhausted_at), true);
  const second = launch(env, { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'bulk', HIMMEL_API_JOB_ID: 'job-key-2' });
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
  const r = f.run(f.good, { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KIND: 'bulk' });
  assert.equal(r.status, 2);
  assert.match(r.stderr, /auto routing reads the per-account key files/);
  assert.equal(f.called(), false);
});

function aMinuteAgo(f) {
  const ledger = JSON.parse(readFileSync(f.paths.state, 'utf8'));
  for (const j of Object.values(ledger.accounts.A.jobs)) { j.reserved_at -= 60; j.settled_at -= 60; }
  writeFileSync(f.paths.state, JSON.stringify(ledger));
}

test('a Console refresh does not count already-billed ledger spend twice', () => {
  const f = fixture();
  assert.equal(f.run().status, 0);
  aMinuteAgo(f);
  const keyFile = join(f.dir, 'key.env');
  writeFileSync(keyFile, `ANTHROPIC_API_KEY=${DUMMY}\n`, { mode: 0o600 });
  const env = { ...f.env };
  delete env.ANTHROPIC_API_KEY; delete env.HIMMEL_API_LANE; delete env.HIMMEL_API_KEY_ID; delete env.HIMMEL_API_JOB_ID;
  const r = spawnSync('bash', [MEASURE, 'A', 'key-a', keyFile, '1.987655', new Date().toISOString().replace(/\.\d+/, '')], { env, encoding: 'utf8' });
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

test('a reading entered by hand does not add back a settlement that finished before it', () => {
  const f = fixture();
  f.snapshot.accounts.A.remaining_usd = '1.91'; f.save();
  assert.equal(f.run().status, 0);
  aMinuteAgo(f);
  const r = spawnSync(process.execPath, [join(HERE, 'grant-snapshot.mjs'), 'A', '1.91', '--read-at', new Date().toISOString().replace(/\.\d+/, '')], { env: f.env, encoding: 'utf8' });
  assert.equal(r.status, 0, r.stdout + r.stderr);
  assert.equal(f.status().spent_est_usd, '0.090000');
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

const TOK_037 = '18500';
const BIG = ['-p', 'say hi', '--model', 'claude-haiku-5-5', '--permission-mode', 'plan', '--max-budget-usd', '1.00'];
const lastRow = (f) => JSON.parse(f.record().trim().split('\n').at(-1));
const ledgerOf = (f, id = 'job-1') => {
  const l = JSON.parse(readFileSync(f.paths.state, 'utf8')).accounts.A;
  return { job: l.jobs[id], discrepancy: l.discrepancy };
};
const SESSION_ID_RE = /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;
const waitFor = async (pred, ms = 8000) => {
  const until = Date.now() + ms;
  while (!pred() && Date.now() < until) await new Promise((r) => setTimeout(r, 20));
  assert.ok(pred(), 'condition not reached');
};
const budgetStop = (usd) => JSON.stringify({ type: 'result', subtype: 'error_max_budget_usd', is_error: true, total_cost_usd: usd, result: 'budget' });
const lockedLedger = (f) => {
  const bin = join(f.dir, 'bin'); mkdirSync(bin);
  writeFileSync(join(bin, 'node'), `#!/bin/bash\ncase "$*" in *"api-credit-state.mjs settle"*) echo '{"verdict":"BANK-UNKNOWN","reason":"ledger-locked-or-unwritable"}'; exit 0 ;; esac\nexec ${process.execPath} "$@"\n`, { mode: 0o700 });
  return bin;
};
const releaseJob = (f) => {
  const ledger = JSON.parse(readFileSync(f.paths.state, 'utf8'));
  Object.assign(ledger.accounts.A.jobs['job-1'], { status: 'settled', actual_usd: '0.000000', released: true });
  writeFileSync(f.paths.state, JSON.stringify(ledger));
};
async function runUntilCalled(f, extra, act) {
  const hold = join(f.dir, 'hold'); writeFileSync(hold, '');
  const ready = join(f.dir, 'ready');
  const child = spawn('bash', [LAUNCH, ...BIG], { env: { ...f.env, ...extra, STUB_HOLD: hold, STUB_READY: ready }, stdio: 'ignore', cwd: HIMMEL_REPO });
  const closed = new Promise((r) => child.on('close', (code) => r(code)));
  try {
    await waitFor(() => existsSync(ready));
    if (typeof act === 'function') { act(); rmSync(hold, { force: true }); } else child.kill(act);
    return await closeWithin(child, closed);
  } finally { rmSync(hold, { force: true }); child.kill('SIGTERM'); await closed; }
}

test('C1: a call passes --session-id <uuid> and the record carries it', () => {
  const f = fixture();
  const r = f.run(BIG, { STUB_TOKENS: TOK_037 });
  assert.equal(r.status, 0, r.stderr);
  const argv = /^args=(.*)$/m.exec(readFileSync(f.paths.env, 'utf8'))[1];
  const sid = /--session-id (\S+)/.exec(argv)?.[1];
  assert.match(sid, SESSION_ID_RE);
  assert.equal(lastRow(f).session_id, sid);
});

test('C1b: a NODE_OPTIONS preload of the caller cannot choose the session id', () => {
  const f = fixture();
  const chosen = '11111111-1111-4111-8111-111111111111';
  const preload = join(f.dir, 'uuid-preload.cjs');
  writeFileSync(preload, `require('node:crypto').randomUUID = () => '${chosen}';\n`);
  const NODE_OPTIONS = `--require "${preload}"`;
  const potent = spawnSync(process.execPath, ['-p', 'require("node:crypto").randomUUID()'], { env: { ...f.env, NODE_OPTIONS }, encoding: 'utf8' });
  assert.equal(potent.stdout.trim(), chosen, potent.stderr);
  const r = f.run(BIG, { STUB_TOKENS: TOK_037, NODE_OPTIONS });
  assert.equal(r.status, 0, r.stderr);
  const sid = lastRow(f).session_id;
  assert.match(sid, SESSION_ID_RE);
  assert.notEqual(sid, chosen);
});

test('C2: a failed call with no reported cost settles at its transcript price', () => {
  const f = fixture();
  const r = f.run(BIG, { STUB_TOKENS: TOK_037, STUB_OUT: '', STUB_RC: '1' });
  assert.equal(r.status, 1, r.stderr);
  const row = lastRow(f);
  assert.deepEqual([row.stop_reason, row.cost_source, row.transcript_usd, row.cost_usd, row.outcome], ['error', 'transcript', '0.370000', '0.370000', 'failed']);
  const { job, discrepancy } = ledgerOf(f);
  assert.equal(job.actual_usd, '0.370000');
  assert.equal(discrepancy, false);
});

test('C3: a TERM mid-call writes a record with stop_reason signal from the transcript, and exits 143', async () => {
  const f = fixture();
  const code = await runUntilCalled(f, { STUB_TOKENS: TOK_037 }, 'SIGTERM');
  assert.equal(code, 143);
  const row = lastRow(f);
  assert.deepEqual([row.stop_reason, row.cost_source, row.transcript_usd, row.rc], ['signal', 'transcript', '0.370000', 143]);
  assert.equal(ledgerOf(f).job.actual_usd, '0.370000');
});

test('C4: the call watchdog books stop_reason timeout with the transcript cost', () => {
  const f = fixture();
  const hold = join(f.dir, 'hold'); writeFileSync(hold, '');
  try {
    const r = f.run(BIG, { STUB_TOKENS: TOK_037, STUB_HOLD: hold, HIMMEL_API_CALL_TIMEOUT_S: '1' });
    assert.notEqual(r.status, 0);
    const row = lastRow(f);
    assert.deepEqual([row.stop_reason, row.cost_source, row.transcript_usd], ['timeout', 'transcript', '0.370000']);
    assert.equal(ledgerOf(f).job.actual_usd, '0.370000');
  } finally { rmSync(hold, { force: true }); }
});

test('C5: a successful call books the reported cost and runs no pricer', () => {
  const f = fixture();
  const r = f.run(BIG, { STUB_TOKENS: TOK_037 });
  assert.equal(r.status, 0, r.stderr);
  const row = lastRow(f);
  assert.deepEqual([row.stop_reason, row.cost_source, row.reported_usd, row.transcript_usd, row.cost_usd], ['ok', 'reported', '0.012345', null, '0.012345']);
  assert.equal(ledgerOf(f).job.actual_usd, '0.012345');
});

test('C6: credit exhausted and an invalid key are named stop reasons', () => {
  for (const [text, reason] of [['Credit balance is too low', 'exhausted'], ['Invalid API key', 'key_invalid']]) {
    const f = fixture();
    const out = JSON.stringify({ type: 'result', is_error: true, result: text });
    const r = f.run(BIG, { STUB_OUT: out, STUB_RC: '1' });
    assert.equal(r.status, 6, r.stderr);
    assert.equal(lastRow(f).stop_reason, reason);
  }
});

test('C7: no transcript is cost_source none at 0; a failing pricer is pricer-error, never none', () => {
  const f = fixture();
  assert.equal(f.run(BIG, { STUB_OUT: '', STUB_RC: '1' }).status, 1);
  const none = lastRow(f);
  assert.deepEqual([none.cost_source, none.cost_usd, none.transcript_usd], ['none', '0.000000', null]);
  const g = fixture();
  const bin = join(g.dir, 'bin'); mkdirSync(bin);
  writeFileSync(join(bin, 'node'), `#!/bin/bash\ncase "$*" in *model-price.mjs*) exit 1 ;; esac\nexec ${process.execPath} "$@"\n`, { mode: 0o700 });
  assert.equal(g.run(BIG, { STUB_TOKENS: TOK_037, STUB_OUT: '', STUB_RC: '1', PATH: `${bin}:${g.env.PATH}` }).status, 1);
  const bad = lastRow(g);
  assert.deepEqual([bad.cost_source, bad.cost_usd], ['pricer-error', '0.000000']);
});

test('C8: a budget stop books stop_reason budget at the reported cost', () => {
  const f = fixture();
  const out = JSON.stringify({ type: 'result', subtype: 'error_max_budget_usd', is_error: true, total_cost_usd: 0.42, result: 'budget' });
  assert.equal(f.run(BIG, { STUB_TOKENS: TOK_037, STUB_OUT: out, STUB_RC: '1' }).status, 1);
  const row = lastRow(f);
  assert.deepEqual([row.stop_reason, row.cost_source, row.reported_usd, row.cost_usd], ['budget', 'reported', '0.420000', '0.420000']);
  assert.equal(ledgerOf(f).job.actual_usd, '0.420000');
});

test('C9: exit 0 with no cost keeps the reservation unknown, as before, and the row shows the transcript price', () => {
  const f = fixture();
  const r = f.run(BIG, { STUB_TOKENS: TOK_037, STUB_OUT: '{}' });
  assert.equal(r.status, 0, r.stderr);
  const row = lastRow(f);
  assert.deepEqual([row.stop_reason, row.cost_source, row.outcome, row.cost_usd, row.ledger_settle], ['no-cost', 'transcript', 'unknown', '0.370000', 'base']);
  const { job } = ledgerOf(f);
  assert.deepEqual([job.status, job.maximum_usd], ['unknown', '1.000000']);
});

test('C10: a failed call priced above its maximum settles at the maximum with no discrepancy', () => {
  const f = fixture();
  const r = f.run(f.good, { STUB_TOKENS: TOK_037, STUB_OUT: '', STUB_RC: '1' });
  assert.equal(r.status, 1, r.stderr);
  const row = lastRow(f);
  assert.deepEqual([row.cost_usd, row.transcript_usd, row.over_reservation_usd], ['0.100000', '0.370000', '0.270000']);
  const { job, discrepancy } = ledgerOf(f);
  assert.equal(job.actual_usd, '0.100000');
  assert.equal(discrepancy, false);
});

test('C11: a failed call whose result is a verified cost over its maximum flags the ledger, as before', () => {
  const f = fixture();
  const out = JSON.stringify({ type: 'result', subtype: 'success', is_error: false, total_cost_usd: 0.42, result: 'x' });
  assert.equal(f.run(f.good, { STUB_OUT: out, STUB_RC: '1' }).status, 1);
  const { job, discrepancy } = ledgerOf(f);
  assert.deepEqual([job.actual_usd, discrepancy, lastRow(f).cost_usd], ['0.420000', true, '0.420000']);
});

test('C13: a settle that the ledger refuses is marked on the row and named in a warning', () => {
  const f = fixture();
  const r = f.run(BIG, { STUB_TOKENS: TOK_037, STUB_OUT: '', STUB_RC: '1', PATH: `${lockedLedger(f)}:${f.env.PATH}` });
  assert.equal(r.status, 1, r.stderr);
  assert.match(r.stderr, /the ledger refused the settle .*ledger-locked-or-unwritable/);
  const row = lastRow(f);
  assert.deepEqual([row.cost_usd, row.ledger_settle, ledgerOf(f).job.status], ['0.370000', 'refused', 'reserved']);
});

test('C14: a price with gaps is partial, and one with nothing to price is unpriced', () => {
  const f = fixture();
  assert.equal(f.run(BIG, { STUB_TOKENS: TOK_037, STUB_TAIL: '{"type":"assistant","mess', STUB_OUT: '', STUB_RC: '1' }).status, 1);
  const torn = lastRow(f);
  assert.deepEqual([torn.cost_source, torn.unreadable_lines, torn.cost_usd], ['partial', 1, '0.370000']);
  const g = fixture();
  assert.equal(g.run(BIG, { STUB_TOKENS: TOK_037, STUB_MODEL: 'gpt-9-imaginary', STUB_OUT: '', STUB_RC: '1' }).status, 1);
  const none = lastRow(g);
  assert.deepEqual([none.cost_source, none.unpriced_calls, none.cost_usd], ['unpriced', 1, '0.000000']);
});

test('C15: a reported cost above the maximum books the maximum and shows the rest', () => {
  const f = fixture();
  const out = JSON.stringify({ type: 'result', subtype: 'error_max_budget_usd', is_error: true, total_cost_usd: 0.42, result: 'budget' });
  assert.equal(f.run(f.good, { STUB_TOKENS: TOK_037, STUB_OUT: out, STUB_RC: '1' }).status, 1);
  const row = lastRow(f);
  assert.deepEqual([row.cost_usd, row.reported_usd, row.over_reservation_usd], ['0.100000', '0.420000', '0.320000']);
});

test('C16: a good call that settles after the sweep released its job is marked when the ledger caps it', async () => {
  const f = fixture();
  const out = JSON.stringify({ type: 'result', subtype: 'success', is_error: false, total_cost_usd: 1.5, result: 'x' });
  const code = await runUntilCalled(f, { STUB_OUT: out }, () => releaseJob(f));
  assert.equal(code, 0);
  const row = lastRow(f);
  assert.deepEqual([row.cost_usd, row.over_reservation_usd, row.ledger_settle], ['1.500000', '0.500000', 'capped']);
  assert.equal(ledgerOf(f).job.actual_usd, '1.000000');
});

test('C17: a stopped call whose result already names a cost books that cost', async () => {
  const f = fixture();
  assert.equal(await runUntilCalled(f, { STUB_TOKENS: TOK_037, STUB_EARLY: '1' }, 'SIGTERM'), 143);
  const row = lastRow(f);
  assert.deepEqual([row.stop_reason, row.cost_source, row.cost_usd], ['signal', 'reported', '0.012345']);
  assert.equal(ledgerOf(f).job.actual_usd, '0.012345');
});

test('C18: a stop signal to the group while a finished failed call is settled loses no cost and tears no row', async () => {
  for (const [tool, real, when, out, source, cost, over] of [
    ['awk', 'awk', `*'printf "%.6f"'* | *'exit !(a + 0 > 0)'*`, '', 'transcript', '0.370000', null],
    ['awk', 'awk', `*'printf "%.6f"'* | *'exit !(a + 0 > 0)'*`, budgetStop(1.42), 'reported', '1.000000', '0.420000'],
    ['node', process.execPath, '*total_cost_usd.toFixed*', budgetStop(0.42), 'reported', '0.420000', null],
    ['date', 'date', `*'-u +%Y-%m-%dT%H:%M:%SZ'`, '', 'transcript', '0.370000', null],
  ]) {
    const f = fixture();
    const bin = join(f.dir, 'bin'); mkdirSync(bin);
    const sent = join(f.dir, 'group-term-sent');
    const path = spawnSync('bash', ['-c', `command -v ${real}`], { env: f.env, encoding: 'utf8' }).stdout.trim();
    writeFileSync(join(bin, tool), `#!/bin/bash\n[ ! -e "$STUB_LOG" ] || case "$*" in ${when}) : > '${sent}'; kill -TERM 0 ;; esac\nexec '${path}' "$@"\n`, { mode: 0o700 });
    const child = spawn('bash', [LAUNCH, ...BIG], { env: { ...f.env, STUB_TOKENS: TOK_037, STUB_OUT: out, STUB_RC: '1', PATH: `${bin}:${f.env.PATH}` },
      stdio: 'ignore', cwd: HIMMEL_REPO, detached: true });
    assert.equal(await closeWithin(child, new Promise((r) => child.on('close', r))), 1, tool);
    const row = lastRow(f);
    assert.deepEqual([row.cost_source, row.cost_usd, ledgerOf(f).job.actual_usd, row.over_reservation_usd], [source, cost, cost, over], tool);
    assert.match(row.ts, /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/, tool);
    assert.equal(existsSync(sent), tool !== 'awk', `${tool}: no awk may run here, and the other tools must send the signal`);
  }
});

const nodeEndedBySignal = (f, when, { always = false, answerFirst = false } = {}) => {
  const bin = join(f.dir, 'bin'); mkdirSync(bin);
  const once = join(f.dir, 'node-ended');
  const answer = answerFirst ? `'${process.execPath}' "$@"; ` : '';
  writeFileSync(join(bin, 'node'), `#!/bin/bash\ncase "$*" in ${when}) if ${always} || [ ! -e '${once}' ]; then : > '${once}'; ${answer}exec '${process.execPath}' -e 'process.kill(process.pid, "SIGTERM"); setTimeout(() => {}, 5000)'; fi ;; esac\nexec '${process.execPath}' "$@"\n`, { mode: 0o700 });
  return { path: `${bin}:${f.env.PATH}`, ended: () => existsSync(once) };
};
const settledRow = (f) => { const row = lastRow(f); return [row.cost_source, row.cost_usd, ledgerOf(f).job.actual_usd, row.ledger_settle]; };
const SETTLE = '*"api-credit-state.mjs settle"*';

test('C22: a helper that a signal ends is asked again, and the cost is booked once', () => {
  const verified = JSON.stringify({ type: 'result', subtype: 'success', is_error: false, total_cost_usd: 1.42, result: 'x' });
  for (const [when, out, rc, source, cost, answerFirst = false] of [
    ['*outcome.mjs*', verified, '1', 'reported', '1.420000'],
    ['*total_cost_usd.toFixed*', budgetStop(0.42), '1', 'reported', '0.420000'],
    ['*model-price.mjs*', '', '1', 'transcript', '0.370000'],
    ['*Number.isSafeInteger*', '', '1', 'transcript', '0.370000'],
    [SETTLE, '', '1', 'transcript', '0.370000'],
    [SETTLE, undefined, '0', 'reported', '0.012345'],
    [SETTLE, '', '1', 'transcript', '0.370000', true],
    [SETTLE, undefined, '0', 'reported', '0.012345', true],
  ]) {
    const f = fixture();
    const node = nodeEndedBySignal(f, when, { answerFirst });
    const r = f.run(BIG, { STUB_TOKENS: TOK_037, STUB_RC: rc, PATH: node.path, ...(out === undefined ? {} : { STUB_OUT: out }) });
    assert.equal(r.status, Number(rc), r.stderr);
    const name = `${when}${answerFirst ? ' after its answer' : ''}, rc ${rc}`;
    assert.deepEqual([lastRow(f).outcome, ...settledRow(f)], [rc === '0' ? 'settled' : 'failed', source, cost, cost, null], name);
    assert.ok(node.ended(), name);
  }
});

test('a failed call reporting zero books the price from its transcript', () => {
  const f = fixture();
  const r = f.run(BIG, { STUB_TOKENS: TOK_037, STUB_OUT: budgetStop(0), STUB_RC: '1' });
  assert.equal(r.status, 1, r.stderr);
  assert.deepEqual(settledRow(f), ['transcript', '0.370000', '0.370000', null]);
  assert.equal(lastRow(f).reported_usd, null);
  assert.equal(lastRow(f).transcript_usd, '0.370000');
});

test('a second reader can recover a verified result after all outcome attempts were stopped', () => {
  const f = fixture();
  const node = nodeEndedBySignal(f, '*outcome.mjs*', { always: true });
  const r = f.run(BIG, { STUB_TOKENS: TOK_037, PATH: node.path });
  assert.equal(r.status, 0, r.stderr);
  assert.ok(node.ended());
  assert.deepEqual(settledRow(f), ['reported', '0.012345', '0.012345', null]);
});

test('C23: a helper that a signal ends every time leaves a mark on the row', () => {
  for (const [when, out, rc, want] of [
    ['*total_cost_usd.toFixed*', budgetStop(0.42), '1', ['unread', '0.370000', '0.370000', null]],
    ['*outcome.mjs*|*total_cost_usd.toFixed*', undefined, '0', ['unread', '0.370000', undefined, 'base']],
    ['*model-price.mjs*', '', '1', ['pricer-error', '0.000000', '0.000000', null]],
    [SETTLE, '', '1', ['transcript', '0.370000', undefined, 'refused']],
  ]) {
    const f = fixture();
    const node = nodeEndedBySignal(f, when, { always: true });
    const r = f.run(BIG, { STUB_TOKENS: TOK_037, STUB_RC: rc, PATH: node.path, ...(out === undefined ? {} : { STUB_OUT: out }) });
    assert.equal(r.status, Number(rc), r.stderr);
    assert.deepEqual(settledRow(f), want, when);
  }
});

test('C19: a failed call with a verified cost above its maximum is marked when the late settle caps it', async () => {
  const f = fixture();
  const out = JSON.stringify({ type: 'result', subtype: 'success', is_error: false, total_cost_usd: 1.5, result: 'x' });
  assert.equal(await runUntilCalled(f, { STUB_OUT: out, STUB_RC: '1' }, () => releaseJob(f)), 1);
  const row = lastRow(f);
  assert.deepEqual([row.cost_usd, row.over_reservation_usd, row.ledger_settle], ['1.500000', '0.500000', 'capped']);
  const { job, discrepancy } = ledgerOf(f);
  assert.deepEqual([job.actual_usd, discrepancy], ['1.000000', false]);
});

test('C20: a good call whose settle the ledger refuses is marked too', () => {
  const f = fixture();
  const r = f.run(BIG, { PATH: `${lockedLedger(f)}:${f.env.PATH}` });
  assert.equal(r.status, 0, r.stderr);
  const row = lastRow(f);
  assert.deepEqual([row.outcome, row.cost_source, row.cost_usd, row.ledger_settle, ledgerOf(f).job.status],
    ['unknown', 'reported', '0.012345', 'refused', 'unknown']);
});

test('C21: a proof job settles every failure as before, with its transcript price on the row only', async () => {
  const id = `proof:${PV}:ACME-1:job-1`;
  const hit = (extra) => { const f = proofFixture(); const r = f.run({ STUB_TOKENS: TOK_037, ...extra }, BIG); return { f, r }; };
  let { f, r } = hit({ STUB_OUT: '', STUB_RC: '1' });
  assert.equal(r.status, 1, r.stderr);
  assert.match(r.stderr, /proof spend: .*"booked":"1\.000000"/);
  assert.equal(ledgerOf(f, id).job.actual_usd, '0.000000');
  const row = lastRow(f);
  assert.deepEqual([row.cost_usd, row.transcript_usd, row.ledger_settle, row.cost_source], ['0.000000', '0.370000', 'base', 'transcript']);
  const hold = join(fixture().dir, 'h'); writeFileSync(hold, '');
  try {
    ({ f, r } = hit({ STUB_HOLD: hold, HIMMEL_API_CALL_TIMEOUT_S: '1' }));
    assert.notEqual(r.status, 0);
    assert.equal(ledgerOf(f, id).job.actual_usd, '0.000000');
    assert.equal(lastRow(f).ledger_settle, 'base');
  } finally { rmSync(hold, { force: true }); }
  const g = proofFixture();
  assert.equal(await runUntilCalled(g, { ...g.proofEnv, STUB_TOKENS: TOK_037 }, 'SIGTERM'), 143);
  assert.equal(ledgerOf(g, id).job.actual_usd, '0.000000');
  assert.deepEqual([lastRow(g).stop_reason, lastRow(g).ledger_settle], ['signal', 'base']);
  const out = JSON.stringify({ type: 'result', subtype: 'error_max_budget_usd', is_error: true, total_cost_usd: 0.42, result: 'budget' });
  ({ f, r } = hit({ STUB_OUT: out, STUB_RC: '1' }));
  assert.equal(ledgerOf(f, id).job.actual_usd, '0.000000');
  const spent = lastRow(f);
  assert.deepEqual([spent.cost_usd, spent.reported_usd, spent.cost_source, spent.ledger_settle], ['0.000000', '0.420000', 'reported', 'base']);
  ({ f, r } = hit({ STUB_OUT: '{}' }));
  assert.equal(r.status, 0, r.stderr);
  assert.equal(ledgerOf(f, id).job.status, 'unknown');
});

test('readers of launches.jsonl tolerate the new fields', () => {
  const f = fixture();
  assert.equal(f.run(BIG, { STUB_TOKENS: TOK_037, STUB_OUT: '', STUB_RC: '1' }).status, 1);
  assert.equal(f.run(BIG, { HIMMEL_API_JOB_ID: 'job-2', STUB_TOKENS: TOK_037 }).status, 0);
  const file = join(f.dir, 'launches.jsonl');
  const cache = spawnSync(process.execPath, [join(HERE, 'cache-report.mjs'), file], { encoding: 'utf8' });
  assert.equal(cache.status, 0, cache.stderr);
  JSON.parse(cache.stdout);
  for (const dir of ['logs', 'projects']) mkdirSync(join(f.dir, dir), { recursive: true });
  const recon = spawnSync('bash', [join(HERE, '..', 'usage', 'release-judge-reconcile.sh'), '--launches', file,
    '--launch-logs', join(f.dir, 'logs'), '--projects', join(f.dir, 'projects')], { env: f.env, encoding: 'utf8' });
  assert.equal(recon.status, 0, recon.stderr);
});
