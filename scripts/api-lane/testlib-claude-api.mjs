// Shared set-up for the claude-api*.test.mjs files: the launcher fixtures, a
// dummy key and a stub claude only: no provider call, no real credential.
// billed-exempt: every launcher run here uses a stub claude binary and a dummy key
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir, userInfo } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import supportedModels from '../lib/supported-models.cjs';
import { fixtureEntrypoint } from './station-fallback.test.mjs';

export const PROC = { skip: !existsSync('/proc/self/stat') && 'managed-fleet runtime needs /proc' };

export const HERE = dirname(fileURLToPath(import.meta.url));
export const LAUNCH = join(HERE, 'claude-api.sh');
export const STRIP = join(HERE, 'strip-env.sh');
export const MEASURE = join(HERE, 'measure-credit.sh');
export const STATE = join(HERE, '..', 'lib', 'api-credit-state.mjs');
export const guardAcceptedScratchDir = (prefix) => {
  try { const root = join(userInfo().homedir, 'himmel_tmp'); mkdirSync(root, { recursive: true, mode: 0o700 }); return mkdtempSync(join(root, `run.${prefix}`)); }
  catch { return mkdtempSync(join(tmpdir(), prefix)); }
};
export const T = guardAcceptedScratchDir('claude-api-');
process.on('exit', () => rmSync(T, { recursive: true, force: true }));
export const DUMMY = 'sk-ant-dummy-not-a-real-key-0000';

export const STUB = `#!/bin/bash
FB=""; [ -n "\${ANTHROPIC_API_KEY:-}" ] || FB=.fb
echo called >> "$STUB_LOG$FB"
if [ -n "\${STUB_SCRUB:-}" ]; then
  pwd -P >> "$STUB_LOG.cwd"
  for d in "$(git rev-parse --show-toplevel 2>/dev/null || pwd)" "$PWD"; do [ -e "$d/package.json" ] || : > "$d/package.json"; done
fi
[ -n "$FB" ] || echo "\${ANTHROPIC_API_KEY: -4}" >> "$STUB_LOG.keys"
if [ -n "\${STUB_STDIN:-}" ]; then
  cat > "$STUB_STDIN$FB"
  for p in "$TMPDIR"/claude-api-prompt.*; do [ -e "$p" ] && { stat -c %a "$p" 2>/dev/null || stat -f %Lp "$p"; } >> "$STUB_STDIN$FB.mode"; done
fi
if [ -n "$FB" ]; then env > "$STUB_ENV.fb.full"; printf '%s\\n' "$@" > "$STUB_ENV.fb.args"; fi
{ echo "key_present=$([ -n "\${ANTHROPIC_API_KEY:-}" ] && echo 1 || echo 0)"
  echo "base_url=\${ANTHROPIC_BASE_URL:-}"; echo "oauth=\${CLAUDE_CODE_OAUTH_TOKEN:-}"
  echo "use_bedrock=\${CLAUDE_CODE_USE_BEDROCK:-}"; echo "auth_token=\${ANTHROPIC_AUTH_TOKEN:-}"
  echo "lq_api=$(env | grep -c '^LQ_API_')"
  echo "key_tail=\${ANTHROPIC_API_KEY: -4}"; echo "lane_on=\${HIMMEL_API_LANE:-}"; echo "scrub=\${CLAUDE_CODE_SUBPROCESS_ENV_SCRUB:-}"; echo "cache_ttl=\${CLAUDE_CODE_PROMPT_CACHE_TTL:-}"
  echo "launch_markers=$(env | grep -c '^FLEET_LAUNCH_')"
  echo "session_markers=$(env | grep -E '^(CLAUDECODE|AI_AGENT|CLAUDE_PID|CLAUDE_EFFORT|CLAUDE_JOB_DIR|CLAUDE_CODE_[A-Z0-9_]*)=' | grep -vc '^CLAUDE_CODE_\\(SUBPROCESS_ENV_SCRUB\\|PROMPT_CACHE_TTL\\)=')"
  echo "org_keys=$(env | grep -c '^ANTHROPIC_ORG_[AB]_KEY=')"
  echo "proof_vars=$(env | grep -c '^HIMMEL_API_\\(PROOF\\|ALLOWANCE\\)')"
  echo "stub_pid=$$"; echo "ppid=$PPID"; echo "resv_pid=$(cat "$HIMMEL_FLEET_SLOTS/claude-api:\${HIMMEL_API_JOB_ID:-}/pid" 2>/dev/null)"
  echo "args=$*"; } > "$STUB_ENV$FB"
if [ -n "\${STUB_TOKENS:-}" ] && [ -z "$FB" ]; then
  sid=""; prev=""; for a in "$@"; do [ "$prev" = --session-id ] && sid="$a"; prev="$a"; done
  if [ -n "$sid" ]; then
    d="\${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects/stub"; mkdir -p "$d"
    printf '{"type":"assistant","timestamp":"%s","requestId":"req-1","message":{"id":"msg-1","model":"%s","usage":{"input_tokens":0,"output_tokens":%s}}}\\n' \\
      "$(date -u +%Y-%m-%dT%H:%M:%S.000Z)" "\${STUB_MODEL:-claude-opus-5-5}" "$STUB_TOKENS" > "$d/$sid.jsonl"
    printf '%s' "\${STUB_TAIL:-}" >> "$d/$sid.jsonl"
  fi
fi
[ -z "\${STUB_EARLY:-}" ] || printf '%s' "$STUB_OUT"
[ -z "\${STUB_READY:-}" ] || : > "$STUB_READY"
while [ -n "$FB" ] && [ -n "\${STUB_FB_HOLD:-}" ] && [ -e "$STUB_FB_HOLD" ]; do sleep 0.05; done
if [ -n "$FB" ]; then printf '%s' "\${STUB_FB_OUT:-$STUB_OUT}"; exit "\${STUB_FB_RC:-0}"; fi
[ -z "\${STUB_IGNORE_TERM:-}" ] || trap '' TERM
[ -z "\${STUB_CHILD:-}" ] || { sleep 300 & echo "child_pid=$!" >> "$STUB_ENV"; }
while [ -n "\${STUB_HOLD:-}" ] && [ -e "$STUB_HOLD" ]; do sleep 0.05; done
case ",\${STUB_DEAD_TAILS:-}," in *",\${ANTHROPIC_API_KEY: -4},"*) printf '%s' "$STUB_DEAD_OUT"; exit 1 ;; esac
printf '%s' "$STUB_OUT"
[ -z "\${STUB_DIE:-}" ] || kill -9 $$
[ -z "\${STUB_TERM:-}" ] || { ( sleep 0.05; kill -TERM "$PPID" ) </dev/null >/dev/null 2>&1 & kill -TERM $$; }
exit "\${STUB_RC:-0}"
`;

export const SESSION_ARGV0 = 'claude';

export const HIMMEL_REPO = dirname(dirname(dirname(fileURLToPath(import.meta.url))));
export const OTHER_REPO = join(T, 'luna');
mkdirSync(OTHER_REPO, { recursive: true });
spawnSync('git', ['init', '-q', OTHER_REPO]);

export const STATION_KINDS = ['judge', 'critic', 'eval'];

export function fixture() {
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
  const paths = { config: join(dir, 'config.json'), snapshot: join(dir, 'snapshot.json'), state,
    stub: join(dir, 'claude-stub'), log: join(dir, 'stub.log'), env: join(dir, 'stub.env'), ps: join(dir, 'ps'),
    alert: join(dir, 'alert-stub'), alertLog: join(dir, 'alert.log') };
  const save = () => {
    writeFileSync(paths.config, JSON.stringify(config));
    writeFileSync(paths.snapshot, JSON.stringify(snapshot));
  };
  save();
  writeFileSync(paths.stub, STUB, { mode: 0o700 });
  writeFileSync(paths.alert, `#!/bin/bash\n{ echo "type=$TG_NOTIFICATION_TYPE"; echo "msg=$TG_MESSAGE"; echo "repo=$TG_REPO_NAME"; echo "args=$*"; } >> '${paths.alertLog}'\nenv >> '${paths.alertLog}.env'\n[ -z "\${ALERT_TERM_PARENT:-}" ] || kill -TERM "$PPID"\nexit "\${ALERT_RC:-0}"\n`, { mode: 0o700 });
  writeFileSync(paths.ps, '#!/bin/bash\nexit 0\n', { mode: 0o700 });
  const ok = JSON.stringify({ type: 'result', is_error: false, total_cost_usd: 0.012345, result: 'hi' });
  const env = { PATH: process.env.PATH, HOME: dir, TMPDIR: dir,
    HIMMEL_API_CREDIT_CONFIG: paths.config, HIMMEL_API_CREDIT_SNAPSHOT: paths.snapshot,
    HIMMEL_API_CREDIT_STATE: state, HIMMEL_API_LANE: 'on', HIMMEL_API_ACCOUNT: 'A',
    HIMMEL_API_KEY_ID: 'key-a', ANTHROPIC_API_KEY: DUMMY, HIMMEL_API_CLAUDE_BIN: paths.stub,
    HIMMEL_API_JOB_ID: 'job-1', STUB_LOG: paths.log, STUB_ENV: paths.env, STUB_OUT: ok,
    HIMMEL_FLEET_CAP: '4', HIMMEL_POLICY_FOLLOWS_HOME: '1', HIMMEL_FLEET_SLOTS: join(dir, 'slots'), FLEET_PS_CMD: paths.ps, FLEET_PROC: dir,
    CADENCE_USAGE_LEDGER: join(dir, 'bank-ledger'), CADENCE_USAGE_SKIP_REFRESH: '1',
    CADENCE_USAGE_CACHE: join(dir, 'native-cache.json'),
    HIMMEL_API_FALLBACK: 'off', HIMMEL_API_ALERT_CMD: paths.alert, HIMMEL_API_ALERT_DIR: join(dir, 'alerts') };
  writeFileSync(env.CADENCE_USAGE_CACHE, JSON.stringify({ five_hour: { utilization: 100 }, seven_day: { utilization: 100 } }));
  const models = JSON.parse(readFileSync(join(HIMMEL_REPO, supportedModels.REPO_RELATIVE_PATH), 'utf8'));
  models.models.push({ id: 'm', family: 'fixture', line: 'fixture:m', version: null, status: 'current', priced: false });
  models.family_defaults.fixture = 'm';
  env.SUPPORTED_MODELS_FILE = join(dir, 'models-fixture.json');
  writeFileSync(env.SUPPORTED_MODELS_FILE, JSON.stringify(models));
  const good =['-p', 'say hi', '--model', 'claude-haiku-5-5', '--permission-mode', 'plan', '--max-budget-usd', '0.10'];
  const run = (args = good, extra = {}, opts = {}) => {
    const merged = { ...env, ...extra };
    const entrypoint = STATION_KINDS.includes(merged.HIMMEL_API_KIND) ? fixtureEntrypoint(dir, 'claude-api.sh') : LAUNCH;
    return spawnSync('bash', [entrypoint, ...args], {
      env: Object.fromEntries(Object.entries(merged).filter(([, v]) => v !== undefined)), encoding: 'utf8', cwd: HIMMEL_REPO, ...opts });
  };
  const status = (account = 'A') => {
    const r = spawnSync(process.execPath, [STATE, 'status'], { env: { ...env, HIMMEL_API_ACCOUNT: account }, encoding: 'utf8' });
    return JSON.parse(r.stdout);
  };
  const called = () => existsSync(paths.log);
  const record = () => readFileSync(join(dir, 'launches.jsonl'), 'utf8');
  return { dir, now, config, snapshot, paths, save, env, good, run, status, called, record };
}

export function managedFixture(f, active = false) {
  const doc = join(f.dir, 'TEST-1-N1-api.md');
  const manifest = join(f.dir, 'chief.fleet.json');
  writeFileSync(doc, '# API fixture\n');
  const writer = join(HIMMEL_REPO, 'scripts/handover/chief-kit/fleet-manifest.sh');
  for (const args of [['control', 'init', manifest, '--target', '2'],
    ['add', manifest, doc, '--lane', 'native', '--pending'],
    ...(active ? [['control', 'set', manifest, '--mode', 'active', '--expect-gen', '1']] : [])]) {
    const r = spawnSync('bash', [writer, ...args], { env: f.env, encoding: 'utf8' });
    assert.equal(r.status, 0, r.stderr);
  }
  return { WORKER_SESSION_DOC: doc, FLEET_LAUNCH_MANIFEST: manifest, CADENCE_USAGE_WORKER: 'TEST-1-N1-api' };
}

export function managedEvidence(f, name, extra = {}) {
  if (!process.env.FLEET_RUNTIME_EVIDENCE) return;
  mkdirSync(process.env.FLEET_RUNTIME_EVIDENCE, { recursive: true });
  const receiptPath = join(f.dir, '.himmel/launch-refusals.jsonl');
  writeFileSync(join(process.env.FLEET_RUNTIME_EVIDENCE, `${name}.json`), JSON.stringify({
    control: JSON.parse(readFileSync(join(f.dir, 'fleet-control.json'))),
    manifest: JSON.parse(readFileSync(join(f.dir, 'chief.fleet.json'))),
    receipts: existsSync(receiptPath) ? readFileSync(receiptPath, 'utf8') : '', ...extra,
  }, null, 2));
}

export const HUNG_MS = 300000;

export async function closeWithin(child, done, ms = 20000) {
  let timer;
  const code = await Promise.race([done, new Promise((r) => { timer = setTimeout(() => r('hung'), ms); })]);
  clearTimeout(timer);
  if (code === 'hung') {
    if (child.exitCode === null && child.signalCode === null) killTree(child.pid);
    child.stderr?.destroy();
    await done;
  }
  return code;
}

export function killTree(pid) {
  const found = spawnSync('pgrep', ['-P', String(pid)], { encoding: 'utf8' }).stdout ?? '';
  for (const kid of found.split('\n').filter(Boolean)) killTree(Number(kid));
  try { process.kill(pid, 'SIGKILL'); } catch {}
}

export async function readyOrExit(child, ready, ms = HUNG_MS) {
  const until = Date.now() + ms;
  while (!ready() && child.exitCode === null && child.signalCode === null && Date.now() < until) await new Promise(r => setTimeout(r, 20));
}

export async function termMidCall(f, managed, extra = {}) {
  const hold = join(f.dir, 'call-hold');
  writeFileSync(hold, '');
  const child = spawn('bash', [LAUNCH, ...f.good], { env: { ...f.env, ...managed, ...extra, STUB_HOLD: hold }, stdio: 'ignore' });
  const done = new Promise(r => child.on('close', r));
  try {
    const up = extra.STUB_CHILD ? /^child_pid=\d+$/m : /^args=/m;
    const ready = () => existsSync(f.paths.env) && up.test(readFileSync(f.paths.env, 'utf8'));
    await readyOrExit(child, ready);
    assert.ok(ready(), 'the call started after commitment');
    assert.deepEqual(Object.values(controlOf(f).attempts).map(a => a.phase), ['committed'], 'the attempt is committed while the call runs');
    const seen = readFileSync(f.paths.env, 'utf8');
    child.kill('SIGTERM');
    const code = await closeWithin(child, done, HUNG_MS);
    return { code, stub: Number(/^stub_pid=(\d+)$/m.exec(seen)[1]), sub: Number(/^child_pid=(\d+)$/m.exec(seen)?.[1] ?? 0) };
  } finally {
    rmSync(hold, { force: true });
    if (child.exitCode === null && child.signalCode === null) killTree(child.pid);
  }
}
export const controlOf = (f) => JSON.parse(readFileSync(join(f.dir, 'fleet-control.json')));
export const slotsOf = (f) => readdirSync(f.env.HIMMEL_FLEET_SLOTS).filter(n => !n.startsWith('.'));
export const receiptsOf = (f) => readFileSync(join(f.dir, '.himmel/launch-refusals.jsonl'), 'utf8').trim().split('\n').map(JSON.parse);
export function pausedAck(f, managed) {
  const writer = join(HIMMEL_REPO, 'scripts/handover/chief-kit/fleet-manifest.sh');
  const pause = spawnSync('bash', [writer, 'control', 'set', managed.FLEET_LAUNCH_MANIFEST, '--mode', 'paused', '--expect-gen', '2'], { env: f.env, encoding: 'utf8' });
  assert.equal(pause.status, 0, pause.stderr);
  const ack = spawnSync('bash', [writer, 'control', 'ack', managed.FLEET_LAUNCH_MANIFEST], { env: f.env, encoding: 'utf8' });
  assert.equal(ack.status, 0, ack.stderr);
  return JSON.parse(ack.stdout);
}

export const FB_ON = { HIMMEL_API_FALLBACK: 'on' };
export const FB_OK = JSON.stringify({ type: 'result', is_error: false, total_cost_usd: 0.5, result: 'from-sub' });
export const CREDIT_LOW = JSON.stringify({ type: 'result', is_error: true, result: 'Credit balance is too low to access the API' });
export const CALL_FAIL = JSON.stringify({ type: 'result', is_error: true, subtype: 'error_during_execution', result: 'boom' });
export const alerts = (f) => (existsSync(f.paths.alertLog) ? readFileSync(f.paths.alertLog, 'utf8') : '')
  .split('\n').filter((l) => l.startsWith('type='));
export const alertText = (f) => (existsSync(f.paths.alertLog) ? readFileSync(f.paths.alertLog, 'utf8') : '');
export const fbCalls = (f) => (existsSync(`${f.paths.log}.fb`) ? readFileSync(`${f.paths.log}.fb`, 'utf8').trim().split('\n').length : 0);
export const fbArgs = (f) => readFileSync(`${f.paths.env}.fb.args`, 'utf8').trim().split('\n');
export const rows = (f) => (existsSync(join(f.dir, 'launches.jsonl')) ? f.record().trim().split('\n').map((l) => JSON.parse(l)) : []);
export function native(f, util) {
  writeFileSync(join(f.dir, '.claude.json'), JSON.stringify({ oauthAccount: { accountUuid: 'u-test' } }));
  writeFileSync(f.env.CADENCE_USAGE_CACHE, JSON.stringify({ account: createHash('sha256').update('u-test').digest('hex').slice(0, 16),
    primaries_refreshed_at: Math.floor(Date.now() / 1000), five_hour: { utilization: util }, seven_day: { utilization: util } }));
}
export function keyNowhere(f, r) {
  assert.ok(!r.stdout.includes(DUMMY) && !r.stderr.includes(DUMMY), 'key in launcher output');
  const walk = (d) => readdirSync(d, { withFileTypes: true }).flatMap((e) => (e.isDirectory() ? walk(join(d, e.name)) : e.isSymbolicLink() ? [] : [join(d, e.name)]));
  for (const p of walk(f.dir)) assert.ok(!readFileSync(p, 'utf8').includes(DUMMY), `key in ${p}`);
}

export const BUDGET_CAP = JSON.stringify({ type: 'result', is_error: true, subtype: 'error_max_budget_usd', result: 'budget' });
export const BRIDGES_TOP = guardAcceptedScratchDir('claude-api-bridges-');
export const BRIDGES = join(BRIDGES_TOP, '.claude', 'worktrees', 'bridges');
mkdirSync(BRIDGES, { recursive: true });
process.on('exit', () => rmSync(BRIDGES_TOP, { recursive: true, force: true }));
export const chiefBridge = (f, names) => {
  const root = mkdtempSync(join(BRIDGES, 'bridge-'));
  mkdirSync(join(root, 'consoles'), { recursive: true });
  for (const n of names) {
    writeFileSync(join(root, 'consoles', `${n}.t3.json`), JSON.stringify({ thread: `thread:mcp:${n}` }));
  }
  f.env.MERGE_BLOCK_ALERT_T3_SEND = join(root, 't3-send');
  writeFileSync(f.env.MERGE_BLOCK_ALERT_T3_SEND, `#!/bin/bash\n[ -z "$ANTHROPIC_API_KEY" ] || exit 1\n[ -z "\${T3_SEND_RC:-}" ] || exit "$T3_SEND_RC"\ncat >> '${root}'/sent-"\${3##*:}"\n`, { mode: 0o700 });
  return root;
};
export const sentText = (root, name) => (existsSync(join(root, `sent-${name}`)) ? readFileSync(join(root, `sent-${name}`), 'utf8') : '');
export const retire = (root, name) => writeFileSync(join(root, 'consoles', 'retired-chiefs.json'), JSON.stringify([`thread:mcp:${name}`]));

export function routeFixture(access, dotenv) {
  const f = fixture();
  const bin = join(f.dir, 'bin');
  mkdirSync(bin);
  const sent = join(f.dir, 'sent.log');
  writeFileSync(join(bin, 'bun'), `#!/bin/bash\n{ echo "args=$*"; } >> '${sent}'\nexit "\${BUN_RC:-0}"\n`, { mode: 0o700 });
  if (access !== undefined) {
    mkdirSync(join(f.dir, '.claude', 'channels', 'telegram'), { recursive: true });
    writeFileSync(join(f.dir, '.claude', 'channels', 'telegram', 'access.json'), JSON.stringify(access));
  }
  if (dotenv !== undefined) writeFileSync(join(f.dir, '.env'), dotenv);
  const go = (extra = {}) => f.run(f.good, { HIMMEL_API_KIND: 'eval', HIMMEL_API_ACCOUNT: 'E', HIMMEL_API_ALERT_CMD: undefined,
    PATH: `${bin}:${process.env.PATH}`, ...extra });
  const sends = () => (existsSync(sent) ? readFileSync(sent, 'utf8') : '');
  const stamps = () => readdirSync(join(f.dir, 'alerts')).filter((n) => !n.endsWith('.jsonl'));
  const undelivered = () => {
    const p = join(f.dir, 'alerts', 'undelivered.jsonl');
    return existsSync(p) ? readFileSync(p, 'utf8').trim().split('\n').map((l) => JSON.parse(l)) : [];
  };
  return { f, go, sends, stamps, undelivered };
}

export const STDIN_ONLY = ['-p', '--model', 'claude-haiku-5-5', '--permission-mode', 'plan', '--max-budget-usd', '0.10'];
export const PROMPT = 'the-secret-prompt-bytes\nsecond line\n';
export const promptFiles = (f) => readdirSync(f.dir).filter((n) => n.startsWith('claude-api-prompt.'));
export const seenStdin = (f, fb = '') => readFileSync(join(f.dir, `stdin.seen${fb}`), 'utf8');
export const seenModes = (f, fb = '') => readFileSync(join(f.dir, `stdin.seen${fb}.mode`), 'utf8').trim().split('\n');
export const withStdin = (f) => ({ ...FB_ON, STUB_STDIN: join(f.dir, 'stdin.seen') });
export function promptNowhere(f, r) {
  assert.ok(!r.stdout.includes('the-secret-prompt') && !r.stderr.includes('the-secret-prompt'), 'prompt in launcher output');
  const walk = (d) => readdirSync(d, { withFileTypes: true }).flatMap((e) => (e.isDirectory() ? walk(join(d, e.name)) : e.isSymbolicLink() ? [] : [join(d, e.name)]));
  for (const p of walk(f.dir)) if (!p.includes('stdin.seen')) assert.ok(!readFileSync(p, 'utf8').includes('the-secret-prompt'), `prompt in ${p}`);
}

export const KEY_A = 'sk-ant-dummy-account-a-key-AAAA';
export const KEY_B = 'sk-ant-dummy-account-b-key-BBBB';
export function keyFiles(f, mode = 0o600) {
  writeFileSync(join(f.dir, 'key-A.env'), `ANTHROPIC_API_KEY=${KEY_A}\n`, { mode });
  writeFileSync(join(f.dir, 'key-B.env'), `ANTHROPIC_API_KEY=${KEY_B}\n`, { mode });
  chmodSync(join(f.dir, 'key-A.env'), mode); chmodSync(join(f.dir, 'key-B.env'), mode);
  const env = { ...f.env };
  delete env.ANTHROPIC_API_KEY; delete env.HIMMEL_API_KEY_ID;
  return env;
}
export const launch = (env, extra = {}) => {
  const entrypoint = STATION_KINDS.includes(extra.HIMMEL_API_KIND) ? fixtureEntrypoint(env.HOME, 'claude-api.sh') : LAUNCH;
  return spawnSync('bash', [entrypoint, '-p', 'say hi', '--model', 'claude-haiku-5-5',
    '--permission-mode', 'plan', '--max-budget-usd', '0.10'], { env: { ...env, ...extra }, encoding: 'utf8', cwd: HIMMEL_REPO });
};

export function ledgerAtCap(f) {
  const accounts = {};
  for (const [name, cap] of [['A', '1.00'], ['B', '2.00']]) {
    accounts[name] = { organization_id: f.config.accounts[name].organization_id, cycle_id: f.config.accounts[name].cycle_id,
      discrepancy: false, jobs: { 'spent-1': { status: 'settled', maximum_usd: cap, actual_usd: cap } } };
  }
  writeFileSync(f.paths.state, JSON.stringify({ version: 1, accounts }));
}

export const DEAD = JSON.stringify({ type: 'result', is_error: true, result: 'API Error: 400 Your credit balance is too low to access the Anthropic API.' });
export const keysUsed = (f) => (existsSync(`${f.paths.log}.keys`) ? readFileSync(`${f.paths.log}.keys`, 'utf8').trim().split('\n') : []);
export const exhaustedAt = (f, a) => JSON.parse(readFileSync(f.paths.state, 'utf8')).accounts[a]?.exhausted_at;

export const EVAL_GRANT = { HIMMEL_API_KIND: 'eval', HIMMEL_API_TOOLS: 'Read,Edit,Write,Glob,Grep,Bash' };
export const REFUSED_FIRST = JSON.stringify({ type: 'result', subtype: 'success', is_error: true, num_turns: 1, total_cost_usd: 0,
  usage: { input_tokens: 0, output_tokens: 0 }, permission_denials: [], api_error_status: 400, api_error_type: 'invalid_request_error',
  result: 'Credit balance is too low', duration_ms: 379 });
export const REFUSED_LATE = JSON.stringify({ type: 'result', subtype: 'success', is_error: true, num_turns: 3, total_cost_usd: 0.03,
  usage: { input_tokens: 900, output_tokens: 80 }, permission_denials: [], api_error_status: 400, api_error_type: 'invalid_request_error',
  result: 'Credit balance is too low', duration_ms: 9000 });
export function fourAccounts(f) {
  const env = keyFiles(f);
  ['C', 'D'].forEach((l, i) => {
    const lower = l.toLowerCase();
    f.config.accounts[l] = { organization_id: `org-${lower}`, cycle_id: `cycle-${lower}`, cap_usd: '2.00', key_id: `key-${lower}`, reset_at: '2099-01-01T00:00:00Z' };
    f.snapshot.accounts[l] = { ...f.snapshot.accounts.A, organization_id: `org-${lower}`, cycle_id: `cycle-${lower}`, expires_at: f.now + 7200 + i * 3600 };
    writeFileSync(join(f.dir, `key-${l}.env`), `ANTHROPIC_API_KEY=sk-ant-dummy-account-${lower}-key-${l.repeat(4)}\n`, { mode: 0o600 });
  });
  f.save();
  return env;
}

export const USAGE_OUT = JSON.stringify({ type: 'result', is_error: false, total_cost_usd: 0.004, result: 'ok',
  usage: { input_tokens: 12, cache_creation_input_tokens: 3000, cache_read_input_tokens: 9000 } });

export const usageRow = (ts, kind, ttl, i, c, r, model = 'm', org = 'o') => JSON.stringify({ ts, kind, model, organization_id: org, cache_ttl: ttl, input_tokens: i, cache_creation_tokens: c, cache_read_tokens: r });

export const alive = (pid) => { try { process.kill(pid, 0); return true; } catch { return false; } };

export const KEY_C = 'sk-ant-dummy-account-c-key-CCCC';
export function withC(f, mode = 0o600) {
  f.config.accounts.C = { organization_id: 'org-c', cycle_id: 'cycle-c', cap_usd: '200.00', key_id: 'key-c', reset_at: '2099-01-01T00:00:00Z' };
  f.snapshot.accounts.C = { ...f.snapshot.accounts.A, organization_id: 'org-c', cycle_id: 'cycle-c', grant_usd: '200.00', remaining_usd: '200.00' };
  f.save();
  const env = keyFiles(f, mode);
  writeFileSync(join(f.dir, 'key-C.env'), `ANTHROPIC_API_KEY=${KEY_C}\n`, { mode });
  chmodSync(join(f.dir, 'key-C.env'), mode);
  return env;
}

export const KEY_D_FIFTH_FROM_END_NEVER_PRINTED = 'sk-ant-dummy-account-d-key-0000^Dk4w';
export function withD(f, mode = 0o600) {
  f.config.accounts.D = { organization_id: 'org-d', cycle_id: 'cycle-d', cap_usd: '50.00', key_id: 'key-d', reset_at: '2099-01-01T00:00:00Z' };
  f.snapshot.accounts.D = { ...f.snapshot.accounts.A, organization_id: 'org-d', cycle_id: 'cycle-d', grant_usd: '50.00', remaining_usd: '50.00' };
  f.save();
  const env = keyFiles(f, mode);
  writeFileSync(join(f.dir, 'key-D.env'), `ANTHROPIC_API_KEY=${KEY_D_FIFTH_FROM_END_NEVER_PRINTED}\n`, { mode });
  chmodSync(join(f.dir, 'key-D.env'), mode);
  return env;
}
export const noKeyLeak = (texts) => {
  for (const text of texts) {
    assert.ok(!text.includes('^'), 'the 5th character from the end of the key leaked');
    assert.ok(!text.includes(KEY_D_FIFTH_FROM_END_NEVER_PRINTED.slice(0, -4)), 'the head of the key leaked');
  }
};

export const putRoles = (f, roles) => writeFileSync(join(f.dir, 'roles.json'), typeof roles === 'string' ? roles : JSON.stringify({ version: 1, roles }));
export const usedKey = (f) => readFileSync(f.paths.env, 'utf8').match(/^key_tail=(.*)$/m)[1];
export const policyLines = (f) => {
  const p = join(f.env.HIMMEL_API_ALERT_DIR, 'policy-refusals.jsonl');
  return existsSync(p) ? readFileSync(p, 'utf8').trim().split('\n') : [];
};
export const commonDirOf = (cwd) => spawnSync('git', ['-C', cwd, 'rev-parse', '--path-format=absolute', '--git-common-dir'], { encoding: 'utf8' }).stdout.trim();

export function graphAlerts(f) {
  const dedupe = join(f.dir, 'dedupe'), sent = join(f.dir, 'graph-sent.log'), send = join(f.dir, 'graph-send');
  writeFileSync(send, `#!/bin/bash\nprintf '%s\\n' "$1" >> '${sent}'\n`, { mode: 0o700 });
  return {
    env: { CADENCE_ALERT_SEND_CMD: send, CADENCE_ALERT_DEDUPE_DIR: dedupe, CADENCE_ALERT_FILE: join(f.dir, 'cadence-alerts.log'),
      CADENCE_ALERT_SEND_FAILED_MARK: join(f.dir, 'send-failed') },
    sentinels: (l = 'A') => (existsSync(dedupe) ? readdirSync(dedupe).filter((n) => n.startsWith(`graph-key-${l}.`)) : []),
    plant: (l = 'A') => { mkdirSync(dedupe, { recursive: true }); writeFileSync(join(dedupe, `graph-key-${l}.planted`), ''); },
    messages: () => (existsSync(sent) ? readFileSync(sent, 'utf8').trim().split('\n') : []),
  };
}
export const INVALID = JSON.stringify({ type: 'result', is_error: true, result: 'Invalid API key · Fix external API key' });
export const TOO_LOW = JSON.stringify({ type: 'result', is_error: true, result: 'API Error: 400 Your credit balance is too low to access the Anthropic API.' });
export const keyMark = (f, l = 'A') => (existsSync(f.paths.state) ? JSON.parse(readFileSync(f.paths.state, 'utf8')).accounts?.[l]?.key_rejected_at : undefined);

export const markAt = (f, at) => {
  spawnSync(process.execPath, [STATE, 'exhausted'], { env: f.env, encoding: 'utf8' });
  const ledger = JSON.parse(readFileSync(f.paths.state, 'utf8'));
  ledger.accounts.A.exhausted_at = at;
  writeFileSync(f.paths.state, JSON.stringify(ledger));
};

export function shadowPreflight(f, body) {
  const root = join(f.dir, 'shadow');
  mkdirSync(join(root, 'scripts', 'lib'), { recursive: true });
  for (const e of readdirSync(HIMMEL_REPO)) if (e !== 'scripts') symlinkSync(join(HIMMEL_REPO, e), join(root, e));
  for (const e of readdirSync(join(HIMMEL_REPO, 'scripts'))) if (e !== 'lib') symlinkSync(join(HIMMEL_REPO, 'scripts', e), join(root, 'scripts', e));
  for (const e of readdirSync(join(HIMMEL_REPO, 'scripts', 'lib'))) if (e !== 'usage-preflight.sh') symlinkSync(join(HIMMEL_REPO, 'scripts', 'lib', e), join(root, 'scripts', 'lib', e));
  writeFileSync(join(root, 'scripts', 'lib', 'usage-preflight.sh'), `#!/bin/bash\n${body}\n`, { mode: 0o700 });
  const env = { ...f.env, NODE_OPTIONS: '--preserve-symlinks-main' };
  return () => spawnSync('bash', [join(root, 'scripts', 'api-lane', 'claude-api.sh'), ...f.good], { env, encoding: 'utf8', cwd: HIMMEL_REPO });
}

export const INVALID_KEY = JSON.stringify({ type: 'result', is_error: true, result: 'API Error: 401 Invalid API key' });

export function scrubCheckout(f) {
  const co = join(f.dir, 'checkout');
  mkdirSync(join(co, 'sub'), { recursive: true });
  assert.equal(spawnSync('git', ['init', '-q', co]).status, 0);
  return co;
}
export const scrubCwds = (f) => readFileSync(`${f.paths.log}.cwd`, 'utf8').trim().split('\n');

export const probeAsk = (model, usd) => ['-p', 'hi', '--model', model, '--permission-mode', 'dontAsk', '--max-budget-usd', usd, '--output-format', 'json'];

export const PV = 'v1.1.3';
export const chainOf = (n, salt = '') => Array.from({ length: n }, (_, i) => createHash('sha256').update(`${salt}${i + 1}`).digest('hex'));
export const VALID_READ = { state: 'valid', usd: '10.000000', proofs: ['ACME-1'], base_id: 'O-R1-0001', topups: [], anchor: { rows: 2, last: 'O-R1-0002', chain: chainOf(2) }, seam_moved: true };
export function proofFixture(read = VALID_READ, { seed = true, tag = `${PV}:ACME-1` } = {}) {
  const f = fixture();
  writeFileSync(join(f.dir, 'key-A.env'), `ANTHROPIC_API_KEY=${DUMMY}\n`, { mode: 0o600 });
  const reader = join(f.dir, 'reader-stub');
  writeFileSync(reader, '#!/bin/bash\necho "$*" >> "$READER_LOG"\nprintf \'%s\' "$READER_JSON"\n', { mode: 0o700 });
  const proofEnv = { ANTHROPIC_API_KEY: undefined, HIMMEL_API_PROOF: tag, HIMMEL_API_ALLOWANCE_READER: reader,
    READER_LOG: join(f.dir, 'reader.log'), READER_JSON: typeof read === 'string' ? read : JSON.stringify(read) };
  if (seed) {
    const r = spawnSync(process.execPath, [STATE, 'proof-anchor', '--version', PV, '--rows', '2', '--last', 'O-R1-0002', '--chain', chainOf(2).join(',')], { env: f.env, encoding: 'utf8' });
    assert.equal(JSON.parse(r.stdout).verdict, 'PROCEED', r.stdout);
  }
  const run = (extra = {}, args = f.good) => f.run(args, { ...proofEnv, ...extra });
  const nothingHappened = () => {
    assert.equal(f.called(), false);
    assert.equal(existsSync(`${f.paths.log}.fb`), false);
    assert.equal(existsSync(f.paths.alertLog), false);
    assert.equal(existsSync(join(f.dir, 'alerts')), false);
    assert.equal(existsSync(join(f.dir, 'launches.jsonl')), false);
  };
  const jobs = () => Object.keys(JSON.parse(readFileSync(f.paths.state, 'utf8')).accounts?.A?.jobs ?? {});
  return { ...f, proofEnv, run, nothingHappened, jobs };
}

export const REAL_STATE = join(userInfo().homedir, '.himmel/state/api-credit');
export const needsOwnHome = (process.env.HIMMEL_ISOLATED_VM !== '1' || existsSync(REAL_STATE)) && 'needs the isolated VM account with no default roster state';
