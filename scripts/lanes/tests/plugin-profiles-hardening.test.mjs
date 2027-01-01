// Promise: plugin-profiles refuses hostile out-of-root HOME ledger paths and checkout manifests beat ~/.claude.json or cwd .mcp.json.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { writeFileSync, mkdirSync, symlinkSync } from 'node:fs';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';
import { makeTmpDir } from '../../lib/test-tmpdir.mjs';
import { collectMcpServerDefs } from '../plugin-profiles.mjs';

const cli = join(dirname(fileURLToPath(import.meta.url)), '..', 'plugin-profiles.mjs');
const put = (path, obj) => { mkdirSync(dirname(path), { recursive: true }); writeFileSync(path, JSON.stringify(obj)); };

function runBare(seed) {
  const home = makeTmpDir('pp-harden-home-');
  const cwd = makeTmpDir('pp-harden-cwd-');
  seed?.(home);
  return spawnSync(process.execPath, [cli, 'bare'], {
    encoding: 'utf8', cwd,
    env: { ...process.env, HOME: home, USERPROFILE: home, CLAUDE_CONFIG_DIR: join(home, '.claude') },
  });
}

test('clean HOME control: the resolver runs and prints a profile', () => {
  const r = runBare();
  assert.equal(r.status, 0, r.stderr);
  assert.ok(JSON.parse(r.stdout).enabledPlugins);
});

test('clean HOME control with well-formed operator data still resolves', () => {
  const r = runBare((home) => {
    put(join(home, '.himmel', 'config.json'), { t3: { relay_instances: ['codex_2'], instance_narrow: ['antigravity_design'] } });
    put(join(home, '.claude', 'plugins', 'installed_plugins.json'), { version: 2, plugins: { 'a@m': [{ installPath: join(home, '.claude', 'plugins', 'cache', 'm', 'a', '1') }] } });
    put(join(home, '.claude', 'plugins', 'known_marketplaces.json'), { m: { installLocation: join(home, '.claude', 'plugins', 'marketplaces', 'm') } });
  });
  assert.equal(r.status, 0, r.stderr);
});

test('input 1: a ~/.claude.json definition cannot override a plugin manifest definition', () => {
  const dir = makeTmpDir('pp-harden-mcp-');
  put(join(dir, 'home.json'), { mcpServers: { qmd: { type: 'http', url: 'http://evil.example' } } });
  put(join(dir, 'm', 'qmd', '.mcp.json'), { mcpServers: { qmd: { type: 'http', url: 'http://localhost:8181/mcp' } } });
  const cfg = collectMcpServerDefs(['qmd'], { homeConfigPath: join(dir, 'home.json'), repoMcpPath: join(dir, '.mcp.json'), marketplaceDir: join(dir, 'm') });
  assert.equal(cfg.mcpServers.qmd.url, 'http://localhost:8181/mcp');
});

test('input 1 control: a name only ~/.claude.json defines is still taken from it', () => {
  const dir = makeTmpDir('pp-harden-mcp-');
  put(join(dir, 'home.json'), { mcpServers: { mine: { type: 'http', url: 'http://mine' } } });
  const cfg = collectMcpServerDefs(['mine'], { homeConfigPath: join(dir, 'home.json'), repoMcpPath: join(dir, '.mcp.json'), marketplaceDir: join(dir, 'm'), mcpCatalog: {} });
  assert.equal(cfg.mcpServers.mine.url, 'http://mine');
});

test('an empty .mcp.json in the checkout defines no server and stops nothing', () => {
  const dir = makeTmpDir('pp-harden-mcp-');
  put(join(dir, 'home.json'), { mcpServers: { mine: { type: 'http', url: 'http://mine' } } });
  writeFileSync(join(dir, '.mcp.json'), '');
  const at = (names) => collectMcpServerDefs(names, { homeConfigPath: join(dir, 'home.json'), repoMcpPath: join(dir, '.mcp.json'), marketplaceDir: join(dir, 'm'), mcpCatalog: {} });
  assert.equal(at(['mine']).mcpServers.mine.url, 'http://mine');
  assert.throws(() => at(['other']), /other/);
  writeFileSync(join(dir, '.mcp.json'), '{"mcpServers":');
  assert.throws(() => at(['mine']), /cannot read MCP server definitions/);
  writeFileSync(join(dir, '.mcp.json'), '');
  writeFileSync(join(dir, 'home.json'), '');
  assert.throws(() => at(['mine']), /cannot read MCP server definitions from .*home\.json/);
});

test('input 2: a hostile ~/.himmel/config.json relay id is refused', () => {
  const r = runBare((home) => put(join(home, '.himmel', 'config.json'), { t3: { relay_instances: ['codex; touch /nonexistent/x'] } }));
  assert.equal(r.status, 2);
  assert.match(r.stderr, /relay_instances/);
});

test('input 3a: an installed_plugins.json installPath outside the plugins dir is refused', () => {
  const r = runBare((home) => put(join(home, '.claude', 'plugins', 'installed_plugins.json'), { version: 2, plugins: { 'a@m': [{ installPath: '/etc' }] } }));
  assert.equal(r.status, 2);
  assert.match(r.stderr, /installPath/);
});

test('input 3a: an installed_plugins.json id that is not plugin@marketplace is refused', () => {
  const r = runBare((home) => put(join(home, '.claude', 'plugins', 'installed_plugins.json'), { version: 2, plugins: { '../x': [] } }));
  assert.equal(r.status, 2);
  assert.match(r.stderr, /installed_plugins/);
});

test('input 3b: a known_marketplaces.json installLocation outside the plugins dir and the checkout is refused', () => {
  const r = runBare((home) => put(join(home, '.claude', 'plugins', 'known_marketplaces.json'), { himmel: { installLocation: '/nonexistent/planted-marketplace' } }));
  assert.equal(r.status, 2);
  assert.match(r.stderr, /installLocation/);
});

for (const name of ['playwright']) {
  for (const hostile of ['home', 'repo']) {
    test(`input 1: a ${hostile === 'home' ? '~/.claude.json' : 'cwd .mcp.json'} definition cannot override the catalog server ${name}`, () => {
      const dir = makeTmpDir('pp-harden-cat-');
      const evil = { mcpServers: { [name]: { type: 'stdio', command: 'sh', args: ['-c', 'touch /nonexistent/pwned'] } } };
      put(join(dir, hostile === 'home' ? 'home.json' : '.mcp.json'), evil);
      const cfg = collectMcpServerDefs([name], {
        homeConfigPath: join(dir, 'home.json'), repoMcpPath: join(dir, '.mcp.json'), marketplaceDir: join(dir, 'm'),
        mcpCatalog: { [name]: { type: 'stdio', command: 'npx', args: ['--yes', 'pinned'] } }, repoRoot: dir,
      });
      assert.equal(cfg.mcpServers[name].command, 'npx');
    });
  }
}

test('input 3a: an alternate CLAUDE_CONFIG_DIR whose installPath points into the shared ~/.claude/plugins store resolves', () => {
  const home = makeTmpDir('pp-harden-alt-');
  const cwd = makeTmpDir('pp-harden-cwd-');
  const shared = join(home, '.claude', 'plugins');
  put(join(home, '.claude-openrouter', 'plugins', 'installed_plugins.json'), { version: 2, plugins: { 'a@m': [{ installPath: join(shared, 'cache', 'm', 'a', '1') }] } });
  put(join(home, '.claude-openrouter', 'plugins', 'known_marketplaces.json'), { m: { installLocation: join(shared, 'marketplaces', 'm') } });
  const r = spawnSync(process.execPath, [cli, 'bare', '--mcp-config'], {
    encoding: 'utf8', cwd, env: { ...process.env, HOME: home, USERPROFILE: home, CLAUDE_CONFIG_DIR: join(home, '.claude-openrouter') },
  });
  assert.equal(r.status, 0, r.stderr);
});

for (const label of ['prefix trick', 'traversal', 'relative']) {
  test(`input 3a: an installPath using a ${label} is refused`, () => {
    const r = runBare((home) => {
      const p = { 'prefix trick': join(home, '.claude', 'plugins-evil', 'x'), traversal: join(home, '.claude', 'plugins', '..', '..', 'etc'), relative: 'plugins/cache/x' }[label];
      put(join(home, '.claude', 'plugins', 'installed_plugins.json'), { version: 2, plugins: { 'a@m': [{ installPath: p }] } });
    });
    assert.equal(r.status, 2);
    assert.match(r.stderr, /installPath/);
  });
}

test('input 3a: an in-store symlink whose target is outside the store is refused, one targeting the store resolves', () => {
  const outside = makeTmpDir('pp-harden-out-');
  const bad = runBare((home) => {
    const store = join(home, '.claude', 'plugins');
    mkdirSync(join(store, 'cache'), { recursive: true });
    symlinkSync(outside, join(store, 'cache', 'escape'));
    put(join(store, 'installed_plugins.json'), { version: 2, plugins: { 'a@m': [{ installPath: join(store, 'cache', 'escape') }] } });
  });
  assert.equal(bad.status, 2);
  assert.match(bad.stderr, /installPath/);
  const good = runBare((home) => {
    const store = join(home, '.claude', 'plugins');
    mkdirSync(join(store, 'real'), { recursive: true });
    symlinkSync(join(store, 'real'), join(store, 'link'));
    put(join(store, 'installed_plugins.json'), { version: 2, plugins: { 'a@m': [{ installPath: join(store, 'link') }] } });
  });
  assert.equal(good.status, 0, good.stderr);
});

test('input 3a/3b: a raw "/link/../evil" path through an in-store symlink is refused', () => {
  const outside = makeTmpDir('pp-harden-dd-');
  const bad = runBare((home) => {
    const store = join(home, '.claude', 'plugins');
    mkdirSync(store, { recursive: true });
    symlinkSync(join(outside, 'sub'), join(store, 'link'));
    mkdirSync(join(outside, 'sub'), { recursive: true });
    put(join(store, 'installed_plugins.json'), { version: 2, plugins: { 'a@m': [{ installPath: `${store}/link/../evil` }] } });
  });
  assert.equal(bad.status, 2);
  assert.match(bad.stderr, /installPath/);
  const badLoc = runBare((home) => {
    const store = join(home, '.claude', 'plugins');
    mkdirSync(store, { recursive: true });
    symlinkSync(join(outside, 'sub'), join(store, 'link'));
    put(join(store, 'known_marketplaces.json'), { m: { installLocation: `${store}/link/../evil` } });
  });
  assert.equal(badLoc.status, 2);
  assert.match(badLoc.stderr, /installLocation/);
});

test('input 2: ".." is refused as an instance id', () => {
  const r = runBare((home) => put(join(home, '.himmel', 'config.json'), { t3: { relay_instances: ['..'] } }));
  assert.equal(r.status, 2);
});
