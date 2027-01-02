'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const crypto = require('node:crypto');
const { execFileSync, spawnSync } = require('node:child_process');

const LIB = path.join(__dirname, '..', 'lib');
const BIN = path.join(__dirname, '..', 'bin.js');
const LABEL = 'com.himmel.telegram-bridge';

const made = [];
test.after(() => { for (const d of made) fs.rmSync(d, { recursive: true, force: true }); });

function sandbox() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'bridge-persist-'));
  made.push(dir);
  const s = {
    dir,
    home: path.join(dir, 'home'),
    bin: path.join(dir, 'bin'),
    agents: path.join(dir, 'LaunchAgents'),
    units: path.join(dir, 'units'),
    log: path.join(dir, 'stub.log'),
    loaded: path.join(dir, 'loaded'),
    config: path.join(dir, 'config.json'),
  };
  for (const d of [s.home, s.bin, s.agents, s.units]) fs.mkdirSync(d, { recursive: true });
  const stub = (name, body) => {
    fs.writeFileSync(path.join(s.bin, name), `#!/bin/sh\necho "${name} $*" >> "$STUB_LOG"\n${body}\n`, { mode: 0o755 });
  };
  stub('launchctl', 'case "$1" in\n print) [ -f "$STUB_LOADED" ] && exit 0; exit 113;;\n bootstrap) [ -n "$STUB_BOOTSTRAP_FAIL" ] && grep -q "$STUB_BOOTSTRAP_FAIL" "$3" && exit 5; : > "$STUB_LOADED"; exit 0;;\n bootout) [ -n "$STUB_BOOTOUT_FAIL" ] && exit 1; rm -f "$STUB_LOADED"; exit 0;;\nesac\nexit 0');
  stub('plutil', 'case "$1" in -lint) [ -n "$STUB_PLUTIL_FAIL" ] && { echo "bad plist" >&2; exit 1; }; exit 0;; esac\nexit 0');
  stub('systemctl', 'case "$2" in\n is-enabled) [ -f "$STUB_LOADED" ] && exit 0; exit 1;;\n enable) : > "$STUB_LOADED"; exit 0;;\nesac\nexit 0');
  stub('loginctl', 'case "$1" in show-user) echo Linger=yes;; esac\nexit 0');
  s.env = Object.assign({}, process.env, {
    HOME: s.home,
    PATH: `${s.bin}${path.delimiter}${process.env.PATH}`,
    HIMMELCTL_LAUNCH_AGENTS_DIR: s.agents,
    HIMMELCTL_SYSTEMD_USER_UNIT_DIR: s.units,
    HIMMEL_LUNA_CONFIG_PATH: s.config,
    HIMMEL_CONFIG_AUDIT_ENV_FILE: path.join(dir, 'fixture.env'),
    STUB_LOG: s.log,
    STUB_LOADED: s.loaded,
  });
  delete s.env.CLAUDECODE;
  s.logLines = () => (fs.existsSync(s.log) ? fs.readFileSync(s.log, 'utf8').split('\n').filter(Boolean) : []);
  return s;
}

const runNode = (s, code, extraEnv) => JSON.parse(execFileSync(process.execPath, ['-e', code], { env: Object.assign({}, s.env, extraEnv), encoding: 'utf8' }));
const sha = (f) => crypto.createHash('sha256').update(fs.readFileSync(f)).digest('hex');
const install = (s, repoRoot, dryRun) => runNode(s, `console.log(JSON.stringify(require(${JSON.stringify(path.join(LIB, 'bridge-persistence.js'))}).installLaunchAgent({repoRoot:${JSON.stringify(repoRoot)},dryRun:${dryRun ? 'true' : 'false'}})))`);

test('installLaunchAgent_renders_repo_and_home', () => {
  const s = sandbox();
  const repo = '/tmp/some repo & co';
  const r = install(s, repo, false);
  assert.equal(r.ok, true, r.detail);
  const plist = path.join(s.agents, `${LABEL}.plist`);
  const text = fs.readFileSync(plist, 'utf8');
  assert.ok(!text.includes('@'), 'no placeholder is left in the rendered plist');
  assert.ok(text.includes('/tmp/some repo &amp; co/scripts/telegram/restart-bridge.sh'), 'the repo path is XML-escaped into ProgramArguments');
  assert.ok(text.includes(`${s.home}/Library/Logs/himmel-telegram-bridge.log`), 'HOME is rendered');
  assert.ok(text.includes(`<string>${s.home}/.bun/bin:`), 'the bun installer directory leads the agent PATH');
  assert.match(text, /<key>SuccessfulExit<\/key>\s*<false\/>/);
  assert.match(text, /<key>RunAtLoad<\/key>\s*<true\/>/);
  const boot = s.logLines().filter((l) => l.startsWith('launchctl bootstrap '));
  assert.equal(boot.length, 1);
  assert.ok(boot[0].endsWith(plist), 'bootstrap names the installed plist');
});

test('installLaunchAgent_lints_the_rendered_plist_with_plutil_before_bootstrap', () => {
  const s = sandbox();
  const r = install(s, '/srv/repo', false);
  assert.equal(r.ok, true, r.detail);
  const verbs = s.logLines().map((l) => l.split(' ').slice(0, 2).join(' '));
  assert.ok(verbs.includes('plutil -lint'), 'the rendered plist is linted');
  assert.ok(verbs.indexOf('plutil -lint') < verbs.indexOf('launchctl bootstrap'), 'lint runs before bootstrap');
});

test('installLaunchAgent_a_plist_that_fails_plutil_lint_is_never_written_or_bootstrapped', () => {
  const s = sandbox();
  const failed = runNode(s, `console.log(JSON.stringify(require(${JSON.stringify(path.join(LIB, 'bridge-persistence.js'))}).installLaunchAgent({repoRoot:'/srv/repo'})))`, { STUB_PLUTIL_FAIL: '1' });
  assert.equal(failed.ok, false);
  assert.match(failed.detail, /plutil -lint/);
  assert.equal(fs.existsSync(path.join(s.agents, `${LABEL}.plist`)), false, 'no plist is left behind');
  assert.deepEqual(fs.readdirSync(s.agents), [], 'no temp file is left behind');
  assert.equal(s.logLines().some((l) => l.startsWith('launchctl bootstrap ')), false);
});

test('installLaunchAgent_dry_run_writes_nothing', () => {
  const s = sandbox();
  const r = install(s, '/tmp/repo', true);
  assert.equal(r.ok, true);
  assert.ok(r.actions.some((a) => a.includes('launchctl bootstrap')));
  assert.equal(fs.existsSync(path.join(s.agents, `${LABEL}.plist`)), false);
  assert.deepEqual(s.logLines(), []);
});

test('installLaunchAgent_twice_changes_nothing', () => {
  const s = sandbox();
  install(s, '/tmp/repo', false);
  const plist = path.join(s.agents, `${LABEL}.plist`);
  const before = sha(plist);
  const r = install(s, '/tmp/repo', false);
  assert.equal(r.ok, true, r.detail);
  assert.equal(sha(plist), before);
  assert.equal(s.logLines().filter((l) => l.startsWith('launchctl bootstrap ')).length, 1, 'a loaded agent is not bootstrapped again');
});

test('installLaunchAgent_replaces_a_changed_plist_behind_a_loaded_job', () => {
  const s = sandbox();
  const plist = path.join(s.agents, `${LABEL}.plist`);
  install(s, '/tmp/repo-a', false);
  const r = install(s, '/tmp/repo-b', false);
  assert.equal(r.ok, true, r.detail);
  assert.ok(fs.readFileSync(plist, 'utf8').includes('/tmp/repo-b/scripts/telegram/restart-bridge.sh'));
  const verbs = s.logLines().map((l) => l.split(' ')[1]);
  assert.deepEqual(verbs.filter((v) => v === 'bootout' || v === 'bootstrap'), ['bootstrap', 'bootout', 'bootstrap'], 'the old job is booted out, then the new plist is bootstrapped');
});

test('installLaunchAgent_a_failed_bootout_leaves_the_plist_and_a_retry_reloads', () => {
  const s = sandbox();
  const plist = path.join(s.agents, `${LABEL}.plist`);
  install(s, '/tmp/repo-a', false);
  const before = sha(plist);
  const failed = runNode(s, `console.log(JSON.stringify(require(${JSON.stringify(path.join(LIB, 'bridge-persistence.js'))}).installLaunchAgent({repoRoot:'/tmp/repo-b'})))`, { STUB_BOOTOUT_FAIL: '1' });
  assert.equal(failed.ok, false);
  assert.match(failed.detail, /was NOT changed/);
  assert.equal(sha(plist), before, 'the old plist is still on disk');
  const retry = install(s, '/tmp/repo-b', false);
  assert.equal(retry.ok, true, retry.detail);
  assert.ok(fs.readFileSync(plist, 'utf8').includes('/tmp/repo-b/'), 'the retry installs the new bytes instead of reporting "already installed"');
  assert.notEqual(sha(plist), before);
});

const REPO_A = path.join(os.tmpdir(), 'standin-old');
const REPO_B = path.join(os.tmpdir(), 'standin-new');
const replaceWith = (s, env) => runNode(s, `console.log(JSON.stringify(require(${JSON.stringify(path.join(LIB, 'bridge-persistence.js'))}).installLaunchAgent({repoRoot:${JSON.stringify(REPO_B)}})))`, env);

test('installLaunchAgent_keeps_a_job_running_when_its_plist_is_missing', () => {
  const s = sandbox();
  fs.writeFileSync(s.loaded, '');
  const failed = replaceWith(s, {});
  assert.equal(failed.ok, false);
  assert.match(failed.detail, /rollback/);
  assert.ok(!s.logLines().some((l) => l.startsWith('launchctl bootout ')));
});

test('installLaunchAgent_refuses_to_replace_something_that_is_not_a_file', () => {
  const s = sandbox();
  const plist = path.join(s.agents, `${LABEL}.plist`);
  fs.mkdirSync(plist);
  const failed = replaceWith(s, {});
  assert.equal(failed.ok, false);
  assert.match(failed.detail, /Refusing to replace a non-file/);
  assert.equal(fs.statSync(plist).isDirectory(), true);
  assert.ok(!s.logLines().some((l) => /^launchctl boot/.test(l)));
});

test('installLaunchAgent_reports_a_plist_it_could_not_record', () => {
  const s = sandbox();
  const failed = runNode(s, `require(${JSON.stringify(path.join(LIB, 'provenance.js'))}).provRecord = () => { throw new Error('ledger is full'); };
    console.log(JSON.stringify(require(${JSON.stringify(path.join(LIB, 'bridge-persistence.js'))}).installLaunchAgent({repoRoot:${JSON.stringify(REPO_B)}})))`);
  assert.equal(failed.ok, false);
  assert.match(failed.detail, /could not finish recording the installation: ledger is full/);
});

test('installLaunchAgent_a_rejected_new_plist_leaves_the_running_job_loaded', () => {
  const s = sandbox();
  const plist = path.join(s.agents, `${LABEL}.plist`);
  install(s, REPO_A, false);
  const before = sha(plist);
  const failed = replaceWith(s, { STUB_PLUTIL_FAIL: '1' });
  assert.equal(failed.ok, false);
  assert.match(failed.detail, /plutil -lint/);
  assert.equal(fs.existsSync(s.loaded), true, 'the old job is still loaded');
  assert.ok(!s.logLines().some((l) => l.startsWith('launchctl bootout ')));
  assert.equal(sha(plist), before, 'the old plist is unchanged');
  assert.deepEqual(fs.readdirSync(s.agents), [`${LABEL}.plist`], 'no temp file is left behind');
});

test('installLaunchAgent_a_new_job_that_does_not_start_puts_the_old_one_back', () => {
  const s = sandbox();
  const plist = path.join(s.agents, `${LABEL}.plist`);
  install(s, REPO_A, false);
  fs.writeFileSync(plist, Buffer.from([0x62, 0x70, 0x6c, 0x69, 0x73, 0x74, 0x30, 0x30, 0xff, 0x80]));
  fs.chmodSync(plist, 0o600);
  const original = fs.statSync(plist);
  const before = sha(plist);
  const failed = replaceWith(s, { STUB_BOOTSTRAP_FAIL: 'standin-new' });
  assert.equal(failed.ok, false);
  assert.match(failed.detail, /old job was reloaded/);
  assert.equal(fs.existsSync(s.loaded), true, 'the old job is loaded again');
  assert.equal(sha(plist), before, 'the old plist is back on disk');
  assert.equal(fs.statSync(plist).ino, original.ino);
  assert.equal(fs.statSync(plist).mode, original.mode);
});

test('installLaunchAgent_leaves_another_replacement_alone', () => {
  const s = sandbox();
  const plist = path.join(s.agents, `${LABEL}.plist`);
  install(s, REPO_A, false);
  const before = sha(plist);
  fs.mkdirSync(`${plist}.install`);
  fs.unlinkSync(s.loaded);
  const failed = replaceWith(s, {});
  assert.equal(failed.ok, false);
  assert.match(failed.detail, /another installer/);
  assert.equal(sha(plist), before);
  assert.equal(fs.existsSync(s.loaded), false);
  assert.ok(fs.existsSync(`${plist}.install`));
});

const failingFs = (s, body) => runNode(s, `
const fs = require('fs');
${body}
console.log(JSON.stringify(require(${JSON.stringify(path.join(LIB, 'bridge-persistence.js'))}).installLaunchAgent({repoRoot:${JSON.stringify(REPO_B)}})));`);

test('installLaunchAgent_a_failed_rename_over_an_unwritable_plist_still_restarts_the_old_job', () => {
  const s = sandbox();
  install(s, REPO_A, false);
  const r = failingFs(s, `
fs.renameSync = () => { throw new Error('locked'); };
const write = fs.writeFileSync;
fs.writeFileSync = (f, ...a) => { if (String(f).endsWith('.plist')) throw new Error('locked'); return write(f, ...a); };`);
  assert.equal(r.ok, false);
  assert.match(r.detail, /old job was reloaded/);
  assert.equal(fs.existsSync(s.loaded), true);
});

test('installLaunchAgent_a_temp_file_that_cannot_be_removed_does_not_stop_the_restart', () => {
  const s = sandbox();
  install(s, REPO_A, false);
  const r = failingFs(s, `
fs.renameSync = () => { throw new Error('denied'); };
fs.rmSync = () => { throw new Error('denied'); };`);
  assert.equal(r.ok, false);
  assert.match(r.detail, /old job was reloaded/);
  assert.equal(fs.existsSync(s.loaded), true);
});

test('installLaunchAgent_refuses_a_missing_launchctl', () => {
  const s = sandbox();
  fs.unlinkSync(path.join(s.bin, 'launchctl'));
  const r = runNode(s, `console.log(JSON.stringify(require(${JSON.stringify(path.join(LIB, 'bridge-persistence.js'))}).installLaunchAgent({repoRoot:'/tmp/repo'})))`, { PATH: s.bin });
  assert.equal(r.ok, false);
  assert.match(r.detail, /launchctl/);
});

const probe = (s) => runNode(s, `
const probes = require(${JSON.stringify(path.join(LIB, 'probes.js'))});
const r = probes.runProbe({ id: 'bridge-persistence', probe: { type: 'bridge-persistence' } },
  { repoRoot: ${JSON.stringify(path.join(__dirname, '..', '..', '..'))}, targetPath: ${JSON.stringify(s.home)}, scope: 'user', platform: 'darwin', env: process.env });
console.log(JSON.stringify(r));`);

test('darwin_persistence_ok_when_loaded', () => {
  const s = sandbox();
  fs.writeFileSync(s.config, JSON.stringify({ version: 1, bridge: { enabled: true } }));
  let r = probe(s);
  assert.equal(r.actual, 'degraded');
  assert.match(r.detail, /not installed/);
  fs.writeFileSync(path.join(s.agents, `${LABEL}.plist`), '<plist/>');
  r = probe(s);
  assert.equal(r.actual, 'degraded');
  assert.match(r.detail, /not loaded/);
  fs.writeFileSync(s.loaded, '');
  r = probe(s);
  assert.equal(r.actual, 'present', r.detail);
  assert.match(r.detail, new RegExp(LABEL));
});

test('darwin_persistence_clean_absence_without_bridge_enabled', () => {
  const s = sandbox();
  const r = probe(s);
  assert.equal(r.actual, 'absent');
  assert.equal(r.cleanAbsence, true);
});

const bridgeEnable = (s, extra, platform) => {
  const r = spawnSync(process.execPath, [BIN, 'bridge', 'enable'].concat(extra || []), {
    env: Object.assign({}, s.env, platform ? { HIMMELCTL_PLATFORM: platform } : {}),
    encoding: 'utf8',
  });
  return { rc: r.status, out: r.stdout, err: r.stderr, json: (() => { try { return JSON.parse(r.stdout.trim().split('\n').pop()); } catch (_e) { return null; } })() };
};

test('bridge_enable_writes_flag_once', () => {
  const s = sandbox();
  const first = bridgeEnable(s);
  assert.equal(first.rc, 0, first.err + first.out);
  assert.equal(first.json.ok, true, first.out);
  assert.equal(JSON.parse(fs.readFileSync(s.config, 'utf8')).bridge.enabled, true);
  const before = sha(s.config);
  const second = bridgeEnable(s);
  assert.equal(second.rc, 0, second.err + second.out);
  assert.equal(second.json.ok, true);
  assert.equal(sha(s.config), before, 'the second run leaves the config byte-identical');
  assert.deepEqual(fs.readdirSync(s.dir).filter((f) => f.startsWith('config.json.')), [], 'and writes no backup');
});

test('bridge_enable_on_macos_installs_the_launch_agent', () => {
  const s = sandbox();
  const r = bridgeEnable(s, [], 'darwin');
  assert.equal(r.rc, 0, r.err + r.out);
  assert.equal(r.json.ok, true, r.out);
  assert.ok(fs.existsSync(path.join(s.agents, `${LABEL}.plist`)));
  assert.equal(JSON.parse(fs.readFileSync(s.config, 'utf8')).bridge.enabled, true);
});

test('bridge_enable_dry_run_changes_nothing', () => {
  const s = sandbox();
  const r = bridgeEnable(s, ['--dry-run'], 'darwin');
  assert.equal(r.rc, 0, r.err + r.out);
  assert.equal(r.json.ok, true);
  assert.ok(r.json.actions.length >= 2);
  assert.equal(fs.existsSync(s.config), false);
  assert.equal(fs.existsSync(path.join(s.agents, `${LABEL}.plist`)), false);
  assert.deepEqual(s.logLines(), []);
});

test('bridge_enable_rejects_another_verb', () => {
  const s = sandbox();
  const r = spawnSync(process.execPath, [BIN, 'bridge', 'bogus'], { env: s.env, encoding: 'utf8' });
  assert.equal(r.status, 2);
});

const bridgeDisable = (s, extra, platform, extraEnv) => {
  const r = spawnSync(process.execPath, [BIN, 'bridge', 'disable'].concat(extra || []), {
    env: Object.assign({}, s.env, platform ? { HIMMELCTL_PLATFORM: platform } : {}, extraEnv || {}),
    encoding: 'utf8',
  });
  return { rc: r.status, out: r.stdout, err: r.stderr, json: (() => { try { return JSON.parse(r.stdout.trim().split('\n').pop()); } catch (_e) { return null; } })() };
};
const bridgeFlag = (s) => JSON.parse(fs.readFileSync(s.config, 'utf8')).bridge.enabled;

test('bridge_disable_on_macos_undoes_enable', () => {
  const s = sandbox();
  assert.equal(bridgeEnable(s, [], 'darwin').rc, 0);
  const plist = path.join(s.agents, `${LABEL}.plist`);
  assert.ok(fs.existsSync(plist) && fs.existsSync(s.loaded));
  const r = bridgeDisable(s, [], 'darwin');
  assert.equal(r.rc, 0, r.err + r.out);
  assert.equal(r.json.ok, true, r.out);
  assert.equal(fs.existsSync(plist), false, 'the plist enable wrote is gone');
  assert.equal(fs.existsSync(s.loaded), false, 'the job enable loaded is booted out');
  assert.equal(bridgeFlag(s), false, 'bridge.enabled is back to false');
  assert.ok(s.logLines().some((l) => l.startsWith('launchctl bootout ')));
});

test('bridge_disable_on_linux_undoes_enable', () => {
  const s = sandbox();
  assert.equal(bridgeEnable(s, [], 'linux').rc, 0);
  const unit = path.join(s.units, 'telegram-bridge.service');
  assert.ok(fs.existsSync(unit));
  const r = bridgeDisable(s, [], 'linux');
  assert.equal(r.rc, 0, r.err + r.out);
  assert.equal(r.json.ok, true, r.out);
  assert.equal(fs.existsSync(unit), false, 'the unit file enable wrote is gone');
  assert.equal(bridgeFlag(s), false);
  assert.ok(s.logLines().some((l) => l.startsWith('systemctl --user disable --now telegram-bridge.service')));
  assert.equal(s.logLines().some((l) => l.startsWith('loginctl disable-linger')), false, 'linger is left as it was');
});

test('bridge_disable_twice_is_a_no_op_the_second_time', () => {
  const s = sandbox();
  bridgeEnable(s, [], 'darwin');
  assert.equal(bridgeDisable(s, [], 'darwin').rc, 0);
  const before = sha(s.config);
  const again = bridgeDisable(s, [], 'darwin');
  assert.equal(again.rc, 0, again.err + again.out);
  assert.equal(again.json.ok, true);
  assert.deepEqual(again.json.actions, []);
  assert.equal(sha(s.config), before, 'the second run leaves the config byte-identical');
  assert.equal(s.logLines().filter((l) => l.startsWith('launchctl bootout ')).length, 1, 'nothing is booted out twice');
});

test('bridge_disable_on_a_machine_that_never_enabled_changes_nothing', () => {
  const s = sandbox();
  const r = bridgeDisable(s, [], 'darwin');
  assert.equal(r.rc, 0, r.err + r.out);
  assert.equal(r.json.ok, true);
  assert.equal(fs.existsSync(s.config), false, 'no config is created just to say false');
});

test('bridge_disable_leaves_the_flag_when_the_bootout_fails', () => {
  const s = sandbox();
  bridgeEnable(s, [], 'darwin');
  const r = bridgeDisable(s, [], 'darwin', { STUB_BOOTOUT_FAIL: '1' });
  assert.equal(r.rc, 1);
  assert.ok(fs.existsSync(path.join(s.agents, `${LABEL}.plist`)), 'the plist stays while the job may still run');
  assert.equal(bridgeFlag(s), true, 'the flag is not flipped while the bridge is still running');
});

test('bridge_disable_stops_the_bridge_even_when_the_config_is_unreadable', () => {
  const s = sandbox();
  assert.equal(bridgeEnable(s, [], 'darwin').rc, 0);
  assert.ok(fs.existsSync(path.join(s.agents, `${LABEL}.plist`)) && fs.existsSync(s.loaded), 'there is a running service to stop');
  fs.writeFileSync(s.config, '{ not json');
  const r = bridgeDisable(s, [], 'darwin');
  assert.equal(r.rc, 1, 'the unreadable config is reported, not hidden');
  assert.match(r.json.detail, /cannot read/);
  assert.equal(fs.existsSync(path.join(s.agents, `${LABEL}.plist`)), false, 'the plist is removed anyway');
  assert.equal(fs.existsSync(s.loaded), false, 'and the job is booted out anyway');
});

test('bridge_disable_boots_out_a_plist_launchd_would_not_confirm_as_loaded', () => {
  const s = sandbox();
  fs.writeFileSync(path.join(s.agents, `${LABEL}.plist`), '<plist/>');
  const r = bridgeDisable(s, [], 'darwin');
  assert.equal(r.rc, 0, r.err + r.out);
  assert.ok(s.logLines().some((l) => l.startsWith('launchctl bootout ')), 'bootout is attempted whenever a plist exists');
  assert.equal(fs.existsSync(path.join(s.agents, `${LABEL}.plist`)), false);
});

test('bridge_disable_fails_when_bootout_fails_for_a_job_print_could_not_confirm', () => {
  const s = sandbox();
  fs.writeFileSync(path.join(s.agents, `${LABEL}.plist`), '<plist/>');
  const r = bridgeDisable(s, [], 'darwin', { STUB_BOOTOUT_FAIL: '1' });
  assert.equal(r.rc, 1, 'a bootout that fails without saying "not found" is not success');
  assert.ok(fs.existsSync(path.join(s.agents, `${LABEL}.plist`)), 'the plist stays');
});

test('bridge_disable_dry_run_changes_nothing', () => {
  const s = sandbox();
  bridgeEnable(s, [], 'darwin');
  const cfgBefore = sha(s.config);
  const logBefore = s.logLines().length;
  const r = bridgeDisable(s, ['--dry-run'], 'darwin');
  assert.equal(r.rc, 0, r.err + r.out);
  assert.equal(r.json.ok, true);
  assert.ok(r.json.actions.length >= 2);
  assert.ok(fs.existsSync(path.join(s.agents, `${LABEL}.plist`)));
  assert.equal(sha(s.config), cfgBefore);
  assert.equal(s.logLines().length, logBefore);
});

test('bridge_rejects_two_verbs', () => {
  const s = sandbox();
  const r = spawnSync(process.execPath, [BIN, 'bridge', 'enable', 'disable'], { env: s.env, encoding: 'utf8' });
  assert.equal(r.status, 2);
});
