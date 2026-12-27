#!/usr/bin/env bash
# evidence: the feed keeps the first merge's remaining work and blocks registering a merged slice, and a rebuild agrees
# verify: feature
# mutate: scripts/state/ingest.mjs::for (const event of mergeEvents(rows, slg, diffs)) events.push(event);
# not-shown: a live GitHub merge, Jira, dispatch or the station database. All inputs are made up.
set -uo pipefail
cd "${EVIDENCE_REPO:-.}" || exit 2

node --input-type=module <<'JS'
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import { spawnSync } from 'node:child_process';
import { openReader } from './scripts/state/db.mjs';

const root = fs.mkdtempSync(path.join(os.tmpdir(), 'merges-'));
const db = path.join(root, 'db'), home = path.join(root, 'user');
const env = { PATH: process.env.PATH, HOME: home, HIMMEL_TMP_ROOT: root, HIMMEL_STATE_DB_DIR: db, TICKET_STATUS_STATE_DIR: home };
const run = (...args) => spawnSync(process.execPath, ['scripts/state/himmel-state.mjs', ...args], { env, encoding: 'utf8' });
const fail = (why) => { console.log('EVIDENCE-CLAIM fails: ' + why); process.exitCode = 1; };
function show() {
  fs.mkdirSync(home, { mode: 0o700 });
  if (run('enable').status !== 0) throw new Error('could not enable scratch state');
  const merge = { event: 'merge', repo: 'Acme/Widgets', key: 'ACME-1', pr: '4313', head: 'a'.repeat(40), slice: 'C1a' };
  const rows = [
    { ...merge, stage: 'pre-jira', result: 'pending', contract: 'no', remaining_text: 'Import the next list' },
    { ...merge, result: 'noop', contract: 'yes' },
  ];
  console.log('Feed PR #4313 with one list left, then a different result.');
  fs.writeFileSync(path.join(home, 'status-events.jsonl'), rows.map(r => JSON.stringify(r) + '\n').join(''));
  for (let i = 0; i < 2; i++) if (run('ingest', '--json').status !== 0) throw new Error('feed failed');
  const reader = openReader(path.join(db, 'himmel-state.db'));
  const partial = reader.prepare('SELECT repo, remaining FROM v_partial_merges').all();
  reader.close();
  if (partial.length !== 1 || partial[0].repo !== 'acme/widgets' || partial[0].remaining !== 'Import the next list') return fail('the first merge is missing or changed');
  console.log('After two feeds, one row from acme/widgets. ' + partial[0].remaining);
  const add = run('slice', 'add', 'ACME-1', 'C1a', 'import');
  if (add.status !== 4 || !add.stderr.includes('slice merged in #4313')) return fail('slice C1a was not blocked by PR #4313');
  console.log('C1a refused. Already merged in PR #4313.');
  const ledger = path.join(root, 'ledger');
  if (run('export', ledger).status !== 0) throw new Error('export failed');
  const replay = run('rebuild', ledger);
  if (replay.status !== 0 || !replay.stdout.includes('zero differences')) return fail('replay did not agree');
  console.log('Rebuild found zero differences.');
  console.log('EVIDENCE-CLAIM holds');
}
try { show(); } finally { fs.rmSync(root, { recursive: true, force: true }); }
JS
