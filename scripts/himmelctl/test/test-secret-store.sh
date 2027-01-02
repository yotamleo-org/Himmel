#!/usr/bin/env bash
# test-secret-store.sh: secret-store.js writes one secret to its 0600 store in-process, detects it without returning the value, and validates without echoing.
set -uo pipefail

root="$(git rev-parse --show-toplevel)"
node_bin="${NODE:-node}"

export HIMMEL_SECRETS_KEYRING=off
SS_ROOT="$root" "$node_bin" - <<'NODE'
'use strict';
const fs = require('fs');
const os = require('os');
const path = require('path');
const crypto = require('crypto');
const { spawnSync } = require('child_process');

const root = process.env.SS_ROOT;
const lib = path.join(root, 'scripts/himmelctl/lib');
let fails = 0;
function pass(n) { console.log('PASS - ' + n); }
function fail(n, why) { fails++; console.log('FAIL - ' + n + (why ? ': ' + why : '')); }
function row(n, fn) { try { fn(); pass(n); } catch (e) { fail(n, e && e.message); } }
function eq(a, b, m) { if (a !== b) throw new Error((m || 'eq') + ': got ' + JSON.stringify(a) + ' want ' + JSON.stringify(b)); }
function ok(c, m) { if (!c) throw new Error(m || 'assertion failed'); }
const fake = () => crypto.randomBytes(18).toString('hex');

let store;
try { store = require(path.join(lib, 'secret-store.js')); } catch (e) { fail('secret-store.js loads', e.message); console.log('1 failure'); process.exit(1); }
const redact = require(path.join(lib, 'redact.js'));
const manifest = require(path.join(lib, 'secrets-manifest.json'));

const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'ss-test.'));
process.on('exit', () => { try { fs.rmSync(tmp, { recursive: true, force: true }); } catch {} });
let n = 0;
function mk() {
  const base = path.join(tmp, 'c' + (n++));
  const home = path.join(base, 'home'), himmelRoot = path.join(base, 'himmel'), projectRoot = path.join(base, 'proj');
  for (const d of [home, himmelRoot, projectRoot]) { fs.mkdirSync(d, { recursive: true }); fs.chmodSync(d, 0o700); }
  return { home, himmelRoot, projectRoot, env: {} };
}
const modeOf = (f) => (fs.statSync(f).mode & 0o777).toString(8);

row('a manifest: every entry has collect/validate/store; Jira keys present with their stores', () => {
  for (const s of manifest.secrets) {
    ok(['file', 'card'].includes(s.collect), s.name + ' collect');
    ok(typeof s.validate === 'string' && s.validate, s.name + ' validate');
    ok(typeof s.store === 'string' && s.store, s.name + ' store');
  }
  const by = Object.fromEntries(manifest.secrets.map((s) => [s.name, s]));
  for (const k of ['JIRA_BASE_URL', 'JIRA_API_TOKEN']) eq(by[k].store, 'himmel-env', k + ' store');
  for (const k of ['JIRA_EMAIL', 'JIRA_PROJECT_KEY']) eq(by[k], undefined, k + ' is a himmel.conf setting, not a manifest secret');
  eq(by.TELEGRAM_BOT_TOKEN.store, 'bridge-env', 'telegram store');
  eq(by.GEMINI_API_KEY.collect, 'card');
});

row('a2 config-only Jira settings are present without exposing their values', () => {
  const ctx = mk();
  const conf = path.join(ctx.home, '.himmel');
  fs.mkdirSync(conf);
  fs.writeFileSync(path.join(conf, 'himmel.conf'), 'JIRA_BASE_URL=https://fixture.atlassian.net\nJIRA_EMAIL=fixture@example.invalid\nJIRA_PROJECT_KEY=DUMMY\nJIRA_API_TOKEN=planted\n');
  for (const key of ['JIRA_BASE_URL', 'JIRA_EMAIL', 'JIRA_PROJECT_KEY']) {
    eq(store.detect(key, ctx).status, 'set', key + ' config presence');
    ok(!JSON.stringify(store.detect(key, ctx)).includes('fixture'), 'value not returned');
  }
  eq(store.detect('JIRA_API_TOKEN', ctx).status, 'not-set', 'config never serves credentials');
});

row('a2b Jira email and project key write through himmel.conf, honour a local override and never recreate .env entries', () => {
  const ctx = mk();
  const conf = path.join(ctx.home, '.himmel');
  fs.mkdirSync(conf);
  fs.writeFileSync(path.join(conf, 'himmel.conf'), 'JIRA_EMAIL=old@example.invalid\nOTHER_KEY=keep\n');
  fs.writeFileSync(path.join(conf, 'himmel.conf.local'), 'JIRA_PROJECT_KEY=OLD\n');
  for (const [k, v] of [['JIRA_EMAIL', 'new@example.invalid'], ['JIRA_PROJECT_KEY', 'NEWKEY']]) {
    const r = store.write(k, v, ctx);
    ok(r.path.startsWith(fs.realpathSync(conf)) || r.path.startsWith(conf), k + ' wrote to ' + r.path);
  }
  eq(fs.readFileSync(path.join(conf, 'himmel.conf'), 'utf8'), 'JIRA_EMAIL=new@example.invalid\nOTHER_KEY=keep\n', 'base conf updated in place');
  eq(fs.readFileSync(path.join(conf, 'himmel.conf.local'), 'utf8'), 'JIRA_PROJECT_KEY=NEWKEY\n', 'local override updated, not shadowed');
  ok(!fs.existsSync(path.join(ctx.himmelRoot, '.env')) && !fs.existsSync(path.join(ctx.projectRoot, '.env')), 'no legacy .env created');
  for (const [k, v] of [['JIRA_EMAIL', 'new@example.invalid'], ['JIRA_PROJECT_KEY', 'NEWKEY']]) {
    const f = path.join(conf, k === 'JIRA_EMAIL' ? 'himmel.conf' : 'himmel.conf.local');
    const r = spawnSync('bash', ['-c', '. "$1"; _load_dotenv_extract "$2" "$3"', 't', path.join(root, 'scripts/lib/load-dotenv.sh'), f, k], { encoding: 'utf8' });
    eq(r.stdout.trim(), k + '=' + v, 'canonical reader sees ' + k);
  }
  store.remove('JIRA_EMAIL', ctx);
  eq(store.detect('JIRA_EMAIL', ctx).status, 'not-set', 'removed from config');
});

row('a2c a legacy-only Jira email is still detected, a multiline value is refused with nothing written', () => {
  const ctx = mk();
  fs.mkdirSync(ctx.himmelRoot, { recursive: true });
  fs.writeFileSync(path.join(ctx.himmelRoot, '.env'), 'JIRA_EMAIL=legacy@example.invalid\n');
  eq(store.detect('JIRA_EMAIL', ctx).status, 'set', 'legacy .env fallback is read');
  const bad = 'a@example.invalid\nJIRA_API_TOKEN=' + fake();
  let msg = ''; try { store.write('JIRA_EMAIL', bad, ctx); } catch (e) { msg = e.message; }
  ok(msg && !msg.includes(bad), 'refused without echo: ' + msg);
  ok(!fs.existsSync(path.join(ctx.home, '.himmel', 'himmel.conf')), 'no config created');
  eq(fs.readFileSync(path.join(ctx.himmelRoot, '.env'), 'utf8'), 'JIRA_EMAIL=legacy@example.invalid\n', '.env bytes untouched');
});

row('a3 config presence honours a custom station directory and selected profile', () => {
  const ctx = mk();
  const conf = path.join(ctx.home, 'custom-conf');
  const station = path.join(ctx.home, 'station');
  fs.mkdirSync(conf);
  fs.mkdirSync(path.join(station, 'profiles'), { recursive: true });
  fs.writeFileSync(path.join(station, 'himmel.conf'), '');
  fs.symlinkSync(path.join(station, 'himmel.conf'), path.join(conf, 'himmel.conf'));
  fs.writeFileSync(path.join(station, 'profiles/lab.conf'), 'JIRA_BASE_URL=https://profile.atlassian.net\nJIRA_EMAIL=fixture@example.invalid\nJIRA_PROJECT_KEY=DUMMY\n');
  ctx.env = { HIMMEL_CONFIG_DIR: conf, HIMMEL_PROFILE: 'lab' };
  eq(store.detect('JIRA_BASE_URL', ctx).status, 'set', 'profile-only URL');
  eq(store.detect('JIRA_EMAIL', ctx).status, 'set', 'profile-only email is read');
  eq(store.detect('JIRA_PROJECT_KEY', ctx).status, 'set', 'profile-only project key is read');
  ctx.env.HIMMEL_PROFILE = '../outside';
  eq(store.detect('JIRA_BASE_URL', ctx).status, 'not-set', 'traversal rejected');
  fs.writeFileSync(path.join(conf, 'himmel.conf.local'), 'HIMMEL_PROFILE=lab\n');
  delete ctx.env.HIMMEL_PROFILE;
  eq(store.detect('JIRA_BASE_URL', ctx).status, 'set', 'locally selected profile');
});

row('a4 Jira URL writes replace the effective station layer and removal clears its fallbacks', () => {
  const ctx = mk();
  const conf = path.join(ctx.home, 'custom-conf');
  const station = path.join(ctx.home, 'station');
  fs.mkdirSync(conf);
  fs.mkdirSync(path.join(station, 'profiles'), { recursive: true });
  fs.writeFileSync(path.join(station, 'himmel.conf'), 'JIRA_BASE_URL=https://default.atlassian.net\n');
  fs.symlinkSync(path.join(station, 'himmel.conf'), path.join(conf, 'himmel.conf'));
  const profile = path.join(station, 'profiles/lab.conf');
  fs.writeFileSync(profile, 'JIRA_BASE_URL=https://profile.atlassian.net\n');
  const legacy = path.join(ctx.himmelRoot, '.env');
  fs.writeFileSync(legacy, 'JIRA_BASE_URL=https://legacy.atlassian.net\nJIRA_API_TOKEN=fixture-token\n');
  ctx.env = { HIMMEL_CONFIG_DIR: conf, HIMMEL_PROFILE: 'lab' };
  const value = 'https://updated.atlassian.net';
  eq(store.write('JIRA_BASE_URL', value, ctx).path, profile, 'effective profile target');
  ok(fs.readFileSync(profile, 'utf8').includes('JIRA_BASE_URL=' + value), 'profile changed');
  ok(fs.readFileSync(path.join(conf, 'state/settings-history.jsonl'), 'utf8').includes('"name":"JIRA_BASE_URL","layer":"other"'), 'the history beside the config in use has the line');
  ok(!fs.readFileSync(legacy, 'utf8').includes(value), 'new URL stays out of .env');
  const local = path.join(conf, 'himmel.conf.local');
  fs.writeFileSync(local, 'JIRA_BASE_URL=https://local.atlassian.net\n');
  eq(store.write('JIRA_BASE_URL', value, ctx).path, local, 'local override wins');
  store.remove('JIRA_BASE_URL', ctx);
  eq(store.detect('JIRA_BASE_URL', ctx).status, 'not-set', 'no config or legacy URL remains');
  eq(fs.readFileSync(legacy, 'utf8'), 'JIRA_API_TOKEN=fixture-token\n', 'token retained');
  ok(fs.lstatSync(path.join(conf, 'himmel.conf')).isSymbolicLink(), 'station link retained');
});

row('a5 a Jira URL removal that fails mid-way leaves every layer as it was', () => {
  const ctx = mk();
  const conf = path.join(ctx.home, 'custom-conf');
  const station = path.join(ctx.home, 'station');
  fs.mkdirSync(conf);
  fs.mkdirSync(path.join(station, 'profiles'), { recursive: true });
  const files = {
    local: path.join(conf, 'himmel.conf.local'),
    profile: path.join(station, 'profiles/lab.conf'),
    shared: path.join(station, 'himmel.conf'),
    legacy: path.join(ctx.himmelRoot, '.env'),
  };
  fs.writeFileSync(files.local, 'JIRA_BASE_URL=https://local.atlassian.net\nKEEP=1\n');
  fs.writeFileSync(files.profile, 'JIRA_BASE_URL=https://profile.atlassian.net\nKEEP=2\n');
  fs.writeFileSync(files.shared, 'JIRA_BASE_URL=https://default.atlassian.net\nKEEP=3\n');
  fs.writeFileSync(files.legacy, 'JIRA_BASE_URL=https://legacy.atlassian.net\nJIRA_API_TOKEN=fixture-token\n');
  fs.symlinkSync(files.shared, path.join(conf, 'himmel.conf'));
  ctx.env = { HIMMEL_CONFIG_DIR: conf, HIMMEL_PROFILE: 'lab' };
  const before = Object.fromEntries(Object.entries(files).map(([k, f]) => [k, fs.readFileSync(f, 'utf8')]));
  fs.mkdirSync(files.legacy + '.' + process.pid + '.tmp');
  let threw = false;
  try { store.remove('JIRA_BASE_URL', ctx); } catch (e) { threw = true; }
  ok(threw, 'the failing removal reports the failure');
  for (const [k, f] of Object.entries(files)) eq(fs.readFileSync(f, 'utf8'), before[k], k + ' layer unchanged');
  eq(store.detect('JIRA_BASE_URL', ctx).status, 'set', 'URL still configured');
});

const asRoot = process.getuid && process.getuid() === 0;
if (asRoot) console.log('SKIP - a5b a rollback that cannot restore a layer says which one: running as root, a read-only file does not refuse the write');
else row('a5b a rollback that cannot restore a layer says which one', () => {
  const ctx = mk();
  const conf = path.join(ctx.home, 'custom-conf');
  fs.mkdirSync(conf);
  const local = path.join(conf, 'himmel.conf.local');
  const legacy = path.join(ctx.himmelRoot, '.env');
  fs.writeFileSync(local, 'JIRA_BASE_URL=https://local.atlassian.net\n');
  fs.chmodSync(local, 0o444);
  fs.writeFileSync(legacy, 'JIRA_BASE_URL=https://legacy.atlassian.net\n');
  ctx.env = { HIMMEL_CONFIG_DIR: conf };
  fs.mkdirSync(legacy + '.' + process.pid + '.tmp');
  let msg = '';
  try { store.remove('JIRA_BASE_URL', ctx); } catch (e) { msg = e.message; }
  ok(msg.includes('rollback also failed for ' + local), 'names the unrestored layer: ' + msg);
});

row('a6 a first Jira URL write creates the config file', () => {
  const ctx = mk();
  const conf = path.join(ctx.home, 'custom-conf');
  fs.mkdirSync(conf);
  ctx.env = { HIMMEL_CONFIG_DIR: conf };
  const value = 'https://first.atlassian.net';
  store.write('JIRA_BASE_URL', value, ctx);
  eq(fs.readFileSync(path.join(conf, 'himmel.conf'), 'utf8'), 'JIRA_BASE_URL=' + value + '\n', 'config created');
});

row('b write: 0600 under a permissive umask, other lines byte-for-byte, no temp/.bak left', () => {
  const v = fake();
  const written = (before) => {
    const ctx = mk(); const f = path.join(ctx.himmelRoot, '.env');
    fs.writeFileSync(f, before);
    const prev = process.umask(0o022);
    try { store.write('JIRA_API_TOKEN', v, ctx); } finally { process.umask(prev); }
    eq(modeOf(f), '600', 'mode');
    eq(fs.readdirSync(ctx.himmelRoot).join(','), '.env', 'only .env remains');
    return fs.readFileSync(f, 'utf8').replace(v, '<v>');
  };
  const replaced = written('# keep\r\nOTHER=1\r\nJIRA_API_TOKEN=old\r\n\r\nTAIL=z');
  ok(replaced.startsWith('# keep\r\nOTHER=1\r\nJIRA_API_TOKEN=<v>\r\n\r\nTAIL=z'), 'lines preserved: ' + JSON.stringify(replaced));
  eq((replaced.match(/JIRA_API_TOKEN=/g) || []).length, 1, 'no duplicate key');
  const appended = written('# keep\r\nOTHER=1\r\n\r\nTAIL=z');
  ok(appended.startsWith('# keep\r\nOTHER=1\r\n\r\nTAIL=z') && appended.includes('JIRA_API_TOKEN=<v>'), 'appended: ' + JSON.stringify(appended));
});

row('b2 write creates a missing file at 0600 (and a missing bridge dir at 0700)', () => {
  const ctx = mk(); const v = '12345678:' + crypto.randomBytes(26).toString('base64url').slice(0, 35);
  const prev = process.umask(0o022);
  try { store.write('TELEGRAM_BOT_TOKEN', v, ctx); } finally { process.umask(prev); }
  const f = path.join(ctx.home, '.claude/channels/telegram/.env');
  eq(modeOf(f), '600', 'file mode'); eq(modeOf(path.dirname(f)), '700', 'dir mode');
});

row('c write tightens a looser mode and says so', () => {
  const ctx = mk(); const f = path.join(ctx.himmelRoot, '.env');
  fs.writeFileSync(f, 'A=1\n', { mode: 0o644 }); fs.chmodSync(f, 0o644);
  const r = store.write('JIRA_API_TOKEN', 'a@example.com', ctx);
  eq(modeOf(f), '600'); eq(r.tightened, true);
  eq(store.write('JIRA_API_TOKEN', 'b@example.com', ctx).tightened, false, 'already 0600');
});

row('d write refuses a symlinked target and leaves the link target untouched', () => {
  const ctx = mk(); const real = path.join(ctx.projectRoot, 'real'); fs.writeFileSync(real, 'X=1\n');
  fs.symlinkSync(real, path.join(ctx.himmelRoot, '.env'));
  const v = fake(); let msg = '';
  try { store.write('JIRA_API_TOKEN', v, ctx); } catch (e) { msg = e.message; }
  ok(/symlink/.test(msg), 'refused: ' + msg); ok(!msg.includes(v), 'no value in error');
  eq(fs.readFileSync(real, 'utf8'), 'X=1\n');
});

row('e write refuses a target owned by another user', () => {
  const ctx = mk(); fs.writeFileSync(path.join(ctx.himmelRoot, '.env'), 'X=1\n');
  ctx.uid = process.getuid() + 1;
  let msg = ''; try { store.write('JIRA_API_TOKEN', 'a@example.com', ctx); } catch (e) { msg = e.message; }
  ok(/owned by another user/.test(msg), 'refused: ' + msg);
});

row('f git guard: a work tree needs check-ignore true; no checker fails closed; outside a work tree no check', () => {
  const ctx = mk(); fs.mkdirSync(path.join(ctx.himmelRoot, '.git'));
  const v = fake();
  let msg = ''; try { store.write('JIRA_API_TOKEN', v, ctx); } catch (e) { msg = e.message; }
  ok(/gitignore|ignored/i.test(msg), 'no checker refuses: ' + msg);
  ctx.gitCheckIgnore = () => false; msg = '';
  try { store.write('JIRA_API_TOKEN', v, ctx); } catch (e) { msg = e.message; }
  ok(/ignored/i.test(msg) && !msg.includes(v), 'not ignored refuses: ' + msg);
  ok(!fs.existsSync(path.join(ctx.himmelRoot, '.env')), 'nothing written');
  ctx.gitCheckIgnore = () => true; store.write('JIRA_API_TOKEN', v, ctx);
  ok(fs.readFileSync(path.join(ctx.himmelRoot, '.env'), 'utf8').includes(v), 'ignored writes');
  const c2 = mk(); c2.gitCheckIgnore = () => { throw new Error('must not be asked'); };
  store.write('JIRA_API_TOKEN', fake(), c2);
});

row('f2 git guard end to end against real git check-ignore', () => {
  const ctx = mk(); const d = ctx.himmelRoot;
  spawnSync('git', ['init', '-q', d]);
  const chk = (file) => { const r = spawnSync('git', ['-C', path.dirname(file), 'check-ignore', '-q', file]); return r.status === 0; };
  ctx.gitCheckIgnore = chk;
  let msg = ''; try { store.write('JIRA_API_TOKEN', 'a@example.com', ctx); } catch (e) { msg = e.message; }
  ok(/ignored/i.test(msg), 'unignored refused: ' + msg);
  fs.writeFileSync(path.join(d, '.gitignore'), '.env\n');
  store.write('JIRA_API_TOKEN', 'a@example.com', ctx);
});

row('g detect: placeholder, unset, set, live env, mcp store; never returns the value', () => {
  const ctx = mk(); const f = path.join(ctx.himmelRoot, '.env'); const v = fake();
  eq(store.detect('JIRA_API_TOKEN', ctx).status, 'not-set');
  fs.writeFileSync(f, 'JIRA_API_TOKEN=your_api_token_here\n'); eq(store.detect('JIRA_API_TOKEN', ctx).status, 'placeholder');
  fs.writeFileSync(f, 'JIRA_API_TOKEN=<token>\n'); eq(store.detect('JIRA_API_TOKEN', ctx).status, 'placeholder');
  fs.writeFileSync(f, 'JIRA_API_TOKEN=\n'); eq(store.detect('JIRA_API_TOKEN', ctx).status, 'not-set');
  fs.writeFileSync(f, 'JIRA_API_TOKEN=' + v + '\n');
  const d = store.detect('JIRA_API_TOKEN', ctx);
  eq(d.status, 'set'); eq(d.source, 'store'); ok(!JSON.stringify(d).includes(v), 'value leaked');
  ctx.env = { JIRA_API_TOKEN: fake() };
  const dl = store.detect('JIRA_API_TOKEN', ctx); eq(dl.status, 'set'); eq(dl.source, 'live-env');
  ok(!JSON.stringify(dl).includes(ctx.env.JIRA_API_TOKEN), 'live value leaked');
  const c2 = mk(); const m = path.join(c2.home, '.config/himmel/mcp-secrets/srv'); fs.mkdirSync(m, { recursive: true });
  fs.writeFileSync(path.join(m, 'SOME_MCP_VAR'), fake(), { mode: 0o600 });
  const dm = store.detect('SOME_MCP_VAR', c2); eq(dm.status, 'set'); eq(dm.source, 'mcp-store');
});

row('h validate: rule names only, never the input', () => {
  const bad = {
    JIRA_BASE_URL: 'http://' + fake() + '.atlassian.net', JIRA_EMAIL: fake(), JIRA_API_TOKEN: 'has space ' + fake(),
    JIRA_PROJECT_KEY: 'lower' + fake(), TELEGRAM_BOT_TOKEN: fake(),
  };
  for (const [k, v] of Object.entries(bad)) {
    const r = store.validate(k, v);
    eq(r.ok, false, k); ok(typeof r.rule === 'string' && r.rule, k + ' rule');
    ok(!JSON.stringify(r).includes(v), k + ' echoed the input');
    let msg = ''; try { store.write(k, v, mk()); } catch (e) { msg = e.message; }
    ok(msg && !msg.includes(v), k + ' write error echoed the input: ' + msg);
  }
  eq(store.validate('JIRA_BASE_URL', 'https://example.atlassian.net').ok, true);
  eq(store.validate('JIRA_EMAIL', 'a@example.com').ok, true);
  eq(store.validate('JIRA_PROJECT_KEY', 'HIMMEL').ok, true);
  eq(store.validate('TELEGRAM_BOT_TOKEN', '123456789:' + 'A'.repeat(35)).ok, true);
  eq(store.validate('JIRA_API_TOKEN', fake()).ok, true);
  for (const v of ['a\nb', 'a\rb', '"quoted', 'abc#' + fake()]) eq(store.validate('JIRA_API_TOKEN', v).ok, false, JSON.stringify(v));
});

row('h3 detect: a model-file card entry defers to its probe, not the live env', () => {
  const ctx = mk(); ctx.env = { WHISPER_MODEL: '/nonexistent/model.bin' };
  const d = store.detect('WHISPER_MODEL', ctx);
  eq(d.status, 'probe'); eq(d.source, 'cmd:whisper_ready');
});

row('h4 redactor: a bad entry in the MCP dir does not drop later servers', () => {
  const ctx = mk(); const v = fake(); const m = path.join(ctx.home, '.config/himmel/mcp-secrets');
  fs.mkdirSync(m, { recursive: true }); fs.writeFileSync(path.join(m, 'a-not-a-dir'), 'x');
  fs.mkdirSync(path.join(m, 'z-srv')); fs.writeFileSync(path.join(m, 'z-srv', 'K'), v);
  const lits = redact.storeLiterals([], require(path.join(lib, 'probes.js')).parseDotEnv, store.mcpDir(ctx));
  ok(lits.includes(v), 'later server dropped');
});

row('h5 unwritable guard: a value new URL() or a lax rule would pass is refused as single-line, and never reaches the file', () => {
  const host = 'https://a.atlassian.net';
  const cases = [host + '\nEVIL=1', host + '\rEVIL=1', host + '\0', host + ' ', ' ' + host];
  for (const v of cases) {
    const r = store.validate('JIRA_BASE_URL', v);
    eq(r.ok, false, JSON.stringify(v)); eq(r.rule, 'single-line', JSON.stringify(v));
    const ctx = mk(); let msg = ''; try { store.write('JIRA_BASE_URL', v, ctx); } catch (e) { msg = e.message; }
    ok(/single-line/.test(msg), 'write refused: ' + msg);
    ok(!fs.existsSync(path.join(ctx.himmelRoot, '.env')), 'nothing written for ' + JSON.stringify(v));
  }
});

row('h6 write never rewrites bytes it cannot decode: refused, file untouched', () => {
  const ctx = mk(); const f = path.join(ctx.himmelRoot, '.env');
  const before = Buffer.concat([Buffer.from('# caf'), Buffer.from([0xe9]), Buffer.from('\nOTHER_KEY=ab'), Buffer.from([0xe9]), Buffer.from('cd\nJIRA_API_TOKEN=old@example.com\n')]);
  fs.writeFileSync(f, before);
  let msg = ''; try { store.write('JIRA_API_TOKEN', 'new@example.com', ctx); } catch (e) { msg = e.message; }
  ok(/utf-?8/i.test(msg), 'refused: ' + msg);
  ok(fs.readFileSync(f).equals(before), 'bytes changed');
});

row('h7 write refuses a store directory other users can write to', () => {
  const ctx = mk(); fs.chmodSync(ctx.himmelRoot, 0o777);
  let msg = ''; try { store.write('JIRA_API_TOKEN', 'a@example.com', ctx); } catch (e) { msg = e.message; }
  ok(/writable/.test(msg), 'refused: ' + msg);
  ok(!fs.existsSync(path.join(ctx.himmelRoot, '.env')), 'nothing written');
});

row('h8 shell-safe: a value a bash `source` would execute or expand is refused, never reaches the file', () => {
  for (const meta of ['$', '`', ';', '\\', '&', '|', '<', '>', '(', ')', "'", '"']) {
    const v = fake() + meta + fake();
    const r = store.validate('JIRA_API_TOKEN', v);
    eq(r.ok, false, JSON.stringify(meta)); eq(r.rule, 'shell-safe', JSON.stringify(meta));
    const ctx = mk(); let msg = ''; try { store.write('JIRA_API_TOKEN', v, ctx); } catch (e) { msg = e.message; }
    ok(/shell-safe/.test(msg) && !msg.includes(v), 'write refused: ' + msg);
    ok(!fs.existsSync(path.join(ctx.himmelRoot, '.env')), 'nothing written for ' + JSON.stringify(meta));
  }
  const spaced = store.validate('JIRA_BASE_URL', 'https://a.atlassian.net/p x');
  eq(spaced.ok, false, 'interior whitespace in a URL'); eq(spaced.rule, 'shell-safe', 'interior whitespace rule');
  eq(store.validate('JIRA_API_TOKEN', fake() + '=_-.+/:@%').ok, true, 'token alphabet stays writable');
  eq(store.validate('JIRA_BASE_URL', 'https://example.atlassian.net/x').ok, true);
});

row('h9 directory mode: group-write passes only for the user\'s private group; world-write never', () => {
  const me = os.userInfo().username;
  const acct = (ctx, members, primaries) => {
    const g = process.getgid();
    const gf = path.join(ctx.home, 'group'), pf = path.join(ctx.home, 'passwd');
    fs.writeFileSync(gf, me + ':x:' + g + ':' + members.join(',') + '\n');
    fs.writeFileSync(pf, primaries.map((u) => u + ':x:1:' + g + '::/:/bin/sh').join('\n') + '\n');
    ctx.accountFiles = { group: gf, passwd: pf };
    // BSD/macOS (and a setgid parent) give a new dir its parent's group, not the user's
    fs.chownSync(ctx.himmelRoot, -1, g);
  };
  const refused = (ctx, why) => {
    let msg = ''; try { store.write('JIRA_API_TOKEN', 'a@example.com', ctx); } catch (e) { msg = e.message; }
    ok(/writable/.test(msg), why + ': ' + msg);
  };
  const ctx = mk(); acct(ctx, [], [me]); fs.chmodSync(ctx.himmelRoot, 0o775);
  store.write('JIRA_API_TOKEN', 'a@example.com', ctx);
  ok(fs.existsSync(path.join(ctx.himmelRoot, '.env')), 'private group 0775 writes');
  const c2 = mk(); acct(c2, ['other'], [me]); fs.chmodSync(c2.himmelRoot, 0o775); refused(c2, 'shared group member');
  const c3 = mk(); acct(c3, [], [me, 'other']); fs.chmodSync(c3.himmelRoot, 0o775); refused(c3, 'shared primary group');
  const c4 = mk(); acct(c4, [], [me]); c4.gid = process.getgid() + 1; fs.chmodSync(c4.himmelRoot, 0o775); refused(c4, 'dir group is not the primary group');
  const c6 = mk(); acct(c6, [], [me]); fs.writeFileSync(c6.accountFiles.group, 'other:x:' + (process.getgid() + 1) + ':\n'); fs.chmodSync(c6.himmelRoot, 0o775); refused(c6, 'group not defined in the local group file');
  const c5 = mk(); acct(c5, [], [me]); fs.chmodSync(c5.himmelRoot, 0o777); refused(c5, 'world-writable');
});

row('h2 card entries are not writable', () => {
  let msg = ''; try { store.write('GEMINI_API_KEY', fake(), mk()); } catch (e) { msg = e.message; }
  ok(/card/.test(msg), msg);
});

row('i probe host: only the provider host; a non-atlassian.net Jira host needs consent', () => {
  eq(store.probePlan('JIRA_API_TOKEN', { JIRA_BASE_URL: 'https://acme.atlassian.net' }).needsConsent, false);
  const p = store.probePlan('JIRA_API_TOKEN', { JIRA_BASE_URL: 'https://jira.corp.example' });
  eq(p.needsConsent, true); eq(p.host, 'jira.corp.example'); eq(p.via, 'jira-cli');
  eq(store.probePlan('JIRA_API_TOKEN', { JIRA_BASE_URL: 'https://evil.example/@acme.atlassian.net' }).host, 'evil.example');
  eq(store.probePlan('JIRA_API_TOKEN', { JIRA_BASE_URL: 'https://acme.atlassian.net.evil.example' }).needsConsent, true);
  eq(store.probePlan('TELEGRAM_BOT_TOKEN', {}).host, 'api.telegram.org');
});

row('j redactor: every wizard store feeds the literal set', () => {
  const ctx = mk(); const a = fake(), b = fake(), c = fake();
  fs.writeFileSync(path.join(ctx.himmelRoot, '.env'), 'JIRA_API_TOKEN=' + a + '\n');
  fs.mkdirSync(path.join(ctx.home, '.claude/channels/telegram'), { recursive: true });
  fs.writeFileSync(path.join(ctx.home, '.claude/channels/telegram/.env'), 'TELEGRAM_BOT_TOKEN=' + b + '\n');
  const m = path.join(ctx.home, '.config/himmel/mcp-secrets/srv'); fs.mkdirSync(m, { recursive: true });
  fs.writeFileSync(path.join(m, 'ANY_NAME'), c + '\n');
  const lits = redact.storeLiterals(store.storePaths(ctx), require(path.join(lib, 'probes.js')).parseDotEnv, store.mcpDir(ctx));
  const out = redact.redact('x ' + a + ' y ' + b + ' z ' + c, { literals: lits });
  for (const v of [a, b, c]) ok(!out.includes(v), 'unscrubbed value in: ' + out.replace(/[0-9a-f]{12,}/g, '<hex>'));
});

row('k no spawn/exec/child_process in secret-store.js', () => {
  const src = fs.readFileSync(path.join(lib, 'secret-store.js'), 'utf8');
  ok(!/child_process|\bspawn|\bexecFile|\bexecSync|(^|[^.\w])exec\(|set-env-var/.test(src.replace(/^\s*\/\/.*$/gm, '')), 'found a process-spawning construct');
});

row('l one store interface: a registered backend takes the write (vault seam)', () => {
  const seen = [];
  store.registerBackend('vault-test', { detect: () => ({ status: 'set', source: 'vault-test' }), write: (name) => { seen.push(name); return { ok: true }; } });
  const ctx = mk(); ctx.backend = 'vault-test';
  store.write('JIRA_API_TOKEN', 'a@example.com', ctx);
  eq(seen.join(','), 'JIRA_API_TOKEN'); eq(store.detect('JIRA_API_TOKEN', ctx).source, 'vault-test');
  ok(!fs.existsSync(path.join(ctx.himmelRoot, '.env')), 'file backend bypassed');
});

row('m himmel-env resolves to the primary checkout from a linked worktree, as the Jira CLI does', () => {
  const ctx = mk(); const primary = ctx.himmelRoot; const wt = path.join(path.dirname(primary), 'wt'); const v = fake();
  const git = (...a) => { const r = spawnSync('git', ['-C', primary, '-c', 'user.name=t', '-c', 'user.email=t@example.com', ...a], { encoding: 'utf8' }); ok(r.status === 0, 'git ' + a[0] + ': ' + r.stderr); };
  git('init', '-q'); git('commit', '-q', '--allow-empty', '-m', 'x'); git('worktree', 'add', '-q', wt);
  fs.writeFileSync(path.join(primary, '.env'), 'JIRA_API_TOKEN=' + v + '\n');
  fs.appendFileSync(path.join(primary, '.env'), 'JIRA_PROJECT_KEY=HIMMEL\n');
  const c2 = { ...ctx, himmelRoot: wt, projectRoot: wt };
  const d = store.detect('JIRA_API_TOKEN', c2); eq(d.status, 'set'); eq(d.source, 'store');
  eq(store.detect('JIRA_PROJECT_KEY', c2).status, 'set');
  let checked = null;
  c2.gitCheckIgnore = (file) => { checked = file; return true; };
  store.write('JIRA_API_TOKEN', 'a@example.com', c2);
  eq(checked, path.join(fs.realpathSync(primary), '.env'));
  ok(fs.readFileSync(path.join(primary, '.env'), 'utf8').includes('JIRA_API_TOKEN=a@example.com'), 'write went to the primary .env');
  ok(!fs.existsSync(path.join(wt, '.env')), 'no .env created in the worktree');
  eq(store.detect('JIRA_API_TOKEN', { ...mk(), himmelRoot: path.join(tmp, 'nogit') }).status, 'not-set');
});

// ── detect and write go through the one secrets resolver ──
// A stub keyring (secret-tool and busctl first on PATH) in front of the real scripts/lib/himmel-secrets;
// no row reaches a real keyring. The suite runs with the keyring OFF (set by the bash wrapper); a row
// switches it on for itself only, through the stub.
const kdir = path.join(tmp, 'kring'); const kbin = path.join(kdir, 'kbin');
fs.mkdirSync(kbin, { recursive: true });
const kstore = path.join(kdir, 'keyring.tsv'); const klog = path.join(kdir, 'keyring.log');
fs.writeFileSync(path.join(kbin, 'secret-tool'), [
  '#!/usr/bin/env bash',
  'printf "secret-tool %s\\n" "$*" >>"$KSTUB_LOG"',
  'verb="$1"; shift',
  '[ "${1:-}" = --all ] && shift',
  '[ "$verb" = store ] && shift 2',
  'q=""',
  'while [ "$#" -ge 2 ]; do q="$q $1=$2"; shift 2; done',
  'q="${q# }"',
  'case "$verb" in',
  '  clear) awk -F"\\t" -v q="$q" \'$1 != q\' "$KSTUB_STORE" >"$KSTUB_STORE.n"; mv "$KSTUB_STORE.n" "$KSTUB_STORE"; exit 0 ;;',
  '  store) [ -z "${KSTUB_STORE_FAIL:-}" ] || exit 1',
  '    IFS= read -r val || true',
  '    printf "%s\\t%s\\n" "$q" "$val" >>"$KSTUB_STORE"; exit 0 ;;',
  '  lookup) [ -z "${KSTUB_LOOKUP_FAIL:-}" ] || exit 1',
  '    while IFS="$(printf "\\t")" read -r attrs val; do',
  '      m=1; for p in $q; do case " $attrs " in *" $p "*) ;; *) m=0 ;; esac; done',
  '      if [ "$m" = 1 ]; then printf "%s" "$val"; exit 0; fi',
  '    done <"$KSTUB_STORE"; exit 1 ;;',
  '  search) while IFS="$(printf "\\t")" read -r attrs val; do',
  '      m=1; for p in $q; do case " $attrs " in *" $p "*) ;; *) m=0 ;; esac; done',
  '      [ "$m" = 1 ] || continue; for p in $attrs; do printf "attribute.%s = %s\\n" "${p%%=*}" "${p#*=}" >&2; done',
  '    done <"$KSTUB_STORE"; exit 0 ;;',
  'esac',
  'exit 1',
].join('\n') + '\n', { mode: 0o755 });
fs.writeFileSync(path.join(kbin, 'busctl'), '#!/usr/bin/env bash\ncase "$*" in "--user get-property org.freedesktop.secrets /org/freedesktop/secrets/aliases/default org.freedesktop.Secret.Collection Locked") echo "b ${KSTUB_LOCKED:-false}" ;; esac\n', { mode: 0o755 });
const darwin = process.platform === 'darwin';
const dhome = path.join(kdir, 'dhome');
if (darwin) {
  fs.mkdirSync(path.join(dhome, 'Library/Keychains'), { recursive: true });
  fs.writeFileSync(path.join(dhome, 'Library/Keychains/login.keychain-db'), '');
  const src = spawnSync('bash', ['-c', '. "$1"', 't', path.join(root, 'scripts/lib/fixtures/security-stub.sh')], { env: { PATH: process.env.PATH, TMP: kdir }, encoding: 'utf8' });
  if (src.status !== 0) { fail('suite guard', 'the security stub did not load: ' + src.stderr); process.exit(1); }
  fs.writeFileSync(path.join(kbin, 'security'), [
    '#!/usr/bin/env bash',
    '[ -z "${KSTUB_STORE_FAIL:-}" ] || [ "${1:-}" != -i ] || exit 1',
    '[ -z "${KSTUB_LOOKUP_FAIL:-}" ] || [ "${1:-}" != find-generic-password ] || exit 1',
    'exec "${0%/*}/../sbin/security" "$@"',
  ].join('\n') + '\n', { mode: 0o755 });
}
// Suite guard: abort unless the stubs are what resolve.
for (const tool of ['secret-tool', 'busctl', ...(darwin ? ['security'] : [])]) {
  const r = spawnSync('bash', ['-c', 'command -v ' + tool], { env: { PATH: kbin + ':' + process.env.PATH }, encoding: 'utf8' });
  if (!r.stdout.startsWith(kbin)) { fail('suite guard', tool + ' does not resolve to the stub keyring'); process.exit(1); }
}
// Run fn with the stub keyring switched on (locked or not), then restore the environment.
function withKeyring(opts, fn) {
  const names = ['PATH', 'HIMMEL_SECRETS_KEYRING', 'CREDENTIALS_DIRECTORY', 'DBUS_SESSION_BUS_ADDRESS', 'KSTUB_STORE', 'KSTUB_LOG', 'KSTUB_LOCKED', 'KSTUB_STORE_FAIL', 'KSTUB_LOOKUP_FAIL', 'HIMMEL_CONFIG_DIR', 'JIRA_API_TOKEN', 'FIRECRAWL_API_KEY', 'HOME', 'SSTUB_STORE', 'SSTUB_LOG', 'SSTUB_LOCKED'];
  const saved = Object.fromEntries(names.map((n) => [n, process.env[n]]));
  fs.writeFileSync(kstore, opts.items || ''); fs.writeFileSync(klog, '');
  // An exported token would be served by the resolver before the keyring stub is asked.
  for (const k of ['HIMMEL_SECRETS_KEYRING', 'CREDENTIALS_DIRECTORY', 'JIRA_API_TOKEN', 'FIRECRAWL_API_KEY']) delete process.env[k];
  Object.assign(process.env, { PATH: kbin + ':' + process.env.PATH, DBUS_SESSION_BUS_ADDRESS: 'unix:path=' + path.join(kdir, 'bus'), KSTUB_STORE: kstore, KSTUB_LOG: klog, HIMMEL_CONFIG_DIR: path.join(kdir, 'conf'), KSTUB_LOCKED: opts.locked ? 'true' : 'false' });
  for (const k of ['KSTUB_STORE_FAIL', 'KSTUB_LOOKUP_FAIL']) { if (opts[k]) process.env[k] = '1'; else delete process.env[k]; }
  if (darwin) Object.assign(process.env, { HOME: dhome, SSTUB_STORE: kstore, SSTUB_LOG: klog, SSTUB_LOCKED: opts.locked ? 'true' : 'false' });
  try { return fn(); } finally { for (const n of names) { if (saved[n] === undefined) delete process.env[n]; else process.env[n] = saved[n]; } }
}
const itemPrefix = (name) => darwin ? 'himmel\t' + name + '\t' : 'service=himmel key=' + name + ' ';
const item = (name, v) => itemPrefix(name) + (darwin ? '' : 'scope=user\t') + v + '\n';
const held = (name) => fs.readFileSync(kstore, 'utf8').split('\n').filter((l) => l.startsWith(itemPrefix(name)));
const lookupLog = (name) => new RegExp((darwin ? 'security find-generic-password .*-a ' : 'secret-tool lookup .*') + name);
const storeLog = (name) => new RegExp((darwin ? 'security -i add-generic-password himmel ' : 'secret-tool store .*key ') + name);
const envOf = (ctx) => path.join(ctx.himmelRoot, '.env');
row('S0-R8 a keyring-only token is detected as set, source keyring, with no .env', () => {
  const ctx = mk(); const v = fake();
  withKeyring({ items: item('JIRA_API_TOKEN', v) }, () => {
    const d = store.detect('JIRA_API_TOKEN', ctx); eq(d.status, 'set'); eq(d.source, 'keyring');
    ok(lookupLog('JIRA_API_TOKEN').test(fs.readFileSync(klog, 'utf8')), 'a lookup argv is logged');
    ok(!fs.readFileSync(klog, 'utf8').includes(v), 'the log holds no value');
  });
  ok(!fs.existsSync(envOf(ctx)), 'no .env was created');
});

row('S0-R8 a name the keyring does not hold is still detected from .env', () => {
  const ctx = mk(); const v = fake();
  fs.writeFileSync(envOf(ctx), 'JIRA_API_TOKEN=' + v + '\n');
  withKeyring({}, () => { const d = store.detect('JIRA_API_TOKEN', ctx); eq(d.status, 'set'); eq(d.source, 'store'); });
});

row('S0-R8 a failing keyring lookup leaves detect on .env alone (not-set without one)', () => {
  const ctx = mk();
  withKeyring({ items: item('JIRA_API_TOKEN', fake()), KSTUB_LOOKUP_FAIL: true }, () => eq(store.detect('JIRA_API_TOKEN', ctx).status, 'not-set'));
});

row('S0-R8 unlocked: a token is written through put --stdin and adds no .env line', () => {
  const ctx = mk(); const v = fake();
  withKeyring({}, () => {
    const r = store.write('JIRA_API_TOKEN', v, ctx);
    ok(r.ok, 'write ok');
    eq(held('JIRA_API_TOKEN').length, 1, 'one keyring item');
    ok(held('JIRA_API_TOKEN')[0].endsWith('\t' + v), 'the keyring holds the value');
    const log = fs.readFileSync(klog, 'utf8');
    ok(storeLog('JIRA_API_TOKEN').test(log), 'a store argv is logged');
    ok(!log.includes(v), 'the log holds no value (it travelled on stdin)');
  });
  ok(!fs.existsSync(envOf(ctx)), 'no .env line, no .env');
});

row('S0-R8 locked: the token is written to .env as today, the keyring untouched', () => {
  const ctx = mk(); const v = fake();
  ctx.gitCheckIgnore = () => true;
  withKeyring({ locked: true }, () => { store.write('JIRA_API_TOKEN', v, ctx); eq(held('JIRA_API_TOKEN').length, 0); });
  ok(fs.readFileSync(envOf(ctx), 'utf8').includes('JIRA_API_TOKEN=' + v), 'the .env holds it');
});

row('S0-R8 unlocked but the keyring refuses the store: the write is refused, no .env line (an older keyring value would shadow it)', () => {
  const ctx = mk(); const v = fake();
  ctx.gitCheckIgnore = () => true;
  let msg = '';
  withKeyring({ KSTUB_STORE_FAIL: true }, () => { try { store.write('JIRA_API_TOKEN', v, ctx); } catch (e) { msg = e.message; } });
  ok(/refused the store/.test(msg), 'the write names the refusal: ' + msg);
  ok(!msg.includes(v), 'the error holds no value');
  ok(!fs.existsSync(envOf(ctx)), 'no .env was written');
});

const onVm = spawnSync('bash', ['-c', '[ -e /.dockerenv ] || [ -e /run/.containerenv ] || /usr/bin/systemd-detect-virt --quiet']).status === 0;
(onVm ? row : (n) => console.log('SKIP - ' + n + ': on a station test-run-guard answers first'))('a made-up ctx.home reaches the resolver: nothing is stored and the fixed sentence shows', () => {
  const ctx = mk(); const v = fake();
  const at = { ...ctx, himmelRoot: root, env: { HIMMEL_CONFIG_DIR: path.join(kdir, 'conf-home'), HIMMEL_REAL_STATE_EXTRA_TOOL_DIRS: kbin, NODE_ENV: '', HIMMEL_TEST_FIXTURE: '' } };
  let msg = '';
  withKeyring({}, () => {
    try { store.write('JIRA_API_TOKEN', v, at); } catch (e) { msg = e.message; }
    ok(!/secret-tool store/.test(fs.readFileSync(klog, 'utf8')), 'no store call');
  });
  ok(msg.includes('the keyring refused the store; nothing was written; run `himmel-secrets put JIRA_API_TOKEN` in a terminal to see why'), 'the sentence: ' + msg);
});

row('S0-R8 removing a token takes it out of the keyring and out of .env', () => {
  const ctx = mk();
  if (darwin) ctx.home = dhome;
  fs.writeFileSync(envOf(ctx), 'JIRA_API_TOKEN=' + fake() + '\n');
  withKeyring({ items: item('JIRA_API_TOKEN', fake()) }, () => { const r = store.remove('JIRA_API_TOKEN', ctx); ok(r.ok && r.removed, 'removed'); eq(held('JIRA_API_TOKEN').length, 0); });
  ok(!fs.readFileSync(envOf(ctx), 'utf8').includes('JIRA_API_TOKEN'), 'the .env line is gone');
});

const bridgeFile = (ctx) => path.join(ctx.home, '.claude/channels/telegram/.env');
const bridgeCtx = (v) => {
  const ctx = mk(); ctx.gitCheckIgnore = () => true;
  if (darwin) ctx.home = dhome;
  fs.mkdirSync(path.dirname(bridgeFile(ctx)), { recursive: true });
  fs.writeFileSync(bridgeFile(ctx), 'TELEGRAM_BOT_TOKEN=' + v + '\nTELEGRAM_AUTO_ACTIONS=x\n');
  return ctx;
};
const bot = (n) => '12345678' + n + ':' + 'A'.repeat(35);
row('a new bot token goes into the keyring under its own name, and the old line leaves the file', () => {
  const ctx = bridgeCtx(bot(1));
  withKeyring({}, () => {
    eq(store.detect('TELEGRAM_BOT_TOKEN', ctx).source, 'store');
    ok(store.write('TELEGRAM_BOT_TOKEN', bot(2), ctx).ok, 'write ok');
    ok(held('TELEGRAM_BRIDGE_BOT_TOKEN')[0].endsWith('\t' + bot(2)), 'the keyring holds the new one');
    eq(held('TELEGRAM_BOT_TOKEN').length, 0);
    eq(fs.readFileSync(bridgeFile(ctx), 'utf8'), 'TELEGRAM_AUTO_ACTIONS=x\n');
    eq(store.detect('TELEGRAM_BOT_TOKEN', ctx).source, 'keyring');
    ok(store.remove('TELEGRAM_BOT_TOKEN', ctx).removed, 'removed');
    eq(store.detect('TELEGRAM_BOT_TOKEN', ctx).status, 'not-set');
  });
});
row('the Firecrawl key can be saved and goes into the keyring', () => {
  const ctx = mk(); if (darwin) ctx.home = dhome;
  withKeyring({}, () => { store.write('FIRECRAWL_API_KEY', 'fc-made-up', ctx); eq(held('FIRECRAWL_API_KEY').length, 1); eq(store.detect('FIRECRAWL_API_KEY', ctx).source, 'keyring'); });
});
row('locked: a new bot token goes into the file', () => {
  const ctx = bridgeCtx(bot(1));
  withKeyring({ locked: true }, () => { store.write('TELEGRAM_BOT_TOKEN', bot(2), ctx); eq(held('TELEGRAM_BRIDGE_BOT_TOKEN').length, 0); });
  ok(fs.readFileSync(bridgeFile(ctx), 'utf8').includes('TELEGRAM_BOT_TOKEN=' + bot(2)), 'the file holds it');
  let msg = '';
  withKeyring({ locked: true, items: item('TELEGRAM_BRIDGE_BOT_TOKEN', bot(1)) }, () => { try { store.remove('TELEGRAM_BOT_TOKEN', ctx); } catch (e) { msg = e.message; } });
  ok(msg.includes('keyring is locked'), 'a removal says that the keyring is locked: ' + msg);
  ok(fs.readFileSync(bridgeFile(ctx), 'utf8').includes('TELEGRAM_BOT_TOKEN=' + bot(2)), 'and the file still holds it');
});

row('S0-R8 removing a token the keyring does not hold still removes the .env line', () => {
  const ctx = mk(); const v = fake();
  fs.writeFileSync(envOf(ctx), 'JIRA_API_TOKEN=' + v + '\n');
  withKeyring({}, () => { const r = store.remove('JIRA_API_TOKEN', ctx); ok(r.ok && r.removed, 'removed'); });
  ok(!fs.readFileSync(envOf(ctx), 'utf8').includes('JIRA_API_TOKEN'), 'the .env line is gone');
});

row('S0-R8 unlocked: a name that is no token (JIRA_BASE_URL) still goes to the config file', () => {
  const ctx = mk(); const conf = path.join(ctx.home, 'custom-conf'); const value = 'https://first.atlassian.net';
  fs.mkdirSync(conf);
  ctx.env = { HIMMEL_CONFIG_DIR: conf };
  withKeyring({}, () => { store.write('JIRA_BASE_URL', value, ctx); eq(held('JIRA_BASE_URL').length, 0); });
  ok(fs.readFileSync(path.join(conf, 'himmel.conf'), 'utf8').includes('JIRA_BASE_URL=' + value), 'the config file holds it');
});

// ── detect asks the resolver before the .env file, the order the resolver serves ──
// CREDENTIALS_DIRECTORY is a resolver layer ahead of .env on every platform, so these rows run on Darwin too
// (no keyring, no Keychain touched).
function served(ctx, name, value) {
  const cred = path.join(path.dirname(ctx.home), 'cred'); fs.mkdirSync(cred, { recursive: true });
  fs.writeFileSync(path.join(cred, name), value, { mode: 0o600 });
  ctx.env = { ...ctx.env, CREDENTIALS_DIRECTORY: cred };
}
row('resolver order: a name the resolver serves and a different .env line holds is detected from the resolver, not the store', () => {
  const ctx = mk(); const kv = fake(), ev = fake();
  fs.writeFileSync(envOf(ctx), 'JIRA_API_TOKEN=' + ev + '\n');
  served(ctx, 'JIRA_API_TOKEN', kv);
  const d = store.detect('JIRA_API_TOKEN', ctx); eq(d.status, 'set'); eq(d.source, 'keyring');
  ok(!JSON.stringify(d).includes(kv) && !JSON.stringify(d).includes(ev), 'the result carries no value');
});
row('resolver order: a placeholder .env line does not hide a value the resolver serves', () => {
  const ctx = mk();
  fs.writeFileSync(envOf(ctx), 'JIRA_API_TOKEN=changeme\n');
  served(ctx, 'JIRA_API_TOKEN', fake());
  const d = store.detect('JIRA_API_TOKEN', ctx); eq(d.status, 'set'); eq(d.source, 'keyring');
});
row('resolver order: negative control: a name only in .env still reports store', () => {
  const ctx = mk();
  fs.writeFileSync(envOf(ctx), 'JIRA_API_TOKEN=' + fake() + '\n');
  const d = store.detect('JIRA_API_TOKEN', ctx); eq(d.status, 'set'); eq(d.source, 'store');
});
row('resolver order: negative control: a non-keyring entry keeps its store source even when a credential file shares the name', () => {
  const ctx = mk();
  fs.writeFileSync(envOf(ctx), 'JIRA_EMAIL=a@example.com\n');
  served(ctx, 'JIRA_EMAIL', 'b@example.com');
  eq(store.detect('JIRA_EMAIL', ctx).source, 'store');
});

console.log(fails ? fails + ' failure(s)' : 'all rows passed');
process.exit(fails ? 1 : 0);
NODE
