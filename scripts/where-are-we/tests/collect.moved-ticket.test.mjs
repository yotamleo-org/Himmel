// Promise: where-are-we collect handles moved HIMMEL->ICE Jira keys cleanly without dropping or duplicating digest rows
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { writeFileSync, statSync } from 'node:fs';
import { join } from 'node:path';
import * as collector from '../collect.mjs';
import { fold, inFlight } from '../lib/fold.mjs';
import { readRecords } from '../lib/ledger.mjs';
import { makeTmpDir } from '../../lib/test-tmpdir.mjs';

const MOVED = { 'ACME-3': 'ICE-19', 'ACME-5': 'ICE-165' };
const issue = (key, name, category) => ({ key, fields: { status: { name, statusCategory: { key: category } } } });

function movedAwarePage(calls) {
  return (request) => {
    calls.push(request);
    if (!request.jql) return { issues: [], isLast: true };
    const asked = request.jql.match(/ACME-\d+/g);
    return { issues: asked.map((key) => (MOVED[key] ? issue(MOVED[key], 'Backlog', 'new') : issue(key, 'In Progress', 'indeterminate'))), isLast: true };
  };
}

test('readJira: a ticket moved to another project resolves its old key as done and does not track the new key', () => {
  const calls = [];
  const result = collector.readJira(['ACME-1', 'ACME-3', 'ACME-4', 'ACME-5'], { readPage: movedAwarePage(calls) });
  const byKey = Object.fromEntries(result.rows.map((row) => [row.key, row]));
  assert.deepEqual(Object.keys(byKey).sort(), ['ACME-1', 'ACME-3', 'ACME-4', 'ACME-5']);
  assert.equal(byKey['ACME-3'].status, 'Moved to ICE-19');
  assert.equal(byKey['ACME-3'].statusCategory, 'done');
  assert.equal(byKey['ACME-5'].status, 'Moved to ICE-165');
  assert.equal(byKey['ACME-1'].status, 'In Progress');
  assert.equal(result.error_count, 0);
  assert.equal(calls.filter((r) => r.jql).length, 3, 'one batch read plus one single read per unmatched key');
});

test('readJira: a moved ticket still resolves when its new key is asked for in the same batch', () => {
  const result = collector.readJira(['ACME-3', 'ICE-19'], { readPage: (request) => {
    if (!request.jql) return { issues: [], isLast: true };
    return { issues: [issue('ICE-19', 'Backlog', 'new')], isLast: true };
  } });
  const byKey = Object.fromEntries(result.rows.map((row) => [row.key, row]));
  assert.equal(byKey['ACME-3']?.status, 'Moved to ICE-19');
  assert.equal(byKey['ICE-19'].status, 'Backlog');
});

test('readJira: a key Jira does not return at all stays unresolved, and an empty answer is not split', () => {
  const calls = [];
  const partial = collector.readJira(['ACME-1', 'ACME-9'], { readPage: (request) => {
    if (!request.jql) return { issues: [], isLast: true };
    return { issues: request.jql.includes('ACME-1') ? [issue('ACME-1', 'In Progress', 'indeterminate')] : [], isLast: true };
  } });
  assert.deepEqual(partial.rows.map((row) => row.key), ['ACME-1']);
  collector.readJira(['ACME-1', 'ACME-9'], { readPage: (request) => { calls.push(request); return { issues: [], isLast: true }; } });
  assert.equal(calls.filter((r) => r.jql).length, 1);
});

test('readJira: a batch with no foreign key costs no extra read', () => {
  const calls = [];
  collector.readJira(['ACME-1', 'ACME-2'], { readPage: movedAwarePage(calls) });
  assert.equal(calls.filter((r) => r.jql).length, 1);
});

test('collect: a moved ticket leaves in-flight and the refresh stamps the freshness marker', () => {
  const dir = makeTmpDir('waw-moved-');
  const ledger = join(dir, 'ledger.jsonl');
  const marker = join(dir, '.refreshed-at');
  const old = '2026-12-01T00:00:00.000Z';
  writeFileSync(ledger, ['ACME-1', 'ACME-3'].map((key) => JSON.stringify({ ts: old, source: 'jira', kind: 'ticket', key, status: 'in-progress' })).join('\n') + '\n');
  const calls = [];
  collector.main(['--ledger', ledger, '--now', '2026-12-19T00:00:00.000Z', '--marker', marker], { readers: {
    readJira: (keys) => collector.readJira(keys, { readPage: movedAwarePage(calls) }),
    readPRs: () => [],
    readWorktrees: () => '',
  } });
  const state = fold(readRecords(ledger));
  assert.deepEqual(inFlight(state).map((it) => it.key), ['ACME-1']);
  assert.equal(state.sources.jira.error_count, 0);
  assert.ok(statSync(marker).mtimeMs > 0, 'a clean pass stamps the marker');
});
