import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';

const AGENT = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..', '.claude', 'agents', 'auditor.md');

function frontmatter() {
  const m = readFileSync(AGENT, 'utf8').match(/^---\n([\s\S]*?)\n---\n/);
  assert.ok(m, 'auditor.md has a frontmatter block');
  const out = {};
  for (const line of m[1].split('\n')) {
    const i = line.indexOf(':');
    if (i > 0) out[line.slice(0, i).trim()] = line.slice(i + 1).trim();
  }
  return out;
}
const list = (v) => v.split(',').map((s) => s.trim()).filter(Boolean);

test('auditor tools carry both qmd spellings (standalone and plugin-loaded)', () => {
  const tools = list(frontmatter().tools);
  for (const op of ['query', 'get', 'multi_get', 'status']) {
    assert.ok(tools.includes(`mcp__qmd__${op}`), `mcp__qmd__${op}`);
    assert.ok(tools.includes(`mcp__plugin_qmd_qmd__${op}`), `mcp__plugin_qmd_qmd__${op}`);
  }
});

test('auditor is read-only: Write, Edit and NotebookEdit are disallowed and not granted', () => {
  const fm = frontmatter();
  const denied = list(fm.disallowedTools);
  const tools = list(fm.tools);
  for (const t of ['Write', 'Edit', 'NotebookEdit']) {
    assert.ok(denied.includes(t), `${t} disallowed`);
    assert.ok(!tools.includes(t), `${t} not in tools`);
  }
});

test('auditor runs on opus at medium effort', () => {
  const fm = frontmatter();
  assert.equal(fm.model, 'opus');
  assert.equal(fm.effort, 'medium');
});
