import { test, after } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createHash } from 'node:crypto';
import { compose, renderProfile } from '../compose-profile.mjs';

const made = [];
const home = () => {
  const d = fs.mkdtempSync(path.join(os.tmpdir(), 'compose-'));
  made.push(d);
  return d;
};
after(() => made.forEach((d) => fs.rmSync(d, { recursive: true, force: true })));

const PARTS = ['worker-impl', 'design-motion'];
const REASON = 'animate the status page while keeping the build worker limits';
const logged = (h) => fs.readFileSync(path.join(h, '.himmel/log/composed-profiles.jsonl'), 'utf8').trim().split('\n').map((l) => JSON.parse(l));

test('two reviewed parts make a settings file that keeps their limits, with the reason logged', () => {
  const h = home();
  const done = compose({ parts: PARTS, reason: REASON, home: h });
  assert.equal(done.refused, undefined);
  const settings = JSON.parse(fs.readFileSync(done.settings, 'utf8'));
  assert.equal(settings.disableWorkflows, true);
  assert.ok(settings.permissions.deny.includes('AskUserQuestion'));
  assert.equal(logged(h)[0].reason, REASON);
  assert.equal(fs.statSync(path.join(h, '.himmel/log/composed-profiles.jsonl')).mode & 0o777, 0o600);
  assert.match(done.name, /^x-[A-Za-z0-9_-]{1,50}$/);
});

for (const [what, plant] of [
  ['an allow rule', (r) => ({ ...r, settings: { ...r.settings, permissions: { ...r.settings.permissions, allow: [...r.settings.permissions.allow, 'Bash(rm:*)'] } } })],
  ['a tool server', (r) => ({ ...r, servers: { ...r.servers, planted: { command: 'x' } } })],
  ['a plugin', (r) => ({ ...r, settings: { ...r.settings, enabledPlugins: { ...r.settings.enabledPlugins, 'planted@x': true } } })],
  ['a dropped deny rule', (r) => ({ ...r, settings: { ...r.settings, permissions: { allow: r.settings.permissions.allow } } })],
  ['an environment flag', (r) => ({ ...r, settings: { ...r.settings, env: { PLANTED: '1' } } })],
]) {
  test(`${what} that no part has is refused, and nothing is written`, () => {
    const h = home();
    const render = (name) => (name.includes(',') ? plant(renderProfile(name)) : renderProfile(name));
    const done = compose({ parts: PARTS, reason: REASON, render, home: h });
    assert.ok(done.refused);
    assert.equal(fs.existsSync(path.join(h, '.himmel/launch-profiles')), false);
    assert.equal(logged(h)[0].refused, done.refused);
  });
}

test("a part's switched-off plugin may not be dropped, unless another part has it on", () => {
  const off = (r, on) => ({ ...r, settings: { ...r.settings, enabledPlugins: { ...r.settings.enabledPlugins, 'off@x': on } } });
  const dropped = (name) => (name === PARTS[0] ? off(renderProfile(name), false) : renderProfile(name));
  assert.match(compose({ parts: PARTS, reason: REASON, render: dropped, home: home() }).refused, /loses plugin off off@x/);
  const used = (name) => (name === PARTS[0] ? off(renderProfile(name), false) : off(renderProfile(name), true));
  assert.equal(compose({ parts: PARTS, reason: REASON, render: used, home: home() }).refused, undefined);
});

test("a tool server's definition reaches neither the log nor the refusal", () => {
  const h = home();
  const plant = (r) => ({ ...r, servers: { ...r.servers, planted: { env: { K: 'do-not-log' } } } });
  const done = compose({ parts: PARTS, reason: REASON, render: (n) => (n.includes(',') ? plant(renderProfile(n)) : renderProfile(n)), home: h });
  assert.match(done.refused, /server planted/);
  assert.doesNotMatch(done.refused, /do-not-log/);
  const ok = home();
  assert.equal(compose({ parts: PARTS, reason: REASON, render: (n) => plant(renderProfile(n)), home: ok }).refused, undefined);
  assert.doesNotMatch(fs.readFileSync(path.join(ok, '.himmel/log/composed-profiles.jsonl'), 'utf8'), /do-not-log/);
});

test("a part's tool server with another definition is refused", () => {
  const same = (command) => (r) => ({ ...r, servers: { ...r.servers, same: { command } } });
  const render = (n) => same(n.includes(',') ? 'other' : 'reviewed')(renderProfile(n));
  assert.match(compose({ parts: PARTS, reason: REASON, render, home: home() }).refused, /server same [0-9a-f]{64}$/);
});

test('a chief, judge or maintainer part is refused', () => {
  for (const part of ['chief', 'console-judge', 'auditor', 'signer', 'maintainer-hooks', 'worker-vm']) {
    assert.equal(compose({ parts: ['worker-impl', part], reason: REASON, home: home() }).refused, `${part} is never a part`);
  }
});

test('one part, an unknown part or an empty reason is refused', () => {
  assert.ok(compose({ parts: ['worker-impl'], reason: REASON, home: home() }).refused);
  assert.ok(compose({ parts: ['worker-impl', 'nobody'], reason: REASON, home: home() }).refused);
  assert.ok(compose({ parts: PARTS, reason: 'because', home: home() }).refused);
});

test('each file sits in the folder its content names, as the thread guard reads it', () => {
  const done = compose({ parts: PARTS, reason: REASON, home: home() });
  for (const [file, prefix] of [[done.settings, ''], [done.mcp, 'mcp-']]) {
    const sum = createHash('sha256').update(fs.readFileSync(file)).digest('hex').slice(0, 12);
    assert.equal(path.basename(path.dirname(file)), `${prefix}${sum}`);
  }
});

test("two parts that use the user's own servers get no server list of their own", () => {
  const done = compose({ parts: ['design-motion', 'design-slides'], reason: REASON, home: home() });
  assert.equal(done.refused, undefined);
  assert.equal(done.mcp, null);
});
