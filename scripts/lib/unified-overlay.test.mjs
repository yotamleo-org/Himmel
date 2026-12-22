// Promise: the unified overlay reader never picks one of two differing sources silently.
// unified-overlay.test.mjs: the unified config.json overlay reader: unified key first, one-release legacy
// fallback when it is absent, a loud refusal when both are set and differ.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, writeFileSync, rmSync } from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { createRequire } from 'node:module';

const require = createRequire(import.meta.url);
const u = require('./unified-overlay.cjs');

function withConfig(text, fn) {
  const dir = mkdtempSync(join(tmpdir(), 'uo-'));
  const file = join(dir, 'config.json');
  if (text !== null) writeFileSync(file, text);
  try { return fn({ HIMMEL_LUNA_CONFIG_PATH: file }); } finally { rmSync(dir, { recursive: true, force: true }); }
}

test('absent config.json: no unified value', () => {
  withConfig(null, (env) => assert.equal(u.unifiedLeaf('overlays.lanes', env), undefined));
});

test('unified leaf is read by dotted path', () => {
  withConfig('{"egress":{"firecrawl_base_url":"https://fc.example"}}', (env) => {
    assert.equal(u.unifiedLeaf('egress.firecrawl_base_url', env), 'https://fc.example');
    assert.equal(u.unifiedLeaf('egress.nothing', env), undefined);
  });
});

test('malformed config.json is refused, never read as absent', () => {
  withConfig('{nope', (env) => assert.throws(() => u.unifiedLeaf('overlays.lanes', env), /config\.json.*not valid JSON/));
});

test('an empty overlay record counts as unset', () => {
  withConfig('{"overlays":{"lanes":{},"critics":{}}}', (env) => {
    assert.equal(u.unifiedOverlay('lanes', env), undefined);
    assert.equal(u.unifiedOverlay('critics', env), undefined);
  });
});

test('pick: unified wins when legacy is absent, legacy is the fallback when unified is absent', () => {
  assert.deepEqual(u.pick({ unified: { a: 1 }, legacy: undefined, label: 'x' }), { value: { a: 1 }, from: 'unified' });
  assert.deepEqual(u.pick({ unified: undefined, legacy: { a: 2 }, label: 'x' }), { value: { a: 2 }, from: 'legacy' });
  assert.deepEqual(u.pick({ unified: undefined, legacy: undefined, label: 'x' }), { value: undefined, from: null });
});

test('pick: both set and equal (key order aside) is fine; both set and different is a conflict', () => {
  assert.equal(u.pick({ unified: { a: 1, b: 2 }, legacy: { b: 2, a: 1 }, label: 'x' }).from, 'unified');
  assert.throws(() => u.pick({ unified: { a: 1 }, legacy: { a: 2 }, label: 'overlays.lanes vs lanes.local.json' }),
    (e) => e.code === 'ECONFLICT' && /overlays\.lanes vs lanes\.local\.json/.test(e.message));
});

test('a present overlay that is not an object is refused, never read as absent', () => {
  withConfig('{"overlays":{"lanes":[]}}', (env) => {
    assert.throws(() => u.unifiedOverlay('lanes', env), (e) => e.code === 'EUNIFIED' && /must be an object/.test(e.message));
  });
});

test('pick: an empty legacy record beside a set unified overlay is not a conflict', () => {
  assert.deepEqual(u.pick({ unified: { a: 1 }, legacy: {}, label: 'x' }), { value: { a: 1 }, from: 'unified' });
});
