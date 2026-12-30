// Promise: unwire removes each user-scope item it claims and keeps the user's own settings.
'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const engine = require('../lib/install-engine.js');

const repo = path.resolve(__dirname, '..', '..', '..');
const manifest = JSON.parse(fs.readFileSync(path.join(repo, 'scripts', 'install', 'manifest.json'), 'utf8'));
const item = (id) => manifest.items.find((i) => i.id === id);
const NEW_ITEMS = ['station-env-keys', 'claude-plugins-pluginSet', 'himmel-ops-plugin', 'graphify-mcp'];

function fixture(t, settings) {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), 'unwire-'));
  t.after(() => fs.rmSync(home, { recursive: true, force: true }));
  const file = path.join(home, '.claude', 'settings.json');
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, JSON.stringify(settings || {}));
  const env = { HOME: home };
  return {
    home,
    env,
    file,
    read: () => JSON.parse(fs.readFileSync(file, 'utf8')),
    command: (id, scope = 'user') => engine.unwireCommand(item(id), { repoRoot: repo, scope, targetPath: home, env }),
  };
}

const run = (spec) => {
  assert.equal(spec.unrunnable, undefined);
  return engine.runUnwire(spec);
};

const hook = (name) => ({ hooks: [{ type: 'command', command: `bash /c/scripts/hooks/${name}.sh` }] });

test('a new descriptor runs its own commands, at user scope only', (t) => {
  const f = fixture(t);
  for (const id of NEW_ITEMS) {
    const spec = f.command(id);
    assert.ok(!spec.args.join(' ').includes('unwire-pretooluse-hooks.sh'), id);
    assert.ok(f.command(id, 'project').unrunnable, id);
    assert.equal(engine.unwireRunnable(item(id).unwire), true, id);
    assert.equal(engine.unwireRunnable(item(id).unwire, 'user'), true, id);
    assert.equal(engine.unwireRunnable(item(id).unwire, 'project'), false, id);
  }
});

test('station-env-keys deletes the three station keys and keeps the rest', (t) => {
  const f = fixture(t, { env: { HIMMEL_REPO: '/c', LUNA_VAULT_PATH: '/v', HANDOVER_DIR: '/h', KEEP: '1' } });
  assert.equal(run(f.command('station-env-keys')).ok, true);
  assert.deepEqual(f.read().env, { KEEP: '1' });
});

test('the settings strips delete the floor ids and the himmel marketplace only', (t) => {
  const f = fixture(t, {
    enabledPlugins: { 'himmel-ops@himmel': true, 'qmd@himmel': false, 'other@market': true },
    extraKnownMarketplaces: { himmel: {}, other: {} },
  });
  assert.equal(run(f.command('himmel-ops-plugin')).ok, true);
  assert.deepEqual(Object.keys(f.read().enabledPlugins), ['qmd@himmel', 'other@market']);
  assert.equal(run(f.command('claude-plugins-pluginSet')).ok, true);
  assert.deepEqual(f.read(), { enabledPlugins: { 'other@market': true }, extraKnownMarketplaces: { other: {} } });
});

test('the strip keys are the template floor', () => {
  const template = JSON.parse(fs.readFileSync(path.join(repo, 'docs', 'setup', 'settings-template.json'), 'utf8'));
  const floor = Object.entries(template.enabledPlugins).filter(([, on]) => on === true).map(([id]) => `/enabledPlugins/${id}`);
  const formerFloor = ['/enabledPlugins/graphify@himmel', '/enabledPlugins/himmel-guard@himmel'];
  assert.deepEqual(item('claude-plugins-pluginSet').unwire.keys, [...floor, ...formerFloor, '/extraKnownMarketplaces/himmel']);
});

test('graphify-mcp removes the user registration through claude', (t) => {
  const f = fixture(t);
  const bin = path.join(f.home, 'bin');
  const log = path.join(f.home, 'mcp.log');
  fs.mkdirSync(bin);
  fs.writeFileSync(path.join(bin, 'claude'), `#!/usr/bin/env bash\necho "$*" >> '${log}'\n`, { mode: 0o755 });
  const before = process.env.PATH;
  process.env.PATH = `${bin}${path.delimiter}${before}`;
  t.after(() => { process.env.PATH = before; });
  assert.equal(run(f.command('graphify-mcp')).ok, true);
  assert.equal(fs.readFileSync(log, 'utf8'), 'mcp remove -s user graphify\n');
});

test('wiring-pretooluse runs both of its commands', (t) => {
  const f = fixture(t, { hooks: { PreToolUse: [hook('block-read-secrets')], SessionEnd: [hook('end-session-wiki')] } });
  assert.equal(run(f.command('wiring-pretooluse')).ok, true);
  assert.doesNotMatch(JSON.stringify(f.read()), /block-read-secrets|end-session-wiki/);
});

test('wiring-statusline keeps only a non-himmel HUD gate value beside a custom statusLine', (t) => {
  const gate = { CLAUDE_HUD_ALLOW_EXTRA_CMD: '1' };
  const f = fixture(t, { env: gate, statusLine: { type: 'command', command: 'node /c/marketplace/plugins/claude-hud/dist/index.js' } });
  assert.equal(run(f.command('wiring-statusline')).ok, true);
  assert.deepEqual(f.read(), {});
  const mine = { type: 'command', command: 'mine' };
  fs.writeFileSync(f.file, JSON.stringify({ env: gate, statusLine: mine }));
  assert.equal(run(f.command('wiring-statusline')).ok, true);
  assert.deepEqual(f.read(), { statusLine: mine });
  fs.writeFileSync(f.file, JSON.stringify({ env: { CLAUDE_HUD_ALLOW_EXTRA_CMD: '0' }, statusLine: mine }));
  assert.equal(run(f.command('wiring-statusline')).ok, true);
  assert.deepEqual(f.read().env, { CLAUDE_HUD_ALLOW_EXTRA_CMD: '0' });
});

test('a failing first command stops the chain', (t) => {
  const f = fixture(t);
  const lib = path.join(f.home, 'scripts', 'lib');
  const marker = path.join(f.home, 'ran');
  fs.mkdirSync(lib, { recursive: true });
  fs.writeFileSync(path.join(lib, 'first.sh'), 'exit 1\n');
  fs.writeFileSync(path.join(lib, 'second.sh'), 'touch "$1"\n');
  const spec = engine.unwireCommand(
    { unwire: { type: 'script', cmds: ['first.sh {userSettings}', `second.sh ${marker}`] } },
    { repoRoot: f.home, scope: 'user', env: f.env },
  );
  assert.equal(run(spec).ok, false);
  assert.equal(fs.existsSync(marker), false);
});
