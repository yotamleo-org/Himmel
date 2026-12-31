// Promise: open and recent merged pull requests become pull rows in one GitHub read, holds and queue state stay accurate, unchanged runs write no events, bad replies write nothing, and general row commands refuse pull rows.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import * as D from '../db.mjs';

const STATE = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const GH_READ = path.resolve(STATE, '..', 'lib', 'gh-read.sh');
const BASE = path.join(os.userInfo().homedir, 'himmel_tmp');
fs.mkdirSync(BASE, { recursive: true, mode: 0o700 });

const H1 = '1'.repeat(40);
const H2 = '2'.repeat(40);
const H3 = '3'.repeat(40);
const H4 = '4'.repeat(40);
const H5 = '5'.repeat(40);
const H6 = '6'.repeat(40);
const H7 = '7'.repeat(40);
const H8 = '8'.repeat(40);
const H9 = '9'.repeat(40);
const H10 = 'a'.repeat(40);
const H11 = 'b'.repeat(40);
const T0 = '2026-12-30T12:00:00.000Z';
const T1 = '2026-12-30T12:05:00.000Z';
const T2 = '2026-12-30T12:10:00.000Z';
const SLICES = 16;

function openPr(number, title, head, extra = {}) {
  const {
    isDraft = false,
    mergeable = 'MERGEABLE',
    rollupState = 'SUCCESS',
    commitOid = head,
  } = extra;
  return {
    number,
    title,
    isDraft,
    headRefOid: head,
    mergeable,
    commits: {
      nodes: [
        {
          commit: {
            oid: commitOid,
            statusCheckRollup: rollupState === null ? null : { state: rollupState },
          },
        },
      ],
    },
  };
}

function mergedPr(number, title, head, mergedAt) {
  return { number, title, headRefOid: head, mergedAt };
}

function answerBody(open, merged = [], extra = {}) {
  const openOld = extra.openOld ?? [...open].reverse();
  const slices = {};
  for (let i = 0; i < SLICES; i++) {
    const hasNext = extra.sliceHasNext === i;
    slices[`m${i}`] = {
      pageInfo: {
        hasNextPage: hasNext,
        ...(hasNext && extra.sliceCursor ? { endCursor: extra.sliceCursor } : {}),
      },
      nodes: extra.bySlice ? (extra.bySlice[i] ?? []) : (i === 0 ? merged : []),
    };
  }
  return {
    data: {
      repository: {
        open: {
          totalCount: extra.openTotal ?? open.length,
          pageInfo: {
            hasNextPage: extra.openHasNext ?? false,
            ...(extra.openCursor ? { endCursor: extra.openCursor } : {}),
          },
          nodes: open,
        },
        openOld: {
          totalCount: extra.openTotal ?? openOld.length,
          pageInfo: { hasNextPage: extra.openHasNext ?? false },
          nodes: openOld,
        },
        recentMerged: { nodes: extra.recentMerged ?? [] },
        recentClosed: { nodes: (extra.recentClosed ?? []).map((number) => ({ number })) },
      },
      ...slices,
    },
    ...(extra.errors ? { errors: extra.errors } : {}),
  };
}

function validateGraphqlArgs(argv) {
  if (argv[0] !== 'api' || argv[1] !== 'graphql') throw new Error('expected api graphql');
  const fields = new Map();
  for (let i = 2; i < argv.length; i++) {
    if (argv[i] !== '-f' || i + 1 >= argv.length) throw new Error(`unexpected arg ${argv[i]}`);
    const pair = argv[++i];
    const eq = pair.indexOf('=');
    if (eq < 1) throw new Error(`bad -f ${pair}`);
    fields.set(pair.slice(0, eq), pair.slice(eq + 1));
  }
  const query = fields.get('query') ?? '';
  if (!query || /mutation/i.test(query)) throw new Error('missing or mutating query');
  const header = query.match(/^query\(([^)]+)\)\{/);
  if (!header) throw new Error('missing query header');
  for (const decl of header[1].split(',')) {
    const m = decl.trim().match(/^\$([A-Za-z0-9_]+):String!$/);
    if (!m || !fields.has(m[1])) throw new Error(`undeclared or missing var ${decl}`);
  }
  let depth = 0;
  let repoStart = -1;
  let repoEnd = -1;
  let searchStart = -1;
  for (let i = 0; i < query.length; i++) {
    if (query.startsWith('repository(', i) && depth === 1 && repoStart < 0) repoStart = i;
    if (query.startsWith('m0:search(', i) && searchStart < 0) {
      if (depth !== 1) throw new Error(`m0:search at depth ${depth}, expected 1`);
      searchStart = i;
    }
    if (query[i] === '{') depth++;
    else if (query[i] === '}') {
      depth--;
      if (depth < 0) throw new Error('unbalanced }');
      if (repoStart >= 0 && repoEnd < 0 && depth === 1) repoEnd = i;
    }
  }
  if (depth !== 0) throw new Error(`unclosed braces: ${depth}`);
  if (searchStart >= 0 && (repoStart < 0 || repoEnd < 0 || repoEnd > searchStart)) {
    throw new Error('repository block must close before m0:search');
  }
  if (repoStart < 0 && !query.includes('search(')) {
    throw new Error('query must select repository or search');
  }
}

function fixture(t) {
  const scratch = fs.mkdtempSync(path.join(BASE, 'state-pulls.'));
  t.after(() => fs.rmSync(scratch, { recursive: true, force: true }));
  const root = path.join(scratch, 'db');
  const home = path.join(scratch, 'home');
  const repoDir = path.join(scratch, 'repo');
  const queueDir = path.join(scratch, 'queue');
  fs.mkdirSync(home, { mode: 0o700 });
  fs.mkdirSync(root, { mode: 0o700 });
  fs.mkdirSync(repoDir, { mode: 0o700 });
  fs.mkdirSync(queueDir, { mode: 0o700 });
  const calls = path.join(scratch, 'calls.jsonl');
  const bodyFile = path.join(scratch, 'answer.json');
  const rcFile = path.join(scratch, 'rc');
  const queueFile = path.join(scratch, 'queue.json');
  const gh = path.join(scratch, 'gh');
  fs.writeFileSync(gh, `#!/usr/bin/env node
const fs = require('node:fs');
const argv = process.argv.slice(2);
fs.appendFileSync(${JSON.stringify(calls)}, JSON.stringify(argv) + '\\n');
(${validateGraphqlArgs.toString()})(argv);
if (fs.existsSync(${JSON.stringify(queueFile)})) {
  const items = JSON.parse(fs.readFileSync(${JSON.stringify(queueFile)}, 'utf8'));
  if (items.length > 0) {
    const next = items.shift();
    fs.writeFileSync(${JSON.stringify(queueFile)}, JSON.stringify(items));
    process.stdout.write(typeof next.payload === 'string' ? next.payload : JSON.stringify(next.payload));
    process.exit(next.code ?? 0);
  }
}
process.stdout.write(fs.readFileSync(${JSON.stringify(bodyFile)}, 'utf8'));
process.exit(Number(fs.readFileSync(${JSON.stringify(rcFile)}, 'utf8').trim()));
`, { mode: 0o755 });
  const env = {
    PATH: process.env.PATH,
    HOME: home,
    HIMMEL_TMP_ROOT: scratch,
    HIMMEL_STATE_DB_DIR: root,
    TICKET_STATUS_STATE_DIR: home,
    GH_REPO: 'Acme/Primary',
    STATE_FEED_GH_READ: gh,
    HIMMEL_STATE_NOW: T0,
  };
  const cli = (...args) => spawnSync(process.execPath, [path.join(STATE, 'himmel-state.mjs'), ...args], { env, encoding: 'utf8' });
  const ok = (...args) => {
    const r = cli(...args);
    assert.equal(r.status, 0, r.stderr + r.stdout);
    return r.stdout;
  };
  ok('enable');
  const dbPath = path.join(root, 'himmel-state.db');
  const q = (sql, ...p) => {
    const db = D.openReader(dbPath);
    try { return db.prepare(sql).all(...p).map((r) => ({ ...r })); } finally { db.close(); }
  };
  const pullRows = () => q("SELECT id, state, body, event_id FROM rows WHERE type='pull' ORDER BY json_extract(body,'$.number'), event_id")
    .map((r) => ({ ...r, body: JSON.parse(r.body) }));
  const eventsCount = () => q('SELECT count(*) n FROM events')[0].n;
  const answer = (payload, code = 0) => {
    if (fs.existsSync(queueFile)) fs.unlinkSync(queueFile);
    fs.writeFileSync(bodyFile, typeof payload === 'string' ? payload : JSON.stringify(payload));
    fs.writeFileSync(rcFile, String(code));
  };
  const answerSequence = (items) => {
    fs.writeFileSync(queueFile, JSON.stringify(items));
  };
  const sync = () => cli('import', 'github-pulls', repoDir);
  const asked = () => (fs.existsSync(calls) ? fs.readFileSync(calls, 'utf8').trim().split('\n').filter(Boolean).map((l) => JSON.parse(l)) : []);
  const seedEvents = (list) => {
    const db = D.openWriter(dbPath);
    try {
      D.acquireLease(db, 'seed-run');
      D.transact(db, (tx) => {
        for (const e of list) tx.append(e);
      }, { fence: { generation: 1, run: 'seed-run' } });
      D.releaseLease(db, 'seed-run');
    } finally { db.close(); }
  };
  const replay = () => {
    const dir = path.join(scratch, 'ledger');
    ok('export', dir);
    assert.match(ok('rebuild', dir), /zero differences/);
  };
  return { env, cli, ok, q, pullRows, eventsCount, answer, answerSequence, sync, asked, seedEvents, replay, queueDir, repoDir, dbPath };
}

test('writes all nine step values in one read-only GitHub call and keeps holds, queue, multi-ticket and replay exact', (t) => {
  const f = fixture(t);
  f.env.HIMMEL_MERGE_QUEUE_DIR = f.queueDir;
  fs.writeFileSync(path.join(f.queueDir, '6'), `${H6}\n`);
  fs.writeFileSync(path.join(f.queueDir, '5'), `${H1}\n`);
  f.seedEvents([
    {
      kind: 'ticket.held', subject: 'ACME-7', actor: 'chief', actor_role: 'ingest', trust: 'claim', source: 'status-log',
      body: { ticket: 'ACME-7', kind: 'gate', reason: 'wait for schema', owner: 'chief', set_at: T0, review_by: '2027-01-05T00:00:00Z', review_synthetic: 0 },
    },
    {
      kind: 'ticket.held', subject: 'ACME-8', actor: 'operator', actor_role: 'ingest', trust: 'claim', source: 'status-log',
      body: { ticket: 'ACME-8', kind: 'operator', reason: 'needs your decision', owner: 'operator', set_at: T0, review_by: '2027-01-05T00:00:00Z', review_synthetic: 0 },
    },
    {
      kind: 'queue.doc', subject: 'queue:wave.md', actor: 'himmel-state', actor_role: 'ingest', trust: 'exec', source: 'tick',
      body: { doc: 'wave.md', repo: 'acme/primary', state: 'active' },
    },
    {
      kind: 'queue.held', subject: 'queue:wave.md', actor: 'himmel-state', actor_role: 'ingest', trust: 'exec', source: 'tick',
      body: { doc: 'wave.md', name: '10' },
    },
  ]);

  f.answer(answerBody(
    [
      openPr(1, 'feat(state): [ACME-1] draft pr', H1, { isDraft: true, rollupState: null }),
      openPr(2, 'fix(state): [ACME-2] running checks', H2, { rollupState: 'PENDING' }),
      openPr(3, 'fix(state): [ACME-3] failed check', H3, { rollupState: 'FAILURE' }),
      openPr(4, 'fix(state): [ACME-4] clashes with main', H4, { mergeable: 'CONFLICTING' }),
      openPr(5, 'feat(state): [ACME-5] green checks', H5),
      openPr(6, 'feat(state): [ACME-6] queued to merge', H6),
      openPr(7, 'feat(state): [ACME-7] chief hold', H7),
      openPr(8, 'feat(state): [ACME-8] operator hold', H8),
      openPr(10, 'chore: no ticket queue hold', H10, { rollupState: null }),
      openPr(11, 'feat(state): [ACME-11] [ACME-8] second ticket held', H11),
    ],
    [
      mergedPr(9, 'feat(state): [ACME-9] merged today', H9, '2026-12-30T10:00:00Z'),
      mergedPr(99, 'feat(state): [ACME-99] merged two days ago', H9, '2026-12-28T10:00:00Z'),
    ],
  ));

  const r = f.sync();
  assert.equal(r.status, 0, r.stderr + r.stdout);
  const calls = f.asked();
  assert.equal(calls.length, 1);

  const allowCheck = spawnSync('bash', ['-c', `. ${JSON.stringify(GH_READ)} && _ghr_is_read "$@"`, '--', ...calls[0]], { encoding: 'utf8' });
  assert.equal(allowCheck.status, 0, allowCheck.stderr);

  const byNum = new Map(f.pullRows().map((row) => [row.body.number, row]));
  assert.deepEqual([...byNum.keys()].sort((a, b) => a - b), [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]);

  assert.deepEqual(byNum.get(1).body, {
    repo: 'acme/primary', number: 1, ticket: 'ACME-1', head: H1, step: 'Draft', since: T0,
    waits_for: 'agent', hold_reason: '', checks: 'none', conflict: 'no', queued: 'no', merged_at: '',
  });
  assert.deepEqual(byNum.get(2).body, {
    repo: 'acme/primary', number: 2, ticket: 'ACME-2', head: H2, step: 'Checks running', since: T0,
    waits_for: 'agent', hold_reason: '', checks: 'running', conflict: 'no', queued: 'no', merged_at: '',
  });
  assert.deepEqual(byNum.get(3).body, {
    repo: 'acme/primary', number: 3, ticket: 'ACME-3', head: H3, step: 'A check failed', since: T0,
    waits_for: 'agent', hold_reason: '', checks: 'failed', conflict: 'no', queued: 'no', merged_at: '',
  });
  assert.deepEqual(byNum.get(4).body, {
    repo: 'acme/primary', number: 4, ticket: 'ACME-4', head: H4, step: 'Clashes with main', since: T0,
    waits_for: 'agent', hold_reason: '', checks: 'passed', conflict: 'yes', queued: 'no', merged_at: '',
  });
  assert.deepEqual(byNum.get(5).body, {
    repo: 'acme/primary', number: 5, ticket: 'ACME-5', head: H5, step: 'Checks passed', since: T0,
    waits_for: 'chief', hold_reason: '', checks: 'passed', conflict: 'no', queued: 'no', merged_at: '',
  });
  assert.deepEqual(byNum.get(6).body, {
    repo: 'acme/primary', number: 6, ticket: 'ACME-6', head: H6, step: 'Queued to merge', since: T0,
    waits_for: 'merge program', hold_reason: '', checks: 'passed', conflict: 'no', queued: 'yes', merged_at: '',
  });
  assert.deepEqual(byNum.get(7).body, {
    repo: 'acme/primary', number: 7, ticket: 'ACME-7', head: H7, step: 'On hold', since: T0,
    waits_for: 'chief', hold_reason: 'wait for schema', checks: 'passed', conflict: 'no', queued: 'no', merged_at: '',
  });
  assert.deepEqual(byNum.get(8).body, {
    repo: 'acme/primary', number: 8, ticket: 'ACME-8', head: H8, step: 'Waiting for you', since: T0,
    waits_for: 'you', hold_reason: 'needs your decision', checks: 'passed', conflict: 'no', queued: 'no', merged_at: '',
  });
  assert.equal(byNum.get(9).state, 'merged');
  assert.deepEqual(byNum.get(9).body, {
    repo: 'acme/primary', number: 9, ticket: 'ACME-9', head: H9, step: 'Merged', since: '2026-12-30T10:00:00Z',
    waits_for: '', hold_reason: '', checks: 'none', conflict: 'no', queued: 'no', merged_at: '2026-12-30T10:00:00Z',
  });
  assert.deepEqual(byNum.get(10).body, {
    repo: 'acme/primary', number: 10, ticket: '', head: H10, step: 'On hold', since: T0,
    waits_for: 'chief', hold_reason: '', checks: 'none', conflict: 'no', queued: 'no', merged_at: '',
  });
  assert.deepEqual(byNum.get(11).body, {
    repo: 'acme/primary', number: 11, ticket: 'ACME-11', head: H11, step: 'Waiting for you', since: T0,
    waits_for: 'you', hold_reason: 'needs your decision', checks: 'passed', conflict: 'no', queued: 'no', merged_at: '',
  });

  f.replay();
});

test('mergeable UNKNOWN keeps conflict and since on same head, writes nothing, and clears on new head', (t) => {
  const f = fixture(t);
  f.answer(answerBody([
    openPr(15, 'feat: [ACME-15] clashing', H1, { mergeable: 'CONFLICTING' }),
    openPr(16, 'feat: [ACME-16] clean', H2, { mergeable: 'MERGEABLE' }),
  ]));
  assert.equal(f.sync().status, 0);
  const count1 = f.eventsCount();

  f.env.HIMMEL_STATE_NOW = T1;
  f.answer(answerBody([
    openPr(15, 'feat: [ACME-15] clashing', H1, { mergeable: 'UNKNOWN' }),
    openPr(16, 'feat: [ACME-16] clean', H2, { mergeable: 'UNKNOWN' }),
  ]));
  assert.equal(f.sync().status, 0);
  assert.equal(f.eventsCount(), count1);
  let rows = new Map(f.pullRows().map((r) => [r.body.number, r]));
  assert.equal(rows.get(15).body.conflict, 'yes');
  assert.equal(rows.get(15).body.step, 'Clashes with main');
  assert.equal(rows.get(15).body.since, T0);
  assert.equal(rows.get(16).body.conflict, 'no');
  assert.equal(rows.get(16).body.step, 'Checks passed');

  f.env.HIMMEL_STATE_NOW = T2;
  f.answer(answerBody([
    openPr(15, 'feat: [ACME-15] clashing', H3, { mergeable: 'UNKNOWN' }),
    openPr(16, 'feat: [ACME-16] clean', H2, { mergeable: 'MERGEABLE' }),
  ]));
  assert.equal(f.sync().status, 0);
  rows = new Map(f.pullRows().map((r) => [r.body.number, r]));
  assert.equal(rows.get(15).body.head, H3);
  assert.equal(rows.get(15).body.conflict, 'no');
  assert.equal(rows.get(15).body.step, 'Checks passed');
  assert.equal(rows.get(15).body.since, T2);
});

test('handles over 100 merges across slices, recentMerged without search lag, and distinguishes closed vs aged-out merge', (t) => {
  const f = fixture(t);
  const cutoffMs = Date.parse(T0) - 24 * 3600 * 1000;
  const sliceMs = (24 * 3600 * 1000) / SLICES;
  const bySlice = {};
  for (let s = 0; s < 4; s++) {
    bySlice[s] = Array.from({ length: 30 }, (_, j) => {
      const n = 200 + s * 30 + j;
      const at = new Date(cutoffMs + s * sliceMs + (j + 1) * 60_000).toISOString().replace(/\.\d+Z$/, 'Z');
      return mergedPr(n, `feat: [ACME-${n}] slice ${s}`, H9, at);
    });
  }
  f.answer(answerBody(
    [
      openPr(12, 'feat: [ACME-12] merges next', H1),
      openPr(13, 'feat: [ACME-13] closes unmerged', H2),
      openPr(14, 'feat: [ACME-14] merged before outage', H3),
      openPr(17, 'feat: [ACME-17] known merge within 24h missing from search', H5),
    ],
    [],
    { bySlice },
  ));
  assert.equal(f.sync().status, 0);
  assert.equal(f.pullRows().filter((r) => r.state === 'merged').length, 120);

  f.seedEvents([
    {
      kind: 'merge.recorded', subject: 'ACME-14', actor: 'himmel-state', actor_role: 'ingest', trust: 'claim', source: 'github',
      body: { repo: 'acme/primary', number: 14, ticket: 'ACME-14', sha: H3, contract: 'yes' },
    },
    {
      kind: 'merge.recorded', subject: 'ACME-17', actor: 'himmel-state', actor_role: 'ingest', trust: 'claim', source: 'github',
      body: { repo: 'acme/primary', number: 17, ticket: 'ACME-17', sha: H5, contract: 'yes' },
    },
  ]);

  f.env.HIMMEL_STATE_NOW = T1;
  f.answerSequence([
    {
      payload: answerBody(
        [],
        [],
        {
          bySlice,
          recentMerged: [mergedPr(12, 'feat: [ACME-12] merges next', H1, T1)],
          recentClosed: [13],
        },
      ),
    },
    {
      payload: {
        data: {
          repository: {
            p0: { number: 14, state: 'MERGED', title: 'feat: [ACME-14] merged before outage', headRefOid: H3, mergedAt: '2026-12-28T10:00:00Z' },
            p1: { number: 17, state: 'MERGED', title: 'feat: [ACME-17] known merge within 24h missing from search', headRefOid: H5, mergedAt: T1 },
          },
        },
      },
    },
  ]);
  assert.equal(f.sync().status, 0);
  const rows = new Map(f.pullRows().map((r) => [r.body.number, r]));
  assert.equal(rows.get(12).state, 'merged');
  assert.equal(rows.get(12).body.step, 'Merged');
  assert.equal(rows.get(13).state, 'closed');
  assert.equal(rows.get(14).state, 'gone');
  assert.equal(rows.get(17).state, 'merged');
  assert.equal(rows.get(17).body.merged_at, T1);
  assert.equal(f.pullRows().filter((r) => r.body.number === 12).length, 1);
  f.replay();
});

test('unchanged pull request writes no event, new head resets since, and unset HIMMEL_MERGE_QUEUE_DIR is no', (t) => {
  const f = fixture(t);
  delete f.env.HIMMEL_MERGE_QUEUE_DIR;
  fs.writeFileSync(path.join(f.queueDir, '20'), H1);
  f.answer(answerBody([
    openPr(20, 'feat: [ACME-20] stays same', H1),
    openPr(21, 'feat: [ACME-21] gets new head', H2),
  ]));
  assert.equal(f.sync().status, 0);
  const countAfterFirst = f.eventsCount();

  f.env.HIMMEL_STATE_NOW = T1;
  assert.equal(f.sync().status, 0);
  assert.equal(f.eventsCount(), countAfterFirst);

  f.env.HIMMEL_STATE_NOW = T2;
  f.answer(answerBody([
    openPr(20, 'feat: [ACME-20] stays same', H1),
    openPr(21, 'feat: [ACME-21] gets new head', H4),
  ]));
  assert.equal(f.sync().status, 0);
  const rows = new Map(f.pullRows().map((r) => [r.body.number, r]));
  assert.equal(rows.get(20).body.queued, 'no');
  assert.equal(rows.get(20).body.since, T0);
  assert.equal(rows.get(21).body.head, H4);
  assert.equal(rows.get(21).body.since, T2);
});

test('failed or partial GitHub answers write nothing and keep existing rows intact', (t) => {
  const f = fixture(t);
  f.answer(answerBody([openPr(30, 'feat: [ACME-30] open', H1)]));
  assert.equal(f.sync().status, 0);
  const beforeCount = f.eventsCount();
  const beforeRows = f.pullRows();

  const badAnswers = [
    ['non-zero exit', answerBody([]), 1],
    ['invalid json', '{not-json', 0],
    ['graphql errors', answerBody([], [], { errors: [{ message: 'rate limited' }] }), 0],
    ['open over 200 without cursor', answerBody([openPr(30, 'feat: [ACME-30] open', H1)], [], { openHasNext: true, openTotal: 201 }), 0],
    ['partial open with hasNextPage false', answerBody([openPr(30, 'feat: [ACME-30] open', H1)], [], { openHasNext: false, openTotal: 2 }), 0],
    ['truncated merged slice without cursor', answerBody([], [], { sliceHasNext: 5 }), 0],
    ['unknown rollup state', answerBody([openPr(30, 'feat: [ACME-30] open', H1, { rollupState: 'BOGUS' })]), 0],
    ['mismatched commit oid', answerBody([openPr(30, 'feat: [ACME-30] open', H1, { commitOid: H2 })]), 0],
    ['missing repository', { data: {} }, 0],
  ];

  for (const [label, payload, code] of badAnswers) {
    f.answer(payload, code);
    const r = f.sync();
    assert.notEqual(r.status, 0, label);
    assert.equal(f.eventsCount(), beforeCount, label);
    assert.deepEqual(f.pullRows(), beforeRows, label);
  }
});

test('a secret-flagged hold reason clears only hold_reason, keeps updating the PR, and writes no secret', (t) => {
  const f = fixture(t);
  const secret = 'ghp_' + crypto.randomBytes(18).toString('hex');
  f.answer(answerBody([
    openPr(60, 'feat: [ACME-60] existing pr', H1),
    openPr(61, 'feat: [ACME-61] clean pr', H2),
  ]));
  assert.equal(f.sync().status, 0);
  f.seedEvents([
    {
      kind: 'ticket.held', subject: 'ACME-60', actor: 'chief', actor_role: 'ingest', trust: 'claim', source: 'status-log',
      body: { ticket: 'ACME-60', kind: 'gate', reason: `token ${secret}`, owner: 'chief', set_at: T1, review_by: '2027-01-05T00:00:00Z', review_synthetic: 0 },
    },
  ]);
  f.env.HIMMEL_STATE_NOW = T1;
  const r = f.sync();
  assert.equal(r.status, 0, r.stderr + r.stdout);
  assert.ok(!(r.stdout + r.stderr).includes(secret));
  let rows = new Map(f.pullRows().map((row) => [row.body.number, row]));
  assert.equal(rows.get(60).body.step, 'On hold');
  assert.equal(rows.get(60).body.waits_for, 'chief');
  assert.equal(rows.get(60).body.hold_reason, '');
  assert.equal(rows.get(61).body.step, 'Checks passed');
  const countAfterHold = f.eventsCount();
  f.env.HIMMEL_STATE_NOW = T2;
  assert.equal(f.sync().status, 0);
  assert.equal(f.eventsCount(), countAfterHold);
  f.answer(answerBody([
    openPr(60, 'feat: [ACME-60] existing pr', H3),
    openPr(61, 'feat: [ACME-61] clean pr', H2),
  ]));
  assert.equal(f.sync().status, 0);
  rows = new Map(f.pullRows().map((row) => [row.body.number, row]));
  assert.equal(rows.get(60).body.head, H3);
  assert.equal(rows.get(60).body.step, 'On hold');
  assert.equal(rows.get(60).body.hold_reason, '');
  assert.ok(!f.q("SELECT body FROM events WHERE kind LIKE 'row.%'").some((e) => e.body.includes(secret)));
});

test('general row commands cannot open or modify pull rows, and released holds and retired docs clear', (t) => {
  const f = fixture(t);
  f.seedEvents([
    {
      kind: 'ticket.held', subject: 'ACME-40', actor: 'operator', actor_role: 'ingest', trust: 'claim', source: 'status-log',
      body: { ticket: 'ACME-40', kind: 'operator', reason: 'check this', owner: 'operator', set_at: T0, review_by: '2027-01-05T00:00:00Z', review_synthetic: 0 },
    },
    {
      kind: 'queue.doc', subject: 'queue:old.md', actor: 'himmel-state', actor_role: 'ingest', trust: 'exec', source: 'tick',
      body: { doc: 'old.md', repo: 'acme/primary', state: 'active' },
    },
    {
      kind: 'queue.held', subject: 'queue:old.md', actor: 'himmel-state', actor_role: 'ingest', trust: 'exec', source: 'tick',
      body: { doc: 'old.md', name: '41' },
    },
    {
      kind: 'queue.doc', subject: 'queue:old.md', actor: 'himmel-state', actor_role: 'ingest', trust: 'exec', source: 'tick',
      body: { doc: 'old.md', repo: 'acme/primary', state: 'retired' },
    },
  ]);
  f.answer(answerBody([
    openPr(40, 'feat: [ACME-40] held', H1),
    openPr(41, 'feat: [ACME-41] retired doc', H2, { rollupState: 'EXPECTED' }),
  ]));
  assert.equal(f.sync().status, 0);
  let rows = new Map(f.pullRows().map((r) => [r.body.number, r]));
  assert.equal(rows.get(40).body.step, 'Waiting for you');
  assert.equal(rows.get(41).body.step, 'Checks running');

  const beforeCount = f.eventsCount();
  assert.notEqual(f.cli('row', 'open', JSON.stringify({ type: 'pull', actor: 'agent-1', role: 'worker', data: { text: 'fake' } })).status, 0);
  assert.notEqual(f.cli('row', 'claim', JSON.stringify({ id: rows.get(40).id, actor: 'agent-1', role: 'worker' })).status, 0);
  assert.notEqual(f.cli('row', 'answer', JSON.stringify({ id: rows.get(40).id, actor: 'chief-1', role: 'chief', data: { answer: 'no' } })).status, 0);
  assert.equal(f.eventsCount(), beforeCount);

  f.seedEvents([
    {
      kind: 'ticket.hold-released', subject: 'ACME-40', actor: 'operator', actor_role: 'ingest', trust: 'claim', source: 'status-log',
      body: { ticket: 'ACME-40', reason: 'done' },
    },
  ]);
  f.env.HIMMEL_STATE_NOW = T1;
  assert.equal(f.sync().status, 0);
  rows = new Map(f.pullRows().map((r) => [r.body.number, r]));
  assert.equal(rows.get(40).body.step, 'Checks passed');
  assert.equal(rows.get(40).body.hold_reason, '');
  assert.equal(rows.get(40).body.since, T1);

  f.env.HIMMEL_STATE_NOW = T2;
  f.answer(answerBody([], [mergedPr(40, 'feat: [ACME-40] held', H1, T2)], { recentClosed: [41] }));
  assert.equal(f.sync().status, 0);
  rows = new Map(f.pullRows().map((r) => [r.body.number, r]));
  assert.equal(rows.get(40).state, 'merged');
  assert.equal(rows.get(41).state, 'closed');

  f.env.HIMMEL_STATE_NOW = '2027-01-01T12:10:00.000Z';
  f.answer(answerBody([], []));
  assert.equal(f.sync().status, 0);
  rows = new Map(f.pullRows().map((r) => [r.body.number, r]));
  assert.equal(rows.get(40).state, 'gone');
  f.replay();
});

test('paginates over 200 open PRs and over 100 merges inside one 90-minute slice', (t) => {
  const f = fixture(t);
  const openPage1 = Array.from({ length: 100 }, (_, i) => openPr(1205 - i, `feat: [ACME-${1205 - i}] open`, H1));
  const openOld = Array.from({ length: 100 }, (_, i) => openPr(1001 + i, `feat: [ACME-${1001 + i}] open`, H1));
  const openPage2 = Array.from({ length: 105 }, (_, i) => openPr(1105 - i, `feat: [ACME-${1105 - i}] open`, H1)).slice(0, 100);
  const openPage3 = Array.from({ length: 5 }, (_, i) => openPr(1005 - i, `feat: [ACME-${1005 - i}] open`, H1));
  const slice0Page1 = Array.from({ length: 100 }, (_, i) => {
    const at = new Date(Date.parse(T0) - 24 * 3600 * 1000 + (i + 1) * 30_000).toISOString().replace(/\.\d+Z$/, 'Z');
    return mergedPr(2000 + i, `feat: [ACME-${2000 + i}] burst`, H9, at);
  });
  const slice0Page2 = Array.from({ length: 20 }, (_, i) => {
    const at = new Date(Date.parse(T0) - 24 * 3600 * 1000 + (101 + i) * 30_000).toISOString().replace(/\.\d+Z$/, 'Z');
    return mergedPr(2100 + i, `feat: [ACME-${2100 + i}] burst`, H9, at);
  });
  f.answerSequence([
    {
      payload: answerBody(openPage1, [], {
        openOld,
        openTotal: 205,
        openHasNext: true,
        openCursor: 'open-c1',
        bySlice: { 0: slice0Page1 },
        sliceHasNext: 0,
        sliceCursor: 'slice-c1',
      }),
    },
    {
      payload: {
        data: {
          repository: {
            open: { totalCount: 205, pageInfo: { hasNextPage: true, endCursor: 'open-c2' }, nodes: openPage2 },
          },
        },
      },
    },
    {
      payload: {
        data: {
          repository: {
            open: { totalCount: 205, pageInfo: { hasNextPage: false, endCursor: 'open-c3' }, nodes: openPage3 },
          },
        },
      },
    },
    {
      payload: {
        data: {
          search: { pageInfo: { hasNextPage: false, endCursor: 'slice-c2' }, nodes: slice0Page2 },
        },
      },
    },
  ]);
  const r = f.sync();
  assert.equal(r.status, 0, r.stderr + r.stdout);
  const calls = f.asked();
  assert.equal(calls.length, 4);
  const fieldOf = (argv, key) => {
    const idx = argv.findIndex((a, i) => i > 1 && argv[i - 1] === '-f' && a.startsWith(`${key}=`));
    return idx >= 0 ? argv[idx].slice(key.length + 1) : null;
  };
  assert.equal(fieldOf(calls[1], 'after'), 'open-c1');
  assert.equal(fieldOf(calls[2], 'after'), 'open-c2');
  assert.equal(fieldOf(calls[3], 'after'), 'slice-c1');
  assert.equal(fieldOf(calls[3], 'q'), fieldOf(calls[0], 'm0'));
  assert.equal(f.pullRows().filter((row) => row.state === 'open').length, 205);
  assert.equal(f.pullRows().filter((row) => row.state === 'merged').length, 120);

  const callsBeforeLoop = f.asked().length;
  f.answerSequence([
    {
      payload: answerBody(openPage1, [], {
        openOld,
        openTotal: 205,
        openHasNext: true,
        openCursor: 'loop-c1',
      }),
    },
    {
      payload: {
        data: {
          repository: {
            open: { totalCount: 205, pageInfo: { hasNextPage: true, endCursor: 'loop-c1' }, nodes: openPage2 },
          },
        },
      },
    },
    {
      payload: {
        data: {
          repository: {
            open: { totalCount: 205, pageInfo: { hasNextPage: false, endCursor: 'loop-c2' }, nodes: openPage3 },
          },
        },
      },
    },
  ]);
  assert.notEqual(f.sync().status, 0);
  assert.equal(f.asked().length - callsBeforeLoop, 2);
  f.replay();

  const fMany = fixture(t);
  const totalMany = 2101;
  const descPr = (idx) => openPr(1000 + totalMany - idx, `feat: [ACME-${1000 + totalMany - idx}] open`, H2);
  const manyOpenPage1 = Array.from({ length: 100 }, (_, i) => descPr(i));
  const manyOpenOld = Array.from({ length: 100 }, (_, i) => openPr(1001 + i, `feat: [ACME-${1001 + i}] open`, H2));
  fMany.answerSequence([
    {
      payload: answerBody(manyOpenPage1, [], {
        openOld: manyOpenOld,
        openTotal: totalMany,
        openHasNext: true,
        openCursor: 'many-c1',
      }),
    },
    ...Array.from({ length: 21 }, (_, page) => {
      const start = (page + 1) * 100;
      const count = Math.min(100, totalMany - start);
      return {
        payload: {
          data: {
            repository: {
              open: {
                totalCount: totalMany,
                pageInfo: { hasNextPage: page < 20, endCursor: `many-c${page + 2}` },
                nodes: Array.from({ length: count }, (_, j) => descPr(start + j)),
              },
            },
          },
        },
      };
    }),
  ]);
  const rMany = fMany.sync();
  assert.equal(rMany.status, 0, rMany.stderr + rMany.stdout);
  assert.equal(fMany.asked().length, 22);
  assert.equal(fMany.pullRows().filter((row) => row.state === 'open').length, totalMany);
});

test('held drafts keep hold status and reason, prs.ticket matches holds, and active merge_queue marks queued without env dir', (t) => {
  const f = fixture(t);
  delete f.env.HIMMEL_MERGE_QUEUE_DIR;
  f.seedEvents([
    {
      kind: 'ticket.held', subject: 'ACME-70', actor: 'operator', actor_role: 'ingest', trust: 'claim', source: 'status-log',
      body: { ticket: 'ACME-70', kind: 'operator', reason: 'confirm draft scope', owner: 'operator', set_at: T0, review_by: '2027-01-05T00:00:00Z', review_synthetic: 0 },
    },
    {
      kind: 'ticket.held', subject: 'ACME-71', actor: 'chief', actor_role: 'ingest', trust: 'claim', source: 'status-log',
      body: { ticket: 'ACME-71', kind: 'gate', reason: 'branch ticket hold', owner: 'chief', set_at: T0, review_by: '2027-01-05T00:00:00Z', review_synthetic: 0 },
    },
    {
      kind: 'queue.doc', subject: 'queue:branch.md', actor: 'himmel-state', actor_role: 'ingest', trust: 'exec', source: 'tick',
      body: { doc: 'branch.md', repo: 'acme/primary', state: 'active' },
    },
    {
      kind: 'queue.held', subject: 'queue:branch.md', actor: 'himmel-state', actor_role: 'ingest', trust: 'exec', source: 'tick',
      body: { doc: 'branch.md', name: 'ACME-72' },
    },
    {
      kind: 'pr.seen', subject: 'acme/primary#71', actor: 'himmel-state', actor_role: 'ingest', trust: 'exec', source: 'github',
      body: { repo: 'acme/primary', number: 71, branch: 'feat/acme-71-from-branch', author: 'dev', head: H2, gh_state: 'open', is_draft: 0, is_fork: 0, created_at: T0 },
    },
    {
      kind: 'pr.seen', subject: 'acme/primary#72', actor: 'himmel-state', actor_role: 'ingest', trust: 'exec', source: 'github',
      body: { repo: 'acme/primary', number: 72, branch: 'fix/acme-72-queue-branch', author: 'dev', head: H3, gh_state: 'open', is_draft: 0, is_fork: 0, created_at: T0 },
    },
  ]);
  const evId = f.q('SELECT max(id) id FROM events')[0].id;
  const db = D.openWriter(f.dbPath);
  try {
    db.prepare("INSERT INTO merge_queue(repo,base,pr,head,state,event_id) VALUES ('acme/primary','main',73,?,'in_flight',?)").run(H4, evId);
    db.prepare("INSERT INTO merge_queue(repo,base,pr,head,state,event_id) VALUES ('acme/primary','main',74,?,'released',?)").run(H5, evId);
  } finally { db.close(); }

  f.answer(answerBody([
    openPr(70, 'feat(state): [ACME-70] held draft', H1, { isDraft: true, rollupState: null }),
    openPr(71, 'chore: title without ticket', H2),
    openPr(72, 'chore: another title without ticket', H3),
    openPr(73, 'feat(state): [ACME-73] queued in db', H4),
    openPr(74, 'feat(state): [ACME-74] released from db queue', H5),
  ]));
  const r = f.sync();
  assert.equal(r.status, 0, r.stderr + r.stdout);
  const byNum = new Map(f.pullRows().map((row) => [row.body.number, row.body]));
  assert.equal(byNum.get(70).step, 'Waiting for you');
  assert.equal(byNum.get(70).waits_for, 'you');
  assert.equal(byNum.get(70).hold_reason, 'confirm draft scope');
  assert.equal(byNum.get(71).ticket, 'ACME-71');
  assert.equal(byNum.get(71).step, 'On hold');
  assert.equal(byNum.get(71).hold_reason, 'branch ticket hold');
  assert.equal(byNum.get(72).ticket, 'ACME-72');
  assert.equal(byNum.get(72).step, 'On hold');
  assert.equal(byNum.get(73).queued, 'yes');
  assert.equal(byNum.get(73).step, 'Queued to merge');
  assert.equal(byNum.get(73).waits_for, 'merge program');
  assert.equal(byNum.get(74).queued, 'no');
  assert.equal(byNum.get(74).step, 'Checks passed');
});

test('older overlapping sync never overwrites a newer head or reverts merged to open, and ticketless outage merge resolves to gone', (t) => {
  const f = fixture(t);
  f.env.HIMMEL_STATE_NOW = T1;
  f.answer(answerBody(
    [
      openPr(80, 'feat: [ACME-80] newer head', H2),
      openPr(82, 'chore: ticketless pr merged in outage', H3),
    ],
    [mergedPr(81, 'feat: [ACME-81] already merged', H4, T1)],
  ));
  assert.equal(f.sync().status, 0);
  const countAtT1 = f.eventsCount();

  f.env.HIMMEL_STATE_NOW = T2;
  assert.equal(f.sync().status, 0);
  assert.equal(f.eventsCount(), countAtT1);

  f.env.HIMMEL_STATE_NOW = '2026-12-30T12:07:00.000Z';
  f.answer(answerBody([
    openPr(80, 'feat: [ACME-80] stale head after zero-event newer sync', H1),
    openPr(81, 'feat: [ACME-81] stale open', H4),
    openPr(82, 'chore: ticketless pr merged in outage', H3),
  ]));
  assert.equal(f.sync().status, 0);
  assert.equal(f.eventsCount(), countAtT1);
  let rows = new Map(f.pullRows().map((row) => [row.body.number, row]));
  assert.equal(rows.get(80).body.head, H2);
  assert.equal(rows.get(81).state, 'merged');

  f.env.HIMMEL_STATE_NOW = T2;
  f.answer(answerBody([
    openPr(80, 'feat: [ACME-80] same-ts real head update', H5),
    openPr(81, 'feat: [ACME-81] same-ts stale open cannot revert merged', H4),
    openPr(82, 'chore: ticketless pr merged in outage', H3),
  ]));
  assert.equal(f.sync().status, 0);
  rows = new Map(f.pullRows().map((row) => [row.body.number, row]));
  assert.equal(rows.get(80).body.head, H5);
  assert.equal(rows.get(81).state, 'merged');

  f.env.HIMMEL_STATE_NOW = '2027-01-02T12:00:00.000Z';
  f.answerSequence([
    { payload: answerBody([openPr(80, 'feat: [ACME-80] same-ts real head update', H5)], []) },
    {
      payload: {
        data: {
          repository: {
            p0: {
              number: 82,
              state: 'MERGED',
              title: 'chore: ticketless pr merged in outage',
              headRefOid: H3,
              mergedAt: '2026-12-31T10:00:00Z',
            },
          },
        },
      },
    },
  ]);
  const r = f.sync();
  assert.equal(r.status, 0, r.stderr + r.stdout);
  rows = new Map(f.pullRows().map((row) => [row.body.number, row]));
  assert.equal(rows.get(81).state, 'gone');
  assert.equal(rows.get(82).state, 'gone');

  f.answer(answerBody([
    openPr(80, 'feat: [ACME-80] same-ts real head update at gone', H6),
    openPr(81, 'feat: [ACME-81] same-ts stale open cannot revive gone', H4),
  ]));
  assert.equal(f.sync().status, 0);
  rows = new Map(f.pullRows().map((row) => [row.body.number, row]));
  assert.equal(rows.get(80).body.head, H6);
  assert.equal(f.pullRows().filter((row) => row.body.number === 81).length, 1);
  assert.equal(rows.get(81).state, 'gone');
  f.replay();
});
