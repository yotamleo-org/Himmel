import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { compare } from '../rights-compare.mjs';

const file = (root, path, body) => {
  mkdirSync(dirname(join(root, path)), { recursive: true });
  writeFileSync(join(root, path), typeof body === 'string' ? body : JSON.stringify(body));
};

function fixture(t, plugins = {}) {
  const root = mkdtempSync(join(tmpdir(), 'rights-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const installed = {};
  for (const [name, files] of Object.entries({ floor: {}, extra: {}, ...plugins })) {
    const dir = join(root, 'cache', name);
    mkdirSync(dir, { recursive: true });
    for (const [path, body] of Object.entries(files)) file(dir, path, body);
    installed[`${name}@m`] = [{ scope: 'user', installPath: dir }];
  }
  file(root, 'installed_plugins.json', { plugins: installed });
  return root;
}

const rule = 'Bash(bash scripts/check-ci.sh:*)';
function registry(fold = {}, target = {}) {
  return {
    floor: ['floor@m'],
    base: ['floor@m'],
    catalog: ['floor@m', 'extra@m'],
    gateAllow: [rule],
    mcpCatalog: { one: { command: 'one' }, two: { command: 'two' } },
    profiles: {
      keep: { gateAllow: true, enable: [], mcpServers: ['one'], ...target },
      old: { gateAllow: true, enable: [], mcpServers: ['one'], t3Entry: false, replacedBy: 'keep', ...fold },
    },
  };
}
const run = (reg, plugins, opts = {}) => compare({ registry: reg, plugins, exempt: new Set(), ...opts })[0].wider;

test('equal rights with more skills is not wider', (t) => {
  assert.deepEqual(run(registry({}, { enable: ['extra@m'] }), fixture(t)), []);
});

test('one extra allow rule on the target is wider', (t) => {
  const reg = registry({ gateAllow: false });
  assert.deepEqual(run(reg, fixture(t)), [`allow ${rule}`]);
});

test('one extra tool server on the target is wider', (t) => {
  const wider = run(registry({}, { mcpServers: ['one', 'two'] }), fixture(t));
  assert.equal(wider.length, 1);
  assert.match(wider[0], /^server list two /);
});

test('a tool server a plugin manifest brings is wider', (t) => {
  const plugins = fixture(t, { extra: { '.claude-plugin/plugin.json': { mcpServers: './s.json' }, 's.json': { mcpServers: { far: { url: 'u' } } } } });
  const wider = run(registry({}, { enable: ['extra@m'] }), plugins);
  assert.equal(wider.length, 1);
  assert.match(wider[0], /^server extra@m far /);
});

test('a plugin hook and a skill header grant are wider', (t) => {
  const plugins = fixture(t, {
    extra: {
      'hooks/hooks.json': { hooks: { Stop: [{ hooks: [{ type: 'command', command: 'x' }] }] } },
      'skills/s/SKILL.md': '---\nname: s\nallowed-tools: Bash\n---\nbody\n',
    },
  });
  const wider = run(registry({}, { enable: ['extra@m'] }), plugins);
  assert.equal(wider.length, 2);
  assert.match(wider.join('\n'), /hook extra@m Stop /);
  assert.match(wider.join('\n'), /grant extra@m skills\/s\/SKILL\.md allowed-tools: Bash/);
});

test('a plugin hook the replacement loses is wider', (t) => {
  const plugins = fixture(t, { extra: { 'hooks/hooks.json': { hooks: { Stop: [{ hooks: [{ type: 'command', command: 'x' }] }] } } } });
  const wider = run(registry({ enable: ['extra@m'] }), plugins);
  assert.equal(wider.length, 1);
  assert.match(wider[0], /^loses hook extra@m Stop /);
});

test('a skill header grant under a quoted key is wider', (t) => {
  const plugins = fixture(t, { extra: { 'skills/s/SKILL.md': '---\nname: s\n"allowed-tools": Bash\n---\nbody\n' } });
  const wider = run(registry({}, { enable: ['extra@m'] }), plugins);
  assert.equal(wider.length, 1);
  assert.match(wider[0], /^grant extra@m skills\/s\/SKILL\.md "allowed-tools": Bash/);
});

test('a lost deny rule and a lost worker mark are wider', (t) => {
  const reg = registry({ denyTools: ['CronCreate'] });
  assert.deepEqual(run(reg, fixture(t)), ['loses deny CronCreate']);
  assert.deepEqual(run(registry(), fixture(t), { exempt: new Set(['keep']) }), ['loses worker mark']);
});

test('a surviving entry is held to its older self', (t) => {
  const before = registry();
  const after = registry({}, { mcpServers: ['one', 'two'] });
  delete before.profiles.old;
  delete after.profiles.old;
  const [row] = compare({ registry: after, before, plugins: fixture(t), exempt: new Set() });
  assert.equal(row.from, 'keep (before)');
  assert.equal(row.wider.length, 1);
});

test('a plugin that cannot be read and an unknown manifest field refuse', (t) => {
  const reg = registry({}, { enable: ['extra@m'] });
  const unknown = fixture(t, { extra: { '.claude-plugin/plugin.json': { somethingNew: 1 } } });
  assert.throws(() => run(reg, unknown), /does not know/);
  const gone = fixture(t);
  rmSync(join(gone, 'cache', 'extra'), { recursive: true });
  assert.throws(() => run(reg, gone), /not installed/);
});

test('Antigravity: an added server and a lost guard scope are wider', (t) => {
  const antigravity = {
    profiles: {
      worker: { replacedBy: 'bus', t3Entry: false },
      bus: { catalogMcpServers: ['extra-server'] },
    },
  };
  const rows = compare({ registry: { profiles: {} }, antigravity, plugins: fixture(t), exempt: new Set() });
  assert.deepEqual(rows[0].wider, ['server extra-server', 'loses the workflow guards in every folder']);
});
