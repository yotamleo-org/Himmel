// Promise: one command turns a statechart into a picture with the skill's colours, and says what to install when the renderer is missing.
// Layer: the real program with a stand-in for Pele, whose own drawing is not tested here. Nearest test: pstack's render.test.ts, which never writes a picture.
// Seen failing: without draw-chart.mjs every case is red. Deterministic: a scratch folder, no network, no wait.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

const PROGRAM = join(dirname(fileURLToPath(import.meta.url)), '../draw-chart.mjs');

function draw(t, { pele }) {
  const dir = mkdtempSync(join(tmpdir(), 'draw-chart-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const lib = join(dir, 'site/node_modules/pele');
  mkdirSync(join(lib, 'dist'), { recursive: true });
  writeFileSync(join(lib, 'package.json'), '{"type":"module"}');
  if (pele) writeFileSync(join(lib, 'dist/pele.js'), 'export const render = (text) => ({ svg: `<svg class="pele"><text>${text}</text></svg>` });');
  writeFileSync(join(dir, 'door.mmd'), 'a door');
  const r = spawnSync(process.execPath, [PROGRAM, join(dir, 'door.mmd')], { encoding: 'utf8', env: { HIMMEL_SITE_DIR: join(dir, 'site') } });
  return { ...r, picture: join(dir, 'door.svg') };
}

test('the picture lies beside the chart and holds the colours for light and dark', (t) => {
  const r = draw(t, { pele: true });
  assert.equal(r.status, 0, r.stderr);
  const svg = readFileSync(r.picture, 'utf8');
  assert.match(svg, /^<svg class="pele"><style>\.pele \{/);
  assert.match(svg, /\.pele \.breaks rect/);
  assert.match(svg, /prefers-color-scheme: dark/);
  assert.match(svg, /<text>a door<\/text><\/svg>$/);
});

test('without the renderer it names the install command and writes nothing', (t) => {
  const r = draw(t, { pele: false });
  assert.equal(r.status, 2);
  assert.match(r.stderr, /setup-statechart\.sh --install/);
  assert.equal(existsSync(r.picture), false);
});
