// Judge-call bridge fixtures. Dummy key and a stub claude only: no provider call, no real
// credential. Breaks caught: a stale or missing verdict recorded as a ruling, a tool denial hidden behind
// rc=0, a verdict without evidence, a refused launch that skips the alert or the subscription fallback,
// an unbounded parent artifact,
// a tool grant wider than Read/Glob/Grep, a non-judgment-tier model.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir, userInfo } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { chainNamesSub, fixtureEntrypoint, stationGrant } from './station-fallback.test.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const BRIDGE = join(HERE, 'judge-call.sh');
const T = mkdtempSync(join(tmpdir(), 'judge-call-'));
mkdirSync(join(userInfo().homedir, 'himmel_tmp'), { recursive: true, mode: 0o700 });
const DISK = mkdtempSync(join(userInfo().homedir, 'himmel_tmp', 'judge-call-test-'));
const SCRATCH = join(DISK, `claude-${process.getuid()}`);
const made = [];
// write-verdict.sh wants the judge scratch root private; a runner that made it with umask 022 would refuse every record
mkdirSync(SCRATCH, { recursive: true, mode: 0o700 });
chmodSync(SCRATCH, 0o700);
process.on('exit', () => { rmSync(T, { recursive: true, force: true }); rmSync(DISK, { recursive: true, force: true }); for (const d of made) rmSync(d, { recursive: true, force: true }); });
const DUMMY = 'sk-ant-dummy-not-a-real-key-0000';
const HEAD = 'a'.repeat(40);
const OLD = 'b'.repeat(40);
let nextPr = 100000000 + process.pid * 1000;

const STUB = `#!/bin/bash
echo called >> "$STUB_LOG"
echo "args=$*" > "$STUB_ENV"
echo "cwd=$PWD" >> "$STUB_ENV"
echo "key_present=$([ -n "\${ANTHROPIC_API_KEY:-}" ] && echo 1 || echo 0)" >> "$STUB_ENV"
while [ -n "\${STUB_HOLD:-}" ] && [ -e "$STUB_HOLD" ]; do sleep 0.05; done
printf '%s' "$STUB_OUT"
exit "\${STUB_RC:-0}"
`;

const result = (text, extra = {}) => JSON.stringify({ type: 'result', subtype: 'success', is_error: false,
  total_cost_usd: 0.031415, result: text, permission_denials: [], ...extra });
const go = (head = HEAD, body = 'Checked scripts/x.sh:10.\nRuling: sound.') => `**GO** for head \`${head}\`.\n\n${body}\n`;

function fixture() {
  const dir = mkdtempSync(join(T, 'case-'));
  const now = Math.floor(Date.now() / 1000);
  const state = join(dir, 'ledger.json');
  const config = { version: 1, ledger_path: state, accounts: {
    A: { organization_id: 'org-a', cycle_id: 'cycle-a', cap_usd: '1.00', key_id: 'key-a', reset_at: '2099-01-01T00:00:00Z' },
    B: { organization_id: 'org-b', cycle_id: 'cycle-b', cap_usd: '2.00', key_id: 'key-b', reset_at: '2099-01-01T00:00:00Z' },
  } };
  const snapshot = { version: 1, accounts: Object.fromEntries(['A', 'B'].map((account) => [account, {
    organization_id: config.accounts[account].organization_id, cycle_id: config.accounts[account].cycle_id,
    grant_usd: '2.00', remaining_usd: '2.00', reconciled_spent_usd: '0',
    starts_at: now - 1000, expires_at: now + 3600, observed_at: now,
    source: 'operator-console-snapshot', exclusive_org: true, discrepancy: false,
  }])) };
  const p = { config: join(dir, 'config.json'), snapshot: join(dir, 'snapshot.json'), state,
    stub: join(dir, 'claude-stub'), log: join(dir, 'stub.log'), env: join(dir, 'stub.env'), ps: join(dir, 'ps'),
    q: join(dir, 'question.md'), hold: join(dir, 'hold'), alert: join(dir, 'alert-stub'), alertLog: join(dir, 'alert.log') };
  writeFileSync(p.config, JSON.stringify(config));
  writeFileSync(p.snapshot, JSON.stringify(snapshot));
  writeFileSync(p.stub, STUB, { mode: 0o700 });
  writeFileSync(p.ps, '#!/bin/bash\nexit 0\n', { mode: 0o700 });
  // the alert sender is always this stub: no fixture can reach the real Telegram sender
  writeFileSync(p.alert, `#!/bin/bash\necho "type=$TG_NOTIFICATION_TYPE msg=$TG_MESSAGE" >> '${p.alertLog}'\n`, { mode: 0o700 });
  writeFileSync(p.q, 'Is the change in scripts/x.sh sound? Read it and rule.\n');
  mkdirSync(join(dir, '.config', 'himmel'), { recursive: true });
  writeFileSync(join(dir, '.config', 'himmel', 'go-hmac.key'), `${'0123456789abcdef'.repeat(4)}\n`, { mode: 0o600 });
  const root = join(dir, 'root');
  mkdirSync(root);
  const pr = nextPr++;
  const env = { PATH: process.env.PATH, HOME: dir, TMPDIR: dir, HIMMEL_TMP_ROOT: DISK, USER_SLUG: 'tuser', HANDOVER_DIR: root,
    HIMMEL_API_CREDIT_CONFIG: p.config, HIMMEL_API_CREDIT_SNAPSHOT: p.snapshot,
    HIMMEL_API_CREDIT_STATE: state, HIMMEL_API_LANE: 'on', HIMMEL_API_ACCOUNT: 'A',
    HIMMEL_API_KEY_ID: 'key-a', ANTHROPIC_API_KEY: DUMMY, HIMMEL_API_CLAUDE_BIN: p.stub,
    STUB_LOG: p.log, STUB_ENV: p.env, STUB_OUT: result(go()),
    HIMMEL_FLEET_CAP: '4', HIMMEL_POLICY_FOLLOWS_HOME: '1', HIMMEL_FLEET_SLOTS: join(dir, 'slots'), FLEET_PS_CMD: p.ps, FLEET_PROC: dir,
    CADENCE_USAGE_LEDGER: join(dir, 'bank-ledger'), CADENCE_USAGE_SKIP_REFRESH: '1',
    CADENCE_USAGE_CACHE: join(dir, 'native-cache.json'),
    HIMMEL_API_ALERT_CMD: p.alert, HIMMEL_API_ALERT_DIR: join(dir, 'alerts'),
    HIMMEL_CEILINGS_LEDGER: join(dir, 'no-ceilings-ledger.tsv') };
  writeFileSync(env.CADENCE_USAGE_CACHE, JSON.stringify({ five_hour: { utilization: 100 }, seven_day: { utilization: 100 } }));
  const args = ['--qid', `q${pr}`, '--pr', String(pr), '--head', HEAD, '--question-file', p.q,
    '--model', 'claude-opus-5-5', '--max-budget-usd', '0.10'];
  const run = (over = args, extra = {}) => {
    const entrypoint = chainNamesSub(extra.HIMMEL_API_CHAIN) ? fixtureEntrypoint(dir, 'judge-call.sh') : BRIDGE;
    const r = spawnSync('bash', [entrypoint, ...over], { env: { ...env, ...extra }, encoding: 'utf8' });
    made.push(join(SCRATCH, `j${pr}`));
    const out = r.stdout.trim();
    return { ...r, art: out && existsSync(out) ? JSON.parse(readFileSync(out, 'utf8')) : null, artPath: out };
  };
  const ledger = () => JSON.parse(readFileSync(state, 'utf8'));
  return { dir, root, pr, p, env, args, run, ledger, called: () => existsSync(p.log) };
}

test('a recorded GO: artifact names the verdict file, the cost and a bounded excerpt; the grant is Read,Glob,Grep only', () => {
  const f = fixture();
  const r = f.run(f.args, { HIMMEL_API_TOOLS: 'Bash,Write' });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.art.status, 'RECORDED');
  assert.equal(r.art.verdict, 'GO');
  assert.equal(r.art.head, HEAD);
  assert.equal(r.art.cost_usd, '0.031415');
  assert.equal(r.art.model, 'claude-opus-5-5');
  assert.match(r.art.excerpt, /Ruling: sound/);
  const rec = readFileSync(r.art.verdict_path, 'utf8');
  assert.match(rec, /^\*\*GO\*\* for head `a{40}`\.$/m);
  assert.match(rec, /^pr: \d+$/m);
  assert.match(rec, /^mac: [0-9a-f]{64}$/m);
  assert.match(rec, /Checked scripts\/x\.sh:10\./);
  const seen = readFileSync(f.p.env, 'utf8');
  assert.match(seen, /--tools Read,Glob,Grep /);
  assert.match(seen, /--allowedTools Read,Glob,Grep /);
  assert.match(seen, /--strict-mcp-config/);
  assert.doesNotMatch(seen, /Bash|Write|Edit/);
  assert.match(seen, /--permission-mode dontAsk/);
  assert.match(seen, /--model claude-opus-5-5/);
  assert.match(seen, /--max-budget-usd 0\.10/);
  assert.doesNotMatch(seen, /^cwd=.*himmel(?!_tmp)/m);
  assert.match(readFileSync(join(f.dir, 'launches.jsonl'), 'utf8'), /"kind":"judge"/);
});

test('a verdict naming another head is STALE: nothing is written to the verdict store', () => {
  const f = fixture();
  const r = f.run(f.args, { STUB_OUT: result(go(OLD)) });
  assert.equal(r.status, 3);
  assert.equal(r.art.status, 'STALE');
  assert.equal(r.art.verdict_head, OLD);
  assert.equal(r.art.verdict_path, null);
  assert.equal(existsSync(join(f.root, 'tuser')), false);
});

test('a reply with no verdict first line is MISSING; so is a verdict with no evidence', () => {
  const f = fixture();
  for (const text of ['I think this is fine.\n**GO** for head `' + HEAD + '`.', `**GO** for head \`${HEAD}\`.\n`, `**GO**\nsound`, '',
    `\n**GO** for head \`${HEAD}\`.\nevidence`]) {
    const r = f.run(f.args, { STUB_OUT: result(text) });
    assert.equal(r.status, 3, text);
    const err = join(dirname(r.artPath), `work-q${f.pr}`, 'err.txt');
    assert.equal(r.art.status, 'MISSING', `${JSON.stringify(text)}: ${r.art.reason}\n${existsSync(err) ? readFileSync(err, 'utf8') : 'no err.txt'}`);
    assert.equal(r.art.verdict_path, null);
  }
});

test('a retry on the same qid never shows the previous call\'s evidence', () => {
  const f = fixture();
  const first = f.run(f.args, { STUB_OUT: result(`**NO-GO** for head \`${HEAD}\`.\n\nthe parser drops an option`) });
  assert.equal(first.art.status, 'UNRECORDED');
  assert.notEqual(first.art.excerpt, '');
  const retry = f.run(f.args, { STUB_OUT: result('no verdict here') });
  assert.equal(retry.art.status, 'MISSING');
  assert.equal(retry.art.excerpt, '');
});

test('a tool denial is DENIED even though the call returned rc=0 with a well-formed GO', () => {
  const f = fixture();
  const r = f.run(f.args, { STUB_OUT: result(go(), { permission_denials: [{ tool_name: 'Bash', tool_input: { command: 'ls' } }] }) });
  assert.equal(r.status, 3);
  assert.equal(r.art.status, 'DENIED');
  assert.match(r.art.reason, /Bash/);
  assert.equal(r.art.verdict_path, null);
});

test('a denial is DENIED even when the same result is an error', () => {
  const f = fixture();
  const r = f.run(f.args, { STUB_OUT: result('', { is_error: true, subtype: 'error_during_execution', permission_denials: [{ tool_name: 'Bash' }] }) });
  assert.equal(r.art.status, 'DENIED');
  assert.equal(r.art.cost_usd, '0.031415');
});

test('a denial is DENIED on a non-zero exit too, and records nothing', () => {
  const f = fixture();
  const r = f.run(f.args, { STUB_RC: '1', STUB_OUT: result(go(), { permission_denials: [{ tool_name: 'Bash' }] }) });
  assert.equal(r.status, 3);
  assert.equal(r.art.status, 'DENIED');
  assert.equal(r.art.verdict_path, null);
});

test('evidence over the cap is never recorded cut: ERROR, nothing written to the verdict dir', () => {
  const f = fixture();
  const r = f.run(f.args, { STUB_OUT: result(go(HEAD, 'x'.repeat(40000))) });
  assert.equal(r.status, 3);
  assert.equal(r.art.status, 'ERROR');
  assert.match(r.art.reason, /evidence/);
  assert.equal(r.art.verdict_path, null);
});

test('an error result is ERROR, and the cost still reaches the artifact', () => {
  const f = fixture();
  const r = f.run(f.args, { STUB_OUT: result('', { is_error: true, subtype: 'error_max_budget_usd' }) });
  assert.equal(r.status, 3);
  assert.equal(r.art.status, 'ERROR');
  assert.equal(r.art.cost_usd, '0.031415');
});

test('a non-zero exit with a JSON error result keeps the cost and the reason, and never records a verdict', () => {
  const f = fixture();
  const r = f.run(f.args, { STUB_RC: '1', STUB_OUT: result(go(), { is_error: true, subtype: 'error_max_budget_usd' }) });
  assert.equal(r.status, 3);
  assert.equal(r.art.status, 'ERROR');
  assert.equal(r.art.cost_usd, '0.031415');
  assert.match(r.art.reason, /error_max_budget_usd/);
  assert.equal(r.art.verdict_path, null);
  assert.equal(r.art.excerpt, '');
});

test('a NO-GO without the class field is UNRECORDED; one with it is recorded', () => {
  const f = fixture();
  const bad = f.run(f.args, { STUB_OUT: result(`**NO-GO** for head \`${HEAD}\`.\n\nthe parser drops an option`) });
  assert.equal(bad.status, 3);
  assert.equal(bad.art.status, 'UNRECORDED');
  assert.match(bad.art.reason, /class/);
  const g = fixture();
  const ok = g.run(g.args, { STUB_OUT: result(`**NO-GO** for head \`${HEAD}\`.\n\nclass: option-parsing\n\nthe parser drops an option`) });
  assert.equal(ok.status, 0, ok.stderr);
  assert.equal(ok.art.status, 'RECORDED');
  assert.equal(ok.art.verdict, 'NO-GO');
});

test('under the judge desk marker a valid GO is UNRECORDED: the verdict stays in the artifact, no record is written', () => {
  const f = fixture();
  const r = f.run(f.args, { HIMMEL_CONSOLE_JUDGE_NOVERDICT: '1' });
  assert.equal(r.status, 3, r.stderr);
  assert.equal(r.art.status, 'UNRECORDED');
  assert.match(r.art.reason, /HIMMEL_CONSOLE_JUDGE_NOVERDICT is set \(a judge desk writes no verdict\); nothing written/);
  assert.equal(r.art.verdict, 'GO');
  assert.equal(r.art.head, HEAD);
  assert.equal(r.art.verdict_path, null);
  assert.equal(existsSync(join(f.root, 'tuser')), false);
});

test('the prompt tells the judge a class other needs a class-reason line', () => {
  const f = fixture();
  f.run(f.args);
  assert.match(readFileSync(f.p.env, 'utf8'), /class-reason: <why>/);
});

test('the question carries the ceilings rows under a Claude chain, withheld under claudex, and the verdict still records', () => {
  const f = fixture();
  assert.ok(f.env.HIMMEL_CEILINGS_LEDGER.startsWith(f.dir), 'the ledger is pinned inside the case dir');
  const repo = join(f.dir, 'repo');
  mkdirSync(repo);
  const git = (...a) => spawnSync('git', ['-C', repo, '-c', 'user.email=t@t', '-c', 'user.name=t', '-c', 'commit.gpgsign=false', ...a], { encoding: 'utf8' });
  git('init', '-q');
  writeFileSync(join(repo, 'a.sh'), 'do_a() {\n  :\n}\n');
  git('add', '-A'); git('commit', '-qm', 'base');
  git('update-ref', 'refs/remotes/origin/main', git('rev-parse', 'HEAD').stdout.trim());
  writeFileSync(join(repo, 'a.sh'), 'do_a() {\n  :\n}\n# more\n');
  git('commit', '-qam', 'change');
  const head = git('rev-parse', 'HEAD').stdout.trim();
  const secret = 'the a.sh helper never handles CRLF';
  const ledger = join(f.dir, 'ceilings.tsv');
  writeFileSync(ledger, `id\tfile\tanchor\tceiling\ttrigger\tticket\tstate\tdate\tpr\tnote\nC-0001\ta.sh\tdo_a\t${secret}\ta CRLF report\t\topen\t2026-11-08\t\t\n`);
  const claude = join(f.dir, 'claude');
  writeFileSync(claude, readFileSync(spawnSync('bash', ['-c', 'command -v bash'], { encoding: 'utf8' }).stdout.trim()), { mode: 0o755 });
  const args = f.args.map((a) => (a === HEAD ? head : a));
  const run = (extra) => spawnSync(claude, ['-c', 'bash "$0" "$@"; rc=$?; exit $rc', BRIDGE, ...args],
    { cwd: repo, env: { ...f.env, CLAUDECODE: '1', HIMMEL_REPO: repo, HIMMEL_CEILINGS_LEDGER: ledger, STUB_OUT: result(go(head)), ...extra }, encoding: 'utf8' });
  const r = run({});
  assert.equal(r.status, 0, r.stderr);
  let seen = readFileSync(f.p.env, 'utf8');
  assert.match(seen, /CEILINGS: 1 open rows for 1 of 1 touched files/);
  assert.match(seen, /C-0001 a\.sh \[do_a\]/);
  assert.match(seen, /cite a row by its id only; never quote its ceiling or trigger/);
  const art = JSON.parse(readFileSync(r.stdout.trim(), 'utf8'));
  assert.equal(art.status, 'RECORDED');
  const rec = readFileSync(art.verdict_path, 'utf8');
  assert.match(rec, /^C-0001\ta\.sh\tdo_a\t$/m);
  assert.doesNotMatch(rec, new RegExp(secret));
  const x = run({ ANTHROPIC_BASE_URL: 'http://127.0.0.1:8317', ANTHROPIC_MODEL: 'gpt-6.1-sol' });
  assert.equal(x.status, 0, x.stderr);
  seen = readFileSync(f.p.env, 'utf8');
  assert.match(seen, /CEILINGS: withheld \(non-Claude session:/);
  assert.doesNotMatch(seen, new RegExp(secret));
});

test('with HIMMEL_API_FALLBACK=on, a refused launch sends no alert (not the eval), then the judge runs once on the subscription with no key and its verdict is recorded', () => {
  const f = fixture();
  const r = f.run(f.args, { HIMMEL_API_ACCOUNT: 'E', HIMMEL_API_FALLBACK: 'on' });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.art.status, 'RECORDED');
  assert.equal(r.art.verdict, 'GO');
  assert.equal(readFileSync(f.p.log, 'utf8'), 'called\n');
  const seen = readFileSync(f.p.env, 'utf8');
  assert.match(seen, /^key_present=0$/m);
  assert.match(seen, /--permission-mode dontAsk/);
  assert.match(seen, /--model claude-opus-5-5/);
  assert.ok(!existsSync(f.p.alertLog), 'a judge refusal raised an alert');
});

test('a refused launch with HIMMEL_API_FALLBACK unset sends no alert (the judge kind is not the eval) and never runs on the subscription', () => {
  const f = fixture();
  f.run(f.args, { HIMMEL_API_ACCOUNT: 'E' });
  assert.ok(!existsSync(f.p.log), 'the subscription ran');
  assert.ok(!existsSync(f.p.alertLog), 'a judge refusal raised an alert');
});

test('a lane off by design sends no refused alert for the judge kind', () => {
  const f = fixture();
  f.run(f.args, { HIMMEL_API_LANE: '' });
  assert.ok(!existsSync(f.p.log), 'the subscription ran');
  assert.ok(!existsSync(f.p.alertLog), 'a lane-off refusal raised an alert');
});

test('a chain naming sub never runs the judge on the subscription: the call is refused before any request', () => {
  for (const value of ['sub', 'A,sub']) {
    const f = fixture();
    const r = f.run(f.args, { HIMMEL_API_CHAIN: value, HIMMEL_API_LANE: '', HIMMEL_API_ACCOUNT: '', HIMMEL_API_KEY_ID: '', ANTHROPIC_API_KEY: '' });
    assert.equal(r.status, 3, `${value}: ${r.stderr}`);
    assert.equal(r.art.status, 'REFUSED');
    assert.match(r.art.reason, /HIMMEL_API_CHAIN names sub/);
    assert.ok(!existsSync(f.p.log), `${value}: the subscription ran`);
  }
});

test('a chain without sub never runs the judge on the subscription, even with HIMMEL_API_FALLBACK=on and a refused launch', () => {
  const f = fixture();
  const r = f.run(f.args, { HIMMEL_API_CHAIN: 'A,B', HIMMEL_API_FALLBACK: 'on', HIMMEL_API_ACCOUNT: 'auto' });
  assert.equal(r.status, 3, r.stderr);
  assert.equal(r.art.status, 'REFUSED');
  assert.ok(!existsSync(f.p.log), 'the subscription ran');
});

test('an operator-granted sub-only chain records a judge verdict with no API lane, account, or key', () => {
  const f = fixture();
  stationGrant(f.dir);
  rmSync(f.p.config);
  rmSync(f.p.snapshot);
  const r = f.run(f.args, { HIMMEL_API_CHAIN: 'sub', HIMMEL_API_LANE: '', HIMMEL_API_ACCOUNT: '',
    HIMMEL_API_KEY_ID: '', ANTHROPIC_API_KEY: '' });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.art.status, 'RECORDED');
  assert.equal(r.art.verdict, 'GO');
  assert.equal(readFileSync(f.p.log, 'utf8'), 'called\n');
  assert.match(readFileSync(f.p.env, 'utf8'), /^key_present=0$/m);
  const launch = JSON.parse(readFileSync(join(f.dir, '.himmel', 'state', 'api-credit', 'launches.jsonl'), 'utf8'));
  assert.equal(launch.kind, 'judge');
  assert.equal(launch.outcome, 'sub-fallback');
});

test('a chain walks the accounts in its order: the call goes to B first and A is never reserved', () => {
  const f = fixture();
  for (const a of ['A', 'B']) writeFileSync(join(f.dir, `key-${a}.env`), `ANTHROPIC_API_KEY=sk-ant-dummy-account-${a.toLowerCase()}-key-${a}${a}${a}${a}\n`, { mode: 0o600 });
  const r = f.run(f.args, { HIMMEL_API_CHAIN: 'B,A', HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KEY_ID: '', ANTHROPIC_API_KEY: '' });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.art.status, 'RECORDED');
  assert.equal(Object.keys(f.ledger().accounts.B.jobs).length, 1);
  assert.equal(Object.keys(f.ledger().accounts.A?.jobs ?? {}).length, 0);
});

test('a timed-out call is TIMEOUT and its reservation is settled in the ledger', () => {
  const f = fixture();
  writeFileSync(f.p.hold, '');
  const r = f.run([...f.args, '--timeout', '2'], { STUB_HOLD: f.p.hold, QMD_KILL_GRACE_SECS: '1' });
  assert.equal(r.status, 3, r.stderr);
  assert.equal(r.art.status, 'TIMEOUT');
  assert.equal(r.art.verdict_path, null);
  const jobs = Object.values(f.ledger().accounts.A.jobs);
  assert.equal(jobs.length, 1);
  assert.equal(jobs[0].status, 'settled');
  assert.equal(jobs[0].actual_usd, '0.000000');
});

test('the parent artifact excerpt is bounded however long the recorded evidence is', () => {
  const f = fixture();
  const r = f.run(f.args, { STUB_OUT: result(go(HEAD, 'x'.repeat(30000))) });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.art.excerpt_truncated, true);
  assert.ok(statSync(r.artPath).size < 12000, `artifact is ${statSync(r.artPath).size} bytes`);
});

test('argument policy: model tier, budget ceiling, question file and head are refused before any call', () => {
  const f = fixture();
  const swap = (flag, val) => f.args.map((a, i) => (f.args[i - 1] === flag ? val : a));
  const cases = [
    ['--model', 'claude-haiku-5-5'], ['--model', 'claude-fable-5-1'], ['--max-budget-usd', '5.00'],
    ['--max-budget-usd', '0'], ['--max-budget-usd', 'abc'], ['--head', 'abc123'], ['--question-file', join(f.dir, 'nope.md')],
    ['--pr', '07'], ['--qid', '../q'], ['--timeout', '00'], ['--timeout', '0'],
  ];
  for (const [flag, val] of cases) {
    const r = f.run(f.args.includes(flag) ? swap(flag, val) : [...f.args, flag, val]);
    assert.equal(r.status, 2, `${flag} ${val}: ${r.stderr}`);
  }
  assert.equal(f.called(), false);
  const noModel = f.run(f.args.filter((a, i) => !['--model', 'claude-opus-5-5'].includes(a) || (i > 100)));
  assert.equal(noModel.status, 2);
});
