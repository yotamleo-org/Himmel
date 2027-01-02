// Promise: a changed setting without its line, a key in the history, a file others can read or that only grows, and an old value that does not come back go red here.
'use strict';

const { afterEach, test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { execFileSync, spawnSync } = require('node:child_process');

const REPO = path.resolve(__dirname, '..', '..', '..');
const BIN = path.join(REPO, 'scripts', 'himmelctl', 'bin.js');
const LIB = path.join(REPO, 'scripts', 'himmelctl', 'lib');
const dirs = [];
afterEach(() => { for (const dir of dirs.splice(0)) fs.rmSync(dir, { recursive: true, force: true }); });

function station() {
  const dir = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'settings-history-')));
  dirs.push(dir);
  const home = path.join(dir, 'home');
  const game = path.join(dir, 'game');
  fs.mkdirSync(home);
  execFileSync('git', ['init', '-q', game]);
  const env = { PATH: process.env.PATH, HOME: home, HIMMEL_LUNA_CONFIG_PATH: path.join(home, '.himmel', 'config.json'), HIMMEL_POLICY_FOLLOWS_HOME: '1', HIMMELCTL_REPO_ROOT: REPO, HIMMEL_SECRETS_KEYRING: 'off' };
  const ctl = (args, cwd = home) => spawnSync(process.execPath, [BIN, 'config', ...args], { cwd, env, encoding: 'utf8' });
  const ok = (args, cwd) => { const r = ctl(args, cwd); assert.equal(r.status, 0, r.stderr); return r.stdout; };
  const script = (body, ...args) => execFileSync(process.execPath, ['-e', body, LIB, ...args], { cwd: home, env, encoding: 'utf8' });
  const key = (...args) => execFileSync(process.execPath, [path.join(LIB, 'settings-history.js'), 'key', ...args], { cwd: home, env, stdio: 'pipe' });
  return { home, game, ctl, ok, script, key, file: path.join(home, '.himmel', 'state', 'settings-history.jsonl'), rows: () => JSON.parse(ok(['history', '--json'])).rows };
}
const short = (rows) => rows.map((r) => [r.path, r.layer, r.from, r.to]);

test('each changed setting leaves one line, a repeated or refused one none', () => {
  const s = station();
  s.ok(['set', 'initiative.pr', 'on']);
  s.ok(['set', 'initiative.pr', 'on']);
  s.ok(['set', 'commit.conventional', 'off'], s.game);
  assert.notEqual(s.ctl(['set', 'commit.tracker', 'paper'], s.game).status, 0);
  assert.deepEqual(short(s.rows()), [['commit.conventional', 'project', null, '0'], ['initiative', 'computer', null, 'pr']]);
  assert.equal(s.rows()[0].project, s.game);
  assert.equal(s.rows()[0].source, 'command');
  assert.ok(Date.parse(s.rows()[0].time) > 0);
  assert.match(s.ok(['history']), /commit\.conventional: \(unset\) -> 0 {2}\(project .*game, himmelctl config\)/);
});

test('an old value comes back where it stood, for a project, for the computer and in config.json', () => {
  const s = station();
  s.ok(['set', 'commit.conventional', 'off'], s.game);
  s.ok(['set', 'commit.conventional', 'on'], s.game);
  s.ok(['put-back', s.rows()[0].id, '--yes']);
  assert.match(s.ok(['get', 'commit.conventional'], s.game), /: 0 \(layer: project\.conf\)/);
  const common = () => JSON.parse(s.ok(['list', 'commit.conventional', '--json'], s.game)).rows[0].common;
  const before = common();
  s.ok(['set', 'commit.conventional', 'on', '--layer', 'project-local'], s.game);
  assert.equal(common(), before);
  assert.deepEqual([s.rows()[0].layer, s.rows()[0].project], ['project-local', s.game]);
  s.ok(['put-back', s.rows()[0].id, '--yes']);
  assert.match(s.ok(['get', 'commit.conventional'], s.game), /: 0 \(layer: project\.conf\)/);
  s.ok(['set', 'initiative.pr', 'on']);
  s.ok(['put-back', s.rows()[0].id, '--yes']);
  assert.deepEqual(short(s.rows())[0], ['initiative', 'computer', 'pr', null]);
  s.ok(['set', 'reports.report_day', 'utc']);
  const line = s.rows()[0];
  assert.deepEqual([line.path, line.layer, line.to], ['reports.report_day', 'config', 'utc']);
  s.ok(['put-back', line.id, '--yes']);
  assert.match(s.ok(['get', 'reports.report_day']), /layer: default/);
  for (const field of ['', 'customfield_1']) s.ok(['set', 'jira.sectorField', field]);
  s.ok(['put-back', s.rows()[0].id, '--yes']);
  assert.deepEqual(short(s.rows())[0], ['jira.sectorField', 'config', 'customfield_1', '']);
  assert.equal(s.ctl(['put-back', '0123456789ab']).status, 2);
});

test('a key is in the history only as saved, replaced or removed', () => {
  const s = station();
  const key = ['made', 'up', 'key', '123456789'].join('-');
  const own = (value) => s.script("const b = require(process.argv[1] + '/behaviour-config.js'); b.upsertConfEntries(b.confPath(), [['SOMEBODYS_OWN_NAME', process.argv[2]]]);", value);
  own(key);
  own(`${key}0`);
  s.script(`const store = require(process.argv[1] + '/secret-store.js');
    const ctx = { home: process.env.HOME, himmelRoot: process.env.HOME, projectRoot: process.env.HOME, env: process.env };
    store.write('TELEGRAM_BOT_TOKEN', '12345:' + process.argv[2].padEnd(35, 'x'), ctx);
    store.remove('TELEGRAM_BOT_TOKEN', ctx);
    store.remove('TELEGRAM_BOT_TOKEN', ctx);`, key);
  s.key('HIMMEL_VAULT_TOKEN', 'saved');
  for (const wrong of [['TELEGRAM_BOT_TOKEN', key], [`12345:${key}`.padEnd(70, 'x'), 'saved'], ['TELEGRAM_BOT_TOKEN']]) assert.throws(() => s.key(...wrong));
  assert.deepEqual(s.rows().map((r) => [r.path, r.secret, r.canPutBack]), [['HIMMEL_VAULT_TOKEN', 'saved', false], ['TELEGRAM_BOT_TOKEN', 'removed', false], ['TELEGRAM_BOT_TOKEN', 'replaced', false], ['SOMEBODYS_OWN_NAME', 'replaced', false], ['SOMEBODYS_OWN_NAME', 'saved', false]]);
  assert.ok(!fs.readFileSync(s.file, 'utf8').includes(key));
  assert.match(s.ctl(['put-back', s.rows()[1].id]).stderr, /never written down/);
});

test('putting back asks first, and a line that somebody changed in the file is no line', () => {
  const s = station();
  s.ok(['set', 'initiative.pr', 'on']);
  s.ok(['set', 'initiative.merge', 'on']);
  const r = s.ctl(['put-back', s.rows()[0].id]);
  assert.equal(r.status, 3);
  assert.match(r.stdout, /initiative goes back to pr, for this computer/);
  assert.match(s.ok(['put-back', s.rows()[0].id, '--yes', '--dry-run']), /initiative goes back to pr/);
  assert.equal(s.rows().length, 2);
  fs.writeFileSync(s.file, fs.readFileSync(s.file, 'utf8').replace('"from":"pr"', '"from":"public"'));
  assert.equal(s.rows().length, 1);
});

test('only the user can read the file, and it does not grow without an end', () => {
  const s = station();
  s.ok(['set', 'initiative.pr', 'on']);
  assert.equal(fs.statSync(s.file).mode & 0o777, 0o600);
  s.script(`const h = require(process.argv[1] + '/settings-history.js');
    const long = 'word '.repeat(300);
    for (let i = 0; i < 1000; i += 1) h.record([{ name: 'n' + i, layer: 'config', keys: ['n'], from: i, to: long }]);`);
  const sizes = [s.file, `${s.file}.1`].map((f) => fs.statSync(f));
  assert.ok(sizes.every((f) => f.size < 260 * 1024 && (f.mode & 0o777) === 0o600), JSON.stringify(sizes.map((f) => f.size)));
  const rows = s.rows();
  assert.equal(rows[0].path, 'n999');
  assert.ok(rows.length > 150 && !rows.some((r) => r.path === 'initiative'));
});

test('a history that cannot be written does not stop the save', () => {
  const s = station();
  fs.mkdirSync(s.file, { recursive: true });
  const r = s.ctl(['set', 'initiative.pr', 'on']);
  assert.equal(r.status, 0);
  assert.match(r.stderr, /the setting is saved, but the history/);
  fs.rmdirSync(s.file);
  assert.match(s.ok(['get', 'initiative.pr']), /on/);
});
