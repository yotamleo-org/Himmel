// Judge-call bridge fixtures. Dummy key and a stub claude only: no provider call, no real
// credential. Breaks caught: a stale or missing verdict recorded as a ruling, a tool denial hidden behind
// rc=0, a verdict without evidence, a refused launch that skips the alert or the subscription fallback,
// an unbounded parent artifact,
// a tool grant wider than Read/Glob/Grep, a non-judgment-tier model.
import { test as nodeTest } from 'node:test';
import { shard } from './testlib-shard.mjs';
const test = shard(nodeTest);
import assert from 'node:assert/strict';
import { gitClean } from '../lanes/git-clean.mjs';
import { spawn, spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { tmpdir, userInfo } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { fixtureEntrypoint, stationGrant } from './station-fallback.test.mjs';
import { effectiveJudgeClass } from '../lib/judge-calibration.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const BRIDGE = join(HERE, 'judge-call.sh');
const T = mkdtempSync(join(tmpdir(), 'judge-call-'));
mkdirSync(join(userInfo().homedir, 'himmel_tmp'), { recursive: true, mode: 0o700 });
const DISK = mkdtempSync(join(userInfo().homedir, 'himmel_tmp', 'judge-call-test-'));
const SCRATCH = join(DISK, `claude-${process.getuid()}`);
const made = [];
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
  writeFileSync(p.alert, `#!/bin/bash\necho "type=$TG_NOTIFICATION_TYPE msg=$TG_MESSAGE" >> '${p.alertLog}'\n`, { mode: 0o700 });
  writeFileSync(p.q, 'Is the change in scripts/x.sh sound? Read it and rule.\n');
  mkdirSync(join(dir, '.config', 'himmel'), { recursive: true });
  writeFileSync(join(dir, '.config', 'himmel', 'go-hmac.key'), `${'0123456789abcdef'.repeat(4)}\n`, { mode: 0o600 });
  const root = join(dir, 'root');
  mkdirSync(root);
  const pr = nextPr++;
  const env = { PATH: process.env.PATH, HOME: dir, TMPDIR: dir, HIMMEL_TMP_ROOT: DISK, USER_SLUG: 'tuser', HANDOVER_DIR: root,
    HIMMEL_LANE_POLICY_PATH: join(dir, 'lane-policy.json'),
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
    '--model', 'claude-opus-5-6', '--max-budget-usd', '0.10'];
  const run = (over = args, extra = {}) => {
    const childEnv = { ...env, ...extra };
    if (childEnv.HIMMEL_CONSOLE_LEG || childEnv.CLAUDE_CODE_SESSION_ID) delete childEnv.HIMMEL_LANE_POLICY_PATH;
    const r = spawnSync('bash', [fixtureEntrypoint(dir, 'judge-call.sh'), ...over], { env: childEnv, encoding: 'utf8' });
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
  assert.equal(r.art.model, 'claude-opus-5-6');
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
  assert.match(seen, /--model claude-opus-5-6/);
  assert.match(seen, /--max-budget-usd 0\.10/);
  assert.doesNotMatch(seen, /^cwd=.*himmel(?!_tmp)/m);
  assert.match(readFileSync(join(f.dir, 'launches.jsonl'), 'utf8'), /"kind":"judge"/);
});

test('bare verdict heads require exactly the requested SHA and backticks must pair', () => {
  const f = fixture();
  for (const [head, status] of [[HEAD, 'VERDICT'], [OLD, 'STALE'], [HEAD.slice(1), 'MISSING'],
    [HEAD + '0', 'MISSING'], ['`' + HEAD, 'MISSING'], [HEAD + '`', 'MISSING']]) {
    const raw = join(f.dir, 'verdict.json');
    writeFileSync(raw, result(`**GO** for head ${head}.\nEvidence`));
    const r = spawnSync(process.execPath, [join(HERE, 'judge-result.mjs'), 'parse', raw, HEAD, join(f.dir, 'evidence.md')], { encoding: 'utf8' });
    assert.equal(JSON.parse(r.stdout).status, status, head);
  }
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

test('a chief-spawned worker is refused before any call, so it cannot mint a judge record; a judge session is not', () => {
  const f = fixture();
  for (const env of [{ HIMMEL_CONSOLE_LEG: '1' }, { HIMMEL_SIGNER: '1' }, { HIMMEL_CONSOLE_LEG: '1', HIMMEL_CONSOLE_JUDGE: '0' }]) {
    const r = f.run(f.args, env);
    assert.equal(r.status, 2, r.stderr);
    assert.match(r.stderr, /chief-spawned worker/);
  }
  assert.equal(f.called(), false);
  assert.equal(existsSync(join(f.root, 'tuser')), false);
  const judge = f.run(f.args, { HIMMEL_CONSOLE_LEG: '1', HIMMEL_CONSOLE_JUDGE: '1', HIMMEL_CONSOLE_JUDGE_QID: `q${f.pr}` });
  assert.notEqual(judge.status, 2, judge.stderr);
  assert.doesNotMatch(judge.stderr, /chief-spawned worker/);
});

test('--route-id is refused before any call when malformed, without --branch, --effort or a session, or with no ask row', () => {
  const f = fixture();
  const route = ['--route-id', '0123456789ab'];
  const full = [...route, '--branch', 'feat/x', '--effort', 'high'];
  const sid = { CLAUDE_CODE_SESSION_ID: '11111111-2222-3333-4444-555555555555' };
  const cases = [
    [['--route-id', 'ABC', '--branch', 'feat/x', '--effort', 'high'], sid, /12 lowercase hexadecimal/],
    [[...route, '--effort', 'high'], sid, /needs --branch/],
    [[...route, '--branch', 'feat/x'], sid, /needs --effort/],
    [full, {}, /CLAUDE_CODE_SESSION_ID or T3_THREAD_ID/],
    [full, sid, /judge route refused/],
    [['--branch', 'a..b'], sid, /plain branch name/],
  ];
  for (const [extra, env, expected] of cases) {
    const r = f.run([...f.args, ...extra], env);
    assert.equal(r.status, 2, `${extra.join(' ')}: ${r.stderr}`);
    assert.match(r.stderr, expected);
  }
  assert.equal(f.called(), false);
  const logs = join(f.dir, '.claude', 'himmel', 'launch-logs');
  assert.deepEqual(existsSync(logs) ? readdirSync(logs) : [], []);
});

test('the prompt tells the judge a class other needs a class-reason line', () => {
  const f = fixture();
  f.run(f.args);
  assert.match(readFileSync(f.p.env, 'utf8'), /class-reason: <why>/);
});

test('the question carries the ceilings rows under a Claude chain, withheld under a non-Claude gateway, and the verdict still records', () => {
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
  if (process.platform === 'darwin') assert.equal(spawnSync('codesign', ['-s', '-', '--force', claude]).status, 0, 'a copied system binary needs an ad-hoc signature to run');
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
  const x = run({ ANTHROPIC_BASE_URL: 'https://gateway.example.test', ANTHROPIC_MODEL: 'gpt-6.1-sol' });
  assert.equal(x.status, 0, x.stderr);
  seen = readFileSync(f.p.env, 'utf8');
  assert.match(seen, /CEILINGS: withheld \(non-Claude session:/);
  assert.doesNotMatch(seen, new RegExp(secret));
  rmSync(f.p.env, { force: true });
  const lo = run({ ANTHROPIC_BASE_URL: 'http://127.0.0.1:9911', ANTHROPIC_MODEL: 'gpt-6.1-sol' });
  assert.equal(lo.status, 0, lo.stderr);
  seen = readFileSync(f.p.env, 'utf8');
  assert.match(seen, /CEILINGS: withheld \(non-Claude session:/);
  assert.doesNotMatch(seen, new RegExp(secret));
});

test('with HIMMEL_API_FALLBACK=on and no chain, a refused launch never runs the judge on the subscription without the station grant', () => {
  const f = fixture();
  const r = f.run(f.args, { HIMMEL_API_ACCOUNT: 'E', HIMMEL_API_FALLBACK: 'on' });
  assert.equal(r.status, 3, r.stderr);
  assert.equal(r.art.status, 'REFUSED');
  assert.ok(!existsSync(f.p.log), 'the subscription ran');
});

test('with HIMMEL_API_FALLBACK=on and the station grant, a refused launch sends no alert (not the eval), then the judge runs once on the subscription with no key and its verdict is recorded', () => {
  const f = fixture();
  stationGrant(f.dir);
  const r = f.run(f.args, { HIMMEL_API_ACCOUNT: 'E', HIMMEL_API_FALLBACK: 'on' });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.art.status, 'RECORDED');
  assert.equal(r.art.verdict, 'GO');
  assert.equal(readFileSync(f.p.log, 'utf8'), 'called\n');
  const seen = readFileSync(f.p.env, 'utf8');
  assert.match(seen, /^key_present=0$/m);
  assert.match(seen, /--permission-mode dontAsk/);
  assert.match(seen, /--model claude-opus-5-6/);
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

function spendAccounts(f, spent) {
  const snap = JSON.parse(readFileSync(f.p.snapshot, 'utf8'));
  for (const a of spent) { snap.accounts[a].remaining_usd = '0.00'; }
  writeFileSync(f.p.snapshot, JSON.stringify(snap));
  writeFileSync(f.p.config, JSON.stringify({ ...JSON.parse(readFileSync(f.p.config, 'utf8')), enforce_budget: true }));
  for (const a of ['A', 'B']) writeFileSync(join(f.dir, `key-${a}.env`), `ANTHROPIC_API_KEY=sk-ant-dummy-account-${a.toLowerCase()}-key-${a.repeat(4)}\n`, { mode: 0o600 });
}
const CHAIN_ENV = { HIMMEL_API_CHAIN: 'A,B', HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_KEY_ID: '', ANTHROPIC_API_KEY: '' };

test('every account spent: the judge call stops and never reaches the subscription, even with HIMMEL_API_FALLBACK=on', () => {
  const f = fixture();
  spendAccounts(f, ['A', 'B']);
  const r = f.run(f.args, { ...CHAIN_ENV, HIMMEL_API_FALLBACK: 'on' });
  assert.equal(r.status, 3, r.stderr);
  assert.equal(r.art.status, 'REFUSED');
  assert.ok(!existsSync(f.p.log), 'the claude binary ran: a spent chain reached the subscription or the API');
  assert.equal(r.art.verdict_path, null);
});

test('one account open: the same chain with only A spent proceeds on B and records the verdict (control for the all-spent row)', () => {
  const f = fixture();
  spendAccounts(f, ['A']);
  const r = f.run(f.args, CHAIN_ENV);
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.art.status, 'RECORDED');
  assert.ok(existsSync(f.p.log), 'the open account was never called');
  assert.equal(Object.keys(f.ledger().accounts.B.jobs).length, 1);
  assert.equal(Object.keys(f.ledger().accounts.A?.jobs ?? {}).length, 0);
});

function limitEndsOnceClaudeRuns(f, limit) {
  const bin = join(f.dir, 'bin');
  const sleep = spawnSync('bash', ['-c', 'type -P sleep'], { encoding: 'utf8' }).stdout.trim();
  mkdirSync(bin);
  writeFileSync(join(bin, 'sleep'), `#!/bin/bash
[ "$1" = ${limit} ] || exec "$REAL_SLEEP" "$@"
for _ in {1..2400}; do [ -e "$STUB_LOG" ] && break; "$REAL_SLEEP" 0.05; done
`, { mode: 0o700 });
  return { PATH: `${bin}:${process.env.PATH}`, QMD_KILL_GRACE_SECS: '60', REAL_SLEEP: sleep };
}

test('a timed-out call is TIMEOUT and its reservation is settled in the ledger', () => {
  const f = fixture();
  writeFileSync(f.p.hold, '');
  const r = f.run([...f.args, '--timeout', '3599'], { STUB_HOLD: f.p.hold, ...limitEndsOnceClaudeRuns(f, '3599') });
  assert.ok(f.called(), 'the limit ended although claude never started');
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
  const noModel = f.run(f.args.filter((a, i) => !['--model', 'claude-opus-5-6'].includes(a) || (i > 100)));
  assert.equal(noModel.status, 2);
});

const SUPPORTED = JSON.parse(readFileSync(join(HERE, '..', 'models', 'supported-models.json'), 'utf8'));
const currentId = (family) => SUPPORTED.models.find((m) => m.family === family && m.status === 'current').id;
const withModel = (f, model) => f.args.map((a, i) => (f.args[i - 1] === '--model' ? model : a));

test('a retired or unlisted Anthropic model exits 2 naming the current one, and no call is made', () => {
  const f = fixture();
  const cases = [['claude-opus-4-6', 'opus'], ['claude-opus-4-1', 'opus'], ['claude-opus-9-9', 'opus'], ['claude-sonnet-4-5', 'sonnet'],
    ['claude-opus-5-6-20250101', 'opus']];
  for (const [model, family] of cases) {
    const r = f.run(withModel(f, model));
    assert.equal(r.status, 2, `${model}: ${r.stderr}`);
    assert.match(r.stderr, new RegExp(`The current ${family} model is ${currentId(family)}`), model);
    assert.equal(r.art, null, model);
  }
  assert.equal(f.called(), false);
});

test('a current Anthropic id and the opus and sonnet aliases pass model validation and reach the call', () => {
  for (const [model, want] of [['claude-opus-5-6', currentId('opus')], ['claude-sonnet-5-6', currentId('sonnet')],
    ['opus', currentId('opus')], ['sonnet', currentId('sonnet')]]) {
    const f = fixture();
    const r = f.run(withModel(f, model));
    assert.equal(r.status, 0, `${model}: ${r.stderr}`);
    assert.equal(f.called(), true, model);
    assert.match(readFileSync(f.p.env, 'utf8'), new RegExp(`--model ${model}( |$)`), want);
  }
});

test('the current model named in the refusal comes from the supported-model list, not from the bridge', () => {
  const f = fixture();
  const list = JSON.parse(JSON.stringify(SUPPORTED));
  const opus = list.models.find((m) => m.family === 'opus' && m.status === 'current');
  opus.id = 'claude-opus-9-9';
  opus.version = '9.9';
  delete opus.provider_slugs;
  list.family_defaults.opus = 'claude-opus-9-9';
  const file = join(f.dir, 'supported-models.json');
  writeFileSync(file, JSON.stringify(list));
  const old = f.run(withModel(f, 'claude-opus-5-6'), { SUPPORTED_MODELS_FILE: file });
  assert.equal(old.status, 2, old.stderr);
  assert.match(old.stderr, /The current opus model is claude-opus-9-9/);
  assert.equal(f.called(), false);
  const next = f.run(withModel(f, 'claude-opus-9-9'), { SUPPORTED_MODELS_FILE: file });
  assert.equal(next.status, 0, next.stderr);
  assert.equal(f.called(), true);
});

test('an unreadable supported-model list fails closed with exit 2 before any call', () => {
  const f = fixture();
  const r = f.run(f.args, { SUPPORTED_MODELS_FILE: join(f.dir, 'missing.json'), SUPPORTED_MODEL_OK: '1' });
  assert.equal(r.status, 2, r.stderr);
  assert.match(r.stderr, /cannot verify --model claude-opus-5-6/);
  assert.equal(f.called(), false);
});

const registry = JSON.parse(readFileSync(join(HERE, '../lanes/lanes.json'), 'utf8'));
const judgeEligible = (lane, entry) => !(entry.denied_kinds ?? []).includes('judge')
  && (!entry.allowed_kinds || entry.allowed_kinds.includes('judge'))
  && (entry.efforts ?? []).some((e) => effectiveJudgeClass(lane === 'codex-t3' ? 'codex' : 'antigravity', entry.id, e, registry));

test('an operator-denied OpenAI judge is refused before any call', () => {
  const f = fixture();
  const args = f.args.map((a, i) => (f.args[i - 1] === '--model' ? 'gpt-6.2-sol' : a));
  const policy = join(f.dir, 'policy.json');
  writeFileSync(policy, JSON.stringify({ models: { 'openai/gpt-6.2-sol': { denied_kinds: ['judge'] } } }));
  const r = f.run(args, { HIMMEL_LANE_POLICY_PATH: policy, HIMMEL_OPENAI_ACCOUNT: 'A', HIMMEL_API_FALLBACK: 'on' });
  assert.equal(r.status, 2, r.stderr);
  assert.match(r.stderr, /judgment-tier model/);
  assert.equal(f.called(), false);
  assert.equal(r.art, null);
});

test('the bridge admits a non-Claude judge model only when lanes.json ranks it as a judge', () => {
  const f = fixture();
  const bad = f.args.map((a, i) => (f.args[i - 1] === '--max-budget-usd' ? 'abc' : a));
  const admitted = (model, env) => {
    const r = f.run(bad.map((a, i) => (bad[i - 1] === '--model' ? model : a)), env);
    assert.equal(r.status, 2, `${model}: ${r.stderr}`);
    assert.match(r.stderr, /judgment-tier model|--max-budget-usd must be a decimal/);
    return !/judgment-tier model/.test(r.stderr);
  };
  let checked = 0;
  for (const lane of registry.lanes.filter((l) => l.id === 'codex-t3' || l.id === 'antigravity-t3')) {
    for (const entry of lane.models.filter((m) => /^(gpt|gemini)-/.test(m.id))) {
      if (admitted(entry.id)) assert.ok(judgeEligible(lane.id, entry), `${entry.id} is admitted but lanes.json does not rank it as a judge`);
      checked++;
    }
  }
  assert.ok(checked >= 10, `only ${checked} models checked`);
  assert.equal(admitted('gemini-4-carbon'), true);
  assert.equal(admitted('gemini-4-neon'), true);
  assert.equal(admitted('gpt-6.2-sol'), true);
  assert.equal(admitted('gpt-6.3-astra'), true);
  assert.equal(admitted('gpt-6.2-astra'), false);
  const policy = join(f.dir, 'policy.json');
  writeFileSync(policy, JSON.stringify({ models: { 'gpt-6.2-astra': { judge_effort_classes: { high: 'deep' } } } }));
  assert.equal(admitted('gpt-6.2-astra', { HIMMEL_LANE_POLICY_PATH: policy }), true);
  assert.equal(f.called(), false);
});

const GEM_KEY = 'AIzaSyDUMMYDUMMYDUMMYDUMMYDUMMY0000000';
const gemAnswer = (text) => ({ candidates: [{ content: { role: 'model', parts: [{ text }] }, finishReason: 'STOP' }],
  usageMetadata: { promptTokenCount: 1000, cachedContentTokenCount: 200, candidatesTokenCount: 400, thoughtsTokenCount: 100, totalTokenCount: 1500 },
  modelVersion: 'gemini-4-carbon', responseId: 'resp_1' });
const OPENAI_KEY = 'sk-test-dummy-00000000000000000000';
const PROVIDERS = [
  { kind: 'gemini', model: 'gemini-4-carbon', key: GEM_KEY, cost: '0.013240', other: 'AIzaSyOTHERotherOTHERother1234567', answer: gemAnswer, path: '/v1beta/models/gemini-4-carbon:generateContent',
    prompt: (body) => body.contents[0].parts[0].text, bearer: (h) => h['x-goog-api-key'] === GEM_KEY },
  { kind: 'openai', model: 'gpt-6.3-astra', key: OPENAI_KEY, cost: '0.028000', other: 'sk-test-other-00000000000000000000',
    path: '/v1/responses', prompt: body => body.input, bearer: h => h.authorization === `Bearer ${OPENAI_KEY}`,
    answer: text => ({ id: 'resp_test', model: 'gpt-6.3-astra', status: 'completed',
      output: [{ type: 'message', content: [{ type: 'output_text', text }] }],
      usage: { input_tokens: 1000, output_tokens: 500 } }) },
];

async function providerFixture(spec, { cap = '1.000000', responder, hold = false } = {}) {
  const f = fixture();
  const sub = join(f.dir, spec.kind);
  mkdirSync(sub);
  mkdirSync(join(f.dir, '.claude', 'himmel'), { recursive: true });
  writeFileSync(join(f.dir, '.claude', 'himmel', '.env'), '');
  const ledgerPath = join(sub, 'ledger.json');
  const config = join(sub, 'config.json');
  writeFileSync(config, JSON.stringify({ version: 1, ledger_path: ledgerPath, ...(spec.kind === 'gemini' ? { enforce_budget: true } : {}),
    accounts: { A: { organization_id: 'org-test', cycle_id: 'c1', cap_usd: cap } } }));
  const keyFile = join(sub, 'key-A.env');
  writeFileSync(keyFile, `${spec.kind.toUpperCase()}_API_KEY=${spec.key}\n`);
  chmodSync(keyFile, 0o600);
  const git = (...args) => gitClean(['-c', 'commit.gpgsign=false', ...args], { cwd: f.dir, encoding: 'utf8' }).trim();
  git('init', '-q');
  git('add', 'question.md');
  git('-c', 'user.name=test', '-c', 'user.email=test@example.test', 'commit', '-qm', 'fixture');
  const pin = git('rev-parse', 'HEAD');
  const requests = [];
  const server = createServer((req, res) => {
    let raw = '';
    req.on('data', (c) => { raw += c; });
    req.on('end', () => {
      requests.push({ url: req.url, headers: req.headers, body: JSON.parse(raw) });
      if (hold) return;
      const [status, payload] = responder ? responder(requests.at(-1)) : [200, spec.answer(go())];
      res.writeHead(status, { 'Content-Type': 'application/json' });
      res.end(typeof payload === 'string' ? payload : JSON.stringify(payload));
    });
  });
  await new Promise((r) => server.listen(0, '127.0.0.1', r));
  const port = server.address().port;
  const env = { ...f.env, ANTHROPIC_API_KEY: '', HIMMEL_API_ACCOUNT: '', HIMMEL_API_KEY_ID: '' };
  if (spec.kind === 'openai') {
    Object.assign(env, { HIMMEL_OPENAI_ACCOUNT: 'A', HIMMEL_OPENAI_CREDIT_CONFIG: config, HIMMEL_OPENAI_BASE_URL: `http://127.0.0.1:${port}/v1` });
  } else Object.assign(env, { HIMMEL_GEMINI_ACCOUNT: 'A', HIMMEL_GEMINI_CREDIT_CONFIG: config, HIMMEL_GEMINI_BASE_URL: `http://127.0.0.1:${port}/v1beta` });
  const args = f.args.map((a) => (a === 'claude-opus-5-6' ? spec.model : a));
  const run = (over = args, extra = {}) => new Promise((resolve) => {
    const child = spawn('bash', [BRIDGE, ...over], { cwd: f.dir, env: { ...env, ...extra }, stdio: ['ignore', 'pipe', 'pipe'] });
    let stdout = '', stderr = '';
    child.stdout.on('data', (c) => { stdout += c; });
    child.stderr.on('data', (c) => { stderr += c; });
    child.on('close', (status) => {
      made.push(join(SCRATCH, `j${f.pr}`));
      const out = stdout.trim();
      resolve({ status, stdout, stderr, art: out && existsSync(out) ? JSON.parse(readFileSync(out, 'utf8')) : null, artPath: out });
    });
  });
  const ledger = () => JSON.parse(readFileSync(ledgerPath, 'utf8'));
  const close = () => { server.closeAllConnections(); server.close(); };
  return { ...f, pin, args, run, requests, ledger, close, env, workErr: (r) => join(dirname(r.artPath), `work-q${f.pr}`, 'err.txt') };
}
async function withProvider(spec, opts, fn) {
  const p = await providerFixture(spec, opts);
  try { await fn(p); } finally { p.close(); }
}

test('only an unambiguous missing-material NO-GO gets a thin-question cause', () => {
  const f = fixture();
  const raw = join(f.dir, 'raw.json');
  const thin = 'class: other\nclass-reason: missing diff\ncause: thin-question';
  for (const [verdict, body, expected] of [
    ['NO-GO', thin, 'thin-question'],
    ['NO-GO', thin.replace('other', 'other  '), 'thin-question'],
    ['NO-GO', thin + '  \nNo diff supplied.', 'thin-question'],
    ['NO-GO', thin + '\nI cannot verify the reported finding: the diff is missing.', 'thin-question'],
    ['GO', thin],
    ['NO-GO', thin + '\nfinding: scripts/x.sh:3'],
    ['NO-GO', thin + '\n- finding: scripts/x.sh:3'],
    ['NO-GO', thin + '\n1. finding: scripts/x.sh:3'],
    ['NO-GO', thin + '  \n1. **Finding**: scripts/x.sh:3'],
    ['NO-GO', thin + '\n**Finding 1:** scripts/x.sh:3'],
    ['NO-GO', thin + '\ncause: thin-question'],
    ['NO-GO', thin + '\ncause: defect'],
    ['NO-GO', thin.replace('other', 'option-parsing')],
    ['NO-GO', thin + '\nclass: other'],
  ]) {
    writeFileSync(raw, result(`**${verdict}** for head \`${HEAD}\`.\n${body}`));
    const r = spawnSync(process.execPath, [join(HERE, 'judge-result.mjs'), 'parse', raw, HEAD, join(f.dir, 'evidence.md')], { encoding: 'utf8' });
    const parsed = JSON.parse(r.stdout);
    assert.equal(parsed.status, 'VERDICT');
    assert.equal(parsed.cause, expected, body);
  }
});

test('a finding keeps a thin-question reply blocking', () => {
  const f = fixture();
  const r = f.run(f.args, {
    STUB_OUT: result(`**NO-GO** for head \`${HEAD}\`.\nclass: other\nclass-reason: missing diff\ncause: thin-question\nfinding: scripts/x.sh:3`),
  });
  assert.equal(r.status, 0, r.art?.reason ?? r.stderr);
  const rec = readFileSync(r.art.verdict_path, 'utf8');
  assert.match(rec, /^finding: scripts\/x\.sh:3$/m);
  assert.doesNotMatch(rec, /^nogo-cause:/m);
});

test('the bridge signs both missing-material records and forwards both pins on a fresh GO', () => {
  const f = fixture();
  const pins = [];
  for (const judge of ['first', 'second']) {
    const r = f.run([...f.args, '--judge', judge], {
      STUB_OUT: result(`**NO-GO** for head \`${HEAD}\`.\nclass: other\nclass-reason: missing diff\ncause: thin-question`),
    });
    assert.equal(r.status, 0, r.art?.reason ?? r.stderr);
    const rec = readFileSync(r.art.verdict_path, 'utf8');
    assert.match(rec, /^nogo-cause: thin-question$/m);
    pins.push(`q${f.pr}/${judge}:${createHash('sha256').update(rec).digest('hex')}`);
  }
  const r = f.run(['--qid', 'full', ...f.args.slice(2), '--supersedes', pins[0], '--supersedes', pins[1]], {
    STUB_OUT: result(go(HEAD, `Checked the full diff missing from q${f.pr} and found no defect.`)),
  });
  assert.equal(r.status, 0, r.art?.reason ?? r.stderr);
  assert.deepEqual(readFileSync(r.art.verdict_path, 'utf8').match(/^supersedes: .*$/gm), pins.map((pin) => `supersedes: ${pin}`));
});

for (const spec of PROVIDERS) {
  test(`${spec.kind}: --model ${spec.model} records the same signed GO as the claude lane with no claude call and no Anthropic key`, () => withProvider(spec, {}, async (p) => {
    assert.equal(p.env.ANTHROPIC_API_KEY, '');
    const r = await p.run();
    assert.equal(r.status, 0, r.stderr);
    assert.equal(r.art.status, 'RECORDED');
    assert.equal(r.art.verdict, 'GO');
    assert.equal(r.art.head, HEAD);
    assert.equal(r.art.model, spec.model);
    assert.equal(r.art.cost_usd, spec.cost);
    assert.match(r.art.excerpt, /Ruling: sound/);
    const rec = readFileSync(r.art.verdict_path, 'utf8');
    assert.match(rec, /^\*\*GO\*\* for head `a{40}`\.$/m);
    assert.match(rec, /^pr: \d+$/m);
    assert.match(rec, /^mac: [0-9a-f]{64}$/m);
    assert.match(rec, new RegExp(`^model: ${spec.model}$`, 'm'));
    assert.equal(p.called(), false, 'the claude stub ran');
    assert.equal(p.requests.length, 1);
    assert.equal(p.requests[0].url, spec.path);
    assert.ok(spec.bearer(p.requests[0].headers), 'the call carried its own key');
    const sent = spec.prompt(p.requests[0].body);
    assert.match(sent, /Is the change in scripts\/x\.sh sound\?/);
    assert.match(sent, /You have no tools/);
    assert.match(sent, /rule NO-GO with class other/);
    assert.match(sent, /cause: thin-question/);
    assert.match(sent, /finding:/);
    assert.doesNotMatch(sent, /Read, Glob and Grep/);
    assert.match(sent, /class-reason: <why>/);
    assert.match(sent, /CEILINGS: withheld/);
    const jobs = Object.values(p.ledger().accounts.A.jobs);
    assert.equal(jobs.length, 1);
    assert.equal(jobs[0].status, 'settled');
    assert.equal(jobs[0].actual_usd, spec.cost);
    assert.ok(!JSON.stringify(r.art).includes(spec.key));
  }));

  test(`${spec.kind}: a NO-GO for missing material, class other with its class-reason, is recorded`, () => withProvider(spec, {
    responder: () => [200, spec.answer(`**NO-GO** for head \`${HEAD}\`.\n\nclass: other\nclass-reason: the message holds no diff to check\n\nThe question names scripts/x.sh but shows none of it.`)] }, async (p) => {
    const r = await p.run();
    assert.equal(r.status, 0, r.stderr);
    assert.equal(r.art.status, 'RECORDED');
    assert.equal(r.art.verdict, 'NO-GO');
    assert.match(readFileSync(r.art.verdict_path, 'utf8'), /^class-reason: the message holds no diff to check$/m);
  }));

  test(`${spec.kind}: a verdict naming another head is STALE and nothing is written to the verdict store`, () => withProvider(spec, { responder: () => [200, spec.answer(go(OLD))] }, async (p) => {
    const r = await p.run();
    assert.equal(r.status, 3);
    assert.equal(r.art.status, 'STALE');
    assert.equal(r.art.verdict_path, null);
    assert.equal(existsSync(join(p.root, 'tuser')), false);
  }));

  test(`${spec.kind}: a refused launch never falls back to the subscription, even with HIMMEL_API_FALLBACK=on`, () => withProvider(spec, {}, async (p) => {
    const r = await p.run(p.args, { HIMMEL_API_LANE: '', HIMMEL_API_FALLBACK: 'on', HIMMEL_API_CHAIN: 'A,sub' });
    assert.equal(r.status, 3, r.stderr);
    assert.equal(r.art.status, 'REFUSED');
    assert.match(r.art.reason, /api lane is OFF/);
    assert.equal(p.called(), false, 'the subscription ran');
    assert.equal(p.requests.length, 0);
    assert.equal(r.art.verdict_path, null);
  }));

  test(`${spec.kind}: a budget over the account cap or too small for the prompt is REFUSED before any request`, async () => {
    await withProvider(spec, { cap: '0.050000' }, async (p) => {
      const r = await p.run();
      assert.equal(r.status, 3, r.stderr);
      assert.equal(r.art.status, 'REFUSED');
      assert.match(r.art.reason, /ledger/);
      assert.equal(p.requests.length, 0);
      assert.equal(r.art.verdict_path, null);
    });
    await withProvider(spec, {}, async (p) => {
      const r = await p.run(p.args.map((a) => (a === '0.10' ? '0.00001' : a)));
      assert.equal(r.status, 3, r.stderr);
      assert.equal(r.art.status, 'REFUSED');
      assert.match(r.art.reason, /budget too small/);
      assert.equal(p.requests.length, 0);
    });
  });

  test(`${spec.kind}: a call past its timeout is TIMEOUT, records no verdict and leaves its reservation marked unknown`, () => withProvider(spec, { hold: true }, async (p) => {
    const r = await p.run([...p.args, '--timeout', '2']);
    assert.equal(r.status, 3, r.stderr);
    assert.equal(r.art.status, 'TIMEOUT');
    assert.equal(r.art.verdict_path, null);
    const jobs = Object.values(p.ledger().accounts.A.jobs);
    assert.equal(jobs.length, 1);
    assert.equal(jobs[0].status, 'unknown');
  }));

  test(`${spec.kind}: a provider error that echoes the key is redacted in the artifact and the error file`, () => withProvider(spec, {
    responder: () => [500, { error: { message: `upstream rejected ${spec.key} and ${spec.other}` } }] }, async (p) => {
    const r = await p.run();
    assert.equal(r.status, 3, r.stderr);
    assert.equal(r.art.status, 'ERROR');
    assert.equal(r.art.verdict_path, null);
    const err = readFileSync(p.workErr(r), 'utf8');
    assert.match(err, /\[redacted\]/);
    for (const text of [err, JSON.stringify(r.art), r.stderr, r.stdout]) {
      assert.ok(!text.includes(spec.key), 'the key reached an output');
      assert.ok(!text.includes(spec.other), 'a key-shaped token reached an output');
    }
  }));
}

test('an unknown provider, or a model outside the judgment tier of a known one, is refused before any call', () => {
  const f = fixture();
  const swap = (val) => f.args.map((a, i) => (f.args[i - 1] === '--model' ? val : a));
  for (const model of ['grok-4', 'mistral-large', 'gpt-5-mini', 'gpt-6-luna', 'gemini-3.1-flash-lite', 'gemini-3.8-flash', 'gpt-6.2-sol/x', 'GPT-6.2-sol']) {
    const r = f.run(swap(model));
    assert.equal(r.status, 2, `${model}: ${r.stderr}`);
  }
  assert.equal(f.called(), false);
});

test('the 65536-byte packed prompt limit includes Claude instructions and ceilings', () => {
  const f = fixture();
  writeFileSync(f.p.q, 'x'.repeat(65535));
  const r = f.run();
  assert.equal(r.status, 2, r.stderr);
  assert.match(r.stderr, /packed prompt exceeds 65536/);
  assert.equal(f.called(), false);
});

test('judge packs at most 30720 bytes without a local commit and 65536 with tools', () =>
  withProvider(PROVIDERS[0], {}, async p => {
    const pinned = p.args.map(v => v === HEAD ? p.pin : v === '0.10' ? '0.50' : v);
    writeFileSync(p.p.q, 'é'.repeat(15000));
    const fallback = await p.run();
    assert.equal(fallback.status, 2);
    assert.match(fallback.stderr, /30720/);
    assert.equal(p.requests.length, 0);
    const tools = await p.run(pinned);
    assert.equal(tools.art?.status, 'STALE', tools.stderr);
    assert.deepEqual(p.requests[0].body.tools[0].functionDeclarations.map(t => t.name), ['Read', 'Glob', 'Grep']);
    assert.match(PROVIDERS[0].prompt(p.requests[0].body), /Read, Glob and Grep/);
    writeFileSync(p.p.q, 'x'.repeat(65535));
    assert.equal((await p.run(pinned)).status, 2);
    assert.equal(p.requests.length, 1);
  }));

const nogo = (head, body = 'class: shell-parsing\nfinding: scripts/x.sh:3 the parser drops it') => result(`**NO-GO** for head \`${head}\`.\n\n${body}\n`);
const withHead = (f, head, qid, ...more) => [...f.args.map((a) => (a === HEAD ? head : a === `q${f.pr}` ? qid : a)), ...more];
const HEADS = ['1', '2', '3', '4'].map((c) => c.repeat(40));
function seedNogos(f, count, body) {
  for (let i = 0; i < count; i++) {
    const r = f.run(withHead(f, HEADS[i], `n${i}`), { STUB_OUT: nogo(HEADS[i], body) });
    assert.equal(r.art.status, 'RECORDED', r.stderr + r.art?.reason);
  }
}

test('two NO-GOs on a file raise no alert; three stop the next call softly, before any spend', () => {
  const f = fixture();
  seedNogos(f, 2);
  const third = f.run(withHead(f, HEADS[2], 'n2'), { STUB_OUT: nogo(HEADS[2]) });
  assert.equal(third.art.status, 'RECORDED', third.stderr);
  assert.doesNotMatch(third.stderr, /JUDGE-REPEAT-ALERT/);
  rmSync(f.p.log);
  const stopped = f.run(withHead(f, HEADS[3], 'n3'), { STUB_OUT: result(go(HEADS[3])) });
  assert.equal(stopped.status, 2, stopped.stderr);
  assert.match(stopped.stderr, /JUDGE-REPEAT-ALERT.*file:scripts\/x\.sh \(3 heads\)/);
  assert.match(stopped.stderr, /class:shell-parsing/);
  assert.match(stopped.stderr, /--repeat-note/);
  assert.equal(f.called(), false);
});

test('a chief continuation note lets the repeating branch call on; the judge sees the repeat, not the note', () => {
  const f = fixture();
  seedNogos(f, 3);
  const r = f.run(withHead(f, HEADS[3], 'n3', '--repeat-note', 'cut the flag parser is going away'), { STUB_OUT: result(go(HEADS[3], 'repeat-ruling: cut drop the flag parser')) });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.art.status, 'RECORDED');
  const seen = readFileSync(f.p.env, 'utf8');
  assert.match(seen, /This branch is repeating: .*file:scripts\/x\.sh/);
  assert.match(seen, /Findings of earlier signed NO-GOs/);
  assert.match(seen, /repeat-ruling: \(simplify\|cut\|defer\)/);
  assert.doesNotMatch(seen, /flag parser is going away/);
});

test('a malformed --repeat-note is refused', () => {
  const f = fixture();
  for (const note of ['go on', 'continue', 'cut\nx']) {
    const r = f.run([...f.args, '--repeat-note', note]);
    assert.equal(r.status, 2, note);
    assert.match(r.stderr, /--repeat-note needs one line/);
  }
});

test('an unsigned or hand-edited NO-GO record does not count toward the alert', () => {
  const f = fixture();
  seedNogos(f, 3);
  const dir = join(f.root, 'tuser');
  const rec = readdirSync(dir, { recursive: true }).find((p) => /verdicts[/]n0[/].*\.md$/.test(p));
  writeFileSync(join(dir, rec), readFileSync(join(dir, rec), 'utf8').replace('drops it', 'keeps it'));
  const r = f.run(withHead(f, HEADS[3], 'n3'), { STUB_OUT: result(go(HEADS[3])) });
  assert.equal(r.status, 0, r.stderr);
});

test('the prompt carries the threat-model and accepted-residual rubric', () => {
  const f = fixture();
  f.run(f.args);
  const seen = readFileSync(f.p.env, 'utf8');
  assert.match(seen, /`threat-model:` block/);
  assert.match(seen, /accepted-residual:/);
  assert.match(seen, /never excuse a defect the change introduces/);
  assert.match(seen, /residual: <gap> no-ticket: <why>/);
});

test('a GO whose repeat-ruling: is copied from the question is UNRECORDED; the judge\'s own ruling records', () => {
  const f = fixture();
  writeFileSync(f.p.q, 'Rule on it. End with:\nrepeat-ruling: cut drop the second parser\n');
  const copied = f.run(f.args, { STUB_OUT: result(go(HEAD, 'repeat-ruling: cut drop the second parser')) });
  assert.equal(copied.art.status, 'UNRECORDED', copied.stderr);
  assert.match(copied.art.reason, /copied from the question/);
  const own = f.run(f.args, { STUB_OUT: result(go(HEAD, 'repeat-ruling: defer ticket the quoting case, the main path is sound')) });
  assert.equal(own.art.status, 'RECORDED', own.art.reason);
});

test('a thin-question NO-GO names how to re-ask at the same head, and that re-ask records a GO', () => {
  const f = fixture();
  const first = f.run(f.args, { STUB_OUT: nogo(HEAD, 'class: other\nclass-reason: the diff is missing\ncause: thin-question') });
  assert.equal(first.art.status, 'RECORDED', first.art.reason);
  const entry = /--supersedes (\S+)/.exec(first.stderr)?.[1];
  assert.match(entry ?? '', new RegExp(`^q${f.pr}/api-judge:[0-9a-f]{64}$`));
  const r = f.run(withHead(f, HEAD, 'again', '--supersedes', entry), { STUB_OUT: result(go(HEAD, `q${f.pr} asked for the diff; read it now.`)) });
  assert.equal(r.art.status, 'RECORDED', r.stderr + r.art?.reason);
  assert.match(readFileSync(f.p.env, 'utf8'), /This call supersedes earlier NO-GOs/);
});

test('three NO-GOs on one extensionless file raise the alert', () => {
  const f = fixture();
  seedNogos(f, 3, 'class: other\nclass-reason: build\nfinding: Makefile:3 the target is gone');
  const r = f.run(withHead(f, HEADS[3], 'n3'));
  assert.equal(r.status, 2, r.stderr);
  assert.match(r.stderr, /file:Makefile \(3 heads\)/);
});

test('a GO on a repeating branch without a valid repeat-ruling: line is UNRECORDED', () => {
  const f = fixture();
  seedNogos(f, 3);
  const args = withHead(f, HEADS[3], 'n3', '--repeat-note', 'cut the flag parser is going away');
  for (const line of ['all sound', 'repeat-ruling: continue as is', 'repeat-ruling: cut', 'repeat-ruling: cut \t\nseen','- repeat-ruling: cut drop the flag parser']) {
    const r = f.run(args, { STUB_OUT: result(go(HEADS[3], line)) });
    assert.equal(r.art.status, 'UNRECORDED', `${line}: ${r.stderr}`);
    assert.match(r.art.reason, /needs its own line repeat-ruling/);
  }
});

test('./ and // spellings of one path count as the same file', () => {
  const f = fixture();
  for (const [i, path] of ['scripts/x.sh', './scripts/x.sh', 'scripts//./x.sh'].entries()) {
    const body = `class: other\nclass-reason: build\nfinding: ${path}:3 the parser drops it`;
    const r = f.run(withHead(f, HEADS[i], `n${i}`), { STUB_OUT: nogo(HEADS[i], body) });
    assert.equal(r.art.status, 'RECORDED', r.stderr + r.art?.reason);
  }
  const stopped = f.run(withHead(f, HEADS[3], 'n3'));
  assert.equal(stopped.status, 2, stopped.stderr);
  assert.match(stopped.stderr, /file:scripts\/x\.sh \(3 heads\)/);
});
